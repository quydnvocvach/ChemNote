import 'dart:io';

import 'package:chemnote/core/models/drawing_elements.dart';
import 'package:chemnote/core/models/note_page.dart';
import 'package:chemnote/core/models/notebook.dart';
import 'package:chemnote/core/providers/app_state.dart';
import 'package:chemnote/core/storage/local_storage_service.dart';
import 'package:chemnote/features/canvas/widgets/page_grid_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

NotePage _buildPage(
  String id,
  int index,
  DateTime updatedAt, {
  PaperTemplateType templateType = PaperTemplateType.sageRibbon,
  PaperColorType paperColor = PaperColorType.white,
  List<Stroke> strokes = const [],
  List<TextElement> textElements = const [],
  List<StickyNoteElement> stickyNotes = const [],
  List<TapeElement> tapeElements = const [],
  List<ImageElement> imageElements = const [],
  String? pdfBackgroundPath,
  String? title,
}) {
  return NotePage(
    id: id,
    index: index,
    templateType: templateType,
    paperColor: paperColor,
    strokes: strokes,
    textElements: textElements,
    stickyNotes: stickyNotes,
    tapeElements: tapeElements,
    imageElements: imageElements,
    pdfBackgroundPath: pdfBackgroundPath,
    title: title,
    updatedAt: updatedAt,
  );
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
  });

  group('v3.14.0: AppState.updatePageTitle + SQLite Persistence + Search', () {
    test(
      'sets, trims, searches, persists via SQLite WAL, and clears page title cleanly',
      () async {
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_page_title_');
        final storage1 = LocalStorageService(
          baseDirectory: tempDir,
          sqliteDatabaseFactory: databaseFactoryFfi,
        );
        final appState1 = AppState(storage: storage1);
        LocalStorageService? storage2;
        AppState? appState2;
        LocalStorageService? storage3;
        AppState? appState3;

        try {
          final now = DateTime.utc(2026, 12, 11, 17, 0);
          final nb = await appState1.createNotebook(
            title: 'Hóa Lý Thực Hành',
            initialPages: [
              _buildPage('tp-0', 0, now),
              _buildPage('tp-1', 1, now),
              _buildPage('tp-2', 2, now),
            ],
          );

          // Simulate synced notebook so updatePageTitle transitions it to pendingUpload
          await appState1.updateNotebook(
            nb.copyWith(
              driveFileId: 'drive-title-test',
              syncStatus: SyncStatus.synced,
            ),
            markPendingSync: false,
          );

          // 1. Set page title with leading/trailing whitespace
          await appState1.updatePageTitle(
            nb.id,
            'tp-1',
            '   Chương 3: Điện hóa học   ',
          );

          final renamedNb = appState1.getNotebookById(nb.id)!;
          expect(renamedNb.pages[1].title, 'Chương 3: Điện hóa học');
          expect(renamedNb.pages[0].title, isNull);
          expect(renamedNb.pages[2].title, isNull);
          expect(renamedNb.syncStatus, SyncStatus.pendingUpload);

          // 2. AppState.search finds the renamed page by its title
          final searchHits = appState1.search('điện hóa');
          expect(searchHits.length, 1);
          expect(searchHits.first.notebook.id, nb.id);
          expect(searchHits.first.page?.id, 'tp-1');
          expect(searchHits.first.matchSnippet, 'Chương 3: Điện hóa học');
          expect(searchHits.first.matchSource, 'Tiêu đề trang 2');

          // 3. No-op rename with identical trimmed value preserves updatedAt
          final prevUpdatedAt = renamedNb.updatedAt;
          await appState1.updatePageTitle(
            nb.id,
            'tp-1',
            'Chương 3: Điện hóa học',
          );
          expect(appState1.getNotebookById(nb.id)!.updatedAt, prevUpdatedAt);

          // 4. Reload from fresh SQLite-backed AppState -> title persists intact
          await appState1.flushPendingSaves();
          await storage1.close();

          storage2 = LocalStorageService(
            baseDirectory: tempDir,
            sqliteDatabaseFactory: databaseFactoryFfi,
          );
          appState2 = AppState(storage: storage2);
          await appState2.loadAll();

          final reloaded1 = appState2.getNotebookById(nb.id)!;
          expect(reloaded1.pages[1].title, 'Chương 3: Điện hóa học');
          expect(reloaded1.pages[0].title, isNull);
          expect(appState2.search('Chương 3').length, 1);

          // 5. Clear title with whitespace-only string -> clears in RAM & SQLite
          await appState2.updatePageTitle(nb.id, 'tp-1', '   ');
          expect(appState2.getNotebookById(nb.id)!.pages[1].title, isNull);
          expect(appState2.search('điện hóa'), isEmpty);

          await appState2.flushPendingSaves();
          await storage2.close();

          storage3 = LocalStorageService(
            baseDirectory: tempDir,
            sqliteDatabaseFactory: databaseFactoryFfi,
          );
          appState3 = AppState(storage: storage3);
          await appState3.loadAll();
          expect(appState3.getNotebookById(nb.id)!.pages[1].title, isNull);
        } finally {
          appState1.dispose();
          appState2?.dispose();
          appState3?.dispose();
          await storage1.close();
          if (storage2 != null) await storage2.close();
          if (storage3 != null) await storage3.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );
  });

  group('v3.14.0: PageGridThumbnail 144Hz Lightweight Renderer', () {
    tearDown(() {
      PageGridThumbnailCache.instance.clear();
    });

    testWidgets(
      'renders all paper templates, elements, and heavy 250-stroke pages cleanly inside a scrollable GridView',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime.utc(2026, 12, 11, 17, 15);

        // Build 250 strokes (mix of fountainPen, highlighter, and single-point dots)
        // to exercise LOD decimation (>120 strokes, >20 points/stroke).
        final heavyStrokes = <Stroke>[
          for (int s = 0; s < 250; s++)
            Stroke(
              id: 'hs-$s',
              toolType:
                  s % 5 == 0 ? ToolType.highlighter : ToolType.fountainPen,
              colorValue: s % 5 == 0 ? 0xFFFDE047 : 0xFF1E3A8A,
              width: s % 5 == 0 ? 12.0 : 2.2,
              points: s % 17 == 0
                  ? [StrokePoint(x: 40.0 + (s % 400), y: 80.0 + (s * 3.0))]
                  : [
                      for (int p = 0; p < 45; p++)
                        StrokePoint(
                          x: 40.0 + p * 14.0,
                          y: 80.0 + ((s * 7) % 900) + (p % 3) * 2.0,
                          pressure: 0.65,
                        ),
                    ],
            ),
        ];

        final pages = <NotePage>[
          for (int i = 0; i < PaperTemplateType.values.length; i++)
            _buildPage(
              'tpl-$i',
              i,
              now,
              templateType: PaperTemplateType.values[i],
              paperColor: PaperColorType.values[i % PaperColorType.values.length],
              textElements: i == 0
                  ? const [
                      TextElement(
                        id: 't1',
                        x: 60,
                        y: 120,
                        width: 260,
                        text:
                            'Phương trình Nernst và thế điện cực chuẩn ở điều kiện 298K',
                      ),
                    ]
                  : const [],
              stickyNotes: i == 1
                  ? [
                      StickyNoteElement(
                        id: 'sn1',
                        x: 100,
                        y: 160,
                        text: 'Ghi nhớ hệ số Faraday F = 96485 C/mol',
                        updatedAt: now,
                      ),
                    ]
                  : const [],
              tapeElements: i == 2
                  ? const [
                      TapeElement(
                        id: 'tp1',
                        x: 80,
                        y: 220,
                        width: 180,
                        height: 36,
                      ),
                    ]
                  : const [],
              imageElements: i == 3
                  ? const [
                      ImageElement(
                        id: 'im1',
                        filePath: '/tmp/nonexistent_img.png',
                        x: 90,
                        y: 180,
                        width: 220,
                        height: 160,
                      ),
                    ]
                  : const [],
            ),
          // Heavy 250-stroke page
          _buildPage(
            'heavy-250',
            PaperTemplateType.values.length,
            now,
            templateType: PaperTemplateType.hexagonal,
            paperColor: PaperColorType.cream,
            strokes: heavyStrokes,
          ),
          // Deferred PDF placeholder page (missing file handled safely)
          _buildPage(
            'pdf-missing',
            PaperTemplateType.values.length + 1,
            now,
            templateType: PaperTemplateType.blank,
            paperColor: PaperColorType.white,
            pdfBackgroundPath: '/tmp/nonexistent_slide_page.png',
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: GridView.builder(
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: true,
                addSemanticIndexes: false,
                cacheExtent: 180,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.72,
                ),
                itemCount: pages.length,
                itemBuilder: (_, idx) => Container(
                  clipBehavior: Clip.hardEdge,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: PageGridThumbnail(page: pages[idx]),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(PageGridThumbnail), findsAtLeastNWidgets(6));

        // Scroll to the bottom so both heavy-250 and pdf-missing thumbnails paint & settle cleanly
        await tester.drag(find.byType(GridView), const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
