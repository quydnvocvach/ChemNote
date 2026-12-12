import 'dart:convert';
import 'dart:io';

import 'package:chemnote/features/sync/google_auth_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('v3.16.1 GoogleAuthService private .auth_session.json fallback', () {
    Map<String, String> buildStoredSession({
      required DateTime expiresAt,
      String accessToken = 'initial-access-token',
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

    test(
      'persists session to .auth_session.json, restores user & tokens when FlutterSecureStorage is wiped (APK update), and deletes fallback on signOut',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final tempDir = Directory.systemTemp.createTempSync(
          'chemnote_auth_fallback_',
        );

        try {
          // 1. Start signed in with expired access token so refresh persists both SecureStorage and .auth_session.json
          FlutterSecureStorage.setMockInitialValues(
            buildStoredSession(
              expiresAt: DateTime.now().subtract(const Duration(minutes: 10)),
            ),
          );
          final refreshClient = MockClient((request) async {
            return http.Response(
              jsonEncode(<String, dynamic>{
                'access_token': 'fresh-token-v3161',
                'refresh_token': 'rotated-refresh-v3161',
                'expires_in': 3600,
              }),
              200,
            );
          });

          const secureStorage = FlutterSecureStorage();
          final auth1 = GoogleAuthService(
            secureStorage: secureStorage,
            httpClient: refreshClient,
            sessionFallbackDir: tempDir,
          );
          final user1 = await auth1.loadSavedSession();
          expect(user1, isNotNull);
          expect(user1!.email, 'quydn.work@gmail.com');

          final refreshedToken = await auth1.getValidAccessToken();
          expect(refreshedToken, 'fresh-token-v3161');

          final fallbackFile = File(
            '${tempDir.path}${Platform.pathSeparator}chemnote${Platform.pathSeparator}.auth_session.json',
          );
          expect(await fallbackFile.exists(), isTrue);

          // 2. Simulate HarmonyOS KeyStore wipe across APK update (SecureStorage completely empty!)
          FlutterSecureStorage.setMockInitialValues(<String, String>{});
          final signOutClient = MockClient((_) async => http.Response('', 200));

          final auth2 = GoogleAuthService(
            secureStorage: secureStorage,
            httpClient: signOutClient,
            sessionFallbackDir: tempDir,
          );
          final restoredUser = await auth2.loadSavedSession();
          expect(restoredUser, isNotNull);
          expect(restoredUser!.email, 'quydn.work@gmail.com');
          expect(restoredUser.displayName, 'Quý Đinh');
          expect(auth2.isSignedIn, isTrue);

          // Valid non-expired token restored from fallback without needing any network call
          final validToken = await auth2.getValidAccessToken();
          expect(validToken, 'fresh-token-v3161');

          // Also verify SecureStorage was automatically re-healed from fallback file
          expect(
            await secureStorage.read(key: 'chemnote_oauth_refresh_token'),
            'rotated-refresh-v3161',
          );
          expect(
            await secureStorage.read(key: 'chemnote_oauth_access_token'),
            'fresh-token-v3161',
          );

          // 3. signOut() removes BOTH SecureStorage keys AND .auth_session.json
          await auth2.signOut();
          expect(auth2.isSignedIn, isFalse);
          expect(await fallbackFile.exists(), isFalse);
          expect(
            await secureStorage.read(key: 'chemnote_oauth_user_profile'),
            isNull,
          );

          // 4. Subsequent cold restart stays cleanly signed out
          final auth3 = GoogleAuthService(
            secureStorage: secureStorage,
            sessionFallbackDir: tempDir,
          );
          expect(await auth3.loadSavedSession(), isNull);
          expect(auth3.isSignedIn, isFalse);
        } finally {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );
  });
}
