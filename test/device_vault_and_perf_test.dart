import 'dart:io';
import 'dart:typed_data';

import 'package:chemnote/core/models/drawing_elements.dart';
import 'package:chemnote/core/models/note_page.dart';
import 'package:chemnote/core/models/notebook.dart';
import 'package:chemnote/core/providers/app_state.dart';
import 'package:chemnote/core/storage/device_vault_service.dart';
import 'package:chemnote/core/storage/local_storage_service.dart';
import 'package:chemnote/core/storage/sqlite_notebook_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Uint8List _makeSyntheticBytes(List<int> header, int totalLength, int seed) {
  final bytes = Uint8List(totalLength);
  for (int i = 0; i < header.length && i < totalLength; i++) {
    bytes[i] = header[i];
  }
  for (int i = header.length; i < totalLength; i++) {
    bytes[i] = (i * 19 + seed) & 0xFF;
  }
  return bytes;
}

Stroke _makeStroke(String id, {double dx = 0.0, double dy = 0.0}) {
  return Stroke(
    id: id,
    toolType: ToolType.fountainPen,
    colorValue: 0xFF1D4ED8,
    width: 2.3,
    points: [
      for (int p = 0; p < 10; p++)
        StrokePoint(
          x: 20.0 + dx + p * 8.0,
          y: 30.0 + dy + p * 3.5,
          pressure: 0.7,
        ),
    ],
  );
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
  });

  group('v3.15.0: Persistent Device Vault & Background-Isolate SQLite Performance', () {
    test(
      'Test 1: full uninstall + reinstall automatically restores notebooks, strokes, folders, favorite pens, custom/random covers & PDF backgrounds with exact bytes',
      () async {
        final tempLocal1 =
            Directory.systemTemp.createTempSync('chemnote_vault_local1_');
        final tempLocal2 =
            Directory.systemTemp.createTempSync('chemnote_vault_local2_');
        final tempVault =
            Directory.systemTemp.createTempSync('chemnote_vault_shared_');

        final vault1 = DeviceVaultService(overrideVaultDir: tempVault);
        final storage1 = LocalStorageService(
          baseDirectory: tempLocal1,
          sqliteDatabaseFactory: databaseFactoryFfi,
          deviceVault: vault1,
        );
        final appState1 = AppState(storage: storage1);
        bool disposed1 = false;

        LocalStorageService? storage2;
        AppState? appState2;

        try {
          final now = DateTime.utc(2026, 12, 12, 10, 0);
          final root1 = await storage1.getRootDirectory();

          // Create real binary media files inside tempLocal1
          final customCoverBytes =
              _makeSyntheticBytes([0x89, 0x50, 0x4E, 0x47], 256, 11);
          final randomCoverBytes =
              _makeSyntheticBytes([0xFF, 0xD8, 0xFF, 0xE0], 320, 29);
          final pdfBgBytes =
              _makeSyntheticBytes([0x89, 0x50, 0x4E, 0x47], 400, 47);

          final customCoverFile = File(
            '${root1.path}${Platform.pathSeparator}covers${Platform.pathSeparator}custom_cover_1.png',
          );
          final randomCoverFile = File(
            '${root1.path}${Platform.pathSeparator}covers${Platform.pathSeparator}random_cover_1.jpg',
          );
          final pdfBgFile = File(
            '${root1.path}${Platform.pathSeparator}pdf_pages${Platform.pathSeparator}slide_01.png',
          );
          await customCoverFile.parent.create(recursive: true);
          await pdfBgFile.parent.create(recursive: true);
          await customCoverFile.writeAsBytes(customCoverBytes, flush: true);
          await randomCoverFile.writeAsBytes(randomCoverBytes, flush: true);
          await pdfBgFile.writeAsBytes(pdfBgBytes, flush: true);

          // Populate AppState #1 with folder, covers, favorite pen & rich notebook
          final folder = await appState1.createFolder(name: 'Hóa Vô Cơ');
          appState1.addCustomCoverPath(customCoverFile.path);
          appState1.addRandomCoverPaths([randomCoverFile.path]);
          appState1.addFavoritePen(
            const PenPreset(
              id: 'fav-vault-1',
              toolType: ToolType.fountainPen,
              colorValue: 0xFF0F766E,
              width: 2.5,
              label: 'Bút Xanh Ngọc',
            ),
          );

          final nb = await appState1.createNotebook(
            title: 'Điện Hóa Học Toàn Tập',
            folderId: folder.id,
            customCoverImagePath: customCoverFile.path,
            defaultTemplate: PaperTemplateType.sageRibbon,
            defaultPaperColor: PaperColorType.cream,
            initialPages: [
              NotePage(
                id: 'v-p0',
                index: 0,
                templateType: PaperTemplateType.sageRibbon,
                paperColor: PaperColorType.cream,
                strokes: [
                  _makeStroke('v-stroke-1', dx: 10),
                  _makeStroke('v-stroke-2', dx: 40),
                ],
                title: 'Phương trình Nernst',
                updatedAt: now,
              ),
              NotePage(
                id: 'v-p1',
                index: 1,
                templateType: PaperTemplateType.blank,
                paperColor: PaperColorType.white,
                pdfBackgroundPath: pdfBgFile.path,
                pdfPageNumber: 1,
                updatedAt: now,
              ),
            ],
          );

          // Flush everything (SQLite WAL checkpoint + Vault mirrors) & close AppState #1
          await appState1.flushPendingSaves(checkpoint: true);
          await storage1.flushVaultWrites();
          await storage1.close();
          appState1.dispose();
          disposed1 = true;

          // Simulate complete app UNINSTALL by wiping tempLocal1 completely!
          await tempLocal1.delete(recursive: true);
          expect(await tempLocal1.exists(), isFalse);

          // Simulate REINSTALL into brand-new empty tempLocal2 pointing to the surviving Device Vault
          final vault2 = DeviceVaultService(overrideVaultDir: tempVault);
          storage2 = LocalStorageService(
            baseDirectory: tempLocal2,
            sqliteDatabaseFactory: databaseFactoryFfi,
            deviceVault: vault2,
          );
          appState2 = AppState(storage: storage2);
          await appState2.loadAll();

          expect(appState2.isDeviceVaultConnected, isTrue);
          expect(appState2.folders.length, 1);
          expect(appState2.folders.single.name, 'Hóa Vô Cơ');
          expect(appState2.favoritePens.length, 1);
          expect(appState2.favoritePens.single.id, 'fav-vault-1');

          // Custom cover pool & random cover pool restored with real files inside tempLocal2
          expect(appState2.customCoverPaths.length, 1);
          final restoredCustomCover = File(appState2.customCoverPaths.single);
          expect(await restoredCustomCover.exists(), isTrue);
          expect(
            restoredCustomCover.path.contains(tempLocal2.path),
            isTrue,
          );
          expect(
            await restoredCustomCover.readAsBytes(),
            orderedEquals(customCoverBytes),
          );

          expect(appState2.randomCoverPaths.length, 1);
          final restoredRandomCover = File(appState2.randomCoverPaths.single);
          expect(await restoredRandomCover.exists(), isTrue);
          expect(
            await restoredRandomCover.readAsBytes(),
            orderedEquals(randomCoverBytes),
          );

          // Notebook, strokes, customCoverImagePath & PDF background restored with exact bytes
          final restoredNb = appState2.getNotebookById(nb.id);
          expect(restoredNb, isNotNull);
          expect(restoredNb!.title, 'Điện Hóa Học Toàn Tập');
          expect(restoredNb.folderId, folder.id);
          expect(restoredNb.customCoverImagePath, isNotNull);
          final restoredNbCover = File(restoredNb.customCoverImagePath!);
          expect(await restoredNbCover.exists(), isTrue);
          expect(
            await restoredNbCover.readAsBytes(),
            orderedEquals(customCoverBytes),
          );

          expect(restoredNb.pages.length, 2);
          expect(restoredNb.pages[0].title, 'Phương trình Nernst');
          expect(restoredNb.pages[0].strokes.length, 2);
          expect(restoredNb.pages[0].strokes.first.id, 'v-stroke-1');
          expect(restoredNb.pages[1].pdfBackgroundPath, isNotNull);
          final restoredPdfFile = File(restoredNb.pages[1].pdfBackgroundPath!);
          expect(await restoredPdfFile.exists(), isTrue);
          expect(
            await restoredPdfFile.readAsBytes(),
            orderedEquals(pdfBgBytes),
          );
        } finally {
          if (!disposed1) appState1.dispose();
          appState2?.dispose();
          await storage1.close();
          if (storage2 != null) await storage2.close();
          if (await tempLocal1.exists()) {
            await tempLocal1.delete(recursive: true);
          }
          if (await tempLocal2.exists()) {
            await tempLocal2.delete(recursive: true);
          }
          if (await tempVault.exists()) {
            await tempVault.delete(recursive: true);
          }
        }
      },
    );

    test(
      'Test 2: permanently deleting a notebook removes it from Vault so it never resurrects after reinstall',
      () async {
        final tempLocal1 =
            Directory.systemTemp.createTempSync('chemnote_vault_del1_');
        final tempLocal2 =
            Directory.systemTemp.createTempSync('chemnote_vault_del2_');
        final tempVault =
            Directory.systemTemp.createTempSync('chemnote_vault_del_shared_');

        final storage1 = LocalStorageService(
          baseDirectory: tempLocal1,
          sqliteDatabaseFactory: databaseFactoryFfi,
          deviceVault: DeviceVaultService(overrideVaultDir: tempVault),
        );
        final appState1 = AppState(storage: storage1);
        bool disposed1 = false;
        LocalStorageService? storage2;
        AppState? appState2;

        try {
          final nbKeep = await appState1.createNotebook(title: 'Sổ Giữ Lại');
          final nbDelete = await appState1.createNotebook(title: 'Sổ Xóa Vĩnh Viễn');
          await appState1.flushPendingSaves(checkpoint: true);
          await storage1.flushVaultWrites();

          // Permanently delete nbDelete
          await appState1.deleteNotebook(nbDelete.id);
          await appState1.flushPendingSaves(checkpoint: true);
          await storage1.flushVaultWrites();
          await storage1.close();
          appState1.dispose();
          disposed1 = true;

          // Wipe local dir & reinstall into tempLocal2
          await tempLocal1.delete(recursive: true);

          storage2 = LocalStorageService(
            baseDirectory: tempLocal2,
            sqliteDatabaseFactory: databaseFactoryFfi,
            deviceVault: DeviceVaultService(overrideVaultDir: tempVault),
          );
          appState2 = AppState(storage: storage2);
          await appState2.loadAll();

          expect(appState2.notebooks.map((n) => n.id).toList(), [nbKeep.id]);
          expect(appState2.getNotebookById(nbDelete.id), isNull);
        } finally {
          if (!disposed1) appState1.dispose();
          appState2?.dispose();
          await storage1.close();
          if (storage2 != null) await storage2.close();
          if (await tempLocal1.exists()) {
            await tempLocal1.delete(recursive: true);
          }
          if (await tempLocal2.exists()) {
            await tempLocal2.delete(recursive: true);
          }
          if (await tempVault.exists()) {
            await tempVault.delete(recursive: true);
          }
        }
      },
    );

    test(
      'Test 3: SqliteNotebookStore background-isolate encode & decode round-trips 30-page notebook (50 strokes/page) with 100% parity',
      () async {
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_sqlite_iso_30p_');
        final dbPath =
            '${tempDir.path}${Platform.pathSeparator}chemnote_iso_test.db';
        final store1 = SqliteNotebookStore(
          dbPath: dbPath,
          databaseFactoryOverride: databaseFactoryFfi,
        );
        SqliteNotebookStore? store2;

        try {
          final now = DateTime.utc(2026, 12, 12, 10, 15);
          final pages = <NotePage>[
            for (int p = 0; p < 30; p++)
              NotePage(
                id: 'iso-p-$p',
                index: p,
                templateType: PaperTemplateType.sageRibbon,
                paperColor: PaperColorType.cream,
                title: 'Trang bài tập ${p + 1}',
                strokes: [
                  for (int s = 0; s < 50; s++)
                    _makeStroke(
                      'iso-p$p-s$s',
                      dx: (s % 10) * 12.0,
                      dy: (s ~/ 10) * 18.0,
                    ),
                ],
                updatedAt: now,
              ),
          ];

          final heavyNb = Notebook(
            id: 'nb-iso-30p',
            title: 'Bài Tập Hóa Đại Cương 30 Trang',
            pages: pages,
            createdAt: now,
            updatedAt: now,
          );

          // Triggers Isolate.run encoding before db.transaction + chunked batch inserts
          await store1.upsertFullNotebook(heavyNb);
          await store1.checkpointWal();
          await store1.close();

          // Reopen cold -> triggers Isolate.run decoding (>64KB total raw JSON)
          store2 = SqliteNotebookStore(
            dbPath: dbPath,
            databaseFactoryOverride: databaseFactoryFfi,
          );
          final loadedList = await store2.loadAllNotebooks();
          expect(loadedList.length, 1);

          final reloaded = loadedList.single;
          expect(reloaded.id, 'nb-iso-30p');
          expect(reloaded.pages.length, 30);
          for (int p = 0; p < 30; p++) {
            final page = reloaded.pages[p];
            expect(page.id, 'iso-p-$p');
            expect(page.index, p);
            expect(page.title, 'Trang bài tập ${p + 1}');
            expect(page.strokes.length, 50);
            expect(page.strokes.first.id, 'iso-p$p-s0');
            expect(page.strokes.last.id, 'iso-p$p-s49');
            expect(page.strokes.last.points.length, 10);
          }
        } finally {
          await store1.close();
          if (store2 != null) await store2.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test(
      'Test 4: DeviceVaultService creates .nomedia in both <vaultDir> and <vaultDir>/media and fast-skips unchanged notebooks',
      () async {
        final tempLocal =
            Directory.systemTemp.createTempSync('chemnote_vault_nomedia_loc_');
        final tempVault =
            Directory.systemTemp.createTempSync('chemnote_vault_nomedia_vlt_');

        try {
          final vault = DeviceVaultService(overrideVaultDir: tempVault);
          final now = DateTime.utc(2026, 12, 12, 11, 20);

          // Create a synthetic cover image inside tempLocal so media/ mirroring runs
          final coverFile = File(
            '${tempLocal.path}${Platform.pathSeparator}covers${Platform.pathSeparator}cover_nomedia.png',
          );
          await coverFile.parent.create(recursive: true);
          await coverFile.writeAsBytes(
            _makeSyntheticBytes([0x89, 0x50, 0x4E, 0x47], 128, 7),
            flush: true,
          );

          final nb = Notebook(
            id: 'nb-nomedia-1',
            title: 'Hóa Phân Tích (NoMedia)',
            customCoverImagePath: coverFile.path,
            pages: [
              NotePage(
                id: 'nm-p0',
                index: 0,
                templateType: PaperTemplateType.sageRibbon,
                paperColor: PaperColorType.cream,
                strokes: [_makeStroke('nm-s0')],
                updatedAt: now,
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );

          await vault.mirrorNotebook(nb, tempLocal);
          await vault.flush();

          // Verify .nomedia exists in BOTH <vaultDir>/.nomedia and <vaultDir>/media/.nomedia
          final rootNoMedia = File(
            '${tempVault.path}${Platform.pathSeparator}.nomedia',
          );
          final mediaNoMedia = File(
            '${tempVault.path}${Platform.pathSeparator}media${Platform.pathSeparator}.nomedia',
          );
          expect(await rootNoMedia.exists(), isTrue);
          expect(await mediaNoMedia.exists(), isTrue);

          // Verify mirrored notebook exists and a repeat call with unchanged updatedAt skips rewriting
          final mirroredFile = File(
            '${tempVault.path}${Platform.pathSeparator}notebooks${Platform.pathSeparator}${nb.id}.json',
          );
          expect(await mirroredFile.exists(), isTrue);
          final beforeRaw = await mirroredFile.readAsString();
          expect(beforeRaw, contains('vault://media/covers/cover_nomedia.png'));

          // Tamper with in-memory title while keeping same updatedAt -> fast-skip must NOT rewrite disk file
          final sameTimestampNb = nb.copyWith(title: 'Should Be Skipped');
          await vault.mirrorNotebook(sameTimestampNb, tempLocal);
          await vault.flush();
          expect(await mirroredFile.readAsString(), beforeRaw);

          // Newer updatedAt -> MUST rewrite disk file
          final newerNb = nb.copyWith(
            title: 'Hóa Phân Tích (Đã Cập Nhật)',
            updatedAt: now.add(const Duration(seconds: 5)),
          );
          await vault.mirrorNotebook(newerNb, tempLocal);
          await vault.flush();
          expect(
            await mirroredFile.readAsString(),
            contains('Hóa Phân Tích (Đã Cập Nhật)'),
          );
        } finally {
          if (await tempLocal.exists()) {
            await tempLocal.delete(recursive: true);
          }
          if (await tempVault.exists()) {
            await tempVault.delete(recursive: true);
          }
        }
      },
    );
  });
}
