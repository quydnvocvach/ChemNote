import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/drawing_elements.dart';
import '../../core/models/note_page.dart';
import '../../core/models/notebook.dart';
import '../../core/providers/app_state.dart';
import '../../core/services/app_update_dialog.dart';
import '../../core/services/app_updater_service.dart';
import '../../core/services/hardware_service.dart';
import '../books/book_flip_sound_service.dart';
import '../books/book_models.dart';
import '../books/book_page_flip_view.dart';
import '../books/book_reader_sheets.dart';
import '../books/book_tts_service.dart';
import '../books/ebook_import_service.dart';
import '../chemistry/chemistry_hub_sheet.dart';
import '../chemistry/widgets/stencil_picker_sheet.dart';
import '../calculator/casio_880_overlay.dart';
import '../library/search_screen.dart';
import '../pdf/page_image_export_service.dart';
import '../pdf/pdf_export_service.dart';
import '../pdf/pdf_import_progress_overlay.dart';
import '../pdf/pdf_import_service.dart';
import '../sync/sync_manager.dart';
import 'canvas_painter.dart';
import 'editor_toolbar.dart';
import 'image_crop_dialog.dart';
import 'image_transform_utils.dart';
import 'lasso_controller.dart';
import 'paper_templates.dart';
import 'pro_tools_overlay.dart';
import 'smart_scroll_helper.dart';
import 'stroke_engine.dart';
import 'widgets/page_grid_thumbnail.dart';

/// Huawei Notes × GoodNotes 6 Pro Note Editor optimized for
/// Huawei MatePad 11.5"S (144Hz PaperMatte) + M-Pencil 3 (NearLink).
class NoteEditorScreen extends StatefulWidget {
  final String notebookId;
  final int? initialPageIndex;
  final bool bookMode;

  const NoteEditorScreen({
    super.key,
    required this.notebookId,
    this.initialPageIndex,
    this.bookMode = false,
  });

  @override
  State<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

class _NoteEditorScreenState extends State<NoteEditorScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final Uuid _uuid = const Uuid();
  final TransformationController _transformController = TransformationController();
  final TransformationController _whiteboardTransformController =
      TransformationController();
  final ScrollController _verticalScrollController = ScrollController();
  bool _whiteboardCenteredOnce = false;
  final ValueNotifier<double> _whiteboardZoomNotifier = ValueNotifier(1.0);
  final ValueNotifier<({String id, double x, double y, double w, double h})?>
      _imageDragNotifier = ValueNotifier(null);
  ({
    Offset startGlobal,
    double startX,
    double startY,
    double startW,
    double startH,
    double canvasScale,
  })? _cornerResizeStart;
  ({
    Offset startGlobal,
    double left,
    double top,
    double right,
    double bottom,
    double canvasScale,
  })? _cropDragStart;
  ({
    Offset startGlobal,
    double startX,
    double startY,
    double startW,
    double startH,
    double canvasScale,
  })? _imageMoveOrEdgeStart;
  final ValueNotifier<({String id, double x, double y, double w, double h})?>
      _stickyDragNotifier = ValueNotifier(null);
  final ValueNotifier<Stroke?> _activeStickyStrokeNotifier = ValueNotifier(null);
  String? _activeStickyStrokeNoteId;
  final ValueNotifier<Offset> _lassoDragOffsetNotifier = ValueNotifier(Offset.zero);
  final Map<String, ValueNotifier<({String pageId, List<Stroke> strokes})?>>
      _pageErasingNotifiers = {};
  final Map<String, ValueNotifier<int>> _pageMediaNotifiers = {};
  final Map<String, ValueNotifier<int>> _pagePdfMediaNotifiers = {};
  final Map<String, ValueNotifier<int>> _pageStrokeVersionNotifiers = {};
  final Map<String, ValueNotifier<int>> _pageLiveLayerTicks = {};
  String? _lastTickedLivePageId;
  String? _workingErasePageId;
  List<Stroke>? _workingEraseStrokes;
  Offset? _lastEraserPoint;

  ValueNotifier<({String pageId, List<Stroke> strokes})?>
      _erasingNotifierForPage(String pageId) {
    return _pageErasingNotifiers.putIfAbsent(
      pageId,
      () => ValueNotifier<({String pageId, List<Stroke> strokes})?>(null),
    );
  }

  ValueNotifier<int> _mediaNotifierForPage(String pageId) {
    return _pageMediaNotifiers.putIfAbsent(
      pageId,
      () => ValueNotifier<int>(0),
    );
  }

  ValueNotifier<int> _pdfMediaNotifierForPage(String pageId) {
    return _pagePdfMediaNotifiers.putIfAbsent(
      pageId,
      () => ValueNotifier<int>(0),
    );
  }

  ValueNotifier<int> _strokeVersionNotifierForPage(String pageId) {
    return _pageStrokeVersionNotifiers.putIfAbsent(
      pageId,
      () => ValueNotifier<int>(0),
    );
  }

  ValueNotifier<int> _liveLayerTickForPage(String pageId) {
    return _pageLiveLayerTicks.putIfAbsent(
      pageId,
      () => ValueNotifier<int>(0),
    );
  }

  void _tickLiveLayer(String? pageId) {
    if (pageId == null) return;
    final n = _pageLiveLayerTicks[pageId];
    if (n != null) {
      n.value = n.value + 1;
    }
  }

  void _onLiveOverlayChanged() {
    final String? pageId =
        _activeDrawingPageIdNotifier.value ?? _lastTickedLivePageId;
    _tickLiveLayer(pageId);
  }

  void _onActiveDrawingPageChanged() {
    final String? next = _activeDrawingPageIdNotifier.value;
    if (_lastTickedLivePageId != null && _lastTickedLivePageId != next) {
      _tickLiveLayer(_lastTickedLivePageId);
    }
    _lastTickedLivePageId = next;
    _tickLiveLayer(next);
  }

  void _clearWorkingEraseNotifier() {
    final pid = _workingErasePageId;
    if (pid != null) {
      _pageErasingNotifiers[pid]?.value = null;
    }
    _workingErasePageId = null;
  }
  final ValueNotifier<({String id, double left, double top, double right, double bottom})?>
      _cropDraftNotifier = ValueNotifier(null);
  String? _croppingImageId;
  bool _shapeSnappedLive = false;
  final ValueNotifier<double> _pullAddProgressNotifier = ValueNotifier(0.0);
  final GlobalKey _viewportStackKey = GlobalKey();
  final Map<String, TextEditingController> _stickyControllers = {};
  late PageController _horizontalPageController;
  final LassoController _lassoController = LassoController();
  final PalmRejectionFilter _palmFilter = PalmRejectionFilter(stylusOnlyMode: false);
  final LaserPointerController _laserController = LaserPointerController();
  final ImagePicker _imagePicker = ImagePicker();
  final PdfImportService _pdfImportService = PdfImportService();
  final PdfExportService _pdfExportService = PdfExportService();
  final PageImageExportService _pageImageExportService =
      PageImageExportService();

  // 144Hz zero-rebuild ValueNotifiers for ActiveStrokePainter (hover ring removed)
  final ValueNotifier<Stroke?> _activeStrokeNotifier = ValueNotifier(null);
  final ValueNotifier<Offset?> _eraserCursorNotifier = ValueNotifier(null);
  final ValueNotifier<List<Offset>> _lassoPathNotifier = ValueNotifier(const []);
  final ValueNotifier<Rect?> _tapeDraftNotifier = ValueNotifier(null);
  Size _editorViewportSize = const Size(900, 650);
  bool _verticalCenteredOnce = false;

  // Active notebook & page state
  late final AppState _appStateRef;
  late String _activeNotebookId;
  int _currentPageIndex = 0;
  final ValueNotifier<int> _currentPageIndexNotifier = ValueNotifier<int>(0);
  final ValueNotifier<double?> _favoritesDockTopFractionNotifier =
      ValueNotifier<double?>(null);
  final ValueNotifier<int> _renderedWindowCenterNotifier = ValueNotifier<int>(0);
  bool _isScrubbingPages = false;
  final ValueNotifier<bool> _pageScrollbarExpandedNotifier =
      ValueNotifier<bool>(true);
  Timer? _pageScrollbarCollapseTimer;
  Timer? _scrubPrefetchTimer;
  BookTextContent? _bookTextContent;
  String? _loadedBookContentId;
  bool _isLoadingBookContent = false;
  bool _isReformattingEbook = false;
  Timer? _viewportSaveDebounceTimer;
  bool _useExplicitInitialPage = false;
  bool _viewportDirty = false;
  int? _activeDrawingPointerId;
  final ValueNotifier<String?> _activeDrawingPageIdNotifier =
      ValueNotifier<String?>(null);
  final List<StrokePoint> _liveStrokePoints = <StrokePoint>[];
  String? _cachedLayoutNotebookId;
  List<NotePage>? _cachedLayoutPagesRef;
  int _cachedLayoutPageCount = -1;
  List<double> _cachedPageTops = const [];
  double _cachedTotalHeight = 0.0;
  double _cachedMaxPageWidth = 0.0;
  int _repaintVersion = 0;
  final Map<String, int> _pageRepaintVersions = {};
  final Map<String, int> _pageBaseRepaintVersions = {};
  final ValueNotifier<double> _refreshRateHzNotifier =
      ValueNotifier<double>(60.0);
  bool _initialTransitionSettled = false;
  Timer? _transitionSettleTimer;
  Animation<double>? _observedRouteAnimation;
  bool _lastLassoHasSelection = false;
  Rect? _lastLassoBounds;

  void _bumpPageRepaint(String pageId, {bool bumpBaseLayer = true}) {
    _pageRepaintVersions[pageId] = (_pageRepaintVersions[pageId] ?? 0) + 1;
    if (bumpBaseLayer) {
      _pageBaseRepaintVersions[pageId] =
          (_pageBaseRepaintVersions[pageId] ?? 0) + 1;
    }
  }

  // Huawei Notes smart vertical axis-lock + ballistic fling state
  final SmartScrollTracker _smartScrollTracker = SmartScrollTracker();
  Ticker? _scrollFlingTicker;
  Duration _lastFlingElapsed = Duration.zero;
  bool _flingFirstTick = false;
  double _flingVx = 0.0;
  double _flingVy = 0.0;

  // Pull-to-add-page state
  double _pullOverscroll = 0.0;
  bool _isAddingPullPage = false;

  // Tool & ink configuration
  EditorTool _activeTool = EditorTool.fountainPen;
  EditorTool _lastPenTool = EditorTool.fountainPen;
  EraserMode _eraserMode = EraserMode.stroke;
  double _eraserRadius = 18.0;
  Color _penColor = EditorColors.penSwatches[2];
  Color _highlighterColor = EditorColors.highlighterSwatches.first;
  double _penWidth = 2.6;
  double _highlighterWidth = 18.0;
  double _penOpacity = 1.0;
  double _highlighterOpacity = 0.45;
  double _pressureSensitivity = 0.75;
  bool _eyedropperActive = false;
  bool _isDrawingPointerDown = false;
  bool _isStylusDown = false;
  bool _isStylusHovering = false;
  bool _isStylusInCooldown = false;
  Timer? _stylusHoverTimer;
  Timer? _stylusCooldownTimer;
  DateTime? _lastStylusHoverAt;
  DateTime? _lastStylusCooldownAt;
  final ValueNotifier<int> _viewportGateNotifier = ValueNotifier<int>(0);
  int _lastViewportGateSignature = -1;
  Matrix4? _lockedMatrixDuringStylus;
  Matrix4? _lockedWhiteboardMatrixDuringStylus;
  bool _stylusPanMode = false;
  bool _isOverlayDragging = false;
  Matrix4? _lockedMatrixDuringOverlayDrag;
  Matrix4? _lockedWhiteboardMatrixDuringOverlayDrag;
  final Set<int> _activeTouchPointers = {};
  final Set<int> _overlayTouchPointers = {};
  final Set<int> _overlayOwnedPointers = {};
  final Set<int> _palmRejectedPointers = {};
  final Map<int, Offset> _activeTouchPositions = {};
  final Map<int, int> _touchPointerLastSeenMs = {};
  final Map<int, int> _overlayPointerLastSeenMs = {};
  double? _twoFingerInitialSpan;
  Matrix4? _matrixBeforeTouchGesture;
  Matrix4? _whiteboardMatrixBeforeTouchGesture;
  DateTime? _touchGestureStartedAt;
  DateTime? _touchGestureEndedAt;
  DateTime? _lastStylusStrokeEndedAt;
  bool _tapContaminatedByPalm = false;
  bool _gestureUsedMultiTouch = false;
  bool? _lastNativePalmShieldEnabled;
  bool? _lastNativePalmShieldStylusPan;
  int _lastStylusTouchSeenMs = 0;
  int _lastHoverBusyPingMs = 0;
  int _lastScrollBusyPingMs = 0;
  static const int _viewportStylusHoverTimeoutMs = 90;
  static const int _viewportStylusCooldownMs = 65;

  // Huawei Notes-style floating bottom-center Zoom-Lock Pill state
  bool _isZoomLocked = false;
  double? _lockedZoomScale;
  double _lastObservedZoomScale = 1.0;
  final ValueNotifier<double> _zoomScaleNotifier = ValueNotifier<double>(1.0);
  final ValueNotifier<bool> _zoomLockPillVisibleNotifier =
      ValueNotifier<bool>(false);
  Timer? _zoomLockHideTimer;

  // Lasso long-press action bar state
  Timer? _lassoLongPressTimer;
  Offset? _lassoLongPressGlobalPos;
  int? _lassoLongPressPointer;
  bool _lassoLongPressMenuVisible = false;
  Offset? _lassoLongPressPagePos;
  String? _lassoLongPressPageId;
  Offset? _lassoLongPressViewportPos;

  // Image copy clipboard & long-press Paste pill state
  ImageElement? _copiedImageClipboard;
  Timer? _imageLongPressTimer;
  Offset? _imageLongPressGlobalPos;
  int? _imageLongPressPointer;
  bool _imagePasteMenuVisible = false;
  Offset? _imagePastePagePos;
  String? _imagePastePageId;
  Offset? _imagePasteViewportPos;

  // Smoothing & M-Pencil 3 curve
  bool _autoNeatenEnabled = true;
  double _smoothingStrength = 0.55;
  double get _pressureGamma => (1.5 - _pressureSensitivity * 0.9).clamp(0.5, 1.5);
  Timer? _shapeHoldTimer;
  Offset? _lastHoldCheckPos;

  // Pro tools state
  bool _zoomWindowEnabled = false;
  Rect _zoomFocusRect = const Rect.fromLTWH(80, 140, 260, 110);
  bool _rulerVisible = false;
  final RulerState _rulerState = RulerState();
  bool _calculatorVisible = false;

  // Gesture tracking (top-level 2-finger Undo / 3-finger Redo)
  final Map<int, Offset> _pointerDownPositions = {};
  DateTime? _multiFingerDownTime;
  int _maxSimultaneousPointers = 0;
  bool _multiFingerMovedTooMuch = false;
  final Map<int, Offset> _tapTouchStarts = {};
  DateTime? _tapTouchStartTime;
  int _tapMaxTouchCount = 0;
  bool _tapMovedTooFar = false;
  bool _isDraggingLassoSelection = false;
  Offset? _lastLassoDragPos;
  Offset? _tapeDragStart;
  bool _eraserChangedPage = false;
  NotePage? _pageBeforeGesture;

  // Unified Undo / Redo per notebook (covers canvas edits, images, AND page add/delete/paste/duplicate/reorder)
  final Map<String, List<_EditorUndoEntry>> _notebookUndoStacks = {};
  final Map<String, List<_EditorUndoEntry>> _notebookRedoStacks = {};
  static const int _maxHistory = 40;

  // Interactive overlay selection (Text, Image, Stencil)
  String? _selectedTextId;
  String? _editingTextId;
  String? _selectedImageId;
  String? _selectedStencilId;
  TextEditingController? _activeTextController;
  FocusNode? _activeTextFocusNode;

  // Cached decoded PDF background & full-res ImageElement images
  final Map<String, ui.Image> _pdfImageCache = {};
  final Set<String> _loadingPdfPaths = {};
  final Map<String, ui.Image> _elementImageCache = {};
  final Set<String> _loadingElementImagePaths = {};
  List<DeviceRecentImage> _cachedDeviceRecentImages = const [];
  bool _isBusyPdf = false;

  // Audio Note Recording & Synced Stroke Replay state
  bool _isRecordingAudio = false;
  String? _activeRecordingId;
  String? _activeRecordingPath;
  int _recordingStartMs = 0;
  final ValueNotifier<int> _recordingElapsedMsNotifier = ValueNotifier<int>(0);
  Timer? _recordingElapsedTimer;
  String? _selectedAudioId;
  bool _isAudioBarVisible = false;
  String? _playingAudioId;
  bool _isAudioPlaying = false;
  final ValueNotifier<int> _audioPositionMsNotifier = ValueNotifier<int>(0);
  double _audioSpeed = 1.0;
  Timer? _audioPollTimer;

  void _syncStylusDrawingState() {
    _appStateRef.setStylusDrawingActive(_isStylusDown || _isDrawingPointerDown);
  }

  void _syncNativePalmShieldIfChanged(AppState appState) {
    final bool wantEnabled =
        appState.palmRejectionEnabled && !appState.readOnlyMode;
    if (_lastNativePalmShieldEnabled == wantEnabled &&
        _lastNativePalmShieldStylusPan == _stylusPanMode) {
      return;
    }
    _lastNativePalmShieldEnabled = wantEnabled;
    _lastNativePalmShieldStylusPan = _stylusPanMode;
    unawaited(
      HardwareService.instance.setEditorPalmShield(
        enabled: wantEnabled,
        stylusPanMode: _stylusPanMode,
      ),
    );
  }

  bool get _stylusBlocksViewport =>
      !_stylusPanMode &&
      (_isStylusDown || _isStylusHovering || _isStylusInCooldown);

  bool _computeAllowZoomPan(AppState appState) {
    return !_isOverlayDragging &&
        _overlayTouchPointers.isEmpty &&
        (_stylusPanMode ||
            (!_stylusBlocksViewport &&
                (_activeTouchPointers.length >= 2 ||
                    appState.readOnlyMode ||
                    (appState.palmRejectionEnabled &&
                        !_isDrawingPointerDown) ||
                    (!_isDrawingPointerDown &&
                        _activeTool == EditorTool.panZoom))));
  }

  bool _isBookMode(Notebook? notebook) =>
      widget.bookMode || (notebook?.isBook ?? false);

  bool _useVerticalScroll(AppState appState, Notebook? notebook) {
    if (_isBookMode(notebook)) {
      return appState.bookViewMode == BookViewMode.scroll;
    }
    return appState.verticalContinuousScroll;
  }

  bool _isAllowedBookTool(EditorTool tool) {
    return tool.isPenFamily ||
        tool == EditorTool.highlighter ||
        tool == EditorTool.lasso ||
        tool == EditorTool.laserPointer ||
        tool == EditorTool.textBox ||
        tool == EditorTool.panZoom;
  }

  int _computeViewportGateSignature() {
    int sig = 0;
    final Notebook? nb = _appStateRef.getNotebookById(_activeNotebookId);
    final bool isBookFlip =
        _isBookMode(nb) && _appStateRef.bookViewMode == BookViewMode.flip;
    final bool smartVerticalPan = _useVerticalScroll(_appStateRef, nb) &&
        !_appStateRef.freePaperMovement &&
        !_isBookMode(nb);
    final bool twoFingerPinch =
        _activeTouchPointers.length >= 2 || _gestureUsedMultiTouch;
    final bool stylusFlipMatters =
        !smartVerticalPan || twoFingerPinch || _stylusPanMode;
    if (stylusFlipMatters) {
      if (_stylusBlocksViewport) sig |= 1 << 0;
      if (_computeAllowZoomPan(_appStateRef)) sig |= 1 << 1;
    }
    if (_activeTouchPointers.length >= 2) sig |= 1 << 2;
    if (_gestureUsedMultiTouch) sig |= 1 << 3;
    if (_isZoomLocked) sig |= 1 << 4;
    if (_isOverlayDragging) sig |= 1 << 5;
    if (_overlayTouchPointers.isNotEmpty) sig |= 1 << 6;
    if (_appStateRef.freePaperMovement) sig |= 1 << 7;
    if (_useVerticalScroll(_appStateRef, nb)) sig |= 1 << 8;
    if (isBookFlip || (!smartVerticalPan && !_stylusBlocksViewport)) {
      if (_isStylusDown) sig |= 1 << 9;
      if (_isDrawingPointerDown) sig |= 1 << 10;
    }
    if (_stylusPanMode) sig |= 1 << 11;
    if (isBookFlip) {
      sig |= 1 << 12;
    }
    return sig;
  }

  void _bumpViewportGate() {
    final int sig = _computeViewportGateSignature();
    if (sig == _lastViewportGateSignature) return;
    _lastViewportGateSignature = sig;
    _viewportGateNotifier.value = _viewportGateNotifier.value + 1;
  }

  void _setOverlayDragging(bool value) {
    if (_isOverlayDragging == value) return;
    _isOverlayDragging = value;
    if (value) {
      _lockedMatrixDuringOverlayDrag = _transformController.value.clone();
      _lockedWhiteboardMatrixDuringOverlayDrag =
          _whiteboardTransformController.value.clone();
    } else if (_overlayTouchPointers.isEmpty) {
      _lockedMatrixDuringOverlayDrag = null;
      _lockedWhiteboardMatrixDuringOverlayDrag = null;
    }
    if (mounted) {
      _bumpViewportGate();
    }
  }

  void _acquireOverlayPointer(int pointer) {
    final bool wasEmpty = _overlayTouchPointers.isEmpty;
    _overlayTouchPointers.add(pointer);
    _overlayPointerLastSeenMs[pointer] = DateTime.now().millisecondsSinceEpoch;
    if (wasEmpty && !_isOverlayDragging) {
      _lockedMatrixDuringOverlayDrag = _transformController.value.clone();
      _lockedWhiteboardMatrixDuringOverlayDrag =
          _whiteboardTransformController.value.clone();
    }
    if (wasEmpty && mounted) {
      _bumpViewportGate();
    }
  }

  void _releaseOverlayPointer(int pointer) {
    final bool removed = _overlayTouchPointers.remove(pointer);
    _overlayPointerLastSeenMs.remove(pointer);
    if (removed && _overlayTouchPointers.isEmpty) {
      if (!_isOverlayDragging) {
        _lockedMatrixDuringOverlayDrag = null;
        _lockedWhiteboardMatrixDuringOverlayDrag = null;
      }
      if (mounted) {
        _bumpViewportGate();
      }
    }
  }

  void _clearOverlayPointerLocks() {
    final bool hadAny = _overlayTouchPointers.isNotEmpty ||
        _overlayOwnedPointers.isNotEmpty ||
        _isOverlayDragging;
    _overlayTouchPointers.clear();
    _overlayOwnedPointers.clear();
    _overlayPointerLastSeenMs.clear();
    _isOverlayDragging = false;
    _lockedMatrixDuringOverlayDrag = null;
    _lockedWhiteboardMatrixDuringOverlayDrag = null;
    if (hadAny && mounted) {
      _bumpViewportGate();
    }
  }

  void _clearTransientPointerState() {
    _stopScrollFling();
    _resetPanTracking();
    _stylusHoverTimer?.cancel();
    _stylusCooldownTimer?.cancel();
    _activeTouchPointers.clear();
    _activeTouchPositions.clear();
    _touchPointerLastSeenMs.clear();
    _palmRejectedPointers.clear();
    _pointerDownPositions.clear();
    _tapTouchStarts.clear();
    _tapTouchStartTime = null;
    _tapMaxTouchCount = 0;
    _tapMovedTooFar = false;
    _twoFingerInitialSpan = null;
    _gestureUsedMultiTouch = false;
    _matrixBeforeTouchGesture = null;
    _whiteboardMatrixBeforeTouchGesture = null;
    _touchGestureStartedAt = null;
    _touchGestureEndedAt = null;
    _activeDrawingPointerId = null;
    _maxSimultaneousPointers = 0;
    _multiFingerMovedTooMuch = false;
    _tapContaminatedByPalm = false;
    _isStylusDown = false;
    _isStylusHovering = false;
    _isStylusInCooldown = false;
    _lockedMatrixDuringStylus = null;
    _lockedWhiteboardMatrixDuringStylus = null;
    _clearOverlayPointerLocks();
    _cancelActiveGesture();
    _syncStylusDrawingState();
    if (mounted) {
      _bumpViewportGate();
    }
  }

  void _reconcileStalePointers({int? incomingPointer}) {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    bool gateDirty = false;

    final staleTouch = StalePointerReconciler.findStalePointers(
      _touchPointerLastSeenMs,
      nowMs,
      maxIdleMs: 1800,
      excludePointer: incomingPointer,
    );
    if (staleTouch.isNotEmpty) {
      for (final p in staleTouch) {
        _touchPointerLastSeenMs.remove(p);
        _activeTouchPointers.remove(p);
        _activeTouchPositions.remove(p);
        _palmRejectedPointers.remove(p);
        _pointerDownPositions.remove(p);
        _tapTouchStarts.remove(p);
      }
      if (_activeTouchPointers.length < 2) {
        _twoFingerInitialSpan = null;
      }
      if (_activeTouchPointers.isEmpty) {
        _gestureUsedMultiTouch = false;
        if (_tapTouchStarts.isEmpty) {
          _tapTouchStartTime = null;
          _tapMaxTouchCount = 0;
          _tapMovedTooFar = false;
        }
      }
      gateDirty = true;
    }

    final staleOverlay = StalePointerReconciler.findStalePointers(
      _overlayPointerLastSeenMs,
      nowMs,
      maxIdleMs: 1800,
      excludePointer: incomingPointer,
    );
    if (staleOverlay.isNotEmpty) {
      for (final p in staleOverlay) {
        _overlayPointerLastSeenMs.remove(p);
        _overlayTouchPointers.remove(p);
        _overlayOwnedPointers.remove(p);
      }
      if (_overlayTouchPointers.isEmpty && !_isOverlayDragging) {
        _lockedMatrixDuringOverlayDrag = null;
        _lockedWhiteboardMatrixDuringOverlayDrag = null;
      }
      gateDirty = true;
    }

    if (_isStylusDown &&
        _lastStylusTouchSeenMs > 0 &&
        (nowMs - _lastStylusTouchSeenMs) >= 1500) {
      _cancelActiveGesture();
      _isStylusDown = false;
      _isDrawingPointerDown = false;
      _syncStylusDrawingState();
      gateDirty = true;
    }

    if (_isOverlayDragging &&
        _overlayTouchPointers.isEmpty &&
        _imageDragNotifier.value == null &&
        _cropDraftNotifier.value == null &&
        _stickyDragNotifier.value == null) {
      _isOverlayDragging = false;
      _lockedMatrixDuringOverlayDrag = null;
      _lockedWhiteboardMatrixDuringOverlayDrag = null;
      gateDirty = true;
    }

    if (_activeTouchPointers.isEmpty &&
        !_isStylusDown &&
        _isDrawingPointerDown &&
        _activeStrokeNotifier.value == null &&
        !_isDraggingLassoSelection &&
        _tapeDragStart == null &&
        _workingEraseStrokes == null) {
      _isDrawingPointerDown = false;
      _syncStylusDrawingState();
      gateDirty = true;
    }

    if (gateDirty && mounted) {
      _bumpViewportGate();
    }
  }

  void _markStylusHoverActive() {
    final now = DateTime.now();
    _lastStylusHoverAt = now;
    final int nowMs = now.millisecondsSinceEpoch;
    if ((nowMs - _lastHoverBusyPingMs) >= 500) {
      _lastHoverBusyPingMs = nowMs;
      _appStateRef.notifyStylusActivity();
    }
    if (!_isStylusHovering) {
      _isStylusHovering = true;
      _bumpViewportGate();
    }
    if (!(_stylusHoverTimer?.isActive ?? false)) {
      _scheduleStylusHoverCheck(_viewportStylusHoverTimeoutMs);
    }
  }

  void _scheduleStylusHoverCheck(int delayMs) {
    _stylusHoverTimer?.cancel();
    _stylusHoverTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      final last = _lastStylusHoverAt;
      if (last != null) {
        final int elapsed = DateTime.now().difference(last).inMilliseconds;
        final int remaining = _viewportStylusHoverTimeoutMs - elapsed;
        if (remaining > 16) {
          _scheduleStylusHoverCheck(remaining);
          return;
        }
      }
      if (_isStylusHovering) {
        _isStylusHovering = false;
        if (!_isStylusDown && !_isStylusInCooldown) {
          _lockedMatrixDuringStylus = null;
          _lockedWhiteboardMatrixDuringStylus = null;
        }
        _bumpViewportGate();
      }
    });
  }

  void _markStylusActivityCooldown({
    int ms = _viewportStylusCooldownMs,
  }) {
    _palmFilter.notifyStylusActivity();
    _lastStylusCooldownAt = DateTime.now();
    if (!_isStylusInCooldown) {
      _isStylusInCooldown = true;
      _bumpViewportGate();
    }
    if (!(_stylusCooldownTimer?.isActive ?? false)) {
      _scheduleStylusCooldownCheck(ms, ms);
    }
  }

  void _scheduleStylusCooldownCheck(int delayMs, int windowMs) {
    _stylusCooldownTimer?.cancel();
    _stylusCooldownTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      final last = _lastStylusCooldownAt;
      if (last != null) {
        final int elapsed = DateTime.now().difference(last).inMilliseconds;
        final int remaining = windowMs - elapsed;
        if (remaining > 16) {
          _scheduleStylusCooldownCheck(remaining, windowMs);
          return;
        }
      }
      final bool stillActive = _isStylusDown || _isStylusHovering;
      if (!stillActive) {
        _lockedMatrixDuringStylus = null;
        _lockedWhiteboardMatrixDuringStylus = null;
      }
      if (_isStylusInCooldown) {
        _isStylusInCooldown = false;
        _bumpViewportGate();
      }
    });
  }

  void _rollbackRecentPalmShiftIfNeeded({bool forceFromCancel = false}) {
    final DateTime now = DateTime.now();
    final DateTime? endedAt = _touchGestureEndedAt;
    final bool activeOrCancelled =
        forceFromCancel || _activeTouchPointers.isNotEmpty;
    final bool justEnded =
        endedAt != null && now.difference(endedAt).inMilliseconds <= 180;

    if (activeOrCancelled || justEnded) {
      final double maxMove = activeOrCancelled ? 180.0 : 45.0;
      final double maxScaleDelta = activeOrCancelled ? 0.45 : 0.10;
      final Matrix4? pre = _matrixBeforeTouchGesture;
      if (pre != null) {
        final Matrix4 cur = _transformController.value;
        final double dx =
            (cur.getTranslation().x - pre.getTranslation().x).abs();
        final double dy =
            (cur.getTranslation().y - pre.getTranslation().y).abs();
        final double curS = cur.getMaxScaleOnAxis();
        final double preS = pre.getMaxScaleOnAxis();
        final double ds = (curS - preS).abs();
        if ((dx > 0.1 || dy > 0.1 || ds > 0.002) &&
            dx < maxMove &&
            dy < maxMove &&
            ds < maxScaleDelta) {
          _transformController.value = pre.clone();
          final double restored = preS.clamp(0.35, 4.0);
          _lastObservedZoomScale = restored;
          _zoomScaleNotifier.value = restored;
          _zoomLockHideTimer?.cancel();
          _zoomLockPillVisibleNotifier.value = false;
        }
      }

      final Matrix4? wbPre = _whiteboardMatrixBeforeTouchGesture;
      if (wbPre != null) {
        final Matrix4 wbCur = _whiteboardTransformController.value;
        final double dx =
            (wbCur.getTranslation().x - wbPre.getTranslation().x).abs();
        final double dy =
            (wbCur.getTranslation().y - wbPre.getTranslation().y).abs();
        final double curS = wbCur.getMaxScaleOnAxis();
        final double preS = wbPre.getMaxScaleOnAxis();
        final double ds = (curS - preS).abs();
        if ((dx > 0.1 || dy > 0.1 || ds > 0.002) &&
            dx < maxMove &&
            dy < maxMove &&
            ds < maxScaleDelta) {
          _whiteboardTransformController.value = wbPre.clone();
          final double restored = preS.clamp(0.25, 4.0);
          _lastObservedZoomScale = restored;
          _zoomScaleNotifier.value = restored;
          _whiteboardZoomNotifier.value = restored;
          _zoomLockHideTimer?.cancel();
          _zoomLockPillVisibleNotifier.value = false;
        }
      }
    }
    _matrixBeforeTouchGesture = null;
    _whiteboardMatrixBeforeTouchGesture = null;
    _touchGestureStartedAt = null;
    _touchGestureEndedAt = null;
  }

  void _engageStylusViewportLock({bool fromHover = false}) {
    if (fromHover &&
        (_activeTouchPointers.isNotEmpty ||
            (_scrollFlingTicker?.isActive ?? false))) {
      // Never kill or rollback an active finger scroll/fling due to stray hover!
      return;
    }
    if (!fromHover) {
      _stopScrollFling();
      _resetPanTracking();
      _rollbackRecentPalmShiftIfNeeded(
        forceFromCancel: _activeTouchPointers.isNotEmpty,
      );
    }
    if (_activeTouchPointers.isNotEmpty) {
      _palmRejectedPointers.addAll(_activeTouchPointers);
      _activeTouchPointers.clear();
      _activeTouchPositions.clear();
      _touchPointerLastSeenMs.clear();
      _twoFingerInitialSpan = null;
      _gestureUsedMultiTouch = false;
      _tapTouchStarts.clear();
      _tapTouchStartTime = null;
      _tapMaxTouchCount = 0;
      _tapMovedTooFar = false;
      if (!_isStylusDown && _activeDrawingPointerId == null) {
        _cancelActiveGesture();
      }
    }
    _lockedMatrixDuringStylus = _transformController.value.clone();
    _lockedWhiteboardMatrixDuringStylus =
        _whiteboardTransformController.value.clone();
  }

  void _showZoomLockPill({double? scale, int hideAfterMs = 2800}) {
    if (scale != null) {
      _zoomScaleNotifier.value = scale;
    }
    _zoomLockPillVisibleNotifier.value = true;
    _zoomLockHideTimer?.cancel();
    _zoomLockHideTimer = Timer(Duration(milliseconds: hideAfterMs), () {
      if (!mounted) return;
      _zoomLockPillVisibleNotifier.value = false;
    });
  }

  void _toggleZoomLock(bool isWhiteboard) {
    final controller =
        isWhiteboard ? _whiteboardTransformController : _transformController;
    final double minScale = isWhiteboard ? 0.25 : 0.35;
    final double currentScale =
        controller.value.getMaxScaleOnAxis().clamp(minScale, 4.0);
    setState(() {
      _isZoomLocked = !_isZoomLocked;
      if (_isZoomLocked) {
        _lockedZoomScale = currentScale;
        _lastObservedZoomScale = currentScale;
      } else {
        _lockedZoomScale = null;
      }
    });
    _showZoomLockPill(
      scale: _lockedZoomScale ?? currentScale,
      hideAfterMs: 2200,
    );
  }

  void _pinScalePreserveCenter(
    TransformationController controller,
    double targetScale,
    Size vpSize,
  ) {
    final Matrix4 m = controller.value.clone();
    final double curScale = m.getMaxScaleOnAxis();
    if (curScale <= 0.0001) return;
    final double cx = vpSize.width > 0 ? vpSize.width * 0.5 : 0.0;
    final double cy = vpSize.height > 0 ? vpSize.height * 0.5 : 0.0;
    final double tx = m.getTranslation().x;
    final double ty = m.getTranslation().y;
    final double sx = (cx - tx) / curScale;
    final double sy = (cy - ty) / curScale;
    final double newTx = cx - sx * targetScale;
    final double newTy = cy - sy * targetScale;
    controller.value = Matrix4.identity()
      ..translate(newTx, newTy)
      ..scale(targetScale, targetScale);
  }

  void _handleInteractiveViewerUpdate(
    ScaleUpdateDetails details, {
    required TransformationController controller,
    required Matrix4? lockedStylusMatrix,
    required double minScale,
    required Size vpSize,
    bool isWhiteboard = false,
  }) {
    if (_isOverlayDragging || _overlayTouchPointers.isNotEmpty) {
      final Matrix4? lockedOverlay = isWhiteboard
          ? _lockedWhiteboardMatrixDuringOverlayDrag
          : _lockedMatrixDuringOverlayDrag;
      if (lockedOverlay != null) {
        controller.value = lockedOverlay.clone();
      }
      return;
    }

    if (!_stylusPanMode &&
        (_isStylusDown || _isStylusHovering || _isStylusInCooldown) &&
        lockedStylusMatrix != null) {
      controller.value = lockedStylusMatrix.clone();
      return;
    }

    _viewportDirty = true;

    final double curScale =
        controller.value.getMaxScaleOnAxis().clamp(minScale, 4.0);
    if (_isZoomLocked && _lockedZoomScale != null) {
      if ((curScale - _lockedZoomScale!).abs() > 0.002) {
        _pinScalePreserveCenter(controller, _lockedZoomScale!, vpSize);
      }
      if ((details.scale - 1.0).abs() > 0.025) {
        _showZoomLockPill(scale: _lockedZoomScale);
      }
    } else if ((curScale - _lastObservedZoomScale).abs() > 0.008) {
      _lastObservedZoomScale = curScale;
      _showZoomLockPill(scale: curScale);
    }

    if (isWhiteboard) {
      final double synced =
          controller.value.getMaxScaleOnAxis().clamp(minScale, 4.0);
      if ((synced - _whiteboardZoomNotifier.value).abs() > 0.015) {
        _whiteboardZoomNotifier.value = synced;
      }
    }
  }

  Color get _effectiveColor =>
      _activeTool == EditorTool.highlighter ? _highlighterColor : _penColor;

  double get _effectiveWidth =>
      _activeTool == EditorTool.highlighter ? _highlighterWidth : _penWidth;

  double get _effectiveOpacity =>
      _activeTool == EditorTool.highlighter ? _highlighterOpacity : _penOpacity;

  EditorTool _editorToolFromStrokeTool(ToolType t) {
    switch (t) {
      case ToolType.fountainPen:
        return EditorTool.fountainPen;
      case ToolType.ballpointPen:
        return EditorTool.ballpointPen;
      case ToolType.pencil:
        return EditorTool.pencil;
      case ToolType.brushPen:
        return EditorTool.brushPen;
      case ToolType.highlighter:
        return EditorTool.highlighter;
      default:
        return EditorTool.fountainPen;
    }
  }

  void _persistPenPrefs() {
    if (!mounted) return;
    context.read<AppState>().updatePenPrefs(
          lastPenTool: _lastPenTool.toStrokeToolType(),
          // ignore: deprecated_member_use
          lastPenColorValue: _penColor.value,
          lastPenWidth: _penWidth,
          lastPenOpacity: _penOpacity,
          lastPressureSensitivity: _pressureSensitivity,
          lastSmoothingEnabled: _autoNeatenEnabled,
          lastSmoothingStrength: _smoothingStrength,
          // ignore: deprecated_member_use
          lastHighlighterColorValue: _highlighterColor.value,
          lastHighlighterWidth: _highlighterWidth,
          lastEraserRadius: _eraserRadius,
        );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activeNotebookId = widget.notebookId;
    final appState = context.read<AppState>();
    _appStateRef = appState;
    _favoritesDockTopFractionNotifier.value =
        appState.favoritesDockTopFraction;
    final initialNb = appState.getNotebookById(_activeNotebookId);
    final int pageCount = initialNb?.pages.length ?? 1;
    _useExplicitInitialPage = widget.initialPageIndex != null;
    final int startPage = (widget.initialPageIndex ?? initialNb?.lastPageIndex ?? 0)
        .clamp(0, math.max(0, pageCount - 1));
    _syncCurrentPageIndex(startPage);
    _renderedWindowCenterNotifier.value = startPage;
    if (initialNb != null && initialNb.pages.isNotEmpty) {
      _activeDrawingPageIdNotifier.value = initialNb.pages[startPage].id;
    }
    _horizontalPageController = PageController(initialPage: _currentPageIndex);
    _lassoController.addListener(_onLassoChanged);
    _activeStrokeNotifier.addListener(_onLiveOverlayChanged);
    _eraserCursorNotifier.addListener(_onLiveOverlayChanged);
    _lassoPathNotifier.addListener(_onLiveOverlayChanged);
    _tapeDraftNotifier.addListener(_onLiveOverlayChanged);
    _activeDrawingPageIdNotifier.addListener(_onActiveDrawingPageChanged);
    _lastTickedLivePageId = _activeDrawingPageIdNotifier.value;

    // Restore user's last-used writing tool, color, size, opacity, smoothing & eraser size
    _lastPenTool = _editorToolFromStrokeTool(appState.lastPenTool);
    _activeTool = _lastPenTool;
    if (_isBookMode(initialNb)) {
      if (!_isAllowedBookTool(_activeTool)) {
        _activeTool = _lastPenTool;
      }
      unawaited(BookFlipSoundService.instance.preload());
      if (initialNb != null) {
        unawaited(_ensureBookTextContentLoaded(initialNb));
      }
    }
    _penColor = Color(appState.lastPenColorValue);
    _penWidth = appState.lastPenWidth;
    _penOpacity = appState.lastPenOpacity;
    _pressureSensitivity = appState.lastPressureSensitivity;
    _autoNeatenEnabled = appState.lastSmoothingEnabled;
    _smoothingStrength = appState.lastSmoothingStrength;
    _highlighterColor = Color(appState.lastHighlighterColorValue);
    _highlighterWidth = appState.lastHighlighterWidth;
    _eraserRadius = appState.lastEraserRadius.clamp(5.0, 35.0);
    _palmFilter.stylusOnlyMode = appState.palmRejectionEnabled;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = context.read<AppState>();
      if (!state.openNotebooks.any((n) => n.id == _activeNotebookId)) {
        state.openTab(_activeNotebookId);
      }
    });

    _transitionSettleTimer =
        Timer(const Duration(milliseconds: 320), _settleInitialTransition);
    _schedulePageScrollbarCollapse();

    _initHardwareBridge();
  }

  void _schedulePageScrollbarCollapse() {
    _pageScrollbarCollapseTimer?.cancel();
    _pageScrollbarCollapseTimer = Timer(
      const Duration(milliseconds: 1800),
      () {
        if (!mounted || _isScrubbingPages) return;
        if (_pageScrollbarExpandedNotifier.value) {
          _pageScrollbarExpandedNotifier.value = false;
        }
      },
    );
  }

  void _expandPageScrollbar({bool autoCollapse = true}) {
    _pageScrollbarCollapseTimer?.cancel();
    if (!_pageScrollbarExpandedNotifier.value && mounted) {
      _pageScrollbarExpandedNotifier.value = true;
    }
    if (autoCollapse) {
      _schedulePageScrollbarCollapse();
    }
  }

  void _collapsePageScrollbarImmediately() {
    _pageScrollbarCollapseTimer?.cancel();
    if (_pageScrollbarExpandedNotifier.value &&
        !_isScrubbingPages &&
        mounted) {
      _pageScrollbarExpandedNotifier.value = false;
    }
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _settleInitialTransition();
      });
    }
  }

  void _settleInitialTransition() {
    _transitionSettleTimer?.cancel();
    _transitionSettleTimer = null;
    if (!mounted) return;
    final nb = _getNotebook(context, listen: false);
    if (!_initialTransitionSettled) {
      setState(() {
        _initialTransitionSettled = true;
      });
    }
    if (nb != null) {
      _prefetchNearbyPdfPages(nb);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Animation<double>? routeAnim = ModalRoute.of(context)?.animation;
    if (routeAnim != _observedRouteAnimation) {
      _observedRouteAnimation?.removeStatusListener(_onRouteAnimationStatus);
      _observedRouteAnimation = routeAnim;
      if (routeAnim == null || routeAnim.status == AnimationStatus.completed) {
        if (!_initialTransitionSettled) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _settleInitialTransition();
          });
        }
      } else {
        routeAnim.addStatusListener(_onRouteAnimationStatus);
      }
    }
  }

  Future<void> _initHardwareBridge() async {
    _syncNativePalmShieldIfChanged(_appStateRef);
    final hz = await HardwareService.instance.getRefreshRate();
    if (mounted) {
      _refreshRateHzNotifier.value = hz;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _saveCurrentViewportState(flushImmediately: true);
      _clearTransientPointerState();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _viewportSaveDebounceTimer?.cancel();
    _saveCurrentViewportState(flushImmediately: true);
    _observedRouteAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _observedRouteAnimation = null;
    unawaited(
      HardwareService.instance.setEditorPalmShield(
        enabled: false,
        stylusPanMode: false,
      ),
    );
    _appStateRef.setStylusDrawingActive(false);
    _appStateRef.flushPendingSaves(onlyEdited: true);
    _stopScrollFling();
    _scrollFlingTicker?.dispose();
    _stylusHoverTimer?.cancel();
    _stylusCooldownTimer?.cancel();
    _zoomLockHideTimer?.cancel();
    _transitionSettleTimer?.cancel();
    _lassoLongPressTimer?.cancel();
    _imageLongPressTimer?.cancel();
    _shapeHoldTimer?.cancel();
    _pageScrollbarCollapseTimer?.cancel();
    _scrubPrefetchTimer?.cancel();
    _recordingElapsedTimer?.cancel();
    _audioPollTimer?.cancel();
    if (_isAudioPlaying || _isRecordingAudio || _playingAudioId != null) {
      HardwareService.instance.stopAudio();
    }
    unawaited(BookTtsService.instance.stop());
    _lassoController.removeListener(_onLassoChanged);
    _lassoController.dispose();
    _laserController.dispose();
    CanvasPainter.clearLiveStrokeCache();
    _transformController.dispose();
    _whiteboardTransformController.dispose();
    for (final ctrl in _stickyControllers.values) {
      ctrl.dispose();
    }
    _verticalScrollController.dispose();
    _horizontalPageController.dispose();
    _currentPageIndexNotifier.dispose();
    _pageScrollbarExpandedNotifier.dispose();
    _renderedWindowCenterNotifier.dispose();
    _activeDrawingPageIdNotifier.dispose();
    _favoritesDockTopFractionNotifier.dispose();
    _activeStrokeNotifier.removeListener(_onLiveOverlayChanged);
    _eraserCursorNotifier.removeListener(_onLiveOverlayChanged);
    _lassoPathNotifier.removeListener(_onLiveOverlayChanged);
    _tapeDraftNotifier.removeListener(_onLiveOverlayChanged);
    _activeDrawingPageIdNotifier.removeListener(_onActiveDrawingPageChanged);
    _activeStrokeNotifier.dispose();
    _eraserCursorNotifier.dispose();
    _lassoPathNotifier.dispose();
    _tapeDraftNotifier.dispose();
    _whiteboardZoomNotifier.dispose();
    _zoomScaleNotifier.dispose();
    _zoomLockPillVisibleNotifier.dispose();
    _viewportGateNotifier.dispose();
    _refreshRateHzNotifier.dispose();
    _imageDragNotifier.dispose();
    _stickyDragNotifier.dispose();
    _activeStickyStrokeNotifier.dispose();
    _lassoDragOffsetNotifier.dispose();
    for (final n in _pageErasingNotifiers.values) {
      n.dispose();
    }
    _pageErasingNotifiers.clear();
    for (final n in _pageMediaNotifiers.values) {
      n.dispose();
    }
    _pageMediaNotifiers.clear();
    for (final n in _pagePdfMediaNotifiers.values) {
      n.dispose();
    }
    _pagePdfMediaNotifiers.clear();
    _pendingPdfDecodeQueue.clear();
    for (final n in _pageStrokeVersionNotifiers.values) {
      n.dispose();
    }
    _pageStrokeVersionNotifiers.clear();
    for (final n in _pageLiveLayerTicks.values) {
      n.dispose();
    }
    _pageLiveLayerTicks.clear();
    _cropDraftNotifier.dispose();
    _pullAddProgressNotifier.dispose();
    _recordingElapsedMsNotifier.dispose();
    _audioPositionMsNotifier.dispose();
    _activeTextController?.dispose();
    _activeTextFocusNode?.dispose();
    for (final img in _pdfImageCache.values) {
      img.dispose();
    }
    for (final img in _elementImageCache.values) {
      img.dispose();
    }
    _pdfImageCache.clear();
    _elementImageCache.clear();
    super.dispose();
  }

  void _onLassoChanged() {
    _lassoPathNotifier.value = List<Offset>.from(_lassoController.lassoPath);
    final bool hasSel = _lassoController.hasSelection;
    final Rect? bounds = _lassoController.selectionBounds;
    final bool selChanged =
        hasSel != _lastLassoHasSelection || bounds != _lastLassoBounds;
    _lastLassoHasSelection = hasSel;
    _lastLassoBounds = bounds;
    if (mounted && (!_lassoController.isDrawingLasso || selChanged)) {
      final pageId = _lassoController.activePageId;
      if (pageId != null) {
        _bumpPageRepaint(pageId);
      }
      setState(() {});
    }
  }

  // ===========================================================================
  // PAGE ACCESS, MULTI-TAB & UNDO/REDO HELPERS
  // ===========================================================================

  Notebook? _getNotebook(BuildContext context, {bool listen = true}) {
    final appState =
        listen ? context.watch<AppState>() : context.read<AppState>();
    return appState.getNotebookById(_activeNotebookId);
  }

  NotePage? _getCurrentPage(Notebook? notebook) {
    if (notebook == null || notebook.pages.isEmpty) return null;
    final idx = _currentPageIndex.clamp(0, notebook.pages.length - 1);
    return notebook.pages[idx];
  }

  List<_EditorUndoEntry> _undoStackFor(String notebookId) =>
      _notebookUndoStacks.putIfAbsent(notebookId, () => <_EditorUndoEntry>[]);
  List<_EditorUndoEntry> _redoStackFor(String notebookId) =>
      _notebookRedoStacks.putIfAbsent(notebookId, () => <_EditorUndoEntry>[]);

  void _pushUndo(NotePage snapshot, {bool blockTwoFingerUndo = false}) {
    final stack = _undoStackFor(_activeNotebookId);
    stack.add(
      _EditorUndoEntry.page(
        snapshot,
        blockTwoFingerUndo: blockTwoFingerUndo,
      ),
    );
    if (stack.length > _maxHistory) stack.removeAt(0);
    _redoStackFor(_activeNotebookId).clear();
  }

  void _pushNotebookPagesUndo(
    Notebook notebook, {
    bool blockTwoFingerUndo = false,
  }) {
    final stack = _undoStackFor(notebook.id);
    stack.add(
      _EditorUndoEntry.notebookPages(
        List<NotePage>.of(notebook.pages),
        _currentPageIndex
            .clamp(0, math.max(0, notebook.pages.length - 1))
            .toInt(),
        blockTwoFingerUndo: blockTwoFingerUndo,
      ),
    );
    if (stack.length > _maxHistory) stack.removeAt(0);
    _redoStackFor(notebook.id).clear();
  }

  bool _canTwoFingerUndo(Notebook notebook) {
    final stack = _undoStackFor(notebook.id);
    for (int i = stack.length - 1; i >= 0; i--) {
      final entry = stack[i];
      if (entry.isNotebookLevel) {
        return !entry.blockTwoFingerUndo;
      }
      final targetPage = entry.pageSnapshot;
      if (targetPage != null &&
          notebook.pages.any((p) => p.id == targetPage.id)) {
        return !entry.blockTwoFingerUndo;
      }
    }
    return false;
  }

  NotePage _latestPage(NotePage fallback) {
    final nb = _appStateRef.getNotebookById(_activeNotebookId);
    if (nb == null) return fallback;
    for (final p in nb.pages) {
      if (p.id == fallback.id) return p;
    }
    return fallback;
  }

  void _scheduleSaveViewportState() {
    _viewportDirty = true;
    _viewportSaveDebounceTimer?.cancel();
    _viewportSaveDebounceTimer = Timer(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      _saveCurrentViewportState(flushImmediately: false);
    });
  }

  void _saveCurrentViewportState({bool flushImmediately = false}) {
    _viewportSaveDebounceTimer?.cancel();
    if (!_viewportDirty) return;
    final nb = _appStateRef.getNotebookById(_activeNotebookId);
    if (nb == null || nb.pages.isEmpty) {
      _viewportDirty = false;
      return;
    }
    final int safePageIdx = _currentPageIndex.clamp(0, nb.pages.length - 1);
    final NotePage curPage = nb.pages[safePageIdx];
    final bool isWb = curPage.isInfiniteWhiteboard || nb.isWhiteboard;

    final double? offsetX;
    final double? offsetY;
    final double? zoomScale;
    if (isWb) {
      final Matrix4 m = _whiteboardTransformController.value;
      final double scale = m.getMaxScaleOnAxis().clamp(0.25, 4.0).toDouble();
      offsetX = m.getTranslation().x;
      offsetY = m.getTranslation().y;
      zoomScale = scale;
    } else if (_useVerticalScroll(_appStateRef, nb)) {
      final Matrix4 m = _transformController.value;
      final double scale = m.getMaxScaleOnAxis().clamp(0.35, 4.0).toDouble();
      offsetX = m.getTranslation().x;
      offsetY = math.max(0.0, -m.getTranslation().y / scale);
      zoomScale = scale;
    } else {
      offsetX = null;
      offsetY = null;
      zoomScale = null;
    }

    _viewportDirty = false;
    unawaited(
      _appStateRef.saveNotebookViewportState(
        nb.id,
        lastPageIndex: safePageIdx,
        lastScrollOffsetX: offsetX,
        lastScrollOffsetY: offsetY,
        lastZoomScale: zoomScale,
        flushImmediately: flushImmediately,
      ),
    );
  }

  Future<void> _commitPage(
    NotePage updatedPage, {
    NotePage? undoSnapshot,
    bool fastInkCommit = false,
    bool blockTwoFingerUndo = false,
    bool appendOnlyStroke = false,
  }) async {
    _viewportDirty = true;
    final bool canFastCommit = fastInkCommit &&
        updatedPage.stickyNotes.isEmpty &&
        _playingAudioId == null &&
        !_zoomWindowEnabled;
    if (canFastCommit) {
      final bool prevCanUndo = _undoStackFor(_activeNotebookId).isNotEmpty;
      final bool prevCanRedo = _redoStackFor(_activeNotebookId).isNotEmpty;
      if (undoSnapshot != null) {
        _pushUndo(undoSnapshot, blockTwoFingerUndo: blockTwoFingerUndo);
      }
      _bumpPageRepaint(
        updatedPage.id,
        bumpBaseLayer: !appendOnlyStroke,
      );
      unawaited(
        _appStateRef.updatePage(
          _activeNotebookId,
          updatedPage,
          notify: false,
        ),
      );
      final n = _strokeVersionNotifierForPage(updatedPage.id);
      n.value = n.value + 1;
      final bool nextCanUndo = _undoStackFor(_activeNotebookId).isNotEmpty;
      final bool nextCanRedo = _redoStackFor(_activeNotebookId).isNotEmpty;
      if (mounted &&
          (nextCanUndo != prevCanUndo || nextCanRedo != prevCanRedo)) {
        setState(() {});
      }
      return;
    }
    if (undoSnapshot != null) {
      _pushUndo(undoSnapshot, blockTwoFingerUndo: blockTwoFingerUndo);
    }
    _bumpPageRepaint(updatedPage.id);
    await context.read<AppState>().updatePage(_activeNotebookId, updatedPage);
  }

  void _clearActiveSelectionOverlaysAfterHistory({NotePage? targetPage}) {
    _lassoController.clear();
    _lassoLongPressMenuVisible = false;
    _lassoLongPressPagePos = null;
    _lassoLongPressPageId = null;
    _lassoLongPressViewportPos = null;
    if (targetPage == null) {
      _selectedImageId = null;
      _croppingImageId = null;
      _cropDraftNotifier.value = null;
      _selectedTextId = null;
      _editingTextId = null;
      _selectedStencilId = null;
      return;
    }
    if (_selectedImageId != null &&
        !targetPage.imageElements.any((e) => e.id == _selectedImageId)) {
      _selectedImageId = null;
      _croppingImageId = null;
      _cropDraftNotifier.value = null;
    }
    if (_selectedTextId != null &&
        !targetPage.textElements.any((e) => e.id == _selectedTextId)) {
      _selectedTextId = null;
      _editingTextId = null;
    }
    if (_selectedStencilId != null &&
        !targetPage.stencilElements.any((e) => e.id == _selectedStencilId)) {
      _selectedStencilId = null;
    }
  }

  Future<void> _applyHistoryStep(
    Notebook notebook, {
    required bool isUndo,
    bool fromTwoFingerGesture = false,
  }) async {
    if (isUndo && fromTwoFingerGesture && !_canTwoFingerUndo(notebook)) {
      return;
    }
    final fromStack =
        isUndo ? _undoStackFor(notebook.id) : _redoStackFor(notebook.id);
    final toStack =
        isUndo ? _redoStackFor(notebook.id) : _undoStackFor(notebook.id);
    while (fromStack.isNotEmpty) {
      final entry = fromStack.removeLast();
      if (entry.isNotebookLevel) {
        final targetPages = entry.notebookPagesSnapshot!;
        toStack.add(
          _EditorUndoEntry.notebookPages(
            List<NotePage>.of(notebook.pages),
            _currentPageIndex
                .clamp(0, math.max(0, notebook.pages.length - 1))
                .toInt(),
            blockTwoFingerUndo: entry.blockTwoFingerUndo,
          ),
        );
        if (toStack.length > _maxHistory) toStack.removeAt(0);
        _clearActiveSelectionOverlaysAfterHistory();
        _repaintVersion++;
        final appState = context.read<AppState>();
        await appState.replaceNotebookPages(notebook.id, targetPages);
        if (!mounted) return;
        final int targetIdx = (entry.activePageIndex ?? _currentPageIndex)
            .clamp(0, math.max(0, targetPages.length - 1))
            .toInt();
        _jumpToPage(targetIdx);
        return;
      }

      final targetPage = entry.pageSnapshot!;
      final currentPageMatch =
          notebook.pages.where((p) => p.id == targetPage.id).firstOrNull;
      if (currentPageMatch == null) {
        // Skip orphaned page entry if that page no longer exists.
        continue;
      }
      toStack.add(
        _EditorUndoEntry.page(
          currentPageMatch,
          blockTwoFingerUndo: entry.blockTwoFingerUndo,
        ),
      );
      if (toStack.length > _maxHistory) toStack.removeAt(0);
      _clearActiveSelectionOverlaysAfterHistory(targetPage: targetPage);
      _bumpPageRepaint(targetPage.id);
      final appState = context.read<AppState>();
      await appState.updatePage(notebook.id, targetPage);
      if (!mounted) return;
      final restoredIdx =
          notebook.pages.indexWhere((p) => p.id == targetPage.id);
      if (restoredIdx >= 0 && restoredIdx != _currentPageIndex) {
        _jumpToPage(restoredIdx);
      }
      return;
    }
  }

  Future<void> _undo(
    Notebook notebook, {
    bool fromTwoFingerGesture = false,
  }) =>
      _applyHistoryStep(
        notebook,
        isUndo: true,
        fromTwoFingerGesture: fromTwoFingerGesture,
      );

  Future<void> _redo(Notebook notebook) =>
      _applyHistoryStep(notebook, isUndo: false);

  void _syncCurrentPageIndex(int idx) {
    _currentPageIndex = idx;
    if (_currentPageIndexNotifier.value != idx) {
      _currentPageIndexNotifier.value = idx;
    }
  }

  Future<void> _switchNotebookTab(String notebookId) async {
    if (notebookId == _activeNotebookId) return;
    _saveCurrentViewportState(flushImmediately: false);
    _stopScrollFling();
    _commitActiveTextEdit();
    unawaited(context.read<AppState>().markNotebookOpened(notebookId));
    // Auto-stop and save active audio recording on current page before switching tabs
    if (_isRecordingAudio) {
      final curNb = _getNotebook(context, listen: false);
      final curPage = _getCurrentPage(curNb);
      if (curPage != null) {
        await _toggleAudioRecording(curPage);
      }
    }
    if (!mounted) return;
    _zoomLockHideTimer?.cancel();
    _zoomLockPillVisibleNotifier.value = false;
    _cancelLassoLongPressTimer();
    _cancelImageLongPressTimer();
    _activeDrawingPageIdNotifier.value = null;
    _clearTransientPointerState();
    final targetNb = context.read<AppState>().getNotebookById(notebookId);
    final int targetPageCount = targetNb?.pages.length ?? 1;
    final int targetStartPage = (targetNb?.lastPageIndex ?? 0)
        .clamp(0, math.max(0, targetPageCount - 1));
    final bool isWbTarget = targetNb?.isWhiteboard == true ||
        (targetNb?.pages.isNotEmpty == true &&
            targetNb!.pages.first.isInfiniteWhiteboard);
    final double syncedScale = isWbTarget
        ? _whiteboardTransformController.value
            .getMaxScaleOnAxis()
            .clamp(0.25, 4.0)
        : _transformController.value.getMaxScaleOnAxis().clamp(0.35, 4.0);
    setState(() {
      _activeNotebookId = notebookId;
      _verticalCenteredOnce = false;
      _whiteboardCenteredOnce = false;
      _useExplicitInitialPage = false;
      _viewportDirty = false;
      _syncCurrentPageIndex(targetStartPage);
      _renderedWindowCenterNotifier.value = targetStartPage;
      if (targetNb != null && targetNb.pages.isNotEmpty) {
        _activeDrawingPageIdNotifier.value =
            targetNb.pages[targetStartPage].id;
      }
      _isScrubbingPages = false;
      _pageScrollbarExpandedNotifier.value = true;
      _scrubPrefetchTimer?.cancel();
      _isZoomLocked = false;
      _lockedZoomScale = null;
      _lastObservedZoomScale = syncedScale;
      _zoomScaleNotifier.value = syncedScale;
      _lassoLongPressMenuVisible = false;
      _lassoLongPressPagePos = null;
      _lassoLongPressPageId = null;
      _lassoLongPressViewportPos = null;
      _imagePasteMenuVisible = false;
      _imagePastePagePos = null;
      _imagePastePageId = null;
      _imagePasteViewportPos = null;
      _lassoController.clear();
      _selectedTextId = null;
      _selectedImageId = null;
      _croppingImageId = null;
      _cropDraftNotifier.value = null;
      _selectedStencilId = null;
      _activeStrokeNotifier.value = null;
      _bookTextContent = null;
      _loadedBookContentId = null;
      _isLoadingBookContent = false;
      if (_isBookMode(targetNb) && !_isAllowedBookTool(_activeTool)) {
        _activeTool = _lastPenTool;
      }
      _repaintVersion++;
    });
    _schedulePageScrollbarCollapse();
    unawaited(BookTtsService.instance.stop());
    if (_isBookMode(targetNb)) {
      unawaited(BookFlipSoundService.instance.preload());
      if (targetNb != null) {
        unawaited(_ensureBookTextContentLoaded(targetNb));
      }
    }
    if (_horizontalPageController.hasClients) {
      _horizontalPageController.jumpToPage(targetStartPage);
    }
    if (_verticalScrollController.hasClients) {
      _verticalScrollController.jumpTo(0);
    }
  }

  void _closeNotebookTab(String notebookId) {
    final appState = context.read<AppState>();
    final currentNb = _getNotebook(context, listen: false);
    final bool isBook = _isBookMode(currentNb);
    final open = appState.openNotebooks
        .where((n) => isBook ? n.isBook : !n.isBook)
        .toList();
    if (open.length <= 1) return;
    appState.closeTab(notebookId);
    if (notebookId == _activeNotebookId) {
      final remaining = appState.openNotebooks
          .where((n) => isBook ? n.isBook : !n.isBook)
          .toList();
      if (remaining.isNotEmpty) {
        _switchNotebookTab(remaining.first.id);
      }
    }
  }

  void _switchBookViewMode(BookViewMode nextMode, Notebook notebook) {
    final appState = context.read<AppState>();
    if (appState.bookViewMode == nextMode) return;
    _stopScrollFling();
    _commitActiveTextEdit();
    final int targetPage = notebook.pages.isEmpty
        ? 0
        : _currentPageIndex.clamp(0, notebook.pages.length - 1).toInt();
    appState.setBookViewMode(nextMode);
    if (nextMode == BookViewMode.flip) {
      if (!_horizontalPageController.hasClients) {
        _horizontalPageController.dispose();
        _horizontalPageController = PageController(initialPage: targetPage);
      }
      setState(() {
        _syncCurrentPageIndex(targetPage);
        _renderedWindowCenterNotifier.value = targetPage;
      });
      _bumpViewportGate();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_horizontalPageController.hasClients) {
          _horizontalPageController.jumpToPage(targetPage);
        }
      });
    } else {
      setState(() {
        _syncCurrentPageIndex(targetPage);
        _renderedWindowCenterNotifier.value = targetPage;
        _verticalCenteredOnce = false;
        _useExplicitInitialPage = true;
      });
      _bumpViewportGate();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final liveNb = _getNotebook(context, listen: false);
        if (liveNb != null &&
            _useVerticalScroll(context.read<AppState>(), liveNb)) {
          _jumpToPage(targetPage);
        }
      });
    }
    _prewarmActiveDrawingPage(notebook, targetPage);
    _prefetchNearbyPdfPages(notebook);
    _scheduleSaveViewportState();
  }

  Future<BookTextContent?> _ensureBookTextContentLoaded(
    Notebook notebook,
  ) async {
    if (!_isBookMode(notebook)) return null;
    if (_loadedBookContentId == notebook.id) return _bookTextContent;
    if (_isLoadingBookContent) return _bookTextContent;
    _isLoadingBookContent = true;
    try {
      final loaded = await _appStateRef.loadBookTextContent(notebook.id);
      if (mounted && _activeNotebookId == notebook.id) {
        setState(() {
          _bookTextContent = loaded;
          _loadedBookContentId = notebook.id;
        });
      }
      return loaded;
    } catch (_) {
      return _bookTextContent;
    } finally {
      _isLoadingBookContent = false;
    }
  }

  Future<void> _openBookAppearanceSheet(Notebook notebook) async {
    final appState = context.read<AppState>();
    if (_loadedBookContentId != notebook.id) {
      await _ensureBookTextContentLoaded(notebook);
    }
    if (!mounted) return;
    final hasReflowable = _bookTextContent?.chapters.isNotEmpty ?? false;
    await showBookAppearanceSheet(
      context: context,
      appState: appState,
      hasReflowableChapters: hasReflowable,
      onReformatEbook: () => _handleReformatEbook(notebook),
    );
  }

  Future<void> _openBookTocAndToolsSheet(Notebook notebook) async {
    final appState = context.read<AppState>();
    if (_loadedBookContentId != notebook.id) {
      await _ensureBookTextContentLoaded(notebook);
    }
    if (!mounted) return;
    final int safeIdx = notebook.pages.isEmpty
        ? 0
        : _currentPageIndex.clamp(0, notebook.pages.length - 1).toInt();
    await showBookTocAndToolsSheet(
      context: context,
      appState: appState,
      book: notebook,
      currentPageIndex: safeIdx,
      textContent: _bookTextContent,
      onJumpToPage: _jumpToPage,
      onCreateNoteFromExcerpt: (excerpt, targetNotebookId) =>
          _handleCreateNoteFromExcerpt(notebook, excerpt, targetNotebookId),
    );
  }

  Future<void> _handleReformatEbook(Notebook notebook) async {
    if (_isReformattingEbook) return;
    final appState = context.read<AppState>();
    final content =
        _bookTextContent ?? await _ensureBookTextContentLoaded(notebook);
    if (!mounted) return;
    if (content == null || content.chapters.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Sách PDF gốc giữ nguyên bố cục trang cố định.'),
        ),
      );
      return;
    }

    _isReformattingEbook = true;
    final progressBar = PdfImportBottomProgressOverlay();
    progressBar.show(
      context,
      title: 'Đang dàn lại bố cục sách',
    );
    try {
      final liveBook = appState.getNotebookById(notebook.id) ?? notebook;
      final oldPdfPaths = <String>{
        for (final p in liveBook.pages)
          if (p.pdfBackgroundPath != null && p.pdfBackgroundPath!.isNotEmpty)
            p.pdfBackgroundPath!,
      };

      final reformatted = await EbookImportService().reformatEbook(
        existingBook: liveBook,
        existingContent: content,
        theme: appState.bookReadingTheme,
        fontFamily: appState.bookFontFamily,
        fontSize: appState.bookFontSize,
        lineHeight: appState.bookLineHeight,
        horizontalMargin: appState.bookHorizontalMargin,
        onProgress: (cur, total, stage) {
          progressBar.update(cur, total, stage);
        },
      );

      await appState.replaceNotebookPages(liveBook.id, reformatted.pages);
      await appState.saveBookTextContent(reformatted.content);

      final newPdfPaths = <String>{
        for (final p in reformatted.pages)
          if (p.pdfBackgroundPath != null && p.pdfBackgroundPath!.isNotEmpty)
            p.pdfBackgroundPath!,
      };
      for (final oldPath in oldPdfPaths) {
        if (!newPdfPaths.contains(oldPath)) {
          final removed = _pdfImageCache.remove(oldPath);
          if (removed != null) {
            try {
              removed.dispose();
            } catch (_) {}
          }
        }
      }

      if (!mounted) return;
      final int clampedPage = reformatted.pages.isEmpty
          ? 0
          : _currentPageIndex
              .clamp(0, reformatted.pages.length - 1)
              .toInt();
      setState(() {
        _bookTextContent = reformatted.content;
        _loadedBookContentId = liveBook.id;
        _syncCurrentPageIndex(clampedPage);
        _renderedWindowCenterNotifier.value = clampedPage;
        _repaintVersion++;
      });
      if (!_useVerticalScroll(appState, liveBook) &&
          _horizontalPageController.hasClients) {
        _horizontalPageController.jumpToPage(clampedPage);
      }
      final updatedBook = appState.getNotebookById(liveBook.id);
      if (updatedBook != null) {
        _prefetchNearbyPdfPages(updatedBook);
      }
      _scheduleSaveViewportState();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Đã cập nhật bố cục chữ & màu nền cho sách'),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không thể dàn lại trang sách: $e')),
        );
      }
    } finally {
      progressBar.hide();
      _isReformattingEbook = false;
    }
  }

  Future<void> _handleCreateNoteFromExcerpt(
    Notebook notebook,
    String excerpt,
    String? targetNotebookId,
  ) async {
    final appState = context.read<AppState>();
    final int pageNum = notebook.pages.isEmpty
        ? 1
        : _currentPageIndex.clamp(0, notebook.pages.length - 1).toInt() + 1;
    final created = await appState.createNoteFromBookExcerpt(
      bookTitle: notebook.title,
      pageNumber: pageNum,
      excerpt: excerpt,
      targetNotebookId: targetNotebookId,
    );
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text('Đã tạo trang ghi chú trong "${created.title}"'),
        action: SnackBarAction(
          label: 'Mở ghi chú',
          onPressed: () {
            if (!mounted) return;
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => NoteEditorScreen(
                  notebookId: created.id,
                  initialPageIndex: math.max(0, created.pages.length - 1),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _ensureVerticalLayoutCache(Notebook notebook) {
    final count = notebook.pages.length;
    if (_cachedLayoutNotebookId == notebook.id &&
        identical(_cachedLayoutPagesRef, notebook.pages) &&
        _cachedLayoutPageCount == count) {
      return;
    }
    _cachedLayoutNotebookId = notebook.id;
    _cachedLayoutPagesRef = notebook.pages;
    _cachedLayoutPageCount = count;
    if (count == 0) {
      _cachedPageTops = const [];
      _cachedMaxPageWidth = 0.0;
      _cachedTotalHeight = 18.0 + 18.0 + 18.0 + 44.0 + 36.0;
      return;
    }
    final tops = List<double>.filled(count, 18.0);
    double cursorY = 18.0;
    double maxW = 0.0;
    for (int i = 0; i < count; i++) {
      tops[i] = cursorY;
      final size =
          PaperMetrics.pageSize(isLandscape: notebook.pages[i].isLandscape);
      if (size.width > maxW) maxW = size.width;
      cursorY += size.height;
      if (i < count - 1) cursorY += 14.0;
    }
    _cachedPageTops = tops;
    _cachedMaxPageWidth = maxW;
    _cachedTotalHeight = cursorY + 18.0 + 18.0 + 44.0 + 36.0;
  }

  double _totalVerticalContentHeight(Notebook notebook) {
    _ensureVerticalLayoutCache(notebook);
    return _cachedTotalHeight;
  }

  double _maxVerticalPageWidth(Notebook notebook) {
    _ensureVerticalLayoutCache(notebook);
    return _cachedMaxPageWidth;
  }

  double _pageTopOffsetY(Notebook notebook, int pageIndex) {
    if (notebook.pages.isEmpty) return 18.0;
    _ensureVerticalLayoutCache(notebook);
    final clamped = pageIndex.clamp(0, _cachedPageTops.length - 1);
    return _cachedPageTops[clamped];
  }

  Offset? _pagePointToViewport(
    Notebook notebook,
    NotePage page,
    Offset pagePoint,
    AppState appState,
    Size vpSize,
  ) {
    if (page.isInfiniteWhiteboard || notebook.isWhiteboard) {
      return MatrixUtils.transformPoint(
        _whiteboardTransformController.value,
        pagePoint,
      );
    }
    final Size pageSize = PaperMetrics.pageSize(
      isLandscape: page.isLandscape,
      isInfiniteWhiteboard: page.isInfiniteWhiteboard,
    );
    if (_useVerticalScroll(appState, notebook)) {
      final int pageIdx = notebook.pages.indexWhere((p) => p.id == page.id);
      if (pageIdx < 0) return null;
      final double pageTopY = _pageTopOffsetY(notebook, pageIdx);
      final double maxW = _maxVerticalPageWidth(notebook);
      final double pageLeftX = 24.0 + (maxW - pageSize.width) * 0.5;
      return MatrixUtils.transformPoint(
        _transformController.value,
        Offset(pageLeftX + pagePoint.dx, pageTopY + pagePoint.dy),
      );
    }
    final double effW = vpSize.width > 0 ? vpSize.width : _editorViewportSize.width;
    final double effH =
        vpSize.height > 0 ? vpSize.height : _editorViewportSize.height;
    final double pageLeftX = math.max(20.0, (effW - pageSize.width) * 0.5);
    final double pageTopY = math.max(20.0, (effH - pageSize.height) * 0.5);
    return MatrixUtils.transformPoint(
      _transformController.value,
      Offset(pageLeftX + pagePoint.dx, pageTopY + pagePoint.dy),
    );
  }

  void _prewarmActiveDrawingPage(Notebook notebook, int pageIndex) {
    if (notebook.pages.isEmpty) return;
    if (_isStylusDown ||
        _isDrawingPointerDown ||
        _activeStrokeNotifier.value != null) {
      return;
    }
    final int clamped = pageIndex.clamp(0, notebook.pages.length - 1);
    final String nextId = notebook.pages[clamped].id;
    if (_activeDrawingPageIdNotifier.value != nextId) {
      _activeDrawingPageIdNotifier.value = nextId;
    }
  }

  void _jumpToPage(int index) {
    _stopScrollFling();
    final appState = context.read<AppState>();
    final notebook = _getNotebook(context, listen: false);
    if (notebook == null || notebook.pages.isEmpty) return;
    final int prevIdx = _currentPageIndex;
    final int clampedIdx = index.clamp(0, notebook.pages.length - 1);
    _syncCurrentPageIndex(clampedIdx);
    _renderedWindowCenterNotifier.value = clampedIdx;
    _prewarmActiveDrawingPage(notebook, clampedIdx);
    _scheduleSaveViewportState();
    final bool useVertical = _useVerticalScroll(appState, notebook);
    if (!useVertical && _horizontalPageController.hasClients) {
      if ((clampedIdx - prevIdx).abs() > 3) {
        _horizontalPageController.jumpToPage(clampedIdx);
      } else {
        _horizontalPageController.animateToPage(
          clampedIdx,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      }
    } else if (useVertical && !notebook.isWhiteboard) {
      final m = _transformController.value;
      final double scale = m.getMaxScaleOnAxis().clamp(0.5, 4.0);
      final double maxPageW = _maxVerticalPageWidth(notebook);
      final double contentW = maxPageW + 48.0;
      final double scaledW = contentW * scale;
      double tx = m.getTranslation().x;
      if (!appState.freePaperMovement && _editorViewportSize.width > 0) {
        tx = scaledW <= _editorViewportSize.width
            ? (_editorViewportSize.width - scaledW) * 0.5
            : tx.clamp(_editorViewportSize.width - scaledW, 0.0).toDouble();
      }
      final double contentH = _totalVerticalContentHeight(notebook);
      final double scaledH = contentH * scale;
      final double pageTopY = _pageTopOffsetY(notebook, clampedIdx);
      double targetTy = -(pageTopY * scale);
      if (_editorViewportSize.height > 0) {
        if (appState.freePaperMovement) {
          final double padTop = _editorViewportSize.height * 0.40;
          final double padBottom = _editorViewportSize.height * 0.45;
          final double minTy =
              math.min(0.0, _editorViewportSize.height - scaledH) - padBottom;
          targetTy = targetTy
              .clamp(math.min(minTy, padTop), math.max(minTy, padTop))
              .toDouble();
        } else {
          final double minTy =
              math.min(0.0, _editorViewportSize.height - scaledH) - 100.0;
          targetTy = targetTy.clamp(minTy, 24.0).toDouble();
        }
      }
      _transformController.value = Matrix4.identity()
        ..translate(tx, targetTy)
        ..scale(scale, scale);
    }
    _prefetchNearbyPdfPages(notebook);
  }

  // ===========================================================================
  // PDF BACKGROUND & ELEMENT IMAGE DECODING (Windowed LRU to prevent OOM)
  // ===========================================================================

  static const int _maxCachedPdfPages = 10;
  static const int _pdfPreloadRadius = 3;
  static const int _maxConcurrentPdfDecodes = 2;
  int _activePdfDecodes = 0;
  final List<String> _pendingPdfDecodeQueue = <String>[];

  @override
  void didHaveMemoryPressure() {
    super.didHaveMemoryPressure();
    final notebook = _getNotebook(context, listen: false);
    final keepPdfPaths = <String>{};
    final keepElemPaths = <String>{};
    if (notebook != null && notebook.pages.isNotEmpty) {
      final int center = _currentPageIndex.clamp(0, notebook.pages.length - 1);
      final int start = math.max(0, center - 1);
      final int end = math.min(notebook.pages.length - 1, center + 1);
      for (int i = start; i <= end; i++) {
        final p = notebook.pages[i];
        if (p.pdfBackgroundPath != null && p.pdfBackgroundPath!.isNotEmpty) {
          keepPdfPaths.add(p.pdfBackgroundPath!);
        }
        for (final img in p.imageElements) {
          if (img.filePath.isNotEmpty) keepElemPaths.add(img.filePath);
        }
      }
    }
    final evicted = <ui.Image>[];
    for (final k in _pdfImageCache.keys.toList()) {
      if (!keepPdfPaths.contains(k)) {
        final img = _pdfImageCache.remove(k);
        if (img != null) evicted.add(img);
      }
    }
    for (final k in _elementImageCache.keys.toList()) {
      if (!keepElemPaths.contains(k)) {
        final img = _elementImageCache.remove(k);
        if (img != null) evicted.add(img);
      }
    }
    _pendingPdfDecodeQueue.removeWhere((p) => !keepPdfPaths.contains(p));
    if (evicted.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final img in evicted) {
            img.dispose();
          }
        });
      });
    }
  }

  void _touchPdfCache(String path) {
    final existing = _pdfImageCache.remove(path);
    if (existing != null) {
      _pdfImageCache[path] = existing;
    }
  }

  Set<String> _nearbyPdfKeepPaths(Notebook notebook) {
    final int center = _currentPageIndex.clamp(0, notebook.pages.length - 1);
    final int keepStart = math.max(0, center - (_pdfPreloadRadius + 1));
    final int keepEnd =
        math.min(notebook.pages.length - 1, center + (_pdfPreloadRadius + 1));
    final keepPaths = <String>{};
    for (int i = keepStart; i <= keepEnd; i++) {
      final p = notebook.pages[i].pdfBackgroundPath;
      if (p != null && p.isNotEmpty) keepPaths.add(p);
    }
    return keepPaths;
  }

  void _prefetchNearbyPdfPages(Notebook notebook) {
    if (notebook.pages.isEmpty) return;
    if (_scrollFlingTicker?.isActive ?? false) return;
    final int center = _currentPageIndex.clamp(0, notebook.pages.length - 1);
    final int start = math.max(0, center - _pdfPreloadRadius);
    final int end = math.min(notebook.pages.length - 1, center + _pdfPreloadRadius);
    for (int i = start; i <= end; i++) {
      final path = notebook.pages[i].pdfBackgroundPath;
      if (path != null && path.isNotEmpty) {
        if (_pdfImageCache.containsKey(path)) {
          _touchPdfCache(path);
        } else {
          _ensurePdfImageLoaded(path);
        }
      }
    }

    if (_pdfImageCache.length <= _maxCachedPdfPages) return;
    final keepPaths = _nearbyPdfKeepPaths(notebook);

    final evictedImages = <ui.Image>[];
    final candidates = _pdfImageCache.keys.toList();
    for (final key in candidates) {
      if (_pdfImageCache.length <= _maxCachedPdfPages) break;
      if (keepPaths.contains(key)) continue;
      final removed = _pdfImageCache.remove(key);
      if (removed != null) evictedImages.add(removed);
    }
    if (evictedImages.isNotEmpty) {
      // Wait 2 frames before native ui.Image.dispose() so active display lists stop referencing it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final img in evictedImages) {
            img.dispose();
          }
        });
      });
    }
  }

  void _ensurePdfImageLoaded(String? path) {
    if (path == null || path.isEmpty) return;
    if (_pdfImageCache.containsKey(path)) {
      _touchPdfCache(path);
      return;
    }
    if (_loadingPdfPaths.contains(path)) return;
    if (_activePdfDecodes >= _maxConcurrentPdfDecodes) {
      if (!_pendingPdfDecodeQueue.contains(path)) {
        _pendingPdfDecodeQueue.add(path);
      }
      return;
    }
    _pendingPdfDecodeQueue.remove(path);
    _loadingPdfPaths.add(path);
    _activePdfDecodes++;
    _loadPdfImage(path);
  }

  void _drainPdfDecodeQueue() {
    while (_activePdfDecodes < _maxConcurrentPdfDecodes &&
        _pendingPdfDecodeQueue.isNotEmpty) {
      final next = _pendingPdfDecodeQueue.removeAt(0);
      if (_pdfImageCache.containsKey(next) || _loadingPdfPaths.contains(next)) {
        continue;
      }
      _loadingPdfPaths.add(next);
      _activePdfDecodes++;
      _loadPdfImage(next);
    }
  }

  static const int _maxCachedElementImages = 36;

  void _touchElementImageCache(String path) {
    final existing = _elementImageCache.remove(path);
    if (existing != null) {
      _elementImageCache[path] = existing;
    }
  }

  Set<String> _nearbyElementImageKeepPaths(Notebook notebook) {
    final int center = _currentPageIndex.clamp(0, notebook.pages.length - 1);
    final int keepStart = math.max(0, center - 4);
    final int keepEnd = math.min(notebook.pages.length - 1, center + 4);
    final keepPaths = <String>{};
    for (int i = keepStart; i <= keepEnd; i++) {
      for (final img in notebook.pages[i].imageElements) {
        if (img.filePath.isNotEmpty) keepPaths.add(img.filePath);
      }
    }
    return keepPaths;
  }

  Future<void> _loadPdfImage(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return;
      final bytes = await file.readAsBytes();
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1600,
        allowUpscaling: false,
      );
      final ui.Image decodedImage;
      try {
        final frame = await codec.getNextFrame();
        decodedImage = frame.image;
      } finally {
        codec.dispose();
      }
      if (!mounted) {
        decodedImage.dispose();
        return;
      }
      final notebook = _getNotebook(context, listen: false);
      final Set<String> keepPaths =
          notebook != null && notebook.pages.isNotEmpty
              ? _nearbyPdfKeepPaths(notebook)
              : const <String>{};
      final String? activePagePath =
          (notebook != null && notebook.pages.isNotEmpty)
              ? notebook
                  .pages[
                      _currentPageIndex.clamp(0, notebook.pages.length - 1).toInt()]
                  .pdfBackgroundPath
              : null;
      final bool isActivePage = activePagePath != null && activePagePath == path;
      if (keepPaths.isNotEmpty && !keepPaths.contains(path) && !isActivePage) {
        // Bỏ qua ảnh cũ vừa giải mã xong sau khi người dùng đã kéo tới vị trí khác xa
        decodedImage.dispose();
        return;
      }
      final evictedImages = <ui.Image>[];
      _pdfImageCache[path] = decodedImage;
      if (_pdfImageCache.length > _maxCachedPdfPages) {
        final keys = _pdfImageCache.keys.toList();
        for (final k in keys) {
          if (_pdfImageCache.length <= _maxCachedPdfPages) break;
          if (k == path || keepPaths.contains(k)) continue;
          final removed = _pdfImageCache.remove(k);
          if (removed != null) evictedImages.add(removed);
        }
      }
      if (notebook != null) {
        for (final p in notebook.pages) {
          if (p.pdfBackgroundPath == path) {
            final n = _pdfMediaNotifierForPage(p.id);
            n.value = n.value + 1;
          }
        }
      }
      if (evictedImages.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final img in evictedImages) {
            img.dispose();
          }
        });
      }
    } catch (_) {
      // Ignore missing/corrupt PDF page image
    } finally {
      _loadingPdfPaths.remove(path);
      if (_activePdfDecodes > 0) _activePdfDecodes--;
      if (mounted) {
        _drainPdfDecodeQueue();
      }
    }
  }

  void _ensureElementImageLoaded(String path) {
    if (path.isEmpty) return;
    if (_elementImageCache.containsKey(path)) {
      _touchElementImageCache(path);
      return;
    }
    if (_loadingElementImagePaths.contains(path)) {
      return;
    }
    _loadingElementImagePaths.add(path);
    _loadElementImage(path);
  }

  Future<void> _loadElementImage(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return;
      final bytes = await file.readAsBytes();
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: bytes.length > 400 * 1024 ? 1600 : null,
      );
      final ui.Image decodedImage;
      try {
        final frame = await codec.getNextFrame();
        decodedImage = frame.image;
      } finally {
        codec.dispose();
      }
      if (!mounted) {
        decodedImage.dispose();
        return;
      }
      final notebook = _getNotebook(context, listen: false);
      final Set<String> keepPaths =
          notebook != null && notebook.pages.isNotEmpty
              ? _nearbyElementImageKeepPaths(notebook)
              : const <String>{};
      final evictedImages = <ui.Image>[];
      _elementImageCache[path] = decodedImage;
      if (_elementImageCache.length > _maxCachedElementImages) {
        final keys = _elementImageCache.keys.toList();
        for (final k in keys) {
          if (_elementImageCache.length <= _maxCachedElementImages) break;
          if (k == path || keepPaths.contains(k)) continue;
          final removed = _elementImageCache.remove(k);
          if (removed != null) evictedImages.add(removed);
        }
      }
      if (notebook != null) {
        for (final p in notebook.pages) {
          if (p.imageElements.any((e) => e.filePath == path)) {
            final n = _mediaNotifierForPage(p.id);
            n.value = n.value + 1;
          }
        }
      }
      if (evictedImages.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final img in evictedImages) {
            img.dispose();
          }
        });
      }
    } catch (_) {
      // Ignore missing/corrupt image file
    } finally {
      _loadingElementImagePaths.remove(path);
    }
  }

  // ===========================================================================
  // 144Hz POINTER, M-PENCIL 3 HOVER, 2/3-FINGER TAP & TOOL HANDLERS
  // ===========================================================================

  void _handlePointerHover(PointerHoverEvent event, NotePage page) {
    if (event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus) {
      _palmFilter.notifyStylusActivity();
      _activeDrawingPageIdNotifier.value = page.id;
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      if (_isStylusDown &&
          (_activeStrokeNotifier.value == null ||
              (_lastStylusTouchSeenMs > 0 &&
                  (nowMs - _lastStylusTouchSeenMs) >= 300))) {
        _cancelActiveGesture();
        _isStylusDown = false;
        _isDrawingPointerDown = false;
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
    }
  }

  void _handlePointerDown(
    PointerDownEvent event,
    NotePage page,
    int pageIndex,
  ) {
    _syncCurrentPageIndex(pageIndex);
    page = _latestPage(page);

    final bool isStylusEvent = event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    if (isStylusEvent || !_appStateRef.palmRejectionEnabled) {
      _activeDrawingPageIdNotifier.value = page.id;
    }
    bool gateChanged = false;
    if (isStylusEvent) {
      _lastStylusTouchSeenMs = DateTime.now().millisecondsSinceEpoch;
      _palmFilter.notifyStylusActivity();
      if (!_isStylusDown) {
        _isStylusDown = true;
        gateChanged = true;
      }
      // When Stylus-Pan Mode is ON, M-Pencil 3 ONLY scrolls/pans and never draws!
      if (_stylusPanMode) {
        if (gateChanged) {
          _syncStylusDrawingState();
          _bumpViewportGate();
        }
        return;
      }
    } else if (event.kind == PointerDeviceKind.touch) {
      if (_palmRejectedPointers.contains(event.pointer)) {
        return;
      }
      // _activeTouchPointers is managed by the outer viewport Listener.
      if (_activeTouchPointers.length >= 2 && !_isStylusDown) {
        _cancelActiveGesture();
        return;
      }
    }

    // Track multi-finger gestures (touch only — NEVER let resting palm/touch block or cancel a real stylus!)
    if (!isStylusEvent) {
      if (PalmRejectionFilter.isLikelyPalmTouch(event)) {
        _palmRejectedPointers.add(event.pointer);
        return;
      }
      _pointerDownPositions[event.pointer] = event.position;
      if (_pointerDownPositions.length == 1) {
        _multiFingerDownTime = DateTime.now();
        _maxSimultaneousPointers = 1;
        _multiFingerMovedTooMuch = false;
      } else {
        if (_pointerDownPositions.length > _maxSimultaneousPointers) {
          _maxSimultaneousPointers = _pointerDownPositions.length;
        }
        if (!_isStylusDown) {
          _cancelActiveGesture();
        }
        return;
      }
    } else if (!_stylusPanMode &&
        _activeDrawingPointerId != null &&
        _activeDrawingPointerId != event.pointer) {
      // If an earlier non-stylus pointer somehow held drawing ownership, clear it
      // so the real M-Pencil 3 owns the stroke cleanly.
      _cancelActiveGesture();
    }

    final appState = _appStateRef;
    _palmFilter.stylusOnlyMode = appState.palmRejectionEnabled;

    final rawPos = event.localPosition;
    if (_imagePasteMenuVisible) {
      setState(() {
        _imagePasteMenuVisible = false;
        _imagePastePagePos = null;
        _imagePastePageId = null;
        _imagePasteViewportPos = null;
      });
    }

    if (appState.readOnlyMode) {
      if (gateChanged) {
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
      return;
    }
    if (_activeTool == EditorTool.panZoom) {
      if (gateChanged) {
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
      if (_copiedImageClipboard != null &&
          (isStylusEvent ||
              (_activeTouchPointers.length <= 1 &&
                  !_isStylusDown &&
                  !_isStylusHovering))) {
        _startImageLongPressTimer(page, rawPos, event.position, event.pointer);
      }
      return;
    }
    // Unconditionally accept real M-Pencil 3 stylus events; only filter touch events!
    final bool allowThisPointer =
        isStylusEvent || _palmFilter.shouldAccept(event);

    // Hit-test images ONLY when EditorTool.image is active!
    // When Pen / Highlighter / Eraser / Shape / Tape is active, let the user write directly ON TOP of images!
    if (_activeTool == EditorTool.image) {
      final hitImage = _findImageAt(page, rawPos);
      setState(() {
        _selectedImageId = hitImage?.id;
        _croppingImageId = null;
        _selectedTextId = null;
        _selectedStencilId = null;
      });
      _cropDraftNotifier.value = null;
      if (hitImage == null &&
          _copiedImageClipboard != null &&
          (isStylusEvent ||
              (_activeTouchPointers.length <= 1 &&
                  !_isStylusDown &&
                  !_isStylusHovering))) {
        _startImageLongPressTimer(page, rawPos, event.position, event.pointer);
      }
      return;
    }

    // Eyedropper sampling: pick color from tapped stroke, stencil, or paper
    if (_eyedropperActive) {
      Color sampled = PaperPalette.of(page.paperColor).background;
      for (int i = page.strokes.length - 1; i >= 0; i--) {
        if (StrokeEngine.hitTestStroke(page.strokes[i], rawPos, tolerance: 14)) {
          sampled = Color(page.strokes[i].colorValue).withAlpha(255);
          break;
        }
      }
      for (int i = page.stencilElements.length - 1; i >= 0; i--) {
        final st = page.stencilElements[i];
        if (Rect.fromLTWH(st.x, st.y, st.width, st.height).contains(rawPos)) {
          sampled = Color(st.colorValue).withAlpha(255);
          break;
        }
      }
      setState(() {
        _eyedropperActive = false;
        if (_activeTool == EditorTool.highlighter) {
          _highlighterColor = sampled;
        } else {
          _penColor = sampled;
        }
      });
      _persistPenPrefs();
      return;
    }

    final pos = (_rulerVisible && _activeTool.isDrawingTool)
        ? _snapToViewportRuler(event, rawPos, page)
        : rawPos;

    // Study Tape: tap existing tape to toggle reveal/hide, or drag to create new tape
    if (_activeTool == EditorTool.studyTape) {
      if (!allowThisPointer) return;
      final hitTape = _findTapeAt(page, rawPos);
      if (hitTape != null) {
        final updatedTapes = page.tapeElements
            .map((t) =>
                t.id == hitTape.id ? t.copyWith(isRevealed: !t.isRevealed) : t)
            .toList();
        _commitPage(page.copyWith(tapeElements: updatedTapes));
        return;
      }
      if (!_isDrawingPointerDown) {
        _isDrawingPointerDown = true;
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
      _activeDrawingPointerId = event.pointer;
      _tapeDragStart = rawPos;
      _tapeDraftNotifier.value = Rect.fromPoints(rawPos, rawPos);
      return;
    }

    // Laser Pointer: lock viewport pan while laser pointer is held down
    if (_activeTool == EditorTool.laserPointer) {
      if (!allowThisPointer) return;
      _syncCurrentPageIndex(pageIndex);
      if (!_isDrawingPointerDown) {
        _isDrawingPointerDown = true;
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
      _activeDrawingPointerId = event.pointer;
      _laserController.beginStroke(rawPos, pageId: page.id);
      return;
    }

    if (_activeTool == EditorTool.textBox) {
      if (!allowThisPointer) return;
      _createTextElementAt(page, rawPos);
      return;
    }

    if (_activeTool == EditorTool.lasso &&
        _lassoLongPressMenuVisible &&
        !_lassoController.hasSelection) {
      setState(() {
        _lassoLongPressMenuVisible = false;
        _lassoLongPressPagePos = null;
        _lassoLongPressPageId = null;
        _lassoLongPressViewportPos = null;
      });
    }

    if (!allowThisPointer) {
      if (!isStylusEvent &&
          _activeTouchPointers.length <= 1 &&
          !_isStylusDown &&
          !_isStylusHovering) {
        if (_activeTool == EditorTool.lasso) {
          _startLassoLongPressTimer(page, rawPos, event.position, event.pointer);
        } else if (_copiedImageClipboard != null) {
          _startImageLongPressTimer(page, rawPos, event.position, event.pointer);
        }
      }
      return;
    }

    if (!isStylusEvent && _isStylusDown) {
      return;
    }
    _activeDrawingPointerId = event.pointer;

    if (!_isDrawingPointerDown) {
      _isDrawingPointerDown = true;
      _syncStylusDrawingState();
      _bumpViewportGate();
    } else if (isStylusEvent) {
      _syncStylusDrawingState();
    }

    // Clear overlay selections when starting a stroke on empty paper
    if (_selectedTextId != null ||
        _selectedImageId != null ||
        _selectedStencilId != null ||
        _editingTextId != null) {
      _commitActiveTextEdit();
      setState(() {
        _selectedTextId = null;
        _selectedImageId = null;
        _selectedStencilId = null;
      });
    }

    if (_activeTool == EditorTool.lasso) {
      if (_lassoController.hasSelection &&
          _lassoController.activePageId == page.id &&
          _lassoController.hitTestSelectionBounds(rawPos)) {
        _isDraggingLassoSelection = true;
        _lastLassoDragPos = rawPos;
        _pageBeforeGesture = page;
      } else {
        _isDraggingLassoSelection = false;
        _lassoController.startLasso(rawPos, pageId: page.id);
      }
      _startLassoLongPressTimer(page, rawPos, event.position, event.pointer);
      return;
    }

    if (_activeTool == EditorTool.eraser) {
      _pageBeforeGesture = page;
      _eraserChangedPage = false;
      _workingErasePageId = page.id;
      _workingEraseStrokes = List<Stroke>.from(page.strokes);
      _lastEraserPoint = rawPos;
      _eraserCursorNotifier.value = rawPos;
      _eraseAlongSegment(page, rawPos, rawPos);
      return;
    }

    if (_activeTool.isDrawingTool) {
      if (_pageScrollbarExpandedNotifier.value && !_isScrubbingPages) {
        _collapsePageScrollbarImmediately();
      }
      final zoomScale = appState.zoomAdaptiveStroke
          ? _transformController.value.getMaxScaleOnAxis().clamp(0.5, 4.0)
          : 1.0;
      final firstPoint = StrokeEngine.pointFromEvent(
        event,
        pos,
        pressureGamma: _pressureGamma,
      );
      final effectiveInkColor = _effectiveColor.withAlpha(
        (_effectiveOpacity.clamp(0.1, 1.0) * 255).round(),
      );
      _shapeSnappedLive = false;
      _liveStrokePoints
        ..clear()
        ..add(firstPoint);
      _activeStrokeNotifier.value = Stroke(
        id: _uuid.v4(),
        toolType: _activeTool.toStrokeToolType(),
        // ignore: deprecated_member_use
        colorValue: effectiveInkColor.value,
        width: _effectiveWidth / zoomScale,
        points: _liveStrokePoints,
        isSmoothed: false,
        shapeType: ShapeType.none,
        audioId: _isRecordingAudio ? _activeRecordingId : null,
        audioTimeMs: _isRecordingAudio
            ? (DateTime.now().millisecondsSinceEpoch - _recordingStartMs)
            : null,
        zIndex: DateTime.now().millisecondsSinceEpoch,
      );
      _lastHoldCheckPos = pos;
      _scheduleShapeHoldTimer();
    }
  }

  void _handlePointerMove(PointerMoveEvent event, NotePage page) {
    final bool isStylusEvent = event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    if (isStylusEvent) {
      _lastStylusTouchSeenMs = DateTime.now().millisecondsSinceEpoch;
    }
    if (_lassoLongPressPointer == event.pointer &&
        _lassoLongPressGlobalPos != null &&
        (event.position - _lassoLongPressGlobalPos!).distance > 10.0) {
      _cancelLassoLongPressTimer();
    }
    if (_imageLongPressPointer == event.pointer &&
        _imageLongPressGlobalPos != null &&
        (event.position - _imageLongPressGlobalPos!).distance > 10.0) {
      _cancelImageLongPressTimer();
    }
    if (!isStylusEvent) {
      final startPos = _pointerDownPositions[event.pointer];
      if (startPos != null && (event.position - startPos).distance > 22.0) {
        _multiFingerMovedTooMuch = true;
      }
      if (_pointerDownPositions.length >= 2) return;
    }
    if (_activeDrawingPointerId != null &&
        event.pointer != _activeDrawingPointerId) {
      return;
    }

    if (_appStateRef.readOnlyMode ||
        _activeTool == EditorTool.panZoom) {
      return;
    }
    if (isStylusEvent && _stylusPanMode) {
      return;
    }
    if (!isStylusEvent && !_palmFilter.shouldAccept(event)) return;

    final rawPos = event.localPosition;
    final pos = (_rulerVisible && _activeTool.isDrawingTool)
        ? _snapToViewportRuler(event, rawPos, page)
        : rawPos;

    if (_activeTool == EditorTool.studyTape && _tapeDragStart != null) {
      _tapeDraftNotifier.value = Rect.fromPoints(_tapeDragStart!, rawPos);
      return;
    }

    if (_activeTool == EditorTool.laserPointer) {
      _laserController.addPoint(rawPos, pageId: page.id);
      return;
    }

    if (_activeTool == EditorTool.lasso) {
      if (_isDraggingLassoSelection && _lastLassoDragPos != null) {
        final delta = rawPos - _lastLassoDragPos!;
        _lastLassoDragPos = rawPos;
        final nextOffset = _lassoDragOffsetNotifier.value + delta;
        if (_lassoLongPressMenuVisible && nextOffset.distance > 6.0) {
          _lassoLongPressMenuVisible = false;
          _lassoLongPressPagePos = null;
          _lassoLongPressPageId = null;
          _lassoLongPressViewportPos = null;
        }
        _lassoDragOffsetNotifier.value = nextOffset;
      } else if (_lassoController.isDrawingLasso) {
        _lassoController.updateLasso(rawPos);
      }
      return;
    }

    if (_activeTool == EditorTool.eraser) {
      _eraserCursorNotifier.value = rawPos;
      _eraseAlongSegment(page, _lastEraserPoint ?? rawPos, rawPos);
      _lastEraserPoint = rawPos;
      return;
    }

    final current = _activeStrokeNotifier.value;
    if (current != null && _activeTool.isDrawingTool) {
      // Once hold-to-snap triggers:
      // - For ShapeType.line: smoothly aim/stretch ONLY the 2nd endpoint (NEVER append a 3rd point -> ZERO 90° hook!)
      // - For other snapped shapes (circle/rect/triangle): freeze points completely!
      if (_shapeSnappedLive || current.shapeType != ShapeType.none) {
        if (current.shapeType == ShapeType.line && current.points.length >= 2) {
          final startPt = current.points.first;
          double endX = pos.dx;
          double endY = pos.dy;
          if (current.toolType == ToolType.highlighter) {
            final dx = (endX - startPt.x).abs();
            final dy = (endY - startPt.y).abs();
            // Snap within ±12° of horizontal to dead-level textbook highlighting
            if (dx > 8.0 && dy <= dx * 0.2126) {
              endY = startPt.y;
            }
          }
          _activeStrokeNotifier.value = current.copyWith(
            points: [
              startPt,
              StrokePoint(
                x: endX,
                y: endY,
                pressure: startPt.pressure,
                timestamp: DateTime.now().millisecondsSinceEpoch,
              ),
            ],
          );
        }
        return;
      }
      final prev = current.points.isNotEmpty ? current.points.last : null;
      final incoming = StrokeEngine.pointFromEvent(
        event,
        pos,
        previousPoint: prev,
        pressureGamma: _pressureGamma,
      );
      final filtered = StrokeEngine.filterLivePoint(
        incoming,
        current.points,
        stabilization: _autoNeatenEnabled ? _smoothingStrength : 0.0,
      );
      if (filtered == null) return;

      _liveStrokePoints.add(filtered);
      _activeStrokeNotifier.value = current.copyWith(
        points: _liveStrokePoints,
        shapeType: ShapeType.none,
      );

      if (_lastHoldCheckPos == null ||
          (pos - _lastHoldCheckPos!).distance > 3.6) {
        _lastHoldCheckPos = pos;
        _scheduleShapeHoldTimer();
      }
    }
  }

  void _handlePointerUp(PointerEvent event, NotePage page) {
    if (_lassoLongPressPointer == event.pointer) {
      _cancelLassoLongPressTimer();
    }
    if (_imageLongPressPointer == event.pointer) {
      _cancelImageLongPressTimer();
    }
    _pointerDownPositions.remove(event.pointer);
    final bool isStylusEvent = event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    _shapeHoldTimer?.cancel();
    if (isStylusEvent) {
      if (!_stylusPanMode) {
        _lastStylusStrokeEndedAt = DateTime.now();
        _markStylusActivityCooldown();
      }
      if (_isStylusDown || _isDrawingPointerDown) {
        _isStylusDown = false;
        _isDrawingPointerDown = false;
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
    } else if (_pointerDownPositions.isEmpty && _isDrawingPointerDown) {
      _isDrawingPointerDown = false;
      _syncStylusDrawingState();
      _bumpViewportGate();
    }

    // Only suppress touch gestures when multi-finger touch was active — NEVER drop a lifted stylus stroke!
    if (!isStylusEvent &&
        _pointerDownPositions.isEmpty &&
        _maxSimultaneousPointers >= 2) {
      _maxSimultaneousPointers = 0;
      return;
    }

    if (_activeDrawingPointerId != null &&
        event.pointer != _activeDrawingPointerId) {
      return;
    }
    _activeDrawingPointerId = null;

    final NotePage latestPage = _latestPage(page);

    if (_activeTool == EditorTool.studyTape && _tapeDragStart != null) {
      final rect = _tapeDraftNotifier.value;
      _tapeDragStart = null;
      _tapeDraftNotifier.value = null;
      if (rect != null && rect.width > 16 && rect.height > 12) {
        final newTape = TapeElement(
          id: _uuid.v4(),
          x: rect.left,
          y: rect.top,
          width: rect.width,
          height: math.max(24.0, rect.height),
          colorValue: 0xFF6366F1,
          isRevealed: false,
        );
        _commitPage(
          latestPage.copyWith(tapeElements: [...latestPage.tapeElements, newTape]),
          undoSnapshot: latestPage,
        );
      }
      return;
    }

    if (_activeTool == EditorTool.laserPointer) {
      _laserController.endStroke();
      return;
    }

    if (_activeTool == EditorTool.lasso) {
      if (_isDraggingLassoSelection) {
        final totalDelta = _lassoDragOffsetNotifier.value;
        _lassoDragOffsetNotifier.value = Offset.zero;
        _isDraggingLassoSelection = false;
        _lastLassoDragPos = null;
        if (totalDelta != Offset.zero) {
          final movedPage =
              _lassoController.moveSelection(latestPage, totalDelta);
          _commitPage(
            movedPage,
            undoSnapshot: _pageBeforeGesture ?? latestPage,
          );
        }
        _pageBeforeGesture = null;
      } else if (_lassoController.isDrawingLasso) {
        final sel = _lassoController.finishLasso(latestPage);
        if (sel.isNotEmpty && _lassoLongPressMenuVisible) {
          setState(() {
            _lassoLongPressMenuVisible = false;
            _lassoLongPressPagePos = null;
            _lassoLongPressPageId = null;
            _lassoLongPressViewportPos = null;
          });
        }
      }
      return;
    }

    if (_activeTool == EditorTool.eraser) {
      _eraserCursorNotifier.value = null;
      final finalStrokes = _workingEraseStrokes;
      _workingEraseStrokes = null;
      _lastEraserPoint = null;
      _clearWorkingEraseNotifier();
      if (_eraserChangedPage && finalStrokes != null) {
        _commitPage(
          latestPage.copyWith(strokes: finalStrokes, updatedAt: DateTime.now()),
          undoSnapshot: _pageBeforeGesture ?? latestPage,
          fastInkCommit: true,
        );
      }
      _pageBeforeGesture = null;
      _eraserChangedPage = false;
      return;
    }

    final live = _activeStrokeNotifier.value;
    _shapeSnappedLive = false;
    if (live != null) {
      final appState = _appStateRef;

      // Check Scribble-to-Erase (rapid zig-zag over existing strokes)
      if (appState.scribbleToErase &&
          _activeTool.isPenFamily &&
          live.shapeType == ShapeType.none &&
          StrokeEngine.isScribbleGesture(live.points)) {
        final hitIds = StrokeEngine.findStrokesIntersectedByScribble(
          latestPage.strokes,
          live.points,
        );
        if (hitIds.isNotEmpty) {
          _activeStrokeNotifier.value = null;
          final remaining =
              latestPage.strokes.where((s) => !hitIds.contains(s.id)).toList();
          _commitPage(
            latestPage.copyWith(strokes: remaining),
            undoSnapshot: latestPage,
            fastInkCommit: true,
          );
          return;
        }
      }

      Stroke finalized = live;
      if (_activeTool == EditorTool.shape &&
          finalized.shapeType == ShapeType.none) {
        final recognized = StrokeEngine.recognizeShape(finalized.points);
        if (recognized.recognized) {
          finalized = finalized.copyWith(
            points: recognized.snappedPoints,
            shapeType: recognized.shapeType,
            isSmoothed: true,
          );
        }
      } else if (finalized.shapeType == ShapeType.none &&
          _autoNeatenEnabled &&
          _smoothingStrength > 0.01) {
        final smoothed = StrokeEngine.smoothAndNeatenStroke(
          finalized.points,
          stabilization: _smoothingStrength,
          autoNeaten: _autoNeatenEnabled,
          toolType: finalized.toolType,
        );
        finalized = finalized.copyWith(points: smoothed, isSmoothed: true);
      }

      if (finalized.shapeType == ShapeType.line &&
          finalized.points.length >= 2) {
        // Keep exact clean 2-point straight line (ZERO 90° end hook!)
        finalized = finalized.copyWith(
          points: [finalized.points.first, finalized.points.last],
          isSmoothed: true,
        );
      } else if (identical(finalized.points, _liveStrokePoints)) {
        finalized = finalized.copyWith(
          points: List<StrokePoint>.from(finalized.points),
        );
      }
      _liveStrokePoints.clear();

      _commitPage(
        latestPage.copyWith(strokes: [...latestPage.strokes, finalized]),
        undoSnapshot: latestPage,
        fastInkCommit: true,
        appendOnlyStroke: true,
      );
      _activeStrokeNotifier.value = null;
    } else {
      _activeStrokeNotifier.value = null;
      _liveStrokePoints.clear();
    }
  }

  void _handlePointerCancel(PointerCancelEvent event, NotePage page) {
    if (_lassoLongPressPointer == event.pointer) {
      _cancelLassoLongPressTimer();
    }
    if (_imageLongPressPointer == event.pointer) {
      _cancelImageLongPressTimer();
    }
    _pointerDownPositions.remove(event.pointer);
    if (_pointerDownPositions.isEmpty) {
      _maxSimultaneousPointers = 0;
    }

    final bool isStylusEvent = event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    if (isStylusEvent) {
      if (!_stylusPanMode) {
        _lastStylusStrokeEndedAt = DateTime.now();
        _markStylusActivityCooldown();
      }
      if (_isStylusDown || _isDrawingPointerDown) {
        _isStylusDown = false;
        _isDrawingPointerDown = false;
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
    } else if (_pointerDownPositions.isEmpty &&
        !_isStylusDown &&
        _isDrawingPointerDown) {
      _isDrawingPointerDown = false;
      _syncStylusDrawingState();
      _bumpViewportGate();
    }

    // Never let a cancelled resting palm/finger abort an in-progress M-Pencil 3 stroke!
    if (_activeDrawingPointerId != null &&
        event.pointer != _activeDrawingPointerId) {
      return;
    }
    _activeDrawingPointerId = null;
    _shapeHoldTimer?.cancel();
    _shapeSnappedLive = false;

    final NotePage latestPage = _latestPage(page);

    final List<Stroke>? cancelledEraseStrokes = _workingEraseStrokes;
    final bool commitCancelledErase = _activeTool == EditorTool.eraser &&
        isStylusEvent &&
        _eraserChangedPage &&
        cancelledEraseStrokes != null;
    final NotePage? eraseSnapshot = _pageBeforeGesture;

    _tapeDragStart = null;
    _tapeDraftNotifier.value = null;
    _eraserCursorNotifier.value = null;
    _workingEraseStrokes = null;
    _lastEraserPoint = null;
    _clearWorkingEraseNotifier();
    _eraserChangedPage = false;

    if (commitCancelledErase) {
      _pageBeforeGesture = null;
      _commitPage(
        latestPage.copyWith(
          strokes: cancelledEraseStrokes,
          updatedAt: DateTime.now(),
        ),
        undoSnapshot: eraseSnapshot ?? latestPage,
      );
    }

    if (_activeTool == EditorTool.laserPointer) {
      _laserController.endStroke();
    }
    if (_activeTool == EditorTool.lasso) {
      if (_isDraggingLassoSelection) {
        _isDraggingLassoSelection = false;
        _lassoDragOffsetNotifier.value = Offset.zero;
        _lastLassoDragPos = null;
      } else if (_lassoController.isDrawingLasso) {
        _lassoController.cancelDrawing();
      }
      _pageBeforeGesture = null;
    }

    final live = _activeStrokeNotifier.value;
    if (live != null) {
      _activeStrokeNotifier.value = null;
      if (isStylusEvent &&
          !_stylusPanMode &&
          live.points.length >= 2 &&
          _activeTool.isDrawingTool) {
        final finalized = live.copyWith(
          points: List<StrokePoint>.from(live.points),
        );
        _liveStrokePoints.clear();
        _commitPage(
          latestPage.copyWith(strokes: [...latestPage.strokes, finalized]),
          undoSnapshot: latestPage,
          fastInkCommit: true,
          appendOnlyStroke: true,
        );
      } else {
        _liveStrokePoints.clear();
      }
    } else {
      _liveStrokePoints.clear();
    }
    _pageBeforeGesture = null;
  }

  void _cancelLassoLongPressTimer() {
    _lassoLongPressTimer?.cancel();
    _lassoLongPressTimer = null;
    _lassoLongPressGlobalPos = null;
    _lassoLongPressPointer = null;
  }

  void _startLassoLongPressTimer(
    NotePage page,
    Offset rawPos,
    Offset globalPos,
    int pointer,
  ) {
    _cancelLassoLongPressTimer();
    _lassoLongPressPointer = pointer;
    _lassoLongPressGlobalPos = globalPos;
    _lassoLongPressTimer = Timer(const Duration(milliseconds: 420), () {
      if (!mounted ||
          _activeTool != EditorTool.lasso ||
          _lassoLongPressPointer != pointer) {
        return;
      }
      _cancelLassoLongPressTimer();
      HapticFeedback.selectionClick();
      if (_lassoController.isDrawingLasso) {
        _lassoController.cancelDrawing();
      }
      if (_isDraggingLassoSelection) {
        _isDraggingLassoSelection = false;
        _lassoDragOffsetNotifier.value = Offset.zero;
        _lastLassoDragPos = null;
      }
      _pageBeforeGesture = null;
      if (_isDrawingPointerDown) {
        _isDrawingPointerDown = false;
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
      Offset? vpPos;
      final RenderBox? stackBox =
          _viewportStackKey.currentContext?.findRenderObject() as RenderBox?;
      if (stackBox != null && stackBox.hasSize) {
        vpPos = stackBox.globalToLocal(globalPos);
      }
      setState(() {
        _lassoLongPressMenuVisible = true;
        _lassoLongPressPagePos = rawPos;
        _lassoLongPressPageId = page.id;
        _lassoLongPressViewportPos = vpPos;
      });
    });
  }

  void _cancelImageLongPressTimer() {
    _imageLongPressTimer?.cancel();
    _imageLongPressTimer = null;
    _imageLongPressGlobalPos = null;
    _imageLongPressPointer = null;
  }

  void _startImageLongPressTimer(
    NotePage page,
    Offset rawPos,
    Offset globalPos,
    int pointer,
  ) {
    _cancelImageLongPressTimer();
    if (_copiedImageClipboard == null) return;
    _imageLongPressPointer = pointer;
    _imageLongPressGlobalPos = globalPos;
    _imageLongPressTimer = Timer(const Duration(milliseconds: 380), () {
      if (!mounted ||
          _copiedImageClipboard == null ||
          _imageLongPressPointer != pointer) {
        return;
      }
      _cancelImageLongPressTimer();
      _stopScrollFling();
      _resetPanTracking();
      if (_isDrawingPointerDown) {
        _isDrawingPointerDown = false;
        _syncStylusDrawingState();
        _bumpViewportGate();
      }
      HapticFeedback.selectionClick();
      Offset? vpPos;
      final RenderBox? stackBox =
          _viewportStackKey.currentContext?.findRenderObject() as RenderBox?;
      if (stackBox != null && stackBox.hasSize) {
        vpPos = stackBox.globalToLocal(globalPos);
      }
      setState(() {
        _lassoLongPressMenuVisible = false;
        _imagePasteMenuVisible = true;
        _imagePastePagePos = rawPos;
        _imagePastePageId = page.id;
        _imagePasteViewportPos = vpPos;
      });
    });
  }

  void _pasteCopiedImageFromMenu(NotePage targetPage) {
    final ImageElement? clip = _copiedImageClipboard;
    if (clip == null) return;
    final Size pageSize = PaperMetrics.pageSize(
      isLandscape: targetPage.isLandscape,
      isInfiniteWhiteboard: targetPage.isInfiniteWhiteboard,
    );
    final Offset anchor = _imagePastePagePos ??
        Offset(pageSize.width * 0.5, pageSize.height * 0.45);
    final double maxX = math.max(0.0, pageSize.width - clip.width);
    final double maxY = math.max(0.0, pageSize.height - clip.height);
    final double pasteX = (anchor.dx - clip.width * 0.5).clamp(0.0, maxX);
    final double pasteY = (anchor.dy - clip.height * 0.5).clamp(0.0, maxY);
    final ImageElement pasted = clip.copyWith(
      id: _uuid.v4(),
      x: pasteX,
      y: pasteY,
      freehandClipPath: List<StrokePoint>.from(clip.freehandClipPath),
      zIndex: DateTime.now().millisecondsSinceEpoch,
    );
    _ensureElementImageLoaded(pasted.filePath);
    _commitPage(
      targetPage.copyWith(imageElements: [...targetPage.imageElements, pasted]),
      undoSnapshot: targetPage,
      blockTwoFingerUndo: true,
    );
    setState(() {
      _imagePasteMenuVisible = false;
      _imagePastePagePos = null;
      _imagePastePageId = null;
      _imagePasteViewportPos = null;
      _activeTool = EditorTool.image;
      _selectedImageId = pasted.id;
      _croppingImageId = null;
      _cropDraftNotifier.value = null;
      _selectedTextId = null;
      _selectedStencilId = null;
    });
  }

  void _cancelActiveGesture() {
    _cancelLassoLongPressTimer();
    _cancelImageLongPressTimer();
    _shapeHoldTimer?.cancel();
    _shapeSnappedLive = false;
    _activeDrawingPointerId = null;
    _activeStrokeNotifier.value = null;
    _liveStrokePoints.clear();
    _eraserCursorNotifier.value = null;
    _tapeDraftNotifier.value = null;
    _lassoDragOffsetNotifier.value = Offset.zero;
    _tapeDragStart = null;
    if (_isDrawingPointerDown) {
      _isDrawingPointerDown = false;
      _syncStylusDrawingState();
      _bumpViewportGate();
    }
  }

  void _scheduleShapeHoldTimer() {
    _shapeHoldTimer?.cancel();
    if (_shapeSnappedLive) return;
    final appState = _appStateRef;
    final bool isShapeTool = _activeTool == EditorTool.shape;
    if (!appState.holdToSnapShape && !isShapeTool) return;

    final int holdDelayMs =
        (!isShapeTool && _activeTool != EditorTool.highlighter) ? 400 : 320;

    _shapeHoldTimer = Timer(Duration(milliseconds: holdDelayMs), () {
      final live = _activeStrokeNotifier.value;
      if (!mounted || live == null || live.points.length < 3) return;

      // Highlighter hold-to-snap: snap directly to dead-straight 2-point line
      // (auto-level to horizontal if within ±12°!)
      if (live.toolType == ToolType.highlighter) {
        final startPt = live.points.first;
        final lastPt = live.points.last;
        final dx = lastPt.x - startPt.x;
        final dy = lastPt.y - startPt.y;
        final dist = math.sqrt(dx * dx + dy * dy);
        if (dist < 16.0) return;
        final double snappedY =
            (dx.abs() > 8.0 && dy.abs() <= dx.abs() * 0.2126)
                ? startPt.y
                : lastPt.y;
        _shapeSnappedLive = true;
        _activeStrokeNotifier.value = live.copyWith(
          points: [
            startPt,
            StrokePoint(
              x: lastPt.x,
              y: snappedY,
              pressure: lastPt.pressure,
              timestamp: lastPt.timestamp,
            ),
          ],
          shapeType: ShapeType.line,
          isSmoothed: true,
        );
        return;
      }

      final res = isShapeTool
          ? StrokeEngine.recognizeShape(
              live.points,
              minDiag: 18.0,
              minLineLength: 16.0,
            )
          : StrokeEngine.recognizeShape(
              live.points,
              minDiag: 46.0,
              minLineLength: 20.0,
            );
      if (res.recognized) {
        _shapeSnappedLive = true;
        if (!isShapeTool && _smoothingStrength <= 0.01) {
          HapticFeedback.selectionClick();
        }
        final snappedPts = res.shapeType == ShapeType.line &&
                res.snappedPoints.length >= 2
            ? [res.snappedPoints.first, res.snappedPoints.last]
            : res.snappedPoints;
        _activeStrokeNotifier.value = live.copyWith(
          points: snappedPts,
          shapeType: res.shapeType,
          isSmoothed: true,
        );
      }
    });
  }

  TapeElement? _findTapeAt(NotePage page, Offset pos) {
    for (int i = page.tapeElements.length - 1; i >= 0; i--) {
      final t = page.tapeElements[i];
      if (Rect.fromLTWH(t.x, t.y, t.width, t.height).contains(pos)) {
        return t;
      }
    }
    return null;
  }

  ImageElement? _findImageAt(NotePage page, Offset pos) {
    for (int i = page.imageElements.length - 1; i >= 0; i--) {
      final img = page.imageElements[i];
      if (Rect.fromLTWH(img.x, img.y, img.width, img.height)
          .inflate(8.0)
          .contains(pos)) {
        return img;
      }
    }
    return null;
  }

  Offset _snapToViewportRuler(PointerEvent event, Offset rawPos, NotePage page) {
    final renderBox =
        _viewportStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return _rulerState.snapPointIfNearEdge(rawPos);
    final vpPos = renderBox.globalToLocal(event.position);
    final snappedVp = _rulerState.snapPointIfNearEdge(vpPos);
    if (snappedVp == vpPos) return rawPos;
    final Matrix4 m = page.isInfiniteWhiteboard
        ? _whiteboardTransformController.value
        : _transformController.value;
    final double scale = m.getMaxScaleOnAxis().clamp(0.25, 4.0);
    return rawPos + (snappedVp - vpPos) / scale;
  }

  /// Fast AABB check for whether [stroke] could possibly intersect [box].
  bool _strokeIntersectsBox(Stroke stroke, Rect box) {
    final bounds = CanvasPainter.strokeBounds(stroke);
    return !bounds.isEmpty && bounds.overlaps(box);
  }

  /// Zero-lag single-pass O(K) swept-segment eraser with per-page notification
  /// and fast AABB pre-filtering: skips non-overlapping strokes cleanly without
  /// repainting neighboring pages or sub-stepping repeatedly across every stroke.
  void _eraseAlongSegment(NotePage page, Offset from, Offset to) {
    final NotePage livePage = _latestPage(page);
    if (_workingEraseStrokes == null || _workingErasePageId != livePage.id) {
      _workingErasePageId = livePage.id;
      _workingEraseStrokes = List<Stroke>.from(livePage.strokes);
    }
    final working = _workingEraseStrokes!;
    final double eraserRadius = _eraserRadius.clamp(5.0, 35.0);
    final double pad = eraserRadius + 20.0;
    final Rect sweepBox = Rect.fromLTRB(
      math.min(from.dx, to.dx) - pad,
      math.min(from.dy, to.dy) - pad,
      math.max(from.dx, to.dx) + pad,
      math.max(from.dy, to.dy) + pad,
    );

    bool changedAny = false;
    List<Stroke>? nextStrokes;
    for (int i = 0; i < working.length; i++) {
      final s = working[i];
      if (!_strokeIntersectsBox(s, sweepBox)) {
        nextStrokes?.add(s);
        continue;
      }
      if (_eraserMode == EraserMode.stroke) {
        if (StrokeEngine.hitTestStrokeSegment(
          s,
          from,
          to,
          tolerance: eraserRadius,
        )) {
          if (nextStrokes == null) {
            nextStrokes = List<Stroke>.from(working.sublist(0, i));
          }
          changedAny = true;
        } else {
          nextStrokes?.add(s);
        }
      } else {
        final split = StrokeEngine.precisionEraseStrokeAlongSegment(
          s,
          from,
          to,
          eraserRadius,
          idGenerator: _uuid.v4,
        );
        if (split.length != 1 || !identical(split.first, s)) {
          if (nextStrokes == null) {
            nextStrokes = List<Stroke>.from(working.sublist(0, i));
          }
          changedAny = true;
          nextStrokes.addAll(split);
        } else {
          nextStrokes?.add(s);
        }
      }
    }

    if (changedAny && nextStrokes != null) {
      _workingEraseStrokes = nextStrokes;
      _eraserChangedPage = true;
      _erasingNotifierForPage(page.id).value = (
        pageId: page.id,
        strokes: nextStrokes,
      );
    }
  }

  // ===========================================================================
  // TEXT, IMAGE, STENCIL & CHEMISTRY HUB INTEGRATION
  // ===========================================================================

  Future<void> _createTextElementAt(
    NotePage page,
    Offset pos, {
    String initialText = '',
  }) async {
    final newText = TextElement(
      id: _uuid.v4(),
      x: (pos.dx - 110).clamp(16.0, 560.0),
      y: (pos.dy - 24).clamp(16.0, 1020.0),
      width: 240.0,
      height: 68.0,
      text: initialText,
      fontSize: 18.0,
      // ignore: deprecated_member_use
      colorValue: _penColor.value,
      zIndex: DateTime.now().millisecondsSinceEpoch,
    );
    await _commitPage(
      page.copyWith(textElements: [...page.textElements, newText]),
      undoSnapshot: page,
    );
    _startEditingText(newText);
  }

  void _startEditingText(TextElement element) {
    _commitActiveTextEdit();
    _activeTextController?.dispose();
    _activeTextFocusNode?.dispose();
    _activeTextController = TextEditingController(text: element.text);
    _activeTextFocusNode = FocusNode();
    setState(() {
      _selectedTextId = element.id;
      _editingTextId = element.id;
      _selectedImageId = null;
      _selectedStencilId = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _activeTextFocusNode?.requestFocus();
    });
  }

  void _commitActiveTextEdit() {
    if (_editingTextId == null || _activeTextController == null) return;
    final notebook = _getNotebook(context, listen: false);
    final page = _getCurrentPage(notebook);
    if (page == null) return;

    final id = _editingTextId!;
    final newTextVal = _activeTextController!.text;
    _editingTextId = null;

    final updatedTexts = page.textElements
        .map((t) => t.id == id ? t.copyWith(text: newTextVal) : t)
        .toList();

    context.read<AppState>().updatePage(
          _activeNotebookId,
          page.copyWith(textElements: updatedTexts, updatedAt: DateTime.now()),
        );
  }

  void _insertSymbolFromChemistryHub(NotePage page, String symbol) {
    final ctrl = _activeTextController;
    if (_editingTextId != null && ctrl != null) {
      final sel = ctrl.selection;
      final text = ctrl.text;
      final start = sel.isValid ? sel.start : text.length;
      final end = sel.isValid ? sel.end : text.length;
      final next = text.replaceRange(start, end, symbol);
      ctrl.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: start + symbol.length),
      );
      return;
    }
    _insertTextFromChemistryHub(page, symbol);
  }

  /// Resolves the exact page currently centered in the viewport from live transform state.
  ({NotePage page, int index}) _resolveVisiblePage(Notebook notebook) {
    if (notebook.pages.isEmpty) {
      throw StateError('Notebook has no pages');
    }
    if (notebook.pages.length == 1 ||
        notebook.isWhiteboard ||
        notebook.pages.first.isInfiniteWhiteboard ||
        !_useVerticalScroll(_appStateRef, notebook) ||
        _editorViewportSize.height <= 0) {
      final int idx = _currentPageIndex.clamp(0, notebook.pages.length - 1);
      return (page: notebook.pages[idx], index: idx);
    }
    _ensureVerticalLayoutCache(notebook);
    final m = _transformController.value;
    final double scale = m.getMaxScaleOnAxis().clamp(0.35, 4.0);
    final double ty = m.getTranslation().y;
    final double centerContentY = (-ty + _editorViewportSize.height * 0.45) / scale;
    int visibleIdx = 0;
    if (_cachedPageTops.length > 1) {
      int lo = 0;
      int hi = _cachedPageTops.length - 1;
      while (lo < hi) {
        final mid = (lo + hi + 1) >> 1;
        if (_cachedPageTops[mid] < centerContentY) {
          lo = mid;
        } else {
          hi = mid - 1;
        }
      }
      visibleIdx = lo.clamp(0, notebook.pages.length - 1);
    }
    if (visibleIdx != _currentPageIndex) {
      _syncCurrentPageIndex(visibleIdx);
    }
    return (page: notebook.pages[visibleIdx], index: visibleIdx);
  }

  /// Computes the local `(x, y)` coordinates on [page] (at [pageIdx])
  /// corresponding to the center of the currently visible editor viewport!
  Offset _visibleCenterOnPage(NotePage page, int pageIdx) {
    final pageSize = PaperMetrics.pageSize(
      isLandscape: page.isLandscape,
      isInfiniteWhiteboard: page.isInfiniteWhiteboard,
    );
    final viewportCenter = Offset(
      _editorViewportSize.width * 0.5,
      _editorViewportSize.height * 0.5,
    );

    if (page.isInfiniteWhiteboard) {
      final inv = Matrix4.tryInvert(_whiteboardTransformController.value);
      if (inv != null) {
        final pt = MatrixUtils.transformPoint(inv, viewportCenter);
        return Offset(
          pt.dx.clamp(120.0, pageSize.width - 120.0),
          pt.dy.clamp(120.0, pageSize.height - 120.0),
        );
      }
      return PaperMetrics.whiteboardCenter;
    }

    final inv = Matrix4.tryInvert(_transformController.value);
    if (inv != null) {
      final scenePt = MatrixUtils.transformPoint(inv, viewportCenter);
      final notebook = _getNotebook(context, listen: false);
      // In continuous vertical layout, accumulate Y offset of preceding pages + 14px gaps + 18px top padding
      double pageTopY = 18.0;
      if (notebook != null &&
          _useVerticalScroll(context.read<AppState>(), notebook)) {
        for (int i = 0; i < pageIdx && i < notebook.pages.length; i++) {
          final p = notebook.pages[i];
          pageTopY += PaperMetrics.pageSize(isLandscape: p.isLandscape).height +
              14.0;
        }
      }
      // Horizontal padding is 24.0 in the vertical Column
      final localX = (scenePt.dx - 24.0).clamp(90.0, pageSize.width - 90.0);
      final localY =
          (scenePt.dy - pageTopY).clamp(90.0, pageSize.height - 90.0);
      return Offset(localX, localY);
    }

    return Offset(pageSize.width * 0.5, pageSize.height * 0.4);
  }

  Future<void> _insertTextFromChemistryHub(NotePage page, String text) async {
    final center = _visibleCenterOnPage(page, _currentPageIndex);
    final element = TextElement(
      id: _uuid.v4(),
      x: (center.dx - 140).clamp(16.0, 5600.0),
      y: (center.dy - 42).clamp(16.0, 5600.0),
      width: 280.0,
      height: 84.0,
      text: text,
      fontSize: 17.0,
      // ignore: deprecated_member_use
      colorValue: _penColor.value,
      zIndex: DateTime.now().millisecondsSinceEpoch,
    );
    await _commitPage(
      page.copyWith(textElements: [...page.textElements, element]),
      undoSnapshot: page,
    );
    setState(() {
      _selectedTextId = element.id;
      _activeTool = EditorTool.panZoom;
    });
  }

  Future<void> _insertStencilElement(NotePage page, String stencilId) async {
    final center = _visibleCenterOnPage(page, _currentPageIndex);
    final stencil = StencilElement(
      id: _uuid.v4(),
      stencilId: stencilId,
      x: (center.dx - 70).clamp(16.0, 5700.0),
      y: (center.dy - 70).clamp(16.0, 5700.0),
      width: 140.0,
      height: 140.0,
      rotation: 0.0,
      // ignore: deprecated_member_use
      colorValue: _penColor.value,
      strokeWidth: 2.2,
      zIndex: DateTime.now().millisecondsSinceEpoch,
    );
    await _commitPage(
      page.copyWith(stencilElements: [...page.stencilElements, stencil]),
      undoSnapshot: page,
    );
    setState(() {
      _selectedStencilId = stencil.id;
      _selectedTextId = null;
      _selectedImageId = null;
      _activeTool = EditorTool.panZoom;
    });
  }

  Future<void> _insertSavedImagePath(NotePage page, String savedPath) async {
    ui.Image? decoded = _elementImageCache[savedPath];
    if (decoded == null) {
      try {
        final file = File(savedPath);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          final codec = await ui.instantiateImageCodec(
            bytes,
            targetWidth: bytes.length > 400 * 1024 ? 1600 : null,
          );
          final ui.Image imgFrame;
          try {
            final frame = await codec.getNextFrame();
            imgFrame = frame.image;
          } finally {
            codec.dispose();
          }
          if (mounted) {
            decoded = imgFrame;
            _elementImageCache[savedPath] = decoded;
          } else {
            imgFrame.dispose();
            return;
          }
        }
      } catch (_) {}
    }
    _ensureElementImageLoaded(savedPath);
    if (!mounted) return;
    context.read<AppState>().addRecentImagePath(savedPath, notify: false);
    double w = 280.0;
    double h = 220.0;
    if (decoded != null && decoded.width > 0 && decoded.height > 0) {
      final double natW = decoded.width.toDouble();
      final double natH = decoded.height.toDouble();
      final double ratio = natW / natH;
      const double maxDim = 340.0;
      if (ratio >= 1.0) {
        w = maxDim;
        h = (maxDim / ratio).clamp(48.0, 520.0);
      } else {
        h = maxDim;
        w = (maxDim * ratio).clamp(48.0, 520.0);
      }
    }
    final liveNb = _getNotebook(context, listen: false);
    final resolved = (liveNb != null && liveNb.pages.isNotEmpty)
        ? _resolveVisiblePage(liveNb)
        : (page: page, index: _currentPageIndex);
    final livePage = resolved.page;
    final center = _visibleCenterOnPage(livePage, resolved.index);
    final imgEl = ImageElement(
      id: _uuid.v4(),
      x: (center.dx - w * 0.5).clamp(16.0, 5600.0),
      y: (center.dy - h * 0.5).clamp(16.0, 5600.0),
      width: w,
      height: h,
      rotation: 0.0,
      filePath: savedPath,
      zIndex: DateTime.now().millisecondsSinceEpoch,
    );
    _activeTool = EditorTool.image;
    _selectedImageId = imgEl.id;
    _croppingImageId = null;
    _cropDraftNotifier.value = null;
    _selectedTextId = null;
    _selectedStencilId = null;
    await _commitPage(
      livePage.copyWith(imageElements: [...livePage.imageElements, imgEl]),
      undoSnapshot: livePage,
      blockTwoFingerUndo: true,
    );
  }

  void _handleImageToolButtonTap(NotePage page) {
    _commitActiveTextEdit();
    final liveNb = _getNotebook(context, listen: false);
    final targetPage = (liveNb != null && liveNb.pages.isNotEmpty)
        ? _resolveVisiblePage(liveNb).page
        : page;
    if (_activeTool != EditorTool.image) {
      setState(() {
        _activeTool = EditorTool.image;
        _lassoController.clear();
      });
      if (targetPage.imageElements.isEmpty) {
        _showImageInsertOptions(targetPage);
      }
    } else {
      _showImageInsertOptions(targetPage);
    }
  }

  List<({String thumbPath, DeviceRecentImage? deviceItem, String? localPath})>
      _buildRecentImageGridItems(
    List<DeviceRecentImage> deviceRecents,
    AppState appState,
  ) {
    final gridItems =
        <({String thumbPath, DeviceRecentImage? deviceItem, String? localPath})>[
      for (final d in deviceRecents)
        (thumbPath: d.thumbPath, deviceItem: d, localPath: null),
    ];
    for (final p in [...appState.recentImagePaths, ...appState.customStickers]) {
      if (gridItems.length >= 24) break;
      if (!gridItems.any((g) => g.localPath == p || g.thumbPath == p)) {
        gridItems.add((thumbPath: p, deviceItem: null, localPath: p));
      }
    }
    return gridItems;
  }

  Future<void> _showImageInsertOptions(NotePage page) async {
    final appState = context.read<AppState>();
    final liveNb = _getNotebook(context, listen: false);
    final targetPage = (liveNb != null && liveNb.pages.isNotEmpty)
        ? _resolveVisiblePage(liveNb).page
        : page;

    // Suspend native palm shield while picker bottom sheet is open so finger
    // taps on thumbnails never get dropped right after writing with M-Pencil 3.
    unawaited(
      HardwareService.instance.setEditorPalmShield(
        enabled: false,
        stylusPanMode: false,
      ),
    );

    final initialItems = _buildRecentImageGridItems(
      _cachedDeviceRecentImages,
      appState,
    );
    final itemsNotifier = ValueNotifier<
        List<
            ({
              String thumbPath,
              DeviceRecentImage? deviceItem,
              String? localPath,
            })>>(initialItems);
    final loadingNotifier =
        ValueNotifier<bool>(_cachedDeviceRecentImages.isEmpty);
    bool sheetClosed = false;

    unawaited(
      HardwareService.instance.getDeviceRecentImages(limit: 24).then((fresh) {
        _cachedDeviceRecentImages = fresh;
        if (!sheetClosed && mounted) {
          itemsNotifier.value = _buildRecentImageGridItems(fresh, appState);
          loadingNotifier.value = false;
        }
      }).catchError((_) {
        if (!sheetClosed && mounted) {
          loadingNotifier.value = false;
        }
      }),
    );

    final mq = MediaQuery.of(context);
    final double sheetMaxWidth = math.min(mq.size.width * 0.90, 920.0);
    final double gridMaxHeight = math.min(mq.size.height * 0.66, 510.0);
    final int crossAxisCount = sheetMaxWidth >= 600 ? 4 : 3;
    final gridScrollController = ScrollController();

    Object? selected;
    try {
      selected = await showModalBottomSheet<Object>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        constraints: BoxConstraints(maxWidth: sheetMaxWidth),
        builder: (ctx) {
          final theme = Theme.of(ctx);
          final isDark = theme.brightness == Brightness.dark;
          final Color mutedColor = theme.colorScheme.onSurfaceVariant;
          final Color tileBg = isDark
              ? Colors.white.withAlpha(12)
              : Colors.black.withAlpha(10);
          final Color tileBorder = isDark
              ? Colors.white.withAlpha(34)
              : Colors.black.withAlpha(24);
          final Color badgeBg = isDark
              ? Colors.white.withAlpha(22)
              : theme.colorScheme.primaryContainer.withAlpha(150);
          final Color badgeFg =
              isDark ? Colors.white70 : theme.colorScheme.onPrimaryContainer;
          bool hasPopped = false;

          void popWithSelection(Object value) {
            if (hasPopped || !ctx.mounted) return;
            hasPopped = true;
            Navigator.pop(ctx, value);
          }

          Future<void> openPreview(
            ({
              String thumbPath,
              DeviceRecentImage? deviceItem,
              String? localPath,
            }) item,
          ) async {
            final shouldInsert = await _showRecentImagePreviewDialog(ctx, item);
            if (shouldInsert) {
              popWithSelection(item);
            }
          }

          final Widget actionButtons = Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: () => popWithSelection('camera'),
                icon: const Icon(Icons.camera_alt_outlined, size: 17),
                label: const Text('Chụp ảnh'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: () => popWithSelection('gallery'),
                icon: const Icon(Icons.photo_library_outlined, size: 17),
                label: const Text('Bộ sưu tập'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          );

          return AnimatedBuilder(
            animation: Listenable.merge([itemsNotifier, loadingNotifier]),
            builder: (_, __) {
              final gridItems = itemsNotifier.value;
              final bool isLoading = loadingNotifier.value;

              final Widget headerText = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Ảnh gần đây',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (gridItems.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: badgeBg,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${gridItems.length} ảnh',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: badgeFg,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Chạm để chèn ngay • Nhấn kính lúp hoặc giữ để xem rõ trước',
                    style: TextStyle(fontSize: 11.5, color: mutedColor),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              );

              return SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (sheetMaxWidth >= 560)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(child: headerText),
                            const SizedBox(width: 12),
                            actionButtons,
                          ],
                        )
                      else
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            headerText,
                            const SizedBox(height: 10),
                            actionButtons,
                          ],
                        ),
                      const SizedBox(height: 12),
                      if (gridItems.isNotEmpty)
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: gridMaxHeight),
                          child: Scrollbar(
                            controller: gridScrollController,
                            thumbVisibility:
                                gridItems.length > crossAxisCount * 2,
                            child: GridView.builder(
                              controller: gridScrollController,
                              shrinkWrap: true,
                              physics: const BouncingScrollPhysics(),
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: crossAxisCount,
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 10,
                                childAspectRatio: 1.32,
                              ),
                              itemCount: gridItems.length,
                              itemBuilder: (c, i) {
                                final item = gridItems[i];
                                return Material(
                                  color: tileBg,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(11),
                                    side: BorderSide(color: tileBorder),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () => popWithSelection(item),
                                    onLongPress: () => openPreview(item),
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        if (item.thumbPath.isNotEmpty)
                                          Image.file(
                                            File(item.thumbPath),
                                            fit: BoxFit.cover,
                                            cacheWidth: 320,
                                            gaplessPlayback: true,
                                            errorBuilder: (_, __, ___) => Icon(
                                              Icons.image_outlined,
                                              color: mutedColor,
                                            ),
                                          )
                                        else
                                          Icon(
                                            Icons.image_outlined,
                                            color: mutedColor,
                                          ),
                                        Positioned(
                                          top: 6,
                                          right: 6,
                                          child: Material(
                                            color: const Color(0xB814171F),
                                            shape: const CircleBorder(),
                                            child: InkWell(
                                              customBorder: const CircleBorder(),
                                              onTap: () => openPreview(item),
                                              child: const SizedBox(
                                                width: 28,
                                                height: 28,
                                                child: Icon(
                                                  Icons.zoom_in_rounded,
                                                  size: 16,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        )
                      else if (isLoading)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 28),
                          child: Center(
                            child: SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2.2),
                            ),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          child: Center(
                            child: Text(
                              'Chưa có ảnh gần đây. Chọn Chụp ảnh hoặc Bộ sưu tập ở góc trên.',
                              style: TextStyle(fontSize: 13, color: mutedColor),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      );
    } finally {
      sheetClosed = true;
      gridScrollController.dispose();
      itemsNotifier.dispose();
      loadingNotifier.dispose();
      _lastNativePalmShieldEnabled = null;
      if (mounted) {
        _syncNativePalmShieldIfChanged(_appStateRef);
      }
    }
    if (selected == null || !mounted) return;

    if (selected is ({String thumbPath, DeviceRecentImage? deviceItem, String? localPath})) {
      if (selected.deviceItem != null) {
        final rootDir = await appState.storage.getRootDirectory();
        final imgDir = Directory('${rootDir.path}${Platform.pathSeparator}images');
        if (!await imgDir.exists()) {
          await imgDir.create(recursive: true);
        }
        final destPath =
            '${imgDir.path}${Platform.pathSeparator}${_uuid.v4()}.jpg';
        final copied = await HardwareService.instance.copyUriToFile(
          selected.deviceItem!.uri,
          destPath,
        );
        final finalPath = copied ??
            (selected.deviceItem!.filePath.isNotEmpty
                ? selected.deviceItem!.filePath
                : selected.deviceItem!.thumbPath);
        if (mounted && finalPath.isNotEmpty) {
          await _insertSavedImagePath(targetPage, finalPath);
        }
      } else if (selected.localPath != null) {
        await _insertSavedImagePath(targetPage, selected.localPath!);
      }
      return;
    }

    final source =
        selected == 'camera' ? ImageSource.camera : ImageSource.gallery;
    try {
      // Never downscale on import: keep full original resolution for crisp cropping!
      String? pickedPath;
      if (source == ImageSource.gallery) {
        pickedPath = await HardwareService.instance.pickImageFromSystemGallery();
      }
      if (pickedPath == null) {
        final picked = await _imagePicker.pickImage(source: source);
        pickedPath = picked?.path;
      }
      if (pickedPath == null || !mounted) return;

      final savedPath = await appState.storage.saveImportedFile(
        File(pickedPath),
        subfolder: 'images',
      );
      await _insertSavedImagePath(targetPage, savedPath);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không thể chèn ảnh: $e')),
        );
      }
    }
  }

  Future<bool> _showRecentImagePreviewDialog(
    BuildContext sheetCtx,
    ({
      String thumbPath,
      DeviceRecentImage? deviceItem,
      String? localPath,
    }) item,
  ) async {
    final mq = MediaQuery.of(sheetCtx);
    final String initialPath =
        (item.localPath != null && File(item.localPath!).existsSync())
            ? item.localPath!
            : item.thumbPath;
    final String tempPath =
        '${Directory.systemTemp.path}${Platform.pathSeparator}chemnote_preview_${_uuid.v4()}.jpg';
    bool startedLoad = false;
    bool loadingFull = item.deviceItem != null;
    bool dialogClosed = false;
    String? fullResPath;

    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: sheetCtx,
        builder: (dialogCtx) => StatefulBuilder(
          builder: (dCtx, setDialogState) {
            if (!startedLoad && item.deviceItem != null) {
              startedLoad = true;
              unawaited(
                HardwareService.instance
                    .copyUriToFile(item.deviceItem!.uri, tempPath)
                    .then((copied) {
                  if (dialogClosed) {
                    if (copied != null) {
                      final orphan = File(copied);
                      if (orphan.existsSync()) {
                        try {
                          orphan.deleteSync();
                        } catch (_) {}
                      }
                    }
                    return;
                  }
                  if (!dCtx.mounted) return;
                  setDialogState(() {
                    loadingFull = false;
                    if (copied != null && File(copied).existsSync()) {
                      fullResPath = copied;
                    }
                  });
                }).catchError((_) {
                  if (!dialogClosed && dCtx.mounted) {
                    setDialogState(() => loadingFull = false);
                  }
                }),
              );
            }

            final String activePath = fullResPath ?? initialPath;
            final activeFile = File(activePath);

            return Dialog(
              backgroundColor: const Color(0xFF151821),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 20,
                vertical: 20,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 860,
                  maxHeight: mq.size.height * 0.86,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.photo_outlined,
                            size: 18,
                            color: Colors.white70,
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            'Xem trước ảnh',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (loadingFull) ...[
                            const SizedBox(width: 10),
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                          const Spacer(),
                          IconButton(
                            onPressed: () => Navigator.pop(dCtx, false),
                            icon: const Icon(
                              Icons.close_rounded,
                              color: Colors.white70,
                            ),
                            tooltip: 'Đóng',
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: Container(
                        width: double.infinity,
                        color: Colors.black87,
                        child: InteractiveViewer(
                          minScale: 1.0,
                          maxScale: 4.0,
                          child: Center(
                            child: activeFile.existsSync()
                                ? Image.file(activeFile, fit: BoxFit.contain)
                                : const Icon(
                                    Icons.image_outlined,
                                    size: 52,
                                    color: Colors.white54,
                                  ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Chụm 2 ngón để phóng to kiểm tra chữ trước khi chèn',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.white.withAlpha(165),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 10),
                          TextButton(
                            onPressed: () => Navigator.pop(dCtx, false),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white70,
                            ),
                            child: const Text('Quay lại'),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: () => Navigator.pop(dCtx, true),
                            icon: const Icon(
                              Icons.add_photo_alternate_outlined,
                              size: 18,
                            ),
                            label: const Text('Chèn vào trang'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    } finally {
      dialogClosed = true;
      final String cleanupPath = fullResPath ?? tempPath;
      final cleanupFile = File(cleanupPath);
      if (cleanupFile.existsSync()) {
        try {
          cleanupFile.deleteSync();
        } catch (_) {}
      }
    }

    return confirmed == true;
  }

  bool _isPdfBackedPage(NotePage page) =>
      page.pdfBackgroundPath != null && page.pdfBackgroundPath!.isNotEmpty;

  Future<void> _handleInsertAction(
    InsertMenuAction action,
    Notebook notebook,
    NotePage currentPage,
    int currentIdx,
  ) async {
    switch (action) {
      case InsertMenuAction.newPage:
        _pushNotebookPagesUndo(notebook);
        final bool fromPdf = _isPdfBackedPage(currentPage);
        await context.read<AppState>().addPage(
              notebook.id,
              templateType: fromPdf
                  ? notebook.defaultTemplate
                  : currentPage.templateType,
              paperColor: fromPdf
                  ? notebook.defaultPaperColor
                  : currentPage.paperColor,
              isLandscape: fromPdf
                  ? notebook.defaultOrientationLandscape
                  : currentPage.isLandscape,
              isInfiniteWhiteboard: false,
              insertAfterIndex: currentIdx,
            );
        if (mounted) {
          _jumpToPage(currentIdx + 1);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              duration: Duration(milliseconds: 1100),
              content: Text('Đã thêm trang mới ngay sau trang hiện tại'),
            ),
          );
        }
        break;
      case InsertMenuAction.newWhiteboard:
        _pushNotebookPagesUndo(notebook);
        final bool fromPdfWb = _isPdfBackedPage(currentPage);
        await context.read<AppState>().addPage(
              notebook.id,
              templateType: PaperTemplateType.dotted,
              paperColor: fromPdfWb
                  ? notebook.defaultPaperColor
                  : currentPage.paperColor,
              isInfiniteWhiteboard: true,
              insertAfterIndex: currentIdx,
            );
        if (mounted) {
          setState(() => _whiteboardCenteredOnce = false);
          _jumpToPage(currentIdx + 1);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              duration: Duration(milliseconds: 1200),
              content: Text('Đã thêm Bảng vô cực (6000 × 6000)'),
            ),
          );
        }
        break;
      case InsertMenuAction.stickyNote:
        await _addStickyNote(currentPage);
        break;
      case InsertMenuAction.attachment:
        await _pickAndInsertAttachment(currentPage);
        break;
      case InsertMenuAction.image:
        await _showImageInsertOptions(currentPage);
        break;
      case InsertMenuAction.pdf:
        await _handleImportPdf(notebook);
        break;
      case InsertMenuAction.docPpt:
        await _handleImportDocxOrAttachment(notebook, currentPage);
        break;
    }
  }

  Future<void> _pickAndInsertAttachment(
    NotePage page, {
    List<String>? allowedExtensions,
    String emptyLabel = 'tệp đính kèm',
  }) async {
    try {
      String pickedName = 'file';
      String savedPath = '';
      int pickedSize = 0;

      final initialDir = context.read<AppState>().defaultImportDirectory;
      final nativePick = await HardwareService.instance.pickDocumentFile(
        allowedExtensions: allowedExtensions ?? const <String>[],
        initialDirectory: initialDir,
      );
      if (nativePick.handled) {
        final f = nativePick.file;
        if (f == null || !mounted) return;
        pickedName = f.name;
        savedPath = f.path;
        pickedSize = f.size;
      } else {
        final res = await FilePicker.platform.pickFiles(
          type: allowedExtensions != null ? FileType.custom : FileType.any,
          allowedExtensions: allowedExtensions,
          initialDirectory: initialDir,
        );
        if (res == null || res.files.isEmpty || !mounted) return;
        final picked = res.files.first;
        pickedName = picked.name;
        savedPath = picked.path ?? '';
        pickedSize = picked.size;
      }

      if (savedPath.isNotEmpty && File(savedPath).existsSync()) {
        savedPath = await context.read<AppState>().storage.saveImportedFile(
              File(savedPath),
              subfolder: 'attachments',
            );
      }
      final ext = (pickedName.contains('.')
              ? pickedName.split('.').last
              : 'FILE')
          .toUpperCase();
      final pageSize = PaperMetrics.pageSize(isLandscape: page.isLandscape);
      final attachment = AttachmentElement(
        id: _uuid.v4(),
        x: (pageSize.width - 260) * 0.5,
        y: (pageSize.height - 64) * 0.35,
        width: 260.0,
        height: 64.0,
        fileName: pickedName,
        filePath: savedPath,
        fileExtension: ext,
        fileSizeBytes: pickedSize,
      );
      await _commitPage(
        page.copyWith(
          attachmentElements: [...page.attachmentElements, attachment],
        ),
        undoSnapshot: page,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã đính kèm $emptyLabel: $pickedName')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không thể đính kèm tệp: $e')),
        );
      }
    }
  }

  Future<void> _openImageCrop(
    NotePage page,
    ImageElement img,
    ImageCropMode mode,
  ) async {
    final uiImg = _elementImageCache[img.filePath];
    if (uiImg == null) {
      _ensureElementImageLoaded(img.filePath);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đang tải ảnh gốc độ phân giải cao...')),
      );
      return;
    }
    final result = await ImageCropDialog.show(
      context,
      image: uiImg,
      initialMode: mode,
      initialCropLeft: img.cropLeft,
      initialCropTop: img.cropTop,
      initialCropRight: img.cropRight,
      initialCropBottom: img.cropBottom,
      initialFreehandPath: img.freehandClipPath,
    );
    if (result == null || !mounted) return;

    // Preserve natural aspect ratio of the cropped region
    final croppedPixelW =
        math.max(1.0, (result.cropRight - result.cropLeft) * uiImg.width);
    final croppedPixelH =
        math.max(1.0, (result.cropBottom - result.cropTop) * uiImg.height);
    final newAspect = croppedPixelW / croppedPixelH;
    final newHeight = (img.width / newAspect).clamp(32.0, 520.0);

    final updated = page.imageElements.map((e) {
      if (e.id != img.id) return e;
      return e.copyWith(
        height: newHeight,
        cropLeft: result.cropLeft,
        cropTop: result.cropTop,
        cropRight: result.cropRight,
        cropBottom: result.cropBottom,
        freehandClipPath: result.freehandClipPath,
      );
    }).toList();
    await _commitPage(
      page.copyWith(imageElements: updated),
      undoSnapshot: page,
    );
  }

  void _openChemistryHub(NotePage page) {
    _commitActiveTextEdit();
    unawaited(
      HardwareService.instance.setEditorPalmShield(
        enabled: false,
        stylusPanMode: false,
      ),
    );
    ChemistryHubSheet.show(
      context,
      onInsertStencil: (stencilId) => _insertStencilElement(page, stencilId),
      onInsertText: (text) => _insertTextFromChemistryHub(page, text),
      onInsertSymbol: (sym) => _insertSymbolFromChemistryHub(page, sym),
    ).whenComplete(() {
      _lastNativePalmShieldEnabled = null;
      if (mounted) {
        _syncNativePalmShieldIfChanged(_appStateRef);
      }
    });
  }

  void _openQuickStencilPicker(NotePage page) {
    _commitActiveTextEdit();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetCtx) {
        return FractionallySizedBox(
          heightFactor: 0.72,
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Row(
                  children: [
                    Icon(Icons.biotech_outlined),
                    SizedBox(width: 8),
                    Text(
                      'Khuôn Hóa học & Dụng cụ thí nghiệm',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: StencilPickerSheet(
                  previewColor: _penColor,
                  onSelectStencil: (stencilId) {
                    Navigator.of(sheetCtx).pop();
                    _insertStencilElement(page, stencilId);
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _handleImportDocxOrAttachment(
    Notebook notebook,
    NotePage currentPage,
  ) async {
    try {
      String pickedName = 'file';
      String savedPath = '';
      int pickedSize = 0;

      final initialDir = context.read<AppState>().defaultImportDirectory;
      final nativePick = await HardwareService.instance.pickDocumentFile(
        allowedExtensions: const ['doc', 'docx', 'ppt', 'pptx'],
        initialDirectory: initialDir,
      );
      if (nativePick.handled) {
        final f = nativePick.file;
        if (f == null || !mounted) return;
        pickedName = f.name;
        savedPath = f.path;
        pickedSize = f.size;
      } else {
        final res = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['doc', 'docx', 'ppt', 'pptx'],
          initialDirectory: initialDir,
        );
        if (res == null || res.files.isEmpty || !mounted) return;
        final picked = res.files.first;
        pickedName = picked.name;
        savedPath = picked.path ?? '';
        pickedSize = picked.size;
      }

      final ext = (pickedName.contains('.')
              ? pickedName.split('.').last
              : '')
          .toLowerCase();

      if (ext == 'docx' &&
          savedPath.isNotEmpty &&
          File(savedPath).existsSync()) {
        await _runImportWithProgress(
          title: 'Đang nhập tài liệu Word (.docx)',
          notebook: notebook,
          task: (onProgress) => _pdfImportService.importDocxFile(
            File(savedPath),
            startIndex: notebook.pages.length,
            onProgress: onProgress,
          ),
        );
        return;
      }

      // Graceful attachment fallback for legacy binary .doc / .ppt / .pptx
      if (savedPath.isNotEmpty && File(savedPath).existsSync()) {
        savedPath = await context.read<AppState>().storage.saveImportedFile(
              File(savedPath),
              subfolder: 'attachments',
            );
      }
      final pageSize =
          PaperMetrics.pageSize(isLandscape: currentPage.isLandscape);
      final attachment = AttachmentElement(
        id: _uuid.v4(),
        x: (pageSize.width - 260) * 0.5,
        y: (pageSize.height - 64) * 0.35,
        width: 260.0,
        height: 64.0,
        fileName: pickedName,
        filePath: savedPath,
        fileExtension: ext.toUpperCase(),
        fileSizeBytes: pickedSize,
      );
      await _commitPage(
        currentPage.copyWith(
          attachmentElements: [...currentPage.attachmentElements, attachment],
        ),
        undoSnapshot: currentPage,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi nhập tài liệu: $e')),
        );
      }
    }
  }

  Future<void> _runImportWithProgress({
    required String title,
    required Notebook notebook,
    required Future<PdfImportResult?> Function(PdfImportProgressCallback onProgress)
        task,
  }) async {
    final appState = context.read<AppState>();
    // Flush any pending deferred saves & viewport timers BEFORE picking/rendering
    // so no stale timer can fire later and overwrite the freshly imported pages.
    _saveCurrentViewportState(flushImmediately: true);
    await appState.flushPendingSaves();
    if (!mounted) return;

    final progressBar = PdfImportBottomProgressOverlay();
    try {
      final result = await task((current, total, stage) {
        if (!mounted) return;
        progressBar.show(context, title: title);
        progressBar.update(current, total, stage);
      });
      progressBar.hide();
      if (result == null || !mounted) return;

      final liveNb = appState.getNotebookById(notebook.id) ?? notebook;
      _pushNotebookPagesUndo(liveNb, blockTwoFingerUndo: true);
      final int firstNewIndex = liveNb.pages.length;
      final Notebook? updatedNb = await appState.appendPages(
        notebook.id,
        result.pages,
      );
      if (!mounted) return;
      final Notebook targetNb =
          updatedNb ?? appState.getNotebookById(notebook.id) ?? liveNb;
      final int safeJumpIdx = targetNb.pages.isEmpty
          ? 0
          : firstNewIndex.clamp(0, targetNb.pages.length - 1).toInt();
      // Jump FIRST so _currentPageIndex & _renderedWindowCenterNotifier point to
      // the newly imported PDF page before _prefetchNearbyPdfPages decodes it.
      _jumpToPage(safeJumpIdx);
      _prewarmActiveDrawingPage(targetNb, safeJumpIdx);
      _prefetchNearbyPdfPages(targetNb);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Đã nhập ${result.pages.length} trang từ "${result.sourceFileName}"',
          ),
        ),
      );
    } catch (e) {
      progressBar.hide();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi nhập tài liệu: $e')),
        );
      }
    } finally {
      progressBar.hide();
    }
  }

  Future<void> _handleImportPdf(Notebook notebook) async {
    final initialDir = context.read<AppState>().defaultImportDirectory;
    await _runImportWithProgress(
      title: 'Đang nhập tệp PDF',
      notebook: notebook,
      task: (onProgress) => _pdfImportService.pickAndImportPdf(
        startIndex: notebook.pages.length,
        initialDirectory: initialDir,
        onProgress: onProgress,
      ),
    );
  }

  Future<void> _handleCopyDrivePdfLink(Notebook notebook) async {
    final messenger = ScaffoldMessenger.of(context);
    final syncManager = context.read<SyncManager>();
    final hasCachedPdf = notebook.drivePdfFileId != null &&
        notebook.drivePdfFileId!.trim().isNotEmpty;

    if (!hasCachedPdf) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Đang tạo & tải PDF lên Google Drive để lấy link...'),
          duration: Duration(seconds: 3),
        ),
      );
    }

    try {
      final url = await syncManager.getOrUploadNotebookPdfDriveLink(notebook);
      await Clipboard.setData(ClipboardData(text: url));
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Đã sao chép link PDF Google Drive: $url'),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      final message =
          e is StateError ? e.message : 'Không lấy được link PDF: $e';
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _handleExportPdf(Notebook notebook) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('Xuất sổ tay ra PDF',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('Nền giấy, nét viết tay, công thức & khuôn Hóa'),
            ),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: const Text('Xuất & Chia sẻ tệp PDF'),
              onTap: () => Navigator.pop(ctx, 'share'),
            ),
            ListTile(
              leading: const Icon(Icons.print_outlined),
              title: const Text('Xem trước & In PDF'),
              onTap: () => Navigator.pop(ctx, 'print'),
            ),
            ListTile(
              leading: const Icon(Icons.save_alt_rounded),
              title: const Text('Lưu PDF vào bộ nhớ máy'),
              onTap: () => Navigator.pop(ctx, 'save'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;

    setState(() => _isBusyPdf = true);
    final customDir = context.read<AppState>().pdfExportDirectory;
    final bool showProgressDialog = action == 'share' || action == 'save';
    final progressNotifier =
        ValueNotifier<({int current, int total, String stage})>((
      current: 0,
      total: math.max(1, notebook.pages.length),
      stage: 'Đang chuẩn bị xuất PDF...',
    ));
    bool dialogOpen = false;

    if (showProgressDialog && mounted) {
      dialogOpen = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogCtx) {
          final isDark = Theme.of(dialogCtx).brightness == Brightness.dark;
          final bg =
              isDark ? EditorColors.obsidianSurface : EditorColors.lightSurface;
          final fg =
              isDark ? Colors.white : EditorColors.lightTextPrimary;
          final sub =
              isDark ? Colors.white70 : EditorColors.lightTextMuted;
          return PopScope(
            canPop: false,
            child: AlertDialog(
              backgroundColor: bg,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(
                  color: isDark ? Colors.white12 : Colors.black12,
                ),
              ),
              contentPadding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
              content: ValueListenableBuilder<
                  ({int current, int total, String stage})>(
                valueListenable: progressNotifier,
                builder: (_, state, __) {
                  final double ratio = state.total > 0
                      ? (state.current / state.total).clamp(0.0, 1.0)
                      : 0.0;
                  final int pct = (ratio * 100).round();
                  return SizedBox(
                    width: 310,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.picture_as_pdf_rounded,
                              color: EditorColors.activeBlue,
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                action == 'share'
                                    ? 'Đang tạo & chia sẻ PDF'
                                    : 'Đang xuất tệp PDF',
                                style: TextStyle(
                                  color: fg,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              '$pct%',
                              style: const TextStyle(
                                color: EditorColors.activeBlue,
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: state.current == 0 ? null : ratio,
                            minHeight: 7,
                            backgroundColor: isDark
                                ? Colors.white12
                                : const Color(0xFFE2E8F0),
                            valueColor: const AlwaysStoppedAnimation<Color>(
                              EditorColors.activeBlue,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          state.stage,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: sub, fontSize: 12.5),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          );
        },
      );
    }

    void closeProgressDialog() {
      if (dialogOpen && mounted) {
        dialogOpen = false;
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    try {
      if (action == 'share') {
        await _pdfExportService.shareNotebookPdf(
          notebook,
          customDirectory: customDir,
          onProgress: (current, total, stage) {
            progressNotifier.value = (
              current: current,
              total: total,
              stage: stage,
            );
          },
        );
        closeProgressDialog();
      } else if (action == 'print') {
        await _pdfExportService.printNotebookPdf(notebook);
      } else if (action == 'save') {
        final file = await _pdfExportService.exportNotebookToFile(
          notebook,
          customDirectory: customDir,
          onProgress: (current, total, stage) {
            progressNotifier.value = (
              current: current,
              total: total,
              stage: stage,
            );
          },
        );
        closeProgressDialog();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Đã lưu PDF tại: ${file.path}')),
          );
        }
      }
    } catch (e) {
      closeProgressDialog();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi xuất PDF: $e')),
        );
      }
    } finally {
      closeProgressDialog();
      progressNotifier.dispose();
      if (mounted) setState(() => _isBusyPdf = false);
    }
  }

  Future<void> _handleExportPagesAsImages(
    Notebook notebook,
    List<NotePage> pages,
  ) async {
    if (pages.isEmpty || !mounted) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                pages.length == 1
                    ? 'Xuất trang ${pages.first.index + 1} dưới dạng ảnh PNG'
                    : 'Xuất ${pages.length} trang dưới dạng ảnh PNG',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(
                'Độ phân giải cao kèm nền giấy, nét viết tay & chữ ký góc giấy xanh',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.save_alt_rounded),
              title: const Text('Lưu ảnh PNG vào máy (Thư viện ảnh)'),
              onTap: () => Navigator.pop(ctx, 'save'),
            ),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: const Text('Xuất & Chia sẻ ảnh PNG'),
              onTap: () => Navigator.pop(ctx, 'share'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;

    final customDir = context.read<AppState>().pdfExportDirectory;
    final progressNotifier =
        ValueNotifier<({int current, int total, String stage})>((
      current: 0,
      total: math.max(1, pages.length),
      stage: 'Đang chuẩn bị xuất ảnh PNG...',
    ));
    bool dialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        final isDark = Theme.of(dialogCtx).brightness == Brightness.dark;
        final bg =
            isDark ? EditorColors.obsidianSurface : EditorColors.lightSurface;
        final fg = isDark ? Colors.white : EditorColors.lightTextPrimary;
        final sub = isDark ? Colors.white70 : EditorColors.lightTextMuted;
        return PopScope(
          canPop: false,
          child: AlertDialog(
            backgroundColor: bg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(
                color: isDark ? Colors.white12 : Colors.black12,
              ),
            ),
            contentPadding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
            content: ValueListenableBuilder<
                ({int current, int total, String stage})>(
              valueListenable: progressNotifier,
              builder: (_, state, __) {
                final double ratio = state.total > 0
                    ? (state.current / state.total).clamp(0.0, 1.0)
                    : 0.0;
                final int pct = (ratio * 100).round();
                return SizedBox(
                  width: 310,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.image_outlined,
                            color: EditorColors.activeBlue,
                            size: 22,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              action == 'share'
                                  ? 'Đang tạo & chia sẻ ảnh PNG'
                                  : 'Đang xuất ảnh PNG',
                              style: TextStyle(
                                color: fg,
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            '$pct%',
                            style: const TextStyle(
                              color: EditorColors.activeBlue,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: state.current == 0 ? null : ratio,
                          minHeight: 7,
                          backgroundColor: isDark
                              ? Colors.white12
                              : const Color(0xFFE2E8F0),
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            EditorColors.activeBlue,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        state.stage,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: sub, fontSize: 12.5),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );

    void closeProgressDialog() {
      if (dialogOpen && mounted) {
        dialogOpen = false;
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    try {
      void updateProgress(int current, int total, String stage) {
        progressNotifier.value = (
          current: current,
          total: total,
          stage: stage,
        );
      }

      if (action == 'share') {
        await _pageImageExportService.sharePagesAsPngs(
          notebook: notebook,
          pages: pages,
          onProgress: updateProgress,
        );
        closeProgressDialog();
      } else {
        final saved = await _pageImageExportService.exportPagesToPngFiles(
          notebook: notebook,
          pages: pages,
          customDirectory: customDir,
          onProgress: updateProgress,
        );
        closeProgressDialog();
        if (mounted) {
          final String summary = saved.length == 1
              ? 'Đã lưu ảnh PNG tại: ${saved.first.path}'
              : 'Đã lưu ${saved.length} ảnh PNG vào: ${saved.first.parent.path}';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(summary)),
          );
        }
      }
    } catch (e) {
      closeProgressDialog();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi xuất ảnh PNG: $e')),
        );
      }
    } finally {
      closeProgressDialog();
      progressNotifier.dispose();
    }
  }

  void _stopScrollFling() {
    final bool wasActive = _scrollFlingTicker?.isActive ?? false;
    _scrollFlingTicker?.stop();
    _flingVx = 0.0;
    _flingVy = 0.0;
    _lastFlingElapsed = Duration.zero;
    _appStateRef.setViewportScrollingActive(false);
    if (wasActive && mounted) {
      final nb = _getNotebook(context, listen: false);
      if (nb != null) {
        _prefetchNearbyPdfPages(nb);
      }
      _drainPdfDecodeQueue();
    }
  }

  void _resetPanTracking() {
    _smartScrollTracker.reset();
  }

  ({bool hitX, bool hitY}) _applySmartScrollDelta(
    Notebook notebook,
    AppState appState,
    Size vpSize,
    double dx,
    double dy, {
    required bool isFling,
  }) {
    final m = _transformController.value;
    final double scale = m.getMaxScaleOnAxis().clamp(0.35, 4.0);
    final double curTx = m.getTranslation().x;
    final double curTy = m.getTranslation().y;
    final double contentH = _totalVerticalContentHeight(notebook);
    final double scaledH = contentH * scale;
    final double maxPageW = _maxVerticalPageWidth(notebook);
    final double scaledW = (maxPageW + 48.0) * scale;

    final double minTx = appState.freePaperMovement
        ? math.min(0.0, vpSize.width - scaledW) - 800.0
        : (scaledW <= vpSize.width
            ? (vpSize.width - scaledW) * 0.5
            : vpSize.width - scaledW);
    final double maxTx = appState.freePaperMovement
        ? 800.0
        : (scaledW <= vpSize.width ? (vpSize.width - scaledW) * 0.5 : 0.0);

    final double rawNextTx = (dx == 0.0 && appState.freePaperMovement)
        ? curTx
        : (curTx + dx);
    final double nextTx = rawNextTx.clamp(minTx, maxTx).toDouble();
    final bool hitX = (nextTx - rawNextTx).abs() > 0.01;

    final double minBaseTy = math.min(0.0, vpSize.height - scaledH);
    final double minTy = isFling
        ? (appState.freePaperMovement
            ? math.min(minBaseTy, curTy)
            : minBaseTy)
        : (appState.freePaperMovement ? minBaseTy - 800.0 : minBaseTy - 120.0);
    final double maxTy = isFling
        ? (appState.freePaperMovement ? math.max(0.0, curTy) : 0.0)
        : (appState.freePaperMovement ? 800.0 : 120.0);

    final double rawNextTy = curTy + dy;
    final double nextTy = rawNextTy.clamp(minTy, maxTy).toDouble();
    final bool hitY = (nextTy - rawNextTy).abs() > 0.01;

    _viewportDirty = true;
    _transformController.value = m.clone()
      ..setTranslationRaw(nextTx, nextTy, 0.0);
    _updatePullToAddProgress(
      notebook,
      vpSize,
      updatePullOverscroll: !isFling,
    );
    return (hitX: hitX, hitY: hitY);
  }

  void _startScrollFling(double vx, double vy) {
    _stopScrollFling();
    _appStateRef.setViewportScrollingActive(true);
    _flingVx = vx;
    _flingVy = vy;
    _lastFlingElapsed = Duration.zero;
    _flingFirstTick = true;
    _scrollFlingTicker ??= createTicker(_onScrollFlingTick);
    _scrollFlingTicker!.start();
  }

  void _onScrollFlingTick(Duration elapsed) {
    final double dt;
    if (_flingFirstTick) {
      _flingFirstTick = false;
      _lastFlingElapsed = elapsed;
      dt = elapsed.inMicroseconds > 0
          ? (elapsed.inMicroseconds / 1e6).clamp(0.004, 0.05)
          : (1.0 / 120.0);
    } else {
      dt = ((elapsed - _lastFlingElapsed).inMicroseconds / 1e6)
          .clamp(0.0, 0.05);
      _lastFlingElapsed = elapsed;
    }
    if (dt <= 0.0) return;

    if (!mounted ||
        _isStylusDown ||
        _isOverlayDragging ||
        _isDrawingPointerDown ||
        _activeTouchPointers.isNotEmpty) {
      _stopScrollFling();
      return;
    }

    final nb = _getNotebook(context, listen: false);
    if (nb == null || nb.isWhiteboard || _editorViewportSize.isEmpty) {
      _stopScrollFling();
      return;
    }

    final appState = _appStateRef;
    if (!_useVerticalScroll(appState, nb)) {
      _stopScrollFling();
      return;
    }

    final hit = _applySmartScrollDelta(
      nb,
      appState,
      _editorViewportSize,
      _flingVx * dt,
      _flingVy * dt,
      isFling: true,
    );

    final double decay = math.exp(-2.65 * dt);
    _flingVx = hit.hitX ? 0.0 : _flingVx * decay;
    _flingVy = hit.hitY ? 0.0 : _flingVy * decay;

    if (_flingVx.abs() < 18.0 && _flingVy.abs() < 18.0) {
      _stopScrollFling();
      if (_renderedWindowCenterNotifier.value != _currentPageIndex) {
        _renderedWindowCenterNotifier.value = _currentPageIndex;
      }
      _scheduleSaveViewportState();
    }
  }

  void _updatePullToAddProgress(
    Notebook notebook,
    Size viewportSize, {
    bool updatePullOverscroll = true,
  }) {
    if (notebook.pages.isEmpty || _isAddingPullPage) return;
    _ensureVerticalLayoutCache(notebook);
    final double totalContentHeight = _cachedTotalHeight;
    final m = _transformController.value;
    final scale = m.getMaxScaleOnAxis().clamp(0.35, 4.0);
    final ty = m.getTranslation().y;

    // Keep current page index in sync immediately using O(log N) binary search
    final double centerContentY = (-ty + viewportSize.height * 0.45) / scale;
    int visibleIdx = 0;
    if (_cachedPageTops.length > 1) {
      int lo = 0;
      int hi = _cachedPageTops.length - 1;
      while (lo < hi) {
        final mid = (lo + hi + 1) >> 1;
        if (_cachedPageTops[mid] < centerContentY) {
          lo = mid;
        } else {
          hi = mid - 1;
        }
      }
      visibleIdx = lo;
    }
    if (visibleIdx != _currentPageIndex) {
      _syncCurrentPageIndex(visibleIdx);
      final int windowThreshold =
          (_scrollFlingTicker?.isActive ?? false) ? 3 : 2;
      if ((visibleIdx - _renderedWindowCenterNotifier.value).abs() >=
          windowThreshold) {
        _renderedWindowCenterNotifier.value = visibleIdx;
      }
      _prewarmActiveDrawingPage(notebook, visibleIdx);
      _prefetchNearbyPdfPages(notebook);
    }

    if (!updatePullOverscroll || _isBookMode(notebook)) {
      if (_pullAddProgressNotifier.value != 0.0) {
        _pullAddProgressNotifier.value = 0.0;
      }
      return;
    }
    final contentBottom = ty + totalContentHeight * scale;
    final thresholdY = viewportSize.height - 50.0;
    if (contentBottom < thresholdY) {
      final double overscroll = thresholdY - contentBottom;
      final double next = (overscroll / 75.0).clamp(0.0, 1.0).toDouble();
      final double prev = _pullAddProgressNotifier.value;
      final bool crossedReady = (prev < 0.85) != (next < 0.85);
      if (crossedReady || (next - prev).abs() >= 0.02 || next == 1.0) {
        _pullAddProgressNotifier.value = next;
      }
    } else if (_pullAddProgressNotifier.value != 0.0) {
      _pullAddProgressNotifier.value = 0.0;
    }
  }

  void _finishPullToAddIfReady(Notebook notebook) {
    final progress = _pullAddProgressNotifier.value;
    _pullAddProgressNotifier.value = 0.0;
    if (_isBookMode(notebook)) return;
    if (progress >= 0.85 && notebook.pages.isNotEmpty && !_isAddingPullPage) {
      _handlePullAddPage(notebook, notebook.pages.last);
    }
  }

  Future<void> _handlePullAddPage(Notebook notebook, NotePage lastPage) async {
    if (_isAddingPullPage) return;
    _isAddingPullPage = true;
    try {
      final liveNb = _getNotebook(context, listen: false) ?? notebook;
      final NotePage refLastPage =
          liveNb.pages.isNotEmpty ? liveNb.pages.last : lastPage;
      final bool fromPdf = _isPdfBackedPage(refLastPage);
      final int newIdx = liveNb.pages.length;
      _pushNotebookPagesUndo(liveNb);
      _pullOverscroll = 0.0;
      _syncCurrentPageIndex(newIdx);
      _renderedWindowCenterNotifier.value = newIdx;
      await context.read<AppState>().addPage(
            liveNb.id,
            templateType:
                fromPdf ? liveNb.defaultTemplate : refLastPage.templateType,
            paperColor:
                fromPdf ? liveNb.defaultPaperColor : refLastPage.paperColor,
            isLandscape: fromPdf
                ? liveNb.defaultOrientationLandscape
                : refLastPage.isLandscape,
            deferSave: true,
          );
      if (mounted) {
        final updatedNb = _getNotebook(context, listen: false);
        if (updatedNb != null) {
          _prewarmActiveDrawingPage(updatedNb, newIdx);
        }
        _scheduleSaveViewportState();
      }
    } finally {
      _isAddingPullPage = false;
    }
  }

  // ===========================================================================
  // AUDIO NOTE RECORDING, SYNCED STROKE REPLAY & IN-APP APK UPDATER
  // ===========================================================================

  Future<void> _handleMicToolbarTap(NotePage page) async {
    if (_isRecordingAudio) {
      await _toggleAudioRecording(page);
      return;
    }
    if (page.audioRecordings.isNotEmpty && !_isAudioBarVisible) {
      setState(() => _isAudioBarVisible = true);
      return;
    }
    await _toggleAudioRecording(page);
  }

  Future<void> _toggleAudioRecording(NotePage page) async {
    if (_isRecordingAudio) {
      _recordingElapsedTimer?.cancel();
      _recordingElapsedTimer = null;
      final durationMs = await HardwareService.instance.stopAudioRecording();
      final recId = _activeRecordingId;
      final recPath = _activeRecordingPath;
      final fallbackDuration =
          DateTime.now().millisecondsSinceEpoch - _recordingStartMs;
      _recordingElapsedMsNotifier.value = 0;
      setState(() {
        _isRecordingAudio = false;
        _activeRecordingId = null;
        _activeRecordingPath = null;
      });
      if (recId != null && recPath != null) {
        final rec = AudioRecording(
          id: recId,
          filePath: recPath,
          durationMs:
              durationMs > 0 ? durationMs : math.max(1000, fallbackDuration),
          createdAt: DateTime.now(),
        );
        _selectedAudioId = rec.id;
        _isAudioBarVisible = true;
        await _commitPage(
          page.copyWith(audioRecordings: [...page.audioRecordings, rec]),
          undoSnapshot: page,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              duration: Duration(milliseconds: 1400),
              content: Text('Đã lưu bản ghi âm bài giảng đồng bộ nét viết'),
            ),
          );
        }
      }
      return;
    }

    if (_isAudioPlaying) {
      _audioPollTimer?.cancel();
      await HardwareService.instance.stopAudio();
      _playingAudioId = null;
      _isAudioPlaying = false;
      _audioPositionMsNotifier.value = 0;
    }

    // Start new recording
    final appState = context.read<AppState>();
    final rootDir = await appState.storage.getRootDirectory();
    final audioDir = Directory('${rootDir.path}${Platform.pathSeparator}audio');
    if (!await audioDir.exists()) {
      await audioDir.create(recursive: true);
    }
    final recId = _uuid.v4();
    final path = '${audioDir.path}${Platform.pathSeparator}$recId.m4a';
    final started = await HardwareService.instance.startAudioRecording(path);
    if (!mounted) return;
    if (!started) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Cần cấp quyền Micro để ghi âm bài giảng (hỗ trợ trên Android / MatePad).',
          ),
        ),
      );
      return;
    }
    _recordingElapsedTimer?.cancel();
    final startedAtMs = DateTime.now().millisecondsSinceEpoch;
    _recordingElapsedMsNotifier.value = 0;
    setState(() {
      _isRecordingAudio = true;
      _activeRecordingId = recId;
      _activeRecordingPath = path;
      _recordingStartMs = startedAtMs;
    });
    _recordingElapsedTimer =
        Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted || !_isRecordingAudio) return;
      _recordingElapsedMsNotifier.value =
          DateTime.now().millisecondsSinceEpoch - _recordingStartMs;
    });
  }

  Future<void> _togglePlayAudio(AudioRecording rec) async {
    if (_isAudioPlaying && _playingAudioId == rec.id) {
      await HardwareService.instance.pauseAudio();
      _audioPollTimer?.cancel();
      if (mounted) {
        setState(() => _isAudioPlaying = false);
      }
      return;
    }

    final bool switchingTrack =
        _playingAudioId != null && _playingAudioId != rec.id;
    if (switchingTrack) {
      _audioPollTimer?.cancel();
      await HardwareService.instance.stopAudio();
      _audioPositionMsNotifier.value = 0;
    }

    final ok = await HardwareService.instance.playAudio(rec.filePath);
    if (!mounted) return;
    if (ok) {
      await HardwareService.instance.setAudioSpeed(_audioSpeed);
      if (!switchingTrack &&
          _playingAudioId == rec.id &&
          _audioPositionMsNotifier.value > 0) {
        await HardwareService.instance.seekAudio(_audioPositionMsNotifier.value);
      }
    }
    if (switchingTrack) _audioPositionMsNotifier.value = 0;
    setState(() {
      _selectedAudioId = rec.id;
      _playingAudioId = rec.id;
      _isAudioPlaying = true;
      _repaintVersion++;
    });
    _audioPollTimer?.cancel();
    _audioPollTimer = Timer.periodic(const Duration(milliseconds: 80), (_) async {
      if (!mounted || !_isAudioPlaying) return;
      final pos = await HardwareService.instance.getAudioPositionMs();
      if (!mounted) return;
      if (pos >= rec.durationMs && rec.durationMs > 0) {
        _audioPollTimer?.cancel();
        _audioPositionMsNotifier.value = rec.durationMs;
        setState(() {
          _isAudioPlaying = false;
          _repaintVersion++;
        });
      } else {
        _audioPositionMsNotifier.value = pos;
      }
    });
  }

  Future<void> _seekAudio(AudioRecording rec, int ms) async {
    _audioPositionMsNotifier.value = ms;
    if (_selectedAudioId != rec.id || _playingAudioId != rec.id) {
      setState(() {
        _selectedAudioId = rec.id;
        _playingAudioId = rec.id;
        _repaintVersion++;
      });
    }
    await HardwareService.instance.seekAudio(ms);
  }

  Future<void> _cycleAudioSpeed() async {
    final next = _audioSpeed == 1.0
        ? 1.5
        : (_audioSpeed == 1.5 ? 2.0 : 1.0);
    setState(() => _audioSpeed = next);
    await HardwareService.instance.setAudioSpeed(next);
  }

  Future<void> _deleteAudioRecording(NotePage page, AudioRecording rec) async {
    if (_playingAudioId == rec.id) {
      _audioPollTimer?.cancel();
      await HardwareService.instance.stopAudio();
      _playingAudioId = null;
      _isAudioPlaying = false;
      _audioPositionMsNotifier.value = 0;
    }
    final updated =
        page.audioRecordings.where((r) => r.id != rec.id).toList();
    if (_selectedAudioId == rec.id) {
      _selectedAudioId = updated.isNotEmpty ? updated.last.id : null;
    }
    if (updated.isEmpty) {
      _isAudioBarVisible = false;
    }
    await _commitPage(
      page.copyWith(audioRecordings: updated),
      undoSnapshot: page,
    );
  }

  Future<void> _showAudioRecordingsDialog(NotePage page) async {
    String fmtDuration(int ms) {
      final totalSec = (ms / 1000).floor().clamp(0, 35999);
      final m = (totalSec ~/ 60).toString().padLeft(2, '0');
      final s = (totalSec % 60).toString().padLeft(2, '0');
      return '$m:$s';
    }

    String fmtDate(DateTime dt) {
      final d = dt.day.toString().padLeft(2, '0');
      final m = dt.month.toString().padLeft(2, '0');
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      return '$d/$m/${dt.year} $hh:$mm';
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final livePage = _getCurrentPage(_getNotebook(context, listen: false)) ??
              page;
          final recs = livePage.audioRecordings;
          final String? currentId =
              _selectedAudioId ?? (recs.isNotEmpty ? recs.last.id : null);

          return Dialog(
            backgroundColor: EditorColors.obsidianSurface,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420, maxHeight: 480),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 14, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        const Text(
                          'Ghi âm',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        if (!_isRecordingAudio)
                          TextButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _toggleAudioRecording(livePage);
                            },
                            icon: const Icon(Icons.mic_rounded, size: 17),
                            label: const Text('Ghi mới'),
                          ),
                        IconButton(
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white70,
                            size: 20,
                          ),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const Divider(color: Colors.white12, height: 12),
                    if (recs.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 28),
                        child: Text(
                          'Chưa có bản ghi âm nào trên trang này.',
                          style: TextStyle(color: Colors.white60, fontSize: 13),
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: recs.length,
                          separatorBuilder: (_, __) => const Divider(
                            color: Colors.white10,
                            height: 1,
                          ),
                          itemBuilder: (_, idx) {
                            final r = recs[idx];
                            final bool isSelected = r.id == currentId;
                            final bool isPlayingThis =
                                _isAudioPlaying && _playingAudioId == r.id;
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              tileColor: isSelected
                                  ? EditorColors.activeBlue.withAlpha(32)
                                  : Colors.transparent,
                              leading: CircleAvatar(
                                radius: 18,
                                backgroundColor: isSelected
                                    ? EditorColors.activeBlue
                                    : Colors.white12,
                                child: Icon(
                                  isPlayingThis
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ),
                              title: Text(
                                'Ghi âm (${idx + 1})',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                              subtitle: Text(
                                '${fmtDate(r.createdAt)}  •  ${fmtDuration(r.durationMs)}',
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 12,
                                ),
                              ),
                              trailing: IconButton(
                                tooltip: 'Xóa bản ghi âm này',
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  color: Color(0xFFEF4444),
                                  size: 19,
                                ),
                                onPressed: () async {
                                  await _deleteAudioRecording(livePage, r);
                                  if (ctx.mounted) setModalState(() {});
                                },
                              ),
                              onTap: () async {
                                setModalState(() => _selectedAudioId = r.id);
                                await _togglePlayAudio(r);
                                if (ctx.mounted) setModalState(() {});
                              },
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _addStickyNote(NotePage page) async {
    final center = _visibleCenterOnPage(page, _currentPageIndex);
    final stagger = (page.stickyNotes.length % 5) * 16.0;
    final note = StickyNoteElement(
      id: _uuid.v4(),
      x: (center.dx - 105 + stagger).clamp(16.0, 5700.0),
      y: (center.dy - 95 + stagger).clamp(16.0, 5700.0),
      width: 210.0,
      height: 190.0,
      text: '',
      colorValue: 0xFFFEF08A,
      isCollapsed: false,
      updatedAt: DateTime.now(),
      zIndex: DateTime.now().millisecondsSinceEpoch,
    );
    await _commitPage(
      page.copyWith(stickyNotes: [...page.stickyNotes, note]),
      undoSnapshot: page,
    );
  }

  Future<void> _handlePickPdfExportDir() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Chọn thư mục xuất PDF mặc định',
      );
      if (dir == null || dir.isEmpty || !mounted) return;
      context.read<AppState>().setPdfExportDirectory(dir);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Đã đặt thư mục xuất PDF: $dir')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không thể chọn thư mục: $e')),
        );
      }
    }
  }

  Future<void> _handleCheckForUpdate() async {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        duration: Duration(milliseconds: 1200),
        content: Text('Đang kiểm tra bản cập nhật APK mới nhất...'),
      ),
    );
    final info = await AppUpdaterService.checkForUpdate();
    if (!mounted) return;

    if (info.errorMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(info.errorMessage!)),
      );
      return;
    }

    if (!info.hasUpdate) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'ChemNote v${info.currentVersion} là phiên bản mới nhất!',
          ),
        ),
      );
      return;
    }

    await showChemNoteUpdateDialog(context, info);
  }

  // ===========================================================================
  // MODALS: TAB PICKER & PAGE GRID / OUTLINE
  // ===========================================================================

  static List<NotePage> _copiedPagesClipboard = <NotePage>[];

  List<NotePage> _clonePagesForPaste(List<NotePage> sources) {
    final now = DateTime.now();
    return [
      for (final src in sources)
        NotePage.fromJson(src.toJson()).copyWith(
          id: _uuid.v4(),
          updatedAt: now,
        ),
    ];
  }

  void _openTabPickerModal(AppState appState) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            const ListTile(
              title: Text(
                'Mở nhanh sổ tay trong tab mới',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            for (final nb in appState.activeNotebooks)
              ListTile(
                leading: Container(
                  width: 24,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Color(nb.coverColorValue),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                title: Text(nb.title),
                subtitle: Text('${nb.pages.length} trang'),
                trailing: nb.id == _activeNotebookId
                    ? const Icon(Icons.check_rounded,
                        color: EditorColors.activeBlue)
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  appState.openTab(nb.id);
                  _switchNotebookTab(nb.id);
                },
              ),
          ],
        ),
      ),
    );
  }

  void _openPageGridModal(Notebook notebook) {
    bool selectionMode = false;
    final Set<String> selectedPageIds = <String>{};
    bool showBookmarkedOnly = false;
    bool pagesMutatedInGrid = false;

    unawaited(
      HardwareService.instance.setEditorPalmShield(
        enabled: false,
        stylusPanMode: false,
      ),
    );

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      showDragHandle: false,
      builder: (ctx) => StatefulBuilder(
        builder: (modalCtx, setModalState) => Selector<AppState, Notebook?>(
          selector: (_, s) => s.getNotebookById(notebook.id),
          builder: (selectorCtx, selectedNb, _) {
            final appState = _appStateRef;
            final liveNotebook = selectedNb ?? notebook;
            final isDark = Theme.of(selectorCtx).brightness == Brightness.dark;
          final cardBorderMuted =
              isDark ? Colors.white24 : EditorColors.lightBorder;
          final cardFooterBg =
              isDark ? EditorColors.obsidianSurface : EditorColors.lightToolbar;
          final mutedText =
              isDark ? Colors.white70 : EditorColors.lightTextMuted;

          final validIds = liveNotebook.pages.map((p) => p.id).toSet();
          selectedPageIds.removeWhere((id) => !validIds.contains(id));

          final visibleEntries = <({int originalIndex, NotePage page})>[
            for (int idx = 0; idx < liveNotebook.pages.length; idx++)
              if (!showBookmarkedOnly || liveNotebook.pages[idx].isBookmarked)
                (originalIndex: idx, page: liveNotebook.pages[idx]),
          ];

          List<NotePage> selectedPagesOrdered() => [
                for (final pg in liveNotebook.pages)
                  if (selectedPageIds.contains(pg.id)) pg,
              ];

          Widget buildPageCardBody({
            required NotePage p,
            required int origIdx,
            required bool isCur,
            required bool isSelected,
            bool isDropHover = false,
          }) {
            final bool highlight =
                isDropHover || (selectionMode ? isSelected : isCur);
            final Color borderColor = highlight
                ? EditorColors.activeBlue
                : cardBorderMuted;
            final double borderWidth = highlight ? 2.4 : 1.0;

            final dragHandleBadge = Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(115),
                borderRadius: BorderRadius.circular(7),
              ),
              child: const Icon(
                Icons.drag_indicator_rounded,
                size: 16,
                color: Colors.white,
              ),
            );

            final String trimmedTitle = (p.title ?? '').trim();

            Future<void> openRenameDialog() async {
              final String? nextTitle = await showDialog<String?>(
                context: selectorCtx,
                builder: (_) => _RenamePageDialog(
                  pageIndex: origIdx,
                  initialTitle: p.title,
                ),
              );
              if (nextTitle != null) {
                await appState.updatePageTitle(
                  liveNotebook.id,
                  p.id,
                  nextTitle,
                );
              }
            }

            return Container(
              clipBehavior: Clip.hardEdge,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: borderColor,
                  width: borderWidth,
                ),
              ),
              child: Column(
                children: [
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: PageGridThumbnail(
                            page: p,
                            pdfImageCache: _pdfImageCache,
                            elementImageCache: _elementImageCache,
                          ),
                        ),
                        // Top-left corner: Selection checkbox OR Drag-to-reorder handle
                        if (selectionMode)
                          Positioned(
                            top: 5,
                            left: 5,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 120),
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? EditorColors.activeBlue
                                    : Colors.black.withAlpha(120),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 1.6,
                                ),
                              ),
                              child: isSelected
                                  ? const Icon(
                                      Icons.check_rounded,
                                      size: 15,
                                      color: Colors.white,
                                    )
                                  : null,
                            ),
                          )
                        else if (!showBookmarkedOnly &&
                            liveNotebook.pages.length > 1)
                          Positioned(
                            top: 5,
                            left: 5,
                            child: Tooltip(
                              message: 'Kéo để đổi vị trí trang',
                              child: Draggable<int>(
                                data: origIdx,
                                feedback: Material(
                                  elevation: 8,
                                  borderRadius: BorderRadius.circular(10),
                                  color: cardFooterBg,
                                  child: Container(
                                    width: 124,
                                    height: trimmedTitle.isNotEmpty ? 76 : 64,
                                    alignment: Alignment.center,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: EditorColors.activeBlue,
                                        width: 2,
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          'Trang ${origIdx + 1}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                        if (trimmedTitle.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            trimmedTitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: mutedText,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                                childWhenDragging: Opacity(
                                  opacity: 0.35,
                                  child: dragHandleBadge,
                                ),
                                child: dragHandleBadge,
                              ),
                            ),
                          ),
                        // Top-right corner: Interactive Bookmark toggle
                        Positioned(
                          top: 4,
                          right: 4,
                          child: Material(
                            color: Colors.black.withAlpha(
                              p.isBookmarked ? 130 : 85,
                            ),
                            borderRadius: BorderRadius.circular(8),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () => appState.toggleBookmark(
                                liveNotebook.id,
                                p.id,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  p.isBookmarked
                                      ? Icons.bookmark_rounded
                                      : Icons.bookmark_border_rounded,
                                  size: 17,
                                  color: p.isBookmarked
                                      ? const Color(0xFFF59E0B)
                                      : Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    decoration: BoxDecoration(
                      color: cardFooterBg,
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(9),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: selectionMode ? null : openRenameDialog,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Trang ${origIdx + 1}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: (isCur || isSelected)
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                                if (trimmedTitle.isNotEmpty)
                                  Text(
                                    trimmedTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: mutedText,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (!selectionMode) ...[
                          const SizedBox(width: 4),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Tooltip(
                                message: 'Đặt tên trang',
                                child: GestureDetector(
                                  onTap: openRenameDialog,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 2,
                                    ),
                                    child: Icon(
                                      Icons.edit_outlined,
                                      size: 15,
                                      color: mutedText,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              GestureDetector(
                                onTap: () async {
                                  Navigator.pop(ctx);
                                  await _handleExportPagesAsImages(
                                    liveNotebook,
                                    [p],
                                  );
                                },
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 2),
                                  child: Icon(
                                    Icons.image_outlined,
                                    size: 16,
                                    color: EditorColors.activeBlue,
                                  ),
                                ),
                              ),
                              if (liveNotebook.pages.length > 1) ...[
                                const SizedBox(width: 4),
                                GestureDetector(
                                  onTap: () async {
                                    _pushNotebookPagesUndo(liveNotebook);
                                    pagesMutatedInGrid = true;
                                    final int remainingLen =
                                        liveNotebook.pages.length - 1;
                                    await appState.deletePage(
                                      liveNotebook.id,
                                      p.id,
                                      deferSave: true,
                                    );
                                    if (mounted &&
                                        _currentPageIndex >= remainingLen) {
                                      _syncCurrentPageIndex(
                                        math.max(0, remainingLen - 1),
                                      );
                                      _renderedWindowCenterNotifier.value =
                                          _currentPageIndex;
                                      _scheduleSaveViewportState();
                                    }
                                  },
                                  child: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 16,
                                    color: Color(0xFFEF4444),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            );
          }

          return FractionallySizedBox(
            heightFactor: 0.84,
            child: Column(
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  child: selectionMode
                      ? Row(
                          children: [
                            const Icon(
                              Icons.check_circle_outline_rounded,
                              size: 20,
                              color: EditorColors.activeBlue,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Đã chọn ${selectedPageIds.length}/${liveNotebook.pages.length} trang',
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            TextButton(
                              onPressed: () {
                                setModalState(() {
                                  final allVisibleSelected =
                                      visibleEntries.isNotEmpty &&
                                          visibleEntries.every(
                                            (e) => selectedPageIds
                                                .contains(e.page.id),
                                          );
                                  if (allVisibleSelected) {
                                    selectedPageIds.clear();
                                  } else {
                                    for (final e in visibleEntries) {
                                      selectedPageIds.add(e.page.id);
                                    }
                                  }
                                });
                              },
                              child: Text(
                                visibleEntries.isNotEmpty &&
                                        visibleEntries.every(
                                          (e) => selectedPageIds
                                              .contains(e.page.id),
                                        )
                                    ? 'Bỏ chọn'
                                    : 'Chọn hết',
                              ),
                            ),
                            const SizedBox(width: 4),
                            FilledButton(
                              onPressed: () {
                                setModalState(() {
                                  selectionMode = false;
                                  selectedPageIds.clear();
                                });
                              },
                              child: const Text('Xong'),
                            ),
                            IconButton(
                              tooltip: 'Đóng',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            const Icon(Icons.grid_view_rounded, size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Danh sách trang (${liveNotebook.pages.length})',
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            IconButton(
                              tooltip: showBookmarkedOnly
                                  ? 'Hiện tất cả trang'
                                  : 'Lọc trang đã đánh dấu',
                              icon: Icon(
                                showBookmarkedOnly
                                    ? Icons.bookmark_rounded
                                    : Icons.bookmark_border_rounded,
                                color: showBookmarkedOnly
                                    ? const Color(0xFFF59E0B)
                                    : mutedText,
                              ),
                              onPressed: () => setModalState(
                                () => showBookmarkedOnly = !showBookmarkedOnly,
                              ),
                            ),
                            if (_copiedPagesClipboard.isNotEmpty)
                              TextButton.icon(
                                onPressed: () async {
                                  final pasted = _clonePagesForPaste(
                                    _copiedPagesClipboard,
                                  );
                                  final insertPos = (_currentPageIndex + 1)
                                      .clamp(0, liveNotebook.pages.length);
                                  _pushNotebookPagesUndo(liveNotebook);
                                  await appState.insertPagesAt(
                                    liveNotebook.id,
                                    pasted,
                                    insertIndex: insertPos,
                                  );
                                  if (mounted) {
                                    setState(() {
                                      _syncCurrentPageIndex(insertPos);
                                    });
                                    _renderedWindowCenterNotifier.value =
                                        insertPos;
                                    _scheduleSaveViewportState();
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          'Đã dán ${pasted.length} trang sau trang $insertPos',
                                        ),
                                      ),
                                    );
                                  }
                                },
                                icon: const Icon(
                                  Icons.content_paste_rounded,
                                  size: 17,
                                ),
                                label: Text(
                                  'Dán (${_copiedPagesClipboard.length})',
                                ),
                              ),
                            OutlinedButton.icon(
                              onPressed: () {
                                setModalState(() {
                                  selectionMode = true;
                                });
                              },
                              icon: const Icon(
                                Icons.checklist_rounded,
                                size: 17,
                              ),
                              label: const Text('Chọn'),
                            ),
                            const SizedBox(width: 6),
                            FilledButton.icon(
                              onPressed: () async {
                                Navigator.pop(ctx);
                                _pushNotebookPagesUndo(liveNotebook);
                                final last = liveNotebook.pages.last;
                                final bool fromPdf = _isPdfBackedPage(last);
                                await appState.addPage(
                                  liveNotebook.id,
                                  templateType: fromPdf
                                      ? liveNotebook.defaultTemplate
                                      : last.templateType,
                                  paperColor: fromPdf
                                      ? liveNotebook.defaultPaperColor
                                      : last.paperColor,
                                  isLandscape: fromPdf
                                      ? liveNotebook.defaultOrientationLandscape
                                      : last.isLandscape,
                                );
                                if (mounted) {
                                  _jumpToPage(liveNotebook.pages.length);
                                }
                              },
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text('Thêm'),
                            ),
                            IconButton(
                              tooltip: 'Đóng',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                ),
                // Hint line in normal mode
                if (!selectionMode && liveNotebook.pages.length >= 1)
                  Padding(
                    padding: const EdgeInsets.only(
                      left: 16,
                      right: 16,
                      bottom: 4,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Chạm tên trang hoặc biểu tượng bút để đặt tên • Nhấn giữ để chọn nhiều • Kéo góc trái để đổi thứ tự',
                        style: TextStyle(fontSize: 11.5, color: mutedText),
                      ),
                    ),
                  ),
                // Grid body
                Expanded(
                  child: visibleEntries.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.bookmark_border_rounded,
                                size: 42,
                                color: mutedText,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Chưa có trang nào được đánh dấu',
                                style: TextStyle(color: mutedText),
                              ),
                              const SizedBox(height: 10),
                              TextButton(
                                onPressed: () => setModalState(
                                  () => showBookmarkedOnly = false,
                                ),
                                child: const Text('Hiện tất cả trang'),
                              ),
                            ],
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(16),
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          addAutomaticKeepAlives: false,
                          addRepaintBoundaries: true,
                          addSemanticIndexes: false,
                          cacheExtent: 180,
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 170,
                            mainAxisSpacing: 14,
                            crossAxisSpacing: 14,
                            childAspectRatio: 0.72,
                          ),
                          itemCount: visibleEntries.length,
                          itemBuilder: (c, i) {
                            final entry = visibleEntries[i];
                            final p = entry.page;
                            final origIdx = entry.originalIndex;
                            final isCur = origIdx == _currentPageIndex;
                            final isSelected = selectedPageIds.contains(p.id);

                            Widget tile(bool isDropHover) => InkWell(
                                  onTap: () {
                                    if (selectionMode) {
                                      setModalState(() {
                                        if (isSelected) {
                                          selectedPageIds.remove(p.id);
                                        } else {
                                          selectedPageIds.add(p.id);
                                        }
                                      });
                                    } else {
                                      Navigator.pop(ctx);
                                      _jumpToPage(origIdx);
                                    }
                                  },
                                  onLongPress: () {
                                    setModalState(() {
                                      selectionMode = true;
                                      selectedPageIds.add(p.id);
                                    });
                                  },
                                  borderRadius: BorderRadius.circular(10),
                                  child: buildPageCardBody(
                                    p: p,
                                    origIdx: origIdx,
                                    isCur: isCur,
                                    isSelected: isSelected,
                                    isDropHover: isDropHover,
                                  ),
                                );

                            if (selectionMode ||
                                showBookmarkedOnly ||
                                liveNotebook.pages.length <= 1) {
                              return KeyedSubtree(
                                key: ValueKey<String>(p.id),
                                child: tile(false),
                              );
                            }

                            return DragTarget<int>(
                              key: ValueKey<String>(p.id),
                              onWillAcceptWithDetails: (details) =>
                                  details.data != origIdx,
                              onAcceptWithDetails: (details) async {
                                final fromIdx = details.data;
                                final toIdx = origIdx;
                                if (fromIdx == toIdx) return;
                                _pushNotebookPagesUndo(liveNotebook);
                                await appState.reorderPages(
                                  liveNotebook.id,
                                  fromIdx,
                                  toIdx,
                                );
                                if (mounted) {
                                  var nextCur = _currentPageIndex;
                                  if (nextCur == fromIdx) {
                                    nextCur = toIdx;
                                  } else if (fromIdx < nextCur &&
                                      toIdx >= nextCur) {
                                    nextCur--;
                                  } else if (fromIdx > nextCur &&
                                      toIdx <= nextCur) {
                                    nextCur++;
                                  }
                                  setState(() {
                                    _syncCurrentPageIndex(
                                      nextCur.clamp(
                                        0,
                                        liveNotebook.pages.length - 1,
                                      ),
                                    );
                                  });
                                  _renderedWindowCenterNotifier.value =
                                      _currentPageIndex;
                                  _scheduleSaveViewportState();
                                  if (!_useVerticalScroll(
                                          appState, liveNotebook) &&
                                      _horizontalPageController.hasClients) {
                                    _horizontalPageController
                                        .jumpToPage(_currentPageIndex);
                                  }
                                }
                              },
                              builder: (_, candidateData, __) =>
                                  tile(candidateData.isNotEmpty),
                            );
                          },
                        ),
                ),
                // Multi-select bottom action bar
                if (selectionMode)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: cardFooterBg,
                      border: Border(
                        top: BorderSide(color: cardBorderMuted),
                      ),
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: selectedPageIds.isEmpty
                                ? null
                                : () {
                                    final selected = selectedPagesOrdered();
                                    _copiedPagesClipboard =
                                        _clonePagesForPaste(selected);
                                    setModalState(() {
                                      selectionMode = false;
                                      selectedPageIds.clear();
                                    });
                                    if (mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Đã sao chép ${selected.length} trang. Nhấn "Dán" để chèn.',
                                          ),
                                        ),
                                      );
                                    }
                                  },
                            icon: const Icon(Icons.copy_rounded, size: 17),
                            label: const Text('Sao chép'),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: selectedPageIds.isEmpty
                                ? null
                                : () async {
                                    final selected = selectedPagesOrdered();
                                    final lastSelectedIdx =
                                        liveNotebook.pages.lastIndexWhere(
                                      (pg) => selectedPageIds.contains(pg.id),
                                    );
                                    final dupes =
                                        _clonePagesForPaste(selected);
                                    final insertPos = (lastSelectedIdx + 1)
                                        .clamp(0, liveNotebook.pages.length);
                                    _pushNotebookPagesUndo(liveNotebook);
                                    await appState.insertPagesAt(
                                      liveNotebook.id,
                                      dupes,
                                      insertIndex: insertPos,
                                    );
                                    setModalState(() {
                                      selectionMode = false;
                                      selectedPageIds.clear();
                                    });
                                    if (mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Đã nhân bản ${dupes.length} trang',
                                          ),
                                        ),
                                      );
                                    }
                                  },
                            icon: const Icon(
                              Icons.control_point_duplicate_rounded,
                              size: 17,
                            ),
                            label: const Text('Nhân bản'),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: selectedPageIds.isEmpty
                                ? null
                                : () async {
                                    final chosen = selectedPagesOrdered();
                                    Navigator.pop(ctx);
                                    final filteredNotebook =
                                        liveNotebook.copyWith(
                                      title: chosen.length == 1
                                          ? '${liveNotebook.title}_Trang_${chosen.first.index + 1}'
                                          : '${liveNotebook.title}_${chosen.length}_trang',
                                      pages: chosen,
                                    );
                                    await _handleExportPdf(filteredNotebook);
                                  },
                            icon: const Icon(
                              Icons.picture_as_pdf_rounded,
                              size: 17,
                            ),
                            label: Text(
                              'Xuất PDF (${selectedPageIds.length})',
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            onPressed: selectedPageIds.isEmpty
                                ? null
                                : () async {
                                    final chosen = selectedPagesOrdered();
                                    Navigator.pop(ctx);
                                    await _handleExportPagesAsImages(
                                      liveNotebook,
                                      chosen,
                                    );
                                  },
                            icon: const Icon(
                              Icons.image_outlined,
                              size: 17,
                            ),
                            label: Text(
                              'Xuất ảnh (${selectedPageIds.length})',
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton.icon(
                            onPressed: selectedPageIds.isEmpty ||
                                    liveNotebook.pages.length <= 1
                                ? null
                                : () async {
                                    if (liveNotebook.pages.length -
                                            selectedPageIds.length <
                                        1) {
                                      if (mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          const SnackBar(
                                            content: Text(
                                              'Cần giữ lại ít nhất 1 trang trong sổ tay.',
                                            ),
                                          ),
                                        );
                                      }
                                      return;
                                    }
                                    final countToDelete =
                                        selectedPageIds.length;
                                    final int remainingLen =
                                        liveNotebook.pages.length -
                                            countToDelete;
                                    _pushNotebookPagesUndo(liveNotebook);
                                    pagesMutatedInGrid = true;
                                    await appState.deletePages(
                                      liveNotebook.id,
                                      Set<String>.from(selectedPageIds),
                                      deferSave: true,
                                    );
                                    setModalState(() {
                                      selectionMode = false;
                                      selectedPageIds.clear();
                                    });
                                    if (mounted) {
                                      _syncCurrentPageIndex(
                                        _currentPageIndex
                                            .clamp(
                                              0,
                                              math.max(0, remainingLen - 1),
                                            )
                                            .toInt(),
                                      );
                                      _renderedWindowCenterNotifier.value =
                                          _currentPageIndex;
                                      _scheduleSaveViewportState();
                                    }
                                  },
                            style: TextButton.styleFrom(
                              foregroundColor: const Color(0xFFEF4444),
                            ),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                            ),
                            label: const Text('Xóa'),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          );
          },
        ),
      ),
    ).whenComplete(() {
      _lastNativePalmShieldEnabled = null;
      if (mounted) {
        _syncNativePalmShieldIfChanged(_appStateRef);
        unawaited(_appStateRef.flushPendingSaves(onlyEdited: true));
        if (pagesMutatedInGrid) {
          final live = _appStateRef.getNotebookById(notebook.id);
          if (live != null && live.pages.isNotEmpty) {
            final int clamped =
                _currentPageIndex.clamp(0, live.pages.length - 1).toInt();
            if (clamped != _currentPageIndex) {
              _syncCurrentPageIndex(clamped);
            }
            _renderedWindowCenterNotifier.value = _currentPageIndex;
            if (!_useVerticalScroll(_appStateRef, live) &&
                _horizontalPageController.hasClients) {
              _horizontalPageController.jumpToPage(_currentPageIndex);
            }
          }
          setState(() {});
        }
      }
    });
  }

  // ===========================================================================
  // BUILD UI
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final notebook = appState.getNotebookById(_activeNotebookId);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool isBookBackdrop = _isBookMode(notebook);
    final backdrop = isBookBackdrop
        ? appState.bookReadingTheme.backdropColor
        : (isDark ? EditorColors.obsidianBg : EditorColors.lightBackdrop);

    if (notebook == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Sổ tay')),
        body: const Center(child: Text('Không tìm thấy sổ tay này.')),
      );
    }

    _syncNativePalmShieldIfChanged(appState);

    final currentPage = _getCurrentPage(notebook);
    if (currentPage == null) {
      return Scaffold(
        appBar: AppBar(title: Text(notebook.title)),
        body: Center(
          child: FilledButton.icon(
            onPressed: () {
              _pushNotebookPagesUndo(notebook);
              appState.addPage(notebook.id);
            },
            icon: const Icon(Icons.add_rounded),
            label: const Text('Thêm trang đầu tiên'),
          ),
        ),
      );
    }

    final bool isBook = _isBookMode(notebook);
    final bool useVerticalScroll = _useVerticalScroll(appState, notebook);
    final List<Notebook> matchingOpenTabs = appState.openNotebooks
        .where((n) => isBook ? n.isBook : !n.isBook)
        .toList();
    final List<Notebook> openTabs = matchingOpenTabs.isNotEmpty
        ? (matchingOpenTabs.any((n) => n.id == notebook.id)
            ? matchingOpenTabs
            : [...matchingOpenTabs, notebook])
        : [notebook];
    final currentIdx = _currentPageIndex.clamp(0, notebook.pages.length - 1);
    // Unified viewport pan/zoom gating (v3.5.0):
    // - When _stylusPanMode is ON: M-Pencil 3 ONLY scrolls/pans and never draws.
    // - When _stylusPanMode is OFF: M-Pencil 3 NEVER scrolls/pans (strictly draws/uses active tool, including Study Tape!).
    // - When Palm Lock is ON: 1 finger scrolls, 2 fingers zoom/pan.
    // - When Palm Lock is OFF: 1 finger writes, 2 fingers immediately cancel stroke & zoom/pan.
    final bool allowZoomPan = !_isOverlayDragging &&
        (_stylusPanMode
            ? (_isStylusDown || _activeTouchPointers.isNotEmpty)
            : (!_isStylusDown &&
                (_activeTouchPointers.length >= 2 ||
                    appState.readOnlyMode ||
                    (appState.palmRejectionEnabled &&
                        !_isDrawingPointerDown &&
                        _activeTouchPointers.isNotEmpty) ||
                    (!_isDrawingPointerDown &&
                        _activeTool == EditorTool.panZoom))));

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: backdrop,
      endDrawer: EditorSettingsDrawer(
        notebook: notebook,
        activePageIndex: currentIdx,
        isCurrentPageBookmarked: currentPage.isBookmarked,
        refreshRateHz: _refreshRateHzNotifier.value,
        refreshRateHzListenable: _refreshRateHzNotifier,
        appState: appState,
        onToggleBookmark: () =>
            appState.toggleBookmark(notebook.id, currentPage.id),
        onOpenTemplateSwitcher: () => showPageTemplateSheet(
          context: context,
          currentTemplate: currentPage.templateType,
          currentColor: currentPage.paperColor,
          onApply: (tpl, col) => _commitPage(
            currentPage.copyWith(templateType: tpl, paperColor: col),
            undoSnapshot: currentPage,
          ),
        ),
        onToggleOrientation: () => _commitPage(
          currentPage.copyWith(isLandscape: !currentPage.isLandscape),
          undoSnapshot: currentPage,
        ),
        onClearPage: () => _commitPage(
          currentPage.copyWith(
            strokes: const [],
            textElements: const [],
            stencilElements: const [],
            imageElements: const [],
            tapeElements: const [],
            stickyNotes: const [],
          ),
          undoSnapshot: currentPage,
        ),
        onDeletePage: () async {
          if (notebook.pages.length <= 1) return;
          _pushNotebookPagesUndo(notebook);
          await appState.deletePage(notebook.id, currentPage.id);
          if (mounted) {
            final int nextIdx = math.max(0, currentIdx - 1);
            setState(
              () => _syncCurrentPageIndex(nextIdx),
            );
            if (!_useVerticalScroll(appState, notebook) &&
                _horizontalPageController.hasClients) {
              _horizontalPageController.jumpToPage(nextIdx);
            }
          }
        },
        onImportPdf: () => _handleImportPdf(notebook),
        onExportPdf: () => _handleExportPdf(notebook),
        onCopyDrivePdfLink: () => _handleCopyDrivePdfLink(notebook),
        onPickPdfExportDir: _handlePickPdfExportDir,
        onToggleLockNotebook: () async {
          await appState.setNotebookLock(
            notebook.id,
            isLocked: !notebook.isLocked,
            pinCode: notebook.isLocked ? null : '1234',
          );
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  !notebook.isLocked
                      ? 'Đã khóa sổ tay (PIN mặc định: 1234)'
                      : 'Đã mở khóa sổ tay',
                ),
              ),
            );
          }
        },
        onCheckForUpdate: _handleCheckForUpdate,
        audioRecordingsCount: currentPage.audioRecordings.length,
        onOpenAudioRecordings: () {
          if (currentPage.audioRecordings.isNotEmpty) {
            setState(() => _isAudioBarVisible = true);
            _showAudioRecordingsDialog(currentPage);
          } else {
            _toggleAudioRecording(currentPage);
          }
        },
        zoomWindowEnabled: _zoomWindowEnabled,
        onToggleZoomWindow: (val) => setState(() => _zoomWindowEnabled = val),
        textBoxActive: _activeTool == EditorTool.textBox,
        onToggleTextBox: () {
          _commitActiveTextEdit();
          setState(() {
            _activeTool = _activeTool == EditorTool.textBox
                ? _lastPenTool
                : EditorTool.textBox;
          });
        },
        bookMode: isBook,
        onChangeBookViewMode: (mode) => _switchBookViewMode(mode, notebook),
        onOpenBookAppearance:
            isBook ? () => unawaited(_openBookAppearanceSheet(notebook)) : null,
        onOpenBookTocTools: isBook
            ? () => unawaited(_openBookTocAndToolsSheet(notebook))
            : null,
      ),
      body: Column(
        children: [
          RepaintBoundary(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Row 1: Multi-Notebook Tab Bar + Top-Right 5-Item Insert `+` Menu
                EditorTabBar(
                  openNotebooks: openTabs,
                  activeNotebookId: notebook.id,
                  bookMode: isBook,
                  bookViewMode: appState.bookViewMode,
                  onToggleBookViewMode: () => _switchBookViewMode(
                    appState.bookViewMode == BookViewMode.flip
                        ? BookViewMode.scroll
                        : BookViewMode.flip,
                    notebook,
                  ),
                  bookFlipSoundEnabled: appState.bookFlipSoundEnabled,
                  onToggleBookFlipSound: () {
                    final bool nextEnabled = !appState.bookFlipSoundEnabled;
                    appState.setBookFlipSoundEnabled(nextEnabled);
                    if (nextEnabled) {
                      unawaited(
                        BookFlipSoundService.instance.playFlip(
                          enabled: true,
                          volume: appState.bookFlipSoundVolume,
                          forward: true,
                          intensity: 0.95,
                        ),
                      );
                    }
                  },
                  isCurrentPageBookmarked: currentPage.isBookmarked,
                  onToggleBookmarkQuick: () =>
                      appState.toggleBookmark(notebook.id, currentPage.id),
                  onOpenBookAppearance: isBook
                      ? () => unawaited(_openBookAppearanceSheet(notebook))
                      : null,
                  onOpenBookTocTools: isBook
                      ? () => unawaited(_openBookTocAndToolsSheet(notebook))
                      : null,
                  onBack: () {
                    _commitActiveTextEdit();
                    _saveCurrentViewportState(flushImmediately: true);
                    Navigator.of(context).maybePop();
                  },
            onSelectTab: _switchNotebookTab,
            onCloseTab: _closeNotebookTab,
            onOpenTabPicker: () => _openTabPickerModal(appState),
            onInsertAction: (action) =>
                _handleInsertAction(action, notebook, currentPage, currentIdx),
            onOpenSearch: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SearchScreen()),
              );
            },
            onOpenPageGrid: () => _openPageGridModal(notebook),
            onOpenChemistryHub: () => _openChemistryHub(currentPage),
            onOpenSettingsDrawer: () =>
                _scaffoldKey.currentState?.openEndDrawer(),
          ),

          // Row 2: Sleek Monochrome Vector Tool Bar (No 3 quick-width squiggles)
          EditorToolBar(
            bookMode: isBook,
            activeTool: _activeTool,
            lastPenTool: _lastPenTool,
            activeColor: _effectiveColor,
            canUndo: _undoStackFor(notebook.id).isNotEmpty,
            canRedo: _redoStackFor(notebook.id).isNotEmpty,
            zoomWindowEnabled: _zoomWindowEnabled,
            rulerVisible: _rulerVisible,
            calculatorVisible: _calculatorVisible,
            palmRejectionEnabled: appState.palmRejectionEnabled,
            stylusPanMode: _stylusPanMode,
            isRecordingAudio: _isRecordingAudio,
            onUndo: () => _undo(notebook),
            onRedo: () => _redo(notebook),
            onSelectTool: (tool) {
              _commitActiveTextEdit();
              setState(() {
                // Item 3: Tapping an active toggleable mode (Study Tape / Laser / Shape / Lasso / Text) a 2nd time cleanly turns it OFF!
                final isToggleOff = _activeTool == tool &&
                    (tool == EditorTool.studyTape ||
                        tool == EditorTool.laserPointer ||
                        tool == EditorTool.shape ||
                        tool == EditorTool.lasso ||
                        tool == EditorTool.textBox);
                _activeTool = isToggleOff ? _lastPenTool : tool;
                if (_activeTool.isPenFamily) _lastPenTool = _activeTool;
                if (_activeTool != EditorTool.lasso) {
                  _lassoController.clear();
                  _cancelLassoLongPressTimer();
                  _lassoLongPressMenuVisible = false;
                  _lassoLongPressPagePos = null;
                  _lassoLongPressPageId = null;
                  _lassoLongPressViewportPos = null;
                }
                if (_activeTool != EditorTool.image) {
                  _selectedImageId = null;
                  _croppingImageId = null;
                  _cropDraftNotifier.value = null;
                }
                _cancelImageLongPressTimer();
                _imagePasteMenuVisible = false;
                _imagePastePagePos = null;
                _imagePastePageId = null;
                _imagePasteViewportPos = null;
              });
              if (_activeTool.isPenFamily) _persistPenPrefs();
            },
            onOpenPenPopover: () => showPenSettingsSheet(
              context: context,
              appState: appState,
              currentTool: _activeTool == EditorTool.highlighter
                  ? EditorTool.highlighter
                  : _lastPenTool,
              currentColor: _effectiveColor,
              strokeWidth: _effectiveWidth,
              opacity: _effectiveOpacity,
              pressureSensitivity: _pressureSensitivity,
              autoNeaten: _autoNeatenEnabled,
              smoothingStrength: _smoothingStrength,
              onSelectPen: (p) {
                setState(() {
                  _lastPenTool = p;
                  _activeTool = p;
                });
                _persistPenPrefs();
              },
              onSelectColor: (c) {
                setState(() {
                  if (_activeTool == EditorTool.highlighter) {
                    _highlighterColor = c;
                  } else {
                    _penColor = c;
                  }
                });
                _persistPenPrefs();
              },
              onPickEyedropper: () {
                setState(() => _eyedropperActive = true);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    duration: Duration(milliseconds: 1600),
                    content: Text('Chạm vào trang để hút màu'),
                  ),
                );
              },
              onOpenColorWheel: () => showColorPaletteSheet(
                context: context,
                isHighlighter: _activeTool == EditorTool.highlighter,
                currentColor: _effectiveColor,
                onSelectColor: (c) {
                  setState(() {
                    if (_activeTool == EditorTool.highlighter) {
                      _highlighterColor = c;
                    } else {
                      _penColor = c;
                    }
                  });
                  _persistPenPrefs();
                },
              ),
              onUpdate: ({
                width,
                opacity,
                pressureSensitivity,
                autoNeaten,
                smoothingStrength,
                scribbleToErase,
                holdToSnapShape,
              }) {
                setState(() {
                  if (width != null) {
                    if (_activeTool == EditorTool.highlighter) {
                      _highlighterWidth = width;
                    } else {
                      _penWidth = width;
                    }
                  }
                  if (opacity != null) {
                    if (_activeTool == EditorTool.highlighter) {
                      _highlighterOpacity = opacity;
                    } else {
                      _penOpacity = opacity;
                    }
                  }
                  if (pressureSensitivity != null) {
                    _pressureSensitivity = pressureSensitivity;
                  }
                  if (autoNeaten != null) _autoNeatenEnabled = autoNeaten;
                  if (smoothingStrength != null) {
                    _smoothingStrength = smoothingStrength;
                    _autoNeatenEnabled = smoothingStrength > 0.01;
                  }
                });
                _persistPenPrefs();
                if (scribbleToErase != null) {
                  appState.setScribbleToErase(scribbleToErase);
                }
                if (holdToSnapShape != null) {
                  appState.setHoldToSnapShape(holdToSnapShape);
                }
              },
            ),
            onOpenEraserPopover: () => showEraserSettingsSheet(
              context: context,
              currentMode: _eraserMode,
              eraserRadius: _eraserRadius,
              onEraserRadiusChanged: (r) {
                setState(() => _eraserRadius = r);
                _persistPenPrefs();
              },
              onSelectMode: (m) => setState(() => _eraserMode = m),
              onClearCurrentPage: () => _commitPage(
                currentPage.copyWith(strokes: const []),
                undoSnapshot: currentPage,
              ),
            ),
            onInsertImage: () => _handleImageToolButtonTap(currentPage),
            onOpenStickerPicker: () => _openQuickStencilPicker(currentPage),
            onAddStickyNote: () => _addStickyNote(currentPage),
            onToggleZoomWindow: () =>
                setState(() => _zoomWindowEnabled = !_zoomWindowEnabled),
            onToggleCalculator: () =>
                setState(() => _calculatorVisible = !_calculatorVisible),
            onToggleRuler: () => setState(() {
              _rulerVisible = !_rulerVisible;
              if (_rulerVisible &&
                  _editorViewportSize.width > 0 &&
                  _editorViewportSize.height > 0) {
                _rulerState.center = Offset(
                  _editorViewportSize.width * 0.5,
                  _editorViewportSize.height * 0.5,
                );
              }
            }),
            onTogglePalmRejection: () {
              appState.togglePalmRejection();
              _palmFilter.stylusOnlyMode = appState.palmRejectionEnabled;
              _syncNativePalmShieldIfChanged(appState);
            },
            onToggleStylusPan: () {
              setState(() => _stylusPanMode = !_stylusPanMode);
              _syncNativePalmShieldIfChanged(appState);
            },
            onToggleAudioRecording: () => _handleMicToolbarTap(currentPage),
            onSelectColor: (c) {
              setState(() {
                if (_activeTool == EditorTool.highlighter) {
                  _highlighterColor = c;
                } else {
                  _penColor = c;
                }
              });
              _persistPenPrefs();
            },
            onOpenColorPalette: () => showColorPaletteSheet(
              context: context,
              isHighlighter: _activeTool == EditorTool.highlighter,
              currentColor: _effectiveColor,
              onSelectColor: (c) {
                setState(() {
                  if (_activeTool == EditorTool.highlighter) {
                    _highlighterColor = c;
                  } else {
                    _penColor = c;
                  }
                });
                _persistPenPrefs();
              },
            ),
          ),
              ],
            ),
          ),

          // Live Audio Recording Bar OR On-Demand Multi-Recording Audio Replay Bar
          if (_isRecordingAudio)
            ValueListenableBuilder<int>(
              valueListenable: _recordingElapsedMsNotifier,
              builder: (_, elapsedMs, __) => AudioLiveRecordingBar(
                elapsedMs: elapsedMs,
                totalRecordings: currentPage.audioRecordings.length,
                onStop: () => _toggleAudioRecording(currentPage),
                onShowList: currentPage.audioRecordings.isNotEmpty
                    ? () => _showAudioRecordingsDialog(currentPage)
                    : null,
              ),
            )
          else if ((_isAudioBarVisible || _isAudioPlaying) &&
              currentPage.audioRecordings.isNotEmpty)
            Builder(
              builder: (_) {
                final recs = currentPage.audioRecordings;
                final idx = recs.indexWhere((r) => r.id == _selectedAudioId);
                final activeIdx = idx >= 0 ? idx : recs.length - 1;
                final activeRec = recs[activeIdx];
                return ValueListenableBuilder<int>(
                  valueListenable: _audioPositionMsNotifier,
                  builder: (_, posMs, __) => AudioReplayBar(
                    recording: activeRec,
                    recordingIndex: activeIdx + 1,
                    totalRecordings: recs.length,
                    isPlaying:
                        _isAudioPlaying && _playingAudioId == activeRec.id,
                    positionMs:
                        _playingAudioId == activeRec.id ? posMs : 0,
                    speed: _audioSpeed,
                    onTogglePlay: () => _togglePlayAudio(activeRec),
                    onSeek: (ms) => _seekAudio(activeRec, ms),
                    onCycleSpeed: _cycleAudioSpeed,
                    onShowList: () => _showAudioRecordingsDialog(currentPage),
                    onStartNewRecording: () =>
                        _toggleAudioRecording(currentPage),
                    onDelete: () =>
                        _deleteAudioRecording(currentPage, activeRec),
                    onClose: () async {
                      if (_isAudioPlaying) {
                        _audioPollTimer?.cancel();
                        await HardwareService.instance.stopAudio();
                      }
                      _audioPositionMsNotifier.value = 0;
                      if (mounted) {
                        setState(() {
                          _isAudioBarVisible = false;
                          _isAudioPlaying = false;
                          _playingAudioId = null;
                          _repaintVersion++;
                        });
                      }
                    },
                  ),
                );
              },
            ),

          // Main Canvas Area (Infinite Whiteboard, Unified Vertical InteractiveViewer, or Horizontal Flip)
          Expanded(
            child: RepaintBoundary(
              child: LayoutBuilder(
              builder: (ctx, viewportConstraints) {
                final vpSize = Size(
                  viewportConstraints.maxWidth,
                  viewportConstraints.maxHeight,
                );
                _editorViewportSize = vpSize;
                if (!_verticalCenteredOnce &&
                    !currentPage.isInfiniteWhiteboard &&
                    !notebook.isWhiteboard &&
                    useVerticalScroll &&
                    vpSize.width > 0) {
                  _verticalCenteredOnce = true;
                  final maxPageW = _maxVerticalPageWidth(notebook);
                  final pageW = maxPageW + 48.0;
                  final initScale = (vpSize.width / pageW).clamp(0.55, 1.0);
                  final defaultTx = (vpSize.width - pageW * initScale) * 0.5;

                  if (!_useExplicitInitialPage &&
                      notebook.lastScrollOffsetY != null) {
                    final double restoredScale =
                        (notebook.lastZoomScale ?? initScale)
                            .clamp(0.35, 4.0)
                            .toDouble();
                    final double contentH =
                        _totalVerticalContentHeight(notebook);
                    final double scaledH = contentH * restoredScale;
                    final double scaledW = pageW * restoredScale;
                    final double minTx = appState.freePaperMovement
                        ? math.min(0.0, vpSize.width - scaledW) - 800.0
                        : (scaledW <= vpSize.width
                            ? (vpSize.width - scaledW) * 0.5
                            : vpSize.width - scaledW);
                    final double maxTx = appState.freePaperMovement
                        ? 800.0
                        : (scaledW <= vpSize.width
                            ? (vpSize.width - scaledW) * 0.5
                            : 0.0);
                    final double minBaseTy =
                        math.min(0.0, vpSize.height - scaledH);
                    final double minTy = appState.freePaperMovement
                        ? minBaseTy - 800.0
                        : minBaseTy - 120.0;
                    final double maxTy =
                        appState.freePaperMovement ? 800.0 : 120.0;
                    final double restoredTx = (notebook.lastScrollOffsetX ??
                            (vpSize.width - scaledW) * 0.5)
                        .clamp(math.min(minTx, maxTx), math.max(minTx, maxTx))
                        .toDouble();
                    final double restoredTy =
                        (-(notebook.lastScrollOffsetY! * restoredScale))
                            .clamp(
                                math.min(minTy, maxTy), math.max(minTy, maxTy))
                            .toDouble();
                    _transformController.value = Matrix4.identity()
                      ..translate(restoredTx, restoredTy)
                      ..scale(restoredScale, restoredScale);
                    _lastObservedZoomScale = restoredScale;
                    _zoomScaleNotifier.value = restoredScale;
                  } else if (_currentPageIndex > 0) {
                    final double contentH =
                        _totalVerticalContentHeight(notebook);
                    final double scaledH = contentH * initScale;
                    final double pageTopY =
                        _pageTopOffsetY(notebook, _currentPageIndex);
                    final double minTy = appState.freePaperMovement
                        ? math.min(0.0, vpSize.height - scaledH) - 800.0
                        : math.min(0.0, vpSize.height - scaledH) - 120.0;
                    final double maxTy =
                        appState.freePaperMovement ? 800.0 : 24.0;
                    final double targetTy = (-(pageTopY * initScale))
                        .clamp(math.min(minTy, maxTy), math.max(minTy, maxTy))
                        .toDouble();
                    _transformController.value = Matrix4.identity()
                      ..translate(defaultTx, targetTy)
                      ..scale(initScale, initScale);
                    _lastObservedZoomScale = initScale;
                    _zoomScaleNotifier.value = initScale;
                  } else {
                    _transformController.value = Matrix4.identity()
                      ..translate(defaultTx, 0.0)
                      ..scale(initScale, initScale);
                    _lastObservedZoomScale = initScale;
                    _zoomScaleNotifier.value = initScale;
                  }
                  _useExplicitInitialPage = false;
                }

                final double scrollMult =
                    appState.scrollSpeedMultiplier.clamp(1.0, 25.0);
                final bool useSmartVerticalPan =
                    !currentPage.isInfiniteWhiteboard &&
                        !notebook.isWhiteboard &&
                        useVerticalScroll;

                return MouseRegion(
                  opaque: false,
                  onExit: (e) {
                    if (e.kind == PointerDeviceKind.stylus ||
                        e.kind == PointerDeviceKind.invertedStylus) {
                      _stylusHoverTimer?.cancel();
                      if (_isStylusHovering) {
                        _isStylusHovering = false;
                        if (!_isStylusDown && !_isStylusInCooldown) {
                          _lockedMatrixDuringStylus = null;
                          _lockedWhiteboardMatrixDuringStylus = null;
                        }
                        _bumpViewportGate();
                      }
                    }
                  },
                  child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerHover: (e) {
                    if ((e.kind == PointerDeviceKind.stylus ||
                            e.kind == PointerDeviceKind.invertedStylus) &&
                        !_stylusPanMode) {
                      if (!_isStylusHovering && !_isStylusDown) {
                        _engageStylusViewportLock(fromHover: true);
                      }
                      _markStylusHoverActive();
                    }
                  },
                  onPointerDown: (e) {
                    _stopScrollFling();
                    final bool isStylus = e.kind == PointerDeviceKind.stylus ||
                        e.kind == PointerDeviceKind.invertedStylus;
                    if (isStylus) {
                      _lastStylusTouchSeenMs =
                          DateTime.now().millisecondsSinceEpoch;
                      if (_stylusPanMode) {
                        _smartScrollTracker.start(e.timeStamp.inMicroseconds);
                      } else {
                        _engageStylusViewportLock();
                        _markStylusActivityCooldown();
                      }
                      if (!_isStylusDown) {
                        _isStylusDown = true;
                        _syncStylusDrawingState();
                        _bumpViewportGate();
                      }
                      return;
                    }
                    if (e.kind == PointerDeviceKind.touch) {
                      _reconcileStalePointers(incomingPointer: e.pointer);
                      if (PalmRejectionFilter.isLikelyPalmTouch(e)) {
                        _palmRejectedPointers.add(e.pointer);
                        _tapContaminatedByPalm = true;
                        return;
                      }
                      final bool blocked = _stylusBlocksViewport;
                      if (blocked) {
                        _palmRejectedPointers.add(e.pointer);
                        return;
                      }
                      if (_overlayTouchPointers.contains(e.pointer)) {
                        _overlayOwnedPointers.add(e.pointer);
                        return;
                      }
                      final int prevLen = _activeTouchPointers.length;
                      _activeTouchPointers.add(e.pointer);
                      _activeTouchPositions[e.pointer] = e.position;
                      final int nowMs = DateTime.now().millisecondsSinceEpoch;
                      _touchPointerLastSeenMs[e.pointer] = nowMs;
                      if (_activeTouchPointers.length == 1) {
                        final bool isWbTarget =
                            currentPage.isInfiniteWhiteboard ||
                                notebook.isWhiteboard;
                        if (isWbTarget) {
                          _whiteboardMatrixBeforeTouchGesture =
                              _whiteboardTransformController.value.clone();
                          _matrixBeforeTouchGesture = null;
                        } else {
                          _matrixBeforeTouchGesture =
                              _transformController.value.clone();
                          _whiteboardMatrixBeforeTouchGesture = null;
                        }
                        _touchGestureStartedAt = DateTime.now();
                        _touchGestureEndedAt = null;
                        _twoFingerInitialSpan = null;
                        _gestureUsedMultiTouch = false;
                        _smartScrollTracker.start(e.timeStamp.inMicroseconds);
                      }
                      if (_activeTouchPointers.length >= 2 &&
                          !_isStylusDown &&
                          !blocked) {
                        _gestureUsedMultiTouch = true;
                        _cancelLassoLongPressTimer();
                        _cancelImageLongPressTimer();
                        _resetPanTracking();
                        _cancelActiveGesture();
                        final it = _activeTouchPositions.values.iterator;
                        if (it.moveNext()) {
                          final Offset p0 = it.current;
                          if (it.moveNext()) {
                            _twoFingerInitialSpan = (p0 - it.current).distance;
                          }
                        }
                        if (prevLen < 2) {
                          _bumpViewportGate();
                        }
                      }
                      if (_tapTouchStartTime != null &&
                          DateTime.now()
                                  .difference(_tapTouchStartTime!)
                                  .inMilliseconds >
                              700) {
                        _tapTouchStarts.clear();
                        _tapTouchStartTime = null;
                        _tapMaxTouchCount = 0;
                        _tapMovedTooFar = false;
                      }
                      if (_tapTouchStarts.isEmpty) {
                        _tapTouchStartTime = DateTime.now();
                        _tapMaxTouchCount = 0;
                        _tapMovedTooFar = false;
                      }
                      _tapTouchStarts[e.pointer] = e.position;
                      _tapMaxTouchCount =
                          math.max(_tapMaxTouchCount, _tapTouchStarts.length);
                    }
                  },
                  onPointerMove: (e) {
                    if (e.kind == PointerDeviceKind.touch &&
                        _lassoLongPressPointer == e.pointer &&
                        _lassoLongPressGlobalPos != null &&
                        (e.position - _lassoLongPressGlobalPos!).distance >
                            10.0) {
                      _cancelLassoLongPressTimer();
                    }
                    if (_imageLongPressPointer == e.pointer &&
                        _imageLongPressGlobalPos != null &&
                        (e.position - _imageLongPressGlobalPos!).distance >
                            10.0) {
                      _cancelImageLongPressTimer();
                    }
                    if (e.kind == PointerDeviceKind.touch &&
                        (_overlayOwnedPointers.contains(e.pointer) ||
                            _overlayTouchPointers.contains(e.pointer))) {
                      _overlayPointerLastSeenMs[e.pointer] =
                          DateTime.now().millisecondsSinceEpoch;
                      return;
                    }
                    if (e.kind == PointerDeviceKind.touch) {
                      if (_palmRejectedPointers.contains(e.pointer)) {
                        return;
                      }
                      if (_stylusBlocksViewport) {
                        _palmRejectedPointers.add(e.pointer);
                        _activeTouchPointers.remove(e.pointer);
                        _activeTouchPositions.remove(e.pointer);
                        _touchPointerLastSeenMs.remove(e.pointer);
                        _tapTouchStarts.remove(e.pointer);
                        _pointerDownPositions.remove(e.pointer);
                        if (_activeTouchPointers.length < 2) {
                          _twoFingerInitialSpan = null;
                        }
                        if (_activeTouchPointers.isEmpty) {
                          _gestureUsedMultiTouch = false;
                        }
                        return;
                      }
                      _activeTouchPositions[e.pointer] = e.position;
                      _touchPointerLastSeenMs[e.pointer] =
                          DateTime.now().millisecondsSinceEpoch;
                      if (PalmRejectionFilter.isLikelyPalmTouch(e)) {
                        _tapContaminatedByPalm = true;
                      }
                      if (_isZoomLocked &&
                          _activeTouchPointers.length >= 2) {
                        final it = _activeTouchPositions.values.iterator;
                        if (it.moveNext()) {
                          final Offset p0 = it.current;
                          if (it.moveNext()) {
                            final double span = (p0 - it.current).distance;
                            if (_twoFingerInitialSpan != null &&
                                (span - _twoFingerInitialSpan!).abs() > 14.0) {
                              _showZoomLockPill(
                                scale: _lockedZoomScale ??
                                    _zoomScaleNotifier.value,
                              );
                              _twoFingerInitialSpan = span;
                            }
                          }
                        }
                      }
                    }
                    if (e.kind == PointerDeviceKind.touch &&
                        !_tapMovedTooFar) {
                      final start = _tapTouchStarts[e.pointer];
                      if (start != null && (e.position - start).distance > 28.0) {
                        _tapMovedTooFar = true;
                      }
                    }

                    final bool isTouchPan = e.kind == PointerDeviceKind.touch &&
                        !_gestureUsedMultiTouch &&
                        _activeTouchPointers.length == 1 &&
                        _activeTouchPointers.contains(e.pointer);
                    final bool isStylusPan = _stylusPanMode &&
                        _isStylusDown &&
                        e.down &&
                        (e.kind == PointerDeviceKind.stylus ||
                            e.kind == PointerDeviceKind.invertedStylus);
                    if (useSmartVerticalPan &&
                        _computeAllowZoomPan(appState) &&
                        !_isOverlayDragging &&
                        _overlayTouchPointers.isEmpty &&
                        !_stylusBlocksViewport &&
                        !_isDrawingPointerDown &&
                        _croppingImageId == null &&
                        (isTouchPan || isStylusPan)) {
                      final m = _transformController.value;
                      final double scale =
                          m.getMaxScaleOnAxis().clamp(0.35, 4.0);
                      final double maxPageW = _maxVerticalPageWidth(notebook);
                      final double scaledW = (maxPageW + 48.0) * scale;
                      final bool canPanHorizontal =
                          appState.freePaperMovement || scaledW > vpSize.width;

                      final step = _smartScrollTracker.addMove(
                        delta: e.delta,
                        timeUs: e.timeStamp.inMicroseconds,
                        scrollMult: scrollMult,
                        canPanHorizontal: canPanHorizontal,
                        requireActivationThreshold:
                            isTouchPan && !_stylusPanMode,
                      );
                      if (!step.active) {
                        return;
                      }

                      final int scrollNowMs =
                          DateTime.now().millisecondsSinceEpoch;
                      if ((scrollNowMs - _lastScrollBusyPingMs) >= 250) {
                        _lastScrollBusyPingMs = scrollNowMs;
                        _appStateRef.notifyViewportScrollActivity();
                      }
                      _applySmartScrollDelta(
                        notebook,
                        appState,
                        vpSize,
                        step.dx,
                        step.dy,
                        isFling: false,
                      );
                    }
                  },
                  onPointerUp: (e) {
                    if (_lassoLongPressPointer == e.pointer) {
                      _cancelLassoLongPressTimer();
                    }
                    if (_imageLongPressPointer == e.pointer) {
                      _cancelImageLongPressTimer();
                    }
                    if (e.kind == PointerDeviceKind.stylus ||
                        e.kind == PointerDeviceKind.invertedStylus) {
                      _overlayOwnedPointers.remove(e.pointer);
                      _releaseOverlayPointer(e.pointer);
                      if (!_stylusPanMode) {
                        _markStylusActivityCooldown();
                      } else {
                        _lockedMatrixDuringStylus = null;
                        _lockedWhiteboardMatrixDuringStylus = null;
                      }
                      if (_stylusPanMode && useSmartVerticalPan) {
                        if (!_isOverlayDragging &&
                            _overlayTouchPointers.isEmpty &&
                            _pullAddProgressNotifier.value < 0.1) {
                          final fling = _smartScrollTracker.computeFlingLaunch(
                            upTimeUs: e.timeStamp.inMicroseconds,
                            scrollMult: scrollMult,
                          );
                          if (fling.shouldFling) {
                            _startScrollFling(fling.vx, fling.vy);
                          }
                        }
                        _finishPullToAddIfReady(notebook);
                        _resetPanTracking();
                      }
                      if (_isStylusDown || _isDrawingPointerDown) {
                        _isStylusDown = false;
                        _isDrawingPointerDown = false;
                        _syncStylusDrawingState();
                        _bumpViewportGate();
                      }
                      return;
                    }
                    if (e.kind != PointerDeviceKind.touch) return;
                    _releaseOverlayPointer(e.pointer);
                    if (_overlayOwnedPointers.remove(e.pointer)) {
                      _pointerDownPositions.remove(e.pointer);
                      _activeTouchPointers.remove(e.pointer);
                      _activeTouchPositions.remove(e.pointer);
                      _touchPointerLastSeenMs.remove(e.pointer);
                      _tapTouchStarts.remove(e.pointer);
                      if (_activeTouchPointers.isEmpty) {
                        _gestureUsedMultiTouch = false;
                      }
                      return;
                    }
                    final bool wasRejectedPalm =
                        _palmRejectedPointers.remove(e.pointer);
                    final bool wasMultiTouch = _activeTouchPointers.length >= 2;
                    final bool wasSingleTouchPan = !_gestureUsedMultiTouch &&
                        _activeTouchPointers.length == 1 &&
                        _activeTouchPointers.contains(e.pointer);
                    _activeTouchPointers.remove(e.pointer);
                    _activeTouchPositions.remove(e.pointer);
                    _touchPointerLastSeenMs.remove(e.pointer);
                    _pointerDownPositions.remove(e.pointer);
                    if (_activeTouchPointers.length < 2) {
                      _twoFingerInitialSpan = null;
                    }
                    if (_activeTouchPointers.isEmpty) {
                      _touchGestureEndedAt = DateTime.now();
                    }
                    if (wasMultiTouch && _activeTouchPointers.length < 2) {
                      if (_activeTouchPointers.isEmpty) {
                        _gestureUsedMultiTouch = false;
                      }
                      _bumpViewportGate();
                    } else if (_activeTouchPointers.isEmpty &&
                        _gestureUsedMultiTouch) {
                      _gestureUsedMultiTouch = false;
                      _bumpViewportGate();
                    }
                    if (wasRejectedPalm) {
                      if (_activeTouchPointers.isEmpty &&
                          !_isStylusDown &&
                          _isDrawingPointerDown) {
                        _isDrawingPointerDown = false;
                        _syncStylusDrawingState();
                        _bumpViewportGate();
                      }
                      return;
                    }
                    if (useSmartVerticalPan && _activeTouchPointers.isEmpty) {
                      if (wasSingleTouchPan &&
                          _computeAllowZoomPan(appState) &&
                          !_isOverlayDragging &&
                          !_stylusBlocksViewport &&
                          !_isDrawingPointerDown &&
                          _croppingImageId == null &&
                          _pullAddProgressNotifier.value < 0.1) {
                        final fling = _smartScrollTracker.computeFlingLaunch(
                          upTimeUs: e.timeStamp.inMicroseconds,
                          scrollMult: scrollMult,
                        );
                        if (fling.shouldFling) {
                          _startScrollFling(fling.vx, fling.vy);
                        } else if (_viewportDirty) {
                          _scheduleSaveViewportState();
                        }
                      } else if (_viewportDirty) {
                        _scheduleSaveViewportState();
                      }
                      _finishPullToAddIfReady(notebook);
                      _resetPanTracking();
                    }
                    if (_activeTouchPointers.isEmpty &&
                        !_isStylusDown &&
                        _isDrawingPointerDown) {
                      _isDrawingPointerDown = false;
                      _syncStylusDrawingState();
                      _bumpViewportGate();
                    }
                    _tapTouchStarts.remove(e.pointer);
                    if (_tapTouchStarts.isEmpty && _tapTouchStartTime != null) {
                      final elapsed = DateTime.now()
                          .difference(_tapTouchStartTime!)
                          .inMilliseconds;
                      final maxFingers = _tapMaxTouchCount;
                      final moved = _tapMovedTooFar;
                      final palmDirty = _tapContaminatedByPalm;
                      final recentStylus = _lastStylusStrokeEndedAt != null &&
                          DateTime.now()
                                  .difference(_lastStylusStrokeEndedAt!)
                                  .inMilliseconds <
                              320;
                      _tapTouchStartTime = null;
                      _tapMaxTouchCount = 0;
                      _tapMovedTooFar = false;
                      _tapContaminatedByPalm = false;
                      if (appState.quickGesturesEnabled &&
                          !moved &&
                          !palmDirty &&
                          !recentStylus &&
                          elapsed < 440 &&
                          maxFingers >= 2) {
                        // Roll back tiny accidental wobble introduced while 2/3 fingers touched down
                        final Matrix4? pre = _matrixBeforeTouchGesture;
                        if (pre != null) {
                          final Matrix4 cur = _transformController.value;
                          final double dx = (cur.getTranslation().x -
                                  pre.getTranslation().x)
                              .abs();
                          final double dy = (cur.getTranslation().y -
                                  pre.getTranslation().y)
                              .abs();
                          final double ds = (cur.getMaxScaleOnAxis() -
                                  pre.getMaxScaleOnAxis())
                              .abs();
                          if (dx < 18.0 && dy < 18.0 && ds < 0.04) {
                            _transformController.value = pre.clone();
                          }
                        }
                        if (maxFingers == 2) {
                          if (_canTwoFingerUndo(notebook)) {
                            HapticFeedback.selectionClick();
                            _undo(notebook, fromTwoFingerGesture: true);
                          }
                        } else {
                          HapticFeedback.selectionClick();
                          _redo(notebook);
                        }
                      }
                    }
                    if (_activeTouchPointers.isEmpty) {
                      _tapTouchStarts.clear();
                      _tapTouchStartTime = null;
                      _tapMaxTouchCount = 0;
                      _tapMovedTooFar = false;
                      _tapContaminatedByPalm = false;
                    }
                  },
                  onPointerCancel: (e) {
                    if (_lassoLongPressPointer == e.pointer) {
                      _cancelLassoLongPressTimer();
                    }
                    if (_imageLongPressPointer == e.pointer) {
                      _cancelImageLongPressTimer();
                    }
                    _stopScrollFling();
                    _resetPanTracking();
                    if (e.kind == PointerDeviceKind.stylus ||
                        e.kind == PointerDeviceKind.invertedStylus) {
                      _overlayOwnedPointers.remove(e.pointer);
                      _releaseOverlayPointer(e.pointer);
                      if (!_stylusPanMode) {
                        _markStylusActivityCooldown();
                      } else {
                        _lockedMatrixDuringStylus = null;
                        _lockedWhiteboardMatrixDuringStylus = null;
                      }
                      if (_isStylusDown || _isDrawingPointerDown) {
                        _isStylusDown = false;
                        _isDrawingPointerDown = false;
                        _syncStylusDrawingState();
                        _bumpViewportGate();
                      }
                      return;
                    }
                    if (e.kind == PointerDeviceKind.mouse) return;
                    _releaseOverlayPointer(e.pointer);
                    if (_overlayOwnedPointers.remove(e.pointer)) {
                      _pointerDownPositions.remove(e.pointer);
                      _activeTouchPointers.remove(e.pointer);
                      _activeTouchPositions.remove(e.pointer);
                      _touchPointerLastSeenMs.remove(e.pointer);
                      _tapTouchStarts.remove(e.pointer);
                      if (_activeTouchPointers.isEmpty) {
                        _gestureUsedMultiTouch = false;
                      }
                      return;
                    }
                    final bool wasMultiTouch = _activeTouchPointers.length >= 2;
                    _palmRejectedPointers.remove(e.pointer);
                    _activeTouchPointers.remove(e.pointer);
                    _activeTouchPositions.remove(e.pointer);
                    _touchPointerLastSeenMs.remove(e.pointer);
                    _pointerDownPositions.remove(e.pointer);
                    if (_activeTouchPointers.length < 2) {
                      _twoFingerInitialSpan = null;
                    }
                    _rollbackRecentPalmShiftIfNeeded(forceFromCancel: true);
                    if (_activeTouchPointers.isEmpty) {
                      _touchGestureEndedAt = DateTime.now();
                      _gestureUsedMultiTouch = false;
                    }
                    if (wasMultiTouch && _activeTouchPointers.length < 2) {
                      _bumpViewportGate();
                    }
                    if (useSmartVerticalPan && _activeTouchPointers.isEmpty) {
                      _pullAddProgressNotifier.value = 0.0;
                    }
                    if (_activeTouchPointers.isEmpty &&
                        !_isStylusDown &&
                        _isDrawingPointerDown) {
                      _isDrawingPointerDown = false;
                      _syncStylusDrawingState();
                      _bumpViewportGate();
                    }
                    _tapTouchStarts.remove(e.pointer);
                    if (_tapTouchStarts.isEmpty || _activeTouchPointers.isEmpty) {
                      _tapTouchStarts.clear();
                      _tapTouchStartTime = null;
                      _tapMaxTouchCount = 0;
                      _tapMovedTooFar = false;
                      _tapContaminatedByPalm = false;
                    }
                  },
                  child: Stack(
                    key: _viewportStackKey,
                    children: [
                    if (currentPage.isInfiniteWhiteboard ||
                        notebook.isWhiteboard)
                      _buildInfiniteWhiteboardView(
                        notebook,
                        currentPage,
                        currentIdx,
                        appState,
                      )
                    else if (isBook && appState.bookViewMode == BookViewMode.flip)
                      ValueListenableBuilder<int>(
                        valueListenable: _viewportGateNotifier,
                        builder: (_, __, ___) {
                          final bool canSwipeFlip = (_stylusPanMode ||
                                  (!_isStylusDown &&
                                      !_isDrawingPointerDown)) &&
                              (appState.palmRejectionEnabled ||
                                  appState.readOnlyMode ||
                                  _stylusPanMode ||
                                  _activeTool == EditorTool.panZoom);
                          final bool allowTapEdgeFlip = appState.readOnlyMode ||
                              _stylusPanMode ||
                              _activeTool == EditorTool.panZoom;
                          return BookPageFlipView(
                            pageController: _horizontalPageController,
                            pageCount: notebook.pages.length,
                            currentPageIndex: currentIdx,
                            canSwipeFlip: canSwipeFlip,
                            allowTapEdgeFlip: allowTapEdgeFlip,
                            isDarkBackdrop: appState.isDarkMode,
                            customBackdropColor:
                                appState.bookReadingTheme.backdropColor,
                            pageReadingTintColor:
                                appState.bookReadingTheme.pdfTintColor,
                            onPageChanged: (i) {
                              setState(() {
                                _syncCurrentPageIndex(i);
                              });
                              _renderedWindowCenterNotifier.value = i;
                              _prewarmActiveDrawingPage(notebook, i);
                              _prefetchNearbyPdfPages(notebook);
                              _scheduleSaveViewportState();
                            },
                            onFlipSoundTrigger: (forward, intensity) {
                              unawaited(
                                BookFlipSoundService.instance.playFlip(
                                  enabled: appState.bookFlipSoundEnabled,
                                  volume: appState.bookFlipSoundVolume,
                                  forward: forward,
                                  intensity: intensity,
                                ),
                              );
                            },
                            pageBuilder: (ctx, i) {
                              final int safeI = i
                                  .clamp(0, notebook.pages.length - 1)
                                  .toInt();
                              return _buildSinglePageCanvas(
                                notebook,
                                notebook.pages[safeI],
                                safeI,
                              );
                            },
                            pageSizeForIndex: (i) {
                              final int safeI = i
                                  .clamp(0, notebook.pages.length - 1)
                                  .toInt();
                              final p = notebook.pages[safeI];
                              return PaperMetrics.pageSize(
                                isLandscape: p.isLandscape,
                                isInfiniteWhiteboard: p.isInfiniteWhiteboard,
                              );
                            },
                          );
                        },
                      )
                    else if (useVerticalScroll)
                      ValueListenableBuilder<int>(
                        valueListenable: _viewportGateNotifier,
                        child: _buildVerticalContinuousPages(
                          notebook,
                          bookReadingTint: isBook
                              ? appState.bookReadingTheme.pdfTintColor
                              : null,
                        ),
                        builder: (_, __, cachedPages) {
                          final bool blocked = _stylusBlocksViewport;
                          final bool allowPan = _computeAllowZoomPan(appState);
                          return InteractiveViewer(
                            transformationController: _transformController,
                            constrained: false,
                            minScale: 0.35,
                            maxScale: 4.0,
                            panAxis: appState.freePaperMovement
                                ? PanAxis.free
                                : PanAxis.aligned,
                            boundaryMargin: appState.freePaperMovement
                                ? const EdgeInsets.all(800)
                                : const EdgeInsets.symmetric(
                                    horizontal: 360,
                                    vertical: 120,
                                  ),
                            panEnabled: allowPan &&
                                (!useSmartVerticalPan ||
                                    _activeTouchPointers.length >= 2 ||
                                    _gestureUsedMultiTouch),
                            scaleEnabled: !_isZoomLocked &&
                                !_isOverlayDragging &&
                                _overlayTouchPointers.isEmpty &&
                                !blocked &&
                                (!useSmartVerticalPan ||
                                    _activeTouchPointers.length >= 2 ||
                                    _gestureUsedMultiTouch),
                            onInteractionStart: (_) {
                              _lastObservedZoomScale = _transformController
                                  .value
                                  .getMaxScaleOnAxis()
                                  .clamp(0.35, 4.0);
                            },
                            onInteractionUpdate: (details) {
                              _handleInteractiveViewerUpdate(
                                details,
                                controller: _transformController,
                                lockedStylusMatrix: _lockedMatrixDuringStylus,
                                minScale: 0.35,
                                vpSize: vpSize,
                              );
                              if (!_stylusPanMode &&
                                  (_isStylusDown ||
                                      _isStylusHovering ||
                                      _isStylusInCooldown) &&
                                  _lockedMatrixDuringStylus != null) {
                                return;
                              }
                              _updatePullToAddProgress(notebook, vpSize);
                            },
                            onInteractionEnd: (_) {
                              _finishPullToAddIfReady(notebook);
                              if (!_isStylusDown &&
                                  !_isStylusInCooldown &&
                                  !(_scrollFlingTicker?.isActive ?? false)) {
                                _scheduleSaveViewportState();
                              }
                            },
                            child: cachedPages!,
                          );
                        },
                      )
                    else
                      ValueListenableBuilder<int>(
                        valueListenable: _viewportGateNotifier,
                        child: _buildHorizontalFlipPages(notebook),
                        builder: (_, __, cachedFlipPages) {
                          final bool blocked = _stylusBlocksViewport;
                          final bool allowPan = _computeAllowZoomPan(appState);
                          return InteractiveViewer(
                            transformationController: _transformController,
                            minScale: 0.35,
                            maxScale: 4.0,
                            boundaryMargin: const EdgeInsets.all(800),
                            panEnabled: allowPan,
                            scaleEnabled: !_isZoomLocked &&
                                !_isOverlayDragging &&
                                _overlayTouchPointers.isEmpty &&
                                !blocked,
                            onInteractionStart: (_) {
                              _lastObservedZoomScale = _transformController
                                  .value
                                  .getMaxScaleOnAxis()
                                  .clamp(0.35, 4.0);
                            },
                            onInteractionUpdate: (details) {
                              _handleInteractiveViewerUpdate(
                                details,
                                controller: _transformController,
                                lockedStylusMatrix: _lockedMatrixDuringStylus,
                                minScale: 0.35,
                                vpSize: vpSize,
                              );
                            },
                            child: cachedFlipPages!,
                          );
                        },
                      ),

                    // Pull-down-to-add-new-page animated spring pill (vertical continuous mode)
                    if (useVerticalScroll &&
                        !isBook &&
                        !currentPage.isInfiniteWhiteboard &&
                        !notebook.isWhiteboard)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 18,
                        child: IgnorePointer(
                          child: ValueListenableBuilder<double>(
                            valueListenable: _pullAddProgressNotifier,
                            builder: (_, progress, __) {
                              if (progress <= 0.05) {
                                return const SizedBox.shrink();
                              }
                              final bool ready = progress >= 0.85;
                              return Padding(
                                padding: EdgeInsets.only(bottom: progress * 10.0),
                                child: Center(
                                  child: Transform.scale(
                                    scale: ready ? 1.05 : 0.94 + progress * 0.08,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(22),
                                        color: ready
                                            ? EditorColors.activeBlue
                                            : EditorColors.obsidianSurface
                                                .withAlpha(235),
                                        border: Border.all(
                                          color: Colors.white.withAlpha(36),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 8,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              ready
                                                  ? Icons.add_circle_rounded
                                                  : Icons.arrow_downward_rounded,
                                              size: 16,
                                              color: Colors.white,
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              ready
                                                  ? 'Thả tay để thêm trang mới'
                                                  : 'Kéo mạnh để thêm trang mới',
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),

                    // Huawei Notes-style Floating Zoom-Lock Pill (lock icon + tabular % zoom)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 22,
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _zoomLockPillVisibleNotifier,
                        builder: (_, visible, __) {
                          return IgnorePointer(
                            ignoring: !visible,
                            child: AnimatedOpacity(
                              opacity: visible ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 180),
                              child: AnimatedSlide(
                                offset: visible
                                    ? Offset.zero
                                    : const Offset(0, 0.28),
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                child: Center(
                                  child: Listener(
                                    onPointerDown: (e) =>
                                        _acquireOverlayPointer(e.pointer),
                                    onPointerUp: (e) =>
                                        _releaseOverlayPointer(e.pointer),
                                    onPointerCancel: (e) =>
                                        _releaseOverlayPointer(e.pointer),
                                    child: Material(
                                      elevation: 6,
                                      borderRadius: BorderRadius.circular(24),
                                      color: const Color(0xD94B4E56),
                                      child: InkWell(
                                        borderRadius:
                                            BorderRadius.circular(24),
                                        onTap: () => _toggleZoomLock(
                                          currentPage.isInfiniteWhiteboard ||
                                              notebook.isWhiteboard,
                                        ),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(24),
                                            border: Border.all(
                                              color: Colors.white.withAlpha(38),
                                            ),
                                          ),
                                          child: ValueListenableBuilder<double>(
                                            valueListenable: _zoomScaleNotifier,
                                            builder: (_, scale, __) {
                                              final int pct =
                                                  (scale * 100).round();
                                              return Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    _isZoomLocked
                                                        ? Icons.lock_rounded
                                                        : Icons
                                                            .lock_open_rounded,
                                                    size: 16,
                                                    color: _isZoomLocked
                                                        ? const Color(
                                                            0xFF7DD3FC,
                                                          )
                                                        : Colors.white,
                                                  ),
                                                  const SizedBox(width: 7),
                                                  Text(
                                                    '$pct%',
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 13.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      fontFeatures: [
                                                        ui.FontFeature
                                                            .tabularFigures(),
                                                      ],
                                                    ),
                                                  ),
                                                ],
                                              );
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),

                    // Single Viewport-Centered Interactive Ruler (never duplicates on new pages!)
                    if (_rulerVisible)
                      InteractiveRulerOverlay(
                        ruler: _rulerState,
                        onChanged: () => setState(() {}),
                        onClose: () {
                          _clearOverlayPointerLocks();
                          setState(() => _rulerVisible = false);
                        },
                        onDragStart: () => _setOverlayDragging(true),
                        onDragEnd: () => _setOverlayDragging(false),
                      ),

                    // Floating Text Box active pill (since Text Box toggle was moved to 3-dot settings)
                    if (_activeTool == EditorTool.textBox)
                      Positioned(
                        top: 10,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: Material(
                            elevation: 6,
                            borderRadius: BorderRadius.circular(20),
                            color: EditorColors.obsidianSurface.withAlpha(235),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 5),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.text_fields_rounded,
                                    size: 15,
                                    color: EditorColors.activeBlue,
                                  ),
                                  const SizedBox(width: 6),
                                  const Text(
                                    'Đang bật Nhập văn bản (Chạm trang để gõ chữ)',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  GestureDetector(
                                    onTap: () {
                                      _commitActiveTextEdit();
                                      setState(
                                        () => _activeTool = _lastPenTool,
                                      );
                                    },
                                    child: const Icon(
                                      Icons.close_rounded,
                                      size: 17,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                    // Floating Study Tape close pill
                    if (_activeTool == EditorTool.studyTape)
                      Positioned(
                        top: 10,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: Material(
                            elevation: 6,
                            borderRadius: BorderRadius.circular(20),
                            color: EditorColors.obsidianSurface.withAlpha(235),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 5),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.visibility_off_outlined,
                                    size: 15,
                                    color: EditorColors.activeBlue,
                                  ),
                                  const SizedBox(width: 6),
                                  const Text(
                                    'Băng che học thuộc (Chạm băng để ẩn/hiện)',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  GestureDetector(
                                    onTap: () => setState(
                                      () => _activeTool = _lastPenTool,
                                    ),
                                    child: const Icon(
                                      Icons.close_rounded,
                                      size: 17,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                    // Huawei-Notes-style Floating Laser Control Bar (Mode + 6 Neon Colors + Close)
                    if (_activeTool == EditorTool.laserPointer)
                      Positioned(
                        top: 10,
                        left: 12,
                        right: 12,
                        child: Center(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Material(
                              elevation: 8,
                              borderRadius: BorderRadius.circular(24),
                              color:
                                  EditorColors.obsidianSurface.withAlpha(242),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(
                                    color: Colors.white.withAlpha(28),
                                  ),
                                ),
                                child: AnimatedBuilder(
                                  animation: _laserController,
                                  builder: (_, __) {
                                    final mode = _laserController.mode;
                                    final curColor = _laserController.color;
                                    Widget modeChip({
                                      required LaserPointerMode targetMode,
                                      required IconData icon,
                                      required String label,
                                    }) {
                                      final active = mode == targetMode;
                                      return GestureDetector(
                                        onTap: () => _laserController
                                            .setMode(targetMode),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 5),
                                          decoration: BoxDecoration(
                                            color: active
                                                ? EditorColors.activeBlue
                                                    .withAlpha(65)
                                                : Colors.transparent,
                                            borderRadius:
                                                BorderRadius.circular(16),
                                            border: Border.all(
                                              color: active
                                                  ? EditorColors.activeBlue
                                                  : Colors.transparent,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                icon,
                                                size: 15,
                                                color: active
                                                    ? Colors.white
                                                    : Colors.white70,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                label,
                                                style: TextStyle(
                                                  color: active
                                                      ? Colors.white
                                                      : Colors.white70,
                                                  fontSize: 12,
                                                  fontWeight: active
                                                      ? FontWeight.w700
                                                      : FontWeight.w500,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    }

                                    return Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        modeChip(
                                          targetMode: LaserPointerMode.line,
                                          icon: Icons.gesture_rounded,
                                          label: 'Nét',
                                        ),
                                        const SizedBox(width: 4),
                                        modeChip(
                                          targetMode: LaserPointerMode.dot,
                                          icon: Icons
                                              .radio_button_checked_rounded,
                                          label: 'Chỉ điểm',
                                        ),
                                        Container(
                                          width: 1,
                                          height: 18,
                                          margin: const EdgeInsets.symmetric(
                                              horizontal: 8),
                                          color: Colors.white24,
                                        ),
                                        for (final c in LaserPointerController
                                            .presetColors)
                                          GestureDetector(
                                            onTap: () =>
                                                _laserController.setColor(c),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 4),
                                              child: Container(
                                                width: 22,
                                                height: 22,
                                                decoration: BoxDecoration(
                                                  color: c,
                                                  shape: BoxShape.circle,
                                                  border: Border.all(
                                                    color: curColor == c
                                                        ? Colors.white
                                                        : Colors.white30,
                                                    width:
                                                        curColor == c ? 2.5 : 1,
                                                  ),
                                                  boxShadow: curColor == c
                                                      ? [
                                                          BoxShadow(
                                                            color: c.withAlpha(
                                                                180),
                                                            blurRadius: 6,
                                                          ),
                                                        ]
                                                      : null,
                                                ),
                                              ),
                                            ),
                                          ),
                                        Container(
                                          width: 1,
                                          height: 18,
                                          margin: const EdgeInsets.symmetric(
                                              horizontal: 8),
                                          color: Colors.white24,
                                        ),
                                        GestureDetector(
                                          onTap: () {
                                            _laserController.clear();
                                            setState(() =>
                                                _activeTool = _lastPenTool);
                                          },
                                          child: const Padding(
                                            padding: EdgeInsets.all(2),
                                            child: Icon(
                                              Icons.close_rounded,
                                              size: 18,
                                              color: Colors.white70,
                                            ),
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                    // Item 7: Vertically Draggable Left Quick-Pen Favorites Dock flush to left edge (left: 4)
                    if (appState.showFavoritesBar &&
                        appState.favoritePens.isNotEmpty)
                      ValueListenableBuilder<double?>(
                        valueListenable: _favoritesDockTopFractionNotifier,
                        builder: (_, customFraction, __) {
                          const double minTop = 12.0;
                          final double estHeight =
                              92.0 + appState.favoritePens.length * 40.0;
                          final double maxTop = math.max(
                            minTop,
                            vpSize.height - estHeight - 12.0,
                          );
                          final double usableSpan =
                              math.max(0.0, maxTop - minTop);
                          final double effectiveFrac = (customFraction ??
                                  appState.favoritesDockTopFraction ??
                                  0.5)
                              .clamp(0.0, 1.0)
                              .toDouble();
                          final double effectiveTop =
                              (minTop + effectiveFrac * usableSpan)
                                  .clamp(minTop, maxTop)
                                  .toDouble();

                          return Positioned(
                            left: 4,
                            top: effectiveTop,
                            child: QuickPenFavoritesDock(
                              favoritePens: appState.favoritePens,
                              activeTool: _activeTool,
                              activeColor: _effectiveColor,
                              activeWidth: _effectiveWidth,
                              onVerticalDragStart: () {
                                _stopScrollFling();
                                _setOverlayDragging(true);
                              },
                              onVerticalDragDelta: (dy) {
                                if (usableSpan > 0.5) {
                                  final double curFrac =
                                      (_favoritesDockTopFractionNotifier
                                                  .value ??
                                              appState
                                                  .favoritesDockTopFraction ??
                                              0.5)
                                          .clamp(0.0, 1.0)
                                          .toDouble();
                                  final double nextTop =
                                      (minTop + curFrac * usableSpan + dy)
                                          .clamp(minTop, maxTop)
                                          .toDouble();
                                  _favoritesDockTopFractionNotifier.value =
                                      ((nextTop - minTop) / usableSpan)
                                          .clamp(0.0, 1.0)
                                          .toDouble();
                                }
                              },
                              onVerticalDragEnd: () {
                                _setOverlayDragging(false);
                                final double? savedFrac =
                                    _favoritesDockTopFractionNotifier.value;
                                if (savedFrac != null) {
                                  appState.setFavoritesDockTopFraction(
                                    savedFrac,
                                  );
                                }
                              },
                              onSelectPreset: (preset) {
                                setState(() {
                                  final tool = EditorToolX.fromStrokeToolType(
                                    preset.toolType,
                                  );
                                  _activeTool = tool;
                                  if (tool.isPenFamily) _lastPenTool = tool;
                                  if (tool == EditorTool.highlighter) {
                                    _highlighterColor = Color(preset.colorValue);
                                    _highlighterWidth = preset.width;
                                    _highlighterOpacity = preset.opacity;
                                  } else {
                                    _penColor = Color(preset.colorValue);
                                    _penWidth = preset.width;
                                    _penOpacity = preset.opacity;
                                    _pressureSensitivity =
                                        preset.pressureSensitivity;
                                  }
                                  _selectedImageId = null;
                                });
                                _persistPenPrefs();
                              },
                              onRemovePreset: (preset) {
                                appState.toggleStarPen(preset);
                              },
                            ),
                          );
                        },
                      ),

                // Draggable Right-Side Page Number Pill Fast-Scrollbar (zero-delay ValueNotifier updates!)
                if (!currentPage.isInfiniteWhiteboard && !notebook.isWhiteboard)
                  () {
                    final int pageCount = math.max(1, notebook.pages.length);
                    final double trackTop = 14.0;
                    final double trackHeight =
                        math.max(80.0, vpSize.height - 64.0);

                    void scrubToDy(double localDy) {
                      if (pageCount <= 1) return;
                      final double nextFrac =
                          ((localDy - trackTop) / trackHeight).clamp(0.0, 1.0);
                      final int targetPage =
                          (nextFrac * (pageCount - 1)).round();
                      if (useVerticalScroll) {
                        final m = _transformController.value;
                        final scale = m.getMaxScaleOnAxis().clamp(0.5, 4.0);
                        final tx = m.getTranslation().x;
                        final maxScrollY = math.max(
                          0.0,
                          _totalVerticalContentHeight(notebook) -
                              vpSize.height / scale,
                        );
                        final targetTy = -(nextFrac * maxScrollY * scale);
                        _transformController.value = Matrix4.identity()
                          ..translate(tx, targetTy)
                          ..scale(scale, scale);
                        if (_currentPageIndex != targetPage) {
                          _syncCurrentPageIndex(targetPage);
                          if ((targetPage - _renderedWindowCenterNotifier.value)
                                  .abs() >=
                              2) {
                            _renderedWindowCenterNotifier.value = targetPage;
                          }
                        }
                        _scrubPrefetchTimer?.cancel();
                        _scrubPrefetchTimer =
                            Timer(const Duration(milliseconds: 90), () {
                          if (!mounted) return;
                          final curNb = _getNotebook(context, listen: false);
                          if (curNb != null) {
                            _prefetchNearbyPdfPages(curNb);
                          }
                        });
                      } else if (_currentPageIndex != targetPage) {
                        _jumpToPage(targetPage);
                      }
                    }

                    return ValueListenableBuilder<int>(
                      valueListenable: _currentPageIndexNotifier,
                      builder: (_, liveIdx, __) {
                        final int pillIdx = liveIdx.clamp(0, pageCount - 1);
                        final double frac = pageCount <= 1
                            ? 0.0
                            : (pillIdx / (pageCount - 1)).clamp(0.0, 1.0);
                        final double thumbTop = trackTop + frac * trackHeight;

                        return ValueListenableBuilder<bool>(
                          valueListenable: _pageScrollbarExpandedNotifier,
                          builder: (_, expandedVal, __) {
                            final bool isExpanded =
                                expandedVal || _isScrubbingPages;

                            return Positioned(
                              top: thumbTop,
                              right: isExpanded ? 10 : 2,
                              child: GestureDetector(
                                key: const ValueKey<String>(
                                  'editor_page_scrollbar',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  if (!isExpanded) {
                                    _expandPageScrollbar(autoCollapse: true);
                                    return;
                                  }
                                  _schedulePageScrollbarCollapse();
                                  _openPageGridModal(notebook);
                                },
                                onVerticalDragStart: (_) {
                                  _pageScrollbarCollapseTimer?.cancel();
                                  _stopScrollFling();
                                  _scrubPrefetchTimer?.cancel();
                                  _setOverlayDragging(true);
                                  _pageScrollbarExpandedNotifier.value = true;
                                  setState(() {
                                    _isScrubbingPages = true;
                                  });
                                },
                            onVerticalDragUpdate: (d) {
                              final box = _viewportStackKey.currentContext
                                  ?.findRenderObject() as RenderBox?;
                              if (box != null) {
                                final local =
                                    box.globalToLocal(d.globalPosition);
                                scrubToDy(local.dy);
                              }
                            },
                            onVerticalDragEnd: (_) {
                              _scrubPrefetchTimer?.cancel();
                              _setOverlayDragging(false);
                              _renderedWindowCenterNotifier.value =
                                  _currentPageIndex;
                              setState(() {
                                _isScrubbingPages = false;
                              });
                              _schedulePageScrollbarCollapse();
                              _scheduleSaveViewportState();
                              final curNb =
                                  _getNotebook(context, listen: false);
                              if (curNb != null) {
                                _prefetchNearbyPdfPages(curNb);
                              }
                            },
                            onVerticalDragCancel: () {
                              _scrubPrefetchTimer?.cancel();
                              _setOverlayDragging(false);
                              _renderedWindowCenterNotifier.value =
                                  _currentPageIndex;
                              setState(() {
                                _isScrubbingPages = false;
                              });
                              _schedulePageScrollbarCollapse();
                              _scheduleSaveViewportState();
                              final curNb =
                                  _getNotebook(context, listen: false);
                              if (curNb != null) {
                                _prefetchNearbyPdfPages(curNb);
                              }
                            },
                            child: !isExpanded
                                ? Padding(
                                    padding:
                                        const EdgeInsets.fromLTRB(10, 6, 2, 6),
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 180),
                                      curve: Curves.easeOutCubic,
                                      width: 6,
                                      height: 44,
                                      decoration: BoxDecoration(
                                        color: EditorColors.obsidianSurface
                                            .withAlpha(175),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: EditorColors.activeBlue
                                              .withAlpha(155),
                                          width: 1.0,
                                        ),
                                      ),
                                    ),
                                  )
                                : AnimatedContainer(
                                    duration: const Duration(milliseconds: 180),
                                    curve: Curves.easeOutCubic,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: EditorColors.obsidianSurface
                                          .withAlpha(225),
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: EditorColors.activeBlue
                                            .withAlpha(110),
                                      ),
                                      boxShadow: const [
                                        BoxShadow(
                                          color: Colors.black38,
                                          blurRadius: 6,
                                          offset: Offset(0, 2),
                                        ),
                                      ],
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.unfold_more_rounded,
                                          size: 13,
                                          color: EditorColors.activeBlue,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          'Trang ${pillIdx + 1} / $pageCount',
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                          ),
                        );
                          },
                        );
                      },
                    );
                  }(),

                // Pro Lasso Floating Context Menu anchored right next to selection or long-press point
                if (_lassoController.hasSelection ||
                    (_activeTool == EditorTool.lasso &&
                        _lassoLongPressMenuVisible))
                  () {
                    final NotePage activeSelectionPage =
                        (_lassoController.activePageId != null
                                ? notebook.pages
                                    .where(
                                      (p) =>
                                          p.id ==
                                          _lassoController.activePageId,
                                    )
                                    .firstOrNull
                                : null) ??
                            currentPage;
                    final NotePage pasteTargetPage =
                        (_lassoLongPressPageId != null
                                ? notebook.pages
                                    .where(
                                      (p) => p.id == _lassoLongPressPageId,
                                    )
                                    .firstOrNull
                                : null) ??
                            currentPage;
                    final Widget menuWidget = Listener(
                      onPointerDown: (e) => _acquireOverlayPointer(e.pointer),
                      onPointerUp: (e) => _releaseOverlayPointer(e.pointer),
                      onPointerCancel: (e) => _releaseOverlayPointer(e.pointer),
                      child: LassoFloatingMenu(
                        selectedCount: _lassoController.selection.totalCount,
                        hasClipboard: _lassoController.hasClipboard,
                        onCut: () {
                          final updated = _lassoController
                              .cutSelection(activeSelectionPage);
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onCopy: () {
                          _lassoController.copySelection(activeSelectionPage);
                        },
                        onPaste: () {
                          final Offset? targetCenter =
                              _lassoLongPressPageId == pasteTargetPage.id
                                  ? _lassoLongPressPagePos
                                  : null;
                          final updated = _lassoController.pasteClipboard(
                            pasteTargetPage,
                            idGenerator: _uuid.v4,
                            targetCenter: targetCenter,
                          );
                          _commitPage(
                            updated,
                            undoSnapshot: pasteTargetPage,
                          );
                          setState(() {
                            _lassoLongPressMenuVisible = false;
                            _lassoLongPressPagePos = null;
                            _lassoLongPressPageId = null;
                            _lassoLongPressViewportPos = null;
                          });
                        },
                        onSelectAll: () {
                          _lassoController.selectAll(pasteTargetPage);
                        },
                        onDuplicate: () {
                          final updated = _lassoController.duplicateSelection(
                            activeSelectionPage,
                            idGenerator: _uuid.v4,
                          );
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onRotate: () {
                          final updated = _lassoController.rotateSelection(
                            activeSelectionPage,
                            math.pi / 12,
                          );
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onScaleUp: () {
                          final updated = _lassoController.scaleSelection(
                            activeSelectionPage,
                            1.15,
                          );
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onScaleDown: () {
                          final updated = _lassoController.scaleSelection(
                            activeSelectionPage,
                            0.85,
                          );
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onScaleBy: (factor) {
                          final updated = _lassoController.scaleSelection(
                            activeSelectionPage,
                            factor,
                          );
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onSetStrokeWidth: (width) {
                          final updated =
                              _lassoController.setSelectionStrokeWidth(
                            activeSelectionPage,
                            width,
                          );
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onRecolor: (color) {
                          final updated = _lassoController.recolorSelection(
                            activeSelectionPage,
                            // ignore: deprecated_member_use
                            color.value,
                          );
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onDelete: () {
                          final updated = _lassoController
                              .deleteSelection(activeSelectionPage);
                          _commitPage(
                            updated,
                            undoSnapshot: activeSelectionPage,
                          );
                        },
                        onClear: () {
                          _lassoController.clear();
                          setState(() {
                            _lassoLongPressMenuVisible = false;
                            _lassoLongPressPagePos = null;
                            _lassoLongPressPageId = null;
                            _lassoLongPressViewportPos = null;
                          });
                        },
                      ),
                    );

                    return Positioned.fill(
                      child: AnimatedBuilder(
                        animation: Listenable.merge([
                          _transformController,
                          _whiteboardTransformController,
                          _lassoDragOffsetNotifier,
                          _lassoController,
                        ]),
                        child: menuWidget,
                        builder: (_, child) {
                          Offset? anchorTop;
                          Offset? anchorBottom;
                          if (_lassoLongPressMenuVisible &&
                              (_lassoLongPressPagePos != null ||
                                  _lassoLongPressViewportPos != null)) {
                            final Offset? lpAnchor = _lassoLongPressPagePos !=
                                    null
                                ? _pagePointToViewport(
                                    notebook,
                                    pasteTargetPage,
                                    _lassoLongPressPagePos!,
                                    appState,
                                    vpSize,
                                  )
                                : null;
                            anchorTop = lpAnchor ?? _lassoLongPressViewportPos;
                            anchorBottom = anchorTop;
                          } else if (_lassoController.hasSelection &&
                              _lassoController.selectionBounds != null) {
                            final Rect movedBounds = _lassoController
                                .selectionBounds!
                                .shift(_lassoDragOffsetNotifier.value);
                            anchorTop = _pagePointToViewport(
                              notebook,
                              activeSelectionPage,
                              Offset(movedBounds.center.dx, movedBounds.top),
                              appState,
                              vpSize,
                            );
                            anchorBottom = _pagePointToViewport(
                              notebook,
                              activeSelectionPage,
                              Offset(movedBounds.center.dx, movedBounds.bottom),
                              appState,
                              vpSize,
                            );
                          }

                          const double estMenuH = 52.0;
                          const double gap = 14.0;
                          double menuTop = 12.0;
                          Alignment alignment = Alignment.topCenter;
                          if (anchorTop != null) {
                            menuTop = anchorTop.dy - estMenuH - gap;
                            if (menuTop < 10.0) {
                              menuTop =
                                  (anchorBottom?.dy ?? anchorTop.dy) + gap;
                            }
                            final double maxTop = math.max(
                              10.0,
                              vpSize.height - estMenuH - 14.0,
                            );
                            menuTop = menuTop.clamp(10.0, maxTop).toDouble();
                            final double usableW =
                                math.max(1.0, vpSize.width - 24.0);
                            final double alignX =
                                (((anchorTop.dx - 12.0) / usableW) * 2.0 - 1.0)
                                    .clamp(-1.0, 1.0)
                                    .toDouble();
                            alignment = Alignment(alignX, -1.0);
                          }

                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              Positioned(
                                top: menuTop,
                                left: 12,
                                right: 12,
                                child: Align(
                                  alignment: alignment,
                                  heightFactor: 1.0,
                                  child: child!,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    );
                  }(),

                    // Huawei Notes-style Floating "Dán" (Paste Image) Pill anchored above long-press spot
                    if (_imagePasteMenuVisible && _copiedImageClipboard != null)
                      () {
                        final NotePage pasteTargetPage =
                            (_imagePastePageId != null
                                    ? notebook.pages
                                        .where((p) => p.id == _imagePastePageId)
                                        .firstOrNull
                                    : null) ??
                                currentPage;
                        final Widget pastePill = Listener(
                          onPointerDown: (e) =>
                              _acquireOverlayPointer(e.pointer),
                          onPointerUp: (e) =>
                              _releaseOverlayPointer(e.pointer),
                          onPointerCancel: (e) =>
                              _releaseOverlayPointer(e.pointer),
                          child: Material(
                            elevation: 10,
                            borderRadius: BorderRadius.circular(22),
                            color: EditorColors.obsidianSurface.withAlpha(244),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(22),
                                border: Border.all(color: Colors.white12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  InkWell(
                                    onTap: () => _pasteCopiedImageFromMenu(
                                      pasteTargetPage,
                                    ),
                                    borderRadius: BorderRadius.circular(18),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 6,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.content_paste_rounded,
                                            size: 15,
                                            color: EditorColors.activeBlue,
                                          ),
                                          SizedBox(width: 6),
                                          Text(
                                            'Dán',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Container(
                                    width: 1,
                                    height: 16,
                                    color: Colors.white12,
                                  ),
                                  InkWell(
                                    onTap: () {
                                      setState(() {
                                        _imagePasteMenuVisible = false;
                                        _imagePastePagePos = null;
                                        _imagePastePageId = null;
                                        _imagePasteViewportPos = null;
                                      });
                                    },
                                    borderRadius: BorderRadius.circular(14),
                                    child: const Padding(
                                      padding: EdgeInsets.all(6),
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 14,
                                        color: Colors.white60,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );

                        return Positioned.fill(
                          child: AnimatedBuilder(
                            animation: Listenable.merge([
                              _transformController,
                              _whiteboardTransformController,
                            ]),
                            child: pastePill,
                            builder: (_, child) {
                              final Offset? mappedAnchor =
                                  _imagePastePagePos != null
                                      ? _pagePointToViewport(
                                          notebook,
                                          pasteTargetPage,
                                          _imagePastePagePos!,
                                          appState,
                                          vpSize,
                                        )
                                      : null;
                              final Offset anchor = mappedAnchor ??
                                  _imagePasteViewportPos ??
                                  Offset(vpSize.width * 0.5, vpSize.height * 0.4);
                              const double estH = 44.0;
                              const double gap = 14.0;
                              double pillTop = anchor.dy - estH - gap;
                              if (pillTop < 10.0) {
                                pillTop = anchor.dy + gap;
                              }
                              return CustomSingleChildLayout(
                                delegate: _CenteredOverlayPillDelegate(
                                  targetCenterX: anchor.dx,
                                  targetTop: pillTop,
                                  minMargin: 12.0,
                                ),
                                child: child!,
                              );
                            },
                          ),
                        );
                      }(),

                    // Huawei Notes-style Viewport Floating Pill for Selected Image & Inline Crop
                    if ((_activeTool == EditorTool.image ||
                            _activeTool == EditorTool.lasso) &&
                        _selectedImageId != null)
                      () {
                        NotePage? ownerPage;
                        ImageElement? selImg;
                        if (!useVerticalScroll &&
                            !notebook.isWhiteboard &&
                            !currentPage.isInfiniteWhiteboard) {
                          for (final e in currentPage.imageElements) {
                            if (e.id == _selectedImageId) {
                              ownerPage = currentPage;
                              selImg = e;
                              break;
                            }
                          }
                        } else {
                          for (final p in notebook.pages) {
                            for (final e in p.imageElements) {
                              if (e.id == _selectedImageId) {
                                ownerPage = p;
                                selImg = e;
                                break;
                              }
                            }
                            if (selImg != null) break;
                          }
                        }
                        if (ownerPage == null || selImg == null) {
                          return const SizedBox.shrink();
                        }
                        final NotePage targetPage = ownerPage;
                        final ImageElement targetImg = selImg;
                        final bool isCroppingThis =
                            _croppingImageId == targetImg.id;
                        final Widget pillChild = Listener(
                          onPointerDown: (e) =>
                              _acquireOverlayPointer(e.pointer),
                          onPointerUp: (e) =>
                              _releaseOverlayPointer(e.pointer),
                          onPointerCancel: (e) =>
                              _releaseOverlayPointer(e.pointer),
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {},
                            child: isCroppingThis
                                ? _buildInlineCropPill(targetPage, targetImg)
                                : ImageActionPill(
                                    onCropRect: () {
                                      setState(() {
                                        _croppingImageId = targetImg.id;
                                      });
                                      _cropDraftNotifier.value = (
                                        id: targetImg.id,
                                        left: targetImg.cropLeft,
                                        top: targetImg.cropTop,
                                        right: targetImg.cropRight,
                                        bottom: targetImg.cropBottom,
                                      );
                                    },
                                    onCropFreehand: () => _openImageCrop(
                                      targetPage,
                                      targetImg,
                                      ImageCropMode.freehand,
                                    ),
                                    onCopy: () {
                                      _copiedImageClipboard =
                                          targetImg.copyWith(
                                        freehandClipPath:
                                            List<StrokePoint>.from(
                                          targetImg.freehandClipPath,
                                        ),
                                      );
                                      _cropDraftNotifier.value = null;
                                      setState(() {
                                        _selectedImageId = null;
                                        _croppingImageId = null;
                                        _imagePasteMenuVisible = false;
                                        _imagePastePagePos = null;
                                        _imagePastePageId = null;
                                        _imagePasteViewportPos = null;
                                      });
                                      ScaffoldMessenger.of(context)
                                        ..hideCurrentSnackBar()
                                        ..showSnackBar(
                                          const SnackBar(
                                            duration:
                                                Duration(milliseconds: 1800),
                                            content: Text(
                                              'Đã sao chép ảnh — nhấn giữ trên trang để dán',
                                            ),
                                          ),
                                        );
                                    },
                                    onCut: () {
                                      _copiedImageClipboard =
                                          targetImg.copyWith(
                                        freehandClipPath:
                                            List<StrokePoint>.from(
                                          targetImg.freehandClipPath,
                                        ),
                                      );
                                      _lassoController.clear();
                                      _selectedImageId = null;
                                      _croppingImageId = null;
                                      _cropDraftNotifier.value = null;
                                      _imagePasteMenuVisible = false;
                                      _imagePastePagePos = null;
                                      _imagePastePageId = null;
                                      _imagePasteViewportPos = null;
                                      final updated = targetPage.imageElements
                                          .where((e) => e.id != targetImg.id)
                                          .toList();
                                      _commitPage(
                                        targetPage.copyWith(
                                          imageElements: updated,
                                        ),
                                        undoSnapshot: targetPage,
                                      );
                                      ScaffoldMessenger.of(context)
                                        ..hideCurrentSnackBar()
                                        ..showSnackBar(
                                          const SnackBar(
                                            duration:
                                                Duration(milliseconds: 1800),
                                            content: Text(
                                              'Đã cắt ảnh — nhấn giữ trên trang để dán',
                                            ),
                                          ),
                                        );
                                    },
                                    onAddToStickers: () {
                                      context
                                          .read<AppState>()
                                          .addCustomSticker(
                                            targetImg.filePath,
                                          );
                                    },
                                    onDelete: () {
                                      _selectedImageId = null;
                                      _croppingImageId = null;
                                      _cropDraftNotifier.value = null;
                                      final updated = targetPage.imageElements
                                          .where((e) => e.id != targetImg.id)
                                          .toList();
                                      _commitPage(
                                        targetPage.copyWith(
                                          imageElements: updated,
                                        ),
                                        undoSnapshot: targetPage,
                                      );
                                    },
                                  ),
                          ),
                        );

                        return Positioned.fill(
                          child: AnimatedBuilder(
                            animation: Listenable.merge([
                              _transformController,
                              _whiteboardTransformController,
                              _imageDragNotifier,
                            ]),
                            child: pillChild,
                            builder: (_, child) {
                              final drag = _imageDragNotifier.value;
                              final bool draggingThis =
                                  drag != null && drag.id == targetImg.id;
                              final double imgX =
                                  draggingThis ? drag.x : targetImg.x;
                              final double imgY =
                                  draggingThis ? drag.y : targetImg.y;
                              final double imgW =
                                  draggingThis ? drag.w : targetImg.width;
                              final double imgH =
                                  draggingThis ? drag.h : targetImg.height;

                              double anchorCenterX = imgX + imgW * 0.5;
                              double anchorTopY = imgY;
                              double anchorBottomY = imgY + imgH;

                              if (isCroppingThis) {
                                final oldSpanX = math.max(
                                  0.01,
                                  targetImg.cropRight - targetImg.cropLeft,
                                );
                                final oldSpanY = math.max(
                                  0.01,
                                  targetImg.cropBottom - targetImg.cropTop,
                                );
                                final fullW = imgW / oldSpanX;
                                final fullH = imgH / oldSpanY;
                                final fullX = imgX - targetImg.cropLeft * fullW;
                                final fullY = imgY - targetImg.cropTop * fullH;
                                anchorCenterX = fullX + fullW * 0.5;
                                anchorTopY = fullY;
                                anchorBottomY = fullY + fullH;
                              }

                              final Offset? vpTop = _pagePointToViewport(
                                notebook,
                                targetPage,
                                Offset(anchorCenterX, anchorTopY),
                                appState,
                                vpSize,
                              );
                              final Offset? vpBottom = _pagePointToViewport(
                                notebook,
                                targetPage,
                                Offset(anchorCenterX, anchorBottomY),
                                appState,
                                vpSize,
                              );
                              if (vpTop == null ||
                                  vpBottom == null ||
                                  vpBottom.dy < -24.0 ||
                                  vpTop.dy > vpSize.height + 24.0) {
                                return const SizedBox.shrink();
                              }

                              const double estH = 48.0;
                              final double gap = isCroppingThis ? 18.0 : 16.0;
                              double pillTop = vpTop.dy - estH - gap;
                              if (pillTop < 10.0) {
                                pillTop = vpBottom.dy + gap;
                              }
                              final double maxTop = math.max(
                                10.0,
                                vpSize.height - estH - 12.0,
                              );
                              pillTop = pillTop.clamp(10.0, maxTop).toDouble();

                              return CustomSingleChildLayout(
                                delegate: _CenteredOverlayPillDelegate(
                                  targetCenterX: vpTop.dx,
                                  targetTop: pillTop,
                                  minMargin: 12.0,
                                ),
                                child: child!,
                              );
                            },
                          ),
                        );
                      }(),

                    // Busy PDF overlay
                    if (_isBusyPdf)
                      Positioned.fill(
                        child: ColoredBox(
                          color: Colors.black45,
                          child: Center(
                            child: Card(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: const [
                                    CircularProgressIndicator(),
                                    SizedBox(width: 16),
                                    Text('Đang xử lý tệp PDF...'),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Floating Casio fx-880BTG Calculator (1/6 - 1/4 screen landscape, pointer-owned)
                      if (_calculatorVisible)
                        Casio880Overlay(
                          onClose: () {
                            _clearOverlayPointerLocks();
                            setState(() => _calculatorVisible = false);
                          },
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: () => _setOverlayDragging(true),
                          onDragEnd: () => _setOverlayDragging(false),
                        ),
                    ],
                  ),
                ),
              );
              },
            ),
            ),
          ),

          // Docked Zoom Window Panel (when Zoom Window tool is toggled ON)
          if (_zoomWindowEnabled)
            ZoomWindowDock(
              focusRect: _zoomFocusRect,
              pageSize:
                  PaperMetrics.pageSize(isLandscape: currentPage.isLandscape),
              magnifiedPageBuilder: (focusRect) =>
                  _buildZoomedWritingStrip(currentPage, currentIdx, focusRect),
              onStepLeft: () => setState(() {
                _zoomFocusRect = _zoomFocusRect.shift(const Offset(-120, 0));
              }),
              onStepRight: () => setState(() {
                _zoomFocusRect = _zoomFocusRect.shift(const Offset(120, 0));
              }),
              onNewLine: () => setState(() {
                _zoomFocusRect = Rect.fromLTWH(
                  60,
                  _zoomFocusRect.top + 85,
                  _zoomFocusRect.width,
                  _zoomFocusRect.height,
                );
              }),
              onClose: () {
                _clearOverlayPointerLocks();
                setState(() => _zoomWindowEnabled = false);
              },
            ),
        ],
      ),
    );
  }

  // ===========================================================================
  // INFINITE WHITEBOARD (6000 × 6000) + CONTINUOUS VERTICAL PAGES
  // ===========================================================================

  void _centerWhiteboard(Size viewportSize) {
    final tx = viewportSize.width * 0.5 - PaperMetrics.whiteboardCenter.dx;
    final ty = viewportSize.height * 0.5 - PaperMetrics.whiteboardCenter.dy;
    _whiteboardTransformController.value = Matrix4.identity()..translate(tx, ty);
    _whiteboardZoomNotifier.value = 1.0;
    _lastObservedZoomScale = 1.0;
    _zoomScaleNotifier.value = 1.0;
  }

  Widget _buildInfiniteWhiteboardView(
    Notebook notebook,
    NotePage page,
    int pageIndex,
    AppState appState,
  ) {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
        if (!_whiteboardCenteredOnce &&
            viewportSize.width > 0 &&
            viewportSize.height > 0) {
          _whiteboardCenteredOnce = true;
          if (notebook.lastScrollOffsetX != null &&
              notebook.lastScrollOffsetY != null) {
            final double scale =
                (notebook.lastZoomScale ?? 1.0).clamp(0.25, 4.0).toDouble();
            _whiteboardTransformController.value = Matrix4.identity()
              ..translate(
                notebook.lastScrollOffsetX!,
                notebook.lastScrollOffsetY!,
              )
              ..scale(scale, scale);
            _whiteboardZoomNotifier.value = scale;
            _lastObservedZoomScale = scale;
            _zoomScaleNotifier.value = scale;
          } else {
            _centerWhiteboard(viewportSize);
          }
        }

        return Stack(
          children: [
            ValueListenableBuilder<int>(
              valueListenable: _viewportGateNotifier,
              child: _buildSinglePageCanvas(
                notebook,
                page.isInfiniteWhiteboard
                    ? page
                    : page.copyWith(isInfiniteWhiteboard: true),
                pageIndex,
              ),
              builder: (_, __, cachedCanvas) {
                final bool blocked = _stylusBlocksViewport;
                final bool allowWhiteboardPanZoom = !_isOverlayDragging &&
                    _overlayTouchPointers.isEmpty &&
                    (_stylusPanMode ||
                        (!blocked &&
                            (_pointerDownPositions.length >= 2 ||
                                _activeTouchPointers.length >= 2 ||
                                appState.readOnlyMode ||
                                (!_isDrawingPointerDown &&
                                    (appState.palmRejectionEnabled ||
                                        _activeTool == EditorTool.panZoom)))));
                return InteractiveViewer(
                  transformationController: _whiteboardTransformController,
                  constrained: false,
                  minScale: 0.25,
                  maxScale: 4.0,
                  boundaryMargin: const EdgeInsets.all(800),
                  panEnabled: allowWhiteboardPanZoom,
                  scaleEnabled: !_isZoomLocked &&
                      !_isOverlayDragging &&
                      _overlayTouchPointers.isEmpty &&
                      !blocked,
                  onInteractionStart: (_) {
                    _lastObservedZoomScale = _whiteboardTransformController
                        .value
                        .getMaxScaleOnAxis()
                        .clamp(0.25, 4.0);
                  },
                  onInteractionUpdate: (details) {
                    _handleInteractiveViewerUpdate(
                      details,
                      controller: _whiteboardTransformController,
                      lockedStylusMatrix: _lockedWhiteboardMatrixDuringStylus,
                      minScale: 0.25,
                      vpSize: viewportSize,
                      isWhiteboard: true,
                    );
                  },
                  onInteractionEnd: (_) => _scheduleSaveViewportState(),
                  child: cachedCanvas!,
                );
              },
            ),
            // Floating bottom-right Về tâm (Center) + Zoom % pill
            Positioned(
              right: 16,
              bottom: 16,
              child: Material(
                elevation: 6,
                borderRadius: BorderRadius.circular(22),
                color: EditorColors.obsidianSurface.withAlpha(235),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        onTap: () => _centerWhiteboard(viewportSize),
                        borderRadius: BorderRadius.circular(14),
                        child: const Padding(
                          padding:
                              EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.my_location_rounded,
                                size: 15,
                                color: EditorColors.activeBlue,
                              ),
                              SizedBox(width: 5),
                              Text(
                                'Về tâm',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 16,
                        margin: const EdgeInsets.symmetric(horizontal: 6),
                        color: Colors.white12,
                      ),
                      InkWell(
                        onTap: () => _centerWhiteboard(viewportSize),
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 5),
                          child: ValueListenableBuilder<double>(
                            valueListenable: _whiteboardZoomNotifier,
                            builder: (_, zoom, __) => Text(
                              '${(zoom * 100).round()}%',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildVerticalContinuousPages(
    Notebook notebook, {
    Color? bookReadingTint,
  }) {
    // No nested SingleChildScrollView fighting InteractiveViewer!
    // One unified InteractiveViewer handles 144fps 1-finger scroll & 2-finger pinch-zoom cleanly.
    final int liveRadius = _initialTransitionSettled ? 3 : 1;
    final bool useWindowing =
        !_initialTransitionSettled || notebook.pages.length > 8;
    Widget buildMountedPage(int i) {
      final page = notebook.pages[i];
      if (bookReadingTint != null) {
        return Stack(
          children: [
            _buildSinglePageCanvas(notebook, page, i),
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(color: bookReadingTint),
              ),
            ),
          ],
        );
      }
      return _buildSinglePageCanvas(notebook, page, i);
    }

    Widget buildPlaceholder(int i) {
      final page = notebook.pages[i];
      final phSize = PaperMetrics.pageSize(
        isLandscape: page.isLandscape,
        isInfiniteWhiteboard: page.isInfiniteWhiteboard,
      );
      return SizedBox(
        width: phSize.width,
        height: phSize.height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: PaperPalette.of(page.paperColor).background,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < notebook.pages.length; i++) ...[
            KeyedSubtree(
              key: ValueKey('page_${notebook.pages[i].id}'),
              child: useWindowing
                  ? _WindowedPageSlot(
                      windowCenterListenable: _renderedWindowCenterNotifier,
                      pageIndex: i,
                      liveRadius: liveRadius,
                      buildCanvas: () => buildMountedPage(i),
                      buildPlaceholder: () => buildPlaceholder(i),
                    )
                  : buildMountedPage(i),
            ),
            if (i < notebook.pages.length - 1) const SizedBox(height: 14),
          ],
            if (!_isBookMode(notebook)) ...[
              const SizedBox(height: 18),
              GestureDetector(
                onTap: () => _handlePullAddPage(notebook, notebook.pages.last),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  decoration: BoxDecoration(
                    color: EditorColors.obsidianSurface.withAlpha(200),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.add_circle_outline_rounded,
                        size: 16,
                        color: EditorColors.activeBlue,
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Chạm để thêm trang mới',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.white70,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 36),
          ],
        ),
      );
  }

  Widget _buildHorizontalFlipPages(Notebook notebook) {
    return PageView.builder(
      controller: _horizontalPageController,
      physics: !_isStylusDown &&
              !_isDrawingPointerDown &&
              (context.read<AppState>().palmRejectionEnabled ||
                  context.read<AppState>().readOnlyMode ||
                  _activeTool == EditorTool.panZoom)
          ? const PageScrollPhysics()
          : const NeverScrollableScrollPhysics(),
      itemCount: notebook.pages.length,
      onPageChanged: (i) {
        setState(() {
          _syncCurrentPageIndex(i);
        });
        _renderedWindowCenterNotifier.value = i;
        _prewarmActiveDrawingPage(notebook, i);
        _prefetchNearbyPdfPages(notebook);
        _scheduleSaveViewportState();
      },
      itemBuilder: (ctx, i) {
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: _buildSinglePageCanvas(notebook, notebook.pages[i], i),
          ),
        );
      },
    );
  }

  /// Builds a single A4 page with the Two-Layer 144Hz RepaintBoundary split,
  /// interactive overlays, Laser Pointer, Ruler, Bookmark ribbon, and Zoom Box.
  Widget _buildSinglePageCanvas(
    Notebook notebook,
    NotePage page,
    int pageIndex,
  ) {
    if (!_isScrubbingPages &&
        ((pageIndex - _currentPageIndex).abs() <=
            (_initialTransitionSettled ? _pdfPreloadRadius : 0))) {
      _ensurePdfImageLoaded(page.pdfBackgroundPath);
    }
    if (_initialTransitionSettled ||
        (pageIndex - _currentPageIndex).abs() <= 1) {
      for (final img in page.imageElements) {
        _ensureElementImageLoaded(img.filePath);
      }
    }
    final pageSize = PaperMetrics.pageSize(
      isLandscape: page.isLandscape,
      isInfiniteWhiteboard: page.isInfiniteWhiteboard,
    );
    final bool isActivePage = pageIndex == _currentPageIndex;
    final bool isLassoOwner = _lassoController.activePageId == page.id;
    final int effectiveRepaintVersion =
        _repaintVersion + (_pageRepaintVersions[page.id] ?? 0);
    final mediaListenable = _mediaNotifierForPage(page.id);
    final pdfMediaListenable = _pdfMediaNotifierForPage(page.id);

    return Container(
      width: pageSize.width,
      height: pageSize.height,
      decoration: page.isInfiniteWhiteboard
          ? null
          : BoxDecoration(
              border: Border.all(
                color: Colors.black.withAlpha(38),
                width: 1.0,
              ),
            ),
      child: ClipRect(
        child: Stack(
          children: [
            // Layer 0 (Static Cached RepaintBoundary): Paper template & immutable PDF slide background.
            // Isolated from strokes/annotations and scoped to this page's PDF media notifier!
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder<int>(
                  valueListenable: pdfMediaListenable,
                  builder: (_, __, ___) {
                    final ui.Image? pdfBgImg = page.pdfBackgroundPath != null
                        ? _pdfImageCache[page.pdfBackgroundPath!]
                        : null;
                    return RepaintBoundary(
                      child: CustomPaint(
                        size: pageSize,
                        painter: _PageBackgroundPainter(
                          templateType: page.templateType,
                          paperColor: page.paperColor,
                          isLandscape: page.isLandscape,
                          isInfiniteWhiteboard: page.isInfiniteWhiteboard,
                          pdfBackgroundImage: pdfBgImg,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),

            // Layer 1 (Cached RepaintBoundary): Chronological Z-Index Images/Ink/Stencils
            // When Sticky Notes exist, base layer paints everything <= first sticky note's zIndex,
            // and upper slices paint newer images/strokes cleanly ON TOP OF earlier Sticky Notes!
            ...() {
              final sortedStickies = List<StickyNoteElement>.from(page.stickyNotes)
                ..sort((a, b) => a.zIndex.compareTo(b.zIndex));
              final bool hasStickies = sortedStickies.isNotEmpty;
              final int? baseMaxZ =
                  hasStickies ? sortedStickies.first.zIndex : null;
              final bool readOnly = context.read<AppState>().readOnlyMode;

              bool hasCanvasItemInRange(int minExcl, int? maxIncl) {
                bool match(int z) =>
                    z > minExcl && (maxIncl == null || z <= maxIncl);
                return page.strokes.any((s) => match(s.zIndex)) ||
                    page.imageElements.any((e) => match(e.zIndex)) ||
                    page.stencilElements.any((e) => match(e.zIndex));
              }

              return <Widget>[
                Positioned.fill(
                  child: ValueListenableBuilder<int>(
                    valueListenable: _strokeVersionNotifierForPage(page.id),
                    builder: (_, strokeVer, __) {
                      final NotePage livePage = _latestPage(page);
                      final erasingNotifier =
                          _erasingNotifierForPage(livePage.id);
                      final bool canSplitBatches = !hasStickies &&
                          _playingAudioId == null &&
                          !isLassoOwner &&
                          erasingNotifier.value == null &&
                          livePage.strokes.length >= 48;
                      int splitIdx = 0;
                      if (canSplitBatches) {
                        final int candidate =
                            (livePage.strokes.length ~/ 48) * 48;
                        if (candidate > 0) {
                          int maxNonStrokeZ = -0x3fffffff;
                          for (final img in livePage.imageElements) {
                            if (img.zIndex > maxNonStrokeZ) {
                              maxNonStrokeZ = img.zIndex;
                            }
                          }
                          for (final st in livePage.stencilElements) {
                            if (st.zIndex > maxNonStrokeZ) {
                              maxNonStrokeZ = st.zIndex;
                            }
                          }
                          if (maxNonStrokeZ <=
                              livePage.strokes[candidate - 1].zIndex) {
                            splitIdx = candidate;
                          }
                        }
                      }
                      final int? baseCacheKey = splitIdx > 0
                          ? Object.hash(
                              livePage.id,
                              livePage.paperColor,
                              livePage.templateType,
                              livePage.isLandscape,
                              splitIdx,
                              livePage.strokes.first.id,
                              livePage.strokes[splitIdx - 1].id,
                              identityHashCode(livePage.imageElements),
                              identityHashCode(livePage.stencilElements),
                              _selectedImageId,
                              _pageBaseRepaintVersions[livePage.id] ?? 0,
                            )
                          : null;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          RepaintBoundary(
                            child: CustomPaint(
                              size: pageSize,
                              painter: CanvasPainter(
                                page: livePage,
                                elementImageCache: _elementImageCache,
                                lassoSelection: isLassoOwner
                                    ? _lassoController.selection
                                    : const LassoSelection(),
                                lassoSelectionBounds: isLassoOwner
                                    ? _lassoController.selectionBounds
                                    : null,
                                lassoDragOffset: isLassoOwner
                                    ? _lassoDragOffsetNotifier
                                    : null,
                                erasingStrokesNotifier: erasingNotifier,
                                mediaRepaintListenable: mediaListenable,
                                hiddenImageId: _selectedImageId,
                                playingAudioId: _playingAudioId,
                                playingAudioTimeMsNotifier:
                                    (_playingAudioId != null &&
                                            livePage.strokes.any((s) =>
                                                s.audioId == _playingAudioId))
                                        ? _audioPositionMsNotifier
                                        : null,
                                repaintVersion: splitIdx > 0
                                    ? _repaintVersion
                                    : (effectiveRepaintVersion + strokeVer),
                                drawBackground: false,
                                drawOverlays: !hasStickies,
                                drawTapes: false,
                                maxZInclusive: baseMaxZ,
                                strokeStartIndex: splitIdx > 0 ? 0 : null,
                                strokeEndIndex: splitIdx > 0 ? splitIdx : null,
                                drawNonStrokeElements: true,
                                externalCacheKey: baseCacheKey,
                              ),
                            ),
                          ),
                          if (splitIdx > 0 &&
                              splitIdx < livePage.strokes.length)
                            RepaintBoundary(
                              child: CustomPaint(
                                size: pageSize,
                                painter: CanvasPainter(
                                  page: livePage,
                                  elementImageCache: _elementImageCache,
                                  erasingStrokesNotifier: erasingNotifier,
                                  repaintVersion:
                                      effectiveRepaintVersion + strokeVer,
                                  drawBackground: false,
                                  drawOverlays: false,
                                  drawTapes: false,
                                  maxZInclusive: baseMaxZ,
                                  strokeStartIndex: splitIdx,
                                  strokeEndIndex: livePage.strokes.length,
                                  drawNonStrokeElements: false,
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),

                // Layer 2 (144Hz Live Ink Overlay in its own RepaintBoundary — Zero Widget Rebuilds)
                Positioned.fill(
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerHover: (e) => _handlePointerHover(e, page),
                    onPointerDown: (e) => _handlePointerDown(e, page, pageIndex),
                    onPointerMove: (e) => _handlePointerMove(e, page),
                    onPointerUp: (e) => _handlePointerUp(e, page),
                    onPointerCancel: (e) => _handlePointerCancel(e, page),
                    child: _LiveStrokeLayerSlot(
                      pageId: page.id,
                      pageIndex: pageIndex,
                      activeDrawingPageIdListenable:
                          _activeDrawingPageIdNotifier,
                      currentPageIndexListenable: _currentPageIndexNotifier,
                      builder: () => RepaintBoundary(
                        child: CustomPaint(
                          size: pageSize,
                          painter: ActiveStrokePainter(
                            activeStroke: _activeStrokeNotifier,
                            eraserCursor: _eraserCursorNotifier,
                            lassoPath: _lassoPathNotifier,
                            tapeDraftRect: _tapeDraftNotifier,
                            isDarkPaper:
                                page.paperColor == PaperColorType.dark,
                            eraserRadius: _eraserRadius,
                            pageId: page.id,
                            activePageId: _activeDrawingPageIdNotifier,
                            repaintListenable: _liveLayerTickForPage(page.id),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // Laser Pointer Fading Trail Overlay in its own RepaintBoundary
                if (isActivePage ||
                    _laserController.activePageId == page.id ||
                    (_activeTool == EditorTool.laserPointer &&
                        (pageIndex - _currentPageIndex).abs() <= 2))
                  Positioned.fill(
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: LaserPointerPainter(
                            controller: _laserController,
                            pageId: page.id,
                          ),
                        ),
                      ),
                    ),
                  ),

                // Chronological Sticky Notes interleaved with newer Images/Strokes/Stencils
                for (int si = 0; si < sortedStickies.length; si++) ...[
                  _buildStickyNoteOverlay(page, sortedStickies[si], readOnly),
                  if (hasCanvasItemInRange(
                        sortedStickies[si].zIndex,
                        si + 1 < sortedStickies.length
                            ? sortedStickies[si + 1].zIndex
                            : null,
                      ) ||
                      si == sortedStickies.length - 1)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            size: pageSize,
                            painter: CanvasPainter(
                              page: page,
                              elementImageCache: _elementImageCache,
                              lassoSelection: isLassoOwner
                                  ? _lassoController.selection
                                  : const LassoSelection(),
                              lassoSelectionBounds: isLassoOwner
                                  ? _lassoController.selectionBounds
                                  : null,
                              lassoDragOffset: isLassoOwner
                                  ? _lassoDragOffsetNotifier
                                  : null,
                              erasingStrokesNotifier:
                              _erasingNotifierForPage(page.id),
                              mediaRepaintListenable: mediaListenable,
                              hiddenImageId: _selectedImageId,
                              playingAudioId: _playingAudioId,
                              playingAudioTimeMsNotifier: (_playingAudioId != null &&
                                      page.strokes
                                          .any((s) => s.audioId == _playingAudioId))
                                  ? _audioPositionMsNotifier
                                  : null,
                              repaintVersion: effectiveRepaintVersion,
                              drawBackground: false,
                              drawOverlays: si == sortedStickies.length - 1,
                              drawTapes: false,
                              minZExclusive: sortedStickies[si].zIndex,
                              maxZInclusive: si + 1 < sortedStickies.length
                                  ? sortedStickies[si + 1].zIndex
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ];
            }(),

            // Interactive Image Overlays (8 handles; 6-button Pill rendered as outer Stack sibling below)
            for (final img in page.imageElements) _buildImageOverlay(page, img),

            // Interactive Attachment Cards (DOC/PPT/PDF/Files)
            for (final att in page.attachmentElements)
              _buildAttachmentOverlay(page, att),

            // Interactive Stencil Overlays
            for (final st in page.stencilElements)
              _buildStencilOverlay(page, st),

            // Interactive Text Overlays (zero-lag local controller + 144fps drag)
            for (final txt in page.textElements) _buildTextOverlay(page, txt),

            // 100% Opaque & Deletable Study Tape Overlays (ABOVE all strokes!)
            for (final tape in page.tapeElements)
              _buildStudyTapeOverlay(
                page,
                tape,
                context.read<AppState>().readOnlyMode,
              ),

            // Movable Zoom Window Focus Indicator on Active Page (locks page pan while dragging!)
            if (_zoomWindowEnabled && isActivePage)
              Positioned(
                left: _zoomFocusRect.left,
                top: _zoomFocusRect.top,
                child: GestureDetector(
                  onPanStart: (_) => _setOverlayDragging(true),
                  onPanUpdate: (d) {
                    setState(() {
                      _zoomFocusRect = _zoomFocusRect.shift(d.delta);
                    });
                  },
                  onPanEnd: (_) => _setOverlayDragging(false),
                  onPanCancel: () => _setOverlayDragging(false),
                  child: Container(
                    width: _zoomFocusRect.width,
                    height: _zoomFocusRect.height,
                    decoration: BoxDecoration(
                      color: EditorColors.activeBlue.withAlpha(22),
                      border: Border.all(
                        color: EditorColors.activeBlue,
                        width: 2.0,
                      ),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ),

            // Subtle Top-Left Bookmark Ribbon on Bookmarked Pages
            if (page.isBookmarked)
              const Positioned(
                top: 0,
                left: 18,
                child: Icon(
                  Icons.bookmark_rounded,
                  size: 26,
                  color: Color(0xFFD97706),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildZoomedWritingStrip(
    NotePage page,
    int pageIndex,
    Rect focusRect,
  ) {
    final pageSize = PaperMetrics.pageSize(isLandscape: page.isLandscape);
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final scale = (constraints.maxWidth / focusRect.width).clamp(1.6, 3.2);
        return ClipRect(
          child: Transform(
            transform: Matrix4.identity()
              ..scale(scale, scale)
              ..translate(-focusRect.left, -focusRect.top),
            child: SizedBox(
              width: pageSize.width,
              height: pageSize.height,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        size: pageSize,
                        painter: CanvasPainter(
                          page: page,
                          pdfBackgroundImage: page.pdfBackgroundPath != null
                              ? _pdfImageCache[page.pdfBackgroundPath!]
                              : null,
                          elementImageCache: _elementImageCache,
                          repaintVersion: _repaintVersion +
                              (_pageRepaintVersions[page.id] ?? 0),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (e) =>
                          _handlePointerDown(e, page, pageIndex),
                      onPointerMove: (e) => _handlePointerMove(e, page),
                      onPointerUp: (e) => _handlePointerUp(e, page),
                      onPointerCancel: (e) => _handlePointerCancel(e, page),
                      child: RepaintBoundary(
                        child: CustomPaint(
                          size: pageSize,
                          painter: ActiveStrokePainter(
                            activeStroke: _activeStrokeNotifier,
                            eraserCursor: _eraserCursorNotifier,
                            lassoPath: _lassoPathNotifier,
                            tapeDraftRect: _tapeDraftNotifier,
                            isDarkPaper: page.paperColor == PaperColorType.dark,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ===========================================================================
  // INTERACTIVE ELEMENT OVERLAYS (TEXT, IMAGE, STENCIL)
  // ===========================================================================

  Widget _buildStudyTapeOverlay(
    NotePage page,
    TapeElement tape,
    bool readOnly,
  ) {
    final baseColor = Color(tape.colorValue);
    return Positioned(
      left: tape.x,
      top: tape.y,
      width: tape.width,
      height: tape.height,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          final updated = page.tapeElements
              .map((t) => t.id == tape.id
                  ? t.copyWith(isRevealed: !t.isRevealed)
                  : t)
              .toList();
          _commitPage(
            page.copyWith(tapeElements: updated),
            undoSnapshot: page,
          );
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 100% solid opaque fill when unrevealed (0% ink bleed-through!)
            Container(
              decoration: BoxDecoration(
                color: tape.isRevealed
                    ? baseColor.withAlpha(24)
                    : baseColor.withAlpha(255),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: tape.isRevealed
                      ? baseColor.withAlpha(170)
                      : Colors.black.withAlpha(35),
                  width: 1.4,
                ),
              ),
              alignment: Alignment.center,
              child: tape.isRevealed
                  ? null
                  : Text(
                      'Chạm để hiện',
                      style: TextStyle(
                        color: Colors.white.withAlpha(220),
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
            // Crisp 32x32 Delete (`×`) button on the right edge
            if (!readOnly)
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                child: Center(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      final updated = page.tapeElements
                          .where((t) => t.id != tape.id)
                          .toList();
                      _commitPage(
                        page.copyWith(tapeElements: updated),
                        undoSnapshot: page,
                      );
                    },
                    child: SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: Colors.black.withAlpha(110),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.close_rounded,
                            size: 13,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextOverlay(NotePage page, TextElement element) {
    final bool isSelected = _selectedTextId == element.id;
    final bool readOnly = context.read<AppState>().readOnlyMode;
    final bool interactive = !readOnly &&
        (_activeTool == EditorTool.panZoom ||
            _activeTool == EditorTool.textBox ||
            isSelected);

    return _DraggableTextBoxOverlay(
      key: ValueKey('txt_${element.id}'),
      element: element,
      interactive: interactive,
      isSelected: isSelected,
      onSelect: () {
        if (_selectedTextId != element.id) {
          setState(() {
            _selectedTextId = element.id;
            _selectedImageId = null;
            _selectedStencilId = null;
          });
        }
      },
      onDragStart: () => _setOverlayDragging(true),
      onDragEnd: () => _setOverlayDragging(false),
      onCommit: (updatedEl) {
        final updated = page.textElements
            .map((t) => t.id == element.id ? updatedEl : t)
            .toList();
        _commitPage(
          page.copyWith(textElements: updated),
          undoSnapshot: page,
        );
      },
      onDelete: () {
        _editingTextId = null;
        _selectedTextId = null;
        final updated =
            page.textElements.where((t) => t.id != element.id).toList();
        _commitPage(
          page.copyWith(textElements: updated),
          undoSnapshot: page,
        );
      },
      resizeHandle: _buildResizeHandle(),
    );
  }

  Widget _buildInlineCropPill(NotePage page, ImageElement img) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: EditorColors.obsidianSurface.withAlpha(242),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: EditorColors.activeBlue.withAlpha(140)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
            InkWell(
              onTap: () {
                final draft = _cropDraftNotifier.value;
                if (draft != null && draft.id == img.id) {
                  // Compute new on-page bounds matching the trimmed region
                  final oldSpanX = math.max(0.01, img.cropRight - img.cropLeft);
                  final oldSpanY = math.max(0.01, img.cropBottom - img.cropTop);
                  final fullW = img.width / oldSpanX;
                  final fullH = img.height / oldSpanY;
                  final fullX = img.x - img.cropLeft * fullW;
                  final fullY = img.y - img.cropTop * fullH;

                  final newW = math.max(8.0, (draft.right - draft.left) * fullW);
                  final newH = math.max(8.0, (draft.bottom - draft.top) * fullH);
                  final newX = fullX + draft.left * fullW;
                  final newY = fullY + draft.top * fullH;

                  final updated = page.imageElements
                      .map((e) => e.id == img.id
                          ? e.copyWith(
                              x: newX,
                              y: newY,
                              width: newW,
                              height: newH,
                              cropLeft: draft.left,
                              cropTop: draft.top,
                              cropRight: draft.right,
                              cropBottom: draft.bottom,
                              freehandClipPath: const [],
                            )
                          : e)
                      .toList();
                  _commitPage(
                    page.copyWith(imageElements: updated),
                    undoSnapshot: page,
                  );
                }
                _cropDraftNotifier.value = null;
                setState(() => _croppingImageId = null);
              },
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: EditorColors.activeBlue,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.check_rounded, size: 15, color: Colors.white),
                    SizedBox(width: 4),
                    Text(
                      'Xong',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: () {
                _cropDraftNotifier.value = (
                  id: img.id,
                  left: 0.0,
                  top: 0.0,
                  right: 1.0,
                  bottom: 1.0,
                );
              },
              borderRadius: BorderRadius.circular(14),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                child: Text(
                  'Đặt lại',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            InkWell(
              onTap: () {
                _cropDraftNotifier.value = null;
                setState(() => _croppingImageId = null);
              },
              borderRadius: BorderRadius.circular(14),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.close_rounded, size: 15, color: Colors.white70),
                    SizedBox(width: 3),
                    Text(
                      'Hủy',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }

  Widget _buildCropBracketHandle() {
    return SizedBox(
      width: 60,
      height: 60,
      child: Center(
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: EditorColors.activeBlue,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: Colors.white, width: 1.5),
            boxShadow: const [
              BoxShadow(color: Colors.black38, blurRadius: 2.5),
            ],
          ),
        ),
      ),
    );
  }

  /// Sleek 10x10 Huawei-style handle centered inside a 56x56 instant-hit box.
  Widget _buildImageResizeHandle() {
    return SizedBox(
      width: 56,
      height: 56,
      child: Center(
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: EditorColors.activeBlue, width: 1.6),
            boxShadow: const [
              BoxShadow(color: Colors.black26, blurRadius: 2.5),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildImageOverlay(NotePage page, ImageElement img) {
    final bool interactive =
        _activeTool == EditorTool.image || _activeTool == EditorTool.lasso;
    final bool isSelected = interactive && _selectedImageId == img.id;
    final bool isCropping = isSelected && _croppingImageId == img.id;
    final ui.Image? cachedUiImg = _elementImageCache[img.filePath];
    if (cachedUiImg == null && img.filePath.isNotEmpty) {
      _ensureElementImageLoaded(img.filePath);
    }
    final mediaListenable = _mediaNotifierForPage(page.id);
    final bool hasCrop = img.cropLeft > 0.001 ||
        img.cropTop > 0.001 ||
        img.cropRight < 0.999 ||
        img.cropBottom < 0.999 ||
        img.freehandClipPath.isNotEmpty;
    final file = File(img.filePath);

    // IN-PLACE ON-CANVAS RECTANGULAR CROP MODE (144Hz ValueNotifier + zero-slop raw Listener!)
    if (isCropping) {
      final oldSpanX = math.max(0.01, img.cropRight - img.cropLeft);
      final oldSpanY = math.max(0.01, img.cropBottom - img.cropTop);
      final fullW = img.width / oldSpanX;
      final fullH = img.height / oldSpanY;
      final fullX = img.x - img.cropLeft * fullW;
      final fullY = img.y - img.cropTop * fullH;
      final minNormX = (8.0 / fullW).clamp(0.01, 0.45);
      final minNormY = (8.0 / fullH).clamp(0.01, 0.45);
      const double cropPad = 32.0;

      void beginCropDrag(Offset globalPos) {
        final cur = _cropDraftNotifier.value ??
            (
              id: img.id,
              left: img.cropLeft,
              top: img.cropTop,
              right: img.cropRight,
              bottom: img.cropBottom,
            );
        final double canvasScale = (page.isInfiniteWhiteboard
                ? _whiteboardTransformController.value
                : _transformController.value)
            .getMaxScaleOnAxis()
            .clamp(0.25, 4.0);
        _cropDragStart = (
          startGlobal: globalPos,
          left: cur.left,
          top: cur.top,
          right: cur.right,
          bottom: cur.bottom,
          canvasScale: canvasScale,
        );
        _cropDraftNotifier.value = cur;
        _setOverlayDragging(true);
      }

      void updateCropFromStart(
        Offset globalPos,
        ({String id, double left, double top, double right, double bottom})
                Function(
          ({
            Offset startGlobal,
            double left,
            double top,
            double right,
            double bottom,
            double canvasScale,
          }) st,
          Offset localDelta,
        )
            fn,
      ) {
        final st = _cropDragStart;
        if (st == null) return;
        final Offset pageDelta = (globalPos - st.startGlobal) / st.canvasScale;
        final Offset localDelta =
            rotatePageDeltaToLocal(pageDelta, img.rotation);
        _cropDraftNotifier.value = fn(st, localDelta);
      }

      void endCropDrag() {
        _cropDragStart = null;
        _setOverlayDragging(false);
      }

      final Widget staticFullImage = RepaintBoundary(
        child: ValueListenableBuilder<int>(
          valueListenable: mediaListenable,
          builder: (_, __, ___) {
            final ui.Image? liveUiImg = _elementImageCache[img.filePath];
            return liveUiImg != null
                ? CustomPaint(
                    painter: _SelectedImagePainter(
                      image: liveUiImg,
                      cropLeft: 0.0,
                      cropTop: 0.0,
                      cropRight: 1.0,
                      cropBottom: 1.0,
                      filterQuality: FilterQuality.medium,
                    ),
                  )
                : Image.file(
                    file,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.medium,
                    cacheWidth: 1600,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => const SizedBox.expand(),
                  );
          },
        ),
      );

      return ValueListenableBuilder<
          ({String id, double left, double top, double right, double bottom})?>(
        valueListenable: _cropDraftNotifier,
        child: staticFullImage,
        builder: (_, draft, cachedImgChild) {
          final double cl =
              (draft != null && draft.id == img.id) ? draft.left : img.cropLeft;
          final double ct =
              (draft != null && draft.id == img.id) ? draft.top : img.cropTop;
          final double cr = (draft != null && draft.id == img.id)
              ? draft.right
              : img.cropRight;
          final double cb = (draft != null && draft.id == img.id)
              ? draft.bottom
              : img.cropBottom;

          final cropRect = Rect.fromLTRB(
            cl * fullW,
            ct * fullH,
            cr * fullW,
            cb * fullH,
          );
          final uiRect = cropRect.shift(const Offset(cropPad, cropPad));

          return Positioned(
            left: fullX - cropPad,
            top: fullY - cropPad,
            child: Listener(
              onPointerDown: (e) => _acquireOverlayPointer(e.pointer),
              onPointerUp: (e) => _releaseOverlayPointer(e.pointer),
              onPointerCancel: (e) => _releaseOverlayPointer(e.pointer),
              child: Transform.rotate(
                angle: img.rotation,
                child: SizedBox(
                  width: fullW + cropPad * 2,
                  height: fullH + cropPad * 2,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // Static full uncropped image cached in its own RepaintBoundary (0 redraws during drag!)
                      Positioned(
                        left: cropPad,
                        top: cropPad,
                        width: fullW,
                        height: fullH,
                        child: cachedImgChild!,
                      ),
                      // Featherweight 4-rect veil + crisp border overlay
                      Positioned(
                        left: cropPad,
                        top: cropPad,
                        width: fullW,
                        height: fullH,
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _CropVeilOverlayPainter(
                              cropRect: cropRect,
                              borderColor: EditorColors.activeBlue,
                            ),
                          ),
                        ),
                      ),
                      // 4 Zero-Slop Edge-Drag Strips along crop border (always mounted with stable keys)
                      Positioned(
                        left: uiRect.left + 16,
                        top: uiRect.top - 16,
                        width: math.max(1.0, uiRect.width - 32),
                        height: 32,
                        child: IgnorePointer(
                          ignoring: uiRect.width <= 36,
                          child: _DirectDragHandle(
                            key: ValueKey('crop_edge_top_${img.id}'),
                            dragStartSlop: 0.0,
                            onPointerAcquired: _acquireOverlayPointer,
                            onPointerReleased: _releaseOverlayPointer,
                            onDragStart: beginCropDrag,
                            onDragUpdate: (g) => updateCropFromStart(
                              g,
                              (st, d) => (
                                id: img.id,
                                left: st.left,
                                top: (st.top + d.dy / fullH)
                                    .clamp(0.0, st.bottom - minNormY),
                                right: st.right,
                                bottom: st.bottom,
                              ),
                            ),
                            onDragEnd: endCropDrag,
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ),
                      Positioned(
                        left: uiRect.left + 16,
                        top: uiRect.bottom - 16,
                        width: math.max(1.0, uiRect.width - 32),
                        height: 32,
                        child: IgnorePointer(
                          ignoring: uiRect.width <= 36,
                          child: _DirectDragHandle(
                            key: ValueKey('crop_edge_bottom_${img.id}'),
                            dragStartSlop: 0.0,
                            onPointerAcquired: _acquireOverlayPointer,
                            onPointerReleased: _releaseOverlayPointer,
                            onDragStart: beginCropDrag,
                            onDragUpdate: (g) => updateCropFromStart(
                              g,
                              (st, d) => (
                                id: img.id,
                                left: st.left,
                                top: st.top,
                                right: st.right,
                                bottom: (st.bottom + d.dy / fullH)
                                    .clamp(st.top + minNormY, 1.0),
                              ),
                            ),
                            onDragEnd: endCropDrag,
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ),
                      Positioned(
                        left: uiRect.left - 16,
                        top: uiRect.top + 16,
                        width: 32,
                        height: math.max(1.0, uiRect.height - 32),
                        child: IgnorePointer(
                          ignoring: uiRect.height <= 36,
                          child: _DirectDragHandle(
                            key: ValueKey('crop_edge_left_${img.id}'),
                            dragStartSlop: 0.0,
                            onPointerAcquired: _acquireOverlayPointer,
                            onPointerReleased: _releaseOverlayPointer,
                            onDragStart: beginCropDrag,
                            onDragUpdate: (g) => updateCropFromStart(
                              g,
                              (st, d) => (
                                id: img.id,
                                left: (st.left + d.dx / fullW)
                                    .clamp(0.0, st.right - minNormX),
                                top: st.top,
                                right: st.right,
                                bottom: st.bottom,
                              ),
                            ),
                            onDragEnd: endCropDrag,
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ),
                      Positioned(
                        left: uiRect.right - 16,
                        top: uiRect.top + 16,
                        width: 32,
                        height: math.max(1.0, uiRect.height - 32),
                        child: IgnorePointer(
                          ignoring: uiRect.height <= 36,
                          child: _DirectDragHandle(
                            key: ValueKey('crop_edge_right_${img.id}'),
                            dragStartSlop: 0.0,
                            onPointerAcquired: _acquireOverlayPointer,
                            onPointerReleased: _releaseOverlayPointer,
                            onDragStart: beginCropDrag,
                            onDragUpdate: (g) => updateCropFromStart(
                              g,
                              (st, d) => (
                                id: img.id,
                                left: st.left,
                                top: st.top,
                                right: (st.right + d.dx / fullW)
                                    .clamp(st.left + minNormX, 1.0),
                                bottom: st.bottom,
                              ),
                            ),
                            onDragEnd: endCropDrag,
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ),
                      // 8 Zero-Slop Huawei-Style Crop Handles (10x10 visuals in 60x60 hitboxes)
                      // Top-Left
                      Positioned(
                        left: uiRect.left - 30,
                        top: uiRect.top - 30,
                        child: _DirectDragHandle(
                          key: ValueKey('crop_handle_tl_${img.id}'),
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCropDrag,
                          onDragUpdate: (g) => updateCropFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              left: (st.left + d.dx / fullW)
                                  .clamp(0.0, st.right - minNormX),
                              top: (st.top + d.dy / fullH)
                                  .clamp(0.0, st.bottom - minNormY),
                              right: st.right,
                              bottom: st.bottom,
                            ),
                          ),
                          onDragEnd: endCropDrag,
                          child: _buildCropBracketHandle(),
                        ),
                      ),
                      // Top-Center
                      Positioned(
                        left: (uiRect.left + uiRect.right) * 0.5 - 30,
                        top: uiRect.top - 30,
                        child: _DirectDragHandle(
                          key: ValueKey('crop_handle_tc_${img.id}'),
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCropDrag,
                          onDragUpdate: (g) => updateCropFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              left: st.left,
                              top: (st.top + d.dy / fullH)
                                  .clamp(0.0, st.bottom - minNormY),
                              right: st.right,
                              bottom: st.bottom,
                            ),
                          ),
                          onDragEnd: endCropDrag,
                          child: _buildCropBracketHandle(),
                        ),
                      ),
                      // Top-Right
                      Positioned(
                        left: uiRect.right - 30,
                        top: uiRect.top - 30,
                        child: _DirectDragHandle(
                          key: ValueKey('crop_handle_tr_${img.id}'),
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCropDrag,
                          onDragUpdate: (g) => updateCropFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              left: st.left,
                              top: (st.top + d.dy / fullH)
                                  .clamp(0.0, st.bottom - minNormY),
                              right: (st.right + d.dx / fullW)
                                  .clamp(st.left + minNormX, 1.0),
                              bottom: st.bottom,
                            ),
                          ),
                          onDragEnd: endCropDrag,
                          child: _buildCropBracketHandle(),
                        ),
                      ),
                      // Middle-Left
                      Positioned(
                        left: uiRect.left - 30,
                        top: (uiRect.top + uiRect.bottom) * 0.5 - 30,
                        child: _DirectDragHandle(
                          key: ValueKey('crop_handle_ml_${img.id}'),
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCropDrag,
                          onDragUpdate: (g) => updateCropFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              left: (st.left + d.dx / fullW)
                                  .clamp(0.0, st.right - minNormX),
                              top: st.top,
                              right: st.right,
                              bottom: st.bottom,
                            ),
                          ),
                          onDragEnd: endCropDrag,
                          child: _buildCropBracketHandle(),
                        ),
                      ),
                      // Middle-Right
                      Positioned(
                        left: uiRect.right - 30,
                        top: (uiRect.top + uiRect.bottom) * 0.5 - 30,
                        child: _DirectDragHandle(
                          key: ValueKey('crop_handle_mr_${img.id}'),
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCropDrag,
                          onDragUpdate: (g) => updateCropFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              left: st.left,
                              top: st.top,
                              right: (st.right + d.dx / fullW)
                                  .clamp(st.left + minNormX, 1.0),
                              bottom: st.bottom,
                            ),
                          ),
                          onDragEnd: endCropDrag,
                          child: _buildCropBracketHandle(),
                        ),
                      ),
                      // Bottom-Left
                      Positioned(
                        left: uiRect.left - 30,
                        top: uiRect.bottom - 30,
                        child: _DirectDragHandle(
                          key: ValueKey('crop_handle_bl_${img.id}'),
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCropDrag,
                          onDragUpdate: (g) => updateCropFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              left: (st.left + d.dx / fullW)
                                  .clamp(0.0, st.right - minNormX),
                              top: st.top,
                              right: st.right,
                              bottom: (st.bottom + d.dy / fullH)
                                  .clamp(st.top + minNormY, 1.0),
                            ),
                          ),
                          onDragEnd: endCropDrag,
                          child: _buildCropBracketHandle(),
                        ),
                      ),
                      // Bottom-Center
                      Positioned(
                        left: (uiRect.left + uiRect.right) * 0.5 - 30,
                        top: uiRect.bottom - 30,
                        child: _DirectDragHandle(
                          key: ValueKey('crop_handle_bc_${img.id}'),
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCropDrag,
                          onDragUpdate: (g) => updateCropFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              left: st.left,
                              top: st.top,
                              right: st.right,
                              bottom: (st.bottom + d.dy / fullH)
                                  .clamp(st.top + minNormY, 1.0),
                            ),
                          ),
                          onDragEnd: endCropDrag,
                          child: _buildCropBracketHandle(),
                        ),
                      ),
                      // Bottom-Right
                      Positioned(
                        left: uiRect.right - 30,
                        top: uiRect.bottom - 30,
                        child: _DirectDragHandle(
                          key: ValueKey('crop_handle_br_${img.id}'),
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCropDrag,
                          onDragUpdate: (g) => updateCropFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              left: st.left,
                              top: st.top,
                              right: (st.right + d.dx / fullW)
                                  .clamp(st.left + minNormX, 1.0),
                              bottom: (st.bottom + d.dy / fullH)
                                  .clamp(st.top + minNormY, 1.0),
                            ),
                          ),
                          onDragEnd: endCropDrag,
                          child: _buildCropBracketHandle(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
    }

    void beginDrag() {
      _imageDragNotifier.value = (
        id: img.id,
        x: img.x,
        y: img.y,
        w: img.width,
        h: img.height,
      );
      _setOverlayDragging(true);
    }

    void beginMoveOrEdge(Offset globalPos) {
      final double canvasScale = (page.isInfiniteWhiteboard
              ? _whiteboardTransformController.value
              : _transformController.value)
          .getMaxScaleOnAxis()
          .clamp(0.25, 4.0);
      _imageMoveOrEdgeStart = (
        startGlobal: globalPos,
        startX: img.x,
        startY: img.y,
        startW: img.width,
        startH: img.height,
        canvasScale: canvasScale,
      );
      beginDrag();
    }

    void updateEdgeFromStart(
      Offset globalPos,
      ({String id, double x, double y, double w, double h}) Function(
        ({
          Offset startGlobal,
          double startX,
          double startY,
          double startW,
          double startH,
          double canvasScale,
        }) st,
        Offset localDelta,
      )
          transform,
    ) {
      final st = _imageMoveOrEdgeStart;
      if (st == null) return;
      final Offset pageDelta = (globalPos - st.startGlobal) / st.canvasScale;
      final Offset localDelta = rotatePageDeltaToLocal(pageDelta, img.rotation);
      _imageDragNotifier.value = transform(st, localDelta);
    }

    void endDrag() {
      _cornerResizeStart = null;
      _imageMoveOrEdgeStart = null;
      final finalDrag = _imageDragNotifier.value;
      _imageDragNotifier.value = null;
      if (mounted && finalDrag != null && finalDrag.id == img.id) {
        final updated = page.imageElements
            .map((e) => e.id == img.id
                ? e.copyWith(
                    x: finalDrag.x,
                    y: finalDrag.y,
                    width: finalDrag.w,
                    height: finalDrag.h,
                  )
                : e)
            .toList();
        _commitPage(
          page.copyWith(imageElements: updated),
          undoSnapshot: page,
        );
      }
      _setOverlayDragging(false);
    }

    void beginCornerResize(Offset globalPos) {
      final double canvasScale = (page.isInfiniteWhiteboard
              ? _whiteboardTransformController.value
              : _transformController.value)
          .getMaxScaleOnAxis()
          .clamp(0.25, 4.0);
      _cornerResizeStart = (
        startGlobal: globalPos,
        startX: img.x,
        startY: img.y,
        startW: img.width,
        startH: img.height,
        canvasScale: canvasScale,
      );
      beginDrag();
    }

    void updateCornerResize(
      Offset globalPos, {
      required double signX,
      required double signY,
    }) {
      final st = _cornerResizeStart;
      if (st == null) return;
      final Offset screenDelta = globalPos - st.startGlobal;
      final scaled = computeCenterAnchoredCornerScale(
        startX: st.startX,
        startY: st.startY,
        startW: st.startW,
        startH: st.startH,
        pageDx: screenDelta.dx / st.canvasScale,
        pageDy: screenDelta.dy / st.canvasScale,
        signX: signX,
        signY: signY,
        rotation: img.rotation,
        minSize: 32.0,
      );
      _imageDragNotifier.value = (
        id: img.id,
        x: scaled.x,
        y: scaled.y,
        w: scaled.width,
        h: scaled.height,
      );
    }

    void selectThisImage() {
      setState(() {
        _selectedImageId = img.id;
        _croppingImageId = null;
        _selectedTextId = null;
        _selectedStencilId = null;
        _imagePasteMenuVisible = false;
        _imagePastePagePos = null;
        _imagePastePageId = null;
        _imagePasteViewportPos = null;
      });
      _cropDraftNotifier.value = null;
    }

    return ValueListenableBuilder<
        ({String id, double x, double y, double w, double h})?>(
      valueListenable: _imageDragNotifier,
      builder: (_, drag, __) {
        final bool draggingThis = drag != null && drag.id == img.id;
        final double x = draggingThis ? drag.x : img.x;
        final double y = draggingThis ? drag.y : img.y;
        final double w = draggingThis ? drag.w : img.width;
        final double h = draggingThis ? drag.h : img.height;

        // Expand Positioned bounds by 28px when selected so all 8 56x56px handles
        // sit 100% INSIDE hit-test bounds with instant response and zero slop!
        final double pad = isSelected ? 28.0 : 0.0;
        return Positioned(
          left: x - pad,
          top: y - pad,
          width: w + pad * 2,
          height: h + pad * 2,
          child: IgnorePointer(
            ignoring: !interactive,
            child: Listener(
              onPointerDown:
                  isSelected ? (e) => _acquireOverlayPointer(e.pointer) : null,
              onPointerUp:
                  isSelected ? (e) => _releaseOverlayPointer(e.pointer) : null,
              onPointerCancel:
                  isSelected ? (e) => _releaseOverlayPointer(e.pointer) : null,
              child: Transform.rotate(
                angle: img.rotation,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Image body (tap-to-select when unselected; instant drag when selected)
                    Positioned(
                      left: pad,
                      top: pad,
                      width: w,
                      height: h,
                      child: isSelected
                          ? _DirectDragHandle(
                              dragStartSlop: 4.0,
                              onPointerAcquired: _acquireOverlayPointer,
                              onPointerReleased: _releaseOverlayPointer,
                              onTap: selectThisImage,
                              onDragStart: beginMoveOrEdge,
                              onDragUpdate: (g) {
                                final st = _imageMoveOrEdgeStart;
                                if (st == null) return;
                                final pageDelta =
                                    (g - st.startGlobal) / st.canvasScale;
                                _imageDragNotifier.value = (
                                  id: img.id,
                                  x: st.startX + pageDelta.dx,
                                  y: st.startY + pageDelta.dy,
                                  w: st.startW,
                                  h: st.startH,
                                );
                              },
                              onDragEnd: endDrag,
                              child: RepaintBoundary(
                                child: Container(
                                  width: w,
                                  height: h,
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: EditorColors.activeBlue,
                                      width: 1.5,
                                    ),
                                  ),
                                  child: ValueListenableBuilder<int>(
                                    valueListenable: mediaListenable,
                                    builder: (_, __, ___) {
                                      final ui.Image? liveUiImg =
                                          _elementImageCache[img.filePath];
                                      if (liveUiImg != null) {
                                        return CustomPaint(
                                          painter: _SelectedImagePainter(
                                            image: liveUiImg,
                                            cropLeft: img.cropLeft,
                                            cropTop: img.cropTop,
                                            cropRight: img.cropRight,
                                            cropBottom: img.cropBottom,
                                            freehandClipPath:
                                                img.freehandClipPath,
                                          ),
                                        );
                                      }
                                      if (hasCrop) {
                                        return const SizedBox.expand();
                                      }
                                      return Image.file(
                                        file,
                                        fit: BoxFit.contain,
                                        filterQuality: FilterQuality.medium,
                                        cacheWidth: 1600,
                                        gaplessPlayback: true,
                                        errorBuilder: (_, __, ___) =>
                                            Container(
                                          color: Colors.grey.shade200,
                                          alignment: Alignment.center,
                                          child: const Icon(
                                            Icons.broken_image_outlined,
                                            size: 32,
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            )
                          : GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: selectThisImage,
                              child: const SizedBox.expand(),
                            ),
                    ),
                    if (isSelected) ...[
                      // Rotate handle (bottom-center stem)
                      Positioned(
                        left: pad + w * 0.5 - 24,
                        bottom: -24,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            final updated = page.imageElements
                                .map((e) => e.id == img.id
                                    ? e.copyWith(
                                        rotation: e.rotation + math.pi / 12,
                                      )
                                    : e)
                                .toList();
                            _commitPage(
                              page.copyWith(imageElements: updated),
                              undoSnapshot: page,
                            );
                          },
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: Center(
                              child: Container(
                                width: 24,
                                height: 24,
                                decoration: const BoxDecoration(
                                  color: EditorColors.activeBlue,
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.rotate_right_rounded,
                                  size: 14,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // 8 Zero-Slop Huawei-Style Resize Handles (center-anchored uniform corners!)
                      // Top-Left (center-anchored uniform corner scaling)
                      Positioned(
                        left: 0,
                        top: 0,
                        child: _DirectDragHandle(
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCornerResize,
                          onDragUpdate: (g) =>
                              updateCornerResize(g, signX: -1, signY: -1),
                          onDragEnd: endDrag,
                          child: _buildImageResizeHandle(),
                        ),
                      ),
                      // Top-Center
                      Positioned(
                        left: pad + w * 0.5 - 28,
                        top: 0,
                        child: _DirectDragHandle(
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginMoveOrEdge,
                          onDragUpdate: (g) => updateEdgeFromStart(g, (st, d) {
                            final nh = math.max(32.0, st.startH - d.dy);
                            return (
                              id: img.id,
                              x: st.startX,
                              y: st.startY + (st.startH - nh),
                              w: st.startW,
                              h: nh,
                            );
                          }),
                          onDragEnd: endDrag,
                          child: _buildImageResizeHandle(),
                        ),
                      ),
                      // Top-Right (center-anchored uniform corner scaling)
                      Positioned(
                        right: 0,
                        top: 0,
                        child: _DirectDragHandle(
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCornerResize,
                          onDragUpdate: (g) =>
                              updateCornerResize(g, signX: 1, signY: -1),
                          onDragEnd: endDrag,
                          child: _buildImageResizeHandle(),
                        ),
                      ),
                      // Middle-Left
                      Positioned(
                        left: 0,
                        top: pad + h * 0.5 - 28,
                        child: _DirectDragHandle(
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginMoveOrEdge,
                          onDragUpdate: (g) => updateEdgeFromStart(g, (st, d) {
                            final nw = math.max(32.0, st.startW - d.dx);
                            return (
                              id: img.id,
                              x: st.startX + (st.startW - nw),
                              y: st.startY,
                              w: nw,
                              h: st.startH,
                            );
                          }),
                          onDragEnd: endDrag,
                          child: _buildImageResizeHandle(),
                        ),
                      ),
                      // Middle-Right
                      Positioned(
                        right: 0,
                        top: pad + h * 0.5 - 28,
                        child: _DirectDragHandle(
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginMoveOrEdge,
                          onDragUpdate: (g) => updateEdgeFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              x: st.startX,
                              y: st.startY,
                              w: math.max(32.0, st.startW + d.dx),
                              h: st.startH,
                            ),
                          ),
                          onDragEnd: endDrag,
                          child: _buildImageResizeHandle(),
                        ),
                      ),
                      // Bottom-Left (center-anchored uniform corner scaling)
                      Positioned(
                        left: 0,
                        bottom: 0,
                        child: _DirectDragHandle(
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCornerResize,
                          onDragUpdate: (g) =>
                              updateCornerResize(g, signX: -1, signY: 1),
                          onDragEnd: endDrag,
                          child: _buildImageResizeHandle(),
                        ),
                      ),
                      // Bottom-Center
                      Positioned(
                        left: pad + w * 0.5 - 28,
                        bottom: 0,
                        child: _DirectDragHandle(
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginMoveOrEdge,
                          onDragUpdate: (g) => updateEdgeFromStart(
                            g,
                            (st, d) => (
                              id: img.id,
                              x: st.startX,
                              y: st.startY,
                              w: st.startW,
                              h: math.max(32.0, st.startH + d.dy),
                            ),
                          ),
                          onDragEnd: endDrag,
                          child: _buildImageResizeHandle(),
                        ),
                      ),
                      // Bottom-Right (center-anchored uniform corner scaling)
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: _DirectDragHandle(
                          dragStartSlop: 0.0,
                          onPointerAcquired: _acquireOverlayPointer,
                          onPointerReleased: _releaseOverlayPointer,
                          onDragStart: beginCornerResize,
                          onDragUpdate: (g) =>
                              updateCornerResize(g, signX: 1, signY: 1),
                          onDragEnd: endDrag,
                          child: _buildImageResizeHandle(),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildAttachmentOverlay(NotePage page, AttachmentElement att) {
    final ext = att.fileExtension.toUpperCase();
    final Color badgeColor = (ext == 'PPT' || ext == 'PPTX')
        ? const Color(0xFFEA580C)
        : (ext == 'DOC' || ext == 'DOCX')
            ? const Color(0xFF2563EB)
            : (ext == 'PDF')
                ? const Color(0xFFDC2626)
                : const Color(0xFF0F766E);
    final sizeKb = (att.fileSizeBytes / 1024).toStringAsFixed(1);

    return Positioned(
      left: att.x,
      top: att.y,
      child: GestureDetector(
        onPanUpdate: (d) {
          final updated = page.attachmentElements
              .map((a) => a.id == att.id
                  ? a.copyWith(x: a.x + d.delta.dx, y: a.y + d.delta.dy)
                  : a)
              .toList();
          context.read<AppState>().updatePage(
                _activeNotebookId,
                page.copyWith(attachmentElements: updated),
              );
        },
        child: Container(
          width: att.width,
          height: att.height,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: EditorColors.obsidianSurface.withAlpha(240),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white12),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withAlpha(45),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                decoration: BoxDecoration(
                  color: badgeColor,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Text(
                  ext.isEmpty ? 'FILE' : ext,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      att.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '$sizeKb KB',
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Xóa tệp đính kèm',
                icon: const Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: Colors.white70,
                ),
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  final updated = page.attachmentElements
                      .where((a) => a.id != att.id)
                      .toList();
                  _commitPage(
                    page.copyWith(attachmentElements: updated),
                    undoSnapshot: page,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStencilOverlay(NotePage page, StencilElement stencil) {
    final bool isSelected = _selectedStencilId == stencil.id;
    final bool interactive = _activeTool == EditorTool.panZoom || isSelected;

    return Positioned(
      left: stencil.x,
      top: stencil.y,
      child: IgnorePointer(
        ignoring: !interactive,
        child: GestureDetector(
          onTap: () => setState(() {
            _selectedStencilId = stencil.id;
            _selectedTextId = null;
            _selectedImageId = null;
          }),
          onPanStart: (_) => _setOverlayDragging(true),
          onPanUpdate: (d) {
            final updated = page.stencilElements
                .map((s) => s.id == stencil.id
                    ? s.copyWith(x: s.x + d.delta.dx, y: s.y + d.delta.dy)
                    : s)
                .toList();
            context.read<AppState>().updatePage(
                  _activeNotebookId,
                  page.copyWith(stencilElements: updated),
                );
          },
          onPanEnd: (_) => _setOverlayDragging(false),
          onPanCancel: () => _setOverlayDragging(false),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: stencil.width,
                height: stencil.height,
                decoration: BoxDecoration(
                  color: Colors.transparent,
                  border: isSelected
                      ? Border.all(color: EditorColors.activeBlue, width: 1.5)
                      : null,
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              if (isSelected) ...[
                Positioned(
                  top: -14,
                  right: -14,
                  child: _buildMiniCircleButton(
                    icon: Icons.close_rounded,
                    color: const Color(0xFFEF4444),
                    onTap: () {
                      _selectedStencilId = null;
                      final updated = page.stencilElements
                          .where((s) => s.id != stencil.id)
                          .toList();
                      _commitPage(
                        page.copyWith(stencilElements: updated),
                        undoSnapshot: page,
                      );
                    },
                  ),
                ),
                Positioned(
                  top: -14,
                  left: -14,
                  child: _buildMiniCircleButton(
                    icon: Icons.rotate_right_rounded,
                    color: EditorColors.activeBlue,
                    onTap: () {
                      final updated = page.stencilElements
                          .map((s) => s.id == stencil.id
                              ? s.copyWith(rotation: s.rotation + math.pi / 6)
                              : s)
                          .toList();
                      _commitPage(page.copyWith(stencilElements: updated));
                    },
                  ),
                ),
                Positioned(
                  right: -8,
                  bottom: -8,
                  child: GestureDetector(
                    onPanUpdate: (d) {
                      final delta = (d.delta.dx + d.delta.dy) * 0.5;
                      final updated = page.stencilElements
                          .map((s) => s.id == stencil.id
                              ? s.copyWith(
                                  width: math.max(36.0, s.width + delta),
                                  height: math.max(36.0, s.height + delta),
                                )
                              : s)
                          .toList();
                      context.read<AppState>().updatePage(
                            _activeNotebookId,
                            page.copyWith(stencilElements: updated),
                          );
                    },
                    child: _buildResizeHandle(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static const List<int> _stickyPastelColors = [
    0xFFFEF08A, // Vàng
    0xFFFBCFE8, // Hồng
    0xFFBBF7D0, // Xanh lá
    0xFFBAE6FD, // Xanh dương
    0xFFDDD6FE, // Tím
  ];

  Future<void> _editStickyNoteTitle(
    NotePage page,
    StickyNoteElement note,
  ) async {
    final ctrl = TextEditingController(text: note.text);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tiêu đề giấy nhớ'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 2,
          decoration: const InputDecoration(
            hintText: 'Nhập tiêu đề ngắn (tùy chọn)...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || !mounted) return;
    final updated = page.stickyNotes
        .map((s) => s.id == note.id
            ? s.copyWith(text: result, updatedAt: DateTime.now())
            : s)
        .toList();
    _commitPage(page.copyWith(stickyNotes: updated), undoSnapshot: page);
  }

  Widget _buildStickyNoteOverlay(
    NotePage page,
    StickyNoteElement note,
    bool readOnly,
  ) {
    final bgColor = Color(note.colorValue);
    final headerColor = Color.lerp(bgColor, Colors.black, 0.08) ?? bgColor;

    void commitSticky(StickyNoteElement Function(StickyNoteElement s) fn) {
      final updated = page.stickyNotes
          .map((s) => s.id == note.id ? fn(s) : s)
          .toList();
      _commitPage(
        page.copyWith(stickyNotes: updated),
        undoSnapshot: page,
      );
    }

    void beginStickyDrag() {
      _stickyDragNotifier.value = (
        id: note.id,
        x: note.x,
        y: note.y,
        w: note.width,
        h: note.height,
      );
      if (!_isOverlayDragging) {
        _setOverlayDragging(true);
      }
    }

    void updateStickyDrag(
      ({String id, double x, double y, double w, double h}) Function(
        ({String id, double x, double y, double w, double h}) cur,
      ) transform,
    ) {
      final cur = _stickyDragNotifier.value ??
          (id: note.id, x: note.x, y: note.y, w: note.width, h: note.height);
      if (cur.id != note.id) return;
      _stickyDragNotifier.value = transform(cur);
    }

    void endStickyDrag() {
      final finalDrag = _stickyDragNotifier.value;
      _stickyDragNotifier.value = null;
      if (finalDrag != null && finalDrag.id == note.id) {
        commitSticky(
          (s) => s.copyWith(
            x: finalDrag.x,
            y: finalDrag.y,
            width: finalDrag.w,
            height: finalDrag.h,
            updatedAt: DateTime.now(),
          ),
        );
      }
      if (_isOverlayDragging) {
        _setOverlayDragging(false);
      }
    }

    ToolType stickyToolType() {
      switch (_activeTool) {
        case EditorTool.ballpointPen:
          return ToolType.ballpointPen;
        case EditorTool.pencil:
          return ToolType.pencil;
        case EditorTool.brushPen:
          return ToolType.brushPen;
        case EditorTool.highlighter:
          return ToolType.highlighter;
        default:
          return ToolType.fountainPen;
      }
    }

    int stickyInkColorValue() {
      if (_activeTool == EditorTool.highlighter) {
        return _highlighterColor.value;
      }
      // Avoid invisible white ink on bright pastel sticky notes
      final c = _penColor;
      final lum = c.computeLuminance();
      if (lum > 0.88) return 0xFF1E293B;
      return c.value;
    }

    void eraseStickyAt(Offset localPos) {
      final remaining = note.strokes
          .where((s) => !StrokeEngine.hitTestStroke(s, localPos, tolerance: 14.0))
          .toList();
      if (remaining.length != note.strokes.length) {
        commitSticky(
          (s) => s.copyWith(strokes: remaining, updatedAt: DateTime.now()),
        );
      }
    }

    final collapsedLabel = note.text.trim().isNotEmpty
        ? note.text.trim().split('\n').first
        : 'Ghi chú';

    return ValueListenableBuilder<
        ({String id, double x, double y, double w, double h})?>(
      valueListenable: _stickyDragNotifier,
      builder: (_, drag, __) {
        final bool draggingThis = drag != null && drag.id == note.id;
        final double x = draggingThis ? drag.x : note.x;
        final double y = draggingThis ? drag.y : note.y;
        final double w = draggingThis ? drag.w : note.width;
        final double h = draggingThis ? drag.h : note.height;

        return Positioned(
          left: x,
          top: y,
          child: Container(
            width: note.isCollapsed ? math.min(w, 210.0) : w,
            height: note.isCollapsed ? 40.0 : h,
            decoration: BoxDecoration(
              color: note.isTransparent ? bgColor.withAlpha(89) : bgColor,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: Colors.black.withAlpha(note.isTransparent ? 45 : 28),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withAlpha(note.isTransparent ? 20 : 42),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Top Drag Header Bar (zero-rebuild ValueNotifier drag)
                    GestureDetector(
                      onPanStart: readOnly ? null : (_) => beginStickyDrag(),
                      onPanUpdate: readOnly
                          ? null
                          : (d) => updateStickyDrag(
                                (c) => (
                                  id: c.id,
                                  x: c.x + d.delta.dx,
                                  y: c.y + d.delta.dy,
                                  w: c.w,
                                  h: c.h,
                                ),
                              ),
                      onPanEnd: readOnly ? null : (_) => endStickyDrag(),
                      onPanCancel: readOnly ? null : endStickyDrag,
                      child: Container(
                        height: 36,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        decoration: BoxDecoration(
                          color: headerColor,
                          borderRadius: BorderRadius.vertical(
                            top: const Radius.circular(9),
                            bottom: note.isCollapsed
                                ? const Radius.circular(9)
                                : Radius.zero,
                          ),
                        ),
                        child: Row(
                          children: [
                            if (note.isCollapsed)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Text(
                                    collapsedLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFF1E293B),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              )
                            else ...[
                              for (final cVal in _stickyPastelColors)
                                GestureDetector(
                                  onTap: readOnly
                                      ? null
                                      : () => commitSticky(
                                            (s) => s.copyWith(colorValue: cVal),
                                          ),
                                  child: Container(
                                    width: 13,
                                    height: 13,
                                    margin: const EdgeInsets.symmetric(
                                      horizontal: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Color(cVal),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: note.colorValue == cVal
                                            ? const Color(0xFF1E293B)
                                            : Colors.black26,
                                        width:
                                            note.colorValue == cVal ? 1.8 : 1.0,
                                      ),
                                    ),
                                  ),
                                ),
                              const Spacer(),
                              if (!readOnly)
                                Tooltip(
                                  message: note.isTransparent
                                      ? 'Tắt nền trong suốt'
                                      : 'Nền trong suốt',
                                  child: InkWell(
                                    onTap: () => commitSticky(
                                      (s) => s.copyWith(
                                        isTransparent: !s.isTransparent,
                                        updatedAt: DateTime.now(),
                                      ),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.all(3.5),
                                      child: Icon(
                                        Icons.opacity_outlined,
                                        size: 15,
                                        color: note.isTransparent
                                            ? EditorColors.activeBlue
                                            : const Color(0xFF334155),
                                      ),
                                    ),
                                  ),
                                ),
                              if (!readOnly)
                                Tooltip(
                                  message: 'Tiêu đề',
                                  child: InkWell(
                                    onTap: () =>
                                        _editStickyNoteTitle(page, note),
                                    child: const Padding(
                                      padding: EdgeInsets.all(3.5),
                                      child: Icon(
                                        Icons.title_rounded,
                                        size: 15,
                                        color: Color(0xFF334155),
                                      ),
                                    ),
                                  ),
                                ),
                              if (!readOnly && note.strokes.isNotEmpty)
                                Tooltip(
                                  message: 'Xóa nét viết',
                                  child: InkWell(
                                    onTap: () => commitSticky(
                                      (s) => s.copyWith(
                                        strokes: const [],
                                        updatedAt: DateTime.now(),
                                      ),
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.all(3.5),
                                      child: Icon(
                                        Icons.cleaning_services_outlined,
                                        size: 14,
                                        color: Color(0xFF334155),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                            InkWell(
                              onTap: () => commitSticky(
                                (s) => s.copyWith(isCollapsed: !s.isCollapsed),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(3.5),
                                child: Icon(
                                  note.isCollapsed
                                      ? Icons.unfold_more_rounded
                                      : Icons.unfold_less_rounded,
                                  size: 16,
                                  color: const Color(0xFF334155),
                                ),
                              ),
                            ),
                            if (!readOnly)
                              InkWell(
                                onTap: () {
                                  _stickyControllers
                                      .remove(note.id)
                                      ?.dispose();
                                  final updated = page.stickyNotes
                                      .where((s) => s.id != note.id)
                                      .toList();
                                  _commitPage(
                                    page.copyWith(stickyNotes: updated),
                                    undoSnapshot: page,
                                  );
                                },
                                child: const Padding(
                                  padding: EdgeInsets.all(3.5),
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 15,
                                    color: Color(0xFF334155),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    // 144fps Direct M-Pencil 3 Handwriting Canvas Body
                    if (!note.isCollapsed)
                      Expanded(
                        child: ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(9),
                          ),
                          child: Listener(
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: (e) {
                              if (readOnly || !_palmFilter.shouldAccept(e)) {
                                return;
                              }
                              if (!_isOverlayDragging) {
                                _setOverlayDragging(true);
                              }
                              if (_activeTool == EditorTool.eraser) {
                                eraseStickyAt(e.localPosition);
                                return;
                              }
                              final rawP =
                                  (e.pressure > 0 && e.pressure <= 1.0)
                                      ? e.pressure
                                      : 0.55;
                              final pt = StrokePoint(
                                x: e.localPosition.dx,
                                y: e.localPosition.dy,
                                pressure: StrokeEngine.applyMPencilPressureCurve(
                                  rawP,
                                  gamma: _pressureGamma,
                                ),
                                tilt: e.tilt,
                                timestamp:
                                    DateTime.now().millisecondsSinceEpoch,
                              );
                              final width =
                                  _activeTool == EditorTool.highlighter
                                      ? _highlighterWidth * 0.7
                                      : _penWidth.clamp(1.2, 6.0);
                              _activeStickyStrokeNoteId = note.id;
                              _activeStickyStrokeNotifier.value = Stroke(
                                id: _uuid.v4(),
                                toolType: stickyToolType(),
                                colorValue: stickyInkColorValue(),
                                width: width,
                                points: [pt],
                              );
                            },
                            onPointerMove: (e) {
                              if (readOnly) return;
                              if (_activeTool == EditorTool.eraser &&
                                  _isOverlayDragging) {
                                eraseStickyAt(e.localPosition);
                                return;
                              }
                              final current = _activeStickyStrokeNotifier.value;
                              if (_activeStickyStrokeNoteId != note.id ||
                                  current == null) {
                                return;
                              }
                              final rawP =
                                  (e.pressure > 0 && e.pressure <= 1.0)
                                      ? e.pressure
                                      : 0.55;
                              final candidate = StrokePoint(
                                x: e.localPosition.dx,
                                y: e.localPosition.dy,
                                pressure: StrokeEngine.applyMPencilPressureCurve(
                                  rawP,
                                  gamma: _pressureGamma,
                                ),
                                tilt: e.tilt,
                                timestamp:
                                    DateTime.now().millisecondsSinceEpoch,
                              );
                              final filtered = StrokeEngine.filterLivePoint(
                                candidate,
                                current.points,
                                stabilization: _smoothingStrength * 0.65,
                              );
                              if (filtered != null) {
                                _activeStickyStrokeNotifier.value =
                                    current.copyWith(
                                  points: [...current.points, filtered],
                                );
                              }
                            },
                            onPointerUp: (_) {
                              final current = _activeStickyStrokeNotifier.value;
                              if (_activeStickyStrokeNoteId == note.id &&
                                  current != null) {
                                _activeStickyStrokeNotifier.value = null;
                                _activeStickyStrokeNoteId = null;
                                final smoothed =
                                    StrokeEngine.smoothAndNeatenStroke(
                                  current.points,
                                  stabilization: _smoothingStrength * 0.65,
                                  autoNeaten: _autoNeatenEnabled,
                                  toolType: current.toolType,
                                );
                                final finalStroke =
                                    current.copyWith(points: smoothed);
                                commitSticky(
                                  (s) => s.copyWith(
                                    strokes: [...s.strokes, finalStroke],
                                    updatedAt: DateTime.now(),
                                  ),
                                );
                              }
                              if (_isOverlayDragging) {
                                _setOverlayDragging(false);
                              }
                            },
                            onPointerCancel: (_) {
                              if (_activeStickyStrokeNoteId == note.id) {
                                _activeStickyStrokeNotifier.value = null;
                                _activeStickyStrokeNoteId = null;
                              }
                              if (_isOverlayDragging) {
                                _setOverlayDragging(false);
                              }
                            },
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (note.text.trim().isNotEmpty)
                                  Positioned(
                                    left: 8,
                                    right: 8,
                                    top: 4,
                                    child: IgnorePointer(
                                      child: Text(
                                        note.text.trim(),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: const Color(0xFF1E293B)
                                              .withAlpha(190),
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                if (note.strokes.isEmpty &&
                                    note.text.trim().isEmpty)
                                  Center(
                                    child: IgnorePointer(
                                      child: Text(
                                        'Viết tay trực tiếp bằng bút...',
                                        style: TextStyle(
                                          color: const Color(0xFF475569)
                                              .withAlpha(140),
                                          fontSize: 12,
                                          fontStyle: FontStyle.italic,
                                        ),
                                      ),
                                    ),
                                  ),
                                RepaintBoundary(
                                  child: CustomPaint(
                                    painter: _StickyCanvasPainter(
                                      strokes: note.strokes,
                                      activeStrokeNotifier:
                                          _activeStickyStrokeNotifier,
                                      noteId: note.id,
                                      getActiveNoteId: () =>
                                          _activeStickyStrokeNoteId,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                // Bottom-Right Resize Handle (40x40 px stylus-friendly opaque hitbox)
                if (!note.isCollapsed && !readOnly)
                  Positioned(
                    right: -8,
                    bottom: -8,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) => beginStickyDrag(),
                      onPanUpdate: (d) => updateStickyDrag(
                        (c) => (
                          id: c.id,
                          x: c.x,
                          y: c.y,
                          w: math.max(140.0, c.w + d.delta.dx),
                          h: math.max(110.0, c.h + d.delta.dy),
                        ),
                      ),
                      onPanEnd: (_) => endStickyDrag(),
                      onPanCancel: endStickyDrag,
                      child: Container(
                        width: 40,
                        height: 40,
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.drag_handle_rounded,
                          size: 15,
                          color: Colors.black.withAlpha(115),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Sleek 14x14 visual resize dot centered inside a 48x48 stylus-friendly hitbox.
  Widget _buildResizeHandle() {
    return SizedBox(
      width: 48,
      height: 48,
      child: Center(
        child: Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: EditorColors.activeBlue, width: 2.2),
            boxShadow: const [
              BoxShadow(color: Colors.black26, blurRadius: 3),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMiniCircleButton({
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Icon(icon, size: 14, color: Colors.white),
      ),
    );
  }
}

/// Lightweight 144fps CustomPainter for handwritten strokes inside a Sticky Note.
class _StickyCanvasPainter extends CustomPainter {
  final List<Stroke> strokes;
  final ValueNotifier<Stroke?> activeStrokeNotifier;
  final String noteId;
  final String? Function() getActiveNoteId;

  _StickyCanvasPainter({
    required this.strokes,
    required this.activeStrokeNotifier,
    required this.noteId,
    required this.getActiveNoteId,
  }) : super(repaint: activeStrokeNotifier);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    // Paint highlighters first so ink stays crisp on top
    for (final s in strokes) {
      if (s.toolType == ToolType.highlighter) {
        CanvasPainter.paintHighlighterStroke(
          canvas,
          s,
          isDarkPaper: false,
          isSelected: false,
        );
      }
    }
    for (final s in strokes) {
      if (s.toolType != ToolType.highlighter) {
        CanvasPainter.paintInkStroke(canvas, s, isSelected: false);
      }
    }

    // Live 144Hz stroke belonging to this sticky note
    final active = activeStrokeNotifier.value;
    if (active != null && getActiveNoteId() == noteId) {
      if (active.toolType == ToolType.highlighter) {
        CanvasPainter.paintHighlighterStroke(
          canvas,
          active,
          isDarkPaper: false,
          isSelected: false,
        );
      } else {
        CanvasPainter.paintInkStroke(canvas, active, isSelected: false);
      }
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StickyCanvasPainter oldDelegate) {
    return oldDelegate.strokes != strokes || oldDelegate.noteId != noteId;
  }
}

/// High-resolution live painter for the single selected/cropping [ImageElement]
/// inside `_buildImageOverlay` (while [CanvasPainter] hides `hiddenImageId`
/// to guarantee ZERO double-image ghosting during resize/drag/in-place crop).
class _CropVeilOverlayPainter extends CustomPainter {
  final Rect cropRect;
  final Color borderColor;

  const _CropVeilOverlayPainter({
    required this.cropRect,
    required this.borderColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final veilPaint = Paint()..color = Colors.black.withAlpha(120);
    final double l = cropRect.left.clamp(0.0, size.width).toDouble();
    final double t = cropRect.top.clamp(0.0, size.height).toDouble();
    final double r = cropRect.right.clamp(0.0, size.width).toDouble();
    final double b = cropRect.bottom.clamp(0.0, size.height).toDouble();

    if (t > 0) {
      canvas.drawRect(Rect.fromLTRB(0, 0, size.width, t), veilPaint);
    }
    if (b < size.height) {
      canvas.drawRect(Rect.fromLTRB(0, b, size.width, size.height), veilPaint);
    }
    if (l > 0 && b > t) {
      canvas.drawRect(Rect.fromLTRB(0, t, l, b), veilPaint);
    }
    if (r < size.width && b > t) {
      canvas.drawRect(Rect.fromLTRB(r, t, size.width, b), veilPaint);
    }

    canvas.drawRect(
      Rect.fromLTRB(l, t, r, b),
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
  }

  @override
  bool shouldRepaint(covariant _CropVeilOverlayPainter oldDelegate) {
    return oldDelegate.cropRect != cropRect ||
        oldDelegate.borderColor != borderColor;
  }
}

class _SelectedImagePainter extends CustomPainter {
  final ui.Image image;
  final double cropLeft;
  final double cropTop;
  final double cropRight;
  final double cropBottom;
  final List<StrokePoint> freehandClipPath;
  final Rect? dimOutsideRect;
  final FilterQuality filterQuality;

  const _SelectedImagePainter({
    required this.image,
    required this.cropLeft,
    required this.cropTop,
    required this.cropRight,
    required this.cropBottom,
    this.freehandClipPath = const [],
    this.dimOutsideRect,
    this.filterQuality = FilterQuality.high,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final dst = Offset.zero & size;
    final src = Rect.fromLTRB(
      cropLeft.clamp(0.0, 0.99) * image.width,
      cropTop.clamp(0.0, 0.99) * image.height,
      cropRight.clamp(0.01, 1.0) * image.width,
      cropBottom.clamp(0.01, 1.0) * image.height,
    );

    canvas.save();
    if (freehandClipPath.length >= 3) {
      final path = Path()
        ..moveTo(
          freehandClipPath.first.x * size.width,
          freehandClipPath.first.y * size.height,
        );
      for (int i = 1; i < freehandClipPath.length; i++) {
        path.lineTo(
          freehandClipPath[i].x * size.width,
          freehandClipPath[i].y * size.height,
        );
      }
      path.close();
      canvas.clipPath(path);
    }

    canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()
        ..filterQuality = filterQuality
        ..isAntiAlias = true,
    );

    // Optional dimmed outer veil for in-place on-canvas rectangular cropping
    if (dimOutsideRect != null) {
      final veil = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(dst)
        ..addRect(dimOutsideRect!);
      canvas.drawPath(
        veil,
        Paint()..color = Colors.black.withAlpha(120),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SelectedImagePainter oldDelegate) {
    return oldDelegate.image != image ||
        oldDelegate.cropLeft != cropLeft ||
        oldDelegate.cropTop != cropTop ||
        oldDelegate.cropRight != cropRight ||
        oldDelegate.cropBottom != cropBottom ||
        oldDelegate.freehandClipPath != freehandClipPath ||
        oldDelegate.dimOutsideRect != dimOutsideRect ||
        oldDelegate.filterQuality != filterQuality;
  }
}

/// Zero-lag, draggable & deletable Text Box overlay.
/// Owns its own [TextEditingController] & [FocusNode] so typing NEVER triggers
/// per-keystroke [AppState.updatePage] rebuilds (commits on focus loss,
/// editing complete, or 500ms debounce), while dragging & resizing run at 144fps
/// via a local [ValueNotifier].
class _DraggableTextBoxOverlay extends StatefulWidget {
  final TextElement element;
  final bool interactive;
  final bool isSelected;
  final VoidCallback onSelect;
  final VoidCallback onDragStart;
  final VoidCallback onDragEnd;
  final ValueChanged<TextElement> onCommit;
  final VoidCallback onDelete;
  final Widget resizeHandle;

  const _DraggableTextBoxOverlay({
    super.key,
    required this.element,
    required this.interactive,
    required this.isSelected,
    required this.onSelect,
    required this.onDragStart,
    required this.onDragEnd,
    required this.onCommit,
    required this.onDelete,
    required this.resizeHandle,
  });

  @override
  State<_DraggableTextBoxOverlay> createState() =>
      _DraggableTextBoxOverlayState();
}

class _DraggableTextBoxOverlayState extends State<_DraggableTextBoxOverlay> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  final ValueNotifier<({double x, double y, double w, double h})?> _dragNotifier =
      ValueNotifier(null);
  Timer? _debounceTimer;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.element.text);
    _focusNode = FocusNode();
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant _DraggableTextBoxOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focusNode.hasFocus &&
        widget.element.text != oldWidget.element.text &&
        _controller.text != widget.element.text) {
      _controller.text = widget.element.text;
    }
  }

  void _onFocusChange() {
    if (_focusNode.hasFocus) {
      widget.onSelect();
    } else {
      _debounceTimer?.cancel();
      _commitTextIfChanged();
    }
    if (mounted) setState(() {});
  }

  void _commitTextIfChanged() {
    if (_controller.text != widget.element.text) {
      widget.onCommit(widget.element.copyWith(text: _controller.text));
    }
  }

  void _scheduleDebounceCommit() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) _commitTextIfChanged();
    });
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _controller.dispose();
    _dragNotifier.dispose();
    super.dispose();
  }

  void _beginDrag() {
    widget.onSelect();
    _dragNotifier.value = (
      x: widget.element.x,
      y: widget.element.y,
      w: widget.element.width,
      h: widget.element.height,
    );
    widget.onDragStart();
  }

  void _endDrag() {
    final finalBox = _dragNotifier.value;
    _dragNotifier.value = null;
    if (finalBox != null) {
      widget.onCommit(
        widget.element.copyWith(
          x: finalBox.x,
          y: finalBox.y,
          width: finalBox.w,
          height: finalBox.h,
          text: _controller.text,
        ),
      );
    }
    widget.onDragEnd();
  }

  @override
  Widget build(BuildContext context) {
    final bool showChrome = widget.isSelected || _focusNode.hasFocus;

    return ValueListenableBuilder<({double x, double y, double w, double h})?>(
      valueListenable: _dragNotifier,
      builder: (_, drag, __) {
        final double x = drag?.x ?? widget.element.x;
        final double y = drag?.y ?? widget.element.y;
        final double w = drag?.w ?? widget.element.width;
        final double h = drag?.h ?? widget.element.height;

        return Positioned(
          left: x,
          top: y,
          child: IgnorePointer(
            ignoring: !widget.interactive,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: w,
                  constraints: BoxConstraints(minHeight: h),
                  decoration: BoxDecoration(
                    color: _focusNode.hasFocus
                        ? Colors.white.withAlpha(230)
                        : Colors.transparent,
                    border: showChrome
                        ? Border.all(color: EditorColors.activeBlue, width: 1.5)
                        : null,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Crisp Top Drag Handle Bar + A- / A+ / Bold / Delete
                      if (showChrome)
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onPanStart: (_) => _beginDrag(),
                          onPanUpdate: (d) {
                            final cur = _dragNotifier.value;
                            if (cur == null) return;
                            _dragNotifier.value = (
                              x: cur.x + d.delta.dx,
                              y: cur.y + d.delta.dy,
                              w: cur.w,
                              h: cur.h,
                            );
                          },
                          onPanEnd: (_) => _endDrag(),
                          onPanCancel: _endDrag,
                          child: Container(
                            height: 28,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: const BoxDecoration(
                              color: EditorColors.obsidianSurface,
                              borderRadius: BorderRadius.vertical(
                                top: Radius.circular(6),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.drag_indicator_rounded,
                                  size: 15,
                                  color: Colors.white60,
                                ),
                                const SizedBox(width: 4),
                                InkWell(
                                  onTap: () => widget.onCommit(
                                    widget.element.copyWith(
                                      text: _controller.text,
                                      fontSize: (widget.element.fontSize - 2.0)
                                          .clamp(10.0, 48.0),
                                    ),
                                  ),
                                  child: const Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      'A-',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                                InkWell(
                                  onTap: () => widget.onCommit(
                                    widget.element.copyWith(
                                      text: _controller.text,
                                      fontSize: (widget.element.fontSize + 2.0)
                                          .clamp(10.0, 48.0),
                                    ),
                                  ),
                                  child: const Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      'A+',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                                InkWell(
                                  onTap: () => widget.onCommit(
                                    widget.element.copyWith(
                                      text: _controller.text,
                                      isBold: !widget.element.isBold,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 2,
                                    ),
                                    child: Icon(
                                      Icons.format_bold_rounded,
                                      size: 15,
                                      color: widget.element.isBold
                                          ? EditorColors.activeBlue
                                          : Colors.white,
                                    ),
                                  ),
                                ),
                                const Spacer(),
                                InkWell(
                                  onTap: widget.onDelete,
                                  child: const Padding(
                                    padding: EdgeInsets.all(3),
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 15,
                                      color: Color(0xFFEF4444),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      // Zero-lag local TextField (commits on blur/debounce, never per-keystroke!)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: TextField(
                          controller: _controller,
                          focusNode: _focusNode,
                          maxLines: null,
                          onTap: widget.onSelect,
                          onChanged: (_) => _scheduleDebounceCommit(),
                          onEditingComplete: () {
                            _debounceTimer?.cancel();
                            _commitTextIfChanged();
                            _focusNode.unfocus();
                          },
                          style: TextStyle(
                            fontSize: widget.element.fontSize,
                            color: Color(widget.element.colorValue),
                            fontWeight: widget.element.isBold
                                ? FontWeight.bold
                                : FontWeight.normal,
                            fontStyle: widget.element.isItalic
                                ? FontStyle.italic
                                : FontStyle.normal,
                          ),
                          decoration: const InputDecoration(
                            isDense: true,
                            filled: false,
                            fillColor: Colors.transparent,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            disabledBorder: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                            hintText: 'Nhập văn bản / PTHH...',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Bottom-Right Resize Handle (40x40 stylus-friendly opaque hitbox)
                if (showChrome)
                  Positioned(
                    right: -20,
                    bottom: -20,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) => _beginDrag(),
                      onPanUpdate: (d) {
                        final cur = _dragNotifier.value;
                        if (cur == null) return;
                        _dragNotifier.value = (
                          x: cur.x,
                          y: cur.y,
                          w: math.max(110.0, cur.w + d.delta.dx),
                          h: math.max(44.0, cur.h + d.delta.dy),
                        );
                      },
                      onPanEnd: (_) => _endDrag(),
                      onPanCancel: _endDrag,
                      child: widget.resizeHandle,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _EditorUndoEntry {
  final NotePage? pageSnapshot;
  final List<NotePage>? notebookPagesSnapshot;
  final int? activePageIndex;
  final bool blockTwoFingerUndo;

  const _EditorUndoEntry._({
    this.pageSnapshot,
    this.notebookPagesSnapshot,
    this.activePageIndex,
    this.blockTwoFingerUndo = false,
  });

  factory _EditorUndoEntry.page(
    NotePage snapshot, {
    bool blockTwoFingerUndo = false,
  }) =>
      _EditorUndoEntry._(
        pageSnapshot: snapshot,
        blockTwoFingerUndo: blockTwoFingerUndo,
      );

  factory _EditorUndoEntry.notebookPages(
    List<NotePage> pages,
    int activePageIndex, {
    bool blockTwoFingerUndo = false,
  }) =>
      _EditorUndoEntry._(
        notebookPagesSnapshot: List<NotePage>.unmodifiable(pages),
        activePageIndex: activePageIndex,
        blockTwoFingerUndo: blockTwoFingerUndo,
      );

  bool get isNotebookLevel => notebookPagesSnapshot != null;
}

class _RenamePageDialog extends StatefulWidget {
  final int pageIndex;
  final String? initialTitle;

  const _RenamePageDialog({
    required this.pageIndex,
    this.initialTitle,
  });

  @override
  State<_RenamePageDialog> createState() => _RenamePageDialogState();
}

class _RenamePageDialogState extends State<_RenamePageDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Đặt tên trang ${widget.pageIndex + 1}'),
      content: ValueListenableBuilder<TextEditingValue>(
        valueListenable: _controller,
        builder: (_, value, __) => TextField(
          controller: _controller,
          autofocus: true,
          maxLength: 80,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            hintText: 'Nhập tên trang (để trống để xóa)...',
            border: const OutlineInputBorder(),
            suffixIcon: value.text.isNotEmpty
                ? IconButton(
                    tooltip: 'Xóa chữ',
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: _controller.clear,
                  )
                : null,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Hủy'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Lưu'),
        ),
      ],
    );
  }
}

class _PageBackgroundPainter extends CustomPainter {
  final PaperTemplateType templateType;
  final PaperColorType paperColor;
  final bool isLandscape;
  final bool isInfiniteWhiteboard;
  final ui.Image? pdfBackgroundImage;

  const _PageBackgroundPainter({
    required this.templateType,
    required this.paperColor,
    required this.isLandscape,
    required this.isInfiniteWhiteboard,
    this.pdfBackgroundImage,
  });

  @override
  void paint(Canvas canvas, Size size) {
    PaperTemplatePainter(
      templateType: templateType,
      paperColor: paperColor,
      isLandscape: isLandscape,
      isInfiniteWhiteboard: isInfiniteWhiteboard,
    ).paint(canvas, size);

    final pdfImg = pdfBackgroundImage;
    if (pdfImg != null) {
      final src = Rect.fromLTWH(
        0,
        0,
        pdfImg.width.toDouble(),
        pdfImg.height.toDouble(),
      );
      final fitted = applyBoxFit(
        BoxFit.contain,
        Size(pdfImg.width.toDouble(), pdfImg.height.toDouble()),
        size,
      );
      final dst =
          Alignment.center.inscribe(fitted.destination, Offset.zero & size);
      canvas.drawImageRect(
        pdfImg,
        src,
        dst,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..isAntiAlias = true,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PageBackgroundPainter oldDelegate) {
    return oldDelegate.templateType != templateType ||
        oldDelegate.paperColor != paperColor ||
        oldDelegate.isLandscape != isLandscape ||
        oldDelegate.isInfiniteWhiteboard != isInfiniteWhiteboard ||
        oldDelegate.pdfBackgroundImage != pdfBackgroundImage;
  }
}

/// Centers floating tool/crop/paste pills horizontally over [targetCenterX]
/// while keeping intrinsic pill width and clamping cleanly inside viewport margins.
class _CenteredOverlayPillDelegate extends SingleChildLayoutDelegate {
  final double targetCenterX;
  final double targetTop;
  final double minMargin;

  const _CenteredOverlayPillDelegate({
    required this.targetCenterX,
    required this.targetTop,
    this.minMargin = 8.0,
  });

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final double maxW = math.max(0.0, constraints.maxWidth - minMargin * 2);
    final double maxH = math.max(0.0, constraints.maxHeight - minMargin * 2);
    return BoxConstraints.loose(Size(maxW, maxH));
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double maxLeft =
        math.max(minMargin, size.width - childSize.width - minMargin);
    final double left = (targetCenterX - childSize.width * 0.5)
        .clamp(minMargin, maxLeft)
        .toDouble();
    final double maxTop =
        math.max(minMargin, size.height - childSize.height - minMargin);
    final double top = targetTop.clamp(minMargin, maxTop).toDouble();
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(covariant _CenteredOverlayPillDelegate oldDelegate) {
    return oldDelegate.targetCenterX != targetCenterX ||
        oldDelegate.targetTop != targetTop ||
        oldDelegate.minMargin != minMargin;
  }
}

/// Raw pointer-driven drag handle that bypasses GestureDetector's 18px touch slop
/// so crop and resize handles react on the very first pixel at 144Hz.
class _DirectDragHandle extends StatefulWidget {
  final Widget child;
  final double dragStartSlop;
  final VoidCallback? onTap;
  final void Function(Offset globalPosition) onDragStart;
  final void Function(Offset globalPosition) onDragUpdate;
  final VoidCallback onDragEnd;
  final void Function(int pointer) onPointerAcquired;
  final void Function(int pointer) onPointerReleased;

  const _DirectDragHandle({
    super.key,
    required this.child,
    this.dragStartSlop = 0.0,
    this.onTap,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onPointerAcquired,
    required this.onPointerReleased,
  });

  @override
  State<_DirectDragHandle> createState() => _DirectDragHandleState();
}

class _DirectDragHandleState extends State<_DirectDragHandle> {
  int? _activePointer;
  Offset _startGlobal = Offset.zero;
  bool _dragStarted = false;

  void _finishPointer(int pointer, {required bool isCancel}) {
    widget.onPointerReleased(pointer);
    if (_activePointer != pointer) return;
    _activePointer = null;
    final bool wasDragging = _dragStarted;
    _dragStarted = false;
    if (wasDragging) {
      widget.onDragEnd();
    } else if (!isCancel) {
      widget.onTap?.call();
    }
  }

  @override
  void dispose() {
    final int? p = _activePointer;
    if (p != null) {
      _activePointer = null;
      widget.onPointerReleased(p);
    }
    if (_dragStarted) {
      _dragStarted = false;
      widget.onDragEnd();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        widget.onPointerAcquired(e.pointer);
        if (_activePointer != null) return;
        _activePointer = e.pointer;
        _startGlobal = e.position;
        _dragStarted = false;
        if (widget.dragStartSlop <= 0.0) {
          _dragStarted = true;
          widget.onDragStart(e.position);
        }
      },
      onPointerMove: (e) {
        if (e.pointer != _activePointer) return;
        if (!_dragStarted) {
          if ((e.position - _startGlobal).distance < widget.dragStartSlop) {
            return;
          }
          _dragStarted = true;
          widget.onDragStart(_startGlobal);
        }
        widget.onDragUpdate(e.position);
      },
      onPointerUp: (e) => _finishPointer(e.pointer, isCancel: false),
      onPointerCancel: (e) => _finishPointer(e.pointer, isCancel: true),
      child: widget.child,
    );
  }
}

class _WindowedPageSlot extends StatefulWidget {
  final ValueListenable<int> windowCenterListenable;
  final int pageIndex;
  final int liveRadius;
  final Widget Function() buildCanvas;
  final Widget Function() buildPlaceholder;

  const _WindowedPageSlot({
    required this.windowCenterListenable,
    required this.pageIndex,
    required this.liveRadius,
    required this.buildCanvas,
    required this.buildPlaceholder,
  });

  @override
  State<_WindowedPageSlot> createState() => _WindowedPageSlotState();
}

class _WindowedPageSlotState extends State<_WindowedPageSlot> {
  late bool _visible;

  bool _computeVisible() =>
      (widget.pageIndex - widget.windowCenterListenable.value).abs() <=
      widget.liveRadius;

  void _onCenterChanged() {
    final bool next = _computeVisible();
    if (next != _visible && mounted) {
      setState(() => _visible = next);
    }
  }

  @override
  void initState() {
    super.initState();
    _visible = _computeVisible();
    widget.windowCenterListenable.addListener(_onCenterChanged);
  }

  @override
  void didUpdateWidget(covariant _WindowedPageSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.windowCenterListenable != widget.windowCenterListenable) {
      oldWidget.windowCenterListenable.removeListener(_onCenterChanged);
      widget.windowCenterListenable.addListener(_onCenterChanged);
    }
    _visible = _computeVisible();
  }

  @override
  void dispose() {
    widget.windowCenterListenable.removeListener(_onCenterChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _visible ? widget.buildCanvas() : widget.buildPlaceholder();
  }
}

class _LiveStrokeLayerSlot extends StatefulWidget {
  final String pageId;
  final int pageIndex;
  final ValueListenable<String?> activeDrawingPageIdListenable;
  final ValueListenable<int> currentPageIndexListenable;
  final Widget Function() builder;

  const _LiveStrokeLayerSlot({
    required this.pageId,
    required this.pageIndex,
    required this.activeDrawingPageIdListenable,
    required this.currentPageIndexListenable,
    required this.builder,
  });

  @override
  State<_LiveStrokeLayerSlot> createState() => _LiveStrokeLayerSlotState();
}

class _LiveStrokeLayerSlotState extends State<_LiveStrokeLayerSlot> {
  late bool _mountedLayer;

  bool _computeMounted() {
    if (widget.activeDrawingPageIdListenable.value == widget.pageId) {
      return true;
    }
    return (widget.pageIndex - widget.currentPageIndexListenable.value).abs() <=
        2;
  }

  void _onVisibilityTrigger() {
    final bool next = _computeMounted();
    if (next != _mountedLayer && mounted) {
      setState(() => _mountedLayer = next);
    }
  }

  @override
  void initState() {
    super.initState();
    _mountedLayer = _computeMounted();
    widget.activeDrawingPageIdListenable.addListener(_onVisibilityTrigger);
    widget.currentPageIndexListenable.addListener(_onVisibilityTrigger);
  }

  @override
  void didUpdateWidget(covariant _LiveStrokeLayerSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeDrawingPageIdListenable !=
        widget.activeDrawingPageIdListenable) {
      oldWidget.activeDrawingPageIdListenable
          .removeListener(_onVisibilityTrigger);
      widget.activeDrawingPageIdListenable.addListener(_onVisibilityTrigger);
    }
    if (oldWidget.currentPageIndexListenable !=
        widget.currentPageIndexListenable) {
      oldWidget.currentPageIndexListenable
          .removeListener(_onVisibilityTrigger);
      widget.currentPageIndexListenable.addListener(_onVisibilityTrigger);
    }
    _mountedLayer = _computeMounted();
  }

  @override
  void dispose() {
    widget.activeDrawingPageIdListenable.removeListener(_onVisibilityTrigger);
    widget.currentPageIndexListenable.removeListener(_onVisibilityTrigger);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _mountedLayer ? widget.builder() : const SizedBox.expand();
  }
}
