import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/models/notebook.dart';
import 'book_models.dart';

/// Kiểm tra tệp ảnh bìa tồn tại an toàn (tránh ném ngoại lệ trên môi trường test / đường dẫn hỏng).
bool _safeFileExists(String? path) {
  if (path == null || path.trim().isEmpty) return false;
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

/// Bìa sách 2.5D mang cảm giác sách in bìa cứng:
/// gáy sách có nếp gấp sáng/tối, mép giấy xếp chồng bên phải, bóng đổ ấm và thanh tiến độ mạ vàng.
class BookCoverCard extends StatelessWidget {
  final Notebook book;
  final double aspectRatio;
  final bool showProgressBar;
  final bool showFavoriteBadge;
  final VoidCallback? onFavoriteTap;
  final bool showStatusPill;
  final double borderRadius;
  final double elevation;

  const BookCoverCard({
    super.key,
    required this.book,
    this.aspectRatio = 0.70,
    this.showProgressBar = true,
    this.showFavoriteBadge = false,
    this.onFavoriteTap,
    this.showStatusPill = false,
    this.borderRadius = 9.0,
    this.elevation = 1.0,
  });

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final BookProgressInfo info = BookProgressInfo.fromNotebook(book);
    final double shadowScale = elevation.clamp(0.4, 2.0).toDouble();

    final String? customPath = book.customCoverImagePath;
    final String? firstPagePdfPath =
        (book.useFirstPageAsCover && book.pages.isNotEmpty)
            ? book.pages.first.pdfBackgroundPath
            : null;

    final Widget coverArt;
    if (_safeFileExists(customPath)) {
      coverArt = Image(
        image: ResizeImage(FileImage(File(customPath!)), width: 380),
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => _LiteraryHardboundCover(book: book),
      );
    } else if (_safeFileExists(firstPagePdfPath)) {
      coverArt = ColoredBox(
        color: const Color(0xFFFFFDF8),
        child: Image(
          image: ResizeImage(FileImage(File(firstPagePdfPath!)), width: 380),
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _LiteraryHardboundCover(book: book),
        ),
      );
    } else {
      coverArt = _LiteraryHardboundCover(book: book);
    }

    final BorderRadius coverRadius = BorderRadius.only(
      topLeft: const Radius.circular(3),
      bottomLeft: const Radius.circular(3),
      topRight: Radius.circular(borderRadius),
      bottomRight: Radius.circular(borderRadius),
    );

    final String statusLabel = info.isFinished
        ? 'Hoàn thành'
        : (info.percent > 0 ? '${info.percent}%' : '${info.totalPages} tr.');

    return AspectRatio(
      aspectRatio: aspectRatio,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Bóng đổ ấm nâng khối sách lên khỏi mặt kệ
          Positioned.fill(
            right: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: coverRadius,
                boxShadow: [
                  BoxShadow(
                    color: (isDark
                            ? const Color(0xFF000000)
                            : const Color(0xFF3E2918))
                        .withValues(
                      alpha: (isDark ? 0.56 : 0.22) *
                          shadowScale.clamp(0.5, 1.4).toDouble(),
                    ),
                    blurRadius: 14 * shadowScale,
                    spreadRadius: -2,
                    offset: Offset(3 * shadowScale, 7 * shadowScale),
                  ),
                  BoxShadow(
                    color: (isDark
                            ? const Color(0xFF000000)
                            : const Color(0xFF5A3E28))
                        .withValues(alpha: isDark ? 0.34 : 0.10),
                    blurRadius: 4 * shadowScale,
                    offset: const Offset(1, 2),
                  ),
                ],
              ),
            ),
          ),

          // Dải mép trang giấy xếp chồng ở cạnh phải (tạo độ dày 3D 4.5px)
          Positioned(
            top: 3.5,
            bottom: 3.5,
            right: 0,
            width: 6.5,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.only(
                  topRight: Radius.circular((borderRadius - 2).clamp(2.0, 12.0).toDouble()),
                  bottomRight: Radius.circular((borderRadius - 2).clamp(2.0, 12.0).toDouble()),
                ),
                border: Border.all(
                  color: isDark
                      ? const Color(0xFF3D3329)
                      : const Color(0xFFCBBBA2),
                  width: 0.6,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.only(
                  topRight: Radius.circular((borderRadius - 2).clamp(2.0, 12.0).toDouble()),
                  bottomRight: Radius.circular((borderRadius - 2).clamp(2.0, 12.0).toDouble()),
                ),
                child: CustomPaint(
                  painter: _StackedPaperEdgePainter(isDark: isDark),
                ),
              ),
            ),
          ),

          // Thân bìa sách chính
          Positioned.fill(
            right: 4.5,
            child: ClipRRect(
              borderRadius: coverRadius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  coverArt,

                  // Nếp gấp gáy sách (ánh sáng + bóng tạo chiều sâu bìa cứng)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 15,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            stops: const [0.0, 0.24, 0.44, 0.62, 1.0],
                            colors: [
                              Colors.black.withValues(alpha: 0.34),
                              Colors.black.withValues(alpha: 0.10),
                              Colors.white.withValues(alpha: 0.22),
                              Colors.black.withValues(alpha: 0.14),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                  // Viền mép sáng tinh tế ở cạnh trên/phải của bìa
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: coverRadius,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: isDark ? 0.12 : 0.22),
                            width: 0.7,
                          ),
                        ),
                      ),
                    ),
                  ),

                  // Nút Yêu thích (góc trên phải)
                  if (showFavoriteBadge && (book.isFavorite || onFavoriteTap != null))
                    Positioned(
                      top: 6,
                      right: 6,
                      child: _BookFavoriteButton(
                        isFavorite: book.isFavorite,
                        onTap: onFavoriteTap,
                      ),
                    ),

                  // Nhãn phần trăm / số trang tinh gọn ở góc dưới trái
                  if (showStatusPill && info.totalPages > 0)
                    Positioned(
                      left: 10,
                      bottom: showProgressBar ? 10 : 7,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xCC1E1610),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: const Color(0x55E2B878),
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            statusLabel,
                            style: const TextStyle(
                              color: Color(0xFFF7EBD9),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                      ),
                    ),

                  // Thanh tiến độ đọc mảnh ánh vàng ở cạnh dưới bìa
                  if (showProgressBar && info.totalPages > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 4,
                      child: IgnorePointer(
                        child: Container(
                          color: Colors.black.withValues(alpha: 0.36),
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: info.progress.clamp(0.0, 1.0).toDouble(),
                            child: Container(
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Color(0xFFC98A42),
                                    Color(0xFFF0C682),
                                  ],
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
          ),
        ],
      ),
    );
  }
}

/// Thẻ sách hoàn chỉnh trên kệ sách (gồm bìa 2.5D, thanh kệ gỗ ấm, tiêu đề, tác giả và nút menu).
class BookShelfCard extends StatelessWidget {
  final Notebook book;
  final bool isDark;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onMorePressed;
  final VoidCallback? onFavoriteTap;

  const BookShelfCard({
    super.key,
    required this.book,
    required this.isDark,
    required this.onTap,
    this.onLongPress,
    this.onMorePressed,
    this.onFavoriteTap,
  });

  @override
  Widget build(BuildContext context) {
    final BookProgressInfo info = BookProgressInfo.fromNotebook(book);
    final Color titleColor =
        isDark ? const Color(0xFFF3ECE0) : const Color(0xFF231A14);
    final Color mutedColor =
        isDark ? const Color(0xFFA59686) : const Color(0xFF6D5B4E);
    final Color accentGold =
        isDark ? const Color(0xFFDDA15E) : const Color(0xFFA85D2E);

    final String authorText = (book.bookAuthor ?? '').trim();
    final String metaLine = authorText.isNotEmpty
        ? authorText
        : (info.totalPages > 0
            ? 'Trang ${info.currentPageNumber}/${info.totalPages}'
            : 'Chưa có trang');

    return RepaintBoundary(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(12),
          splashColor: accentGold.withValues(alpha: 0.14),
          highlightColor: accentGold.withValues(alpha: 0.06),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Khối bìa sách 2.5D tự căn đáy nằm gọn trên mép kệ gỗ
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 2, 2, 0),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: BookCoverCard(
                      book: book,
                      aspectRatio: 0.70,
                      showProgressBar: true,
                      showFavoriteBadge: true,
                      onFavoriteTap: onFavoriteTap,
                      showStatusPill: true,
                    ),
                  ),
                ),
              ),

              // Mép kệ sách bằng gỗ/giấy da ấm ngay dưới chân sách
              Container(
                height: 6,
                margin: const EdgeInsets.only(top: 5, bottom: 7),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: isDark
                        ? const [Color(0xFF2E251D), Color(0xFF1A1410)]
                        : const [Color(0xFFE3D6C1), Color(0xFFCDBBA0)],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: isDark ? 0.34 : 0.09),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
              ),

              // Tiêu đề sách + nút ⋮
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: titleColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        height: 1.22,
                        letterSpacing: -0.1,
                      ),
                    ),
                  ),
                  if (onMorePressed != null)
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        tooltip: 'Tùy chọn sách',
                        icon: Icon(
                          Icons.more_vert_rounded,
                          size: 16,
                          color: mutedColor,
                        ),
                        onPressed: onMorePressed,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 2),

              // Dòng tác giả hoặc tiến độ + biểu tượng đánh dấu / ghi chú nhỏ
              Row(
                children: [
                  Expanded(
                    child: Text(
                      metaLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: mutedColor,
                        fontSize: 11,
                        fontStyle: authorText.isNotEmpty
                            ? FontStyle.italic
                            : FontStyle.normal,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (info.bookmarkCount > 0) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.bookmark_rounded,
                      size: 11,
                      color: accentGold,
                    ),
                    Text(
                      '${info.bookmarkCount}',
                      style: TextStyle(
                        color: mutedColor,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (info.annotatedPagesCount > 0) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.edit_note_rounded,
                      size: 12,
                      color: accentGold,
                    ),
                    Text(
                      '${info.annotatedPagesCount}',
                      style: TextStyle(
                        color: mutedColor,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Bìa sách bìa cứng cổ điển (fallback khi sách chưa có ảnh bìa riêng hoặc trang 1 PDF).
class _LiteraryHardboundCover extends StatelessWidget {
  final Notebook book;

  const _LiteraryHardboundCover({required this.book});

  @override
  Widget build(BuildContext context) {
    final Color base = Color(book.coverColorValue);
    final HSLColor hsl = HSLColor.fromColor(base);
    final Color topTone = hsl
        .withLightness((hsl.lightness + 0.08).clamp(0.14, 0.56).toDouble())
        .toColor();
    final Color bottomTone = hsl
        .withLightness((hsl.lightness - 0.10).clamp(0.08, 0.36).toDouble())
        .toColor();
    const Color goldFoil = Color(0xFFE3C082);
    const Color ivoryInk = Color(0xFFFAF3E6);
    final String author = (book.bookAuthor ?? '').trim();

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [topTone, base, bottomTone],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Khung viền mạ vàng tinh tế kiểu ấn phẩm cổ điển
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 9, 12),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: goldFoil.withValues(alpha: 0.45),
                    width: 0.9,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      border: Border.all(
                        color: goldFoil.withValues(alpha: 0.22),
                        width: 0.6,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Nội dung chữ trên bìa sách
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 15, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  Icons.auto_stories_outlined,
                  size: 15,
                  color: goldFoil.withValues(alpha: 0.80),
                ),
                const SizedBox(height: 8),
                Container(
                  width: 26,
                  height: 0.9,
                  color: goldFoil.withValues(alpha: 0.55),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: Center(
                    child: Text(
                      book.title,
                      textAlign: TextAlign.center,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'WatermarkCormorant',
                        fontStyle: FontStyle.italic,
                        fontWeight: FontWeight.w600,
                        fontSize: 17,
                        height: 1.18,
                        color: ivoryInk,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ),
                if (author.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(
                    width: 18,
                    height: 0.8,
                    color: goldFoil.withValues(alpha: 0.45),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    author,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: goldFoil.withValues(alpha: 0.90),
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BookFavoriteButton extends StatelessWidget {
  final bool isFavorite;
  final VoidCallback? onTap;

  const _BookFavoriteButton({
    required this.isFavorite,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final Widget badge = Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: const Color(0xB81E1610),
        shape: BoxShape.circle,
        border: Border.all(
          color: (isFavorite ? const Color(0xFFF3C368) : Colors.white)
              .withValues(alpha: 0.35),
          width: 0.7,
        ),
      ),
      child: Icon(
        isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
        size: 14,
        color: isFavorite ? const Color(0xFFF5C35B) : const Color(0xFFE7DDD0),
      ),
    );

    if (onTap == null) return badge;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: badge,
    );
  }
}

class _StackedPaperEdgePainter extends CustomPainter {
  final bool isDark;

  const _StackedPaperEdgePainter({required this.isDark});

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Offset.zero & size;
    final Paint bgPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: isDark
            ? const [Color(0xFF473E34), Color(0xFF2D261F)]
            : const [Color(0xFFFBF6EA), Color(0xFFE5DAC4)],
      ).createShader(rect);
    canvas.drawRect(rect, bgPaint);

    // Các vạch giấy mảnh song song dọc theo mép sách
    final Paint linePaint = Paint()
      ..color = (isDark ? Colors.black : const Color(0xFF9E8B70))
          .withValues(alpha: isDark ? 0.35 : 0.28)
      ..strokeWidth = 0.6;
    for (double x = 1.6; x < size.width - 0.8; x += 1.6) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _StackedPaperEdgePainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}
