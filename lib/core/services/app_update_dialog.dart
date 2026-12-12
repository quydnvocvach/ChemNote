import 'dart:async' show unawaited;
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'app_updater_service.dart';
import 'hardware_service.dart';

/// Hiển thị hộp thoại cập nhật ChemNote ngay trong ứng dụng với trình tải
/// đa luồng 6 kết nối (bỏ qua bóp băng thông đơn luồng) và cài đặt APK 1 chạm.
Future<void> showChemNoteUpdateDialog(
  BuildContext context,
  AppUpdateInfo info,
) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ChemNoteUpdateDialog(info: info),
  );
}

enum _UpdateDialogPhase {
  idle,
  downloading,
  downloaded,
  error,
}

class _ChemNoteUpdateDialog extends StatefulWidget {
  final AppUpdateInfo info;

  const _ChemNoteUpdateDialog({required this.info});

  @override
  State<_ChemNoteUpdateDialog> createState() => _ChemNoteUpdateDialogState();
}

class _ChemNoteUpdateDialogState extends State<_ChemNoteUpdateDialog> {
  _UpdateDialogPhase _phase = _UpdateDialogPhase.idle;
  ApkDownloadCancelToken? _cancelToken;
  ApkDownloadProgress? _progress;
  String? _downloadedFilePath;
  String? _installStatus;
  String? _errorMessage;

  bool get _isDownloading => _phase == _UpdateDialogPhase.downloading;

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  static String _formatMb(int bytes) {
    final double mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  static String _formatSpeed(double bytesPerSec) {
    if (!bytesPerSec.isFinite || bytesPerSec <= 0) return '0.0 MB/s';
    final double mbPerSec = bytesPerSec / (1024 * 1024);
    if (mbPerSec >= 0.1) {
      return '${mbPerSec.toStringAsFixed(1)} MB/s';
    }
    final double kbPerSec = bytesPerSec / 1024;
    return '${kbPerSec.toStringAsFixed(0)} KB/s';
  }

  String _resolvedDownloadUrl() {
    final String url = widget.info.downloadUrl.trim();
    return url.isNotEmpty ? url : widget.info.htmlUrl;
  }

  Future<void> _openInBrowser() async {
    await AppUpdaterService.openDownloadUrl(_resolvedDownloadUrl());
  }

  Future<void> _startDownload() async {
    if (_isDownloading) return;
    if (kIsWeb) {
      await _openInBrowser();
      if (mounted) Navigator.of(context).pop();
      return;
    }

    final ApkDownloadCancelToken token = ApkDownloadCancelToken();
    _cancelToken = token;
    setState(() {
      _phase = _UpdateDialogPhase.downloading;
      _progress = null;
      _errorMessage = null;
      _installStatus = null;
    });

    try {
      final Directory tempDir = await getTemporaryDirectory();
      final String rawName = widget.info.assetName.trim();
      final String safeName = rawName.isNotEmpty
          ? rawName.split(RegExp(r'[/\\]')).last
          : 'ChemNote-MatePad-11.5s-release.apk';
      final String destPath =
          '${tempDir.path}${Platform.pathSeparator}updates${Platform.pathSeparator}$safeName';

      final File file = await AppUpdaterService.downloadApkMultiStream(
        downloadUrl: _resolvedDownloadUrl(),
        destinationPath: destPath,
        concurrency: 6,
        chunkSizeBytes: 2 * 1024 * 1024,
        cancelToken: token,
        onProgress: (ApkDownloadProgress progress) {
          if (!mounted || token.isCancelled) return;
          setState(() => _progress = progress);
        },
      );

      if (!mounted || token.isCancelled) return;
      setState(() {
        _downloadedFilePath = file.path;
        _phase = _UpdateDialogPhase.downloaded;
      });
      await _launchInstaller(file.path);
    } on ApkDownloadCancelledException {
      if (!mounted) return;
      setState(() {
        _phase = _UpdateDialogPhase.idle;
        _progress = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdateDialogPhase.error;
        _errorMessage = e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
      });
    }
  }

  void _cancelDownload() {
    _cancelToken?.cancel();
    if (!mounted) return;
    setState(() {
      _phase = _UpdateDialogPhase.idle;
      _progress = null;
    });
  }

  Future<void> _launchInstaller(String filePath) async {
    final String status = await HardwareService.instance.installApk(filePath);
    if (!mounted) return;
    setState(() {
      _installStatus = status;
    });
  }

  String _buildProgressStatusLine(ApkDownloadProgress? p) {
    if (p == null) {
      return 'Đang kết nối máy chủ tải xuống (6 luồng)...';
    }
    final double? fraction = p.fraction;
    final String pct =
        fraction != null ? '${(fraction * 100).round()}%' : '...';
    final String received = (p.receivedBytes / (1024 * 1024)).toStringAsFixed(1);
    final String bytesText = p.totalBytes > 0
        ? '$received / ${_formatMb(p.totalBytes)}'
        : _formatMb(p.receivedBytes);
    final String speed = _formatSpeed(p.speedBytesPerSec);
    final int streams = p.activeStreams > 0 ? p.activeStreams : 1;
    return '$pct • $bytesText • $speed ($streams luồng)';
  }

  Widget _buildSizePill(ThemeData theme) {
    final int? sizeBytes = widget.info.assetSizeBytes;
    if (sizeBytes == null || sizeBytes <= 0) {
      return const SizedBox.shrink();
    }
    final String lowerName = widget.info.assetName.toLowerCase();
    final bool isArm64 =
        lowerName.contains('matepad') || lowerName.contains('arm64');
    final String label = isArm64
        ? '~${_formatMb(sizeBytes)} • Bản cài đặt chuẩn MatePad (tải nhanh 6 luồng)'
        : '~${_formatMb(sizeBytes)}';

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: theme.colorScheme.primary.withValues(alpha: 0.30),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.bolt_rounded,
              size: 14,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReleaseNotesBox(ThemeData theme) {
    final String notes = widget.info.releaseNotes.trim().isNotEmpty
        ? widget.info.releaseNotes.trim()
        : 'Phiên bản mới đã sẵn sàng trên GitHub Releases. Nhấn tải nhanh để cài đặt APK mới nhất cho MatePad 11.5"S.';

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 210),
      child: SingleChildScrollView(
        child: Text(
          notes,
          style: theme.textTheme.bodyMedium?.copyWith(height: 1.42),
        ),
      ),
    );
  }

  Widget _buildDownloadingBody(ThemeData theme) {
    final ApkDownloadProgress? p = _progress;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSizePill(theme),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: p?.fraction,
            minHeight: 8,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          _buildProgressStatusLine(p),
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: theme.colorScheme.onSurface,
          ),
        ),
        if (p != null && p.totalChunks > 1) ...[
          const SizedBox(height: 4),
          Text(
            'Đã hoàn tất ${p.completedChunks}/${p.totalChunks} phân đoạn dữ liệu',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDownloadedBody(ThemeData theme) {
    final String status = _installStatus ?? 'launched';
    final bool needsPermission = status == 'needs_permission';
    final bool launched = status == 'launched';

    final IconData icon;
    final Color iconColor;
    final String message;

    if (needsPermission) {
      icon = Icons.security_update_warning_rounded;
      iconColor = Colors.amber.shade700;
      message =
          "Vui lòng bật 'Cho phép từ nguồn này' cho ChemNote trong Cài đặt vừa mở, sau đó bấm 'Cài đặt ngay' bên dưới (file APK đã tải sẵn, không cần tải lại).";
    } else if (launched) {
      icon = Icons.check_circle_rounded;
      iconColor = Colors.green.shade600;
      message = 'Đã tải xong! Trình cài đặt đang mở...';
    } else if (status == 'unsupported') {
      icon = Icons.info_outline_rounded;
      iconColor = theme.colorScheme.primary;
      message =
          'Thiết bị hiện tại không hỗ trợ tự động gọi trình cài đặt APK. Bạn có thể mở trình duyệt để tải và cài đặt thủ công.';
    } else {
      icon = Icons.error_outline_rounded;
      iconColor = theme.colorScheme.error;
      message = status.startsWith('error:')
          ? 'Không thể mở trình cài đặt APK (${status.substring(6).trim()}). Bạn có thể thử lại hoặc mở trình duyệt.'
          : 'Không tìm thấy tệp APK vừa tải. Vui lòng thử tải lại hoặc mở trình duyệt.';
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: iconColor.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: iconColor.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: iconColor, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBody(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.colorScheme.error.withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.error_outline_rounded,
            color: theme.colorScheme.error,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _errorMessage ?? 'Không thể tải tệp cập nhật APK. Vui lòng thử lại.',
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildActions() {
    switch (_phase) {
      case _UpdateDialogPhase.idle:
        return <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Để sau'),
          ),
          TextButton(
            onPressed: () {
              unawaited(_openInBrowser());
            },
            child: const Text('Mở trình duyệt'),
          ),
          FilledButton.icon(
            onPressed: () => unawaited(_startDownload()),
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Tải nhanh & Cài đặt'),
          ),
        ];

      case _UpdateDialogPhase.downloading:
        return <Widget>[
          TextButton.icon(
            onPressed: _cancelDownload,
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Hủy tải'),
          ),
        ];

      case _UpdateDialogPhase.downloaded:
        final String status = _installStatus ?? 'launched';
        final bool canReinstall =
            (status == 'launched' || status == 'needs_permission') &&
                _downloadedFilePath != null;
        return <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Đóng'),
          ),
          if (!canReinstall)
            TextButton(
              onPressed: () => unawaited(_openInBrowser()),
              child: const Text('Mở trình duyệt'),
            ),
          if (canReinstall)
            FilledButton.icon(
              onPressed: () => unawaited(_launchInstaller(_downloadedFilePath!)),
              icon: const Icon(Icons.install_mobile_rounded, size: 18),
              label: const Text('Cài đặt ngay'),
            ),
        ];

      case _UpdateDialogPhase.error:
        return <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Đóng'),
          ),
          TextButton(
            onPressed: () => unawaited(_openInBrowser()),
            child: const Text('Mở trình duyệt'),
          ),
          FilledButton.icon(
            onPressed: () => unawaited(_startDownload()),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Thử lại'),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return PopScope(
      canPop: !_isDownloading,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.system_update_rounded,
              color: theme.colorScheme.primary,
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Cập nhật ChemNote v${widget.info.latestVersion}',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: switch (_phase) {
            _UpdateDialogPhase.idle => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildSizePill(theme),
                  _buildReleaseNotesBox(theme),
                ],
              ),
            _UpdateDialogPhase.downloading => _buildDownloadingBody(theme),
            _UpdateDialogPhase.downloaded => _buildDownloadedBody(theme),
            _UpdateDialogPhase.error => _buildErrorBody(theme),
          },
        ),
        actions: _buildActions(),
      ),
    );
  }
}
