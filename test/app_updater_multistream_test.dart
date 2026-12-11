import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chemnote/core/services/app_updater_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List _buildSyntheticApk(int sizeBytes) {
  final data = Uint8List(sizeBytes);
  // Standard ZIP / APK local file header signature: PK\x03\x04
  data[0] = 0x50;
  data[1] = 0x4B;
  data[2] = 0x03;
  data[3] = 0x04;
  for (int i = 4; i < sizeBytes; i++) {
    data[i] = (i * 31 + 17) & 0xFF;
  }
  return data;
}

void main() {
  setUpAll(() {
    // Ensure real loopback dart:io HttpClient sockets are allowed for local HttpServer tests.
    HttpOverrides.global = null;
  });

  group('v3.14.1+61: 6-Stream Fresh-TCP APK Downloader & Asset Selector', () {
    test(
      'Test 1: follows 302 redirect -> HEAD Accept-Ranges -> 6-stream 206 Partial Content, reassembles exact 5.2MB APK, and cleans .part',
      () async {
        final payload = _buildSyntheticApk(5452595); // ~5.2 MB
        int redirectHits = 0;
        int headHits = 0;
        int rangeGetHits = 0;
        int connectionCloseHeaders = 0;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((HttpRequest req) async {
          if (req.uri.path == '/redirect') {
            redirectHits++;
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(HttpHeaders.locationHeader, '/cdn/app.apk');
            await req.response.close();
            return;
          }

          if (req.uri.path == '/cdn/app.apk' && req.method == 'HEAD') {
            headHits++;
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              payload.length.toString(),
            );
            await req.response.close();
            return;
          }

          if (req.uri.path == '/cdn/app.apk' && req.method == 'GET') {
            final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
            if ((req.headers.value(HttpHeaders.connectionHeader) ?? '')
                .toLowerCase()
                .contains('close')) {
              connectionCloseHeaders++;
            }
            if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
              rangeGetHits++;
              final parts = rangeHeader.substring(6).split('-');
              final start = int.parse(parts[0]);
              final end = int.parse(parts[1]);
              final slice = Uint8List.sublistView(payload, start, end + 1);
              req.response.statusCode = HttpStatus.partialContent;
              req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
              req.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $start-$end/${payload.length}',
              );
              req.response.headers.set(
                HttpHeaders.contentLengthHeader,
                slice.length.toString(),
              );
              req.response.add(slice);
              await req.response.close();
              return;
            }
          }

          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_updater_multi_');
        try {
          final destPath =
              '${tempDir.path}${Platform.pathSeparator}updates${Platform.pathSeparator}ChemNote-MatePad-11.5s-release.apk';
          final progressEvents = <ApkDownloadProgress>[];

          final downloaded = await AppUpdaterService.downloadApkMultiStream(
            downloadUrl: 'http://127.0.0.1:${server.port}/redirect',
            destinationPath: destPath,
            concurrency: 6,
            chunkSizeBytes: 1024 * 1024, // 1 MB chunks -> 6 parallel Range chunks for 5.2 MB
            onProgress: progressEvents.add,
          );

          expect(redirectHits, 1);
          expect(headHits, 1);
          expect(rangeGetHits, 6);
          expect(connectionCloseHeaders, greaterThanOrEqualTo(6));
          expect(await downloaded.exists(), isTrue);
          expect(await File('$destPath.part').exists(), isFalse);

          final resultBytes = await downloaded.readAsBytes();
          expect(resultBytes.length, payload.length);
          expect(resultBytes, orderedEquals(payload));

          expect(progressEvents, isNotEmpty);
          expect(progressEvents.last.receivedBytes, payload.length);
          expect(progressEvents.last.totalBytes, payload.length);
          expect(progressEvents.last.fraction, closeTo(1.0, 1e-6));
          expect(progressEvents.last.completedChunks, 6);
          expect(progressEvents.last.totalChunks, 6);
        } finally {
          await server.close(force: true);
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test(
      'Test 2: falls back to single-stream download when server omits Accept-Ranges and validates PK header',
      () async {
        final payload = _buildSyntheticApk(256 * 1024); // 256 KB valid APK
        final invalidPayload = Uint8List.fromList(utf8.encode('<html>not an apk</html>'));

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((HttpRequest req) async {
          if (req.uri.path == '/no-range.apk') {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              payload.length.toString(),
            );
            if (req.method == 'GET') {
              req.response.add(payload);
            }
            await req.response.close();
            return;
          }
          if (req.uri.path == '/invalid.apk') {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              invalidPayload.length.toString(),
            );
            if (req.method == 'GET') {
              req.response.add(invalidPayload);
            }
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_updater_fallback_');
        try {
          final destPath =
              '${tempDir.path}${Platform.pathSeparator}fallback.apk';
          final downloaded = await AppUpdaterService.downloadApkMultiStream(
            downloadUrl: 'http://127.0.0.1:${server.port}/no-range.apk',
            destinationPath: destPath,
            concurrency: 6,
            chunkSizeBytes: 64 * 1024,
          );

          expect(await downloaded.exists(), isTrue);
          expect(await File('$destPath.part').exists(), isFalse);
          expect(await downloaded.readAsBytes(), orderedEquals(payload));

          // Non-PK file must be rejected with FormatException and clean up .part
          final badPath = '${tempDir.path}${Platform.pathSeparator}bad.apk';
          await expectLater(
            AppUpdaterService.downloadApkMultiStream(
              downloadUrl: 'http://127.0.0.1:${server.port}/invalid.apk',
              destinationPath: badPath,
            ),
            throwsA(isA<FormatException>()),
          );
          expect(await File(badPath).exists(), isFalse);
          expect(await File('$badPath.part').exists(), isFalse);
        } finally {
          await server.close(force: true);
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test(
      'Test 3: AppUpdaterService.checkForUpdate prefers MatePad/arm64 APK over arm32 APK and parses assetSizeBytes',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, dynamic>{
                'tag_name': 'v9.9.9',
                'html_url':
                    'https://github.com/quydnvocvach/ChemNote/releases/tag/v9.9.9',
                'body': 'Bản cập nhật siêu nhẹ arm64 cho MatePad 11.5"S',
                'assets': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'name': 'ChemNote-Android-arm32-release.apk',
                    'size': 21000000,
                    'browser_download_url':
                        'https://github.com/quydnvocvach/ChemNote/releases/download/v9.9.9/ChemNote-Android-arm32-release.apk',
                  },
                  <String, dynamic>{
                    'name': 'ChemNote-MatePad-11.5s-release.apk',
                    'size': 26500000,
                    'browser_download_url':
                        'https://github.com/quydnvocvach/ChemNote/releases/download/v9.9.9/ChemNote-MatePad-11.5s-release.apk',
                  },
                ],
              }),
            ),
            200,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        });

        final info = await AppUpdaterService.checkForUpdate(client: mockClient);
        expect(info.hasUpdate, isTrue);
        expect(info.latestVersion, '9.9.9');
        expect(info.assetName, 'ChemNote-MatePad-11.5s-release.apk');
        expect(info.assetSizeBytes, 26500000);
        expect(
          info.downloadUrl,
          endsWith('/ChemNote-MatePad-11.5s-release.apk'),
        );
      },
    );

    test(
      'Test 4: ApkDownloadCancelToken.cancel() aborts in-flight multi-stream download and deletes .part file',
      () async {
        final payload = _buildSyntheticApk(4 * 1024 * 1024); // 4 MB
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((HttpRequest req) async {
          if (req.method == 'HEAD') {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              payload.length.toString(),
            );
            await req.response.close();
            return;
          }

          final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
          if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
            final parts = rangeHeader.substring(6).split('-');
            final start = int.parse(parts[0]);
            final end = int.parse(parts[1]);
            final totalSlice = end - start + 1;
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${payload.length}',
            );
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              totalSlice.toString(),
            );
            // Drip-feed 16 KB every 30ms so cancellation interrupts cleanly mid-transfer
            try {
              const int step = 16 * 1024;
              for (int pos = start; pos <= end; pos += step) {
                final int chunkEnd = pos + step - 1 > end ? end : pos + step - 1;
                req.response.add(Uint8List.sublistView(payload, pos, chunkEnd + 1));
                await req.response.flush();
                await Future<void>.delayed(const Duration(milliseconds: 30));
              }
              await req.response.close();
            } catch (_) {
              // Expected when client aborts socket on cancellation.
            }
            return;
          }

          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final tempDir =
            Directory.systemTemp.createTempSync('chemnote_updater_cancel_');
        try {
          final destPath =
              '${tempDir.path}${Platform.pathSeparator}cancelled.apk';
          final cancelToken = ApkDownloadCancelToken();

          await expectLater(
            AppUpdaterService.downloadApkMultiStream(
              downloadUrl: 'http://127.0.0.1:${server.port}/slow.apk',
              destinationPath: destPath,
              concurrency: 4,
              chunkSizeBytes: 512 * 1024,
              cancelToken: cancelToken,
              onProgress: (progress) {
                if (progress.receivedBytes > 0 && !cancelToken.isCancelled) {
                  cancelToken.cancel();
                }
              },
            ),
            throwsA(isA<ApkDownloadCancelledException>()),
          );

          expect(cancelToken.isCancelled, isTrue);
          expect(await File(destPath).exists(), isFalse);
          expect(await File('$destPath.part').exists(), isFalse);
        } finally {
          await server.close(force: true);
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );
  });
}
