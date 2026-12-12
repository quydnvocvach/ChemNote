import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'core/providers/app_state.dart';
import 'features/sync/sync_manager.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('ChemNote uncaught async error: $error');
    return true;
  };
  await SystemChrome.setEnabledSystemUIMode(
    SystemUiMode.manual,
    overlays: const [SystemUiOverlay.bottom],
  );
  PaintingBinding.instance.imageCache.maximumSize = 160;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 100 << 20;

  final appState = AppState();
  try {
    await appState.loadAll().timeout(const Duration(seconds: 8));
  } catch (e) {
    debugPrint('ChemNote appState.loadAll error: $e');
  }

  final syncManager = SyncManager(appState: appState);

  runApp(
    ChemNoteApp(
      appState: appState,
      syncManager: syncManager,
    ),
  );

  unawaited(_initSyncSafely(syncManager));
}

Future<void> _initSyncSafely(SyncManager syncManager) async {
  try {
    await syncManager.initialize();
  } catch (e) {
    debugPrint('ChemNote syncManager.initialize error: $e');
  }
}
