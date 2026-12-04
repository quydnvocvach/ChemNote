import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:chemnote/core/models/drawing_elements.dart';
import 'package:chemnote/core/models/note_page.dart';
import 'package:chemnote/core/models/notebook.dart';
import 'package:chemnote/core/providers/app_state.dart';
import 'package:chemnote/core/storage/local_storage_service.dart';
import 'package:chemnote/features/books/book_cover_card.dart';
import 'package:chemnote/features/books/book_edge_scrubber.dart';
import 'package:chemnote/features/books/book_models.dart';
import 'package:chemnote/features/books/book_page_flip_view.dart';
import 'package:chemnote/features/books/book_paginator.dart';
import 'package:chemnote/features/books/book_reader_screen.dart';
import 'package:chemnote/features/books/book_reader_sheets.dart';
import 'package:chemnote/features/books/book_world_screen.dart';
import 'package:chemnote/features/books/ebook_import_service.dart';
import 'package:chemnote/features/canvas/editor_toolbar.dart';
import 'package:chemnote/features/library/library_screen.dart';
import 'package:chemnote/features/pdf/pdf_import_service.dart';
import 'package:chemnote/features/sync/sync_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

NotePage _makePage(
  String id,
  int index,
  DateTime updatedAt, {
  bool isBookmarked = false,
  List<Stroke> strokes = const [],
  List<TextElement> textElements = const [],
  List<StickyNoteElement> stickyNotes = const [],
}) {
  return NotePage(
    id: id,
    index: index,
    templateType: PaperTemplateType.blank,
    paperColor: PaperColorType.cream,
    isBookmarked: isBookmarked,
    strokes: strokes,
    textElements: textElements,
    stickyNotes: stickyNotes,
    updatedAt: updatedAt,
  );
}

void main() {
  group('Book models & Notebook serialization', () {
    test('Notebook.isBook and bookAuthor JSON round-trip & legacy fallback', () {
      final now = DateTime.utc(2026, 9, 1, 10, 0);
      final book = Notebook(
        id: 'book-atkins-1',
        title: 'Hóa Lý Cơ Bản',
        coverStyle: 'classic',
        coverColorValue: 0xFF6B3F27,
        pages: [_makePage('bp-1', 0, now)],
        createdAt: now,
        updatedAt: now,
        isBook: true,
        bookAuthor: 'Peter Atkins',
        useFirstPageAsCover: true,
      );

      final encoded = jsonEncode(book.toJson());
      final decoded = Notebook.fromJson(
        jsonDecode(encoded) as Map<String, dynamic>,
      );

      expect(decoded.isBook, isTrue);
      expect(decoded.bookAuthor, 'Peter Atkins');
      expect(decoded.useFirstPageAsCover, isTrue);

      final clearedAuthor = decoded.copyWith(clearBookAuthor: true);
      expect(clearedAuthor.isBook, isTrue);
      expect(clearedAuthor.bookAuthor, isNull);

      final legacy = Notebook.fromJson({
        'id': 'legacy-nb',
        'title': 'Sổ tay cũ',
      });
      expect(legacy.isBook, isFalse);
      expect(legacy.bookAuthor, isNull);
    });

    test('BookViewModeX storage mapping and Vietnamese labels', () {
      expect(BookViewMode.flip.labelVi, 'Lật trang');
      expect(BookViewMode.scroll.labelVi, 'Lướt trang');
      expect(BookViewMode.flip.storageValue, 'flip');
      expect(BookViewMode.scroll.storageValue, 'scroll');

      expect(BookViewModeX.fromStorage('scroll'), BookViewMode.scroll);
      expect(BookViewModeX.fromStorage('SCROLL'), BookViewMode.scroll);
      expect(BookViewModeX.fromStorage(BookViewMode.scroll), BookViewMode.scroll);
      expect(BookViewModeX.fromStorage('flip'), BookViewMode.flip);
      expect(BookViewModeX.fromStorage('invalid'), BookViewMode.flip);
      expect(BookViewModeX.fromStorage(null), BookViewMode.flip);
    });

    test('BookProgressInfo computes progress, reading/finished states, bookmarks & annotations', () {
      final now = DateTime.utc(2026, 9, 2, 8, 0);

      // Empty book
      final emptyBook = Notebook(
        id: 'b-empty',
        title: 'Trống',
        pages: const [],
        createdAt: now,
        updatedAt: now,
        isBook: true,
      );
      final emptyInfo = BookProgressInfo.fromNotebook(emptyBook);
      expect(emptyInfo.totalPages, 0);
      expect(emptyInfo.currentPageIndex, 0);
      expect(emptyInfo.currentPageNumber, 0);
      expect(emptyInfo.progress, 0.0);
      expect(emptyInfo.percent, 0);
      expect(emptyInfo.isReading, isFalse);
      expect(emptyInfo.isFinished, isFalse);

      // Single-page book unopened vs opened
      final singleUnopened = Notebook(
        id: 'b-single',
        title: 'Đơn trang',
        pages: [_makePage('sp-0', 0, now)],
        createdAt: now,
        updatedAt: now,
        isBook: true,
      );
      final singleUnopenedInfo = BookProgressInfo.fromNotebook(singleUnopened);
      expect(singleUnopenedInfo.progress, 0.0);
      expect(singleUnopenedInfo.percent, 0);
      expect(singleUnopenedInfo.isFinished, isFalse);
      expect(singleUnopenedInfo.isReading, isFalse);

      final singleOpenedInfo = BookProgressInfo.fromNotebook(
        singleUnopened.copyWith(lastOpenedAt: now),
      );
      expect(singleOpenedInfo.progress, 1.0);
      expect(singleOpenedInfo.percent, 100);
      expect(singleOpenedInfo.isFinished, isTrue);
      expect(singleOpenedInfo.isReading, isFalse);

      // Multi-page reading book with bookmarks & 3 annotated pages
      const sampleStroke = Stroke(
        id: 's1',
        toolType: ToolType.fountainPen,
        colorValue: 0xFF1E293B,
        width: 2.0,
        points: [StrokePoint(x: 10, y: 10), StrokePoint(x: 40, y: 40)],
      );
      const sampleText = TextElement(
        id: 't1',
        x: 20,
        y: 20,
        text: 'Định luật Hess',
      );
      final sampleSticky = StickyNoteElement(
        id: 'st1',
        x: 30,
        y: 30,
        text: 'Ôn thi giữa kỳ',
        updatedAt: now,
      );

      final readingBook = Notebook(
        id: 'b-multi',
        title: 'Hóa Hữu Cơ Tập 1',
        pages: [
          _makePage('mp-0', 0, now, isBookmarked: true, strokes: const [sampleStroke]),
          _makePage('mp-1', 1, now, textElements: const [sampleText]),
          _makePage('mp-2', 2, now, isBookmarked: true, stickyNotes: [sampleSticky]),
          _makePage('mp-3', 3, now),
        ],
        createdAt: now,
        updatedAt: now,
        lastOpenedAt: now,
        lastPageIndex: 1,
        isBook: true,
      );
      final readingInfo = BookProgressInfo.fromNotebook(readingBook);
      expect(readingInfo.totalPages, 4);
      expect(readingInfo.currentPageIndex, 1);
      expect(readingInfo.currentPageNumber, 2);
      expect(readingInfo.progress, closeTo(0.5, 1e-6));
      expect(readingInfo.percent, 50);
      expect(readingInfo.isReading, isTrue);
      expect(readingInfo.isFinished, isFalse);
      expect(readingInfo.bookmarkCount, 2);
      expect(readingInfo.annotatedPagesCount, 3);

      // Finished multi-page book
      final finishedInfo = BookProgressInfo.fromNotebook(
        readingBook.copyWith(lastPageIndex: 3),
      );
      expect(finishedInfo.currentPageIndex, 3);
      expect(finishedInfo.currentPageNumber, 4);
      expect(finishedInfo.progress, 1.0);
      expect(finishedInfo.percent, 100);
      expect(finishedInfo.isFinished, isTrue);
      expect(finishedInfo.isReading, isFalse);
    });
  });

  group('AppState Book World isolation & persistence', () {
    late Directory tempDir;
    late AppState appState;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('chemnote_book_world_');
      appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
    });

    tearDown(() {
      appState.dispose();
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('books are strictly isolated from Notes shelf and prefs persist in pen_prefs.json', () async {
      final now = DateTime.utc(2026, 9, 3, 9, 0);
      final note = await appState.createNotebook(title: 'Ghi chú Hóa Phân Tích');
      await appState.toggleFavorite(note.id);

      final book = await appState.createBook(
        title: 'Nguyên Lý Hóa Học',
        author: 'Zumdahl',
        pages: [
          _makePage('bk-p0', 0, now),
          _makePage('bk-p1', 1, now),
          _makePage('bk-p2', 2, now),
        ],
      );
      await appState.toggleFavorite(book.id);

      expect(appState.activeNotebooks.map((n) => n.id), [note.id]);
      expect(appState.favoriteNotebooks.map((n) => n.id), [note.id]);
      expect(appState.getNotebooksInFolder(null).map((n) => n.id), [note.id]);

      expect(appState.activeBooks.map((b) => b.id), [book.id]);
      expect(appState.favoriteBooks.map((b) => b.id), [book.id]);

      // Metadata update
      await appState.updateBookMeta(
        book.id,
        title: 'Nguyên Lý Hóa Học (Bản mới)',
        author: 'Steven Zumdahl',
        coverColorValue: 0xFF2D4A3E,
        useFirstPageAsCover: false,
      );
      final updatedBook = appState.getNotebookById(book.id)!;
      expect(updatedBook.title, 'Nguyên Lý Hóa Học (Bản mới)');
      expect(updatedBook.bookAuthor, 'Steven Zumdahl');
      expect(updatedBook.coverColorValue, 0xFF2D4A3E);
      expect(updatedBook.useFirstPageAsCover, isFalse);

      // Reading progress save & reset
      await appState.markNotebookOpened(book.id);
      await appState.saveNotebookViewportState(
        book.id,
        lastPageIndex: 2,
        lastScrollOffsetY: 1200.0,
        lastZoomScale: 1.25,
        flushImmediately: true,
      );
      expect(appState.getNotebookById(book.id)!.lastPageIndex, 2);

      await appState.resetBookProgress(book.id);
      final resetBook = appState.getNotebookById(book.id)!;
      expect(resetBook.lastPageIndex, 0);
      expect(resetBook.lastOpenedAt, isNull);
      expect(resetBook.lastScrollOffsetY, isNull);

      // Persist book reader preferences in pen_prefs.json and reload cleanly
      appState.setBookViewMode(BookViewMode.scroll);
      appState.setBookFlipSoundEnabled(false);
      appState.setBookFlipSoundVolume(0.42);
      await appState.storage.flushSidecarWrites();

      final reloaded = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
      try {
        await reloaded.loadAll();
        expect(reloaded.bookViewMode, BookViewMode.scroll);
        expect(reloaded.bookFlipSoundEnabled, isFalse);
        expect(reloaded.bookFlipSoundVolume, closeTo(0.42, 1e-6));
        expect(reloaded.activeBooks.map((b) => b.id), [book.id]);
        expect(reloaded.activeNotebooks.map((n) => n.id), [note.id]);
      } finally {
        reloaded.dispose();
      }
    });
  });

  group('Book Reader Toolbar & Settings Drawer widgets', () {
    testWidgets('EditorToolBar(bookMode: true) exposes ONLY requested book tools while bookMode: false retains all note tools', (tester) async {
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      Widget buildToolbar({required bool bookMode}) {
        return MaterialApp(
          home: Scaffold(
            body: EditorToolBar(
              bookMode: bookMode,
              activeTool: EditorTool.fountainPen,
              lastPenTool: EditorTool.fountainPen,
              activeColor: const Color(0xFF1E293B),
              canUndo: true,
              canRedo: false,
              rulerVisible: false,
              calculatorVisible: false,
              palmRejectionEnabled: true,
              stylusPanMode: false,
              isRecordingAudio: false,
              onUndo: () {},
              onRedo: () {},
              onSelectTool: (_) {},
              onOpenPenPopover: () {},
              onOpenEraserPopover: () {},
              onInsertImage: () {},
              onOpenStickerPicker: () {},
              onAddStickyNote: () {},
              onToggleRuler: () {},
              onToggleCalculator: () {},
              onTogglePalmRejection: () {},
              onToggleStylusPan: () {},
              onToggleAudioRecording: () {},
              onSelectColor: (_) {},
              onOpenColorPalette: () {},
            ),
          ),
        );
      }

      // 1. Book mode toolbar: ONLY Undo/Redo, Pen, Highlighter, Lasso, Laser Pointer, 2 hand features, color palette
      await tester.pumpWidget(buildToolbar(bookMode: true));
      await tester.pump();
      expect(tester.takeException(), isNull);

      expect(find.byIcon(Icons.undo_rounded), findsOneWidget);
      expect(find.byIcon(Icons.redo_rounded), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
      expect(find.byIcon(Icons.border_color_outlined), findsOneWidget);
      expect(find.byTooltip('Lasso chọn tự do'), findsOneWidget);
      expect(find.byIcon(Icons.flare_rounded), findsOneWidget);
      expect(find.byIcon(Icons.do_not_touch_outlined), findsOneWidget);
      expect(find.byIcon(Icons.pan_tool_alt_outlined), findsOneWidget);
      expect(find.byIcon(Icons.palette_outlined), findsOneWidget);

      // Excluded tools in book mode
      expect(find.byIcon(Icons.auto_fix_normal_outlined), findsNothing);
      expect(find.byIcon(Icons.hexagon_outlined), findsNothing);
      expect(find.byIcon(Icons.add_photo_alternate_outlined), findsNothing);
      expect(find.byIcon(Icons.biotech_outlined), findsNothing);
      expect(find.byIcon(Icons.sticky_note_2_outlined), findsNothing);
      expect(find.byIcon(Icons.visibility_off_outlined), findsNothing);
      expect(find.byIcon(Icons.straighten_rounded), findsNothing);
      expect(find.byIcon(Icons.calculate_outlined), findsNothing);
      expect(find.byIcon(Icons.mic_none_rounded), findsNothing);

      // 2. Normal Notes toolbar: all existing tools intact
      await tester.pumpWidget(buildToolbar(bookMode: false));
      await tester.pump();
      expect(tester.takeException(), isNull);

      expect(find.byIcon(Icons.auto_fix_normal_outlined), findsOneWidget);
      expect(find.byIcon(Icons.hexagon_outlined), findsOneWidget);
      expect(find.byIcon(Icons.add_photo_alternate_outlined), findsOneWidget);
      expect(find.byIcon(Icons.biotech_outlined), findsOneWidget);
      expect(find.byIcon(Icons.sticky_note_2_outlined), findsOneWidget);
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
      expect(find.byIcon(Icons.straighten_rounded), findsOneWidget);
      expect(find.byIcon(Icons.calculate_outlined), findsOneWidget);
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);
    });

    testWidgets('EditorSettingsDrawer(bookMode: true) retains existing settings and adds book reading controls', (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final tempDir = Directory.systemTemp.createTempSync('chemnote_drawer_');
      final appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
      addTearDown(() {
        appState.dispose();
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });

      final now = DateTime.now();
      final book = Notebook(
        id: 'drawer-book-1',
        title: 'Sách Kiểm Thử',
        pages: [_makePage('dp-0', 0, now)],
        createdAt: now,
        updatedAt: now,
        isBook: true,
      );

      BookViewMode? changedMode;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EditorSettingsDrawer(
              bookMode: true,
              notebook: book,
              activePageIndex: 0,
              isCurrentPageBookmarked: false,
              refreshRateHz: 144.0,
              appState: appState,
              onToggleBookmark: () {},
              onOpenTemplateSwitcher: () {},
              onToggleOrientation: () {},
              onClearPage: () {},
              onDeletePage: () {},
              onImportPdf: () {},
              onExportPdf: () {},
              onPickPdfExportDir: () {},
              onToggleLockNotebook: () {},
              onCheckForUpdate: () {},
              onChangeBookViewMode: (mode) => changedMode = mode,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // New book reading controls
      expect(find.text('Chế độ đọc sách'), findsOneWidget);
      expect(find.text('Lật trang'), findsOneWidget);
      expect(find.text('Lướt trang'), findsOneWidget);
      expect(find.text('Âm thanh lật sách chân thật'), findsOneWidget);
      expect(find.text('Âm lượng lật giấy'), findsOneWidget);
      expect(find.text('Kiểu âm thanh lật giấy'), findsOneWidget);
      expect(find.text('Âm 1'), findsOneWidget);
      expect(find.text('Âm 2'), findsOneWidget);
      expect(find.text('Âm 3'), findsOneWidget);
      expect(find.text('Ngẫu nhiên'), findsOneWidget);

      // Existing settings preserved intact
      expect(find.text('Thư mục xuất PDF mặc định'), findsOneWidget);
      expect(find.text('Cài đặt nâng cao (MatePad & M-Pencil 3)'), findsOneWidget);
      expect(find.text('Cuộn dọc liên tiếp'), findsOneWidget);
      expect(find.text('Chuyển động giấy tự do'), findsOneWidget);

      await tester.tap(find.text('Lướt trang'));
      await tester.pump();
      expect(changedMode, BookViewMode.scroll);
    });
  });

  group('BookPageFlipView widget tests', () {
    testWidgets('renders pages, triggers onPageChanged & onFlipSoundTrigger, and locks swipe when canSwipeFlip is false', (tester) async {
      tester.view.physicalSize = const Size(640, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final controller = PageController(initialPage: 0);
      addTearDown(controller.dispose);

      final changedPages = <int>[];
      final soundEvents = <({bool forward, double intensity})>[];
      int currentIdx = 0;

      Widget buildView({required bool canSwipeFlip}) {
        return MaterialApp(
          home: Scaffold(
            body: BookPageFlipView(
              pageController: controller,
              pageCount: 3,
              currentPageIndex: currentIdx,
              canSwipeFlip: canSwipeFlip,
              allowTapEdgeFlip: true,
              isDarkBackdrop: false,
              showBottomBar: true,
              onPageChanged: (i) {
                currentIdx = i;
                changedPages.add(i);
              },
              onFlipSoundTrigger: (forward, intensity) {
                soundEvents.add((forward: forward, intensity: intensity));
              },
              pageBuilder: (_, index) => ColoredBox(
                color: Colors.white,
                child: Center(child: Text('Book Page ${index + 1}')),
              ),
              pageSizeForIndex: (_) => const Size(595, 842),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildView(canSwipeFlip: true));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Book Page 1'), findsOneWidget);
      expect(find.text('Trang 1 / 3 · 33%'), findsOneWidget);

      // Turn to page 2 via next chevron button
      await tester.tap(find.byIcon(Icons.chevron_right_rounded));
      await tester.pumpAndSettle();

      expect(changedPages, [1]);
      expect(soundEvents.length, 1);
      expect(soundEvents.first.forward, isTrue);
      expect(find.text('Book Page 2'), findsOneWidget);
      expect(find.text('Trang 2 / 3 · 67%'), findsOneWidget);

      // Lock swipe flipping (simulating active stylus writing)
      await tester.pumpWidget(buildView(canSwipeFlip: false));
      await tester.pump();

      await tester.drag(find.byType(PageView), const Offset(-320, 0));
      await tester.pumpAndSettle();

      // Page must stay on page 2 and no new flip event should fire
      expect(changedPages, [1]);
      expect(soundEvents.length, 1);
      expect(find.text('Trang 2 / 3 · 67%'), findsOneWidget);
    });
  });

  group('BookWorldScreen & LibraryScreen integration tests', () {
    late Directory tempDir;
    late AppState appState;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('chemnote_book_ui_');
      appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
    });

    tearDown(() {
      appState.dispose();
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    testWidgets('BookWorldScreen renders empty sanctuary when no books exist', (tester) async {
      tester.view.physicalSize = const Size(760, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: appState,
          child: const MaterialApp(home: BookWorldScreen()),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      expect(find.text('Thế giới Sách'), findsOneWidget);
      expect(find.text('Kệ sách đang chờ trang đầu tiên'), findsOneWidget);
      expect(find.text('Nhập cuốn sách đầu tiên'), findsOneWidget);
    });

    testWidgets('BookWorldScreen renders populated shelf and switches filters cleanly', (tester) async {
      tester.view.physicalSize = const Size(760, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final now = DateTime.utc(2026, 9, 4, 12, 0);
      await tester.runAsync(() async {
        final readingFav = await appState.createBook(
          title: 'Hóa Học Lượng Tử',
          author: 'Levine',
          pages: [
            _makePage('q0', 0, now),
            _makePage('q1', 1, now),
            _makePage('q2', 2, now),
          ],
        );
        await appState.toggleFavorite(readingFav.id);
        await appState.markNotebookOpened(readingFav.id);
        await appState.saveNotebookViewportState(
          readingFav.id,
          lastPageIndex: 1,
          flushImmediately: true,
        );

        final finishedBook = await appState.createBook(
          title: 'Hóa Vô Cơ Thực Hành',
          author: 'Miessler',
          pages: [
            _makePage('v0', 0, now),
            _makePage('v1', 1, now),
          ],
        );
        await appState.saveNotebookViewportState(
          finishedBook.id,
          lastPageIndex: 1,
          flushImmediately: true,
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: appState,
          child: const MaterialApp(home: BookWorldScreen()),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      expect(find.text('TIẾP TỤC ĐỌC'), findsOneWidget);
      expect(find.byType(BookShelfCard), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byType(BookShelfCard),
          matching: find.text('Hóa Học Lượng Tử'),
        ),
        findsAtLeastNWidgets(1),
      );
      expect(
        find.descendant(
          of: find.byType(BookShelfCard),
          matching: find.text('Hóa Vô Cơ Thực Hành'),
        ),
        findsAtLeastNWidgets(1),
      );

      // Filter: Yêu thích
      await tester.tap(
        find.descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.text('Yêu thích'),
        ),
      );
      await tester.pump();
      expect(find.byType(BookShelfCard), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(BookShelfCard),
          matching: find.text('Hóa Học Lượng Tử'),
        ),
        findsAtLeastNWidgets(1),
      );

      // Filter: Hoàn thành
      await tester.tap(
        find.descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.text('Hoàn thành'),
        ),
      );
      await tester.pump();
      expect(find.byType(BookShelfCard), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(BookShelfCard),
          matching: find.text('Hóa Vô Cơ Thực Hành'),
        ),
        findsAtLeastNWidgets(1),
      );
    });

    testWidgets('LibraryScreen sidebar shows Thế giới Sách directly below Cài đặt & Cập nhật', (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: appState,
          child: const MaterialApp(home: LibraryScreen()),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      final settingsFinder = find.text('Cài đặt & Cập nhật');
      final bookWorldFinder = find.text('Thế giới Sách');
      expect(settingsFinder, findsOneWidget);
      expect(bookWorldFinder, findsOneWidget);

      final settingsPos = tester.getTopLeft(settingsFinder);
      final bookWorldPos = tester.getTopLeft(bookWorldFinder);
      expect(bookWorldPos.dy, greaterThan(settingsPos.dy));

      // Tapping Thế giới Sách navigates into BookWorldScreen
      await tester.tap(bookWorldFinder);
      await tester.pumpAndSettle();
      expect(find.byType(BookWorldScreen), findsOneWidget);
    });
  });

  group('Phase 2: 4 Reading Themes, Fonts, EPUB/TXT/MD Parsers & Sidecar Isolation', () {
    test('BookReadingTheme (4 paper themes + legacy migration) and BookFontFamily mappings', () {
      expect(BookReadingTheme.values.length, 4);
      expect(BookReadingTheme.white.labelVi, 'Trắng');
      expect(BookReadingTheme.cream.labelVi, 'Kem');
      expect(BookReadingTheme.mattePaper.labelVi, 'Giấy mịn');
      expect(BookReadingTheme.kraftYellow.labelVi, 'Kraft vàng nhạt');

      expect(BookReadingTheme.white.paperTextureAsset, isNull);
      expect(BookReadingTheme.cream.paperTextureAsset, isNull);
      expect(
        BookReadingTheme.mattePaper.paperTextureAsset,
        'assets/textures/paper_matte.jpg',
      );
      expect(
        BookReadingTheme.kraftYellow.paperTextureAsset,
        'assets/textures/paper_kraft.jpg',
      );
      expect(BookReadingTheme.mattePaper.pdfTextureOverlayOpacity, greaterThan(0));
      expect(BookReadingTheme.kraftYellow.pdfTextureOverlayOpacity, greaterThan(0));

      expect(BookReadingTheme.white.pdfTintColor, isNull);
      expect(BookReadingTheme.cream.pdfTintColor, isNotNull);
      expect(BookReadingTheme.mattePaper.pdfTintColor, isNotNull);
      expect(BookReadingTheme.kraftYellow.pdfTintColor, isNotNull);

      for (final theme in BookReadingTheme.values) {
        expect(BookReadingThemeX.fromStorage(theme.storageValue), theme);
        expect(theme.cssBackgroundHex, startsWith('#'));
        expect(theme.cssTextHex, startsWith('#'));
      }
      // Legacy v3.9 storage compatibility
      expect(
        BookReadingThemeX.fromStorage('eInkGray'),
        BookReadingTheme.mattePaper,
      );
      expect(
        BookReadingThemeX.fromStorage('dark'),
        BookReadingTheme.kraftYellow,
      );
      expect(BookReadingThemeX.fromStorage('unknown'), BookReadingTheme.cream);
      expect(BookReadingThemeX.fromStorage(null), BookReadingTheme.cream);

      expect(BookFontFamily.values.length, 3);
      expect(BookFontFamily.serif.labelVi, 'Literata / Serif');
      expect(BookFontFamily.literary.labelVi, 'Cormorant');
      expect(BookFontFamily.sans.labelVi, 'Sans hiện đại');
      for (final family in BookFontFamily.values) {
        expect(BookFontFamilyX.fromStorage(family.storageValue), family);
        expect(family.cssFontFamily, isNotEmpty);
      }
      expect(BookFontFamilyX.fromStorage('unknown'), BookFontFamily.serif);
    });

    test('EbookImportService.parseEpubBytes extracts metadata/TOC and aggressively strips CSS & inline colors', () {
      const containerXml = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

      const opfXml = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Nhiệt Động Lực Học Hóa Học</dc:title>
    <dc:creator>Peter Atkins</dc:creator>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
  </spine>
</package>''';

      const ncxXml = '''<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/">
  <navMap>
    <navPoint id="np1" playOrder="1">
      <navLabel><text>Chương 1: Nguyên lý thứ nhất</text></navLabel>
      <content src="ch1.xhtml"/>
    </navPoint>
  </navMap>
</ncx>''';

      const ch1Xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head>
    <link rel="stylesheet" type="text/css" href="override.css"/>
    <style>body { color: #ff0000; background: #000000; }</style>
  </head>
  <body bgcolor="#000000" style="background-color: yellow;">
    <h1 style="color: red;">Chương 1</h1>
    <p color="blue" style="color:#00ff00; font-size: 9px;">Biến thiên nội năng ΔU = q + w.</p>
  </body>
</html>''';

      final archive = Archive()
        ..addFile(
          ArchiveFile(
            'META-INF/container.xml',
            utf8.encode(containerXml).length,
            utf8.encode(containerXml),
          ),
        )
        ..addFile(
          ArchiveFile(
            'OEBPS/content.opf',
            utf8.encode(opfXml).length,
            utf8.encode(opfXml),
          ),
        )
        ..addFile(
          ArchiveFile(
            'OEBPS/toc.ncx',
            utf8.encode(ncxXml).length,
            utf8.encode(ncxXml),
          ),
        )
        ..addFile(
          ArchiveFile(
            'OEBPS/ch1.xhtml',
            utf8.encode(ch1Xhtml).length,
            utf8.encode(ch1Xhtml),
          ),
        );
      final epubBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);

      final parsed = EbookImportService.parseEpubBytes(epubBytes);
      expect(parsed.title, 'Nhiệt Động Lực Học Hóa Học');
      expect(parsed.author, 'Peter Atkins');
      expect(parsed.chapters.length, 1);
      expect(parsed.chapters.first.title, 'Chương 1: Nguyên lý thứ nhất');
      expect(parsed.chapters.first.plainText, contains('Biến thiên nội năng ΔU = q + w.'));

      final cleanedHtml = parsed.chapters.first.htmlBody.toLowerCase();
      expect(cleanedHtml.contains('<style'), isFalse);
      expect(cleanedHtml.contains('<link'), isFalse);
      expect(cleanedHtml.contains('style='), isFalse);
      expect(cleanedHtml.contains('bgcolor='), isFalse);
      expect(cleanedHtml.contains('color='), isFalse);
    });

    test('EbookImportService.parseMarkdownText, parsePlainText, and buildStyledBookHtml', () {
      const md = '''# Phần I: Cân bằng hóa học
Hằng số cân bằng **K** phụ thuộc vào *nhiệt độ*.

> Nguyên lý Le Chatelier giải thích chiều chuyển dịch cân bằng.

## 1.1 Ảnh hưởng của áp suất
- Tăng áp suất làm chuyển dịch về phía ít mol khí hơn.
''';
      final mdChapters = EbookImportService.parseMarkdownText(md, 'Fallback');
      expect(mdChapters.length, 2);
      expect(mdChapters[0].title, 'Phần I: Cân bằng hóa học');
      expect(mdChapters[0].level, 0);
      expect(mdChapters[0].htmlBody, contains('<strong>K</strong>'));
      expect(mdChapters[0].htmlBody, contains('<blockquote>'));
      expect(mdChapters[1].title, '1.1 Ảnh hưởng của áp suất');
      expect(mdChapters[1].level, 1);

      const txt = '''Chương 1: Cấu tạo nguyên tử
Electron chuyển động trong các orbital lượng tử.

Chương 2: Liên kết hóa học
Liên kết cộng hóa trị hình thành nhờ cặp electron chung.
''';
      final txtChapters = EbookImportService.parsePlainText(txt, 'Hóa Đại Cương');
      expect(txtChapters.length, 2);
      expect(txtChapters[0].title, 'Chương 1: Cấu tạo nguyên tử');
      expect(txtChapters[1].title, 'Chương 2: Liên kết hóa học');

      final styledHtml = EbookImportService.buildStyledBookHtml(
        chapters: txtChapters,
        theme: BookReadingTheme.mattePaper,
        fontFamily: BookFontFamily.literary,
        fontSize: 20.0,
        lineHeight: 1.8,
        horizontalMargin: 60.0,
      );
      expect(styledHtml, contains(BookReadingTheme.mattePaper.cssBackgroundHex));
      expect(styledHtml, contains(BookReadingTheme.mattePaper.cssTextHex));
      expect(styledHtml, contains(BookFontFamily.literary.cssFontFamily));
      expect(styledHtml, contains('20.0pt'));
      expect(styledHtml, contains('1.80'));
      expect(styledHtml, contains('60px'));
    });

    test('EbookImportService.parseMobiBytes decompresses PalmDOC LZ77, parses MOBI/EXTH metadata, strips CSS & handles DRM', () {
      expect(EbookImportService.supportedExtensions, contains('mobi'));

      Uint8List compressPalmDocLz77(Uint8List raw) {
        final out = <int>[];
        int i = 0;
        while (i < raw.length) {
          int bestDist = 0;
          int bestLen = 0;
          final maxDist = i < 2047 ? i : 2047;
          for (int dist = 1; dist <= maxDist; dist++) {
            int matchLen = 0;
            while (matchLen < 10 &&
                i + matchLen < raw.length &&
                raw[i - dist + matchLen] == raw[i + matchLen]) {
              matchLen++;
            }
            if (matchLen >= 3 && matchLen > bestLen) {
              bestLen = matchLen;
              bestDist = dist;
              if (bestLen == 10) break;
            }
          }
          if (bestLen >= 3) {
            final pair = 0x8000 | (bestDist << 3) | (bestLen - 3);
            out.add((pair >> 8) & 0xFF);
            out.add(pair & 0xFF);
            i += bestLen;
            continue;
          }
          final b = raw[i];
          if (b == 0x20 &&
              i + 1 < raw.length &&
              raw[i + 1] >= 0x40 &&
              raw[i + 1] <= 0x7F) {
            out.add(raw[i + 1] ^ 0x80);
            i += 2;
          } else if (b == 0x00 || (b >= 0x09 && b <= 0x7F)) {
            out.add(b);
            i++;
          } else {
            final chunk = <int>[];
            while (i < raw.length &&
                chunk.length < 8 &&
                (raw[i] < 0x09 && raw[i] != 0x00 || raw[i] >= 0x80)) {
              chunk.add(raw[i++]);
            }
            out.add(chunk.length);
            out.addAll(chunk);
          }
        }
        return Uint8List.fromList(out);
      }

      Uint8List buildMobiBinary({
        required String html,
        required String exthAuthor,
        required String exthTitle,
        int compression = 2,
        int encryptionType = 0,
      }) {
        final rawText = Uint8List.fromList(utf8.encode(html));
        final textPayload =
            compression == 2 ? compressPalmDocLz77(rawText) : rawText;

        final authorBytes = utf8.encode(exthAuthor);
        final titleBytes = utf8.encode(exthTitle);
        final fallbackNameBytes = utf8.encode('Fallback Mobi Name');

        const int mobiHeaderLen = 232;
        final int exthLen =
            12 + (8 + authorBytes.length) + (8 + titleBytes.length);
        final int fullNameOffset = 16 + mobiHeaderLen + exthLen;
        final int rec0Len = fullNameOffset + fallbackNameBytes.length;

        final rec0 = Uint8List(rec0Len);
        final r0 = ByteData.sublistView(rec0);
        // PalmDOC 16-byte header
        r0.setUint16(0, compression, Endian.big);
        r0.setUint32(4, rawText.length, Endian.big);
        r0.setUint16(8, 1, Endian.big); // textRecordCount
        r0.setUint16(10, 4096, Endian.big);
        r0.setUint16(12, encryptionType, Endian.big);
        // MOBI header at offset 16
        rec0.setRange(16, 20, utf8.encode('MOBI'));
        r0.setUint32(20, mobiHeaderLen, Endian.big);
        r0.setUint32(24, 2, Endian.big);
        r0.setUint32(28, 65001, Endian.big); // UTF-8
        r0.setUint32(84, fullNameOffset, Endian.big);
        r0.setUint32(88, fallbackNameBytes.length, Endian.big);
        r0.setUint32(128, 0x40, Endian.big); // EXTH present
        r0.setUint16(242, 0, Endian.big); // extraDataFlags
        // EXTH header at offset 16 + 232 = 248
        final int exthStart = 16 + mobiHeaderLen;
        rec0.setRange(exthStart, exthStart + 4, utf8.encode('EXTH'));
        r0.setUint32(exthStart + 4, exthLen, Endian.big);
        r0.setUint32(exthStart + 8, 2, Endian.big);
        int pos = exthStart + 12;
        r0.setUint32(pos, 100, Endian.big); // Author
        r0.setUint32(pos + 4, 8 + authorBytes.length, Endian.big);
        rec0.setRange(pos + 8, pos + 8 + authorBytes.length, authorBytes);
        pos += 8 + authorBytes.length;
        r0.setUint32(pos, 503, Endian.big); // Updated Title
        r0.setUint32(pos + 4, 8 + titleBytes.length, Endian.big);
        rec0.setRange(pos + 8, pos + 8 + titleBytes.length, titleBytes);
        // Full name
        rec0.setRange(
          fullNameOffset,
          fullNameOffset + fallbackNameBytes.length,
          fallbackNameBytes,
        );

        // PalmDB 78-byte header + 2 * 8-byte record entries = 94 bytes
        const int dataStart = 78 + 2 * 8;
        final fileBytes = Uint8List(dataStart + rec0.length + textPayload.length);
        final fbd = ByteData.sublistView(fileBytes);
        final pdbNameBytes = utf8.encode('Hoa_Hoc_MOBI');
        fileBytes.setRange(0, pdbNameBytes.length, pdbNameBytes);
        fbd.setUint16(76, 2, Endian.big); // numRecords = 2
        fbd.setUint32(78, dataStart, Endian.big);
        fbd.setUint32(86, dataStart + rec0.length, Endian.big);
        fileBytes.setRange(dataStart, dataStart + rec0.length, rec0);
        fileBytes.setRange(
          dataStart + rec0.length,
          dataStart + rec0.length + textPayload.length,
          textPayload,
        );
        return fileBytes;
      }

      const sampleMobiHtml = '''<html><head><style>body{color:red;background:#000;}</style></head>
<body bgcolor="#000000" style="color:yellow;">
<h1 style="color:red;">Chương 1: Nguyên tử</h1>
<p><font color="blue">Cấu tạo nguyên tử và năng lượng liên kết.</font> Năng lượng liên kết quyết định độ bền phân tử.</p>
<mbp:pagebreak/>
<h2>Chương 2: Phản ứng oxi hóa khử</h2>
<p style="font-size:9px;">Quá trình nhường và nhận electron.</p>
</body></html>''';

      final mobiBytes = buildMobiBinary(
        html: sampleMobiHtml,
        exthAuthor: 'Nguyễn Đình Soa',
        exthTitle: 'Hóa Học Đại Cương Toàn Tập',
        compression: 2,
        encryptionType: 0,
      );

      final parsed = EbookImportService.parseMobiBytes(mobiBytes);
      expect(parsed.title, 'Hóa Học Đại Cương Toàn Tập');
      expect(parsed.author, 'Nguyễn Đình Soa');
      expect(parsed.chapters.length, 2);
      expect(parsed.chapters[0].title, 'Chương 1: Nguyên tử');
      expect(
        parsed.chapters[0].plainText,
        contains('Cấu tạo nguyên tử và năng lượng liên kết.'),
      );
      expect(parsed.chapters[1].title, 'Chương 2: Phản ứng oxi hóa khử');
      expect(
        parsed.chapters[1].plainText,
        contains('Quá trình nhường và nhận electron.'),
      );

      final ch0HtmlLower = parsed.chapters[0].htmlBody.toLowerCase();
      expect(ch0HtmlLower.contains('<style'), isFalse);
      expect(ch0HtmlLower.contains('style='), isFalse);
      expect(ch0HtmlLower.contains('color='), isFalse);
      expect(ch0HtmlLower.contains('bgcolor='), isFalse);
      expect(ch0HtmlLower.contains('<font'), isFalse);
      expect(ch0HtmlLower.contains('mbp:'), isFalse);

      // DRM-encrypted MOBI (encryptionType == 2) throws PdfImportException cleanly
      final drmMobi = buildMobiBinary(
        html: '<p>DRM protected</p>',
        exthAuthor: 'DRM Author',
        exthTitle: 'DRM Book',
        compression: 1,
        encryptionType: 2,
      );
      expect(
        () => EbookImportService.parseMobiBytes(drmMobi),
        throwsA(isA<PdfImportException>()),
      );

      // HUFF/CDIC MOBI (compression == 17480) throws PdfImportException cleanly
      final huffMobi = buildMobiBinary(
        html: '<p>HUFF</p>',
        exthAuthor: 'Author',
        exthTitle: 'Huff Book',
        compression: 17480,
        encryptionType: 0,
      );
      expect(
        () => EbookImportService.parseMobiBytes(huffMobi),
        throwsA(isA<PdfImportException>()),
      );
    });

    test('BookTextContent sidecar isolation, typography prefs persistence, and createNoteFromBookExcerpt', () async {
      final tempDir = Directory.systemTemp.createTempSync('chemnote_phase2_');
      final appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );

      try {
        final now = DateTime.utc(2026, 9, 5, 10, 0);
        final book = await appState.createBook(
          title: 'Hóa Hữu Cơ Nâng Cao',
          author: 'Clayden',
          pages: [_makePage('cl-0', 0, now), _makePage('cl-1', 1, now)],
        );

        final sidecar = BookTextContent(
          bookId: book.id,
          sourceFormat: 'epub',
          toc: const [
            BookTocEntry(title: 'Chương 1: Cơ chế SN1/SN2', pageIndex: 0, level: 0),
            BookTocEntry(title: '1.1 Lập thể', pageIndex: 1, level: 1),
          ],
          pageTexts: const [
            'Phản ứng SN2 xảy ra đồng thời theo cơ chế nghịch đảo cấu hình Walden.',
            'Phản ứng SN1 đi qua trung gian carbocation phẳng.',
          ],
          chapters: const [
            BookChapterData(
              title: 'Chương 1: Cơ chế SN1/SN2',
              htmlBody: '<p>SN2 và SN1</p>',
              plainText: 'SN2 và SN1',
              level: 0,
            ),
          ],
        );

        await appState.saveBookTextContent(sidecar);
        // Sidecar is NOT embedded inside Notebook JSON
        expect(book.toJson().containsKey('pageTexts'), isFalse);
        expect(book.toJson().containsKey('chapters'), isFalse);

        final loadedSidecar = await appState.loadBookTextContent(book.id);
        expect(loadedSidecar, isNotNull);
        expect(loadedSidecar!.sourceFormat, 'epub');
        expect(loadedSidecar.toc.length, 2);
        expect(loadedSidecar.pageTexts[0], contains('Walden'));

        // Typography & theme prefs persist in pen_prefs.json
        appState.setBookReadingTheme(BookReadingTheme.kraftYellow);
        appState.setBookFontFamily(BookFontFamily.sans);
        appState.setBookFontSize(22.0);
        appState.setBookLineHeight(1.85);
        appState.setBookHorizontalMargin(64.0);
        await appState.storage.flushSidecarWrites();

        final reloaded = AppState(
          storage: LocalStorageService(baseDirectory: tempDir),
        );
        try {
          await reloaded.loadAll();
          expect(reloaded.bookReadingTheme, BookReadingTheme.kraftYellow);
          expect(reloaded.bookFontFamily, BookFontFamily.sans);
          expect(reloaded.bookFontSize, closeTo(22.0, 1e-6));
          expect(reloaded.bookLineHeight, closeTo(1.85, 1e-6));
          expect(reloaded.bookHorizontalMargin, closeTo(64.0, 1e-6));
        } finally {
          reloaded.dispose();
        }

        // createNoteFromBookExcerpt -> new ChemNote notebook
        final createdNote = await appState.createNoteFromBookExcerpt(
          bookTitle: book.title,
          pageNumber: 1,
          excerpt: 'Phản ứng SN2 nghịch đảo cấu hình.',
        );
        expect(createdNote.isBook, isFalse);
        expect(createdNote.title, 'Ghi chú: Hóa Hữu Cơ Nâng Cao');
        expect(createdNote.pages.length, 1);
        expect(
          createdNote.pages.first.textElements.first.text,
          contains('— Trích từ "Hóa Hữu Cơ Nâng Cao" (Trang 1)'),
        );

        // createNoteFromBookExcerpt -> append to existing notebook
        final appendedNote = await appState.createNoteFromBookExcerpt(
          bookTitle: book.title,
          pageNumber: 2,
          excerpt: 'Trung gian carbocation phẳng.',
          targetNotebookId: createdNote.id,
        );
        expect(appendedNote.id, createdNote.id);
        expect(appendedNote.pages.length, 2);
        expect(
          appendedNote.pages.last.textElements.first.text,
          contains('Trang 2'),
        );

        // Deleting book also cleans up sidecar file
        await appState.deleteNotebook(book.id);
        expect(await appState.loadBookTextContent(book.id), isNull);
      } finally {
        await appState.flushPendingSaves();
        await appState.storage.flushSidecarWrites();
        appState.dispose();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });

  group('Phase 2: Book Reader Sheets & Google Drive Book Sync', () {
    testWidgets('showBookAppearanceSheet updates 4 paper themes & instant reflow notice; showBookTocAndToolsSheet jumps & creates note', (tester) async {
      tester.view.physicalSize = const Size(760, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final tempDir = Directory.systemTemp.createTempSync('chemnote_sheets_');
      final appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
      addTearDown(() {
        appState.dispose();
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });

      final now = DateTime.utc(2026, 9, 6, 8, 0);
      final book = Notebook(
        id: 'sheet-book-1',
        title: 'Sách Hóa Học Tập 2',
        pages: [
          _makePage('sb-0', 0, now, isBookmarked: true),
          _makePage('sb-1', 1, now),
        ],
        createdAt: now,
        updatedAt: now,
        isBook: true,
      );
      final content = BookTextContent(
        bookId: book.id,
        sourceFormat: 'epub',
        toc: const [
          BookTocEntry(title: 'Chương 1: Động hóa học', pageIndex: 0, level: 0),
          BookTocEntry(title: 'Chương 2: Xúc tác', pageIndex: 1, level: 0),
        ],
        pageTexts: const [
          'Tốc độ phản ứng phụ thuộc vào năng lượng hoạt hóa.\n\nChất xúc tác làm giảm năng lượng hoạt hóa.',
          'Xúc tác đồng thể và dị thể.',
        ],
        chapters: const [
          BookChapterData(
            title: 'Chương 1: Động hóa học',
            htmlBody: '<p>Động hóa học</p>',
            plainText: 'Động hóa học',
          ),
        ],
      );

      int? jumpedPage;
      String? capturedExcerpt;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Column(
                children: [
                  ElevatedButton(
                    onPressed: () => showBookAppearanceSheet(
                      context: ctx,
                      appState: appState,
                      hasReflowableChapters: true,
                    ),
                    child: const Text('Open Appearance'),
                  ),
                  ElevatedButton(
                    onPressed: () => showBookTocAndToolsSheet(
                      context: ctx,
                      appState: appState,
                      book: book,
                      currentPageIndex: 0,
                      textContent: content,
                      onJumpToPage: (idx) => jumpedPage = idx,
                      onCreateNoteFromExcerpt: (excerpt, _) async {
                        capturedExcerpt = excerpt;
                      },
                      initialTabIndex: 0,
                    ),
                    child: const Text('Open TOC'),
                  ),
                  ElevatedButton(
                    onPressed: () => showBookTocAndToolsSheet(
                      context: ctx,
                      appState: appState,
                      book: book,
                      currentPageIndex: 0,
                      textContent: content,
                      onJumpToPage: (idx) => jumpedPage = idx,
                      onCreateNoteFromExcerpt: (excerpt, _) async {
                        capturedExcerpt = excerpt;
                      },
                      initialTabIndex: 1,
                    ),
                    child: const Text('Open TTS & Excerpt'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 1. Appearance sheet: 4 real paper themes + instant-apply notice (no reformat button)
      await tester.tap(find.text('Open Appearance'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Trắng'), findsOneWidget);
      expect(find.text('Kem'), findsOneWidget);
      expect(find.text('Giấy mịn'), findsOneWidget);
      expect(find.text('Kraft vàng nhạt'), findsOneWidget);

      await tester.tap(find.text('Giấy mịn'));
      await tester.pump();
      expect(appState.bookReadingTheme, BookReadingTheme.mattePaper);

      await tester.tap(find.text('Kraft vàng nhạt'));
      await tester.pump();
      expect(appState.bookReadingTheme, BookReadingTheme.kraftYellow);

      final appearanceScrollable = find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .last;
      final instantNotice = find.text(
        'Thay đổi cỡ chữ, giãn dòng, lề và nền giấy áp dụng ngay lập tức!',
      );
      await tester.scrollUntilVisible(
        instantNotice,
        120.0,
        scrollable: appearanceScrollable,
      );
      await tester.pumpAndSettle();
      expect(instantNotice, findsOneWidget);
      expect(find.text('Áp dụng bố cục chữ cho sách'), findsNothing);

      // Close appearance sheet before opening TOC
      await tester.tap(find.byTooltip('Đóng'));
      await tester.pumpAndSettle();

      // 2. TOC tab: renders chapters & jumps on tap
      await tester.tap(find.text('Open TOC'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Chương 1: Động hóa học'), findsOneWidget);
      expect(find.text('Chương 2: Xúc tác'), findsOneWidget);
      await tester.tap(find.text('Chương 2: Xúc tác'));
      await tester.pumpAndSettle();
      expect(jumpedPage, 1);

      // 3. TTS & Excerpt tab: renders TTS bar & creates note from excerpt
      await tester.tap(find.text('Open TTS & Excerpt'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('EN Tiếng Anh'), findsOneWidget);
      expect(find.text('VI Tiếng Việt'), findsOneWidget);
      expect(find.text('Đọc ngay'), findsOneWidget);

      final ttsScrollable = find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .last;
      final newNoteChip = find.text('Tạo sổ ghi chú mới');
      await tester.scrollUntilVisible(
        newNoteChip,
        120.0,
        scrollable: ttsScrollable,
      );
      expect(newNoteChip, findsOneWidget);

      final createBtn = find.text('Tạo trang ghi chú từ đoạn này');
      await tester.scrollUntilVisible(
        createBtn,
        120.0,
        scrollable: ttsScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(createBtn);
      await tester.pumpAndSettle();
      expect(
        capturedExcerpt,
        'Tốc độ phản ứng phụ thuộc vào năng lượng hoạt hóa.',
      );

      // Unmount widget tree cleanly (addTearDown disposes appState and removes tempDir)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    test('SyncManager syncs Book JSON, custom cover, and books_content sidecar two-way in Demo Drive mode', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final tempDir = Directory.systemTemp.createTempSync('chemnote_book_sync_');
      final appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
      final syncManager = SyncManager(
        appState: appState,
        attachConnectivityListener: false,
        debounceDuration: const Duration(milliseconds: 20),
      );

      try {
        expect(
          SyncManager.bookContentRemoteAssetKey('book-abc'),
          'book_content_book-abc.json',
        );

        final root = await appState.storage.getRootDirectory();
        final coverFile = File(
          '${root.path}${Platform.pathSeparator}covers${Platform.pathSeparator}book_cover_demo.png',
        );
        await coverFile.parent.create(recursive: true);
        await coverFile.writeAsBytes(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);

        final now = DateTime.utc(2026, 9, 7, 10, 0);
        final book = await appState.createBook(
          title: 'Sách Đồng Bộ Drive',
          author: 'Atkins',
          pages: [_makePage('ds-0', 0, now)],
          customCoverImagePath: coverFile.path,
          useFirstPageAsCover: false,
        );
        expect(book.syncStatus, SyncStatus.pendingUpload);

        await appState.saveBookTextContent(
          BookTextContent(
            bookId: book.id,
            sourceFormat: 'epub',
            toc: const [BookTocEntry(title: 'Mở đầu', pageIndex: 0, level: 0)],
            pageTexts: const ['Nội dung đồng bộ hai chiều qua Google Drive.'],
            chapters: const [
              BookChapterData(
                title: 'Mở đầu',
                htmlBody: '<p>Nội dung đồng bộ</p>',
                plainText: 'Nội dung đồng bộ',
              ),
            ],
          ),
        );

        // Sign in Demo Drive and push Book JSON + cover + sidecar
        await syncManager.authService.signInDemo();
        await syncManager.syncNow(isManualSync: true);

        final syncedBook = appState.getNotebookById(book.id)!;
        expect(syncedBook.driveFileId, isNotNull);
        expect(syncedBook.syncStatus, SyncStatus.synced);

        // Simulate new device / missing local cover & missing local sidecar -> restoreFromDrive hydrates both!
        if (await coverFile.exists()) {
          await coverFile.delete();
        }
        await appState.storage.deleteBookContent(book.id);
        expect(await appState.loadBookTextContent(book.id), isNull);

        await syncManager.restoreFromDrive();
        final restoredBook = appState.getNotebookById(book.id)!;
        expect(restoredBook.isBook, isTrue);
        expect(restoredBook.bookAuthor, 'Atkins');
        expect(restoredBook.customCoverImagePath, isNotNull);
        expect(await File(restoredBook.customCoverImagePath!).exists(), isTrue);

        final restoredSidecar = await appState.loadBookTextContent(book.id);
        expect(restoredSidecar, isNotNull);
        expect(restoredSidecar!.toc.first.title, 'Mở đầu');
        expect(
          restoredSidecar.pageTexts.first,
          contains('Google Drive'),
        );

        // Deleting book queues Drive cleanup & clears cleanly on sync
        await appState.deleteNotebook(book.id);
        expect(syncManager.pendingDeleteNotebookIds, contains(book.id));
        await syncManager.syncNow(isManualSync: true);
        expect(syncManager.pendingDeleteNotebookIds, isNot(contains(book.id)));
      } finally {
        syncManager.dispose();
        await appState.flushPendingSaves();
        await appState.storage.flushSidecarWrites();
        appState.dispose();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });

  group('v3.10.0: BookPaginator, BookEdgeScrubber & BookReaderScreen', () {
    test('BookPaginator.paginate reflows chapters, builds TOC, and preserves char anchor on font resize', () {
      TestWidgetsFlutterBinding.ensureInitialized();

      final ch1Text = [
        List.filled(
          16,
          'Phản ứng hóa học xảy ra nhanh hơn khi chất xúc tác làm giảm năng lượng hoạt hóa.',
        ).join(' '),
        List.filled(
          14,
          'Tốc độ phản ứng phụ thuộc vào nồng độ, nhiệt độ, áp suất và diện tích bề mặt tiếp xúc.',
        ).join(' '),
      ].join('\n\n');

      final ch2Text = [
        List.filled(
          16,
          'Cân bằng hóa học là trạng thái động khi tốc độ phản ứng thuận bằng tốc độ phản ứng nghịch.',
        ).join(' '),
        List.filled(
          12,
          'Theo nguyên lý Le Chatelier, hệ cân bằng sẽ chuyển dịch để chống lại tác động bên ngoài.',
        ).join(' '),
      ].join('\n\n');

      final chapters = <BookChapterData>[
        BookChapterData(
          title: 'Chương 1: Động hóa học',
          htmlBody: '<p>$ch1Text</p>',
          plainText: ch1Text,
        ),
        BookChapterData(
          title: 'Chương 2: Cân bằng hóa học',
          htmlBody: '<p>$ch2Text</p>',
          plainText: ch2Text,
        ),
      ];

      final res16 = BookPaginator.paginate(
        chapters: chapters,
        contentAreaSize: const Size(320, 420),
        bodyStyle: const TextStyle(fontSize: 16, height: 1.5),
        headingStyle: const TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          height: 1.3,
        ),
      );

      expect(res16.pages.length, greaterThan(2));
      expect(res16.toc.length, 2);
      expect(res16.toc[0].title, 'Chương 1: Động hóa học');
      expect(res16.toc[0].pageIndex, 0);
      expect(res16.toc[1].title, 'Chương 2: Cân bằng hóa học');
      expect(res16.toc[1].pageIndex, greaterThan(0));
      expect(res16.pages[res16.toc[1].pageIndex].isChapterStart, isTrue);

      final anchor = res16.pages[1].globalCharStart + 12;

      final res24 = BookPaginator.paginate(
        chapters: chapters,
        contentAreaSize: const Size(320, 420),
        bodyStyle: const TextStyle(fontSize: 24, height: 1.65),
        headingStyle: const TextStyle(
          fontSize: 30,
          fontWeight: FontWeight.w700,
          height: 1.3,
        ),
      );

      expect(res24.pages.length, greaterThan(res16.pages.length));
      final mappedIdx = res24.pageIndexForCharOffset(anchor);
      expect(mappedIdx, inInclusiveRange(0, res24.pages.length - 1));
      expect(res24.pages[mappedIdx].globalCharStart, lessThanOrEqualTo(anchor));
      expect(res24.pages[mappedIdx].globalCharEnd, greaterThanOrEqualTo(anchor));

      // Empty chapters produce a safe 1-page fallback
      final emptyRes = BookPaginator.paginate(
        chapters: const <BookChapterData>[],
        contentAreaSize: const Size(320, 420),
        bodyStyle: const TextStyle(fontSize: 16, height: 1.5),
        headingStyle: const TextStyle(fontSize: 22, height: 1.3),
      );
      expect(emptyRes.pages.length, 1);
      expect(emptyRes.toc, isEmpty);
      expect(emptyRes.pageIndexForCharOffset(42), 0);
    });

    testWidgets('BookEdgeScrubber starts collapsed, expands on tap, scrubs pages on drag, and auto-collapses', (tester) async {
      tester.view.physicalSize = const Size(540, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final scrubbedPages = <int>[];
      int currentPage = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setModalState) => Stack(
                children: [
                  const Positioned.fill(
                    child: ColoredBox(color: Color(0xFFF6F1E6)),
                  ),
                  Positioned(
                    right: 0,
                    top: 0,
                    bottom: 0,
                    child: BookEdgeScrubber(
                      currentPageIndex: currentPage,
                      totalPages: 10,
                      onScrubToPage: (idx) {
                        scrubbedPages.add(idx);
                        setModalState(() => currentPage = idx);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Collapsed by default so reading area stays unobstructed
      expect(find.text('Trang 1 / 10'), findsNothing);

      // Tap expands into pill showing current page / total pages
      await tester.tap(find.byType(BookEdgeScrubber));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Trang 1 / 10'), findsOneWidget);

      // Vertical drag scrubs smoothly to later pages
      await tester.drag(find.byType(BookEdgeScrubber), const Offset(0, 260));
      await tester.pump();
      expect(scrubbedPages, isNotEmpty);
      expect(scrubbedPages.last, greaterThan(0));

      // Auto-collapses cleanly after autoCollapseDelay (1800ms) with no pending timers
      await tester.pump(const Duration(milliseconds: 1900));
      await tester.pumpAndSettle();
      expect(find.textContaining('Trang '), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('BookReaderScreen renders reflowable book without drawing tools, exposes volume & 4 paper themes in drawer, and reflows live', (tester) async {
      tester.view.physicalSize = const Size(760, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final tempDir = Directory.systemTemp.createTempSync('chemnote_reader_');
      final appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
      addTearDown(() {
        appState.dispose();
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });

      late Notebook book;
      await tester.runAsync(() async {
        final now = DateTime.utc(2026, 12, 1, 9, 0);
        book = await appState.createBook(
          title: 'Hóa Học Đại Cương',
          author: 'Atkins',
          pages: [_makePage('br-0', 0, now)],
          useFirstPageAsCover: false,
        );

        final ch1Body = List.filled(
          14,
          'Nguyên lý thứ nhất của nhiệt động học phát biểu về sự bảo toàn năng lượng trong các quá trình hóa học.',
        ).join(' ');
        final ch2Body = List.filled(
          14,
          'Entropy đo mức độ hỗn loạn của hệ và luôn tăng trong các quá trình tự diễn biến cô lập.',
        ).join(' ');

        await appState.saveBookTextContent(
          BookTextContent(
            bookId: book.id,
            sourceFormat: 'epub',
            toc: const [
              BookTocEntry(
                title: 'Chương 1: Nhiệt động học',
                pageIndex: 0,
                level: 0,
              ),
              BookTocEntry(
                title: 'Chương 2: Entropy',
                pageIndex: 1,
                level: 0,
              ),
            ],
            pageTexts: [ch1Body, ch2Body],
            chapters: [
              BookChapterData(
                title: 'Chương 1: Nhiệt động học',
                htmlBody: '<p>$ch1Body</p>',
                plainText: ch1Body,
              ),
              BookChapterData(
                title: 'Chương 2: Entropy',
                htmlBody: '<p>$ch2Body</p>',
                plainText: ch2Body,
              ),
            ],
          ),
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: appState,
          child: MaterialApp(
            home: BookReaderScreen(bookId: book.id),
          ),
        ),
      );

      // Interleave runAsync + pump so each chained dart:io await inside
      // BookReaderScreen._loadBookContent() and async BookPaginator.paginateAsync()
      // completes cleanly in FakeAsync without hitting pumpAndSettle on the spinner.
      for (int i = 0; i < 24; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find
            .textContaining('Chương 1: Nhiệt động học')
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Displays title & live-paginated chapter text
      expect(find.text('Hóa Học Đại Cương'), findsOneWidget);
      expect(
        find.textContaining('Chương 1: Nhiệt động học'),
        findsAtLeastNWidgets(1),
      );

      // Pure reading experience: ZERO drawing/note-taking tools on screen
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      expect(find.byIcon(Icons.border_color_outlined), findsNothing);
      expect(find.byIcon(Icons.auto_fix_normal_outlined), findsNothing);
      expect(find.byIcon(Icons.flare_rounded), findsNothing);
      expect(find.byIcon(Icons.palette_outlined), findsNothing);
      expect(find.byIcon(Icons.biotech_outlined), findsNothing);
      expect(find.byIcon(Icons.calculate_outlined), findsNothing);

      // Open 3-dot settings drawer and verify flip volume slider + 4 paper themes
      await tester.tap(find.byTooltip('Cài đặt đọc sách'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Âm thanh lật sách chân thật'), findsOneWidget);
      expect(find.text('Âm lượng lật giấy'), findsOneWidget);
      expect(find.text('Trắng'), findsOneWidget);
      expect(find.text('Kem'), findsOneWidget);
      expect(find.text('Giấy mịn'), findsOneWidget);
      expect(find.text('Kraft vàng nhạt'), findsOneWidget);

      await tester.tap(find.text('Giấy mịn'));
      await tester.pumpAndSettle();
      expect(appState.bookReadingTheme, BookReadingTheme.mattePaper);

      await tester.tap(find.text('Kraft vàng nhạt'));
      await tester.pumpAndSettle();
      expect(appState.bookReadingTheme, BookReadingTheme.kraftYellow);

      // Instant async reflow when font size changes (fire 130ms slider debounce + settle)
      appState.setBookFontSize(24.0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(appState.bookFontSize, closeTo(24.0, 0.01));

      // Reflowable book persists accurate paginated total pages back to Notebook
      final updatedBook = appState.getNotebookById(book.id);
      expect(updatedBook?.bookTotalPages, isNotNull);
      expect(updatedBook!.bookTotalPages!, greaterThan(1));

      // Unmount widget tree cleanly before synchronous addTearDown cleanup
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('v3.10.1: Zero-ANR Async Paginator Stress, Off-Isolate Decode & BookTotalPages', () {
    test('Notebook.bookTotalPages round-trip, BookProgressInfo accuracy & AppState viewport preservation', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final now = DateTime.utc(2026, 12, 4, 9, 0);

      // 1. Model serialization round-trip + backward compatibility
      final book = Notebook(
        id: 'novel-808',
        title: 'Lược Sử Vạn Vật',
        pages: [_makePage('p0', 0, now)],
        createdAt: now,
        updatedAt: now,
        lastPageIndex: 23,
        isBook: true,
        bookAuthor: 'Bill Bryson',
        bookTotalPages: 808,
      );

      final json = book.toJson();
      expect(json['bookTotalPages'], 808);
      final parsed = Notebook.fromJson(json);
      expect(parsed.bookTotalPages, 808);
      expect(parsed.lastPageIndex, 23);

      // Legacy JSON without bookTotalPages defaults to null safely
      final legacyJson = Map<String, dynamic>.from(json)
        ..remove('bookTotalPages');
      final legacyParsed = Notebook.fromJson(legacyJson);
      expect(legacyParsed.bookTotalPages, isNull);

      // copyWith clearBookTotalPages clears cleanly
      final cleared = parsed.copyWith(clearBookTotalPages: true);
      expect(cleared.bookTotalPages, isNull);

      // 2. BookProgressInfo reports accurate reflowable totalPages & percent
      final progress = BookProgressInfo.fromNotebook(parsed);
      expect(progress.totalPages, 808);
      expect(progress.currentPageNumber, 24);
      expect(progress.progress, closeTo(24 / 808, 0.001));
      expect(progress.percent, 3);
      expect(progress.isReading, isTrue);
      expect(progress.isFinished, isFalse);

      // 3. AppState.saveNotebookViewportState preserves high page index + bookTotalPages
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_totalpages_');
      final appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
      try {
        final created = await appState.createBook(
          title: 'Lược Sử Vạn Vật',
          author: 'Bill Bryson',
          pages: [_makePage('np-0', 0, now)],
          useFirstPageAsCover: false,
        );
        final originalUpdatedAt = created.updatedAt;
        await appState.saveNotebookViewportState(
          created.id,
          lastPageIndex: 23,
          lastScrollOffsetY: 14500.0,
          bookTotalPages: 808,
          flushImmediately: true,
        );
        final saved = appState.getNotebookById(created.id)!;
        expect(saved.bookTotalPages, 808);
        expect(saved.lastPageIndex, 23);
        expect(saved.lastScrollOffsetY, closeTo(14500.0, 0.01));
        expect(saved.updatedAt, originalUpdatedAt);
      } finally {
        await appState.flushPendingSaves();
        await appState.storage.flushSidecarWrites();
        appState.dispose();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('LocalStorageService.loadBookContent decodes large >=64KB sidecar cleanly via Isolate.run', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_large_sidecar_');
      final storage = LocalStorageService(baseDirectory: tempDir);
      try {
        final bigChapter = List.filled(
          900,
          'Vũ trụ giãn nở với tốc độ đáng kinh ngạc kể từ vụ nổ lớn Big Bang.',
        ).join(' ');
        final content = BookTextContent(
          bookId: 'large-novel-1',
          sourceFormat: 'epub',
          toc: const [
            BookTocEntry(title: 'Chương 1: Khởi nguyên', pageIndex: 0, level: 0),
          ],
          pageTexts: [bigChapter],
          chapters: [
            BookChapterData(
              title: 'Chương 1: Khởi nguyên',
              htmlBody: '<p>$bigChapter</p>',
              plainText: bigChapter,
            ),
          ],
        );
        final encodedLen = jsonEncode(content.toJson()).length;
        expect(encodedLen, greaterThanOrEqualTo(65536));

        await storage.saveBookContent(content.bookId, content.toJson());
        final rawMap = await storage.loadBookContent(content.bookId);
        expect(rawMap, isNotNull);
        final restored = BookTextContent.fromJson(rawMap!);
        expect(restored.bookId, 'large-novel-1');
        expect(restored.chapters.length, 1);
        expect(restored.chapters.first.plainText.length, bigChapter.length);
      } finally {
        await storage.flushSidecarWrites();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('BookPaginator.paginate & paginateAsync handle 160K+ char novel with zero dropped chars, progress callbacks, and cancellation', () async {
      TestWidgetsFlutterBinding.ensureInitialized();

      // Build realistic 10-chapter ~165,000+ char novel
      final chapters = <BookChapterData>[];
      for (int c = 1; c <= 10; c++) {
        final paraA = List.filled(
          95,
          'Chương $c kể về hành trình khám phá khoa học tự nhiên từ nguyên tử nhỏ bé đến thiên hà xa xôi.',
        ).join(' ');
        final paraB = List.filled(
          85,
          'Mỗi bước tiến của vật lý và hóa học đều mở ra một chân trời nhận thức mới cho nhân loại.',
        ).join(' ');
        final body = '$paraA\n\n$paraB';
        chapters.add(
          BookChapterData(
            title: 'Chương $c: Hành trình tri thức',
            htmlBody: '<p>$paraA</p><p>$paraB</p>',
            plainText: body,
          ),
        );
      }

      const contentArea = Size(340, 520);
      const bodyStyle = TextStyle(fontSize: 17, height: 1.55);
      const headingStyle = TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        height: 1.32,
      );

      // 1. Synchronous single-pass line-metrics pagination
      final syncRes = BookPaginator.paginate(
        chapters: chapters,
        contentAreaSize: contentArea,
        bodyStyle: bodyStyle,
        headingStyle: headingStyle,
      );
      expect(syncRes.totalChars, greaterThan(160000));
      expect(syncRes.pages.length, greaterThan(80));
      expect(syncRes.toc.length, 10);

      // Verify zero dropped / duplicated non-whitespace characters across all 160K+ chars
      final wsRegExp = RegExp(r'\s+');
      final expectedNonWs = chapters
          .map((ch) => ch.plainText.replaceAll(wsRegExp, ''))
          .join();
      final actualNonWs = syncRes.pages
          .map((p) => p.text.replaceAll(wsRegExp, ''))
          .join();
      expect(actualNonWs.length, expectedNonWs.length);
      expect(actualNonWs, expectedNonWs);

      // Verify char anchor lookup accuracy in middle of novel
      final int midAnchor = syncRes.totalChars ~/ 2;
      final int syncMidPage = syncRes.pageIndexForCharOffset(midAnchor);
      expect(syncMidPage, inInclusiveRange(1, syncRes.pages.length - 1));
      expect(
        syncRes.pages[syncMidPage].globalCharStart,
        lessThanOrEqualTo(midAnchor),
      );
      expect(
        syncRes.pages[syncMidPage].globalCharEnd,
        greaterThanOrEqualTo(midAnchor),
      );

      // 2. Time-sliced async pagination produces identical result with progress callbacks
      int partialCount = 0;
      int completeCount = 0;
      int lastPartialPages = 0;

      final asyncRes = await BookPaginator.paginateAsync(
        chapters: chapters,
        contentAreaSize: contentArea,
        bodyStyle: bodyStyle,
        headingStyle: headingStyle,
        targetCharOffset: midAnchor,
        frameBudgetMs: 6,
        onProgress: (partial, isComplete) {
          if (isComplete) {
            completeCount++;
          } else {
            partialCount++;
            expect(partial.pages.length, greaterThanOrEqualTo(lastPartialPages));
            lastPartialPages = partial.pages.length;
          }
        },
      );

      expect(partialCount, greaterThanOrEqualTo(1));
      expect(completeCount, 1);
      expect(asyncRes.pages.length, syncRes.pages.length);
      expect(asyncRes.totalChars, syncRes.totalChars);
      expect(asyncRes.toc.length, 10);
      expect(asyncRes.pageIndexForCharOffset(midAnchor), syncMidPage);

      // 3. Cancellation stops early without firing isComplete: true
      bool cancelled = false;
      bool firedCompleteAfterCancel = false;
      final cancelledRes = await BookPaginator.paginateAsync(
        chapters: chapters,
        contentAreaSize: contentArea,
        bodyStyle: bodyStyle,
        headingStyle: headingStyle,
        targetCharOffset: 0,
        frameBudgetMs: 1,
        isCancelled: () => cancelled,
        onProgress: (partial, isComplete) {
          if (isComplete) {
            firedCompleteAfterCancel = true;
          } else {
            cancelled = true;
          }
        },
      );
      expect(cancelled, isTrue);
      expect(firedCompleteAfterCancel, isFalse);
      expect(cancelledRes.pages.length, lessThan(syncRes.pages.length));
    });
  });

  group('v3.11.0: 3 Selectable Flip Sounds, Hidden Bottom Bar & Landscape 2-Page Spread', () {
    test('BookFlipSoundStyle metadata & AppState persistence in pen_prefs.json', () async {
      TestWidgetsFlutterBinding.ensureInitialized();

      expect(BookFlipSoundStyle.values.length, 4);
      expect(BookFlipSoundStyle.style1.labelVi, 'Giấy nhẹ (Âm 1)');
      expect(BookFlipSoundStyle.style1.shortLabelVi, 'Âm 1');
      expect(BookFlipSoundStyle.style1.storageValue, 'style1');
      expect(BookFlipSoundStyle.style1.nativeStyleIndex, 0);

      expect(BookFlipSoundStyle.style2.labelVi, 'Sách chuẩn (Âm 2)');
      expect(BookFlipSoundStyle.style2.shortLabelVi, 'Âm 2');
      expect(BookFlipSoundStyle.style2.storageValue, 'style2');
      expect(BookFlipSoundStyle.style2.nativeStyleIndex, 1);

      expect(BookFlipSoundStyle.style3.labelVi, 'Giấy dày (Âm 3)');
      expect(BookFlipSoundStyle.style3.shortLabelVi, 'Âm 3');
      expect(BookFlipSoundStyle.style3.storageValue, 'style3');
      expect(BookFlipSoundStyle.style3.nativeStyleIndex, 2);

      expect(BookFlipSoundStyle.random.labelVi, 'Ngẫu nhiên');
      expect(BookFlipSoundStyle.random.shortLabelVi, 'Ngẫu nhiên');
      expect(BookFlipSoundStyle.random.storageValue, 'random');
      expect(BookFlipSoundStyle.random.nativeStyleIndex, -1);

      for (final style in BookFlipSoundStyle.values) {
        expect(BookFlipSoundStyleX.fromStorage(style.storageValue), style);
        expect(BookFlipSoundStyleX.fromStorage(style), style);
      }
      expect(
        BookFlipSoundStyleX.fromStorage('unknown_style'),
        BookFlipSoundStyle.style1,
      );
      expect(
        BookFlipSoundStyleX.fromStorage(null),
        BookFlipSoundStyle.style1,
      );

      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_flip_style_');
      final appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
      try {
        expect(appState.bookFlipSoundStyle, BookFlipSoundStyle.style1);
        appState.setBookFlipSoundStyle(BookFlipSoundStyle.style3);
        expect(appState.bookFlipSoundStyle, BookFlipSoundStyle.style3);
        await appState.flushPendingSaves();
        await appState.storage.flushSidecarWrites();

        final reloaded = AppState(
          storage: LocalStorageService(baseDirectory: tempDir),
        );
        try {
          await reloaded.loadNotebooks();
          expect(reloaded.bookFlipSoundStyle, BookFlipSoundStyle.style3);

          reloaded.setBookFlipSoundStyle(BookFlipSoundStyle.random);
          await reloaded.flushPendingSaves();
          await reloaded.storage.flushSidecarWrites();

          final reloaded2 = AppState(
            storage: LocalStorageService(baseDirectory: tempDir),
          );
          try {
            await reloaded2.loadNotebooks();
            expect(reloaded2.bookFlipSoundStyle, BookFlipSoundStyle.random);
          } finally {
            reloaded2.dispose();
          }
        } finally {
          reloaded.dispose();
        }
      } finally {
        appState.dispose();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    testWidgets('BookPageFlipView(showBottomBar: false) omits bottom progress bar completely', (tester) async {
      tester.view.physicalSize = const Size(640, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final controller = PageController(initialPage: 0);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BookPageFlipView(
              pageController: controller,
              pageCount: 4,
              currentPageIndex: 0,
              canSwipeFlip: true,
              allowTapEdgeFlip: true,
              isDarkBackdrop: false,
              showBottomBar: false,
              onPageChanged: (_) {},
              pageBuilder: (_, index) => ColoredBox(
                color: Colors.white,
                child: Center(child: Text('Clean Page ${index + 1}')),
              ),
              pageSizeForIndex: (_) => const Size(595, 842),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Clean Page 1'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_left_rounded), findsNothing);
      expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
      expect(find.textContaining('· 25%'), findsNothing);
    });

    testWidgets('BookPageFlipView(isTwoPageSpread: true) renders 2 pages side-by-side, handles spread swipes & center tap', (tester) async {
      tester.view.physicalSize = const Size(1200, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final controller = PageController(initialPage: 0);
      addTearDown(controller.dispose);

      final changedPages = <int>[];
      final soundEvents = <({bool forward, double intensity})>[];
      int currentIdx = 0;
      int centerTapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (ctx, setModalState) => BookPageFlipView(
                pageController: controller,
                pageCount: 5,
                currentPageIndex: currentIdx,
                canSwipeFlip: true,
                allowTapEdgeFlip: true,
                isDarkBackdrop: false,
                fillViewport: true,
                isTwoPageSpread: true,
                showBottomBar: false,
                paperSurfaceColor: const Color(0xFFF6F1E6),
                onCenterTap: () => centerTapCount++,
                onPageChanged: (i) {
                  changedPages.add(i);
                  setModalState(() => currentIdx = i);
                },
                onFlipSoundTrigger: (forward, intensity) {
                  soundEvents.add((forward: forward, intensity: intensity));
                },
                pageBuilder: (_, index) => ColoredBox(
                  color: const Color(0xFFF6F1E6),
                  child: Center(child: Text('Spread Page ${index + 1}')),
                ),
                pageSizeForIndex: (_) => const Size(560, 720),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Spread 0 renders Left Page 1 and Right Page 2 simultaneously with no bottom bar
      expect(find.text('Spread Page 1'), findsOneWidget);
      expect(find.text('Spread Page 2'), findsOneWidget);
      expect(find.text('Spread Page 3'), findsNothing);
      expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);

      // Center tap triggers onCenterTap cleanly through the PageView gesture layer
      await tester.tap(find.byType(BookPageFlipView));
      await tester.pump();
      expect(centerTapCount, 1);

      // Horizontal swipe turns 1 spread (pages 3 & 4) and emits mapped pageIndex == 2 + forward flip sound
      await tester.drag(find.byType(PageView), const Offset(-650, 0));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(changedPages, [2]);
      expect(soundEvents.length, 1);
      expect(soundEvents.first.forward, isTrue);
      expect(find.text('Spread Page 3'), findsOneWidget);
      expect(find.text('Spread Page 4'), findsOneWidget);

      // Swipe to trailing odd spread (page 5 on left + clean blank paper on right)
      await tester.drag(find.byType(PageView), const Offset(-650, 0));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(changedPages, [2, 4]);
      expect(soundEvents.length, 2);
      expect(find.text('Spread Page 5'), findsOneWidget);
    });

    testWidgets('BookReaderScreen activates 2-page spread in Landscape 1200x760, hides bottom bar, and offers 4 flip sound styles', (tester) async {
      tester.view.physicalSize = const Size(1200, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final tempDir =
          Directory.systemTemp.createTempSync('chemnote_landscape_reader_');
      final appState = AppState(
        storage: LocalStorageService(baseDirectory: tempDir),
      );
      addTearDown(() {
        appState.dispose();
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });

      late Notebook book;
      await tester.runAsync(() async {
        final now = DateTime.utc(2026, 12, 4, 10, 30);
        book = await appState.createBook(
          title: 'Vật Lý Lượng Tử',
          author: 'Feynman',
          pages: [_makePage('lr-0', 0, now)],
          useFirstPageAsCover: false,
        );

        final ch1Body = List.filled(
          16,
          'Cơ học lượng tử mô tả bản chất sóng hạt của electron và photon ở quy mô vi mô.',
        ).join(' ');
        final ch2Body = List.filled(
          16,
          'Nguyên lý bất định Heisenberg đặt ra giới hạn cơ bản giữa vị trí và động lượng.',
        ).join(' ');

        await appState.saveBookTextContent(
          BookTextContent(
            bookId: book.id,
            sourceFormat: 'epub',
            toc: const [
              BookTocEntry(
                title: 'Chương 1: Động lực học lượng tử',
                pageIndex: 0,
                level: 0,
              ),
              BookTocEntry(
                title: 'Chương 2: Nguyên lý bất định',
                pageIndex: 1,
                level: 0,
              ),
            ],
            pageTexts: [ch1Body, ch2Body],
            chapters: [
              BookChapterData(
                title: 'Chương 1: Động lực học lượng tử',
                htmlBody: '<p>$ch1Body</p>',
                plainText: ch1Body,
              ),
              BookChapterData(
                title: 'Chương 2: Nguyên lý bất định',
                htmlBody: '<p>$ch2Body</p>',
                plainText: ch2Body,
              ),
            ],
          ),
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: appState,
          child: MaterialApp(
            home: BookReaderScreen(bookId: book.id),
          ),
        ),
      );

      for (int i = 0; i < 24; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find
            .textContaining('Chương 1: Động lực học lượng tử')
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Landscape 1200x760 activates 2-page spread & hides bottom progress bar
      final flipView =
          tester.widget<BookPageFlipView>(find.byType(BookPageFlipView));
      expect(flipView.isTwoPageSpread, isTrue);
      expect(flipView.showBottomBar, isFalse);
      expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);

      // Open 3-dot settings drawer & verify all 4 sound style chips
      await tester.tap(find.byTooltip('Cài đặt đọc sách'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Kiểu âm thanh lật giấy'), findsOneWidget);
      expect(find.text('Âm 1'), findsOneWidget);
      expect(find.text('Âm 2'), findsOneWidget);
      expect(find.text('Âm 3'), findsOneWidget);
      expect(find.text('Ngẫu nhiên'), findsOneWidget);

      await tester.tap(find.text('Âm 3'));
      await tester.pumpAndSettle();
      expect(appState.bookFlipSoundStyle, BookFlipSoundStyle.style3);

      await tester.tap(find.text('Ngẫu nhiên'));
      await tester.pumpAndSettle();
      expect(appState.bookFlipSoundStyle, BookFlipSoundStyle.random);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
