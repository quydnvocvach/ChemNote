import 'package:flutter/services.dart';

import '../../core/services/hardware_service.dart';

/// Điều phối hiệu ứng âm thanh lật trang giấy tự nhiên kèm phản hồi rung nhẹ
/// và chống kích hoạt trùng trong 95ms cho trình đọc sách ChemNote.
class BookFlipSoundService {
  BookFlipSoundService._internal();

  static final BookFlipSoundService instance = BookFlipSoundService._internal();

  static const int _debounceMs = 95;
  int _lastFlipMs = 0;

  Future<void> preload() async {
    await HardwareService.instance.preloadPageFlipSounds();
  }

  Future<void> playFlip({
    required bool enabled,
    double volume = 0.85,
    bool forward = true,
    double intensity = 1.0,
    int styleIndex = 0,
    bool haptic = true,
  }) async {
    if (!enabled && !haptic) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_lastFlipMs > 0 && (nowMs - _lastFlipMs) < _debounceMs) {
      return;
    }
    _lastFlipMs = nowMs;

    final clampedVolume = volume.clamp(0.0, 1.0).toDouble();
    final clampedIntensity = intensity.clamp(0.35, 1.5).toDouble();

    final futures = <Future<void>>[];
    if (enabled && clampedVolume > 0.001) {
      futures.add(
        HardwareService.instance.playPageFlipSound(
          forward: forward,
          volume: clampedVolume,
          intensity: clampedIntensity,
          styleIndex: styleIndex,
        ),
      );
    }
    if (haptic) {
      futures.add(_triggerSelectionHaptic());
    }
    if (futures.isNotEmpty) {
      await Future.wait(futures);
    }
  }

  Future<void> _triggerSelectionHaptic() async {
    try {
      await HapticFeedback.selectionClick();
    } catch (_) {
      // Bỏ qua an toàn trên nền tảng không hỗ trợ phản hồi rung.
    }
  }
}
