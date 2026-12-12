import 'dart:convert';
import 'dart:io';

import 'package:chemnote/core/models/drawing_elements.dart';
import 'package:chemnote/core/models/note_page.dart';
import 'package:chemnote/core/models/notebook.dart';
import 'package:chemnote/core/providers/app_state.dart';
import 'package:chemnote/core/storage/local_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Stroke _makeStroke(String id, {double offset = 0.0}) {
  return Stroke(
    id: id,
    toolType: ToolType.fountainPen,
    colorValue: 0xFF1E3A8A,
    width: 2.6,
    points: [
      StrokePoint(x: 20.0 + offset, y: 30.0 + offset, pressure: 0.6),
      StrokePoint(x: 65.0 + offset, y: 45.0 + offset, pressure: 0.8),
      StrokePoint(x: 110.0 + offset, y: 60.0 + offset, pressure: 0.5),
    ],
  );
}

NotePage _makePage(
  String id,
  int index,
  DateTime updatedAt, {
  PaperTemplateType templateType = PaperTemplateType.sageRibbon,
  PaperColorType paperColor = PaperColorType.white,
  List<Stroke> strokes = const [],
  String? pdfBackgroundPath,
  int? pdfPageNumber,
  bool isBookmarked = false,
}) {
  return NotePage(
    id: id,
    index: index,
    templateType: templateType,
    paperColor: paperColor,
    strokes: strokes,
    pdfBackgroundPath: pdfBackgroundPath,
    pdfPageNumber: pdfPageNumber,
    isBookmarked: isBookmarked,
    updatedAt: updatedAt,
  );
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
  });

  group('v3.13.0 SQLite Per-Page WAL Storage Engine', () {
    test('Test 1: opens SQLite store in WAL mode with foreign keys enabled', () async {
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_sqlite_wal_');
      final storage = LocalStorageService(
        baseDirectory: tempDir,
        sqliteDatabaseFactory: databaseFactoryFfi,
      );
      try {
        expect(storage.isUsingSqlite, isTrue);
        expect(storage.sqliteStore, isNotNull);

        final mode = await storage.sqliteStore!.getJournalMode();
        expect(mode, 'wal');

        final db = await storage.sqliteStore!.open();
        final fkRows = await db.rawQuery('PRAGMA foreign_keys');
        final fkEnabled = fkRows.isNotEmpty
            ? (fkRows.first.values.first as num?)?.toInt() ?? 0
            : 0;
        expect(fkEnabled, 1);
      } finally {
        await storage.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Test 2: zero-data-loss auto-migration from legacy JSON files to chemnote.db + backup preservation', () async {
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_sqlite_migrate_');
      final now = DateTime.utc(2026, 12, 11, 8, 30);

      // Seed legacy JSON files directly in <root>/notebooks/*.json (matching pre-v3.13.0 layout)
      final legacyStorage = LocalStorageService(
        baseDirectory: tempDir,
        enableSqlite: false,
      );
      final rootDir = await legacyStorage.getRootDirectory();
      final legacyNotebooksDir =
          Directory('${rootDir.path}${Platform.pathSeparator}notebooks');
      await legacyNotebooksDir.create(recursive: true);

      final legacyNote = Notebook(
        id: 'legacy-note-1',
        title: 'Hóa Hữu Cơ — Bài Giảng',
        folderId: 'folder-org',
        coverStyle: 'molecular',
        coverColorValue: 0xFF0F766E,
        defaultTemplate: PaperTemplateType.hexagonal,
        defaultPaperColor: PaperColorType.cream,
        defaultOrientationLandscape: true,
        pages: [
          _makePage(
            'ln-p0',
            0,
            now,
            templateType: PaperTemplateType.hexagonal,
            paperColor: PaperColorType.cream,
            strokes: [_makeStroke('s-legacy-1')],
            isBookmarked: true,
          ),
          _makePage(
            'ln-p1',
            1,
            now,
            templateType: PaperTemplateType.blank,
            paperColor: PaperColorType.white,
            pdfBackgroundPath: '/storage/slides/org_1.png',
            pdfPageNumber: 1,
          ),
        ],
        createdAt: now.subtract(const Duration(days: 5)),
        updatedAt: now,
        lastOpenedAt: now,
        syncStatus: SyncStatus.synced,
        driveFileId: 'drive-json-111',
        drivePdfFileId: 'drive-pdf-222',
        isFavorite: true,
        isLocked: true,
        pinCode: '2468',
        lastPageIndex: 1,
        lastScrollOffsetX: 12.5,
        lastScrollOffsetY: 340.0,
        lastZoomScale: 1.35,
      );

      final legacyBook = Notebook(
        id: 'legacy-book-1',
        title: 'Lược Sử Vạn Vật',
        pages: [_makePage('lb-p0', 0, now)],
        createdAt: now.subtract(const Duration(days: 2)),
        updatedAt: now.subtract(const Duration(hours: 1)),
        lastOpenedAt: now.subtract(const Duration(hours: 1)),
        isBook: true,
        bookAuthor: 'Bill Bryson',
        customCoverImagePath: '/storage/covers/bryson.jpg',
        useFirstPageAsCover: false,
        lastPageIndex: 41,
        bookTotalPages: 808,
      );

      await File(
        '${legacyNotebooksDir.path}${Platform.pathSeparator}${legacyNote.id}.json',
      ).writeAsString(jsonEncode(legacyNote.toJson()));
      await File(
        '${legacyNotebooksDir.path}${Platform.pathSeparator}${legacyBook.id}.json',
      ).writeAsString(jsonEncode(legacyBook.toJson()));

      // Open SQLite-backed LocalStorageService -> triggers automatic one-time migration
      final sqliteStorage1 = LocalStorageService(
        baseDirectory: tempDir,
        sqliteDatabaseFactory: databaseFactoryFfi,
      );
      LocalStorageService? sqliteStorage2;
      try {
        final migrated = await sqliteStorage1.loadNotebooks();
        expect(migrated.length, 2);

        final mNote = migrated.firstWhere((n) => n.id == legacyNote.id);
        expect(mNote.title, 'Hóa Hữu Cơ — Bài Giảng');
        expect(mNote.folderId, 'folder-org');
        expect(mNote.defaultTemplate, PaperTemplateType.hexagonal);
        expect(mNote.defaultPaperColor, PaperColorType.cream);
        expect(mNote.defaultOrientationLandscape, isTrue);
        expect(mNote.syncStatus, SyncStatus.synced);
        expect(mNote.driveFileId, 'drive-json-111');
        expect(mNote.drivePdfFileId, 'drive-pdf-222');
        expect(mNote.isFavorite, isTrue);
        expect(mNote.isLocked, isTrue);
        expect(mNote.pinCode, '2468');
        expect(mNote.lastPageIndex, 1);
        expect(mNote.lastScrollOffsetX, closeTo(12.5, 1e-6));
        expect(mNote.lastScrollOffsetY, closeTo(340.0, 1e-6));
        expect(mNote.lastZoomScale, closeTo(1.35, 1e-6));
        expect(mNote.pages.length, 2);
        expect(mNote.pages[0].strokes.length, 1);
        expect(mNote.pages[0].isBookmarked, isTrue);
        expect(mNote.pages[1].pdfBackgroundPath, '/storage/slides/org_1.png');

        final mBook = migrated.firstWhere((n) => n.id == legacyBook.id);
        expect(mBook.isBook, isTrue);
        expect(mBook.bookAuthor, 'Bill Bryson');
        expect(mBook.customCoverImagePath, '/storage/covers/bryson.jpg');
        expect(mBook.lastPageIndex, 41);
        expect(mBook.bookTotalPages, 808);

        // Verify originals were safely moved (never deleted!) to notebooks_legacy_backup/
        final backupDir = Directory(
          '${rootDir.path}${Platform.pathSeparator}notebooks_legacy_backup',
        );
        expect(await backupDir.exists(), isTrue);
        expect(
          await File(
            '${backupDir.path}${Platform.pathSeparator}${legacyNote.id}.json',
          ).exists(),
          isTrue,
        );
        expect(
          await File(
            '${backupDir.path}${Platform.pathSeparator}${legacyBook.id}.json',
          ).exists(),
          isTrue,
        );
        expect(
          await File(
            '${legacyNotebooksDir.path}${Platform.pathSeparator}${legacyNote.id}.json',
          ).exists(),
          isFalse,
        );

        await sqliteStorage1.close();

        // Reload from a brand-new LocalStorageService reading solely from chemnote.db
        expect(
          await File('${rootDir.path}${Platform.pathSeparator}chemnote.db')
              .exists(),
          isTrue,
        );
        sqliteStorage2 = LocalStorageService(
          baseDirectory: tempDir,
          sqliteDatabaseFactory: databaseFactoryFfi,
        );
        final reloaded = await sqliteStorage2.loadNotebooks();
        expect(reloaded.length, 2);
        expect(
          reloaded.firstWhere((n) => n.id == legacyBook.id).bookTotalPages,
          808,
        );
        expect(
          reloaded.firstWhere((n) => n.id == legacyNote.id).pages.length,
          2,
        );
      } finally {
        await sqliteStorage1.close();
        if (sqliteStorage2 != null) {
          await sqliteStorage2.close();
        }
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Test 3: surgical saveSinglePage updates only target page while leaving all 14 other pages intact', () async {
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_sqlite_single_');
      final storage = LocalStorageService(
        baseDirectory: tempDir,
        sqliteDatabaseFactory: databaseFactoryFfi,
      );
      try {
        final now = DateTime.utc(2026, 12, 11, 9, 0);
        final pages = [
          for (int i = 0; i < 15; i++)
            _makePage(
              'p-$i',
              i,
              now,
              strokes: [_makeStroke('orig-$i', offset: i * 3.0)],
            ),
        ];
        final nb = Notebook(
          id: 'nb-15-pages',
          title: 'Sổ 15 Trang',
          pages: pages,
          createdAt: now,
          updatedAt: now,
        );
        await storage.saveNotebook(nb);
        await storage.flushNotebookWrites();

        final updatedP7 = pages[7].copyWith(
          strokes: [
            ...pages[7].strokes,
            _makeStroke('new-stroke-on-p7', offset: 99.0),
          ],
          isBookmarked: true,
          updatedAt: now.add(const Duration(minutes: 2)),
        );
        final updatedPages = [
          for (int i = 0; i < 15; i++) i == 7 ? updatedP7 : pages[i],
        ];
        final updatedNb = nb.copyWith(
          pages: updatedPages,
          updatedAt: now.add(const Duration(minutes: 2)),
          syncStatus: SyncStatus.pendingUpload,
        );

        await storage.saveSinglePage(updatedNb, updatedP7);
        await storage.flushNotebookWrites();

        final loaded = (await storage.loadNotebooks()).single;
        expect(loaded.pages.length, 15);
        expect(loaded.pages[7].strokes.length, 2);
        expect(loaded.pages[7].strokes.last.id, 'new-stroke-on-p7');
        expect(loaded.pages[7].isBookmarked, isTrue);

        // All 14 other pages remain untouched
        for (int i = 0; i < 15; i++) {
          if (i == 7) continue;
          expect(loaded.pages[i].id, 'p-$i');
          expect(loaded.pages[i].strokes.length, 1);
          expect(loaded.pages[i].strokes.first.id, 'orig-$i');
        }
      } finally {
        await storage.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Test 4: atomic appendNotebookPages (10 PDF pages) + saveNotebookViewportOnly isolation', () async {
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_sqlite_pdf_vp_');
      final storage = LocalStorageService(
        baseDirectory: tempDir,
        sqliteDatabaseFactory: databaseFactoryFfi,
      );
      try {
        final now = DateTime.utc(2026, 12, 11, 9, 30);
        final initialNb = Notebook(
          id: 'nb-pdf-atomic',
          title: 'Giáo Trình Hóa Lý',
          pages: [_makePage('cover-p0', 0, now)],
          createdAt: now,
          updatedAt: now,
        );
        await storage.saveNotebook(initialNb);
        await storage.flushNotebookWrites();

        final pdfPages = [
          for (int i = 0; i < 10; i++)
            _makePage(
              'pdf-$i',
              i + 1,
              now.add(const Duration(seconds: 5)),
              templateType: PaperTemplateType.blank,
              paperColor: PaperColorType.white,
              pdfBackgroundPath: '/storage/pdf/page_${i + 1}.png',
              pdfPageNumber: i + 1,
            ),
        ];
        final withPdf = initialNb.copyWith(
          pages: [...initialNb.pages, ...pdfPages],
          updatedAt: now.add(const Duration(seconds: 5)),
          syncStatus: SyncStatus.pendingUpload,
        );
        await storage.appendNotebookPages(withPdf, pdfPages);
        await storage.flushNotebookWrites();

        // Viewport-only save using even a stale 1-page Notebook object MUST NEVER touch note_pages!
        final viewportOnly = initialNb.copyWith(
          lastPageIndex: 7,
          lastScrollOffsetX: 18.0,
          lastScrollOffsetY: 960.5,
          lastZoomScale: 1.5,
          lastOpenedAt: now.add(const Duration(minutes: 1)),
        );
        await storage.saveNotebookViewportOnly(viewportOnly);
        await storage.flushNotebookWrites();

        final loaded = (await storage.loadNotebooks()).single;
        expect(loaded.pages.length, 11);
        expect(loaded.pages[1].pdfBackgroundPath, '/storage/pdf/page_1.png');
        expect(loaded.pages[10].pdfBackgroundPath, '/storage/pdf/page_10.png');
        expect(loaded.lastPageIndex, 7);
        expect(loaded.lastScrollOffsetX, closeTo(18.0, 1e-6));
        expect(loaded.lastScrollOffsetY, closeTo(960.5, 1e-6));
        expect(loaded.lastZoomScale, closeTo(1.5, 1e-6));
      } finally {
        await storage.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Test 5: deleteNotebookPages, reorderNotebookPages & ON DELETE CASCADE on deleteNotebookFile', () async {
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_sqlite_del_reord_');
      final storage = LocalStorageService(
        baseDirectory: tempDir,
        sqliteDatabaseFactory: databaseFactoryFfi,
      );
      try {
        final now = DateTime.utc(2026, 12, 11, 10, 0);
        final pages = [
          for (int i = 0; i < 6; i++) _makePage('pg-$i', i, now),
        ];
        final nb = Notebook(
          id: 'nb-del-reord',
          title: 'Sổ Xóa & Sắp Xếp',
          pages: pages,
          createdAt: now,
          updatedAt: now,
        );
        await storage.saveNotebook(nb);
        await storage.flushNotebookWrites();
        expect(await storage.sqliteStore!.countPagesInDb(nb.id), 6);

        // Delete 3 pages: pg-1, pg-3, pg-5 -> remaining: pg-0, pg-2, pg-4
        final remaining = [
          pages[0].copyWith(index: 0),
          pages[2].copyWith(index: 1),
          pages[4].copyWith(index: 2),
        ];
        final afterDelete = nb.copyWith(
          pages: remaining,
          updatedAt: now.add(const Duration(seconds: 10)),
        );
        await storage.deleteNotebookPages(
          afterDelete,
          const <String>{'pg-1', 'pg-3', 'pg-5'},
        );
        await storage.flushNotebookWrites();
        expect(await storage.sqliteStore!.countPagesInDb(nb.id), 3);

        // Reorder remaining to [pg-4, pg-0, pg-2]
        final reorderedPages = [
          remaining[2].copyWith(index: 0),
          remaining[0].copyWith(index: 1),
          remaining[1].copyWith(index: 2),
        ];
        final afterReorder = afterDelete.copyWith(
          pages: reorderedPages,
          updatedAt: now.add(const Duration(seconds: 20)),
        );
        await storage.reorderNotebookPages(afterReorder);
        await storage.flushNotebookWrites();

        final loaded = (await storage.loadNotebooks()).single;
        expect(loaded.pages.map((p) => p.id).toList(), ['pg-4', 'pg-0', 'pg-2']);
        expect(loaded.pages.map((p) => p.index).toList(), [0, 1, 2]);

        // Cascade delete removes all note_pages rows cleanly
        await storage.deleteNotebookFile(nb.id);
        await storage.flushNotebookWrites();
        expect(await storage.sqliteStore!.countPagesInDb(nb.id), 0);
        expect(await storage.loadNotebooks(), isEmpty);
      } finally {
        await storage.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Test 6: saveNotebookMetadataOnly updates metadata columns without touching note_pages', () async {
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_sqlite_meta_');
      final storage = LocalStorageService(
        baseDirectory: tempDir,
        sqliteDatabaseFactory: databaseFactoryFfi,
      );
      try {
        final now = DateTime.utc(2026, 12, 11, 10, 30);
        final nb = Notebook(
          id: 'nb-meta',
          title: 'Tiêu Đề Ban Đầu',
          pages: [
            _makePage('m0', 0, now, strokes: [_makeStroke('sm-0')]),
            _makePage('m1', 1, now, strokes: [_makeStroke('sm-1')]),
          ],
          createdAt: now,
          updatedAt: now,
        );
        await storage.saveNotebook(nb);
        await storage.flushNotebookWrites();

        final metaOnly = nb.copyWith(
          title: 'Tiêu Đề Đã Đổi',
          isFavorite: true,
          isLocked: true,
          pinCode: '9999',
          driveFileId: 'drive-meta-id',
          syncStatus: SyncStatus.synced,
          pages: const <NotePage>[], // empty in-memory list proves note_pages isn't overwritten!
        );
        await storage.saveNotebookMetadataOnly(metaOnly);
        await storage.flushNotebookWrites();

        final loaded = (await storage.loadNotebooks()).single;
        expect(loaded.title, 'Tiêu Đề Đã Đổi');
        expect(loaded.isFavorite, isTrue);
        expect(loaded.isLocked, isTrue);
        expect(loaded.pinCode, '9999');
        expect(loaded.driveFileId, 'drive-meta-id');
        expect(loaded.syncStatus, SyncStatus.synced);
        expect(loaded.pages.length, 2);
        expect(loaded.pages[0].strokes.first.id, 'sm-0');
        expect(loaded.pages[1].strokes.first.id, 'sm-1');
      } finally {
        await storage.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Test 7: full AppState end-to-end lifecycle on real SQLite WAL reloads with 100% parity', () async {
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_sqlite_e2e_');
      final storage1 = LocalStorageService(
        baseDirectory: tempDir,
        sqliteDatabaseFactory: databaseFactoryFfi,
      );
      final appState1 = AppState(storage: storage1);
      LocalStorageService? storage2;
      AppState? appState2;

      try {
        final now = DateTime.utc(2026, 12, 11, 11, 0);

        // 1. Create notebook
        final nb = await appState1.createNotebook(
          title: 'Thực Hành Hóa Đại Cương',
          defaultTemplate: PaperTemplateType.sageRibbon,
          defaultPaperColor: PaperColorType.cream,
        );

        // 2. Draw a stroke via updatePage (uses surgical saveSinglePage on flush)
        final drawnPage0 = nb.pages.first.copyWith(
          strokes: [_makeStroke('e2e-stroke-1')],
        );
        await appState1.updatePage(nb.id, drawnPage0);

        // 3. Import 3 PDF pages via atomic appendPages
        await appState1.appendPages(nb.id, [
          _makePage(
            'e2e-pdf-1',
            1,
            now,
            templateType: PaperTemplateType.blank,
            paperColor: PaperColorType.white,
            pdfBackgroundPath: '/storage/e2e/slide_1.png',
            pdfPageNumber: 1,
          ),
          _makePage(
            'e2e-pdf-2',
            2,
            now,
            templateType: PaperTemplateType.blank,
            paperColor: PaperColorType.white,
            pdfBackgroundPath: '/storage/e2e/slide_2.png',
            pdfPageNumber: 2,
          ),
          _makePage(
            'e2e-pdf-3',
            3,
            now,
            templateType: PaperTemplateType.blank,
            paperColor: PaperColorType.white,
            pdfBackgroundPath: '/storage/e2e/slide_3.png',
            pdfPageNumber: 3,
          ),
        ]);

        // 4. Delete middle PDF page with deferSave: true
        await appState1.deletePage(nb.id, 'e2e-pdf-2', deferSave: true);

        // 5. Toggle bookmark on page 0 & toggle favorite
        await appState1.toggleBookmark(nb.id, nb.pages.first.id);
        await appState1.toggleFavorite(nb.id);

        // 6. Save viewport state
        await appState1.saveNotebookViewportState(
          nb.id,
          lastPageIndex: 2,
          lastScrollOffsetY: 512.0,
          lastZoomScale: 1.25,
          flushImmediately: true,
        );

        // 7. Flush everything & close first DB handle
        await appState1.flushPendingSaves();
        await storage1.close();

        // 8. Reload into a brand-new AppState backed by the same SQLite DB
        storage2 = LocalStorageService(
          baseDirectory: tempDir,
          sqliteDatabaseFactory: databaseFactoryFfi,
        );
        appState2 = AppState(storage: storage2);
        await appState2.loadAll();

        final reloaded = appState2.getNotebookById(nb.id);
        expect(reloaded, isNotNull);
        expect(reloaded!.title, 'Thực Hành Hóa Đại Cương');
        expect(reloaded.isFavorite, isTrue);
        expect(reloaded.defaultTemplate, PaperTemplateType.sageRibbon);
        expect(reloaded.defaultPaperColor, PaperColorType.cream);
        expect(reloaded.pages.length, 3);
        expect(
          reloaded.pages.map((p) => p.id).toList(),
          [nb.pages.first.id, 'e2e-pdf-1', 'e2e-pdf-3'],
        );
        expect(reloaded.pages.map((p) => p.index).toList(), [0, 1, 2]);
        expect(reloaded.pages[0].strokes.length, 1);
        expect(reloaded.pages[0].strokes.first.id, 'e2e-stroke-1');
        expect(reloaded.pages[0].isBookmarked, isTrue);
        expect(reloaded.pages[1].pdfBackgroundPath, '/storage/e2e/slide_1.png');
        expect(reloaded.pages[2].pdfBackgroundPath, '/storage/e2e/slide_3.png');
        expect(reloaded.lastPageIndex, 2);
        expect(reloaded.lastScrollOffsetY, closeTo(512.0, 1e-6));
        expect(reloaded.lastZoomScale, closeTo(1.25, 1e-6));
      } finally {
        appState1.dispose();
        appState2?.dispose();
        await storage1.close();
        if (storage2 != null) {
          await storage2.close();
        }
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test(
      'Test 8: oversized page (>650 KB with Vietnamese & emoji) + 25 normal pages survive chunked SUBSTR & batched reads with exact parity',
      () async {
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_sqlite_oversized_');
        final storage1 = LocalStorageService(
          baseDirectory: tempDir,
          sqliteDatabaseFactory: databaseFactoryFfi,
        );
        LocalStorageService? storage2;

        try {
          final now = DateTime.utc(2026, 12, 11, 20, 40);

          // Build 1 oversized page (>650 KB UTF-8 JSON) with 520 multi-point strokes + Vietnamese/emoji text
          final hugeStrokes = <Stroke>[
            for (int s = 0; s < 520; s++)
              Stroke(
                id: 'huge-stroke-$s',
                toolType: ToolType.fountainPen,
                colorValue: 0xFF0F172A,
                width: 2.4,
                points: [
                  for (int p = 0; p < 18; p++)
                    StrokePoint(
                      x: 15.0 + p * 22.5,
                      y: 25.0 + (s % 60) * 16.0 + p * 0.5,
                      pressure: 0.72,
                    ),
                ],
              ),
          ];
          final unicodeText = List.filled(
            600,
            'Điện hóa học ⚗️⚡ — Phương trình Nernst: E = E° − (RT/nF)·lnQ (Fe³⁺/Fe²⁺ = +0.77 V). ',
          ).join();
          final hugePage = NotePage(
            id: 'oversized-p0',
            index: 0,
            templateType: PaperTemplateType.sageRibbon,
            paperColor: PaperColorType.cream,
            strokes: hugeStrokes,
            textElements: [
              TextElement(
                id: 'unicode-txt-1',
                x: 40,
                y: 80,
                width: 600,
                text: unicodeText,
              ),
            ],
            updatedAt: now,
          );
          final encodedByteLen = utf8.encode(jsonEncode(hugePage.toJson())).length;
          expect(encodedByteLen, greaterThan(650 * 1024));

          final allPages = <NotePage>[
            hugePage,
            for (int i = 1; i <= 25; i++)
              _makePage(
                'normal-p$i',
                i,
                now,
                strokes: [_makeStroke('norm-s-$i', offset: i * 2.0)],
              ),
          ];

          final nb = Notebook(
            id: 'nb-oversized-26',
            title: 'Sổ Siêu Nặng 26 Trang',
            pages: allPages,
            createdAt: now,
            updatedAt: now,
          );

          await storage1.saveNotebook(nb);
          await storage1.flushNotebookWrites();
          await storage1.close();

          // Reopen cold in a brand-new LocalStorageService & verify exact parity
          storage2 = LocalStorageService(
            baseDirectory: tempDir,
            sqliteDatabaseFactory: databaseFactoryFfi,
          );
          final loadedList = await storage2.loadNotebooks();
          expect(loadedList.length, 1);
          final loaded = loadedList.single;
          expect(loaded.pages.length, 26);

          final reloadedHuge = loaded.pages.first;
          expect(reloadedHuge.id, 'oversized-p0');
          expect(reloadedHuge.strokes.length, 520);
          expect(reloadedHuge.strokes.first.id, 'huge-stroke-0');
          expect(reloadedHuge.strokes.last.id, 'huge-stroke-519');
          expect(reloadedHuge.strokes.last.points.length, 18);
          expect(reloadedHuge.textElements.single.text, unicodeText);

          for (int i = 1; i <= 25; i++) {
            expect(loaded.pages[i].id, 'normal-p$i');
            expect(loaded.pages[i].index, i);
            expect(loaded.pages[i].strokes.single.id, 'norm-s-$i');
          }
        } finally {
          await storage1.close();
          if (storage2 != null) await storage2.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test(
      'Test 9: self-heals notebooks from notebooks_legacy_backup/ when SQLite is empty, and permanent delete prevents resurrection',
      () async {
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_sqlite_selfheal_');
        final now = DateTime.utc(2026, 12, 11, 20, 42);

        final probeStorage = LocalStorageService(
          baseDirectory: tempDir,
          enableSqlite: false,
        );
        final rootDir = await probeStorage.getRootDirectory();
        final backupDir = Directory(
          '${rootDir.path}${Platform.pathSeparator}notebooks_legacy_backup',
        );
        await backupDir.create(recursive: true);

        final nb1 = Notebook(
          id: 'heal-nb-1',
          title: 'Hóa Phân Tích (Bản Sao Lưu)',
          pages: [
            _makePage('h1-p0', 0, now, strokes: [_makeStroke('h1-s0')]),
            _makePage(
              'h1-p1',
              1,
              now,
              pdfBackgroundPath: '/storage/slides/ana_1.png',
              pdfPageNumber: 1,
            ),
          ],
          createdAt: now,
          updatedAt: now,
        );
        final nb2 = Notebook(
          id: 'heal-nb-2',
          title: 'Hóa Vô Cơ (Bản Sao Lưu)',
          pages: [_makePage('h2-p0', 0, now)],
          createdAt: now.subtract(const Duration(hours: 1)),
          updatedAt: now.subtract(const Duration(hours: 1)),
        );

        await File(
          '${backupDir.path}${Platform.pathSeparator}${nb1.id}.json',
        ).writeAsString(jsonEncode(nb1.toJson()));
        await File(
          '${backupDir.path}${Platform.pathSeparator}${nb2.id}.json',
        ).writeAsString(jsonEncode(nb2.toJson()));

        final storage1 = LocalStorageService(
          baseDirectory: tempDir,
          sqliteDatabaseFactory: databaseFactoryFfi,
        );
        LocalStorageService? storage2;
        try {
          // 1. Opening empty SQLite DB automatically recovers both notebooks from legacy backup
          final recovered = await storage1.loadNotebooks();
          expect(recovered.length, 2);
          expect(await storage1.sqliteStore!.hasNotebook(nb1.id), isTrue);
          expect(await storage1.sqliteStore!.countPagesInDb(nb1.id), 2);
          expect(await storage1.sqliteStore!.hasNotebook(nb2.id), isTrue);

          // 2. Permanently deleting nb1 removes both SQLite row AND notebooks_legacy_backup/heal-nb-1.json
          await storage1.deleteNotebookFile(nb1.id);
          await storage1.flushNotebookWrites();
          expect(
            await File(
              '${backupDir.path}${Platform.pathSeparator}${nb1.id}.json',
            ).exists(),
            isFalse,
          );
          await storage1.close();

          // 3. Reopening cold must NOT resurrect deleted nb1
          storage2 = LocalStorageService(
            baseDirectory: tempDir,
            sqliteDatabaseFactory: databaseFactoryFfi,
          );
          final afterRestart = await storage2.loadNotebooks();
          expect(afterRestart.map((n) => n.id).toList(), [nb2.id]);
        } finally {
          await storage1.close();
          if (storage2 != null) await storage2.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test(
      'Test 10: WAL checkpoint + cold reopen loads 100% of upsertNotebookFromSync notebooks immediately without re-syncing',
      () async {
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_sqlite_wal_reopen_');
        final storage1 = LocalStorageService(
          baseDirectory: tempDir,
          sqliteDatabaseFactory: databaseFactoryFfi,
        );
        final appState1 = AppState(storage: storage1);
        LocalStorageService? storage2;
        AppState? appState2;

        try {
          final now = DateTime.utc(2026, 12, 11, 20, 44);
          for (int idx = 1; idx <= 3; idx++) {
            final syncedNb = Notebook(
              id: 'synced-nb-$idx',
              title: 'Sổ Đồng Bộ #$idx',
              driveFileId: 'drive-id-$idx',
              syncStatus: SyncStatus.synced,
              createdAt: now.subtract(Duration(days: idx)),
              updatedAt: now.subtract(Duration(minutes: idx)),
              lastOpenedAt: now.subtract(Duration(minutes: idx)),
              pages: [
                _makePage(
                  'sn-$idx-p0',
                  0,
                  now,
                  strokes: [_makeStroke('sn-stroke-$idx')],
                ),
                _makePage(
                  'sn-$idx-p1',
                  1,
                  now,
                  templateType: PaperTemplateType.blank,
                  paperColor: PaperColorType.white,
                  pdfBackgroundPath: '/storage/sync/doc_${idx}_p1.png',
                  pdfPageNumber: 1,
                ),
              ],
            );
            await appState1.upsertNotebookFromSync(syncedNb);
          }

          await appState1.flushPendingSaves();
          await storage1.close();

          // Cold reopen in brand-new AppState (simulating app restart with zero network sync)
          storage2 = LocalStorageService(
            baseDirectory: tempDir,
            sqliteDatabaseFactory: databaseFactoryFfi,
          );
          appState2 = AppState(storage: storage2);
          await appState2.loadAll();

          expect(appState2.notebooks.length, 3);
          for (int idx = 1; idx <= 3; idx++) {
            final loaded = appState2.getNotebookById('synced-nb-$idx');
            expect(loaded, isNotNull);
            expect(loaded!.title, 'Sổ Đồng Bộ #$idx');
            expect(loaded.driveFileId, 'drive-id-$idx');
            expect(loaded.pages.length, 2);
            expect(loaded.pages[0].strokes.single.id, 'sn-stroke-$idx');
            expect(
              loaded.pages[1].pdfBackgroundPath,
              '/storage/sync/doc_${idx}_p1.png',
            );
          }
        } finally {
          appState1.dispose();
          appState2?.dispose();
          await storage1.close();
          if (storage2 != null) await storage2.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test(
      'Test 11: v3.16.0 zero-data-loss rollback rescue from chemnote.db + notebooks_legacy_backup/ -> pure Atomic JSON',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'chemnote_v316_rollback_rescue_',
        );
        final sqliteSeedStorage = LocalStorageService(
          baseDirectory: tempDir,
          sqliteDatabaseFactory: databaseFactoryFfi,
        );
        LocalStorageService? rollbackStorage;
        LocalStorageService? freshJsonStorage;

        try {
          // 0. Verify default LocalStorageService() without sqliteDatabaseFactory runs in pure JSON mode
          final defaultProbe = LocalStorageService(baseDirectory: tempDir);
          expect(defaultProbe.isUsingSqlite, isFalse);

          final olderTime = DateTime.utc(2026, 12, 10, 8, 0);
          final newerTime = DateTime.utc(2026, 12, 12, 11, 0);

          // 1. Seed a newer 2-page notebook in SQLite chemnote.db (simulating v3.15.0)
          final nbSql = Notebook(
            id: 'rollback-nb-sql',
            title: 'Hóa Hữu Cơ Cao Cấp (v3.15 SQLite)',
            pages: [
              _makePage(
                'sql-p0',
                0,
                newerTime,
                strokes: [
                  _makeStroke('sql-s0', offset: 4.0),
                  _makeStroke('sql-s1', offset: 12.0),
                ],
                isBookmarked: true,
              ),
              _makePage(
                'sql-p1',
                1,
                newerTime,
                templateType: PaperTemplateType.blank,
                paperColor: PaperColorType.white,
                pdfBackgroundPath: '/storage/slides/organic_ch2.png',
                pdfPageNumber: 2,
              ),
            ],
            createdAt: olderTime,
            updatedAt: newerTime,
            lastOpenedAt: newerTime,
          );
          await sqliteSeedStorage.saveNotebook(nbSql);
          await sqliteSeedStorage.flushNotebookWrites();
          await sqliteSeedStorage.close();

          final rootDir = await defaultProbe.getRootDirectory();
          final dbFile = File(
            '${rootDir.path}${Platform.pathSeparator}chemnote.db',
          );
          expect(await dbFile.exists(), isTrue);

          // 2. Seed notebooks_legacy_backup/ with:
          //    (a) an OLDER 1-page copy of nbSql (must NOT overwrite newer SQLite version)
          //    (b) a DIFFERENT notebook nbLegacyOnly (must be rescued into notebooks/*.json)
          final backupDir = Directory(
            '${rootDir.path}${Platform.pathSeparator}notebooks_legacy_backup',
          );
          await backupDir.create(recursive: true);

          final nbSqlOlderBackup = Notebook(
            id: nbSql.id,
            title: 'Bản Cũ Trong Legacy Backup',
            pages: [
              _makePage('sql-old-p0', 0, olderTime),
            ],
            createdAt: olderTime,
            updatedAt: olderTime,
          );
          final nbLegacyOnly = Notebook(
            id: 'rollback-nb-legacy',
            title: 'Sổ Hóa Đại Cương (Chỉ Ở Legacy Backup)',
            pages: [
              _makePage(
                'leg-p0',
                0,
                olderTime,
                strokes: [_makeStroke('leg-s0', offset: 8.0)],
              ),
            ],
            createdAt: olderTime,
            updatedAt: olderTime,
          );
          await File(
            '${backupDir.path}${Platform.pathSeparator}${nbSqlOlderBackup.id}.json',
          ).writeAsString(jsonEncode(nbSqlOlderBackup.toJson()));
          await File(
            '${backupDir.path}${Platform.pathSeparator}${nbLegacyOnly.id}.json',
          ).writeAsString(jsonEncode(nbLegacyOnly.toJson()));

          // 3. Open pure Atomic JSON storage (enableSqlite: false, with FFI factory so rescue can read chemnote.db on test host)
          rollbackStorage = LocalStorageService(
            baseDirectory: tempDir,
            enableSqlite: false,
            sqliteDatabaseFactory: databaseFactoryFfi,
          );
          expect(rollbackStorage.isUsingSqlite, isFalse);

          final rescued = await rollbackStorage.loadNotebooks();
          expect(rescued.length, 2);

          final rescuedSql = rescued.firstWhere((n) => n.id == nbSql.id);
          expect(rescuedSql.title, 'Hóa Hữu Cơ Cao Cấp (v3.15 SQLite)');
          expect(rescuedSql.pages.length, 2);
          expect(
            rescuedSql.pages[0].strokes.map((s) => s.id).toList(),
            ['sql-s0', 'sql-s1'],
          );
          expect(rescuedSql.pages[0].isBookmarked, isTrue);
          expect(
            rescuedSql.pages[1].pdfBackgroundPath,
            '/storage/slides/organic_ch2.png',
          );

          final rescuedLegacy =
              rescued.firstWhere((n) => n.id == nbLegacyOnly.id);
          expect(rescuedLegacy.title, 'Sổ Hóa Đại Cương (Chỉ Ở Legacy Backup)');
          expect(rescuedLegacy.pages.length, 1);
          expect(rescuedLegacy.pages.single.strokes.single.id, 'leg-s0');

          // 4. Verify BOTH JSON files exist in notebooks/, chemnote.db retired, sidecars deleted, backup archived
          final notebooksDir = Directory(
            '${rootDir.path}${Platform.pathSeparator}notebooks',
          );
          expect(
            await File(
              '${notebooksDir.path}${Platform.pathSeparator}${nbSql.id}.json',
            ).exists(),
            isTrue,
          );
          expect(
            await File(
              '${notebooksDir.path}${Platform.pathSeparator}${nbLegacyOnly.id}.json',
            ).exists(),
            isTrue,
          );
          expect(await dbFile.exists(), isFalse);
          expect(
            await File(
              '${rootDir.path}${Platform.pathSeparator}chemnote.db.retired_backup',
            ).exists(),
            isTrue,
          );
          expect(
            await File('${dbFile.path}-wal').exists(),
            isFalse,
          );
          expect(
            await File('${dbFile.path}-shm').exists(),
            isFalse,
          );
          expect(await backupDir.exists(), isFalse);
          expect(
            await Directory(
              '${rootDir.path}${Platform.pathSeparator}notebooks_legacy_backup_archived',
            ).exists(),
            isTrue,
          );

          // 5. Subsequent edits & deletes write ONLY to notebooks/*.json and NEVER recreate chemnote.db
          final editTime = DateTime.utc(2026, 12, 12, 11, 30);
          final editedPage0 = rescuedSql.pages[0].copyWith(
            strokes: [
              ...rescuedSql.pages[0].strokes,
              _makeStroke('json-after-rollback-s2', offset: 24.0),
            ],
            updatedAt: editTime,
          );
          final updatedSqlNb = rescuedSql.copyWith(
            title: 'Hóa Hữu Cơ (Đã Lưu JSON Nguyên Tử)',
            pages: [editedPage0, rescuedSql.pages[1]],
            lastPageIndex: 1,
            updatedAt: editTime,
          );
          await rollbackStorage.saveSinglePage(updatedSqlNb, editedPage0);
          await rollbackStorage.saveNotebookMetadataOnly(updatedSqlNb);
          await rollbackStorage.saveNotebookViewportOnly(updatedSqlNb);
          await rollbackStorage.deleteNotebookFile(nbLegacyOnly.id);
          await rollbackStorage.flushNotebookWrites();

          expect(await dbFile.exists(), isFalse);
          expect(
            await File(
              '${notebooksDir.path}${Platform.pathSeparator}${nbLegacyOnly.id}.json',
            ).exists(),
            isFalse,
          );

          // 6. Cold reopen using default LocalStorageService(baseDirectory: tempDir) -> pure JSON, zero resurrection
          freshJsonStorage = LocalStorageService(baseDirectory: tempDir);
          expect(freshJsonStorage.isUsingSqlite, isFalse);
          final reloaded = await freshJsonStorage.loadNotebooks();
          expect(reloaded.map((n) => n.id).toList(), [nbSql.id]);
          final finalNb = reloaded.single;
          expect(finalNb.title, 'Hóa Hữu Cơ (Đã Lưu JSON Nguyên Tử)');
          expect(finalNb.lastPageIndex, 1);
          expect(
            finalNb.pages[0].strokes.map((s) => s.id).toList(),
            ['sql-s0', 'sql-s1', 'json-after-rollback-s2'],
          );
          expect(await dbFile.exists(), isFalse);
        } finally {
          await sqliteSeedStorage.close();
          if (rollbackStorage != null) await rollbackStorage.close();
          if (freshJsonStorage != null) await freshJsonStorage.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );
  });
}
