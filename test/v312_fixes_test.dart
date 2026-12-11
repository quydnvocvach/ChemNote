import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:chemnote/app.dart';
import 'package:chemnote/core/models/drawing_elements.dart';
import 'package:chemnote/core/models/note_page.dart';
import 'package:chemnote/core/models/notebook.dart';
import 'package:chemnote/core/providers/app_state.dart';
import 'package:chemnote/core/storage/local_storage_service.dart';
import 'package:chemnote/features/canvas/note_editor_screen.dart';
import 'package:chemnote/features/chemistry/chemistry_hub_sheet.dart';
import 'package:chemnote/features/chemistry/data/elements_data.dart';
import 'package:chemnote/features/sync/google_auth_service.dart';
import 'package:chemnote/features/sync/google_drive_service.dart';
import 'package:chemnote/features/sync/google_oauth_config.dart';
import 'package:chemnote/features/sync/sync_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

void main() {
  group('v3.12.0 Fix #1: Atomic PDF appendPages & Deferred-Save Data-Loss Guard', () {
    test(
      'appendPages cancels armed deferred edit & viewport saves and preserves all PDF pages on disk',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_v312_fix1_');
        final storage = LocalStorageService(baseDirectory: tempDir);
        final appState = AppState(storage: storage);

        try {
          final now = DateTime.utc(2026, 12, 10, 10, 0);
          final nb = await appState.createNotebook(
            title: 'Hóa Lý — Điện Hóa Học',
            defaultTemplate: PaperTemplateType.sageRibbon,
            defaultPaperColor: PaperColorType.cream,
          );
          expect(nb.pages.length, 1);

          // 1. Arm BOTH a deferred stroke/page save (2800ms timer) AND a deferred viewport save (900ms timer)
          final editedFirstPage = nb.pages.first.copyWith(
            textElements: [
              TextElement(
                id: 'txt-1',
                text: 'Phương trình Nernst',
                x: 40,
                y: 60,
                fontSize: 18,
                colorValue: 0xFF1E293B,
              ),
            ],
            updatedAt: now,
          );
          await appState.updatePage(nb.id, editedFirstPage);
          await appState.saveNotebookViewportState(
            nb.id,
            lastPageIndex: 0,
            lastScrollOffsetY: 120.0,
            flushImmediately: false,
          );

          // 2. Atomically append 3 imported PDF pages while stale deferred timers were armed
          final pdfPages = <NotePage>[
            NotePage(
              id: 'pdf-slide-1',
              index: 0,
              templateType: PaperTemplateType.blank,
              paperColor: PaperColorType.white,
              pdfBackgroundPath: '/tmp/chem_slides/slide_1.png',
              pdfPageNumber: 1,
              updatedAt: now,
            ),
            NotePage(
              id: 'pdf-slide-2',
              index: 1,
              templateType: PaperTemplateType.blank,
              paperColor: PaperColorType.white,
              pdfBackgroundPath: '/tmp/chem_slides/slide_2.png',
              pdfPageNumber: 2,
              updatedAt: now,
            ),
            NotePage(
              id: 'pdf-slide-3',
              index: 2,
              templateType: PaperTemplateType.blank,
              paperColor: PaperColorType.white,
              pdfBackgroundPath: '/tmp/chem_slides/slide_3.png',
              pdfPageNumber: 3,
              updatedAt: now,
            ),
          ];

          final appended = await appState.appendPages(nb.id, pdfPages);
          expect(appended, isNotNull);
          expect(appended!.pages.length, 4);
          expect(
            appended.pages.map((p) => p.index).toList(),
            [0, 1, 2, 3],
          );

          // 3. Arm another viewport-only deferred save and flush everything to disk
          await appState.saveNotebookViewportState(
            nb.id,
            lastPageIndex: 2,
            lastScrollOffsetY: 420.0,
            flushImmediately: false,
          );
          await appState.flushPendingSaves();
          await storage.flushNotebookWrites();
          await storage.flushSidecarWrites();

          // In-memory state keeps all 4 pages intact
          final live = appState.getNotebookById(nb.id)!;
          expect(live.pages.length, 4);
          expect(live.pages[1].pdfBackgroundPath, '/tmp/chem_slides/slide_1.png');
          expect(live.pages[3].pdfBackgroundPath, '/tmp/chem_slides/slide_3.png');
          expect(live.lastPageIndex, 2);

          // 4. Reload fresh AppState from disk and verify ALL imported PDF pages survived
          final reloaded = AppState(
            storage: LocalStorageService(baseDirectory: tempDir),
          );
          try {
            await reloaded.loadAll();
            final diskNb = reloaded.getNotebookById(nb.id);
            expect(diskNb, isNotNull);
            expect(diskNb!.pages.length, 4);
            expect(diskNb.pages[0].textElements.first.text, 'Phương trình Nernst');
            expect(diskNb.pages[1].pdfBackgroundPath, '/tmp/chem_slides/slide_1.png');
            expect(diskNb.pages[2].pdfBackgroundPath, '/tmp/chem_slides/slide_2.png');
            expect(diskNb.pages[3].pdfBackgroundPath, '/tmp/chem_slides/slide_3.png');
            expect(diskNb.lastPageIndex, 2);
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
  });

  group('v3.12.0 Fix #2: Pull-to-add Page After PDF Restores Notebook Template & Color', () {
    testWidgets(
      'tapping add-page after a PDF-backed blank/white page creates sageRibbon cream page from notebook defaults',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_v312_fix2_');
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
          final now = DateTime.utc(2026, 12, 10, 10, 5);
          final nb = await appState.createNotebook(
            title: 'Slide PDF Hóa Vô Cơ',
            defaultTemplate: PaperTemplateType.sageRibbon,
            defaultPaperColor: PaperColorType.cream,
            initialPages: [
              NotePage(
                id: 'pdf-page-0',
                index: 0,
                templateType: PaperTemplateType.blank,
                paperColor: PaperColorType.white,
                pdfBackgroundPath: '/tmp/missing_slide_0.png',
                pdfPageNumber: 1,
                updatedAt: now,
              ),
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
        await tester.pump(const Duration(milliseconds: 450));
        expect(tester.takeException(), isNull);

        final addBtn = find.text('Chạm để thêm trang mới');
        expect(addBtn, findsOneWidget);
        await tester.tap(addBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);

        final updated = appState.getNotebookById(notebookId)!;
        expect(updated.pages.length, 2);
        final addedPage = updated.pages.last;
        expect(addedPage.pdfBackgroundPath, isNull);
        expect(addedPage.templateType, PaperTemplateType.sageRibbon);
        expect(addedPage.paperColor, PaperColorType.cream);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('v3.12.0 Fix #3 & #4: Chemistry Hub, Periodic Table & Standard Reduction Potentials E°', () {
    test('kStandardReductionPotentialsByZ covers key electrochemistry elements accurately', () {
      const requiredZ = <int>[
        1, // H
        3, // Li
        11, // Na
        12, // Mg
        13, // Al
        26, // Fe
        29, // Cu
        30, // Zn
        47, // Ag
        17, // Cl
        8, // O
        25, // Mn
        24, // Cr
        79, // Au
        82, // Pb
      ];

      for (final z in requiredZ) {
        expect(
          kStandardReductionPotentialsByZ[z],
          isNotNull,
          reason: 'Missing standard reduction potentials for Z=$z',
        );
        expect(
          kStandardReductionPotentialsByZ[z],
          isNotEmpty,
          reason: 'Empty standard reduction potentials for Z=$z',
        );
      }

      ChemicalElement byZ(int z) =>
          kChemicalElements.firstWhere((e) => e.atomicNumber == z);

      expect(byZ(1).standardReductionPotentials, contains('2H⁺/H₂: 0.00 V'));
      expect(byZ(26).standardReductionPotentials, contains('Fe²⁺/Fe: -0.44 V'));
      expect(byZ(26).standardReductionPotentials, contains('Fe³⁺/Fe²⁺: +0.77 V'));
      expect(byZ(47).standardReductionPotentials, contains('Ag⁺/Ag: +0.80 V'));
      expect(byZ(47).standardReductionPotentials, contains('AgCl/Ag: +0.22 V'));
      expect(byZ(29).standardReductionPotentials, contains('Cu²⁺/Cu: +0.34 V'));
      expect(byZ(9).standardReductionPotentials, contains('F₂/2F⁻: +2.87 V'));
      expect(byZ(2).standardReductionPotentials, isEmpty); // He noble gas
    });

    testWidgets(
      'MatePad Landscape 1200x760: Quick Symbols collapsed, 5 tools on RIGHT rail, full 18-col table, non-overlapping E° detail panel',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ChemistryHubSheet(
                onInsertStencil: (_) {},
                onInsertText: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 1. Quick Symbols collapsed by default
        expect(find.text('Ký hiệu nhanh'), findsOneWidget);
        expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);
        expect(find.text('₀'), findsNothing);

        // Expanding reveals quick symbols cleanly, collapsing hides again
        await tester.tap(find.text('Ký hiệu nhanh'));
        await tester.pumpAndSettle();
        expect(find.text('₀'), findsOneWidget);
        expect(find.byIcon(Icons.keyboard_arrow_up), findsOneWidget);

        await tester.tap(find.text('Ký hiệu nhanh'));
        await tester.pumpAndSettle();
        expect(find.text('₀'), findsNothing);

        // 2. All 5 tool tabs sit on the RIGHT vertical rail (x > 1050)
        for (final tabLabel in const <String>[
          'Bảng tuần hoàn',
          'Tính M',
          'Công thức Hóa',
          'Khuôn & Sticker',
          'Cân bằng PT',
        ]) {
          final finder = find.text(tabLabel);
          expect(finder, findsOneWidget);
          expect(tester.getCenter(finder).dx, greaterThan(1050.0));
        }

        // 3. Full 18-column Periodic Table renders & tapping Fe opens non-overlapping side panel with E°
        final gridFinder = find.byKey(const ValueKey<String>('periodic_table_grid'));
        expect(gridFinder, findsOneWidget);
        expect(find.text('18'), findsAtLeastNWidgets(1));

        await tester.tap(find.text('Fe'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final detailFinder = find.byKey(const ValueKey<String>('element_detail_card'));
        expect(detailFinder, findsOneWidget);
        expect(find.text('Thế khử chuẩn E° (25°C, SHE)'), findsOneWidget);
        expect(find.textContaining('-0.44 V'), findsOneWidget);
        expect(find.textContaining('+0.77 V'), findsOneWidget);

        // Mathematically prove ZERO overlap between Periodic Table grid and Detail panel
        final gridRect = tester.getRect(gridFinder);
        final detailRect = tester.getRect(detailFinder);
        expect(gridRect.overlaps(detailRect), isFalse);
        expect(detailRect.left, greaterThanOrEqualTo(gridRect.right - 1.0));

        // Switching to Ag updates E° couples cleanly
        await tester.tap(find.text('Ag'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('+0.80 V'), findsOneWidget);
        expect(find.textContaining('+0.22 V'), findsOneWidget);
      },
    );

    testWidgets(
      'Portrait 720x1024: Quick Symbols collapsed & Element Detail Card renders BELOW Periodic Table with zero overlap',
      (tester) async {
        tester.view.physicalSize = const Size(720, 1024);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ChemistryHubSheet(
                onInsertStencil: (_) {},
                onInsertText: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('₀'), findsNothing);

        await tester.tap(find.text('Fe'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final gridFinder = find.byKey(const ValueKey<String>('periodic_table_grid'));
        final detailFinder = find.byKey(const ValueKey<String>('element_detail_card'));
        expect(gridFinder, findsOneWidget);
        expect(detailFinder, findsOneWidget);

        final gridRect = tester.getRect(gridFinder);
        final detailRect = tester.getRect(detailFinder);
        expect(gridRect.overlaps(detailRect), isFalse);
        expect(detailRect.top, greaterThanOrEqualTo(gridRect.bottom - 1.0));
        expect(find.textContaining('-0.44 V'), findsOneWidget);
        expect(find.textContaining('+0.77 V'), findsOneWidget);
      },
    );
  });

  group('v3.12.0 Fix #5: Google OAuth Refresh Reliability, Login Hint & 401 Auto-Recovery', () {
    Map<String, String> buildStoredSession({
      required DateTime expiresAt,
      String accessToken = 'stale-access-token',
      String refreshToken = 'initial-refresh-token',
    }) {
      return <String, String>{
        'chemnote_google_oauth_client_id':
            '12345.apps.googleusercontent.com',
        'chemnote_google_oauth_client_secret': 'GOCSPX-test-secret',
        'chemnote_oauth_access_token': accessToken,
        'chemnote_oauth_refresh_token': refreshToken,
        'chemnote_oauth_expires_at': expiresAt.toIso8601String(),
        'chemnote_oauth_user_profile': jsonEncode(<String, dynamic>{
          'email': 'quydn.work@gmail.com',
          'displayName': 'Quý Đinh',
          'photoUrl': null,
          'isDemoMode': false,
        }),
        'chemnote_oauth_demo_mode': 'false',
      };
    }

    test('GoogleOAuthConfig.buildAuthorizationUri includes login_hint and access_type=offline', () {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues(<String, String>{});
      final config = GoogleOAuthConfig();

      final uri = config.buildAuthorizationUri(
        clientId: '12345.apps.googleusercontent.com',
        codeChallenge: 'challenge-xyz',
        state: 'state-123',
        loginHint: 'quydn.work@gmail.com',
      );
      expect(uri.queryParameters['login_hint'], 'quydn.work@gmail.com');
      expect(uri.queryParameters['access_type'], 'offline');
      expect(uri.queryParameters['prompt'], 'consent');
      expect(uri.queryParameters['code_challenge_method'], 'S256');
    });

    test('transient 503 during refresh retries once, throws network GoogleAuthException, and keeps needsReauth == false', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues(
        buildStoredSession(
          expiresAt: DateTime.now().subtract(const Duration(minutes: 10)),
        ),
      );

      int refreshCalls = 0;
      final mockClient = MockClient((request) async {
        expect(request.url.toString(), GoogleOAuthConfig.tokenEndpoint);
        refreshCalls++;
        return http.Response('Service Unavailable', 503);
      });

      final auth = GoogleAuthService(httpClient: mockClient);
      await auth.loadSavedSession();
      expect(auth.isSignedIn, isTrue);

      await expectLater(
        auth.getValidAccessToken(),
        throwsA(isA<GoogleAuthException>()),
      );
      expect(refreshCalls, 2);
      expect(auth.needsReauth, isFalse);
    });

    test('HTTP 400 invalid_grant sets needsReauth == true with clear 7-day Testing guidance', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues(
        buildStoredSession(
          expiresAt: DateTime.now().subtract(const Duration(minutes: 10)),
        ),
      );

      int refreshCalls = 0;
      final mockClient = MockClient((request) async {
        refreshCalls++;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'error': 'invalid_grant',
            'error_description': 'Token has been expired or revoked.',
          }),
          400,
        );
      });

      final auth = GoogleAuthService(httpClient: mockClient);
      await auth.loadSavedSession();

      final token = await auth.getValidAccessToken();
      expect(token, isNull);
      expect(refreshCalls, 1);
      expect(auth.needsReauth, isTrue);
      expect(auth.lastAuthError, contains('7 ngày'));
    });

    test('successful refresh persists rotated refresh_token to FlutterSecureStorage', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues(
        buildStoredSession(
          expiresAt: DateTime.now().subtract(const Duration(minutes: 10)),
        ),
      );

      final mockClient = MockClient((request) async {
        expect(request.bodyFields['client_secret'], 'GOCSPX-test-secret');
        expect(request.bodyFields['refresh_token'], 'initial-refresh-token');
        return http.Response(
          jsonEncode(<String, dynamic>{
            'access_token': 'fresh-access-token-2026',
            'refresh_token': 'rotated-refresh-token-999',
            'expires_in': 3600,
          }),
          200,
        );
      });

      const storage = FlutterSecureStorage();
      final auth = GoogleAuthService(
        secureStorage: storage,
        httpClient: mockClient,
      );
      await auth.loadSavedSession();

      final token = await auth.getValidAccessToken();
      expect(token, 'fresh-access-token-2026');
      expect(auth.needsReauth, isFalse);
      expect(auth.lastAuthError, isNull);

      final persistedRefresh =
          await storage.read(key: 'chemnote_oauth_refresh_token');
      expect(persistedRefresh, 'rotated-refresh-token-999');
    });

    test('GoogleDriveService auto-recovers from HTTP 401 by calling forceRefreshAccessToken and retrying once', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      // Start with a non-expired cached token that Google Drive rejects with 401
      FlutterSecureStorage.setMockInitialValues(
        buildStoredSession(
          expiresAt: DateTime.now().add(const Duration(minutes: 45)),
          accessToken: 'stale-cached-access-token',
        ),
      );

      int driveGetCalls = 0;
      int tokenRefreshCalls = 0;

      final mockClient = MockClient((request) async {
        if (request.url.toString() == GoogleOAuthConfig.tokenEndpoint) {
          tokenRefreshCalls++;
          return http.Response(
            jsonEncode(<String, dynamic>{
              'access_token': 'recovered-access-token',
              'expires_in': 3600,
            }),
            200,
          );
        }

        if (request.url.host == 'www.googleapis.com' &&
            request.url.path == '/drive/v3/files') {
          driveGetCalls++;
          final authHeader = request.headers['Authorization'];
          if (driveGetCalls == 1) {
            expect(authHeader, 'Bearer stale-cached-access-token');
            return http.Response(
              jsonEncode(<String, dynamic>{
                'error': <String, dynamic>{'code': 401, 'message': 'Invalid Credentials'},
              }),
              401,
            );
          }
          expect(authHeader, 'Bearer recovered-access-token');
          return http.Response(
            jsonEncode(<String, dynamic>{
              'files': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'drive-folder-recovered-123',
                  'name': GoogleDriveService.appFolderName,
                },
              ],
            }),
            200,
          );
        }

        return http.Response('Unexpected URL: ${request.url}', 500);
      });

      final auth = GoogleAuthService(httpClient: mockClient);
      await auth.loadSavedSession();
      final drive = GoogleDriveService(
        authService: auth,
        httpClient: mockClient,
      );

      final folderId = await drive.ensureAppFolder();
      expect(folderId, 'drive-folder-recovered-123');
      expect(driveGetCalls, 2);
      expect(tokenRefreshCalls, 1);
      expect(auth.needsReauth, isFalse);
    });
  });

  group('v3.12.1: Zero-Stutter Deferred Delete, PDF Sync Preservation & Global M-Pencil Scroll', () {
    test(
      'AppState.deletePage & deletePages with deferSave: true update RAM immediately, flush cleanly, and reload intact',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_v3121_defer_del_');
        final storage = LocalStorageService(baseDirectory: tempDir);
        final appState = AppState(storage: storage);

        try {
          final now = DateTime.utc(2026, 12, 11, 13, 0);
          final nb = await appState.createNotebook(
            title: 'Sổ Kiểm Thử Xóa Mượt',
            initialPages: [
              for (int i = 0; i < 5; i++)
                NotePage(
                  id: 'pg-$i',
                  index: i,
                  templateType: PaperTemplateType.sageRibbon,
                  paperColor: PaperColorType.white,
                  updatedAt: now,
                ),
            ],
          );
          expect(nb.pages.length, 5);

          // 1. Single-page deferred delete updates RAM immediately & reindexes
          await appState.deletePage(nb.id, 'pg-1', deferSave: true);
          final afterSingle = appState.getNotebookById(nb.id)!;
          expect(
            afterSingle.pages.map((p) => p.id).toList(),
            ['pg-0', 'pg-2', 'pg-3', 'pg-4'],
          );
          expect(
            afterSingle.pages.map((p) => p.index).toList(),
            [0, 1, 2, 3],
          );

          // 2. Batch multi-select deferred delete updates RAM immediately & reindexes
          await appState.deletePages(
            nb.id,
            const <String>{'pg-2', 'pg-4'},
            deferSave: true,
          );
          final afterBatch = appState.getNotebookById(nb.id)!;
          expect(
            afterBatch.pages.map((p) => p.id).toList(),
            ['pg-0', 'pg-3'],
          );
          expect(afterBatch.pages.map((p) => p.index).toList(), [0, 1]);

          // 3. Flush pending saves & verify disk reload preserves exact remaining pages
          await appState.flushPendingSaves(onlyEdited: true);
          await storage.flushNotebookWrites();
          await storage.flushSidecarWrites();

          final reloaded = AppState(
            storage: LocalStorageService(baseDirectory: tempDir),
          );
          try {
            await reloaded.loadAll();
            final diskNb = reloaded.getNotebookById(nb.id)!;
            expect(diskNb.pages.map((p) => p.id).toList(), ['pg-0', 'pg-3']);
            expect(diskNb.pages.map((p) => p.index).toList(), [0, 1]);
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

    test(
      'SyncManager.resolveConflict preserves local unuploaded PDF pages even when remote clock is newer (and backs up meaningful remote diff)',
      () {
        final manager = SyncManager(
          attachConnectivityListener: false,
          debounceDuration: const Duration(milliseconds: 50),
        );
        addTearDown(manager.dispose);

        final tLocal = DateTime.utc(2026, 12, 11, 10, 0, 0);
        final tRemoteNewer = DateTime.utc(2026, 12, 11, 10, 5, 0);

        final localWithPdf = Notebook(
          id: 'nb-pdf-sync',
          title: 'Hóa Phân Tích',
          createdAt: DateTime.utc(2026, 12, 1),
          updatedAt: tLocal,
          syncStatus: SyncStatus.pendingUpload,
          driveFileId: 'drive-file-1',
          pages: [
            NotePage(id: 'p0', index: 0, updatedAt: tLocal),
            NotePage(
              id: 'pdf-1',
              index: 1,
              templateType: PaperTemplateType.blank,
              paperColor: PaperColorType.white,
              pdfBackgroundPath: '/tmp/slides/slide_1.png',
              pdfPageNumber: 1,
              updatedAt: tLocal,
            ),
            NotePage(
              id: 'pdf-2',
              index: 2,
              templateType: PaperTemplateType.blank,
              paperColor: PaperColorType.white,
              pdfBackgroundPath: '/tmp/slides/slide_2.png',
              pdfPageNumber: 2,
              updatedAt: tLocal,
            ),
          ],
        );

        final remoteOlderContentNewerClock = Notebook(
          id: 'nb-pdf-sync',
          title: 'Hóa Phân Tích (Bản trên Drive)',
          createdAt: DateTime.utc(2026, 12, 1),
          updatedAt: tRemoteNewer,
          syncStatus: SyncStatus.synced,
          driveFileId: 'drive-file-1',
          pages: [
            NotePage(id: 'p0', index: 0, updatedAt: tRemoteNewer),
          ],
        );

        final res = manager.resolveConflict(
          local: localWithPdf,
          remote: remoteOlderContentNewerClock,
          lastSyncedAt: DateTime.utc(2026, 12, 11, 9, 0, 0),
        );

        expect(res.winner, ConflictWinner.local);
        expect(res.resolvedNotebook.pages.length, 3);
        expect(
          res.resolvedNotebook.pages[1].pdfBackgroundPath,
          '/tmp/slides/slide_1.png',
        );
        expect(res.conflictBackupCopy, isNotNull);
        expect(res.conflictBackupCopy!.title, contains('Bản sao xung đột'));
      },
    );

    test(
      'AppState.upsertNotebookFromSync refuses to overwrite a pendingUpload local notebook that has more pages than remote',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_v3121_upsert_');
        final appState = AppState(
          storage: LocalStorageService(baseDirectory: tempDir),
        );

        try {
          final now = DateTime.utc(2026, 12, 11, 13, 10);
          final nb = await appState.createNotebook(title: 'Giáo Trình Điện Hóa');
          await appState.updateNotebook(
            nb.copyWith(
              driveFileId: 'drive-99',
              syncStatus: SyncStatus.synced,
            ),
            markPendingSync: false,
          );

          // Locally import 2 PDF pages -> becomes pendingUpload with 3 pages
          await appState.appendPages(nb.id, [
            NotePage(
              id: 'pdf-a',
              index: 1,
              pdfBackgroundPath: '/tmp/a.png',
              pdfPageNumber: 1,
              updatedAt: now,
            ),
            NotePage(
              id: 'pdf-b',
              index: 2,
              pdfBackgroundPath: '/tmp/b.png',
              pdfPageNumber: 2,
              updatedAt: now,
            ),
          ]);
          final localBefore = appState.getNotebookById(nb.id)!;
          expect(localBefore.syncStatus, SyncStatus.pendingUpload);
          expect(localBefore.pages.length, 3);

          // Shorter remote copy with newer clock must NOT overwrite local PDF pages
          final shorterRemote = localBefore.copyWith(
            pages: [localBefore.pages.first],
            updatedAt: now.add(const Duration(minutes: 10)),
            syncStatus: SyncStatus.synced,
          );
          await appState.upsertNotebookFromSync(shorterRemote);

          final localAfter = appState.getNotebookById(nb.id)!;
          expect(localAfter.pages.length, 3);
          expect(localAfter.syncStatus, SyncStatus.pendingUpload);
          expect(localAfter.pages[1].pdfBackgroundPath, '/tmp/a.png');
          expect(localAfter.pages[2].pdfBackgroundPath, '/tmp/b.png');
        } finally {
          await appState.flushPendingSaves();
          appState.dispose();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    testWidgets(
      'ChemNoteApp global ScrollBehavior includes PointerDeviceKind.stylus and invertedStylus in dragDevices',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_v3121_scroll_');
        final appState = AppState(
          storage: LocalStorageService(baseDirectory: tempDir),
        );
        final syncManager = SyncManager(
          appState: appState,
          attachConnectivityListener: false,
        );
        addTearDown(() {
          syncManager.dispose();
          appState.dispose();
          try {
            if (tempDir.existsSync()) {
              tempDir.deleteSync(recursive: true);
            }
          } catch (_) {}
        });

        await tester.pumpWidget(
          ChemNoteApp(
            appState: appState,
            syncManager: syncManager,
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final materialApp =
            tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(materialApp.scrollBehavior, isNotNull);
        final devices = materialApp.scrollBehavior!.dragDevices;
        expect(devices, contains(PointerDeviceKind.touch));
        expect(devices, contains(PointerDeviceKind.stylus));
        expect(devices, contains(PointerDeviceKind.invertedStylus));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
