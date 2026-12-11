import 'dart:io';

import 'package:chemnote/core/models/drawing_elements.dart';
import 'package:chemnote/core/models/note_page.dart';
import 'package:chemnote/core/providers/app_state.dart';
import 'package:chemnote/core/storage/local_storage_service.dart';
import 'package:chemnote/features/canvas/editor_toolbar.dart';
import 'package:chemnote/features/canvas/note_editor_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  group('v3.14.1: Favorite Pens Dock Position Persistence & Auto-Collapsing Scrollbar', () {
    test(
      'AppState.setFavoritesDockTopFraction clamps [0.0, 1.0], ignores non-finite values, and persists across reload',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_fav_dock_frac_');
        final storage = LocalStorageService(baseDirectory: tempDir);
        final appState = AppState(storage: storage);

        try {
          expect(appState.favoritesDockTopFraction, isNull);

          // Clamps below 0.0 -> 0.0
          appState.setFavoritesDockTopFraction(-0.2);
          expect(appState.favoritesDockTopFraction, closeTo(0.0, 1e-6));

          // Clamps above 1.0 -> 1.0
          appState.setFavoritesDockTopFraction(1.4);
          expect(appState.favoritesDockTopFraction, closeTo(1.0, 1e-6));

          // Non-finite value is safely ignored
          appState.setFavoritesDockTopFraction(double.nan);
          expect(appState.favoritesDockTopFraction, closeTo(1.0, 1e-6));

          // Exact fraction persists cleanly in pen_prefs.json across reload
          appState.setFavoritesDockTopFraction(0.18);
          expect(appState.favoritesDockTopFraction, closeTo(0.18, 1e-6));
          await appState.flushPendingSaves();
          await storage.flushSidecarWrites();

          final reloaded = AppState(
            storage: LocalStorageService(baseDirectory: tempDir),
          );
          try {
            await reloaded.loadAll();
            expect(reloaded.favoritesDockTopFraction, closeTo(0.18, 1e-6));
          } finally {
            reloaded.dispose();
          }
        } finally {
          appState.dispose();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    testWidgets(
      'NoteEditorScreen right-side scrollbar shows Trang 1 / 3 initially, auto-collapses after 1800ms, expands on first tap, and auto-collapses again',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_scrollbar_ui_');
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

        late String notebookId;
        await tester.runAsync(() async {
          final now = DateTime.utc(2026, 12, 11, 20, 0);
          final nb = await appState.createNotebook(
            title: 'Sổ Thanh Cuộn Tự Thu Gọn',
            initialPages: [
              NotePage(id: 'sb-0', index: 0, updatedAt: now),
              NotePage(id: 'sb-1', index: 1, updatedAt: now),
              NotePage(id: 'sb-2', index: 2, updatedAt: now),
            ],
          );
          notebookId = nb.id;
        });

        await tester.pumpWidget(
          ChangeNotifierProvider<AppState>.value(
            value: appState,
            child: MaterialApp(
              home: NoteEditorScreen(notebookId: notebookId),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);

        // 1. Briefly visible on initial open so user sees landed page
        final scrollbarFinder =
            find.byKey(const ValueKey<String>('editor_page_scrollbar'));
        expect(scrollbarFinder, findsOneWidget);
        expect(find.text('Trang 1 / 3'), findsOneWidget);

        // 2. Auto-collapses cleanly after 1800ms into a razor-slim bezel handle
        await tester.pump(const Duration(milliseconds: 1900));
        await tester.pump(const Duration(milliseconds: 220));
        expect(tester.takeException(), isNull);
        expect(find.text('Trang 1 / 3'), findsNothing);
        expect(tester.getSize(scrollbarFinder).width, lessThanOrEqualTo(24.0));

        // 3. First tap on collapsed handle expands pill without opening Page Grid
        await tester.tap(scrollbarFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        expect(tester.takeException(), isNull);
        expect(find.text('Trang 1 / 3'), findsOneWidget);

        // 4. Auto-collapses again after 1800ms
        await tester.pump(const Duration(milliseconds: 1900));
        await tester.pump(const Duration(milliseconds: 220));
        expect(tester.takeException(), isNull);
        expect(find.text('Trang 1 / 3'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'QuickPenFavoritesDock restores saved favoritesDockTopFraction (0.12 vs 0.88) instead of defaulting to center',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_dock_pos_ui_');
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

        late String notebookId;
        await tester.runAsync(() async {
          final now = DateTime.utc(2026, 12, 11, 20, 5);
          appState.addFavoritePen(
            const PenPreset(
              id: 'fav-pen-1',
              toolType: ToolType.fountainPen,
              colorValue: 0xFF1E3A8A,
              width: 2.2,
              label: 'Bút Xanh',
            ),
          );
          final nb = await appState.createNotebook(
            title: 'Sổ Ghi Nhớ Vị Trí Bút',
            initialPages: [
              NotePage(id: 'dp-0', index: 0, updatedAt: now),
            ],
          );
          notebookId = nb.id;
        });

        // 1. Saved near top (0.12)
        appState.setFavoritesDockTopFraction(0.12);
        await tester.pumpWidget(
          ChangeNotifierProvider<AppState>.value(
            value: appState,
            child: MaterialApp(
              home: NoteEditorScreen(
                key: const ValueKey<String>('editor_dock_top'),
                notebookId: notebookId,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);

        final dockFinder = find.byType(QuickPenFavoritesDock);
        expect(dockFinder, findsOneWidget);
        final double topY = tester.getTopLeft(dockFinder).dy;

        // Unmount before reopening with bottom-saved fraction
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // 2. Saved near bottom (0.88)
        appState.setFavoritesDockTopFraction(0.88);
        await tester.pumpWidget(
          ChangeNotifierProvider<AppState>.value(
            value: appState,
            child: MaterialApp(
              home: NoteEditorScreen(
                key: const ValueKey<String>('editor_dock_bottom'),
                notebookId: notebookId,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);

        expect(dockFinder, findsOneWidget);
        final double bottomY = tester.getTopLeft(dockFinder).dy;

        // Dock at 0.88 must sit significantly lower than dock at 0.12 (not reset to 0.5 center!)
        expect(bottomY - topY, greaterThan(300.0));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
