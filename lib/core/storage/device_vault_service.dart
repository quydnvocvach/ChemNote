import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../models/drawing_elements.dart';
import '../models/folder.dart';
import '../models/note_page.dart';
import '../models/notebook.dart';
import '../services/hardware_service.dart';
import 'notebook_json_serializer.dart';

Notebook? _decodeVaultNotebookJson(String raw) {
  try {
    if (raw.trim().isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      return Notebook.fromJson(decoded);
    }
  } catch (_) {}
  return null;
}

class VaultRestoreBundle {
  final List<Notebook> notebooks;
  final List<Folder>? folders;
  final List<PenPreset>? favoritePens;
  final Map<String, dynamic>? penPrefs;
  final List<String>? customCovers;
  final List<String>? randomCovers;
  final List<String>? customStickers;
  final int restoredMediaFilesCount;

  const VaultRestoreBundle({
    this.notebooks = const [],
    this.folders,
    this.favoritePens,
    this.penPrefs,
    this.customCovers,
    this.randomCovers,
    this.customStickers,
    this.restoredMediaFilesCount = 0,
  });

  bool get hasAnything =>
      notebooks.isNotEmpty ||
      (folders != null && folders!.isNotEmpty) ||
      (favoritePens != null && favoritePens!.isNotEmpty) ||
      (penPrefs != null && penPrefs!.isNotEmpty) ||
      (customCovers != null && customCovers!.isNotEmpty) ||
      (randomCovers != null && randomCovers!.isNotEmpty) ||
      (customStickers != null && customStickers!.isNotEmpty);
}

/// Kho sao lưu bền vững trên bộ nhớ dùng chung của thiết bị (`/storage/emulated/0/Documents/ChemNote/Vault`).
///
/// Tự động nhân bản sổ tay, thư mục, kho hình nền/ảnh bìa, bút yêu thích và tệp ảnh/PDF nền
/// bằng đường dẫn khả chuyển `vault://<relPath>` để khi người dùng xóa và cài lại ứng dụng,
/// ChemNote tự khôi phục ngay lập tức từ máy mà không cần đợi Google Drive.
class DeviceVaultService {
  static const String _vaultSchemePrefix = 'vault://';

  final Directory? _overrideVaultDir;
  final Future<bool> Function()? _permissionChecker;
  final Future<String?> Function()? _vaultPathResolver;

  final Map<String, Future<void>> _writeChains = {};
  final Map<String, DateTime> _lastMirroredUpdatedAt = {};
  final Set<String> _ensuredNoMediaDirs = <String>{};
  Directory? _cachedVaultDir;
  int _cachedVaultDirCheckedAtMs = 0;
  static const int _vaultDirCacheTtlMs = 30000;
  int _tmpSeq = 0;

  void clearVaultDirectoryCache() {
    _cachedVaultDir = null;
    _cachedVaultDirCheckedAtMs = 0;
    _ensuredNoMediaDirs.clear();
  }

  DeviceVaultService({
    Directory? overrideVaultDir,
    Future<bool> Function()? permissionChecker,
    Future<String?> Function()? vaultPathResolver,
  })  : _overrideVaultDir = overrideVaultDir,
        _permissionChecker = permissionChecker,
        _vaultPathResolver = vaultPathResolver;

  Future<void> _enqueueWrite(
    String key,
    Future<void> Function() task,
  ) {
    return Zone.root.run(() {
      final prev = _writeChains[key] ?? Future<void>.value();
      late final Future<void> next;
      next = prev.catchError((_) {}).then((_) => task()).whenComplete(() {
        if (identical(_writeChains[key], next)) {
          _writeChains.remove(key);
        }
      });
      _writeChains[key] = next;
      return next;
    });
  }

  Future<void> flush() async {
    while (_writeChains.isNotEmpty) {
      await Future.wait(
        _writeChains.values.toList(),
        eagerError: false,
      );
    }
  }

  Future<bool> isAvailable() async {
    final dir = await resolveVaultDirectory();
    return dir != null;
  }

  Future<void> _ensureNoMediaFile(Directory dir) async {
    if (_ensuredNoMediaDirs.contains(dir.path)) return;
    try {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final noMedia = File('${dir.path}${Platform.pathSeparator}.nomedia');
      if (!await noMedia.exists()) {
        await noMedia.writeAsString('', flush: true);
      }
      _ensuredNoMediaDirs.add(dir.path);
    } catch (_) {
      // Bỏ qua an toàn nếu hệ thống tệp chỉ đọc hoặc đang bị khóa tạm thời.
    }
  }

  Future<Directory?> resolveVaultDirectory() async {
    if (_overrideVaultDir != null) {
      try {
        if (!await _overrideVaultDir.exists()) {
          await _overrideVaultDir.create(recursive: true);
        }
        await _ensureNoMediaFile(_overrideVaultDir);
        return _overrideVaultDir;
      } catch (_) {
        return null;
      }
    }
    if (kIsWeb || !Platform.isAndroid) return null;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final cached = _cachedVaultDir;
    if (cached != null && (nowMs - _cachedVaultDirCheckedAtMs) < _vaultDirCacheTtlMs) {
      return cached;
    }
    try {
      final granted = _permissionChecker != null
          ? await _permissionChecker()
          : await HardwareService.instance.hasPersistentVaultPermission();
      if (!granted) {
        _cachedVaultDir = null;
        _cachedVaultDirCheckedAtMs = nowMs;
        return null;
      }
      final rawPath = _vaultPathResolver != null
          ? await _vaultPathResolver()
          : await HardwareService.instance.getPersistentVaultRootPath();
      if (rawPath == null || rawPath.trim().isEmpty) {
        _cachedVaultDir = null;
        _cachedVaultDirCheckedAtMs = nowMs;
        return null;
      }
      final dir = Directory(rawPath.trim());
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      await _ensureNoMediaFile(dir);
      _cachedVaultDir = dir;
      _cachedVaultDirCheckedAtMs = nowMs;
      return dir;
    } catch (_) {
      return null;
    }
  }

  Future<void> _atomicWriteString(File target, String content) async {
    final parent = target.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final tmp = File(
      '${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}.${++_tmpSeq}',
    );
    try {
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      try {
        await target.writeAsString(content, flush: true);
      } finally {
        try {
          if (await tmp.exists()) {
            await tmp.delete();
          }
        } catch (_) {}
      }
    }
  }

  static String _normalizeSlashes(String raw) => raw.replaceAll('\\', '/');

  static String _fnv1aHex(String input) {
    int hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static String _sanitizeFileName(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'asset' : cleaned;
  }

  static String? _sanitizeRelPath(String rawRel) {
    final normalized = _normalizeSlashes(rawRel).trim();
    if (normalized.isEmpty) return null;
    final parts = normalized
        .split('/')
        .where((p) => p.isNotEmpty && p != '.')
        .toList();
    if (parts.isEmpty) return null;
    for (final part in parts) {
      if (part == '..') return null;
    }
    return parts.join('/');
  }

  Future<bool> _copyFileIfChanged(File src, File dst) async {
    if (!await src.exists()) return false;
    final srcLen = await src.length();
    if (await dst.exists()) {
      final dstLen = await dst.length();
      if (dstLen == srcLen) return false;
    }
    if (!await dst.parent.exists()) {
      await dst.parent.create(recursive: true);
    }
    await src.copy(dst.path);
    return true;
  }

  /// Chuyển đường dẫn tệp cục bộ sang token khả chuyển `vault://<relPath>`
  /// đồng thời sao chép tăng dần tệp nhị phân sang `<vaultDir>/media/<relPath>`.
  Future<String> _mirrorMediaPath(
    String rawPath,
    Directory localRoot,
    Directory vaultDir,
  ) async {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return rawPath;
    if (trimmed.startsWith(_vaultSchemePrefix)) return trimmed;

    final srcFile = File(trimmed);
    final absSrc = _normalizeSlashes(srcFile.absolute.path);
    final absRoot = _normalizeSlashes(localRoot.absolute.path);
    final rootPrefix = absRoot.endsWith('/') ? absRoot : '$absRoot/';

    String? relPath;
    if (absSrc.startsWith(rootPrefix)) {
      relPath = _sanitizeRelPath(absSrc.substring(rootPrefix.length));
    } else if (Platform.isWindows &&
        absSrc.toLowerCase().startsWith(rootPrefix.toLowerCase())) {
      relPath = _sanitizeRelPath(absSrc.substring(rootPrefix.length));
    } else {
      final segments = absSrc.split('/').where((s) => s.isNotEmpty).toList();
      final baseName =
          segments.isNotEmpty ? _sanitizeFileName(segments.last) : 'asset';
      relPath = 'external/${_fnv1aHex(absSrc)}_$baseName';
    }

    if (relPath == null) return rawPath;

    if (await srcFile.exists()) {
      final mediaDir = Directory(
        '${vaultDir.path}${Platform.pathSeparator}media',
      );
      await _ensureNoMediaFile(mediaDir);
      final dstFile = File(
        '${mediaDir.path}${Platform.pathSeparator}${relPath.replaceAll('/', Platform.pathSeparator)}',
      );
      try {
        await _copyFileIfChanged(srcFile, dstFile);
      } catch (_) {}
      return '$_vaultSchemePrefix$relPath';
    }

    // Nếu tệp đã từng tồn tại trong Vault thì vẫn giữ token khả chuyển.
    final existingInVault = File(
      '${vaultDir.path}${Platform.pathSeparator}media${Platform.pathSeparator}${relPath.replaceAll('/', Platform.pathSeparator)}',
    );
    if (await existingInVault.exists()) {
      return '$_vaultSchemePrefix$relPath';
    }
    return rawPath;
  }

  /// Chuyển token `vault://<relPath>` về đường dẫn cục bộ `<localRoot>/<relPath>`
  /// và sao chép tệp từ `<vaultDir>/media/<relPath>` sang máy nếu chưa có.
  Future<({String path, bool copied})> _restoreMediaPath(
    String rawPath,
    Directory localRoot,
    Directory vaultDir,
  ) async {
    final trimmed = rawPath.trim();
    if (!trimmed.startsWith(_vaultSchemePrefix)) {
      return (path: rawPath, copied: false);
    }
    final relPath = _sanitizeRelPath(
      trimmed.substring(_vaultSchemePrefix.length),
    );
    if (relPath == null) {
      return (path: rawPath, copied: false);
    }
    final nativeRel = relPath.replaceAll('/', Platform.pathSeparator);
    final vaultFile = File(
      '${vaultDir.path}${Platform.pathSeparator}media${Platform.pathSeparator}$nativeRel',
    );
    final localFile = File(
      '${localRoot.path}${Platform.pathSeparator}$nativeRel',
    );
    bool copied = false;
    try {
      if (await vaultFile.exists()) {
        copied = await _copyFileIfChanged(vaultFile, localFile);
      }
    } catch (_) {}
    return (path: localFile.path, copied: copied);
  }

  Future<Notebook> _rewriteNotebookForVault(
    Notebook notebook,
    Directory localRoot,
    Directory vaultDir,
  ) async {
    String? nextCover = notebook.customCoverImagePath;
    if (nextCover != null && nextCover.trim().isNotEmpty) {
      nextCover = await _mirrorMediaPath(nextCover, localRoot, vaultDir);
    }

    bool anyPageChanged = false;
    final rewrittenPages = <NotePage>[];
    for (final page in notebook.pages) {
      bool pageChanged = false;
      String? nextPdf = page.pdfBackgroundPath;
      if (nextPdf != null && nextPdf.trim().isNotEmpty) {
        final origPdf = nextPdf.trim();
        nextPdf = await _mirrorMediaPath(origPdf, localRoot, vaultDir);
        if (nextPdf != page.pdfBackgroundPath) {
          pageChanged = true;
        }
        // Sao lưu thêm ảnh thumbnail phụ `.thumb.png` nếu có.
        if (!origPdf.startsWith(_vaultSchemePrefix)) {
          final thumbFile = File('$origPdf.thumb.png');
          if (await thumbFile.exists()) {
            await _mirrorMediaPath(thumbFile.path, localRoot, vaultDir);
          }
        }
      }

      List<ImageElement> nextImages = page.imageElements;
      if (page.imageElements.isNotEmpty) {
        bool listChanged = false;
        final updated = <ImageElement>[];
        for (final img in page.imageElements) {
          final mirrored =
              await _mirrorMediaPath(img.filePath, localRoot, vaultDir);
          if (mirrored != img.filePath) {
            listChanged = true;
            updated.add(img.copyWith(filePath: mirrored));
          } else {
            updated.add(img);
          }
        }
        if (listChanged) {
          nextImages = updated;
          pageChanged = true;
        }
      }

      List<AudioRecording> nextAudios = page.audioRecordings;
      if (page.audioRecordings.isNotEmpty) {
        bool listChanged = false;
        final updated = <AudioRecording>[];
        for (final rec in page.audioRecordings) {
          final mirrored =
              await _mirrorMediaPath(rec.filePath, localRoot, vaultDir);
          if (mirrored != rec.filePath) {
            listChanged = true;
            updated.add(rec.copyWith(filePath: mirrored));
          } else {
            updated.add(rec);
          }
        }
        if (listChanged) {
          nextAudios = updated;
          pageChanged = true;
        }
      }

      List<AttachmentElement> nextAttachments = page.attachmentElements;
      if (page.attachmentElements.isNotEmpty) {
        bool listChanged = false;
        final updated = <AttachmentElement>[];
        for (final att in page.attachmentElements) {
          final mirrored =
              await _mirrorMediaPath(att.filePath, localRoot, vaultDir);
          if (mirrored != att.filePath) {
            listChanged = true;
            updated.add(att.copyWith(filePath: mirrored));
          } else {
            updated.add(att);
          }
        }
        if (listChanged) {
          nextAttachments = updated;
          pageChanged = true;
        }
      }

      if (!pageChanged) {
        rewrittenPages.add(page);
      } else {
        anyPageChanged = true;
        rewrittenPages.add(
          page.copyWith(
            pdfBackgroundPath: nextPdf,
            imageElements: nextImages,
            audioRecordings: nextAudios,
            attachmentElements: nextAttachments,
          ),
        );
      }
    }

    if (!anyPageChanged && nextCover == notebook.customCoverImagePath) {
      return notebook;
    }

    return notebook.copyWith(
      customCoverImagePath: nextCover,
      pages: rewrittenPages,
    );
  }

  Future<({Notebook notebook, int copiedCount})> _restoreNotebookFromVault(
    Notebook notebook,
    Directory localRoot,
    Directory vaultDir,
  ) async {
    int copiedCount = 0;
    String? nextCover = notebook.customCoverImagePath;
    if (nextCover != null && nextCover.trim().isNotEmpty) {
      final restored =
          await _restoreMediaPath(nextCover, localRoot, vaultDir);
      nextCover = restored.path;
      if (restored.copied) copiedCount++;
    }

    final restoredPages = <NotePage>[];
    for (final page in notebook.pages) {
      String? nextPdf = page.pdfBackgroundPath;
      if (nextPdf != null && nextPdf.trim().isNotEmpty) {
        final origToken = nextPdf.trim();
        final restored =
            await _restoreMediaPath(origToken, localRoot, vaultDir);
        nextPdf = restored.path;
        if (restored.copied) copiedCount++;
        if (origToken.startsWith(_vaultSchemePrefix)) {
          final thumbRes = await _restoreMediaPath(
            '$origToken.thumb.png',
            localRoot,
            vaultDir,
          );
          if (thumbRes.copied) copiedCount++;
        }
      }

      List<ImageElement> nextImages = page.imageElements;
      if (page.imageElements.isNotEmpty) {
        nextImages = <ImageElement>[];
        for (final img in page.imageElements) {
          final restored =
              await _restoreMediaPath(img.filePath, localRoot, vaultDir);
          if (restored.copied) copiedCount++;
          nextImages.add(
            restored.path == img.filePath
                ? img
                : img.copyWith(filePath: restored.path),
          );
        }
      }

      List<AudioRecording> nextAudios = page.audioRecordings;
      if (page.audioRecordings.isNotEmpty) {
        nextAudios = <AudioRecording>[];
        for (final rec in page.audioRecordings) {
          final restored =
              await _restoreMediaPath(rec.filePath, localRoot, vaultDir);
          if (restored.copied) copiedCount++;
          nextAudios.add(
            restored.path == rec.filePath
                ? rec
                : rec.copyWith(filePath: restored.path),
          );
        }
      }

      List<AttachmentElement> nextAttachments = page.attachmentElements;
      if (page.attachmentElements.isNotEmpty) {
        nextAttachments = <AttachmentElement>[];
        for (final att in page.attachmentElements) {
          final restored =
              await _restoreMediaPath(att.filePath, localRoot, vaultDir);
          if (restored.copied) copiedCount++;
          nextAttachments.add(
            restored.path == att.filePath
                ? att
                : att.copyWith(filePath: restored.path),
          );
        }
      }

      restoredPages.add(
        page.copyWith(
          pdfBackgroundPath: nextPdf,
          imageElements: nextImages,
          audioRecordings: nextAudios,
          attachmentElements: nextAttachments,
        ),
      );
    }

    return (
      notebook: notebook.copyWith(
        customCoverImagePath: nextCover,
        pages: restoredPages,
      ),
      copiedCount: copiedCount,
    );
  }

  Future<void> mirrorNotebook(
    Notebook notebook,
    Directory localRoot, {
    bool force = false,
  }) {
    return _enqueueWrite('nb_${notebook.id}', () async {
      try {
        final vaultDir = await resolveVaultDirectory();
        if (vaultDir == null) return;
        final target = File(
          '${vaultDir.path}${Platform.pathSeparator}notebooks${Platform.pathSeparator}${notebook.id}.json',
        );
        if (!force && await target.exists()) {
          final lastMirrored = _lastMirroredUpdatedAt[notebook.id];
          if (lastMirrored != null) {
            if (!notebook.updatedAt.isAfter(lastMirrored)) {
              return;
            }
          } else {
            final stat = await target.stat();
            if (stat.modified.isAfter(
              notebook.updatedAt.add(const Duration(seconds: 2)),
            )) {
              _lastMirroredUpdatedAt[notebook.id] = notebook.updatedAt;
              return;
            }
          }
        }
        final portable = await _rewriteNotebookForVault(
          notebook,
          localRoot,
          vaultDir,
        );
        await NotebookJsonSerializer.writeNotebookAtomic(
          target,
          portable,
          flush: true,
          tmpSeq: ++_tmpSeq,
        );
        _lastMirroredUpdatedAt[notebook.id] = notebook.updatedAt;
      } catch (e) {
        debugPrint(
          '[DeviceVaultService] mirrorNotebook(${notebook.id}) skipped: $e',
        );
      }
    });
  }

  Future<void> deleteMirroredNotebook(String notebookId) {
    _lastMirroredUpdatedAt.remove(notebookId);
    return _enqueueWrite('nb_$notebookId', () async {
      try {
        _lastMirroredUpdatedAt.remove(notebookId);
        final vaultDir = await resolveVaultDirectory();
        if (vaultDir == null) return;
        final target = File(
          '${vaultDir.path}${Platform.pathSeparator}notebooks${Platform.pathSeparator}$notebookId.json',
        );
        if (await target.exists()) {
          await target.delete();
        }
      } catch (e) {
        debugPrint(
          '[DeviceVaultService] deleteMirroredNotebook($notebookId) skipped: $e',
        );
      }
    });
  }

  Future<void> mirrorSidecarJson(
    String fileName,
    Object payload,
    Directory localRoot, {
    bool rewritePaths = false,
  }) {
    return _enqueueWrite('sidecar_$fileName', () async {
      try {
        final vaultDir = await resolveVaultDirectory();
        if (vaultDir == null) return;
        Object toEncode = payload;
        if (rewritePaths && payload is List) {
          final rewritten = <String>[];
          for (final item in payload) {
            if (item is String && item.trim().isNotEmpty) {
              rewritten.add(
                await _mirrorMediaPath(item, localRoot, vaultDir),
              );
            }
          }
          toEncode = rewritten;
        }
        final target = File(
          '${vaultDir.path}${Platform.pathSeparator}$fileName',
        );
        await _atomicWriteString(target, jsonEncode(toEncode));
      } catch (e) {
        debugPrint(
          '[DeviceVaultService] mirrorSidecarJson($fileName) skipped: $e',
        );
      }
    });
  }

  Future<void> mirrorBookContent(String bookId, Map<String, dynamic> data) {
    final safeId = _sanitizeFileName(bookId.trim());
    if (safeId.isEmpty) return Future<void>.value();
    return _enqueueWrite('book_$safeId', () async {
      try {
        final vaultDir = await resolveVaultDirectory();
        if (vaultDir == null) return;
        final target = File(
          '${vaultDir.path}${Platform.pathSeparator}books_content${Platform.pathSeparator}$safeId.json',
        );
        await _atomicWriteString(target, jsonEncode(data));
      } catch (e) {
        debugPrint(
          '[DeviceVaultService] mirrorBookContent($bookId) skipped: $e',
        );
      }
    });
  }

  Future<void> deleteMirroredBookContent(String bookId) {
    final safeId = _sanitizeFileName(bookId.trim());
    if (safeId.isEmpty) return Future<void>.value();
    return _enqueueWrite('book_$safeId', () async {
      try {
        final vaultDir = await resolveVaultDirectory();
        if (vaultDir == null) return;
        final target = File(
          '${vaultDir.path}${Platform.pathSeparator}books_content${Platform.pathSeparator}$safeId.json',
        );
        if (await target.exists()) {
          await target.delete();
        }
      } catch (_) {}
    });
  }

  Future<List<String>?> _restorePathListSidecar(
    String fileName,
    Directory localRoot,
    Directory vaultDir,
    void Function() onFileCopied,
  ) async {
    final file = File('${vaultDir.path}${Platform.pathSeparator}$fileName');
    if (!await file.exists()) return null;
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final restored = <String>[];
      for (final item in decoded) {
        if (item is String && item.trim().isNotEmpty) {
          final res = await _restoreMediaPath(item, localRoot, vaultDir);
          if (res.copied) onFileCopied();
          if (await File(res.path).exists()) {
            restored.add(res.path);
          }
        }
      }
      return restored;
    } catch (_) {
      return null;
    }
  }

  Future<VaultRestoreBundle?> loadAndRestoreMissingToLocal(
    Directory localRoot, {
    required Set<String> existingNotebookIds,
    required bool restoreSidecars,
  }) async {
    final vaultDir = await resolveVaultDirectory();
    if (vaultDir == null) return null;

    int restoredMediaCount = 0;
    final restoredNotebooks = <Notebook>[];

    // 1. Khôi phục các sổ tay còn thiếu từ Vault/notebooks/*.json.
    final vaultNbDir = Directory(
      '${vaultDir.path}${Platform.pathSeparator}notebooks',
    );
    if (await vaultNbDir.exists()) {
      final entities = await vaultNbDir.list().toList();
      final files = entities
          .whereType<File>()
          .where((f) => f.path.endsWith('.json') && !f.path.contains('.tmp.'))
          .toList();
      for (final file in files) {
        try {
          final raw = await file.readAsString();
          if (raw.trim().isEmpty) continue;
          final Notebook? parsed;
          if (!kIsWeb && raw.length >= 65536) {
            Notebook? isolated;
            try {
              isolated =
                  await Isolate.run(() => _decodeVaultNotebookJson(raw));
            } catch (_) {
              isolated = _decodeVaultNotebookJson(raw);
            }
            parsed = isolated;
          } else {
            parsed = _decodeVaultNotebookJson(raw);
          }
          if (parsed == null || existingNotebookIds.contains(parsed.id)) {
            continue;
          }
          final restored = await _restoreNotebookFromVault(
            parsed,
            localRoot,
            vaultDir,
          );
          restoredMediaCount += restored.copiedCount;
          restoredNotebooks.add(restored.notebook);
        } catch (e) {
          debugPrint(
            '[DeviceVaultService] Failed restoring ${file.path}: $e',
          );
        }
      }
    }

    // 2. Khôi phục tệp books_content/*.json nếu cục bộ chưa có.
    final vaultBooksDir = Directory(
      '${vaultDir.path}${Platform.pathSeparator}books_content',
    );
    if (await vaultBooksDir.exists()) {
      final localBooksDir = Directory(
        '${localRoot.path}${Platform.pathSeparator}books_content',
      );
      try {
        final entities = await vaultBooksDir.list().toList();
        for (final entity in entities.whereType<File>()) {
          if (!entity.path.endsWith('.json') || entity.path.contains('.tmp.')) {
            continue;
          }
          final name = entity.uri.pathSegments.isNotEmpty
              ? entity.uri.pathSegments.last
              : '';
          if (name.isEmpty) continue;
          final dst = File(
            '${localBooksDir.path}${Platform.pathSeparator}$name',
          );
          if (!await dst.exists()) {
            if (await _copyFileIfChanged(entity, dst)) {
              restoredMediaCount++;
            }
          }
        }
      } catch (_) {}
    }

    List<Folder>? folders;
    List<PenPreset>? favoritePens;
    Map<String, dynamic>? penPrefs;
    List<String>? customCovers;
    List<String>? randomCovers;
    List<String>? customStickers;

    // 3. Khôi phục cấu hình, thư mục, bút yêu thích và kho ảnh bìa / hình dán.
    if (restoreSidecars) {
      try {
        final foldersFile = File(
          '${vaultDir.path}${Platform.pathSeparator}folders.json',
        );
        if (await foldersFile.exists()) {
          final raw = await foldersFile.readAsString();
          if (raw.trim().isNotEmpty) {
            final decoded = jsonDecode(raw) as List<dynamic>;
            folders = decoded
                .map((e) => Folder.fromJson(e as Map<String, dynamic>))
                .toList();
          }
        }
      } catch (_) {}

      try {
        final pensFile = File(
          '${vaultDir.path}${Platform.pathSeparator}favorite_pens.json',
        );
        if (await pensFile.exists()) {
          final raw = await pensFile.readAsString();
          if (raw.trim().isNotEmpty) {
            final decoded = jsonDecode(raw) as List<dynamic>;
            favoritePens = decoded
                .map((e) => PenPreset.fromJson(e as Map<String, dynamic>))
                .toList();
          }
        }
      } catch (_) {}

      try {
        final prefsFile = File(
          '${vaultDir.path}${Platform.pathSeparator}pen_prefs.json',
        );
        if (await prefsFile.exists()) {
          final raw = await prefsFile.readAsString();
          if (raw.trim().isNotEmpty) {
            final decoded = jsonDecode(raw);
            if (decoded is Map<String, dynamic>) {
              penPrefs = decoded;
            }
          }
        }
      } catch (_) {}

      customCovers = await _restorePathListSidecar(
        'custom_covers.json',
        localRoot,
        vaultDir,
        () => restoredMediaCount++,
      );
      randomCovers = await _restorePathListSidecar(
        'random_covers.json',
        localRoot,
        vaultDir,
        () => restoredMediaCount++,
      );
      customStickers = await _restorePathListSidecar(
        'custom_stickers.json',
        localRoot,
        vaultDir,
        () => restoredMediaCount++,
      );
    }

    restoredNotebooks.sort((a, b) {
      final cmp = b.effectiveOpenedAt.compareTo(a.effectiveOpenedAt);
      if (cmp != 0) return cmp;
      return b.updatedAt.compareTo(a.updatedAt);
    });

    final bundle = VaultRestoreBundle(
      notebooks: restoredNotebooks,
      folders: folders,
      favoritePens: favoritePens,
      penPrefs: penPrefs,
      customCovers: customCovers,
      randomCovers: randomCovers,
      customStickers: customStickers,
      restoredMediaFilesCount: restoredMediaCount,
    );
    return bundle.hasAnything ? bundle : null;
  }
}
