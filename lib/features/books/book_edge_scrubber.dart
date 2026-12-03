import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Auto-collapsing right-edge page scrubber for portrait book reading.
///
/// Stays collapsed to a razor-thin (`5px`) translucent handle flush against the
/// right edge when idle so portrait reading content is never obscured, and
/// expands smoothly into a `Trang X / Y` scrubber pill when tapped or dragged.
class BookEdgeScrubber extends StatefulWidget {
  final int currentPageIndex;
  final int totalPages;
  final ValueChanged<int> onScrubToPage;
  final VoidCallback? onTapPill;
  final Color accentColor;
  final bool isDark;
  final Duration autoCollapseDelay;

  const BookEdgeScrubber({
    super.key,
    required this.currentPageIndex,
    required this.totalPages,
    required this.onScrubToPage,
    this.onTapPill,
    this.accentColor = const Color(0xFFA85D2E),
    this.isDark = false,
    this.autoCollapseDelay = const Duration(milliseconds: 1800),
  });

  @override
  State<BookEdgeScrubber> createState() => _BookEdgeScrubberState();
}

class _BookEdgeScrubberState extends State<BookEdgeScrubber> {
  static const double _collapsedHandleWidth = 5.0;
  static const double _collapsedHandleHeight = 44.0;
  static const double _collapsedRightInset = 3.0;
  static const double _collapsedHitWidth = 28.0;
  static const double _expandedPillWidth = 132.0;
  static const double _expandedPillHeight = 36.0;
  static const double _expandedRightInset = 8.0;
  static const double _verticalTrackPad = 24.0;

  bool _isExpanded = false;
  bool _isDragging = false;
  int _dragPageIndex = 0;
  Timer? _collapseTimer;

  @override
  void initState() {
    super.initState();
    _dragPageIndex = _clampedPage(widget.currentPageIndex);
  }

  @override
  void didUpdateWidget(covariant BookEdgeScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isDragging) {
      _dragPageIndex = _clampedPage(widget.currentPageIndex);
    } else if (widget.totalPages != oldWidget.totalPages) {
      _dragPageIndex = _clampedPage(_dragPageIndex);
    }
  }

  @override
  void dispose() {
    _collapseTimer?.cancel();
    _collapseTimer = null;
    super.dispose();
  }

  int _clampedPage(int raw) {
    if (widget.totalPages <= 1) return 0;
    return raw.clamp(0, widget.totalPages - 1).toInt();
  }

  void _cancelCollapseTimer() {
    _collapseTimer?.cancel();
    _collapseTimer = null;
  }

  void _scheduleAutoCollapse() {
    _cancelCollapseTimer();
    _collapseTimer = Timer(widget.autoCollapseDelay, () {
      if (!mounted || _isDragging) return;
      setState(() {
        _isExpanded = false;
      });
    });
  }

  void _handleTap() {
    if (!_isExpanded) {
      setState(() {
        _isExpanded = true;
      });
      _scheduleAutoCollapse();
      return;
    }
    _scheduleAutoCollapse();
    widget.onTapPill?.call();
  }

  void _handleDragStart(DragStartDetails details, double trackHeight) {
    _cancelCollapseTimer();
    final int nextPage = _pageForLocalY(details.localPosition.dy, trackHeight);
    final bool changed = nextPage != _dragPageIndex;
    setState(() {
      _isExpanded = true;
      _isDragging = true;
      _dragPageIndex = nextPage;
    });
    if (changed) {
      widget.onScrubToPage(nextPage);
    }
  }

  void _handleDragUpdate(DragUpdateDetails details, double trackHeight) {
    final int nextPage = _pageForLocalY(details.localPosition.dy, trackHeight);
    if (nextPage != _dragPageIndex) {
      setState(() {
        _dragPageIndex = nextPage;
      });
      widget.onScrubToPage(nextPage);
    }
  }

  void _handleDragEnd() {
    if (!_isDragging) return;
    setState(() {
      _isDragging = false;
    });
    _scheduleAutoCollapse();
  }

  int _pageForLocalY(double localY, double trackHeight) {
    if (widget.totalPages <= 1) return 0;
    final double usable =
        math.max(1.0, trackHeight - _verticalTrackPad * 2.0 - _expandedPillHeight);
    final double adjustedY =
        (localY - _verticalTrackPad - _expandedPillHeight * 0.5)
            .clamp(0.0, usable)
            .toDouble();
    final double fraction = (adjustedY / usable).clamp(0.0, 1.0).toDouble();
    return (fraction * (widget.totalPages - 1))
        .round()
        .clamp(0, widget.totalPages - 1)
        .toInt();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.totalPages <= 1) {
      return const SizedBox.shrink();
    }

    final bool showExpanded = _isExpanded || _isDragging;
    final int safeTotal = math.max(1, widget.totalPages);
    final int activeIndex =
        (_isDragging ? _dragPageIndex : _clampedPage(widget.currentPageIndex))
            .clamp(0, safeTotal - 1)
            .toInt();
    final double fraction = safeTotal <= 1
        ? 0.0
        : (activeIndex / (safeTotal - 1)).clamp(0.0, 1.0).toDouble();

    final Color pillBg = widget.isDark
        ? const Color(0xEE221C18)
        : const Color(0xF5FBF6EC);
    final Color pillBorder = widget.isDark
        ? widget.accentColor.withAlpha(140)
        : widget.accentColor.withAlpha(115);
    final Color pillText = widget.isDark
        ? const Color(0xFFF3E9DC)
        : const Color(0xFF3E2D20);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double trackHeight =
            constraints.maxHeight.isFinite && constraints.maxHeight > 0.0
                ? constraints.maxHeight
                : 480.0;
        final double indicatorHeight =
            showExpanded ? _expandedPillHeight : _collapsedHandleHeight;
        final double usableHeight = math.max(
          1.0,
          trackHeight - _verticalTrackPad * 2.0 - indicatorHeight,
        );
        final double topOffset =
            (_verticalTrackPad + fraction * usableHeight)
                .clamp(0.0, math.max(0.0, trackHeight - indicatorHeight))
                .toDouble();

        final double hitWidth = showExpanded
            ? _expandedPillWidth + _expandedRightInset + 6.0
            : _collapsedHitWidth;

        return SizedBox(
          width: hitWidth,
          height: trackHeight,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _handleTap,
            onVerticalDragStart: (DragStartDetails d) =>
                _handleDragStart(d, trackHeight),
            onVerticalDragUpdate: (DragUpdateDetails d) =>
                _handleDragUpdate(d, trackHeight),
            onVerticalDragEnd: (_) => _handleDragEnd(),
            onVerticalDragCancel: _handleDragEnd,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (showExpanded)
                  Positioned(
                    right: 11.0,
                    top: _verticalTrackPad,
                    bottom: _verticalTrackPad,
                    width: 2.0,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: widget.accentColor.withAlpha(46),
                          borderRadius:
                              const BorderRadius.all(Radius.circular(1.0)),
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  right: showExpanded
                      ? _expandedRightInset
                      : _collapsedRightInset,
                  top: topOffset,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    width: showExpanded
                        ? _expandedPillWidth
                        : _collapsedHandleWidth,
                    height: indicatorHeight,
                    decoration: showExpanded
                        ? BoxDecoration(
                            color: pillBg,
                            borderRadius:
                                const BorderRadius.all(Radius.circular(18.0)),
                            border: Border.all(color: pillBorder, width: 1.0),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black
                                    .withAlpha(widget.isDark ? 110 : 38),
                                blurRadius: 10.0,
                                offset: const Offset(0.0, 3.0),
                              ),
                            ],
                          )
                        : BoxDecoration(
                            color: widget.accentColor.withAlpha(97),
                            borderRadius:
                                const BorderRadius.all(Radius.circular(4.0)),
                          ),
                    child: showExpanded
                        ? ClipRect(
                            child: OverflowBox(
                              alignment: Alignment.center,
                              minWidth: 0.0,
                              maxWidth: _expandedPillWidth,
                              minHeight: 0.0,
                              maxHeight: _expandedPillHeight,
                              child: SizedBox(
                                width: _expandedPillWidth,
                                height: _expandedPillHeight,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9.0,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.unfold_more_rounded,
                                        size: 16.0,
                                        color: widget.accentColor,
                                      ),
                                      const SizedBox(width: 4.0),
                                      Flexible(
                                        child: Text(
                                          'Trang ${activeIndex + 1} / $safeTotal',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: pillText,
                                            letterSpacing: 0.1,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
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
