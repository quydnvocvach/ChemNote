import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' show DatabaseFactory;
import 'package:uuid/uuid.dart';

import '../models/drawing_elements.dart';
import '../models/folder.dart';
import '../models/note_page.dart';
import '../models/notebook.dart';
import 'device_vault_service.dart';
import 'sqlite_notebook_store.dart';

String _serializeNotebookToJson(Notebook notebook) =>
    jsonEncode(notebook.toJson());

Notebook? _decodeNotebookFromJsonString(String raw) {
  try {
    if (raw.trim().isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      return Notebook.fromJson(decoded);
    }
  } catch (_) {
    // Bỏ qua tệp bị hỏng để không ảnh hưởng toàn bộ thư viện.
  }
  return null;
}

class LocalStorageService {
  final Directory? _overrideBaseDir;
  final Uuid _uuid;
  final DatabaseFactory? _sqliteDatabaseFactory;
  final bool _enableSqlite;
  final DeviceVaultService? _deviceVault;
  bool Function()? isUserWritingBusy;
  SqliteNotebookStore? _sqliteStore;
  bool _sqliteUnavailable = false;
  bool _legacyMigrationChecked = false;
  bool _rollbackRescueChecked = false;
  final Map<String, Future<void>> _notebookWriteChains = {};
  final Map<String, int> _latestFullSaveSeq = {};
  final Map<String, Future<void>> _sidecarWriteChains = {};
  final Map<String, Timer> _pendingVaultTimers = {};
  final Map<String, Notebook> _pendingVaultNotebooks = {};
  static const String _viewportSidecarFileName = 'viewport_states.json';
  Map<String, Map<String, dynamic>>? _viewportSidecarCache;
  int _notebookWriteSeq = 0;
  int _tmpWriteSeq = 0;

  LocalStorageService({
    Directory? baseDirectory,
    Uuid? uuid,
    DatabaseFactory? sqliteDatabaseFactory,
    bool? enableSqlite,
    DeviceVaultService? deviceVault,
    this.isUserWritingBusy,
  })  : _overrideBaseDir = baseDirectory,
        _uuid = uuid ?? const Uuid(),
        _sqliteDatabaseFactory = sqliteDatabaseFactory,
        _enableSqlite = enableSqlite ?? (sqliteDatabaseFactory != null),
        _deviceVault = deviceVault ??
            (baseDirectory == null ? DeviceVaultService() : null) {
    if (_overrideBaseDir != null && _shouldUseSqlite) {
      final dbPath =
          '${_overrideBaseDir.path}${Platform.pathSeparator}chemnote${Platform.pathSeparator}chemnote.db';
      _sqliteStore = SqliteNotebookStore(
        dbPath: dbPath,
        databaseFactoryOverride: _sqliteDatabaseFactory,
      );
    }
  }

  bool get _shouldUseSqlite =>
      _enableSqlite &&
      !_sqliteUnavailable &&
      !kIsWeb &&
      (_sqliteDatabaseFactory != null || Platform.isAndroid || Platform.isIOS);

  bool get isUsingSqlite => _shouldUseSqlite;
  SqliteNotebookStore? get sqliteStore => _sqliteStore;

  Future<SqliteNotebookStore?> _getSqliteStore() async {
    if (!_shouldUseSqlite) return null;
    try {
      var store = _sqliteStore;
      if (store == null) {
        final root = await getRootDirectory();
        final dbPath = '${root.path}${Platform.pathSeparator}chemnote.db';
        store = SqliteNotebookStore(
          dbPath: dbPath,
          databaseFactoryOverride: _sqliteDatabaseFactory,
        );
        _sqliteStore = store;
      }
      await store.open();
      return store;
    } on MissingPluginException {
      _sqliteUnavailable = true;
      _sqliteStore = null;
      return null;
    } on StateError {
      _sqliteUnavailable = true;
      _sqliteStore = null;
      return null;
    } catch (e) {
      debugPrint('[LocalStorageService] SQLite open failed, using JSON: $e');
      _sqliteUnavailable = true;
      _sqliteStore = null;
      return null;
    }
  }

  /// Di chuyển an toàn một lần duy nhất các tệp JSON sổ tay cũ (`notebooks/*.json`) vào SQLite,
  /// kiểm chứng số trang đã nằm trong SQLite trước khi sao lưu bản gốc sang `notebooks_legacy_backup/`.
  Future<bool> _migrateLegacyJsonNotebooksIfNeeded(
    SqliteNotebookStore store,
  ) async {
    try {
      final root = await getRootDirectory();
      final legacyDir = Directory('${root.path}${Platform.pathSeparator}notebooks');
      if (!await legacyDir.exists()) return true;
      final entities = await legacyDir.list().toList();
      final files = entities
          .whereType<File>()
          .where(
            (f) => f.path.endsWith('.json') && !f.path.contains('.tmp.'),
          )
          .toList();
      if (files.isEmpty) return true;

      final existingIds = await store.listNotebookIds();
      Directory? backupDir;
      bool allClean = true;

      for (final file in files) {
        try {
          final raw = await file.readAsString();
          if (raw.trim().isEmpty) continue;
          final nb = raw.length > 48 * 1024
              ? await compute(_decodeNotebookFromJsonString, raw)
              : _decodeNotebookFromJsonString(raw);
          if (nb == null) continue;
          if (!existingIds.contains(nb.id)) {
            await store.upsertFullNotebook(nb);
          }
          // Xác minh chắc chắn sổ & đủ số trang đã nằm trong SQLite trước khi dời tệp JSON gốc.
          final hasInDb = await store.hasNotebook(nb.id);
          final pageCountInDb =
              hasInDb ? await store.countPagesInDb(nb.id) : -1;
          if (!hasInDb || pageCountInDb < nb.pages.length) {
            debugPrint(
              '[LocalStorageService] Migration verification incomplete for ${nb.id}: '
              'hasInDb=$hasInDb pages=$pageCountInDb/${nb.pages.length}',
            );
            allClean = false;
            continue;
          }
          existingIds.add(nb.id);
          backupDir ??= await _getSubdirectory('notebooks_legacy_backup');
          final fileName = file.uri.pathSegments.isNotEmpty
              ? file.uri.pathSegments.last
              : '${nb.id}.json';
          final backupPath =
              '${backupDir.path}${Platform.pathSeparator}$fileName';
          try {
            await file.rename(backupPath);
          } catch (_) {
            await file.copy(backupPath);
            if (await file.exists()) {
              await file.delete();
            }
          }
        } catch (e) {
          // Giữ nguyên tệp gốc nếu giải mã/di chuyển gặp lỗi để không bao giờ mất dữ liệu.
          debugPrint(
            '[LocalStorageService] Legacy JSON migration skipped for ${file.path}: $e',
          );
          allClean = false;
        }
      }
      return allClean;
    } catch (e) {
      debugPrint('[LocalStorageService] Legacy JSON migration error: $e');
      return false;
    }
  }

  void _scheduleVaultNotebookMirror(
    Notebook notebook, {
    Duration delay = const Duration(milliseconds: 5000),
  }) {
    final vault = _deviceVault;
    if (vault == null) return;
    Zone.root.run(() {
      _pendingVaultNotebooks[notebook.id] = notebook;
      _pendingVaultTimers[notebook.id]?.cancel();
      _pendingVaultTimers[notebook.id] = Timer(
        delay,
        () {
          if (isUserWritingBusy?.call() == true) {
            final stillPending = _pendingVaultNotebooks[notebook.id];
            if (stillPending != null) {
              _scheduleVaultNotebookMirror(
                stillPending,
                delay: const Duration(milliseconds: 4000),
              );
            }
            return;
          }
          _pendingVaultTimers.remove(notebook.id);
          final pending = _pendingVaultNotebooks.remove(notebook.id);
          if (pending == null) return;
          unawaited(
            getRootDirectory().then((root) {
              return vault.mirrorNotebook(pending, root);
            }).catchError((_) {}),
          );
        },
      );
    });
  }

  Future<void> flushVaultWrites() async {
    final vault = _deviceVault;
    if (vault == null) return;
    final timers = _pendingVaultTimers.values.toList();
    _pendingVaultTimers.clear();
    for (final timer in timers) {
      timer.cancel();
    }
    final pending = _pendingVaultNotebooks.values.toList();
    _pendingVaultNotebooks.clear();
    if (pending.isNotEmpty) {
      try {
        final root = await getRootDirectory();
        for (final nb in pending) {
          unawaited(vault.mirrorNotebook(nb, root));
        }
      } catch (_) {}
    }
    await vault.flush();
  }

  Future<void> checkpointWal() async {
    await _sqliteStore?.checkpointWal();
  }

  Future<bool> isDeviceVaultAvailable() async {
    final vault = _deviceVault;
    if (vault == null) return false;
    return vault.isAvailable();
  }

  Future<String?> getDeviceVaultPath() async {
    final vault = _deviceVault;
    if (vault == null) return null;
    final dir = await vault.resolveVaultDirectory();
    return dir?.path;
  }

  Future<VaultRestoreBundle?> restoreFromDeviceVault({
    required Set<String> existingNotebookIds,
    required bool restoreSidecars,
  }) async {
    final vault = _deviceVault;
    if (vault == null) return null;
    try {
      final root = await getRootDirectory();
      return await vault.loadAndRestoreMissingToLocal(
        root,
        existingNotebookIds: existingNotebookIds,
        restoreSidecars: restoreSidecars,
      );
    } catch (e) {
      debugPrint('[LocalStorageService] restoreFromDeviceVault failed: $e');
      return null;
    }
  }

  Future<void> backupAllToDeviceVault({
    required List<Notebook> notebooks,
    required List<Folder> folders,
    required List<PenPreset> favoritePens,
    required List<String> customCovers,
    required List<String> randomCovers,
    required List<String> customStickers,
    required Map<String, dynamic> penPrefs,
  }) async {
    final vault = _deviceVault;
    if (vault == null) return;
    if (!await vault.isAvailable()) return;
    try {
      final root = await getRootDirectory();
      if (folders.isNotEmpty) {
        await vault.mirrorSidecarJson(
          'folders.json',
          folders.map((f) => f.toJson()).toList(),
          root,
        );
      }
      if (favoritePens.isNotEmpty) {
        await vault.mirrorSidecarJson(
          'favorite_pens.json',
          favoritePens.map((p) => p.toJson()).toList(),
          root,
        );
      }
      if (penPrefs.isNotEmpty) {
        await vault.mirrorSidecarJson('pen_prefs.json', penPrefs, root);
      }
      if (customCovers.isNotEmpty) {
        await vault.mirrorSidecarJson(
          'custom_covers.json',
          customCovers,
          root,
          rewritePaths: true,
        );
      }
      if (randomCovers.isNotEmpty) {
        await vault.mirrorSidecarJson(
          'random_covers.json',
          randomCovers,
          root,
          rewritePaths: true,
        );
      }
      if (customStickers.isNotEmpty) {
        await vault.mirrorSidecarJson(
          'custom_stickers.json',
          customStickers,
          root,
          rewritePaths: true,
        );
      }
      for (final nb in notebooks) {
        await vault.mirrorNotebook(nb, root);
      }
    } catch (e) {
      debugPrint('[LocalStorageService] backupAllToDeviceVault failed: $e');
    }
  }

  Future<void> close() async {
    await flushSidecarWrites();
    final store = _sqliteStore;
    if (store != null) {
      await store.close();
    }
  }

  Future<void> _enqueueSidecarWrite(
    String key,
    Future<void> Function() action,
  ) {
    return Zone.root.run(() {
      final prev = _sidecarWriteChains[key] ?? Future<void>.value();
      late final Future<void> next;
      next = prev.catchError((_) {}).then((_) => action()).whenComplete(() {
        if (identical(_sidecarWriteChains[key], next)) {
          _sidecarWriteChains.remove(key);
        }
      });
      _sidecarWriteChains[key] = next;
      return next;
    });
  }

  Future<void> flushSidecarWrites() async {
    while (_sidecarWriteChains.isNotEmpty) {
      await Future.wait(
        _sidecarWriteChains.values.toList(),
        eagerError: false,
      );
    }
    await flushNotebookWrites();
    await flushVaultWrites();
  }

  Future<void> _enqueueNotebookWrite(
    String notebookId,
    Future<void> Function() task,
  ) {
    return Zone.root.run(() {
      final prev = _notebookWriteChains[notebookId] ?? Future<void>.value();
      late final Future<void> next;
      next = prev.catchError((_) {}).then((_) => task()).whenComplete(() {
        if (identical(_notebookWriteChains[notebookId], next)) {
          _notebookWriteChains.remove(notebookId);
        }
      });
      _notebookWriteChains[notebookId] = next;
      return next;
    });
  }

  Future<void> flushNotebookWrites() async {
    while (_notebookWriteChains.isNotEmpty) {
      await Future.wait(
        _notebookWriteChains.values.toList(),
        eagerError: false,
      );
    }
  }

  Future<void> _atomicWriteString(
    File target,
    String content, {
    bool flush = true,
  }) async {
    final parent = target.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final tmp = File(
      '${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}.${++_tmpWriteSeq}',
    );
    try {
      await tmp.writeAsString(content, flush: flush);
      await tmp.rename(target.path);
    } catch (_) {
      try {
        await target.writeAsString(content, flush: flush);
      } finally {
        try {
          if (await tmp.exists()) {
            await tmp.delete();
          }
        } catch (_) {}
      }
    }
  }

  Future<Directory> getRootDirectory() async {
    final base = _overrideBaseDir ?? await getApplicationDocumentsDirectory();
    final root = Directory('${base.path}${Platform.pathSeparator}chemnote');
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    return root;
  }

  Future<Directory> _getSubdirectory(String name) async {
    final root = await getRootDirectory();
    final dir = Directory('${root.path}${Platform.pathSeparator}$name');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _getFoldersFile() async {
    final root = await getRootDirectory();
    return File('${root.path}${Platform.pathSeparator}folders.json');
  }

  Future<File> _getFavoritePensFile() async {
    final root = await getRootDirectory();
    return File('${root.path}${Platform.pathSeparator}favorite_pens.json');
  }

  Future<File> _getCustomStickersFile() async {
    final root = await getRootDirectory();
    return File('${root.path}${Platform.pathSeparator}custom_stickers.json');
  }

  Future<File> _getCustomCoversFile() async {
    final root = await getRootDirectory();
    return File('${root.path}${Platform.pathSeparator}custom_covers.json');
  }

  Future<File> _getRandomCoversFile() async {
    final root = await getRootDirectory();
    return File('${root.path}${Platform.pathSeparator}random_covers.json');
  }

  Future<File> _getPdfExportDirFile() async {
    final root = await getRootDirectory();
    return File('${root.path}${Platform.pathSeparator}pdf_export_dir.txt');
  }

  Future<File> _getImportDirFile() async {
    final root = await getRootDirectory();
    return File('${root.path}${Platform.pathSeparator}import_dir.txt');
  }

  Future<File> _getPenPrefsFile() async {
    final root = await getRootDirectory();
    return File('${root.path}${Platform.pathSeparator}pen_prefs.json');
  }

  Future<File> _getNotebookFile(String notebookId) async {
    final dir = await _getSubdirectory('notebooks');
    return File('${dir.path}${Platform.pathSeparator}$notebookId.json');
  }

  Future<File> _getBookContentFile(String bookId) async {
    final dir = await _getSubdirectory('books_content');
    final safeId = bookId.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return File('${dir.path}${Platform.pathSeparator}$safeId.json');
  }

  Future<List<Folder>> loadFolders() async {
    try {
      final file = await _getFoldersFile();
      if (!await file.exists()) return [];
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return [];
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((e) => Folder.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveFolders(List<Folder> folders) {
    return _enqueueSidecarWrite('folders', () async {
      final file = await _getFoldersFile();
      final payload = folders.map((f) => f.toJson()).toList();
      final encoded = jsonEncode(payload);
      await _atomicWriteString(file, encoded, flush: true);
      final vault = _deviceVault;
      if (vault != null) {
        final root = await getRootDirectory();
        unawaited(vault.mirrorSidecarJson('folders.json', payload, root));
      }
    });
  }

  Future<List<PenPreset>> loadFavoritePens() async {
    try {
      final file = await _getFavoritePensFile();
      if (!await file.exists()) return [];
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return [];
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((e) => PenPreset.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveFavoritePens(List<PenPreset> pens) {
    return _enqueueSidecarWrite('favorite_pens', () async {
      try {
        final file = await _getFavoritePensFile();
        final payload = pens.map((p) => p.toJson()).toList();
        final encoded = jsonEncode(payload);
        await _atomicWriteString(file, encoded, flush: true);
        final vault = _deviceVault;
        if (vault != null) {
          final root = await getRootDirectory();
          unawaited(
            vault.mirrorSidecarJson('favorite_pens.json', payload, root),
          );
        }
      } catch (_) {
        // Bỏ qua an toàn nếu chạy trên môi trường không có quyền ghi tệp.
      }
    });
  }

  Future<List<String>> loadCustomStickers() async {
    try {
      final file = await _getCustomStickersFile();
      if (!await file.exists()) return [];
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return [];
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded.whereType<String>().toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveCustomStickers(List<String> stickerPaths) {
    return _enqueueSidecarWrite('custom_stickers', () async {
      try {
        final file = await _getCustomStickersFile();
        await _atomicWriteString(file, jsonEncode(stickerPaths), flush: true);
        final vault = _deviceVault;
        if (vault != null) {
          final root = await getRootDirectory();
          unawaited(
            vault.mirrorSidecarJson(
              'custom_stickers.json',
              stickerPaths,
              root,
              rewritePaths: true,
            ),
          );
        }
      } catch (_) {
        // Bỏ qua an toàn nếu chạy trên môi trường không có quyền ghi tệp.
      }
    });
  }

  Future<List<String>> loadCustomCovers() async {
    try {
      final file = await _getCustomCoversFile();
      if (!await file.exists()) return [];
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return [];
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded.whereType<String>().toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveCustomCovers(List<String> coverPaths) {
    return _enqueueSidecarWrite('custom_covers', () async {
      try {
        final file = await _getCustomCoversFile();
        await _atomicWriteString(file, jsonEncode(coverPaths), flush: true);
        final vault = _deviceVault;
        if (vault != null) {
          final root = await getRootDirectory();
          unawaited(
            vault.mirrorSidecarJson(
              'custom_covers.json',
              coverPaths,
              root,
              rewritePaths: true,
            ),
          );
        }
      } catch (_) {
        // Bỏ qua an toàn nếu chạy trên môi trường không có quyền ghi tệp.
      }
    });
  }

  Future<List<String>> loadRandomCovers() async {
    try {
      final file = await _getRandomCoversFile();
      if (!await file.exists()) return [];
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return [];
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded.whereType<String>().toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveRandomCovers(List<String> coverPaths) {
    return _enqueueSidecarWrite('random_covers', () async {
      try {
        final file = await _getRandomCoversFile();
        await _atomicWriteString(file, jsonEncode(coverPaths), flush: true);
        final vault = _deviceVault;
        if (vault != null) {
          final root = await getRootDirectory();
          unawaited(
            vault.mirrorSidecarJson(
              'random_covers.json',
              coverPaths,
              root,
              rewritePaths: true,
            ),
          );
        }
      } catch (_) {
        // Bỏ qua an toàn nếu chạy trên môi trường không có quyền ghi tệp.
      }
    });
  }

  Future<String?> loadPdfExportDirectory() async {
    try {
      final file = await _getPdfExportDirFile();
      if (!await file.exists()) return null;
      final raw = (await file.readAsString()).trim();
      return raw.isEmpty ? null : raw;
    } catch (_) {
      return null;
    }
  }

  Future<void> savePdfExportDirectory(String? directory) {
    return _enqueueSidecarWrite('pdf_export_dir', () async {
      try {
        final file = await _getPdfExportDirFile();
        if (directory == null || directory.trim().isEmpty) {
          if (await file.exists()) await file.delete();
        } else {
          await _atomicWriteString(file, directory.trim(), flush: true);
        }
      } catch (_) {
        // Bỏ qua an toàn nếu chạy trên môi trường không có quyền ghi tệp.
      }
    });
  }

  Future<String?> loadImportDirectory() async {
    try {
      final file = await _getImportDirFile();
      if (!await file.exists()) return null;
      final raw = (await file.readAsString()).trim();
      return raw.isEmpty ? null : raw;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveImportDirectory(String? directory) {
    return _enqueueSidecarWrite('import_dir', () async {
      try {
        final file = await _getImportDirFile();
        if (directory == null || directory.trim().isEmpty) {
          if (await file.exists()) await file.delete();
        } else {
          await _atomicWriteString(file, directory.trim(), flush: true);
        }
      } catch (_) {
        // Bỏ qua an toàn nếu chạy trên môi trường không có quyền ghi tệp.
      }
    });
  }

  Future<Map<String, dynamic>> loadPenPrefs() async {
    try {
      final file = await _getPenPrefsFile();
      if (!await file.exists()) return const {};
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      return const {};
    } catch (_) {
      return const {};
    }
  }

  Future<void> savePenPrefs(Map<String, dynamic> prefs) {
    return _enqueueSidecarWrite('pen_prefs', () async {
      try {
        final file = await _getPenPrefsFile();
        await _atomicWriteString(file, jsonEncode(prefs), flush: true);
        final vault = _deviceVault;
        if (vault != null) {
          final root = await getRootDirectory();
          unawaited(vault.mirrorSidecarJson('pen_prefs.json', prefs, root));
        }
      } catch (_) {
        // Bỏ qua an toàn nếu chạy trên môi trường không có quyền ghi tệp.
      }
    });
  }

  /// Lưu nội dung văn bản / Mục lục (TOC) của sách vào tệp sidecar riêng trong `books_content/`.
  Future<void> saveBookContent(String bookId, Map<String, dynamic> data) {
    final trimmed = bookId.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    return _enqueueSidecarWrite('book_content_$trimmed', () async {
      try {
        final file = await _getBookContentFile(trimmed);
        await _atomicWriteString(file, jsonEncode(data), flush: true);
        final vault = _deviceVault;
        if (vault != null) {
          unawaited(vault.mirrorBookContent(trimmed, data));
        }
      } catch (_) {
        // Bỏ qua an toàn nếu chạy trên môi trường không có quyền ghi tệp.
      }
    });
  }

  /// Tải nội dung văn bản / Mục lục (TOC) của sách từ tệp sidecar `books_content/<bookId>.json`.
  Future<Map<String, dynamic>?> loadBookContent(String bookId) async {
    final trimmed = bookId.trim();
    if (trimmed.isEmpty) return null;
    final inflight = _sidecarWriteChains['book_content_$trimmed'];
    if (inflight != null) {
      try {
        await inflight;
      } catch (_) {}
    }
    try {
      final file = await _getBookContentFile(trimmed);
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      if (!kIsWeb && raw.length >= 65536) {
        try {
          return await Isolate.run<Map<String, dynamic>?>(() {
            final d = jsonDecode(raw);
            return d is Map<String, dynamic> ? d : null;
          });
        } catch (_) {
          // Fallback an toàn về giải mã trực tiếp nếu môi trường không hỗ trợ Isolate.
        }
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Xóa tệp sidecar nội dung sách khi xóa vĩnh viễn một cuốn sách.
  Future<void> deleteBookContent(String bookId) {
    final trimmed = bookId.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    return _enqueueSidecarWrite('book_content_$trimmed', () async {
      try {
        final file = await _getBookContentFile(trimmed);
        if (await file.exists()) {
          await file.delete();
        }
        final vault = _deviceVault;
        if (vault != null) {
          unawaited(vault.deleteMirroredBookContent(trimmed));
        }
      } catch (_) {
        // Bỏ qua an toàn nếu tệp đã bị xóa trước đó.
      }
    });
  }

  /// Khôi phục một lần duy nhất toàn bộ sổ tay từ `chemnote.db` (v3.13–v3.15)
  /// và `notebooks_legacy_backup/` về lại `notebooks/*.json` nguyên tử, sau đó
  /// đổi tên cất gọn để SQLite không bao giờ bị mở lại và sổ đã xóa không tái xuất hiện.
  Future<void> _rescueSqliteAndLegacyBackupsToJsonIfNeeded() async {
    try {
      final root = await getRootDirectory();
      final notebooksDir =
          Directory('${root.path}${Platform.pathSeparator}notebooks');

      // Bước A: Cứu toàn bộ sổ tay từ chemnote.db (nếu tồn tại) sang notebooks/*.json rồi nghỉ hưu file DB.
      final dbFile = File('${root.path}${Platform.pathSeparator}chemnote.db');
      if (await dbFile.exists() &&
          !kIsWeb &&
          (_sqliteDatabaseFactory != null ||
              Platform.isAndroid ||
              Platform.isIOS)) {
        SqliteNotebookStore? tempStore;
        bool rescuedCleanly = false;
        try {
          tempStore = SqliteNotebookStore(
            dbPath: dbFile.path,
            databaseFactoryOverride: _sqliteDatabaseFactory,
          );
          final rescued = await tempStore.loadAllNotebooks();
          final existingList = await notebooksDir.exists()
              ? await _loadNotebooksFromDirectory(notebooksDir)
              : <Notebook>[];
          final existingById = <String, Notebook>{
            for (final nb in existingList) nb.id: nb,
          };
          for (final nb in rescued) {
            final existing = existingById[nb.id];
            if (existing == null ||
                nb.updatedAt.isAfter(existing.updatedAt) ||
                nb.pages.length > existing.pages.length) {
              await _writeNotebookJsonFile(nb);
              existingById[nb.id] = nb;
            }
          }
          rescuedCleanly = true;
        } catch (e) {
          debugPrint(
            '[LocalStorageService] SQLite rollback rescue error (non-fatal): $e',
          );
        } finally {
          try {
            await tempStore?.close();
          } catch (_) {}
        }

        if (rescuedCleanly) {
          try {
            final retiredFile = File(
              '${root.path}${Platform.pathSeparator}chemnote.db.retired_backup',
            );
            if (await retiredFile.exists()) {
              await retiredFile.delete();
            }
            try {
              await dbFile.rename(retiredFile.path);
            } catch (_) {
              await dbFile.copy(retiredFile.path);
              if (await dbFile.exists()) {
                await dbFile.delete();
              }
            }
            for (final suffix in const ['-wal', '-shm']) {
              final sidecar = File('${dbFile.path}$suffix');
              if (await sidecar.exists()) {
                try {
                  await sidecar.delete();
                } catch (_) {}
              }
            }
          } catch (e) {
            debugPrint(
              '[LocalStorageService] Failed retiring chemnote.db after rescue: $e',
            );
          }
        }
      }

      // Bước B: Cứu các tệp còn trong notebooks_legacy_backup/ sang notebooks/*.json rồi lưu trữ gọn.
      final backupDir = Directory(
        '${root.path}${Platform.pathSeparator}notebooks_legacy_backup',
      );
      if (await backupDir.exists()) {
        try {
          final existingList = await notebooksDir.exists()
              ? await _loadNotebooksFromDirectory(notebooksDir)
              : <Notebook>[];
          final existingById = <String, Notebook>{
            for (final nb in existingList) nb.id: nb,
          };
          final backupNotebooks = await _loadNotebooksFromDirectory(backupDir);
          for (final nb in backupNotebooks) {
            final existing = existingById[nb.id];
            if (existing == null || nb.updatedAt.isAfter(existing.updatedAt)) {
              await _writeNotebookJsonFile(nb);
              existingById[nb.id] = nb;
            }
          }
          final archivedDir = Directory(
            '${root.path}${Platform.pathSeparator}notebooks_legacy_backup_archived',
          );
          if (await archivedDir.exists()) {
            final entries = await backupDir.list().toList();
            for (final entity in entries.whereType<File>()) {
              final name = entity.uri.pathSegments.isNotEmpty
                  ? entity.uri.pathSegments.last
                  : '';
              if (name.isEmpty) continue;
              final dst = File(
                '${archivedDir.path}${Platform.pathSeparator}$name',
              );
              try {
                if (await dst.exists()) {
                  await dst.delete();
                }
                await entity.rename(dst.path);
              } catch (_) {
                try {
                  await entity.copy(dst.path);
                  await entity.delete();
                } catch (_) {}
              }
            }
            try {
              await backupDir.delete(recursive: true);
            } catch (_) {}
          } else {
            try {
              await backupDir.rename(archivedDir.path);
            } catch (_) {
              await archivedDir.create(recursive: true);
              final entries = await backupDir.list().toList();
              for (final entity in entries.whereType<File>()) {
                final name = entity.uri.pathSegments.isNotEmpty
                    ? entity.uri.pathSegments.last
                    : '';
                if (name.isEmpty) continue;
                try {
                  await entity.copy(
                    '${archivedDir.path}${Platform.pathSeparator}$name',
                  );
                  await entity.delete();
                } catch (_) {}
              }
              try {
                await backupDir.delete(recursive: true);
              } catch (_) {}
            }
          }
        } catch (e) {
          debugPrint(
            '[LocalStorageService] Legacy backup rollback rescue error: $e',
          );
        }
      }
    } catch (e) {
      debugPrint('[LocalStorageService] Rollback rescue error: $e');
    } finally {
      _rollbackRescueChecked = true;
    }
  }

  Future<List<Notebook>> loadNotebooks() async {
    final store = await _getSqliteStore();
    if (store != null) {
      try {
        if (!_legacyMigrationChecked) {
          final migratedCleanly =
              await _migrateLegacyJsonNotebooksIfNeeded(store);
          if (migratedCleanly) {
            _legacyMigrationChecked = true;
          }
        }
        var sqliteNotebooks = await store.loadAllNotebooks();

        // Gộp thêm bất kỳ tệp JSON nào còn sót lại trong notebooks/ (ví dụ sau fallback ghi lỗi).
        final root = await getRootDirectory();
        final notebooksDir =
            Directory('${root.path}${Platform.pathSeparator}notebooks');
        if (await notebooksDir.exists()) {
          final leftoverJson = await _loadNotebooksFromDirectory(notebooksDir);
          if (leftoverJson.isNotEmpty) {
            final byId = <String, Notebook>{
              for (final nb in sqliteNotebooks) nb.id: nb,
            };
            bool mergedAny = false;
            for (final candidate in leftoverJson) {
              final existing = byId[candidate.id];
              if (existing == null ||
                  candidate.updatedAt.isAfter(existing.updatedAt)) {
                byId[candidate.id] = candidate;
                mergedAny = true;
                try {
                  await store.upsertFullNotebook(candidate);
                } catch (e) {
                  debugPrint(
                    '[LocalStorageService] Failed merging fallback JSON ${candidate.id} into SQLite: $e',
                  );
                }
              }
            }
            if (mergedAny) {
              sqliteNotebooks = byId.values.toList()
                ..sort((a, b) {
                  final cmp = b.effectiveOpenedAt.compareTo(a.effectiveOpenedAt);
                  if (cmp != 0) return cmp;
                  return b.updatedAt.compareTo(a.updatedAt);
                });
            }
          }
        }

        // Tự phục hồi nếu người dùng từ bản v3.13/v3.14 có DB trống nhưng còn bản sao lưu JSON.
        if (sqliteNotebooks.isEmpty) {
          final backupDir = Directory(
            '${root.path}${Platform.pathSeparator}notebooks_legacy_backup',
          );
          if (await backupDir.exists()) {
            final recovered = await _loadNotebooksFromDirectory(backupDir);
            if (recovered.isNotEmpty) {
              debugPrint(
                '[LocalStorageService] Self-healing ${recovered.length} notebooks from notebooks_legacy_backup/',
              );
              for (final nb in recovered) {
                try {
                  await store.upsertFullNotebook(nb);
                } catch (e) {
                  debugPrint(
                    '[LocalStorageService] Self-heal upsert failed for ${nb.id}: $e',
                  );
                }
              }
              return recovered;
            }
          }
        }

        return sqliteNotebooks;
      } catch (e) {
        debugPrint(
          '[LocalStorageService] SQLite loadAllNotebooks failed, falling back to JSON/backup: $e',
        );
      }
    }
    if (!_shouldUseSqlite && !_rollbackRescueChecked) {
      await _rescueSqliteAndLegacyBackupsToJsonIfNeeded();
    }
    final jsonNotebooks = await _loadNotebooksFromJsonFiles();
    if (jsonNotebooks.isNotEmpty) {
      return await _mergeViewportSidecar(jsonNotebooks);
    }
    try {
      final root = await getRootDirectory();
      final backupDir = Directory(
        '${root.path}${Platform.pathSeparator}notebooks_legacy_backup',
      );
      if (await backupDir.exists()) {
        final backupNotebooks = await _loadNotebooksFromDirectory(backupDir);
        return await _mergeViewportSidecar(backupNotebooks);
      }
    } catch (_) {}
    return <Notebook>[];
  }

  Future<Map<String, Map<String, dynamic>>> _loadViewportSidecar() async {
    if (_viewportSidecarCache != null) return _viewportSidecarCache!;
    final loaded = <String, Map<String, dynamic>>{};
    try {
      final root = await getRootDirectory();
      final file =
          File('${root.path}${Platform.pathSeparator}$_viewportSidecarFileName');
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            decoded.forEach((k, v) {
              if (k is String && v is Map) {
                loaded[k] = Map<String, dynamic>.from(v);
              }
            });
          }
        }
      }
    } catch (_) {}
    _viewportSidecarCache = loaded;
    return loaded;
  }

  Future<void> _writeViewportSidecarEntry(Notebook nb) {
    return _enqueueSidecarWrite('viewport_states', () async {
      try {
        final cache = await _loadViewportSidecar();
        cache[nb.id] = <String, dynamic>{
          'lastPageIndex': nb.lastPageIndex,
          'lastScrollOffsetX': nb.lastScrollOffsetX,
          'lastScrollOffsetY': nb.lastScrollOffsetY,
          'lastZoomScale': nb.lastZoomScale,
          'bookTotalPages': nb.bookTotalPages,
          'lastOpenedAt': nb.lastOpenedAt?.toIso8601String(),
          'savedAtMs': DateTime.now().millisecondsSinceEpoch,
        };
        final root = await getRootDirectory();
        final file = File(
          '${root.path}${Platform.pathSeparator}$_viewportSidecarFileName',
        );
        await _atomicWriteString(file, jsonEncode(cache), flush: false);
      } catch (_) {}
    });
  }

  Future<void> _removeViewportSidecarEntry(String notebookId) {
    return _enqueueSidecarWrite('viewport_states', () async {
      try {
        final cache = await _loadViewportSidecar();
        if (cache.remove(notebookId) == null) return;
        final root = await getRootDirectory();
        final file = File(
          '${root.path}${Platform.pathSeparator}$_viewportSidecarFileName',
        );
        await _atomicWriteString(file, jsonEncode(cache), flush: false);
      } catch (_) {}
    });
  }

  Future<void> _syncViewportSidecarIfTracked(Notebook nb) async {
    final cache = _viewportSidecarCache;
    if (cache != null && cache.containsKey(nb.id)) {
      await _writeViewportSidecarEntry(nb);
    }
  }

  Future<List<Notebook>> _mergeViewportSidecar(List<Notebook> notebooks) async {
    if (notebooks.isEmpty) return notebooks;
    final cache = await _loadViewportSidecar();
    if (cache.isEmpty) return notebooks;
    var changed = false;
    final merged = notebooks.map((nb) {
      final entry = cache[nb.id];
      if (entry == null) return nb;
      changed = true;
      final int? rawBookTotal = (entry['bookTotalPages'] is num)
          ? (entry['bookTotalPages'] as num).toInt()
          : null;
      final int? resolvedBookTotal = (rawBookTotal != null && rawBookTotal > 0)
          ? rawBookTotal
          : nb.bookTotalPages;
      final int maxPages = math.max(nb.pages.length, resolvedBookTotal ?? 0);
      final int rawPageIdx = (entry['lastPageIndex'] is num)
          ? (entry['lastPageIndex'] as num).toInt()
          : nb.lastPageIndex;
      final int clampedPageIdx =
          maxPages <= 0 ? 0 : rawPageIdx.clamp(0, maxPages - 1).toInt();
      final double? scrollX = (entry['lastScrollOffsetX'] is num)
          ? (entry['lastScrollOffsetX'] as num).toDouble()
          : nb.lastScrollOffsetX;
      final double? scrollY = (entry['lastScrollOffsetY'] is num)
          ? (entry['lastScrollOffsetY'] as num).toDouble()
          : nb.lastScrollOffsetY;
      final double? zoom = (entry['lastZoomScale'] is num)
          ? (entry['lastZoomScale'] as num).toDouble()
          : nb.lastZoomScale;
      final String? openedStr = entry['lastOpenedAt'] as String?;
      final DateTime? parsedOpened =
          openedStr != null ? DateTime.tryParse(openedStr) : null;
      final DateTime? resolvedOpened = (parsedOpened != null &&
              (nb.lastOpenedAt == null ||
                  parsedOpened.isAfter(nb.lastOpenedAt!)))
          ? parsedOpened
          : nb.lastOpenedAt;
      return nb.copyWith(
        lastPageIndex: clampedPageIdx,
        lastScrollOffsetX: scrollX,
        lastScrollOffsetY: scrollY,
        lastZoomScale: zoom,
        bookTotalPages: resolvedBookTotal,
        lastOpenedAt: resolvedOpened,
      );
    }).toList();
    if (changed) {
      merged.sort((a, b) {
        final cmp = b.effectiveOpenedAt.compareTo(a.effectiveOpenedAt);
        if (cmp != 0) return cmp;
        return b.updatedAt.compareTo(a.updatedAt);
      });
    }
    return merged;
  }

  Future<List<Notebook>> _loadNotebooksFromJsonFiles() async {
    try {
      final dir = await _getSubdirectory('notebooks');
      return _loadNotebooksFromDirectory(dir);
    } catch (_) {
      return [];
    }
  }

  Future<List<Notebook>> _loadNotebooksFromDirectory(Directory dir) async {
    try {
      if (!await dir.exists()) return [];
      final entities = await dir.list().toList();
      final files = entities
          .whereType<File>()
          .where((f) => f.path.endsWith('.json') && !f.path.contains('.tmp.'))
          .toList();
      final notebooks = <Notebook>[];
      const int batchSize = 6;
      for (int i = 0; i < files.length; i += batchSize) {
        final end =
            (i + batchSize < files.length) ? i + batchSize : files.length;
        final batch = files.sublist(i, end);
        final decodedBatch = await Future.wait(
          batch.map((file) async {
            try {
              final raw = await file.readAsString();
              if (raw.trim().isEmpty) return null;
              if (raw.length > 48 * 1024) {
                return await compute(_decodeNotebookFromJsonString, raw);
              }
              return _decodeNotebookFromJsonString(raw);
            } catch (_) {
              return null;
            }
          }),
        );
        for (final nb in decodedBatch) {
          if (nb != null) notebooks.add(nb);
        }
      }
      notebooks.sort((a, b) {
        final cmp = b.effectiveOpenedAt.compareTo(a.effectiveOpenedAt);
        if (cmp != 0) return cmp;
        return b.updatedAt.compareTo(a.updatedAt);
      });
      return notebooks;
    } catch (_) {
      return [];
    }
  }

  Future<void> _writeNotebookJsonFile(Notebook notebook) async {
    final file = await _getNotebookFile(notebook.id);
    int totalStrokes = 0;
    for (final page in notebook.pages) {
      totalStrokes += page.strokes.length;
    }
    final String encoded;
    if (notebook.pages.length <= 2 && totalStrokes < 60) {
      encoded = _serializeNotebookToJson(notebook);
    } else {
      String? isolateEncoded;
      try {
        isolateEncoded = await compute(_serializeNotebookToJson, notebook);
      } catch (_) {
        // Dự phòng mã hóa trực tiếp nếu compute/isolate lỗi, tuyệt đối không làm mất bản lưu sổ tay.
        isolateEncoded = null;
      }
      encoded = isolateEncoded ?? _serializeNotebookToJson(notebook);
    }
    await _atomicWriteString(file, encoded, flush: true);
  }

  Future<void> saveNotebook(Notebook notebook) {
    final opSeq = ++_notebookWriteSeq;
    _latestFullSaveSeq[notebook.id] = opSeq;
    return _enqueueNotebookWrite(notebook.id, () async {
      try {
        final latestSeq = _latestFullSaveSeq[notebook.id];
        if (latestSeq != null && latestSeq != opSeq) return;
        if (latestSeq == opSeq) {
          _latestFullSaveSeq.remove(notebook.id);
        }
        final store = await _getSqliteStore();
        bool savedToSqlite = false;
        if (store != null) {
          try {
            await store.upsertFullNotebook(notebook);
            savedToSqlite = true;
          } catch (e) {
            debugPrint(
              '[LocalStorageService] SQLite saveNotebook failed (${notebook.id}), falling back to JSON: $e',
            );
          }
        }
        if (!savedToSqlite) {
          await _writeNotebookJsonFile(notebook);
          await _syncViewportSidecarIfTracked(notebook);
        }
        _scheduleVaultNotebookMirror(notebook);
      } catch (_) {
        // Bỏ qua an toàn nếu thư mục tạm đã bị xóa sớm trong bài kiểm thử.
      }
    });
  }

  Future<void> saveSinglePage(Notebook updatedNotebook, NotePage page) {
    _latestFullSaveSeq.remove(updatedNotebook.id);
    return _enqueueNotebookWrite(updatedNotebook.id, () async {
      try {
        final store = await _getSqliteStore();
        bool savedToSqlite = false;
        if (store != null) {
          try {
            await store.saveSinglePage(updatedNotebook, page);
            savedToSqlite = true;
          } catch (e) {
            debugPrint(
              '[LocalStorageService] SQLite saveSinglePage failed (${updatedNotebook.id}), falling back to JSON: $e',
            );
          }
        }
        if (!savedToSqlite) {
          await _writeNotebookJsonFile(updatedNotebook);
          await _syncViewportSidecarIfTracked(updatedNotebook);
        }
        _scheduleVaultNotebookMirror(updatedNotebook);
      } catch (_) {
        // Bỏ qua an toàn nếu thư mục tạm đã bị xóa sớm trong bài kiểm thử.
      }
    });
  }

  Future<void> appendNotebookPages(
    Notebook updatedNotebook,
    List<NotePage> appendedPages,
  ) {
    if (appendedPages.isEmpty) return Future<void>.value();
    _latestFullSaveSeq.remove(updatedNotebook.id);
    return _enqueueNotebookWrite(updatedNotebook.id, () async {
      try {
        final store = await _getSqliteStore();
        bool savedToSqlite = false;
        if (store != null) {
          try {
            await store.appendPages(updatedNotebook, appendedPages);
            savedToSqlite = true;
          } catch (e) {
            debugPrint(
              '[LocalStorageService] SQLite appendNotebookPages failed (${updatedNotebook.id}), falling back to JSON: $e',
            );
          }
        }
        if (!savedToSqlite) {
          await _writeNotebookJsonFile(updatedNotebook);
          await _syncViewportSidecarIfTracked(updatedNotebook);
        }
        _scheduleVaultNotebookMirror(updatedNotebook);
      } catch (_) {
        // Bỏ qua an toàn nếu thư mục tạm đã bị xóa sớm trong bài kiểm thử.
      }
    });
  }

  Future<void> deleteNotebookPages(
    Notebook updatedNotebook,
    Set<String> deletedPageIds,
  ) {
    if (deletedPageIds.isEmpty) return Future<void>.value();
    _latestFullSaveSeq.remove(updatedNotebook.id);
    return _enqueueNotebookWrite(updatedNotebook.id, () async {
      try {
        final store = await _getSqliteStore();
        bool savedToSqlite = false;
        if (store != null) {
          try {
            await store.deletePages(updatedNotebook, deletedPageIds);
            savedToSqlite = true;
          } catch (e) {
            debugPrint(
              '[LocalStorageService] SQLite deleteNotebookPages failed (${updatedNotebook.id}), falling back to JSON: $e',
            );
          }
        }
        if (!savedToSqlite) {
          await _writeNotebookJsonFile(updatedNotebook);
          await _syncViewportSidecarIfTracked(updatedNotebook);
        }
        _scheduleVaultNotebookMirror(updatedNotebook);
      } catch (_) {
        // Bỏ qua an toàn nếu thư mục tạm đã bị xóa sớm trong bài kiểm thử.
      }
    });
  }

  Future<void> reorderNotebookPages(Notebook updatedNotebook) {
    _latestFullSaveSeq.remove(updatedNotebook.id);
    return _enqueueNotebookWrite(updatedNotebook.id, () async {
      try {
        final store = await _getSqliteStore();
        bool savedToSqlite = false;
        if (store != null) {
          try {
            await store.reorderPages(updatedNotebook);
            savedToSqlite = true;
          } catch (e) {
            debugPrint(
              '[LocalStorageService] SQLite reorderNotebookPages failed (${updatedNotebook.id}), falling back to JSON: $e',
            );
          }
        }
        if (!savedToSqlite) {
          await _writeNotebookJsonFile(updatedNotebook);
          await _syncViewportSidecarIfTracked(updatedNotebook);
        }
        _scheduleVaultNotebookMirror(updatedNotebook);
      } catch (_) {
        // Bỏ qua an toàn nếu thư mục tạm đã bị xóa sớm trong bài kiểm thử.
      }
    });
  }

  Future<void> saveNotebookViewportOnly(Notebook updatedNotebook) {
    _latestFullSaveSeq.remove(updatedNotebook.id);
    return _enqueueNotebookWrite(updatedNotebook.id, () async {
      try {
        final store = await _getSqliteStore();
        if (store != null) {
          try {
            await store.updateNotebookViewportOnly(updatedNotebook);
            return;
          } catch (e) {
            debugPrint(
              '[LocalStorageService] SQLite saveNotebookViewportOnly failed (${updatedNotebook.id}), falling back to JSON: $e',
            );
          }
        }
        await _writeViewportSidecarEntry(updatedNotebook);
      } catch (_) {
        // Bỏ qua an toàn nếu thư mục tạm đã bị xóa sớm trong bài kiểm thử.
      }
    });
  }

  Future<void> saveNotebookMetadataOnly(Notebook updatedNotebook) {
    _latestFullSaveSeq.remove(updatedNotebook.id);
    return _enqueueNotebookWrite(updatedNotebook.id, () async {
      try {
        final store = await _getSqliteStore();
        bool savedToSqlite = false;
        if (store != null) {
          try {
            await store.updateNotebookMetadataOnly(updatedNotebook);
            savedToSqlite = true;
          } catch (e) {
            debugPrint(
              '[LocalStorageService] SQLite saveNotebookMetadataOnly failed (${updatedNotebook.id}), falling back to JSON: $e',
            );
          }
        }
        if (!savedToSqlite) {
          await _writeNotebookJsonFile(updatedNotebook);
          await _syncViewportSidecarIfTracked(updatedNotebook);
        }
        _scheduleVaultNotebookMirror(updatedNotebook);
      } catch (_) {
        // Bỏ qua an toàn nếu thư mục tạm đã bị xóa sớm trong bài kiểm thử.
      }
    });
  }

  Future<void> saveNotebooks(List<Notebook> notebooks) async {
    for (final notebook in notebooks) {
      await saveNotebook(notebook);
    }
  }

  Future<void> deleteNotebookFile(String notebookId) {
    final opSeq = ++_notebookWriteSeq;
    _latestFullSaveSeq[notebookId] = opSeq;
    _pendingVaultTimers.remove(notebookId)?.cancel();
    _pendingVaultNotebooks.remove(notebookId);
    return _enqueueNotebookWrite(notebookId, () async {
      try {
        if (_latestFullSaveSeq[notebookId] == opSeq) {
          _latestFullSaveSeq.remove(notebookId);
        }
        final store = await _getSqliteStore();
        if (store != null) {
          try {
            await store.deleteNotebook(notebookId);
          } catch (e) {
            debugPrint(
              '[LocalStorageService] SQLite deleteNotebook failed ($notebookId): $e',
            );
          }
        }
        final file = await _getNotebookFile(notebookId);
        if (await file.exists()) {
          await file.delete();
        }
        await _removeViewportSidecarEntry(notebookId);
        // Xóa cả bản sao lưu cũ trong notebooks_legacy_backup/ để sổ đã xóa vĩnh viễn không tự hồi sinh.
        final root = await getRootDirectory();
        final backupFile = File(
          '${root.path}${Platform.pathSeparator}notebooks_legacy_backup${Platform.pathSeparator}$notebookId.json',
        );
        if (await backupFile.exists()) {
          await backupFile.delete();
        }
        // Xóa luôn bản sao trong Device Vault để sổ đã xóa vĩnh viễn không tái xuất hiện khi cài lại app.
        _pendingVaultTimers.remove(notebookId)?.cancel();
        _pendingVaultNotebooks.remove(notebookId);
        final vault = _deviceVault;
        if (vault != null) {
          await vault.deleteMirroredNotebook(notebookId);
        }
      } catch (_) {
        // Bỏ qua an toàn nếu tệp hoặc thư mục đã bị xóa trước đó.
      }
    });
  }

  /// Lưu tệp ảnh hoặc PDF được nhập vào thư mục ứng dụng để dùng offline ổn định.
  Future<String> saveImportedFile(
    File sourceFile, {
    String subfolder = 'assets',
  }) async {
    final dir = await _getSubdirectory(subfolder);
    final originalName = sourceFile.uri.pathSegments.isNotEmpty
        ? sourceFile.uri.pathSegments.last
        : 'file';
    final sanitized = originalName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final targetPath =
        '${dir.path}${Platform.pathSeparator}${_uuid.v4()}_$sanitized';
    final copied = await sourceFile.copy(targetPath);
    return copied.path;
  }

  /// Lưu dữ liệu nhị phân (ảnh chụp, trang PDF xuất) vào thư mục ứng dụng.
  Future<String> saveAssetBytes(
    Uint8List bytes,
    String fileName, {
    String subfolder = 'assets',
  }) async {
    final dir = await _getSubdirectory(subfolder);
    final sanitized = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final targetPath =
        '${dir.path}${Platform.pathSeparator}${_uuid.v4()}_$sanitized';
    final file = File(targetPath);
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  Future<Directory> getExportDirectory() => _getSubdirectory('exports');

  /// Dọn dẹp các tệp tài nguyên mồ côi trong `images`, `pdfs`, `audio`, `attachments`
  /// không còn được tham chiếu bởi bất kỳ sổ tay nào (giữ nguyên toàn bộ sổ trong Thùng rác).
  Future<int> cleanupOrphanAssets(
    List<Notebook> allNotebooks, {
    List<String> customStickers = const [],
    List<String> customCovers = const [],
  }) async {
    try {
      final referenced = <String>{};
      void addPath(String? raw) {
        if (raw == null || raw.trim().isEmpty) return;
        referenced.add(File(raw).absolute.path);
      }

      for (final path in customStickers) {
        addPath(path);
      }
      for (final path in customCovers) {
        addPath(path);
      }
      for (final notebook in allNotebooks) {
        addPath(notebook.customCoverImagePath);
        for (final page in notebook.pages) {
          if (page.pdfBackgroundPath != null &&
              page.pdfBackgroundPath!.trim().isNotEmpty) {
            addPath(page.pdfBackgroundPath);
            addPath('${page.pdfBackgroundPath}.thumb.png');
          }
          for (final img in page.imageElements) {
            addPath(img.filePath);
          }
          for (final att in page.attachmentElements) {
            addPath(att.filePath);
          }
          for (final rec in page.audioRecordings) {
            addPath(rec.filePath);
          }
        }
      }

      final root = await getRootDirectory();
      const subfolders = [
        'images',
        'pdfs',
        'pdf_pages',
        'docx_media',
        'audio',
        'attachments',
      ];
      int deletedCount = 0;
      for (final sub in subfolders) {
        final dir = Directory('${root.path}${Platform.pathSeparator}$sub');
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is File) {
            final absPath = entity.absolute.path;
            if (!referenced.contains(absPath)) {
              try {
                await entity.delete();
                deletedCount++;
              } catch (_) {}
            }
          }
        }
      }
      return deletedCount;
    } catch (_) {
      return 0;
    }
  }
}
