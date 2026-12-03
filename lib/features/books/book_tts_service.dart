import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/services/hardware_service.dart';

/// Điều phối giọng đọc sách gốc (Android TextToSpeech) cho Book Reader.
class BookTtsService {
  BookTtsService._internal();

  static final BookTtsService instance = BookTtsService._internal();

  final ValueNotifier<bool> isSpeakingNotifier = ValueNotifier<bool>(false);

  String _currentLanguageCode = 'en-US';
  double _currentRate = 1.0;
  Timer? _statusPollTimer;
  int _speakStartedAtMs = 0;

  String get currentLanguageCode => _currentLanguageCode;
  double get currentRate => _currentRate;

  void setLanguage(String code) {
    final trimmed = code.trim();
    if (trimmed.isEmpty) return;
    _currentLanguageCode = trimmed;
  }

  void setRate(double rate) {
    _currentRate = rate.clamp(0.5, 2.0).toDouble();
  }

  Future<bool> speak(
    String text, {
    String? languageCode,
    double? rate,
  }) async {
    final cleaned = text.trim();
    if (cleaned.isEmpty) {
      await stop();
      return false;
    }
    if (languageCode != null && languageCode.trim().isNotEmpty) {
      _currentLanguageCode = languageCode.trim();
    }
    if (rate != null) {
      _currentRate = rate.clamp(0.5, 2.0).toDouble();
    }

    _statusPollTimer?.cancel();
    _statusPollTimer = null;

    final started = await HardwareService.instance.speakText(
      text: cleaned,
      languageCode: _currentLanguageCode,
      rate: _currentRate,
    );

    isSpeakingNotifier.value = started;
    if (started) {
      _speakStartedAtMs = DateTime.now().millisecondsSinceEpoch;
      _statusPollTimer = Timer.periodic(
        const Duration(milliseconds: 650),
        (_) => _pollSpeakingStatus(),
      );
    }
    return started;
  }

  Future<void> _pollSpeakingStatus() async {
    if (!isSpeakingNotifier.value) {
      _statusPollTimer?.cancel();
      _statusPollTimer = null;
      return;
    }
    // Cho động cơ Android TTS thời gian khởi tạo/bắt đầu đọc trước khi kiểm tra trạng thái dừng.
    final elapsedMs = DateTime.now().millisecondsSinceEpoch - _speakStartedAtMs;
    if (elapsedMs < 1100) return;
    final stillSpeaking = await HardwareService.instance.isSpeaking();
    if (!stillSpeaking && isSpeakingNotifier.value) {
      isSpeakingNotifier.value = false;
      _statusPollTimer?.cancel();
      _statusPollTimer = null;
    }
  }

  Future<void> stop() async {
    _statusPollTimer?.cancel();
    _statusPollTimer = null;
    isSpeakingNotifier.value = false;
    await HardwareService.instance.stopSpeaking();
  }
}
