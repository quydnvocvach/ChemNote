import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/models/drawing_elements.dart';
import '../../../core/models/note_page.dart';
import '../paper_templates.dart';

class _ThumbnailDecodeTask {
  final String path;
  final int targetWidth;
  final Completer<ui.Image?> completer;

  _ThumbnailDecodeTask({
    required this.path,
    required this.targetWidth,
    required this.completer,
  });
}

/// Singleton LRU cache + concurrency-limited async decoder for Page Grid PDF
/// thumbnails so 144Hz grid scrolling never stalls the UI thread or blows RAM.
class PageGridThumbnailCache {
  PageGridThumbnailCache._();

  static final PageGridThumbnailCache instance = PageGridThumbnailCache._();

  static const int maxEntries = 64;
  static const int maxConcurrentDecodes = 2;

  final LinkedHashMap<String, ui.Image> _cache =
      LinkedHashMap<String, ui.Image>();
  final Map<String, Future<ui.Image?>> _inFlight =
      <String, Future<ui.Image?>>{};
  final Queue<_ThumbnailDecodeTask> _queue = Queue<_ThumbnailDecodeTask>();
  int _activeDecodes = 0;

  ui.Image? getCached(String path) {
    if (path.isEmpty) return null;
    final ui.Image? existing = _cache.remove(path);
    if (existing != null) {
      _cache[path] = existing;
    }
    return existing;
  }

  Future<ui.Image?> requestThumbnail(
    String path, {
    int targetWidth = 220,
  }) {
    if (path.isEmpty) return Future<ui.Image?>.value(null);
    final ui.Image? cached = getCached(path);
    if (cached != null) return Future<ui.Image?>.value(cached);

    final Future<ui.Image?>? pending = _inFlight[path];
    if (pending != null) return pending;

    final Completer<ui.Image?> completer = Completer<ui.Image?>();
    final Future<ui.Image?> future = completer.future;
    _inFlight[path] = future;
    _queue.add(
      _ThumbnailDecodeTask(
        path: path,
        targetWidth: targetWidth,
        completer: completer,
      ),
    );
    _drainQueue();
    return future;
  }

  void _drainQueue() {
    while (_activeDecodes < maxConcurrentDecodes && _queue.isNotEmpty) {
      final _ThumbnailDecodeTask task = _queue.removeFirst();
      _activeDecodes++;
      unawaited(_executeTask(task));
    }
  }

  Future<void> _executeTask(_ThumbnailDecodeTask task) async {
    ui.Image? decoded;
    try {
      final File file = File(task.path);
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) {
          final ui.Codec codec = await ui.instantiateImageCodec(
            bytes,
            targetWidth: task.targetWidth,
          );
          try {
            final ui.FrameInfo frame = await codec.getNextFrame();
            decoded = frame.image;
          } finally {
            codec.dispose();
          }
        }
      }
      if (decoded != null) {
        final ui.Image? previous = _cache.remove(task.path);
        if (previous != null && !identical(previous, decoded)) {
          _scheduleDisposeImage(previous);
        }
        _cache[task.path] = decoded;
        _evictExcessIfNeeded();
      }
    } catch (_) {
      decoded = null;
    } finally {
      _inFlight.remove(task.path);
      if (!task.completer.isCompleted) {
        task.completer.complete(decoded);
      }
      _activeDecodes = math.max(0, _activeDecodes - 1);
      _drainQueue();
    }
  }

  void _evictExcessIfNeeded() {
    while (_cache.length > maxEntries) {
      final String oldestKey = _cache.keys.first;
      final ui.Image? removed = _cache.remove(oldestKey);
      if (removed != null) {
        _scheduleDisposeImage(removed);
      }
    }
  }

  void evict(String path) {
    final ui.Image? removed = _cache.remove(path);
    if (removed != null) {
      _scheduleDisposeImage(removed);
    }
  }

  void clear() {
    while (_queue.isNotEmpty) {
      final _ThumbnailDecodeTask task = _queue.removeFirst();
      _inFlight.remove(task.path);
      if (!task.completer.isCompleted) {
        task.completer.complete(null);
      }
    }
    if (_cache.isEmpty) return;
    final List<ui.Image> toDispose = _cache.values.toList(growable: false);
    _cache.clear();
    for (final ui.Image img in toDispose) {
      _scheduleDisposeImage(img);
    }
  }

  void _scheduleDisposeImage(ui.Image image) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      try {
        image.dispose();
      } catch (_) {}
    });
  }
}

/// Ultra-lightweight 144Hz Page Grid thumbnail card canvas.
///
/// Defers disk PNG decoding while the grid is actively fling-scrolling and draws
/// directly at card size via [_FastPageThumbnailPainter] (zero nested `FittedBox`,
/// zero full `CanvasPainter`, zero nested `Text`/`StickyNote` widget trees).
class PageGridThumbnail extends StatefulWidget {
  final NotePage page;
  final Map<String, ui.Image> pdfImageCache;
  final Map<String, ui.Image> elementImageCache;

  const PageGridThumbnail({
    super.key,
    required this.page,
    this.pdfImageCache = const <String, ui.Image>{},
    this.elementImageCache = const <String, ui.Image>{},
  });

  @override
  State<PageGridThumbnail> createState() => _PageGridThumbnailState();
}

class _PageGridThumbnailState extends State<PageGridThumbnail> {
  String? _requestedPath;
  ValueNotifier<bool>? _scrollingNotifier;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ValueNotifier<bool>? nextNotifier =
        Scrollable.maybeOf(context)?.position.isScrollingNotifier;
    if (!identical(_scrollingNotifier, nextNotifier)) {
      _scrollingNotifier?.removeListener(_onScrollingChanged);
      _scrollingNotifier = nextNotifier;
      _scrollingNotifier?.addListener(_onScrollingChanged);
    }
    _syncThumbnailState();
  }

  @override
  void didUpdateWidget(covariant PageGridThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page.pdfBackgroundPath != widget.page.pdfBackgroundPath ||
        oldWidget.page.id != widget.page.id) {
      _requestedPath = null;
    }
    _syncThumbnailState();
  }

  @override
  void dispose() {
    _scrollingNotifier?.removeListener(_onScrollingChanged);
    _scrollingNotifier = null;
    super.dispose();
  }

  void _onScrollingChanged() {
    if (!mounted) return;
    if (_scrollingNotifier?.value == false) {
      _syncThumbnailState();
    }
  }

  bool _shouldDeferDecode() {
    if (_scrollingNotifier?.value == true) return true;
    return Scrollable.recommendDeferredLoadingForContext(context);
  }

  void _syncThumbnailState() {
    final String? pdfPath = widget.page.pdfBackgroundPath;
    if (pdfPath == null || pdfPath.isEmpty) {
      _requestedPath = null;
      return;
    }

    // Fast path 1: already decoded in editor's active PDF RAM cache.
    if (widget.pdfImageCache[pdfPath] != null) return;

    // Fast path 2: already cached in lightweight PageGridThumbnailCache.
    if (PageGridThumbnailCache.instance.getCached(pdfPath) != null) return;

    // Skip disk decoding completely during active fling scrolling!
    if (_shouldDeferDecode()) return;
    if (_requestedPath == pdfPath) return;
    _requestedPath = pdfPath;

    unawaited(
      PageGridThumbnailCache.instance
          .requestThumbnail(pdfPath, targetWidth: 220)
          .then((ui.Image? img) {
        if (!mounted) return;
        if (widget.page.pdfBackgroundPath != pdfPath) return;
        if (img != null) {
          // Clear _requestedPath on success so if LRU later evicts this entry
          // while mounted, a subsequent sync can re-decode it safely.
          _requestedPath = null;
          setState(() {});
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String? pdfPath = widget.page.pdfBackgroundPath;
    final ui.Image? effectiveThumb = (pdfPath != null && pdfPath.isNotEmpty)
        ? (widget.pdfImageCache[pdfPath] ??
            PageGridThumbnailCache.instance.getCached(pdfPath))
        : null;

    return SizedBox.expand(
      child: CustomPaint(
        isComplex: false,
        willChange: false,
        painter: _FastPageThumbnailPainter(
          page: widget.page,
          pdfThumb: effectiveThumb,
          elementImageCache: widget.elementImageCache,
        ),
      ),
    );
  }
}

class _FastPageThumbnailPainter extends CustomPainter {
  static const int _maxStrokesRendered = 120;

  final NotePage page;
  final ui.Image? pdfThumb;
  final Map<String, ui.Image> elementImageCache;

  const _FastPageThumbnailPainter({
    required this.page,
    required this.pdfThumb,
    required this.elementImageCache,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final Size pageSize = PaperMetrics.pageSize(isLandscape: page.isLandscape);
    final double scale = math.min(
      size.width / pageSize.width,
      size.height / pageSize.height,
    );
    final double drawW = pageSize.width * scale;
    final double drawH = pageSize.height * scale;
    final double dx = (size.width - drawW) * 0.5;
    final double dy = (size.height - drawH) * 0.5;

    final PaperPalette palette = PaperPalette.of(page.paperColor);
    final bool hasPdfPath =
        page.pdfBackgroundPath != null && page.pdfBackgroundPath!.isNotEmpty;

    canvas.save();
    canvas.clipRect(Rect.fromLTWH(dx, dy, drawW, drawH));
    canvas.translate(dx, dy);
    canvas.scale(scale, scale);

    final Rect pageRect = Offset.zero & pageSize;

    // 1. Paper surface fill
    final Paint bgPaint = Paint()
      ..color = hasPdfPath ? const Color(0xFFFFFFFF) : palette.background;
    canvas.drawRect(pageRect, bgPaint);

    // 2. PDF background image OR lightweight symbolic paper template
    if (pdfThumb != null) {
      _paintContainedImage(canvas, pdfThumb!, pageRect);
    } else if (hasPdfPath) {
      // Subtle lightweight placeholder bars while deferred PDF thumbnail loads.
      final Paint skelPaint = Paint()..color = const Color(0xFFE2E8F0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            pageSize.width * 0.12,
            pageSize.height * 0.14,
            pageSize.width * 0.52,
            18.0,
          ),
          const Radius.circular(6),
        ),
        skelPaint,
      );
      for (int i = 0; i < 4; i++) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              pageSize.width * 0.12,
              pageSize.height * (0.24 + i * 0.09),
              pageSize.width * (i == 3 ? 0.45 : 0.76),
              12.0,
            ),
            const Radius.circular(4),
          ),
          skelPaint,
        );
      }
    } else {
      _paintSymbolicTemplate(canvas, pageSize, palette);
    }

    // 3. Image elements (drawn directly from RAM cache or clean muted rect)
    if (page.imageElements.isNotEmpty) {
      final Paint imgPlaceholderPaint = Paint()
        ..color = palette.line.withAlpha(140);
      final Paint imgBorderPaint = Paint()
        ..color = palette.majorLine.withAlpha(140)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0;
      for (final ImageElement img in page.imageElements) {
        final Rect dst = Rect.fromLTWH(img.x, img.y, img.width, img.height);
        final ui.Image? cachedImg = elementImageCache[img.filePath];
        if (cachedImg != null) {
          final double iw = cachedImg.width.toDouble();
          final double ih = cachedImg.height.toDouble();
          final double cl = img.cropLeft.clamp(0.0, 0.995).toDouble();
          final double ct = img.cropTop.clamp(0.0, 0.995).toDouble();
          final double cr = img.cropRight.clamp(cl + 0.005, 1.0).toDouble();
          final double cb = img.cropBottom.clamp(ct + 0.005, 1.0).toDouble();
          final Rect src = Rect.fromLTRB(
            iw * cl,
            ih * ct,
            iw * cr,
            ih * cb,
          );
          canvas.drawImageRect(
            cachedImg,
            src,
            dst,
            Paint()..filterQuality = FilterQuality.low,
          );
        } else {
          canvas.drawRect(dst, imgPlaceholderPaint);
          canvas.drawRect(dst, imgBorderPaint);
        }
      }
    }

    // 4. Tape elements (simple colored rects)
    if (page.tapeElements.isNotEmpty) {
      final Paint tapePaint = Paint();
      for (final TapeElement tape in page.tapeElements) {
        if (tape.isRevealed) continue;
        tapePaint.color = Color(tape.colorValue).withAlpha(220);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(tape.x, tape.y, tape.width, tape.height),
            const Radius.circular(6),
          ),
          tapePaint,
        );
      }
    }

    // 5. Sticky notes (simple colored rects, zero nested widgets!)
    if (page.stickyNotes.isNotEmpty) {
      final Paint stickyPaint = Paint();
      final Paint stickyBorder = Paint()
        ..color = Colors.black.withAlpha(55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0;
      for (final StickyNoteElement st in page.stickyNotes) {
        final double w =
            st.isCollapsed ? math.min(st.width, 210.0) : st.width;
        final double h = st.isCollapsed ? 40.0 : st.height;
        final RRect rr = RRect.fromRectAndRadius(
          Rect.fromLTWH(st.x, st.y, w, h),
          const Radius.circular(10),
        );
        stickyPaint.color = Color(st.colorValue);
        canvas.drawRRect(rr, stickyPaint);
        canvas.drawRRect(rr, stickyBorder);
      }
    }

    // 6. Text elements (2-3 faint horizontal bar strokes, zero Text widgets!)
    if (page.textElements.isNotEmpty) {
      final Paint textBarPaint = Paint()
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      for (final TextElement txt in page.textElements) {
        final double barW = math.max(40.0, txt.width);
        final double barThick =
            (txt.fontSize * 0.42).clamp(5.0, 14.0).toDouble();
        textBarPaint
          ..color = Color(txt.colorValue).withAlpha(150)
          ..strokeWidth = barThick;
        final int lines = txt.text.length > 60
            ? 3
            : (txt.text.length > 20 ? 2 : 1);
        final double stepY = math.max(barThick * 2.1, 18.0);
        for (int li = 0; li < lines; li++) {
          final double lineFactor = li == lines - 1 && lines > 1 ? 0.65 : 0.92;
          final double y = txt.y + barThick + li * stepY;
          canvas.drawLine(
            Offset(txt.x, y),
            Offset(txt.x + barW * lineFactor, y),
            textBarPaint,
          );
        }
      }
    }

    // 7. Strokes with aggressive LOD decimation (max 120 strokes, <=20 pts/stroke)
    if (page.strokes.isNotEmpty) {
      final int total = page.strokes.length;
      final double strokeStep =
          total > _maxStrokesRendered ? total / _maxStrokesRendered : 1.0;
      final Paint strokePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final Paint dotPaint = Paint()..style = PaintingStyle.fill;

      for (double sIdx = 0; sIdx < total; sIdx += strokeStep) {
        final Stroke stroke = page.strokes[sIdx.floor()];
        final List<StrokePoint> pts = stroke.points;
        if (pts.isEmpty) continue;

        final Color baseColor = Color(stroke.colorValue);
        final Color drawColor = stroke.toolType == ToolType.highlighter
            ? baseColor.withAlpha(95)
            : baseColor;
        final double drawWidth = math.max(stroke.width, 3.5);

        if (pts.length == 1) {
          dotPaint.color = drawColor;
          canvas.drawCircle(
            Offset(pts.first.x, pts.first.y),
            drawWidth * 0.5,
            dotPaint,
          );
          continue;
        }

        final int ptStride = math.max(1, pts.length ~/ 20);
        final Path path = Path()..moveTo(pts.first.x, pts.first.y);
        for (int p = ptStride; p < pts.length; p += ptStride) {
          path.lineTo(pts[p].x, pts[p].y);
        }
        if ((pts.length - 1) % ptStride != 0) {
          path.lineTo(pts.last.x, pts.last.y);
        }

        strokePaint
          ..color = drawColor
          ..strokeWidth = drawWidth;
        canvas.drawPath(path, strokePaint);
      }
    }

    canvas.restore();
  }

  void _paintContainedImage(Canvas canvas, ui.Image img, Rect bounds) {
    final double iw = img.width.toDouble();
    final double ih = img.height.toDouble();
    if (iw <= 0 || ih <= 0) return;
    final double scale = math.min(bounds.width / iw, bounds.height / ih);
    final double dstW = iw * scale;
    final double dstH = ih * scale;
    final Rect dst = Rect.fromLTWH(
      bounds.left + (bounds.width - dstW) * 0.5,
      bounds.top + (bounds.height - dstH) * 0.5,
      dstW,
      dstH,
    );
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, iw, ih),
      dst,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  void _paintSymbolicTemplate(
    Canvas canvas,
    Size pageSize,
    PaperPalette palette,
  ) {
    final Paint linePaint = Paint()
      ..color = palette.line.withAlpha(200)
      ..strokeWidth = 2.0;

    switch (page.templateType) {
      case PaperTemplateType.sageRibbon:
        canvas.drawRect(
          Rect.fromLTWH(0, 0, pageSize.width, 96.0),
          Paint()..color = const Color(0xFF7FA98B).withAlpha(65),
        );
        _drawSymbolicHorizontalLines(
          canvas,
          pageSize,
          linePaint,
          topStart: 136.0,
          count: 12,
        );
        break;
      case PaperTemplateType.cornell:
        canvas.drawRect(
          Rect.fromLTWH(0, 0, pageSize.width, 96.0),
          Paint()..color = palette.headerFill,
        );
        _drawSymbolicHorizontalLines(
          canvas,
          pageSize,
          linePaint,
          topStart: 130.0,
          count: 11,
        );
        canvas.drawLine(
          Offset(pageSize.width * 0.28, 96.0),
          Offset(pageSize.width * 0.28, pageSize.height * 0.85),
          Paint()
            ..color = palette.marginLine.withAlpha(190)
            ..strokeWidth = 3.0,
        );
        break;
      case PaperTemplateType.ruled:
        _drawSymbolicHorizontalLines(
          canvas,
          pageSize,
          linePaint,
          topStart: 96.0,
          count: 12,
        );
        break;
      case PaperTemplateType.vintageCream:
        canvas.drawRect(
          Rect.fromLTWH(
            32.0,
            32.0,
            pageSize.width - 64.0,
            pageSize.height - 64.0,
          ),
          Paint()
            ..color = palette.majorLine.withAlpha(160)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.0,
        );
        _drawSymbolicHorizontalLines(
          canvas,
          pageSize,
          linePaint,
          topStart: 110.0,
          count: 10,
          horizontalInset: 54.0,
        );
        break;
      case PaperTemplateType.twoColumnStudy:
        _drawSymbolicHorizontalLines(
          canvas,
          pageSize,
          linePaint,
          topStart: 96.0,
          count: 12,
        );
        canvas.drawLine(
          Offset(pageSize.width * 0.5, 80.0),
          Offset(pageSize.width * 0.5, pageSize.height - 50.0),
          Paint()
            ..color = palette.majorLine.withAlpha(180)
            ..strokeWidth = 3.0,
        );
        break;
      case PaperTemplateType.pastelGrid:
        canvas.drawRect(
          Rect.fromLTWH(0, 0, pageSize.width, 86.0),
          Paint()..color = palette.headerFill,
        );
        _drawSymbolicGrid(
          canvas,
          pageSize,
          linePaint,
          cols: 10,
          rows: 13,
          topStart: 96.0,
        );
        break;
      case PaperTemplateType.grid:
        _drawSymbolicGrid(
          canvas,
          pageSize,
          linePaint,
          cols: 10,
          rows: 14,
          topStart: 40.0,
        );
        break;
      case PaperTemplateType.hexagonal:
        // Subtle minimal single corner indicator — zero hexagon path storm!
        final Paint accent = Paint()
          ..color = palette.majorLine.withAlpha(120)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.0;
        canvas.drawCircle(
          Offset(pageSize.width * 0.5, pageSize.height * 0.5),
          math.min(pageSize.width, pageSize.height) * 0.12,
          accent,
        );
        break;
      case PaperTemplateType.dotted:
      case PaperTemplateType.blank:
        // Clean flat paper fill for maximum thumbnail frame budget.
        break;
    }
  }

  void _drawSymbolicHorizontalLines(
    Canvas canvas,
    Size pageSize,
    Paint paint, {
    required double topStart,
    required int count,
    double horizontalInset = 36.0,
  }) {
    if (count <= 0) return;
    final double usableH = math.max(100.0, pageSize.height - topStart - 60.0);
    final double step = usableH / count;
    for (int i = 0; i < count; i++) {
      final double y = topStart + i * step;
      canvas.drawLine(
        Offset(horizontalInset, y),
        Offset(pageSize.width - horizontalInset, y),
        paint,
      );
    }
  }

  void _drawSymbolicGrid(
    Canvas canvas,
    Size pageSize,
    Paint paint, {
    required int cols,
    required int rows,
    required double topStart,
  }) {
    final double insetX = 32.0;
    final double usableW = math.max(100.0, pageSize.width - insetX * 2.0);
    final double usableH = math.max(100.0, pageSize.height - topStart - 40.0);
    final double stepX = usableW / cols;
    final double stepY = usableH / rows;
    for (int c = 0; c <= cols; c++) {
      final double x = insetX + c * stepX;
      canvas.drawLine(
        Offset(x, topStart),
        Offset(x, topStart + usableH),
        paint,
      );
    }
    for (int r = 0; r <= rows; r++) {
      final double y = topStart + r * stepY;
      canvas.drawLine(
        Offset(insetX, y),
        Offset(insetX + usableW, y),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _FastPageThumbnailPainter old) {
    return old.page.id != page.id ||
        old.page.updatedAt != page.updatedAt ||
        old.page.strokes.length != page.strokes.length ||
        old.page.paperColor != page.paperColor ||
        old.page.templateType != page.templateType ||
        old.page.isLandscape != page.isLandscape ||
        old.page.pdfBackgroundPath != page.pdfBackgroundPath ||
        !identical(old.pdfThumb, pdfThumb) ||
        old.page.imageElements.length != page.imageElements.length ||
        old.page.textElements.length != page.textElements.length ||
        old.page.stickyNotes.length != page.stickyNotes.length ||
        old.page.tapeElements.length != page.tapeElements.length;
  }
}
