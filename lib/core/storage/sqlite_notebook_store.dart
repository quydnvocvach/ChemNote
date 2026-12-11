import 'dart:convert';
import 'dart:io';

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
/// nối trang PDF nguyên tử và cập nhật viewport/metadata mà không bao giờ đụng vào `note_pages`.
class SqliteNotebookStore {
  static const int _schemaVersion = 1;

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
            await db.execute('PRAGMA foreign_keys = ON');
            // Bắt buộc dùng rawQuery thay vì execute vì PRAGMA journal_mode trả về 1 dòng kết quả
            // và Android SQLiteDatabase.execSQL sẽ ném ngoại lệ nếu dùng execute.
            await db.rawQuery('PRAGMA journal_mode = WAL');
            await db.execute('PRAGMA synchronous = NORMAL');
            await db.execute('PRAGMA temp_store = MEMORY');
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

    final pageRows = await db.query(
      'note_pages',
      orderBy: 'notebook_id ASC, page_index ASC',
    );
    final pagesByNotebook = <String, List<NotePage>>{};
    for (final row in pageRows) {
      final notebookId = row['notebook_id'] as String?;
      final pageJsonRaw = row['page_json'] as String?;
      if (notebookId == null || pageJsonRaw == null || pageJsonRaw.isEmpty) {
        continue;
      }
      try {
        final decoded = jsonDecode(pageJsonRaw);
        if (decoded is! Map<String, dynamic>) continue;
        final parsed = NotePage.fromJson(decoded);
        final dbIndex = (row['page_index'] as num?)?.toInt() ?? parsed.index;
        final normalized =
            parsed.index == dbIndex ? parsed : parsed.copyWith(index: dbIndex);
        pagesByNotebook.putIfAbsent(notebookId, () => <NotePage>[]).add(
              normalized,
            );
      } catch (_) {
        // Bỏ qua trang bị hỏng để không ảnh hưởng toàn bộ sổ tay.
      }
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
      final batch = txn.batch();
      for (final row in existingPageRows) {
        final existingId = row['id'] as String?;
        if (existingId != null && !keepIds.contains(existingId)) {
          batch.delete(
            'note_pages',
            where: 'id = ? AND notebook_id = ?',
            whereArgs: [existingId, notebook.id],
          );
        }
      }
      for (int i = 0; i < notebook.pages.length; i++) {
        batch.insert(
          'note_pages',
          _pageToRow(notebook.id, notebook.pages[i], indexOverride: i),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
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
        final batch = txn.batch();
        for (int i = 0; i < notebook.pages.length; i++) {
          final current = notebook.pages[i];
          final target = current.id == page.id ? page : current;
          batch.insert(
            'note_pages',
            _pageToRow(notebook.id, target, indexOverride: i),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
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
      final batch = txn.batch();
      if (updatedRows == 0) {
        await txn.insert('notebooks', _notebookToRow(notebook));
        for (int i = 0; i < notebook.pages.length; i++) {
          batch.insert(
            'note_pages',
            _pageToRow(notebook.id, notebook.pages[i], indexOverride: i),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      } else {
        for (final page in appendedPages) {
          batch.insert(
            'note_pages',
            _pageToRow(notebook.id, page),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }
      await batch.commit(noResult: true);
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
      final batch = txn.batch();
      if (updatedRows == 0) {
        await txn.insert('notebooks', _notebookToRow(notebook));
        for (int i = 0; i < notebook.pages.length; i++) {
          batch.insert(
            'note_pages',
            _pageToRow(notebook.id, notebook.pages[i], indexOverride: i),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      } else {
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
      }
      await batch.commit(noResult: true);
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
      final batch = txn.batch();
      if (updatedRows == 0) {
        await txn.insert('notebooks', _notebookToRow(notebook));
        for (int i = 0; i < notebook.pages.length; i++) {
          batch.insert(
            'note_pages',
            _pageToRow(notebook.id, notebook.pages[i], indexOverride: i),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      } else {
        for (int i = 0; i < notebook.pages.length; i++) {
          batch.update(
            'note_pages',
            <String, Object?>{'page_index': i},
            where: 'id = ? AND notebook_id = ?',
            whereArgs: [notebook.pages[i].id, notebook.id],
          );
        }
      }
      await batch.commit(noResult: true);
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
      await db.close();
    }
  }
}
