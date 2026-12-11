import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../models/drawing_elements.dart';
import '../models/note_page.dart';
import '../models/notebook.dart';

SyncStatus _parseSyncStatus(Object? raw) {
  if (raw is String) {
    for (final value in SyncStatus.values) {
      if (value.name == raw) return value;
    }
  } else if (raw is int && raw >= 0 && raw < SyncStatus.values.length) {
    return SyncStatus.values[raw];
  }
  return SyncStatus.localOnly;
}

bool _intToBool(Object? raw, {bool defaultValue = false}) {
  if (raw is bool) return raw;
  if (raw is num) return raw.toInt() != 0;
  return defaultValue;
}

int _boolToInt(bool value) => value ? 1 : 0;

DateTime? _parseDateTimeOrNull(Object? raw) {
  if (raw is String && raw.isNotEmpty) {
    return DateTime.tryParse(raw);
  }
  return null;
}

/// Kho lưu trữ sổ tay và trang ghi chú bằng SQLite 3 (WAL mode, tách từng trang).
///
/// Mỗi `NotePage` được lưu thành 1 dòng riêng trong bảng `note_pages` với khóa ngoại
/// `ON DELETE CASCADE` trỏ tới bảng `notebooks`, giúp lưu 1 trang đang vẽ chỉ mất <2ms,
/// đọc theo lô giới hạn dung lượng (tránh hoàn toàn lỗi tràn CursorWindow 2MB trên Android),
/// nối trang PDF nguyên tử và cập nhật viewport/metadata mà không bao giờ đụng vào `note_pages`.
class SqliteNotebookStore {
  static const int _schemaVersion = 1;
  static const int _maxBatchBytes = 450 * 1024;
  static const int _maxBatchPages = 16;
  static const int _oversizedPageCharThreshold = 150000;
  static const int _largePageSubstrChars = 120000;
  static const int _insertBatchMaxPages = 8;
  static const int _insertBatchMaxChars = 256 * 1024;

  static const String _createNotebooksTableSql = '''
CREATE TABLE notebooks (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  folder_id TEXT,
  cover_style TEXT NOT NULL,
  cover_color_value INTEGER NOT NULL,
  default_template TEXT NOT NULL,
  default_paper_color TEXT NOT NULL,
  default_orientation_landscape INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  last_opened_at TEXT,
  sync_status TEXT NOT NULL,
  drive_file_id TEXT,
  drive_pdf_file_id TEXT,
  is_favorite INTEGER NOT NULL DEFAULT 0,
  is_locked INTEGER NOT NULL DEFAULT 0,
  pin_code TEXT,
  is_trashed INTEGER NOT NULL DEFAULT 0,
  trashed_at TEXT,
  is_whiteboard INTEGER NOT NULL DEFAULT 0,
  is_book INTEGER NOT NULL DEFAULT 0,
  book_author TEXT,
  custom_cover_image_path TEXT,
  use_first_page_as_cover INTEGER NOT NULL DEFAULT 0,
  last_page_index INTEGER NOT NULL DEFAULT 0,
  last_scroll_offset_x REAL,
  last_scroll_offset_y REAL,
  last_zoom_scale REAL,
  book_total_pages INTEGER
)
''';

  static const String _createNotePagesTableSql = '''
CREATE TABLE note_pages (
  id TEXT PRIMARY KEY,
  notebook_id TEXT NOT NULL,
  page_index INTEGER NOT NULL,
  updated_at TEXT NOT NULL,
  is_bookmarked INTEGER NOT NULL DEFAULT 0,
  pdf_background_path TEXT,
  page_json TEXT NOT NULL,
  FOREIGN KEY (notebook_id) REFERENCES notebooks(id) ON DELETE CASCADE
)
''';

  static const String _createNotePagesIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_note_pages_nb_idx
  ON note_pages(notebook_id, page_index)
''';

  final String dbPath;
  final DatabaseFactory? databaseFactoryOverride;

  Database? _db;
  Future<Database>? _openFuture;

  SqliteNotebookStore({
    required this.dbPath,
    this.databaseFactoryOverride,
  });

  bool get isOpen => _db != null && _db!.isOpen;

  Future<Database> open() {
    final existing = _db;
    if (existing != null && existing.isOpen) {
      return Future<Database>.value(existing);
    }
    final inflight = _openFuture;
    if (inflight != null) {
      return inflight;
    }
    final future = _openInternal();
    _openFuture = future;
    return future;
  }

  Future<Database> _openInternal() async {
    try {
      final parentDir = File(dbPath).parent;
      if (!await parentDir.exists()) {
        await parentDir.create(recursive: true);
      }
      final factory = databaseFactoryOverride ?? databaseFactory;
      final db = await factory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: _schemaVersion,
          onConfigure: (db) async {
            try {
              await db.execute('PRAGMA foreign_keys = ON');
            } catch (_) {}
          },
          onOpen: (db) async {
            // Chạy từng PRAGMA trong try/catch riêng bằng rawQuery ngoài transaction
            // để tương thích an toàn trên mọi bản SQLite Android & Huawei HarmonyOS.
            try {
              await db.rawQuery('PRAGMA journal_mode = WAL');
            } catch (_) {}
            try {
              await db.rawQuery('PRAGMA synchronous = NORMAL');
            } catch (_) {}
            try {
              await db.rawQuery('PRAGMA temp_store = MEMORY');
            } catch (_) {}
            try {
              await db.rawQuery('PRAGMA busy_timeout = 5000');
            } catch (_) {}
          },
          onCreate: (db, version) async {
            await db.execute(_createNotebooksTableSql);
            await db.execute(_createNotePagesTableSql);
            await db.execute(_createNotePagesIndexSql);
          },
        ),
      );
      _db = db;
      return db;
    } catch (_) {
      _openFuture = null;
      rethrow;
    }
  }

  Map<String, Object?> _notebookToRow(Notebook notebook) {
    return <String, Object?>{
      'id': notebook.id,
      'title': notebook.title,
      'folder_id': notebook.folderId,
      'cover_style': notebook.coverStyle,
      'cover_color_value': notebook.coverColorValue,
      'default_template': notebook.defaultTemplate.name,
      'default_paper_color': notebook.defaultPaperColor.name,
      'default_orientation_landscape':
          _boolToInt(notebook.defaultOrientationLandscape),
      'created_at': notebook.createdAt.toIso8601String(),
      'updated_at': notebook.updatedAt.toIso8601String(),
      'last_opened_at': notebook.lastOpenedAt?.toIso8601String(),
      'sync_status': notebook.syncStatus.name,
      'drive_file_id': notebook.driveFileId,
      'drive_pdf_file_id': notebook.drivePdfFileId,
      'is_favorite': _boolToInt(notebook.isFavorite),
      'is_locked': _boolToInt(notebook.isLocked),
      'pin_code': notebook.pinCode,
      'is_trashed': _boolToInt(notebook.isTrashed),
      'trashed_at': notebook.trashedAt?.toIso8601String(),
      'is_whiteboard': _boolToInt(notebook.isWhiteboard),
      'is_book': _boolToInt(notebook.isBook),
      'book_author': notebook.bookAuthor,
      'custom_cover_image_path': notebook.customCoverImagePath,
      'use_first_page_as_cover': _boolToInt(notebook.useFirstPageAsCover),
      'last_page_index': notebook.lastPageIndex,
      'last_scroll_offset_x': notebook.lastScrollOffsetX,
      'last_scroll_offset_y': notebook.lastScrollOffsetY,
      'last_zoom_scale': notebook.lastZoomScale,
      'book_total_pages': notebook.bookTotalPages,
    };
  }

  Map<String, Object?> _pageToRow(
    String notebookId,
    NotePage page, {
    int? indexOverride,
  }) {
    final effectiveIndex = indexOverride ?? page.index;
    final normalizedPage = page.index == effectiveIndex
        ? page
        : page.copyWith(index: effectiveIndex);
    return <String, Object?>{
      'id': normalizedPage.id,
      'notebook_id': notebookId,
      'page_index': effectiveIndex,
      'updated_at': normalizedPage.updatedAt.toIso8601String(),
      'is_bookmarked': _boolToInt(normalizedPage.isBookmarked),
      'pdf_background_path': normalizedPage.pdfBackgroundPath,
      'page_json': jsonEncode(normalizedPage.toJson()),
    };
  }

  Notebook _rowToNotebook(
    Map<String, Object?> row,
    List<NotePage> pages,
  ) {
    final now = DateTime.now();
    return Notebook(
      id: row['id'] as String,
      title: row['title'] as String? ?? 'Sổ tay mới',
      folderId: row['folder_id'] as String?,
      coverStyle: row['cover_style'] as String? ?? 'classic',
      coverColorValue:
          (row['cover_color_value'] as num?)?.toInt() ?? 0xFF2B4C7E,
      defaultTemplate: paperTemplateFromJson(row['default_template']),
      defaultPaperColor: paperColorFromJson(row['default_paper_color']),
      defaultOrientationLandscape: _intToBool(
        row['default_orientation_landscape'],
      ),
      pages: pages,
      createdAt: _parseDateTimeOrNull(row['created_at']) ?? now,
      updatedAt: _parseDateTimeOrNull(row['updated_at']) ?? now,
      lastOpenedAt: _parseDateTimeOrNull(row['last_opened_at']),
      syncStatus: _parseSyncStatus(row['sync_status']),
      driveFileId: row['drive_file_id'] as String?,
      drivePdfFileId: row['drive_pdf_file_id'] as String?,
      isFavorite: _intToBool(row['is_favorite']),
      isLocked: _intToBool(row['is_locked']),
      pinCode: row['pin_code'] as String?,
      isTrashed: _intToBool(row['is_trashed']),
      trashedAt: _parseDateTimeOrNull(row['trashed_at']),
      isWhiteboard: _intToBool(row['is_whiteboard']),
      isBook: _intToBool(row['is_book']),
      bookAuthor: row['book_author'] as String?,
      customCoverImagePath: row['custom_cover_image_path'] as String?,
      useFirstPageAsCover: _intToBool(row['use_first_page_as_cover']),
      lastPageIndex: (row['last_page_index'] as num?)?.toInt() ?? 0,
      lastScrollOffsetX: (row['last_scroll_offset_x'] as num?)?.toDouble(),
      lastScrollOffsetY: (row['last_scroll_offset_y'] as num?)?.toDouble(),
      lastZoomScale: (row['last_zoom_scale'] as num?)?.toDouble(),
      bookTotalPages: (row['book_total_pages'] as num?)?.toInt(),
    );
  }

  /// Cập nhật hoặc chèn dòng `notebooks` mà KHÔNG dùng `INSERT OR REPLACE`
  /// (vì `INSERT OR REPLACE` kích hoạt `DELETE` + `ON DELETE CASCADE` lên `note_pages`!).
  Future<void> _upsertNotebookRowSafe(
    Transaction txn,
    Notebook notebook,
  ) async {
    final row = _notebookToRow(notebook);
    final updateValues = Map<String, Object?>.from(row)..remove('id');
    final updated = await txn.update(
      'notebooks',
      updateValues,
      where: 'id = ?',
      whereArgs: [notebook.id],
    );
    if (updated == 0) {
      await txn.insert('notebooks', row);
    }
  }

  /// Chèn danh sách `NotePage` theo từng lô nhỏ (tối đa 8 trang hoặc 256 KB/lô)
  /// để tránh vượt giới hạn IPC Binder trên Android khi lưu sổ tay lớn.
  Future<void> _insertPagesChunked(
    Transaction txn,
    String notebookId,
    List<NotePage> pages, {
    int? startIndexOverride,
  }) async {
    if (pages.isEmpty) return;
    Batch batch = txn.batch();
    int batchCount = 0;
    int batchChars = 0;

    for (int i = 0; i < pages.length; i++) {
      final int? idxOverride =
          startIndexOverride != null ? startIndexOverride + i : null;
      final row = _pageToRow(notebookId, pages[i], indexOverride: idxOverride);
      final int rowChars = (row['page_json'] as String).length;
      if (batchCount > 0 &&
          (batchCount >= _insertBatchMaxPages ||
              batchChars + rowChars >= _insertBatchMaxChars)) {
        await batch.commit(noResult: true);
        batch = txn.batch();
        batchCount = 0;
        batchChars = 0;
      }
      batch.insert(
        'note_pages',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      batchCount++;
      batchChars += rowChars;
      if (batchCount >= _insertBatchMaxPages ||
          batchChars >= _insertBatchMaxChars) {
        await batch.commit(noResult: true);
        batch = txn.batch();
        batchCount = 0;
        batchChars = 0;
      }
    }

    if (batchCount > 0) {
      await batch.commit(noResult: true);
    }
  }

  /// Đọc từng lát 120.000 ký tự Unicode (`SUBSTR` 1-indexed) cho các trang rất lớn (>450 KB)
  /// để không bao giờ vượt giới hạn CursorWindow 2 MB của Android SQLite.
  Future<String?> _readLargePageJson(
    Database db,
    String pageId,
    int charLen,
  ) async {
    if (charLen <= 0) return null;
    final buffer = StringBuffer();
    int pos = 1;
    while (pos <= charLen) {
      final rows = await db.rawQuery(
        'SELECT SUBSTR(page_json, ?, ?) AS chunk FROM note_pages WHERE id = ?',
        [pos, _largePageSubstrChars, pageId],
      );
      if (rows.isEmpty) break;
      final chunk = rows.first['chunk'] as String?;
      if (chunk == null || chunk.isEmpty) break;
      buffer.write(chunk);
      final int codePointsRead = chunk.runes.length;
      if (codePointsRead <= 0) break;
      pos += codePointsRead;
    }
    return buffer.isEmpty ? null : buffer.toString();
  }

  NotePage? _decodePageJson(String? rawJson, int dbIndex) {
    if (rawJson == null || rawJson.isEmpty) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final parsed = NotePage.fromJson(decoded);
      return parsed.index == dbIndex
          ? parsed
          : parsed.copyWith(index: dbIndex);
    } catch (_) {
      return null;
    }
  }

  Future<bool> hasNotebook(String notebookId) async {
    final db = await open();
    final rows = await db.query(
      'notebooks',
      columns: const ['id'],
      where: 'id = ?',
      whereArgs: [notebookId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<Set<String>> listNotebookIds() async {
    final db = await open();
    final rows = await db.query('notebooks', columns: const ['id']);
    return rows.map((r) => r['id']).whereType<String>().toSet();
  }

  Future<List<Notebook>> loadAllNotebooks() async {
    final db = await open();
    final notebookRows = await db.query('notebooks');
    if (notebookRows.isEmpty) return <Notebook>[];

    // Bước B: Chỉ truy vấn metadata gọn nhẹ (không kéo page_json) để tránh SQLiteBlobTooBigException.
    final metaRows = await db.rawQuery(
      'SELECT id, notebook_id, page_index, LENGTH(page_json) AS char_len, '
      'LENGTH(CAST(page_json AS BLOB)) AS byte_len '
      'FROM note_pages ORDER BY notebook_id ASC, page_index ASC',
    );

    final orderedMeta = <({
      String id,
      String notebookId,
      int pageIndex,
      int charLen,
      int byteLen,
    })>[];
    final oversizedPages = <({
      String id,
      String notebookId,
      int pageIndex,
      int charLen,
      int byteLen,
    })>[];
    final normalPages = <({
      String id,
      String notebookId,
      int pageIndex,
      int charLen,
      int byteLen,
    })>[];

    for (final row in metaRows) {
      final id = row['id'] as String?;
      final notebookId = row['notebook_id'] as String?;
      if (id == null || notebookId == null) continue;
      final pageIndex = (row['page_index'] as num?)?.toInt() ?? 0;
      final charLen = (row['char_len'] as num?)?.toInt() ?? 0;
      final byteLen = (row['byte_len'] as num?)?.toInt() ?? charLen;
      final meta = (
        id: id,
        notebookId: notebookId,
        pageIndex: pageIndex,
        charLen: charLen,
        byteLen: byteLen,
      );
      orderedMeta.add(meta);
      if (byteLen > _maxBatchBytes || charLen > _oversizedPageCharThreshold) {
        oversizedPages.add(meta);
      } else {
        normalPages.add(meta);
      }
    }

    final decodedPagesById = <String, NotePage>{};

    // Bước C1: Đọc riêng từng trang quá lớn bằng SUBSTR phân mảnh (an toàn kể cả trang 50 MB).
    for (final meta in oversizedPages) {
      try {
        final rawJson = await _readLargePageJson(db, meta.id, meta.charLen);
        final page = _decodePageJson(rawJson, meta.pageIndex);
        if (page != null) {
          decodedPagesById[meta.id] = page;
        }
      } catch (e) {
        debugPrint(
          '[SqliteNotebookStore] Failed reading oversized page ${meta.id}: $e',
        );
      }
    }

    // Bước C2: Gom các trang thường thành từng lô theo ngân sách <= 450 KB và tối đa 16 trang/lô.
    final batches = <List<({
      String id,
      String notebookId,
      int pageIndex,
      int charLen,
      int byteLen,
    })>>[];
    var currentBatch = <({
      String id,
      String notebookId,
      int pageIndex,
      int charLen,
      int byteLen,
    })>[];
    int currentBatchBytes = 0;

    for (final meta in normalPages) {
      if (currentBatch.isNotEmpty &&
          (currentBatch.length >= _maxBatchPages ||
              currentBatchBytes + meta.byteLen > _maxBatchBytes)) {
        batches.add(currentBatch);
        currentBatch = [];
        currentBatchBytes = 0;
      }
      currentBatch.add(meta);
      currentBatchBytes += meta.byteLen;
    }
    if (currentBatch.isNotEmpty) {
      batches.add(currentBatch);
    }

    for (final batch in batches) {
      try {
        final placeholders = List<String>.filled(batch.length, '?').join(',');
        final ids = batch.map((m) => m.id).toList();
        final rows = await db.query(
          'note_pages',
          columns: const ['id', 'notebook_id', 'page_index', 'page_json'],
          where: 'id IN ($placeholders)',
          whereArgs: ids,
        );
        for (final row in rows) {
          final id = row['id'] as String?;
          if (id == null) continue;
          final dbIndex = (row['page_index'] as num?)?.toInt() ?? 0;
          final page = _decodePageJson(row['page_json'] as String?, dbIndex);
          if (page != null) {
            decodedPagesById[id] = page;
          }
        }
      } catch (e) {
        debugPrint(
          '[SqliteNotebookStore] Batch page query failed (${batch.length} pages), '
          'falling back to chunked single-page reads: $e',
        );
        for (final meta in batch) {
          try {
            final rawJson =
                await _readLargePageJson(db, meta.id, meta.charLen);
            final page = _decodePageJson(rawJson, meta.pageIndex);
            if (page != null) {
              decodedPagesById[meta.id] = page;
            }
          } catch (innerErr) {
            debugPrint(
              '[SqliteNotebookStore] Fallback page read failed (${meta.id}): $innerErr',
            );
          }
        }
      }
    }

    // Bước D: Ghép danh sách trang đúng thứ tự page_index cho từng sổ tay.
    final pagesByNotebook = <String, List<NotePage>>{};
    for (final meta in orderedMeta) {
      final page = decodedPagesById[meta.id];
      if (page == null) continue;
      pagesByNotebook.putIfAbsent(meta.notebookId, () => <NotePage>[]).add(
            page,
          );
    }

    final notebooks = <Notebook>[];
    for (final row in notebookRows) {
      final id = row['id'] as String?;
      if (id == null) continue;
      final pages = pagesByNotebook[id] ?? <NotePage>[];
      notebooks.add(_rowToNotebook(row, pages));
    }

    notebooks.sort((a, b) {
      final cmp = b.effectiveOpenedAt.compareTo(a.effectiveOpenedAt);
      if (cmp != 0) return cmp;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return notebooks;
  }

  Future<void> upsertFullNotebook(Notebook notebook) async {
    final db = await open();
    await db.transaction((txn) async {
      await _upsertNotebookRowSafe(txn, notebook);
      final existingPageRows = await txn.query(
        'note_pages',
        columns: const ['id'],
        where: 'notebook_id = ?',
        whereArgs: [notebook.id],
      );
      final keepIds = notebook.pages.map((p) => p.id).toSet();
      final staleIds = <String>[];
      for (final row in existingPageRows) {
        final existingId = row['id'] as String?;
        if (existingId != null && !keepIds.contains(existingId)) {
          staleIds.add(existingId);
        }
      }
      if (staleIds.isNotEmpty) {
        final deleteBatch = txn.batch();
        for (final staleId in staleIds) {
          deleteBatch.delete(
            'note_pages',
            where: 'id = ? AND notebook_id = ?',
            whereArgs: [staleId, notebook.id],
          );
        }
        await deleteBatch.commit(noResult: true);
      }
      await _insertPagesChunked(
        txn,
        notebook.id,
        notebook.pages,
        startIndexOverride: 0,
      );
    });
  }

  Future<void> saveSinglePage(Notebook notebook, NotePage page) async {
    final db = await open();
    await db.transaction((txn) async {
      final updatedRows = await txn.update(
        'notebooks',
        <String, Object?>{
          'updated_at': notebook.updatedAt.toIso8601String(),
          'sync_status': notebook.syncStatus.name,
        },
        where: 'id = ?',
        whereArgs: [notebook.id],
      );
      if (updatedRows == 0) {
        await txn.insert('notebooks', _notebookToRow(notebook));
        final mergedPages = <NotePage>[
          for (final current in notebook.pages)
            current.id == page.id ? page : current,
        ];
        await _insertPagesChunked(
          txn,
          notebook.id,
          mergedPages,
          startIndexOverride: 0,
        );
        return;
      }
      final idxInList = notebook.pages.indexWhere((p) => p.id == page.id);
      await txn.insert(
        'note_pages',
        _pageToRow(
          notebook.id,
          page,
          indexOverride: idxInList >= 0 ? idxInList : page.index,
        ),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<void> appendPages(
    Notebook notebook,
    List<NotePage> appendedPages,
  ) async {
    if (appendedPages.isEmpty) return;
    final db = await open();
    await db.transaction((txn) async {
      final updatedRows = await txn.update(
        'notebooks',
        <String, Object?>{
          'updated_at': notebook.updatedAt.toIso8601String(),
          'sync_status': notebook.syncStatus.name,
        },
        where: 'id = ?',
        whereArgs: [notebook.id],
      );
      if (updatedRows == 0) {
        await txn.insert('notebooks', _notebookToRow(notebook));
        await _insertPagesChunked(
          txn,
          notebook.id,
          notebook.pages,
          startIndexOverride: 0,
        );
      } else {
        await _insertPagesChunked(txn, notebook.id, appendedPages);
      }
    });
  }

  Future<void> deletePages(
    Notebook notebook,
    Set<String> deletedPageIds,
  ) async {
    if (deletedPageIds.isEmpty) return;
    final db = await open();
    await db.transaction((txn) async {
      final updatedRows = await txn.update(
        'notebooks',
        <String, Object?>{
          'updated_at': notebook.updatedAt.toIso8601String(),
          'sync_status': notebook.syncStatus.name,
        },
        where: 'id = ?',
        whereArgs: [notebook.id],
      );
      if (updatedRows == 0) {
        await txn.insert('notebooks', _notebookToRow(notebook));
        await _insertPagesChunked(
          txn,
          notebook.id,
          notebook.pages,
          startIndexOverride: 0,
        );
      } else {
        final batch = txn.batch();
        for (final deletedId in deletedPageIds) {
          batch.delete(
            'note_pages',
            where: 'id = ? AND notebook_id = ?',
            whereArgs: [deletedId, notebook.id],
          );
        }
        // Chỉ cập nhật cột số nguyên page_index, không mã hóa lại page_json!
        for (int i = 0; i < notebook.pages.length; i++) {
          batch.update(
            'note_pages',
            <String, Object?>{'page_index': i},
            where: 'id = ? AND notebook_id = ?',
            whereArgs: [notebook.pages[i].id, notebook.id],
          );
        }
        await batch.commit(noResult: true);
      }
    });
  }

  Future<void> reorderPages(Notebook notebook) async {
    final db = await open();
    await db.transaction((txn) async {
      final updatedRows = await txn.update(
        'notebooks',
        <String, Object?>{
          'updated_at': notebook.updatedAt.toIso8601String(),
          'sync_status': notebook.syncStatus.name,
        },
        where: 'id = ?',
        whereArgs: [notebook.id],
      );
      if (updatedRows == 0) {
        await txn.insert('notebooks', _notebookToRow(notebook));
        await _insertPagesChunked(
          txn,
          notebook.id,
          notebook.pages,
          startIndexOverride: 0,
        );
      } else {
        final batch = txn.batch();
        for (int i = 0; i < notebook.pages.length; i++) {
          batch.update(
            'note_pages',
            <String, Object?>{'page_index': i},
            where: 'id = ? AND notebook_id = ?',
            whereArgs: [notebook.pages[i].id, notebook.id],
          );
        }
        await batch.commit(noResult: true);
      }
    });
  }

  Future<void> updateNotebookViewportOnly(Notebook notebook) async {
    final db = await open();
    final updated = await db.update(
      'notebooks',
      <String, Object?>{
        'last_page_index': notebook.lastPageIndex,
        'last_scroll_offset_x': notebook.lastScrollOffsetX,
        'last_scroll_offset_y': notebook.lastScrollOffsetY,
        'last_zoom_scale': notebook.lastZoomScale,
        'book_total_pages': notebook.bookTotalPages,
        'last_opened_at': notebook.lastOpenedAt?.toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [notebook.id],
    );
    if (updated == 0) {
      await upsertFullNotebook(notebook);
    }
  }

  Future<void> updateNotebookMetadataOnly(Notebook notebook) async {
    final db = await open();
    final values = _notebookToRow(notebook)..remove('id');
    final updated = await db.update(
      'notebooks',
      values,
      where: 'id = ?',
      whereArgs: [notebook.id],
    );
    if (updated == 0) {
      await upsertFullNotebook(notebook);
    }
  }

  Future<void> deleteNotebook(String notebookId) async {
    final db = await open();
    await db.delete(
      'notebooks',
      where: 'id = ?',
      whereArgs: [notebookId],
    );
  }

  Future<String> getJournalMode() async {
    final db = await open();
    final rows = await db.rawQuery('PRAGMA journal_mode');
    if (rows.isEmpty) return '';
    final firstValue =
        rows.first.values.isNotEmpty ? rows.first.values.first : null;
    return (firstValue?.toString() ?? '').toLowerCase();
  }

  Future<int> countPagesInDb(String notebookId) async {
    final db = await open();
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM note_pages WHERE notebook_id = ?',
      [notebookId],
    );
    if (rows.isEmpty) return 0;
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  Future<void> checkpointWal() async {
    final db = _db;
    if (db != null && db.isOpen) {
      try {
        await db.rawQuery('PRAGMA wal_checkpoint(PASSIVE)');
      } catch (_) {}
    }
  }

  Future<void> close() async {
    final inflight = _openFuture;
    _openFuture = null;
    Database? db = _db;
    _db = null;
    if (db == null && inflight != null) {
      try {
        db = await inflight;
      } catch (_) {
        db = null;
      }
    }
    if (db != null && db.isOpen) {
      try {
        await db.rawQuery('PRAGMA wal_checkpoint(PASSIVE)');
      } catch (_) {}
      await db.close();
    }
  }
}
