import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

const String kAppVersion = '3.14.1';
const String kGithubReleasesLatestApi =
    'https://api.github.com/repos/quydnvocvach/ChemNote/releases/latest';
const String kGithubReleasesFallbackUrl =
    'https://github.com/quydnvocvach/ChemNote/releases/latest';

class AppUpdateInfo {
  final bool hasUpdate;
  final String currentVersion;
  final String latestVersion;
  final String releaseNotes;
  final String downloadUrl;
  final String htmlUrl;
  final String? errorMessage;
  final int? assetSizeBytes;
  final String assetName;

  const AppUpdateInfo({
    required this.hasUpdate,
    required this.currentVersion,
    required this.latestVersion,
    this.releaseNotes = '',
    this.downloadUrl = kGithubReleasesFallbackUrl,
    this.htmlUrl = kGithubReleasesFallbackUrl,
    this.errorMessage,
    this.assetSizeBytes,
    this.assetName = 'ChemNote-MatePad-11.5s-release.apk',
  });
}

class ApkDownloadProgress {
  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSec;
  final int activeStreams;
  final int completedChunks;
  final int totalChunks;

  const ApkDownloadProgress({
    required this.receivedBytes,
    required this.totalBytes,
    required this.speedBytesPerSec,
    required this.activeStreams,
    required this.completedChunks,
    required this.totalChunks,
  });

  double? get fraction => totalBytes > 0
      ? (receivedBytes / totalBytes).clamp(0.0, 1.0).toDouble()
      : null;
}

class ApkDownloadCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void _addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void _removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final snapshot = List<void Function()>.from(_listeners);
    _listeners.clear();
    for (final fn in snapshot) {
      try {
        fn();
      } catch (_) {}
    }
  }
}

class ApkDownloadCancelledException implements Exception {
  const ApkDownloadCancelledException();

  @override
  String toString() => 'Đã hủy tải xuống bản cập nhật.';
}

/// Kiểm tra phiên bản APK mới nhất trên GitHub Releases (`quydnvocvach/ChemNote`),
/// tải nhanh đa luồng 6 kết nối TCP tươi (vượt bóp băng thông 1 luồng) và cài đặt trực tiếp trên MatePad 11.5"S.
class AppUpdaterService {
  static Future<AppUpdateInfo> checkForUpdate({http.Client? client}) async {
    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      final response = await httpClient.get(
        Uri.parse(kGithubReleasesLatestApi),
        headers: const {'Accept': 'application/vnd.github+json'},
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode != 200) {
        return const AppUpdateInfo(
          hasUpdate: false,
          currentVersion: kAppVersion,
          latestVersion: kAppVersion,
          errorMessage: 'Không thể kết nối máy chủ cập nhật GitHub.',
        );
      }

      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final rawTag = (json['tag_name'] as String? ?? kAppVersion).trim();
      final latestVersion = rawTag.startsWith('v') || rawTag.startsWith('V')
          ? rawTag.substring(1)
          : rawTag;
      final htmlUrl =
          (json['html_url'] as String?) ?? kGithubReleasesFallbackUrl;
      final body = (json['body'] as String?) ?? '';

      String downloadUrl = htmlUrl;
      int? assetSizeBytes;
      String assetName = 'ChemNote-MatePad-11.5s-release.apk';

      final assets = json['assets'] as List<dynamic>? ?? const [];
      Map<String, dynamic>? preferredAsset;
      Map<String, dynamic>? fallbackApkAsset;
      for (final asset in assets) {
        if (asset is Map<String, dynamic>) {
          final rawName = (asset['name'] as String? ?? '').trim();
          final lowerName = rawName.toLowerCase();
          final browserUrl = asset['browser_download_url'] as String?;
          if (lowerName.endsWith('.apk') &&
              browserUrl != null &&
              browserUrl.isNotEmpty) {
            fallbackApkAsset ??= asset;
            if (lowerName.contains('matepad') || lowerName.contains('arm64')) {
              preferredAsset = asset;
              break;
            }
          }
        }
      }

      final chosenAsset = preferredAsset ?? fallbackApkAsset;
      if (chosenAsset != null) {
        downloadUrl = chosenAsset['browser_download_url'] as String;
        assetSizeBytes = (chosenAsset['size'] as num?)?.toInt();
        final chosenName = (chosenAsset['name'] as String? ?? '').trim();
        if (chosenName.isNotEmpty) {
          assetName = chosenName;
        }
      }

      return AppUpdateInfo(
        hasUpdate: compareSemver(latestVersion, kAppVersion) > 0,
        currentVersion: kAppVersion,
        latestVersion: latestVersion,
        releaseNotes: body,
        downloadUrl: downloadUrl,
        htmlUrl: htmlUrl,
        assetSizeBytes: assetSizeBytes,
        assetName: assetName,
      );
    } catch (e) {
      return AppUpdateInfo(
        hasUpdate: false,
        currentVersion: kAppVersion,
        latestVersion: kAppVersion,
        errorMessage: 'Lỗi kiểm tra cập nhật: $e',
      );
    } finally {
      if (ownsClient) {
        httpClient.close();
      }
    }
  }

  /// Tải APK tốc độ cao bằng nhiều luồng HTTP Range độc lập (`persistentConnection = false`,
  /// mỗi đoạn 2MB mở 1 socket TCP mới để tránh bị ISP bóp tốc độ trên kết nối đơn).
  static Future<File> downloadApkMultiStream({
    required String downloadUrl,
    required String destinationPath,
    int concurrency = 6,
    int chunkSizeBytes = 2 * 1024 * 1024,
    void Function(ApkDownloadProgress progress)? onProgress,
    ApkDownloadCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken);
    final initialUri = Uri.tryParse(downloadUrl);
    if (initialUri == null || !initialUri.hasScheme) {
      throw const FormatException('Đường dẫn tải APK không hợp lệ.');
    }

    final int safeConcurrency = concurrency.clamp(1, 12).toInt();
    final int safeChunkSize =
        chunkSizeBytes < 64 * 1024 ? 64 * 1024 : chunkSizeBytes;

    // Bước A + B: Theo dõi chuyển hướng thủ công tới CDN gốc & gửi HEAD kiểm tra Content-Length + Accept-Ranges.
    final probe = await _resolveAndProbe(initialUri, cancelToken: cancelToken);
    _throwIfCancelled(cancelToken);

    final destFile = File(destinationPath);
    final parentDir = destFile.parent;
    if (!await parentDir.exists()) {
      await parentDir.create(recursive: true);
    }
    final partFile = File('$destinationPath.part');
    if (await partFile.exists()) {
      await partFile.delete();
    }

    try {
      if (probe.supportsRange && probe.contentLength > safeChunkSize) {
        await _downloadChunkedMultiStream(
          directUri: probe.directUri,
          partFile: partFile,
          contentLength: probe.contentLength,
          concurrency: safeConcurrency,
          chunkSizeBytes: safeChunkSize,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
      } else {
        await _downloadSingleStream(
          directUri: probe.directUri,
          partFile: partFile,
          expectedLength: probe.contentLength,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
      }

      _throwIfCancelled(cancelToken);

      if (!await _hasValidApkZipHeader(partFile)) {
        throw const FormatException(
          'Tệp tải về không phải gói cài đặt APK hợp lệ (thiếu chữ ký PK).',
        );
      }

      if (await destFile.exists()) {
        await destFile.delete();
      }
      await partFile.rename(destinationPath);
      return File(destinationPath);
    } catch (_) {
      try {
        if (await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }

  static void _throwIfCancelled(ApkDownloadCancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw const ApkDownloadCancelledException();
    }
  }

  static Future<({Uri directUri, int contentLength, bool supportsRange})>
      _resolveAndProbe(
    Uri startUri, {
    ApkDownloadCancelToken? cancelToken,
  }) async {
    Uri currentUri = startUri;
    for (int hop = 0; hop < 6; hop++) {
      _throwIfCancelled(cancelToken);
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      void abortClient() => client.close(force: true);
      cancelToken?._addListener(abortClient);
      try {
        final req = await client
            .openUrl('HEAD', currentUri)
            .timeout(const Duration(seconds: 10));
        req.followRedirects = false;
        req.persistentConnection = false;
        req.headers.set(HttpHeaders.connectionHeader, 'close');
        req.headers.set(HttpHeaders.userAgentHeader, 'ChemNote/$kAppVersion');
        final res = await req.close().timeout(const Duration(seconds: 10));
        final status = res.statusCode;
        final location = res.headers.value(HttpHeaders.locationHeader);
        final acceptRanges =
            (res.headers.value(HttpHeaders.acceptRangesHeader) ?? '')
                .toLowerCase();
        final headerLen = int.tryParse(
          res.headers.value(HttpHeaders.contentLengthHeader) ?? '',
        );
        final contentLength =
            res.contentLength > 0 ? res.contentLength : (headerLen ?? -1);
        await res.drain<void>();

        if (_isRedirectStatus(status) &&
            location != null &&
            location.trim().isNotEmpty) {
          currentUri = currentUri.resolve(location.trim());
          continue;
        }
        if (status >= 200 && status < 300) {
          return (
            directUri: currentUri,
            contentLength: contentLength,
            supportsRange: acceptRanges.contains('bytes'),
          );
        }
        // Nếu máy chủ không hỗ trợ HEAD (vd: 405), quay lại chế độ tải 1 luồng tại URL hiện tại.
        return (
          directUri: currentUri,
          contentLength: -1,
          supportsRange: false,
        );
      } catch (_) {
        if (cancelToken?.isCancelled ?? false) {
          throw const ApkDownloadCancelledException();
        }
        rethrow;
      } finally {
        cancelToken?._removeListener(abortClient);
        client.close(force: true);
      }
    }
    return (
      directUri: currentUri,
      contentLength: -1,
      supportsRange: false,
    );
  }

  static bool _isRedirectStatus(int status) {
    return status == HttpStatus.movedPermanently ||
        status == HttpStatus.found ||
        status == HttpStatus.seeOther ||
        status == HttpStatus.temporaryRedirect ||
        status == HttpStatus.permanentRedirect;
  }

  static Future<void> _downloadChunkedMultiStream({
    required Uri directUri,
    required File partFile,
    required int contentLength,
    required int concurrency,
    required int chunkSizeBytes,
    void Function(ApkDownloadProgress progress)? onProgress,
    ApkDownloadCancelToken? cancelToken,
  }) async {
    final chunks = <({int start, int end})>[];
    for (int offset = 0; offset < contentLength; offset += chunkSizeBytes) {
      final end = math.min(offset + chunkSizeBytes - 1, contentLength - 1);
      chunks.add((start: offset, end: end));
    }
    final int totalChunks = chunks.length;
    final int workerCount = math.min(concurrency, totalChunks);

    final raf = await partFile.open(mode: FileMode.write);
    try {
      raf.truncateSync(contentLength);

      int nextChunkIndex = 0;
      int receivedBytes = 0;
      int completedChunks = 0;
      int activeStreams = 0;
      Object? fatalError;
      StackTrace? fatalStack;

      final stopwatch = Stopwatch()..start();
      int lastReportMs = 0;
      int lastSpeedBytes = 0;
      int lastSpeedMs = 0;
      double smoothedSpeed = 0.0;

      void emitProgress({bool force = false}) {
        if (onProgress == null) return;
        final nowMs = stopwatch.elapsedMilliseconds;
        if (!force && nowMs - lastReportMs < 120) return;
        final dtMs = nowMs - lastSpeedMs;
        if (dtMs >= 100) {
          final deltaBytes = math.max(0, receivedBytes - lastSpeedBytes);
          final instantSpeed = deltaBytes * 1000.0 / dtMs;
          smoothedSpeed = smoothedSpeed <= 0
              ? instantSpeed
              : (smoothedSpeed * 0.65 + instantSpeed * 0.35);
          lastSpeedBytes = receivedBytes;
          lastSpeedMs = nowMs;
        } else if (nowMs > 0 && smoothedSpeed <= 0) {
          smoothedSpeed = receivedBytes * 1000.0 / nowMs;
        }
        lastReportMs = nowMs;
        onProgress(
          ApkDownloadProgress(
            receivedBytes: receivedBytes.clamp(0, contentLength).toInt(),
            totalBytes: contentLength,
            speedBytesPerSec: smoothedSpeed,
            activeStreams: activeStreams,
            completedChunks: completedChunks,
            totalChunks: totalChunks,
          ),
        );
      }

      Future<void> runWorker() async {
        while (fatalError == null && !(cancelToken?.isCancelled ?? false)) {
          if (nextChunkIndex >= totalChunks) break;
          final chunk = chunks[nextChunkIndex++];
          final expectedLen = chunk.end - chunk.start + 1;

          activeStreams++;
          try {
            Uint8List? chunkBytes;
            Object? lastErr;
            StackTrace? lastStack;

            for (int attempt = 0; attempt < 3; attempt++) {
              _throwIfCancelled(cancelToken);
              int reportedForAttempt = 0;
              final client = HttpClient()
                ..connectionTimeout = const Duration(seconds: 12);
              void abortClient() => client.close(force: true);
              cancelToken?._addListener(abortClient);
              try {
                final req = await client
                    .getUrl(directUri)
                    .timeout(const Duration(seconds: 12));
                req.followRedirects = true;
                req.persistentConnection = false;
                req.headers.set(HttpHeaders.connectionHeader, 'close');
                req.headers.set(
                  HttpHeaders.rangeHeader,
                  'bytes=${chunk.start}-${chunk.end}',
                );
                req.headers.set(
                  HttpHeaders.userAgentHeader,
                  'ChemNote/$kAppVersion',
                );

                final res =
                    await req.close().timeout(const Duration(seconds: 12));
                if (res.statusCode != HttpStatus.partialContent) {
                  await res.drain<void>();
                  throw HttpException(
                    'Máy chủ không trả về 206 Partial Content (mã ${res.statusCode}).',
                    uri: directUri,
                  );
                }

                final builder = BytesBuilder(copy: false);
                await for (final data
                    in res.timeout(const Duration(seconds: 12))) {
                  _throwIfCancelled(cancelToken);
                  builder.add(data);
                  reportedForAttempt += data.length;
                  receivedBytes += data.length;
                  emitProgress();
                }

                final bytes = builder.takeBytes();
                if (bytes.length != expectedLen) {
                  throw HttpException(
                    'Độ dài phân đoạn không khớp (${bytes.length}/$expectedLen byte).',
                    uri: directUri,
                  );
                }
                chunkBytes = bytes;
                break;
              } catch (e, st) {
                receivedBytes = math.max(0, receivedBytes - reportedForAttempt);
                if (e is ApkDownloadCancelledException ||
                    (cancelToken?.isCancelled ?? false)) {
                  throw const ApkDownloadCancelledException();
                }
                lastErr = e;
                lastStack = st;
                if (attempt < 2) {
                  await Future<void>.delayed(
                    Duration(milliseconds: 250 * (attempt + 1)),
                  );
                }
              } finally {
                cancelToken?._removeListener(abortClient);
                client.close(force: true);
              }
            }

            if (chunkBytes == null) {
              Error.throwWithStackTrace(
                lastErr ?? StateError('Không thể tải phân đoạn APK.'),
                lastStack ?? StackTrace.current,
              );
            }

            _throwIfCancelled(cancelToken);
            raf.setPositionSync(chunk.start);
            raf.writeFromSync(chunkBytes);
            completedChunks++;
            emitProgress(force: true);
          } catch (e, st) {
            fatalError ??= e;
            fatalStack ??= st;
            return;
          } finally {
            activeStreams = math.max(0, activeStreams - 1);
          }
        }
      }

      await Future.wait(
        List<Future<void>>.generate(workerCount, (_) => runWorker()),
      );

      if (cancelToken?.isCancelled ?? false) {
        throw const ApkDownloadCancelledException();
      }
      if (fatalError != null) {
        Error.throwWithStackTrace(
          fatalError!,
          fatalStack ?? StackTrace.current,
        );
      }

      emitProgress(force: true);
    } finally {
      await raf.close();
    }

    if (partFile.lengthSync() != contentLength) {
      throw StateError(
        'Kích thước tệp APK tải về không khớp (${partFile.lengthSync()}/$contentLength byte).',
      );
    }
  }

  static Future<void> _downloadSingleStream({
    required Uri directUri,
    required File partFile,
    required int expectedLength,
    void Function(ApkDownloadProgress progress)? onProgress,
    ApkDownloadCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    void abortClient() => client.close(force: true);
    cancelToken?._addListener(abortClient);
    IOSink? sink;
    try {
      final req = await client
          .getUrl(directUri)
          .timeout(const Duration(seconds: 15));
      req.followRedirects = true;
      req.persistentConnection = false;
      req.headers.set(HttpHeaders.connectionHeader, 'close');
      req.headers.set(HttpHeaders.userAgentHeader, 'ChemNote/$kAppVersion');

      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.drain<void>();
        throw HttpException(
          'Tải APK thất bại với mã HTTP ${res.statusCode}.',
          uri: directUri,
        );
      }

      final headerLen = int.tryParse(
        res.headers.value(HttpHeaders.contentLengthHeader) ?? '',
      );
      final int totalBytes = res.contentLength > 0
          ? res.contentLength
          : (headerLen ?? (expectedLength > 0 ? expectedLength : 0));

      sink = partFile.openWrite(mode: FileMode.write);
      int receivedBytes = 0;
      final stopwatch = Stopwatch()..start();
      int lastReportMs = 0;

      await for (final data in res.timeout(const Duration(seconds: 20))) {
        _throwIfCancelled(cancelToken);
        sink.add(data);
        receivedBytes += data.length;
        final nowMs = stopwatch.elapsedMilliseconds;
        if (onProgress != null && nowMs - lastReportMs >= 120) {
          lastReportMs = nowMs;
          final speed = nowMs > 0 ? receivedBytes * 1000.0 / nowMs : 0.0;
          onProgress(
            ApkDownloadProgress(
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              speedBytesPerSec: speed,
              activeStreams: 1,
              completedChunks: 0,
              totalChunks: 1,
            ),
          );
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (onProgress != null) {
        final elapsedMs = math.max(1, stopwatch.elapsedMilliseconds);
        onProgress(
          ApkDownloadProgress(
            receivedBytes: receivedBytes,
            totalBytes: totalBytes > 0 ? totalBytes : receivedBytes,
            speedBytesPerSec: receivedBytes * 1000.0 / elapsedMs,
            activeStreams: 0,
            completedChunks: 1,
            totalChunks: 1,
          ),
        );
      }
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        throw const ApkDownloadCancelledException();
      }
      rethrow;
    } finally {
      cancelToken?._removeListener(abortClient);
      try {
        await sink?.close();
      } catch (_) {}
      client.close(force: true);
    }
  }

  static Future<bool> _hasValidApkZipHeader(File file) async {
    if (!await file.exists()) return false;
    final raf = await file.open(mode: FileMode.read);
    try {
      if (raf.lengthSync() < 4) return false;
      final header = raf.readSync(4);
      return header.length == 4 &&
          header[0] == 0x50 &&
          header[1] == 0x4B &&
          header[2] == 0x03 &&
          header[3] == 0x04;
    } finally {
      await raf.close();
    }
  }

  /// So sánh phiên bản dạng `major.minor.patch`. Trả về `> 0` nếu `a > b`.
  static int compareSemver(String a, String b) {
    final pa = a
        .split('.')
        .map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
    final pb = b
        .split('.')
        .map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
    final maxLen = pa.length > pb.length ? pa.length : pb.length;
    for (int i = 0; i < maxLen; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  static Future<bool> openDownloadUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
