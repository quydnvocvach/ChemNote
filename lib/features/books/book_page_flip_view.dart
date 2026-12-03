import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// 144Hz portrait-first book page-flip reader & annotation viewport optimized
/// for Huawei MatePad 11.5"S (144Hz PaperMatte, M-Pencil 3 NearLink).
///
/// Renders each page inside a tactile book block with subtle stacked paper
/// edges, realistic 3D/curl page turns driven solely by lightweight transforms
/// and custom painters (never rebuilding the heavy ink canvas during flips),
/// zero gesture conflict with M-Pencil 3 stylus input, per-page pinch-to-zoom,
/// and synchronized page-flip sound triggers.
class BookPageFlipView extends StatefulWidget {
  final PageController pageController;
  final int pageCount;
  final int currentPageIndex;
  final bool canSwipeFlip;
  final bool allowTapEdgeFlip;
  final bool isDarkBackdrop;
  final bool fillViewport;
  final Color? customBackdropColor;
  final Color? pageReadingTintColor;
  final ValueChanged<int> onPageChanged;
  final void Function(bool forward, double velocityIntensity)?
      onFlipSoundTrigger;
  final Widget Function(BuildContext context, int pageIndex) pageBuilder;
  final Size Function(int pageIndex) pageSizeForIndex;

  const BookPageFlipView({
    super.key,
    required this.pageController,
    required this.pageCount,
    required this.currentPageIndex,
    required this.canSwipeFlip,
    required this.allowTapEdgeFlip,
    required this.isDarkBackdrop,
    this.fillViewport = false,
    this.customBackdropColor,
    this.pageReadingTintColor,
    required this.onPageChanged,
    this.onFlipSoundTrigger,
    required this.pageBuilder,
    required this.pageSizeForIndex,
  });

  @override
  State<BookPageFlipView> createState() => _BookPageFlipViewState();
}

class _BookPageFlipViewState extends State<BookPageFlipView>
    with SingleTickerProviderStateMixin {
  static const Color _lightBackdropColor = Color(0xFFEAE2D3);
  static const Color _darkBackdropColor = Color(0xFF14110F);
  static const double _bottomBarHeight = 34.0;
  static const double _edgeTapZoneWidth = 36.0;
  static const double _zoomThreshold = 1.04;
  static const double _minZoomScale = 1.0;
  static const double _maxZoomScale = 4.0;
  static const int _maxCachedControllerDistance = 3;
  static const Duration _pageTurnDuration = Duration(milliseconds: 360);

  final Map<int, TransformationController> _zoomControllers =
      <int, TransformationController>{};
  final Map<int, VoidCallback> _zoomListeners = <int, VoidCallback>{};
  final ValueNotifier<bool> _isZoomedInNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isPinchingNotifier = ValueNotifier<bool>(false);
  late final Listenable _zoomOrPinchListenable;

  late int _activePageIndex;
  late int _lastReportedPageIndex;

  // Scroll velocity tracking for realistic flip sound intensity (0.65..1.25).
  DateTime? _lastScrollUpdateAt;
  double _recentScrollVelocityPxPerSec = 0.0;

  // Smooth zoom-reset animation controller (double-tap / 100% pill).
  late final AnimationController _zoomResetAnimController;
  Animation<Matrix4>? _zoomResetAnimation;
  int? _zoomResetTargetPage;

  // 2-finger pinch tracking from 1.0x so 1-finger PageView swipes never fight
  // InteractiveViewer's ScaleGestureRecognizer.
  final Map<int, Offset> _activeTouchPointers = <int, Offset>{};
  double _pinchInitialSpan = 0.0;
  Offset _pinchInitialFocal = Offset.zero;
  Matrix4? _pinchBaseMatrix;
  Size _lastViewportSize = Size.zero;

  @override
  void initState() {
    super.initState();
    _zoomOrPinchListenable = Listenable.merge(<Listenable>[
      _isZoomedInNotifier,
      _isPinchingNotifier,
    ]);
    _activePageIndex = _clampedPageIndex(widget.currentPageIndex);
    _lastReportedPageIndex = _activePageIndex;
    _zoomResetAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    )..addListener(_onZoomResetTick);
  }

  @override
  void didUpdateWidget(covariant BookPageFlipView oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.pageController != oldWidget.pageController) {
      _activePageIndex = _clampedPageIndex(widget.currentPageIndex);
      _lastReportedPageIndex = _activePageIndex;
      _recentScrollVelocityPxPerSec = 0.0;
      _lastScrollUpdateAt = null;
      _clearPinchTracking();
      _evictDistantZoomControllers(_activePageIndex);
      _syncZoomStateForPage(_activePageIndex);
      return;
    }

    if (widget.pageCount != oldWidget.pageCount) {
      _activePageIndex = _clampedPageIndex(widget.currentPageIndex);
      _lastReportedPageIndex = _activePageIndex;
      _evictDistantZoomControllers(_activePageIndex);
      _syncZoomStateForPage(_activePageIndex);
    } else if (widget.currentPageIndex != oldWidget.currentPageIndex) {
      final int clamped = _clampedPageIndex(widget.currentPageIndex);
      _activePageIndex = clamped;
      _evictDistantZoomControllers(clamped);
      _syncZoomStateForPage(clamped);
      final int? controllerPage = _settledControllerPage();
      if (controllerPage == clamped) {
        _lastReportedPageIndex = clamped;
      }
    }

    if (!widget.canSwipeFlip && oldWidget.canSwipeFlip) {
      _clearPinchTracking();
    }
  }

  @override
  void dispose() {
    _zoomResetAnimController
      ..removeListener(_onZoomResetTick)
      ..dispose();
    _disposeAllZoomControllers();
    _isZoomedInNotifier.dispose();
    _isPinchingNotifier.dispose();
    super.dispose();
  }

  int _clampedPageIndex(int rawIndex) {
    if (widget.pageCount <= 0) return 0;
    return rawIndex.clamp(0, widget.pageCount - 1).toInt();
  }

  int? _settledControllerPage() {
    if (!widget.pageController.hasClients ||
        !widget.pageController.position.haveDimensions) {
      return null;
    }
    final double? page = widget.pageController.page;
    if (page == null) return null;
    final int rounded = page.round();
    if ((page - rounded).abs() < 0.01) {
      return rounded;
    }
    return null;
  }

  TransformationController _getOrCreateZoomController(int pageIndex) {
    final TransformationController? existing = _zoomControllers[pageIndex];
    if (existing != null) return existing;

    final TransformationController controller = TransformationController();
    void listener() => _onZoomControllerChanged(pageIndex, controller);
    controller.addListener(listener);
    _zoomControllers[pageIndex] = controller;
    _zoomListeners[pageIndex] = listener;
    return controller;
  }

  void _onZoomControllerChanged(
    int pageIndex,
    TransformationController controller,
  ) {
    if (pageIndex != _activePageIndex) return;
    final double scale = controller.value.getMaxScaleOnAxis();
    final bool zoomed = scale > _zoomThreshold;
    if (_isZoomedInNotifier.value != zoomed) {
      _isZoomedInNotifier.value = zoomed;
    }
  }

  void _syncZoomStateForPage(int pageIndex) {
    final TransformationController? controller = _zoomControllers[pageIndex];
    final bool zoomed = controller != null &&
        controller.value.getMaxScaleOnAxis() > _zoomThreshold;
    if (_isZoomedInNotifier.value != zoomed) {
      _isZoomedInNotifier.value = zoomed;
    }
  }

  void _evictDistantZoomControllers(int centerIndex) {
    final List<int> keysToRemove = <int>[];
    for (final int key in _zoomControllers.keys) {
      if ((key - centerIndex).abs() > _maxCachedControllerDistance ||
          key >= widget.pageCount) {
        keysToRemove.add(key);
      }
    }
    for (final int key in keysToRemove) {
      if (_zoomResetTargetPage == key) {
        _zoomResetAnimController.stop();
        _zoomResetTargetPage = null;
        _zoomResetAnimation = null;
      }
      final TransformationController? controller = _zoomControllers.remove(key);
      final VoidCallback? listener = _zoomListeners.remove(key);
      if (controller != null) {
        if (listener != null) {
          controller.removeListener(listener);
        }
        controller.dispose();
      }
    }
  }

  void _disposeAllZoomControllers() {
    for (final MapEntry<int, TransformationController> entry
        in _zoomControllers.entries) {
      final VoidCallback? listener = _zoomListeners[entry.key];
      if (listener != null) {
        entry.value.removeListener(listener);
      }
      entry.value.dispose();
    }
    _zoomControllers.clear();
    _zoomListeners.clear();
  }

  void _onZoomResetTick() {
    final int? targetPage = _zoomResetTargetPage;
    final Animation<Matrix4>? anim = _zoomResetAnimation;
    if (targetPage == null || anim == null) return;
    final TransformationController? controller = _zoomControllers[targetPage];
    if (controller == null) return;
    controller.value = anim.value;
  }

  void _resetActiveZoom({bool immediate = false}) {
    final TransformationController? controller =
        _zoomControllers[_activePageIndex];
    if (controller == null) {
      if (_isZoomedInNotifier.value) {
        _isZoomedInNotifier.value = false;
      }
      return;
    }
    if (immediate) {
      _zoomResetAnimController.stop();
      _zoomResetTargetPage = null;
      _zoomResetAnimation = null;
      controller.value = Matrix4.identity();
      if (_isZoomedInNotifier.value) {
        _isZoomedInNotifier.value = false;
      }
      return;
    }
    _zoomResetTargetPage = _activePageIndex;
    _zoomResetAnimation = Matrix4Tween(
      begin: controller.value.clone(),
      end: Matrix4.identity(),
    ).animate(
      CurvedAnimation(
        parent: _zoomResetAnimController,
        curve: Curves.easeOutCubic,
      ),
    );
    _zoomResetAnimController
      ..reset()
      ..forward();
  }

  void _clearPinchTracking() {
    _activeTouchPointers.clear();
    _pinchInitialSpan = 0.0;
    _pinchBaseMatrix = null;
    if (_isPinchingNotifier.value) {
      _isPinchingNotifier.value = false;
    }
  }

  void _handleTouchPointerDown(PointerDownEvent event) {
    if (!widget.canSwipeFlip) return;
    if (event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus) {
      return;
    }
    _activeTouchPointers[event.pointer] = event.localPosition;
    if (_activeTouchPointers.length == 2 && !_isZoomedInNotifier.value) {
      final List<Offset> pts = _activeTouchPointers.values.toList();
      final double span = (pts[0] - pts[1]).distance;
      if (span >= 12.0) {
        final TransformationController controller =
            _getOrCreateZoomController(_activePageIndex);
        _zoomResetAnimController.stop();
        _pinchInitialSpan = span;
        _pinchInitialFocal = (pts[0] + pts[1]) * 0.5;
        _pinchBaseMatrix = controller.value.clone();
        if (!_isPinchingNotifier.value) {
          _isPinchingNotifier.value = true;
        }
      }
    }
  }

  void _handleTouchPointerMove(PointerMoveEvent event) {
    if (!_activeTouchPointers.containsKey(event.pointer)) return;
    _activeTouchPointers[event.pointer] = event.localPosition;
    if (!_isPinchingNotifier.value ||
        _activeTouchPointers.length < 2 ||
        _pinchBaseMatrix == null ||
        _pinchInitialSpan < 12.0) {
      return;
    }
    final List<Offset> pts = _activeTouchPointers.values.toList();
    final double currentSpan = (pts[0] - pts[1]).distance;
    if (currentSpan < 8.0) return;

    final TransformationController controller =
        _getOrCreateZoomController(_activePageIndex);
    final double baseScale = _pinchBaseMatrix!.getMaxScaleOnAxis();
    final double ratio =
        (currentSpan / _pinchInitialSpan).clamp(0.25, 4.0).toDouble();
    final double targetScale =
        (baseScale * ratio).clamp(_minZoomScale, _maxZoomScale).toDouble();
    final double effectiveRatio = targetScale / baseScale;
    final Offset currentFocal = (pts[0] + pts[1]) * 0.5;

    final Matrix4 next =
        Matrix4.translationValues(currentFocal.dx, currentFocal.dy, 0.0)
          ..multiply(
            Matrix4.diagonal3Values(effectiveRatio, effectiveRatio, 1.0),
          )
          ..multiply(
            Matrix4.translationValues(
              -_pinchInitialFocal.dx,
              -_pinchInitialFocal.dy,
              0.0,
            ),
          )
          ..multiply(_pinchBaseMatrix!);

    if (_lastViewportSize.width > 0.0 && _lastViewportSize.height > 0.0) {
      final double minTx = _lastViewportSize.width * (1.0 - targetScale);
      final double minTy = _lastViewportSize.height * (1.0 - targetScale);
      next.storage[12] = next.storage[12].clamp(minTx, 0.0).toDouble();
      next.storage[13] = next.storage[13].clamp(minTy, 0.0).toDouble();
    }
    controller.value = next;
  }

  void _handleTouchPointerEnd(int pointer) {
    if (_activeTouchPointers.remove(pointer) == null) return;
    if (_activeTouchPointers.length < 2 && _isPinchingNotifier.value) {
      _pinchInitialSpan = 0.0;
      _pinchBaseMatrix = null;
      _isPinchingNotifier.value = false;
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final DateTime now = DateTime.now();
    if (notification is ScrollStartNotification) {
      _lastScrollUpdateAt = now;
      _recentScrollVelocityPxPerSec = 0.0;
    } else if (notification is ScrollUpdateNotification) {
      final double delta = notification.scrollDelta?.abs() ?? 0.0;
      if (delta > 0.0 && _lastScrollUpdateAt != null) {
        final double dtSec = math.max(
          0.004,
          now.difference(_lastScrollUpdateAt!).inMicroseconds / 1000000.0,
        );
        final double instantSpeed = delta / dtSec;
        _recentScrollVelocityPxPerSec = _recentScrollVelocityPxPerSec == 0.0
            ? instantSpeed
            : (_recentScrollVelocityPxPerSec * 0.55 + instantSpeed * 0.45);
      }
      _lastScrollUpdateAt = now;
    } else if (notification is ScrollEndNotification) {
      _lastScrollUpdateAt = null;
      _recentScrollVelocityPxPerSec = 0.0;
    }
    return false;
  }

  void _handlePageChanged(int newIndex) {
    if (newIndex == _lastReportedPageIndex) {
      if (_activePageIndex != newIndex && mounted) {
        setState(() {
          _activePageIndex = newIndex;
        });
      }
      return;
    }

    final bool forward = newIndex > _lastReportedPageIndex;
    final double intensity = _recentScrollVelocityPxPerSec > 0.0
        ? (0.65 + (_recentScrollVelocityPxPerSec / 3800.0) * 0.60)
            .clamp(0.65, 1.25)
            .toDouble()
        : 0.92;

    final int previousIndex = _lastReportedPageIndex;
    _lastReportedPageIndex = newIndex;
    _recentScrollVelocityPxPerSec = 0.0;

    // Reset zoom on the page we just left so revisiting it starts fitted cleanly.
    final TransformationController? previousController =
        _zoomControllers[previousIndex];
    if (previousController != null &&
        previousController.value.getMaxScaleOnAxis() > _zoomThreshold) {
      previousController.value = Matrix4.identity();
    }

    if (mounted) {
      setState(() {
        _activePageIndex = newIndex;
      });
    } else {
      _activePageIndex = newIndex;
    }
    _evictDistantZoomControllers(newIndex);
    _syncZoomStateForPage(newIndex);

    widget.onPageChanged(newIndex);
    widget.onFlipSoundTrigger?.call(forward, intensity);
  }

  void _goToPreviousPage() {
    if (!widget.pageController.hasClients) return;
    if (_activePageIndex <= 0) return;
    if (_isZoomedInNotifier.value) {
      _resetActiveZoom(immediate: true);
    }
    widget.pageController.previousPage(
      duration: _pageTurnDuration,
      curve: Curves.easeOutCubic,
    );
  }

  void _goToNextPage() {
    if (!widget.pageController.hasClients) return;
    if (_activePageIndex >= widget.pageCount - 1) return;
    if (_isZoomedInNotifier.value) {
      _resetActiveZoom(immediate: true);
    }
    widget.pageController.nextPage(
      duration: _pageTurnDuration,
      curve: Curves.easeOutCubic,
    );
  }

  double _stackWidthForPages(int sidePageCount, int totalPages) {
    if (sidePageCount <= 0 || totalPages <= 1) return 0.0;
    final double ratio =
        (sidePageCount / math.max(1, totalPages - 1)).clamp(0.0, 1.0).toDouble();
    return (2.0 + ratio * 6.0).clamp(2.0, 8.0).toDouble();
  }

  bool get _effectiveDarkChrome => widget.customBackdropColor != null
      ? widget.customBackdropColor!.computeLuminance() < 0.35
      : widget.isDarkBackdrop;

  @override
  Widget build(BuildContext context) {
    final Color backdropColor = widget.customBackdropColor ??
        (widget.isDarkBackdrop ? _darkBackdropColor : _lightBackdropColor);
    final bool isDarkChrome = _effectiveDarkChrome;

    if (widget.pageCount <= 0) {
      return ColoredBox(
        color: backdropColor,
        child: Center(
          child: Text(
            'Chưa có trang sách',
            style: TextStyle(
              color: isDarkChrome
                  ? const Color(0xFFB5A99A)
                  : const Color(0xFF6B5D4D),
              fontSize: 14.0,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      );
    }

    return ColoredBox(
      color: backdropColor,
      child: Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final double viewportW =
                    constraints.maxWidth.isFinite && constraints.maxWidth > 0.0
                        ? constraints.maxWidth
                        : 360.0;
                final double viewportH = constraints.maxHeight.isFinite &&
                        constraints.maxHeight > 0.0
                    ? constraints.maxHeight
                    : 540.0;
                _lastViewportSize = Size(viewportW, viewportH);

                return Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: _handleTouchPointerDown,
                  onPointerMove: _handleTouchPointerMove,
                  onPointerUp: (PointerUpEvent e) =>
                      _handleTouchPointerEnd(e.pointer),
                  onPointerCancel: (PointerCancelEvent e) =>
                      _handleTouchPointerEnd(e.pointer),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      NotificationListener<ScrollNotification>(
                        onNotification: _handleScrollNotification,
                        child: AnimatedBuilder(
                          animation: _zoomOrPinchListenable,
                          builder: (BuildContext context, Widget? _) {
                            final bool canPageScroll = widget.canSwipeFlip &&
                                !_isZoomedInNotifier.value &&
                                !_isPinchingNotifier.value;
                            return PageView.builder(
                              controller: widget.pageController,
                              allowImplicitScrolling: true,
                              physics: canPageScroll
                                  ? const PageScrollPhysics()
                                  : const NeverScrollableScrollPhysics(),
                              itemCount: widget.pageCount,
                              onPageChanged: _handlePageChanged,
                              itemBuilder: (BuildContext ctx, int index) {
                                return _buildBookPageItem(
                                  ctx,
                                  index,
                                  viewportW,
                                  viewportH,
                                );
                              },
                            );
                          },
                        ),
                      ),
                      ValueListenableBuilder<bool>(
                        valueListenable: _isZoomedInNotifier,
                        builder: (BuildContext ctx, bool isZoomedIn, Widget? _) {
                          if (!widget.allowTapEdgeFlip || isZoomedIn) {
                            return const SizedBox.shrink();
                          }
                          return _buildEdgeTapZones();
                        },
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          _buildBottomReadingBar(),
        ],
      ),
    );
  }

  Widget _buildBookPageItem(
    BuildContext context,
    int index,
    double viewportWidth,
    double viewportHeight,
  ) {
    final int pagesBefore = index;
    final int pagesAfter =
        (widget.pageCount - 1 - index).clamp(0, widget.pageCount).toInt();
    final double leftStackW =
        _stackWidthForPages(pagesBefore, widget.pageCount);
    final double rightStackW =
        _stackWidthForPages(pagesAfter, widget.pageCount);

    final bool isPortrait = viewportHeight >= viewportWidth;
    final double padX = widget.fillViewport
        ? (isPortrait ? 8.0 : 16.0)
        : (isPortrait ? 10.0 : 18.0);
    final double padY = widget.fillViewport
        ? (isPortrait ? 6.0 : 10.0)
        : (isPortrait ? 8.0 : 12.0);

    final double availW = math.max(
      40.0,
      viewportWidth - padX * 2.0 - leftStackW - rightStackW,
    );
    final double availH = math.max(40.0, viewportHeight - padY * 2.0);

    final double fittedW;
    final double fittedH;
    final Widget fittedPage;
    if (widget.fillViewport) {
      fittedW = availW;
      fittedH = availH;
      fittedPage = SizedBox(
        width: fittedW,
        height: fittedH,
        child: widget.pageBuilder(context, index),
      );
    } else {
      final Size rawSize = widget.pageSizeForIndex(index);
      final double safePageW = rawSize.width > 1.0 ? rawSize.width : 595.0;
      final double safePageH = rawSize.height > 1.0 ? rawSize.height : 842.0;
      final double fitScale = math
          .min(availW / safePageW, availH / safePageH)
          .clamp(0.05, 4.0)
          .toDouble();
      fittedW = safePageW * fitScale;
      fittedH = safePageH * fitScale;
      fittedPage = SizedBox(
        width: fittedW,
        height: fittedH,
        child: FittedBox(
          fit: BoxFit.contain,
          alignment: Alignment.center,
          child: SizedBox(
            width: safePageW,
            height: safePageH,
            child: widget.pageBuilder(context, index),
          ),
        ),
      );
    }
    final double stackHeight = math.max(12.0, fittedH - 6.0);

    final bool isDarkChrome = _effectiveDarkChrome;

    // Built once per itemBuilder pass and forwarded as the static `child` of
    // ValueListenableBuilder & AnimatedBuilder so the page content never
    // rebuilds during 144Hz flip animations.
    final Color? readingTint = widget.pageReadingTintColor;
    final Widget pageCanvas = RepaintBoundary(
      child: readingTint == null
          ? fittedPage
          : SizedBox(
              width: fittedW,
              height: fittedH,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  fittedPage,
                  IgnorePointer(
                    child: ColoredBox(color: readingTint),
                  ),
                ],
              ),
            ),
    );

    final Widget bookSheet = Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (leftStackW > 0.0)
            _BookStackEdge(
              width: leftStackW,
              height: stackHeight,
              isLeftSide: true,
              isDarkBackdrop: isDarkChrome,
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withAlpha(isDarkChrome ? 120 : 48),
                  blurRadius: 14.0,
                  spreadRadius: 0.5,
                  offset: const Offset(0.0, 5.0),
                ),
                BoxShadow(
                  color: Colors.black.withAlpha(isDarkChrome ? 64 : 20),
                  blurRadius: 3.0,
                  offset: const Offset(0.0, 1.0),
                ),
              ],
            ),
            child: pageCanvas,
          ),
          if (rightStackW > 0.0)
            _BookStackEdge(
              width: rightStackW,
              height: stackHeight,
              isLeftSide: false,
              isDarkBackdrop: isDarkChrome,
            ),
        ],
      ),
    );

    final TransformationController zoomController =
        _getOrCreateZoomController(index);

    final Widget interactivePage = AnimatedBuilder(
      animation: _zoomOrPinchListenable,
      child: bookSheet,
      builder: (BuildContext ctx, Widget? staticBookSheet) {
        final bool isZoomedIn = _isZoomedInNotifier.value;
        final bool isPinching = _isPinchingNotifier.value;
        final bool allowViewerGestures =
            widget.canSwipeFlip && isZoomedIn && !isPinching;
        final bool enableDoubleTapReset =
            widget.allowTapEdgeFlip && isZoomedIn;

        Widget viewer = SizedBox(
          width: viewportWidth,
          height: viewportHeight,
          child: InteractiveViewer(
            transformationController: zoomController,
            minScale: _minZoomScale,
            maxScale: _maxZoomScale,
            panEnabled: allowViewerGestures,
            scaleEnabled: allowViewerGestures,
            clipBehavior: Clip.hardEdge,
            child: staticBookSheet!,
          ),
        );

        if (enableDoubleTapReset) {
          viewer = GestureDetector(
            behavior: HitTestBehavior.translucent,
            onDoubleTap: _resetActiveZoom,
            child: viewer,
          );
        }
        return viewer;
      },
    );

    return AnimatedBuilder(
      animation: widget.pageController,
      child: interactivePage,
      builder: (BuildContext ctx, Widget? child) {
        final double page = (widget.pageController.hasClients &&
                widget.pageController.position.haveDimensions)
            ? (widget.pageController.page ?? _activePageIndex.toDouble())
            : _activePageIndex.toDouble();
        final double delta = index - page;

        // Settled or off-screen page: zero extra transform or overlay cost so
        // M-Pencil 3 144Hz writing runs with zero GPU overhead.
        if (delta.abs() < 0.001 || delta.abs() >= 1.0) {
          return child!;
        }

        // Leaving page (turning over to the left around the left book spine).
        if (delta < 0.0) {
          final double progress = (-delta).clamp(0.0, 1.0).toDouble();
          final double angle =
              delta.clamp(-1.0, 0.0).toDouble() * (math.pi * 0.48);
          final double tuckCompX = progress * viewportWidth * 0.86;
          final Matrix4 perspectiveMatrix = Matrix4.identity()
            ..setEntry(3, 2, 0.0012)
            ..rotateY(angle);

          return Transform.translate(
            offset: Offset(tuckCompX, 0.0),
            child: Transform(
              alignment: Alignment.centerLeft,
              transform: perspectiveMatrix,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  child!,
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _BookCurlShadowPainter(
                        progress: progress,
                        isDarkBackdrop: isDarkChrome,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        // Incoming underneath page: stays anchored smoothly underneath while
        // revealed strictly behind the leaving page's turning edge, with a
        // soft cast shadow sweeping off it.
        final double clampedDelta = delta.clamp(0.0, 1.0).toDouble();
        final double progress = (1.0 - clampedDelta).clamp(0.0, 1.0).toDouble();
        final double translateX = -clampedDelta * viewportWidth * 0.88;
        final double scale =
            (0.975 + 0.025 * progress).clamp(0.975, 1.0).toDouble();
        final double shadowOpacity =
            (math.sin(progress * math.pi) * 0.32).clamp(0.0, 0.35).toDouble();

        final double leavingAngle = -progress * (math.pi * 0.48);
        final double leavingSpineScreenX = -progress * viewportWidth * 0.14;
        final double denom =
            1.0 - 0.0012 * viewportWidth * math.sin(leavingAngle);
        final double leavingProjectedWidth = denom.abs() > 0.001
            ? (viewportWidth * math.cos(leavingAngle)) / denom
            : 0.0;
        final double turningEdgeScreenX =
            leavingSpineScreenX + leavingProjectedWidth;
        final double incomingOriginScreenX =
            clampedDelta * viewportWidth + translateX;
        final double revealLeft =
            (turningEdgeScreenX - incomingOriginScreenX - 2.0)
                .clamp(0.0, viewportWidth)
                .toDouble();

        return Transform.translate(
          offset: Offset(translateX, 0.0),
          child: ClipRect(
            clipper: _IncomingRevealClipper(revealLeft: revealLeft),
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.center,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  child!,
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _IncomingCastShadowPainter(
                        revealLeft: revealLeft,
                        shadowOpacity: shadowOpacity,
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

  Widget _buildEdgeTapZones() {
    final bool hasPrev = _activePageIndex > 0;
    final bool hasNext = _activePageIndex < widget.pageCount - 1;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (hasPrev)
          Positioned(
            left: 0.0,
            top: 0.0,
            bottom: 0.0,
            width: _edgeTapZoneWidth,
            child: Semantics(
              button: true,
              label: 'Trang trước',
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _goToPreviousPage,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        if (hasNext)
          Positioned(
            right: 0.0,
            top: 0.0,
            bottom: 0.0,
            width: _edgeTapZoneWidth,
            child: Semantics(
              button: true,
              label: 'Trang tiếp theo',
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _goToNextPage,
                child: const SizedBox.expand(),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildBottomReadingBar() {
    final bool isDark = _effectiveDarkChrome;
    final Color barBg =
        isDark ? const Color(0xFF1C1714) : const Color(0xFFE2D8C7);
    final Color borderColor =
        isDark ? const Color(0xFF2D2621) : const Color(0xFFD2C5B0);
    final Color textColor =
        isDark ? const Color(0xFFE6DCCE) : const Color(0xFF4B3D2E);
    final Color mutedColor =
        isDark ? const Color(0xFF8C7E70) : const Color(0xFF8C7C68);
    final Color trackBg =
        isDark ? const Color(0xFF332B24) : const Color(0xFFCEC1AC);
    final Color trackFill =
        isDark ? const Color(0xFFC89B6E) : const Color(0xFF8B5A2B);

    final int safeIndex = _clampedPageIndex(_activePageIndex);
    final int displayPage = widget.pageCount <= 0 ? 0 : safeIndex + 1;
    final double progress = widget.pageCount <= 1
        ? (widget.pageCount == 1 ? 1.0 : 0.0)
        : ((safeIndex + 1) / widget.pageCount).clamp(0.0, 1.0).toDouble();
    final int percent = (progress * 100.0).round();

    final bool canPrev = safeIndex > 0;
    final bool canNext = safeIndex < widget.pageCount - 1;

    return Material(
      color: barBg,
      child: Container(
        height: _bottomBarHeight,
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: borderColor, width: 0.75),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8.0),
        child: Row(
          children: [
            _buildNavChevronButton(
              icon: Icons.chevron_left_rounded,
              tooltip: 'Trang trước',
              enabled: canPrev,
              activeColor: textColor,
              disabledColor: mutedColor.withAlpha(110),
              onPressed: _goToPreviousPage,
            ),
            const SizedBox(width: 6.0),
            Expanded(
              child: ClipRRect(
                borderRadius: const BorderRadius.all(Radius.circular(2.0)),
                child: Container(
                  height: 3.5,
                  color: trackBg,
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: progress,
                    heightFactor: 1.0,
                    child: ColoredBox(color: trackFill),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10.0),
            Text(
              'Trang $displayPage / ${widget.pageCount} · $percent%',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: textColor,
                letterSpacing: 0.1,
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: _isZoomedInNotifier,
              builder: (BuildContext ctx, bool isZoomedIn, Widget? _) {
                if (!isZoomedIn) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(left: 8.0),
                  child: Material(
                    color: trackFill.withAlpha(isDark ? 48 : 32),
                    borderRadius:
                        const BorderRadius.all(Radius.circular(11.0)),
                    child: InkWell(
                      borderRadius:
                          const BorderRadius.all(Radius.circular(11.0)),
                      onTap: _resetActiveZoom,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7.0,
                          vertical: 3.0,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.zoom_out_map_rounded,
                              size: 12.5,
                              color: trackFill,
                            ),
                            const SizedBox(width: 3.0),
                            Text(
                              '100%',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: trackFill,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            const SizedBox(width: 6.0),
            _buildNavChevronButton(
              icon: Icons.chevron_right_rounded,
              tooltip: 'Trang tiếp theo',
              enabled: canNext,
              activeColor: textColor,
              disabledColor: mutedColor.withAlpha(110),
              onPressed: _goToNextPage,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNavChevronButton({
    required IconData icon,
    required String tooltip,
    required bool enabled,
    required Color activeColor,
    required Color disabledColor,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: const BorderRadius.all(Radius.circular(14.0)),
        onTap: enabled ? onPressed : null,
        child: SizedBox(
          width: 28.0,
          height: 28.0,
          child: Icon(
            icon,
            size: 19.0,
            color: enabled ? activeColor : disabledColor,
          ),
        ),
      ),
    );
  }
}

/// Subtle tactile stacked paper page edge rendered on the left/right side of
/// the active book sheet, scaling smoothly with pages read vs pages remaining.
class _BookStackEdge extends StatelessWidget {
  final double width;
  final double height;
  final bool isLeftSide;
  final bool isDarkBackdrop;

  const _BookStackEdge({
    required this.width,
    required this.height,
    required this.isLeftSide,
    required this.isDarkBackdrop,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _BookStackEdgePainter(
          isLeftSide: isLeftSide,
          isDarkBackdrop: isDarkBackdrop,
        ),
      ),
    );
  }
}

class _BookStackEdgePainter extends CustomPainter {
  final bool isLeftSide;
  final bool isDarkBackdrop;

  const _BookStackEdgePainter({
    required this.isLeftSide,
    required this.isDarkBackdrop,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0.0 || size.height <= 0.0) return;

    final Rect rect = Offset.zero & size;
    const Radius outerRadius = Radius.circular(2.0);
    final RRect rrect = isLeftSide
        ? RRect.fromRectAndCorners(
            rect,
            topLeft: outerRadius,
            bottomLeft: outerRadius,
          )
        : RRect.fromRectAndCorners(
            rect,
            topRight: outerRadius,
            bottomRight: outerRadius,
          );

    final List<Color> gradientColors = isDarkBackdrop
        ? const <Color>[
            Color(0xFF474038),
            Color(0xFF332D27),
            Color(0xFF221E1A),
          ]
        : const <Color>[
            Color(0xFFF6F0E4),
            Color(0xFFE3D8C5),
            Color(0xFFCBBBA3),
          ];

    final Paint basePaint = Paint()
      ..shader = LinearGradient(
        begin: isLeftSide ? Alignment.centerRight : Alignment.centerLeft,
        end: isLeftSide ? Alignment.centerLeft : Alignment.centerRight,
        colors: gradientColors,
      ).createShader(rect);

    canvas.drawRRect(rrect, basePaint);

    // Fine vertical paper-leaf striations.
    final Paint linePaint = Paint()
      ..color = (isDarkBackdrop ? Colors.black : const Color(0xFF8C7B65))
          .withAlpha(isDarkBackdrop ? 76 : 58)
      ..strokeWidth = 0.6;
    const double spacing = 1.8;
    for (double x = spacing; x < size.width - 0.5; x += spacing) {
      canvas.drawLine(Offset(x, 1.5), Offset(x, size.height - 1.5), linePaint);
    }

    // Subtle outer border bevel.
    final Paint borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = (isDarkBackdrop
              ? const Color(0xFF5A5045)
              : const Color(0xFFB5A48B))
          .withAlpha(140);
    canvas.drawRRect(rrect, borderPaint);
  }

  @override
  bool shouldRepaint(covariant _BookStackEdgePainter oldDelegate) {
    return oldDelegate.isLeftSide != isLeftSide ||
        oldDelegate.isDarkBackdrop != isDarkBackdrop;
  }
}

/// Fast 144fps custom painter for the leaving book sheet: paints the spine
/// crease shadow, curved paper fold specular highlight, and trailing outer
/// lift shadow synced to `progress` (0.0..1.0).
class _BookCurlShadowPainter extends CustomPainter {
  final double progress;
  final bool isDarkBackdrop;

  const _BookCurlShadowPainter({
    required this.progress,
    required this.isDarkBackdrop,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0.001 || size.width <= 0.0 || size.height <= 0.0) return;

    final double bendCurve = math.sin(progress * math.pi).clamp(0.0, 1.0).toDouble();

    // 1. Spine crease shadow along the left book spine.
    final double spineWidth = (size.width * 0.14).clamp(18.0, 72.0).toDouble();
    final Rect spineRect = Rect.fromLTWH(0.0, 0.0, spineWidth, size.height);
    final int spineAlpha =
        ((0.08 + bendCurve * 0.24) * 255.0).round().clamp(0, 110).toInt();
    final Paint spinePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[
          Colors.black.withAlpha(spineAlpha),
          Colors.black.withAlpha((spineAlpha * 0.35).round()),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.45, 1.0],
      ).createShader(spineRect);
    canvas.drawRect(spineRect, spinePaint);

    // 2. Curved paper-belly specular highlight sweeping smoothly across the sheet.
    final double bandWidth = (size.width * 0.28).clamp(48.0, 180.0).toDouble();
    final double bandCenterX =
        size.width * (0.86 - progress * 0.56).clamp(0.18, 0.90).toDouble();
    final Rect highlightRect = Rect.fromCenter(
      center: Offset(bandCenterX, size.height * 0.5),
      width: bandWidth,
      height: size.height,
    );
    final double highlightStrength = isDarkBackdrop ? 0.14 : 0.26;
    final int highlightAlpha =
        (bendCurve * highlightStrength * 255.0).round().clamp(0, 96).toInt();
    final Paint highlightPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[
          Colors.transparent,
          const Color(0xFFFFFBF2).withAlpha(highlightAlpha),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.5, 1.0],
      ).createShader(highlightRect);
    canvas.drawRect(highlightRect, highlightPaint);

    // 3. Soft lift shading along the turning outer (right) edge.
    final double edgeWidth = (size.width * 0.10).clamp(16.0, 56.0).toDouble();
    final Rect edgeRect = Rect.fromLTWH(
      size.width - edgeWidth,
      0.0,
      edgeWidth,
      size.height,
    );
    final int edgeAlpha =
        ((0.05 + progress * 0.22) * 255.0).round().clamp(0, 90).toInt();
    final Paint edgePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[
          Colors.transparent,
          Colors.black.withAlpha(edgeAlpha),
        ],
      ).createShader(edgeRect);
    canvas.drawRect(edgeRect, edgePaint);
  }

  @override
  bool shouldRepaint(covariant _BookCurlShadowPainter oldDelegate) {
    return (oldDelegate.progress - progress).abs() > 0.002 ||
        oldDelegate.isDarkBackdrop != isDarkBackdrop;
  }
}

/// Soft cast shadow projected by the turning top page onto the incoming
/// underneath page as it is revealed.
class _IncomingCastShadowPainter extends CustomPainter {
  final double revealLeft;
  final double shadowOpacity;

  const _IncomingCastShadowPainter({
    required this.revealLeft,
    required this.shadowOpacity,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (shadowOpacity <= 0.002 || size.width <= 0.0 || size.height <= 0.0) {
      return;
    }

    // Subtle ambient occlusion across the revealed page underneath.
    final int ambientAlpha =
        (shadowOpacity * 0.42 * 255.0).round().clamp(0, 48).toInt();
    if (ambientAlpha > 0) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = Colors.black.withAlpha(ambientAlpha),
      );
    }

    // Soft directional cast shadow fading rightward from the turning edge.
    final double castWidth = (size.width * 0.24).clamp(48.0, 150.0).toDouble();
    final double startX = revealLeft.clamp(0.0, size.width).toDouble();
    final Rect castRect = Rect.fromLTWH(startX, 0.0, castWidth, size.height);
    final int peakAlpha = (shadowOpacity * 255.0).round().clamp(0, 96).toInt();

    final Paint castPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[
          Colors.black.withAlpha(peakAlpha),
          Colors.black.withAlpha((peakAlpha * 0.36).round()),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.42, 1.0],
      ).createShader(castRect);
    canvas.drawRect(castRect, castPaint);
  }

  @override
  bool shouldRepaint(covariant _IncomingCastShadowPainter oldDelegate) {
    return (oldDelegate.revealLeft - revealLeft).abs() > 0.5 ||
        (oldDelegate.shadowOpacity - shadowOpacity).abs() > 0.003;
  }
}

/// Hardware scissor clipper that reveals the incoming underneath page strictly
/// to the right of the leaving page's turning edge (zero `saveLayer`).
class _IncomingRevealClipper extends CustomClipper<Rect> {
  final double revealLeft;

  const _IncomingRevealClipper({required this.revealLeft});

  @override
  Rect getClip(Size size) {
    final double left = revealLeft.clamp(0.0, size.width).toDouble();
    return Rect.fromLTRB(left, 0.0, size.width, size.height);
  }

  @override
  bool shouldReclip(covariant _IncomingRevealClipper oldClipper) {
    return (oldClipper.revealLeft - revealLeft).abs() > 0.5;
  }
}
