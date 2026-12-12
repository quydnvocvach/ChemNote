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
  PaintingBinding.instance.imageCache.maximumSize = 120;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 80 << 20;

  final appState = AppState();
  final syncManager = SyncManager(appState: appState);

  runApp(
    ChemNoteApp(
      appState: appState,
      syncManager: syncManager,
    ),
  );

  unawaited(_bootstrapApp(appState, syncManager));
}

Future<void> _bootstrapApp(AppState appState, SyncManager syncManager) async {
  try {
    await appState.loadAll();
  } catch (e) {
    debugPrint('ChemNote appState.loadAll error: $e');
  }
  try {
    await syncManager.initialize();
  } catch (e) {
    debugPrint('ChemNote syncManager.initialize error: $e');
  }
}
