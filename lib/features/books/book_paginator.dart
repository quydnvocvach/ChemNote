import 'dart:math' as math;

import 'package:flutter/painting.dart';

import 'book_models.dart';

/// A single reflowed page produced by [BookPaginator.paginate].
class BookPaginatedPage {
  final int pageIndex;
  final int chapterIndex;
  final String chapterTitle;
  final String text;
  final bool isChapterStart;
  final int globalCharStart;
  final int globalCharEnd;

  const BookPaginatedPage({
    required this.pageIndex,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.text,
    required this.isChapterStart,
    required this.globalCharStart,
    required this.globalCharEnd,
  });
}

/// Complete live-pagination output for a reflowable ebook (EPUB / MOBI / TXT / MD).
class BookPaginationResult {
  final List<BookPaginatedPage> pages;
  final List<BookTocEntry> toc;
  final int totalChars;

  const BookPaginationResult({
    required this.pages,
    required this.toc,
    required this.totalChars,
  });

  /// Returns the page index containing [charOffset] so changing font size,
  /// line height, margins, or screen orientation keeps the reader on the exact
  /// same sentence.
  int pageIndexForCharOffset(int charOffset) {
    if (pages.isEmpty) return 0;
    if (charOffset <= 0) return 0;
    if (charOffset >= totalChars) return pages.length - 1;

    int lo = 0;
    int hi = pages.length - 1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      final BookPaginatedPage page = pages[mid];
      if (charOffset < page.globalCharStart) {
        hi = mid - 1;
      } else if (charOffset >= page.globalCharEnd && mid < pages.length - 1) {
        lo = mid + 1;
      } else {
        return mid;
      }
    }
    return lo.clamp(0, pages.length - 1).toInt();
  }
}

/// Pure-Flutter [TextPainter] live paginator that reflows ebook chapters into
/// crisp native pages instantaneously whenever typography or viewport changes.
class BookPaginator {
  static const double _chapterHeadingBottomGap = 16.0;
  static final RegExp _excessBlankLines = RegExp(r'\n{3,}');

  static BookPaginationResult paginate({
    required List<BookChapterData> chapters,
    required Size contentAreaSize,
    required TextStyle bodyStyle,
    required TextStyle headingStyle,
  }) {
    final double safeWidth = math.max(
      80.0,
      contentAreaSize.width.isFinite ? contentAreaSize.width : 320.0,
    );
    final double safeHeight = math.max(
      80.0,
      contentAreaSize.height.isFinite ? contentAreaSize.height : 480.0,
    );

    if (chapters.isEmpty) {
      return const BookPaginationResult(
        pages: <BookPaginatedPage>[
          BookPaginatedPage(
            pageIndex: 0,
            chapterIndex: 0,
            chapterTitle: '',
            text: '',
            isChapterStart: true,
            globalCharStart: 0,
            globalCharEnd: 0,
          ),
        ],
        toc: <BookTocEntry>[],
        totalChars: 0,
      );
    }

    final double fontSize = (bodyStyle.fontSize ?? 18.0).clamp(10.0, 48.0).toDouble();
    final double lineHeightFactor =
        (bodyStyle.height ?? 1.55).clamp(1.0, 3.0).toDouble();
    final double singleLineHeight = fontSize * lineHeightFactor;

    final List<BookPaginatedPage> pages = <BookPaginatedPage>[];
    final List<BookTocEntry> toc = <BookTocEntry>[];
    int globalCursor = 0;

    final TextPainter painter = TextPainter(
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.start,
    );

    try {
      for (int chIdx = 0; chIdx < chapters.length; chIdx++) {
        final BookChapterData chapter = chapters[chIdx];
        final String cleanTitle = chapter.title.trim();
        final String normalizedBody = _normalizeBodyText(chapter.plainText);
        final int chapterStartPageIndex = pages.length;

        if (cleanTitle.isNotEmpty) {
          toc.add(
            BookTocEntry(
              title: cleanTitle,
              pageIndex: chapterStartPageIndex,
              level: chapter.level.clamp(0, 4).toInt(),
            ),
          );
        }

        if (normalizedBody.isEmpty) {
          pages.add(
            BookPaginatedPage(
              pageIndex: pages.length,
              chapterIndex: chIdx,
              chapterTitle: cleanTitle,
              text: '',
              isChapterStart: true,
              globalCharStart: globalCursor,
              globalCharEnd: globalCursor,
            ),
          );
          continue;
        }

        double headingReserve = 0.0;
        if (cleanTitle.isNotEmpty) {
          painter.text = TextSpan(text: cleanTitle, style: headingStyle);
          painter.layout(maxWidth: safeWidth);
          headingReserve = painter.height + _chapterHeadingBottomGap;
        }

        final int bodyLen = normalizedBody.length;
        int start = 0;
        bool isFirstPageOfChapter = true;

        while (start < bodyLen) {
          final double availHeight = isFirstPageOfChapter
              ? math.max(singleLineHeight, safeHeight - headingReserve)
              : safeHeight;

          final int rawEnd = _findMaxFittingEnd(
            painter: painter,
            text: normalizedBody,
            start: start,
            maxWidth: safeWidth,
            maxHeight: availHeight,
            bodyStyle: bodyStyle,
            fontSize: fontSize,
            singleLineHeight: singleLineHeight,
          );

          final int snappedEnd = _snapToWordBoundary(
            text: normalizedBody,
            start: start,
            candidateEnd: rawEnd,
          );

          int nextStart = snappedEnd;
          while (nextStart < bodyLen &&
              _isWhitespace(normalizedBody.codeUnitAt(nextStart))) {
            nextStart++;
          }

          final String pageText =
              normalizedBody.substring(start, snappedEnd).trimRight();

          pages.add(
            BookPaginatedPage(
              pageIndex: pages.length,
              chapterIndex: chIdx,
              chapterTitle: cleanTitle,
              text: pageText,
              isChapterStart: isFirstPageOfChapter,
              globalCharStart: globalCursor + start,
              globalCharEnd: globalCursor + nextStart,
            ),
          );

          isFirstPageOfChapter = false;
          start = nextStart;
        }

        globalCursor += bodyLen;
      }
    } finally {
      painter.dispose();
    }

    if (pages.isEmpty) {
      pages.add(
        const BookPaginatedPage(
          pageIndex: 0,
          chapterIndex: 0,
          chapterTitle: '',
          text: '',
          isChapterStart: true,
          globalCharStart: 0,
          globalCharEnd: 0,
        ),
      );
    }

    return BookPaginationResult(
      pages: pages,
      toc: toc,
      totalChars: globalCursor,
    );
  }

  static String _normalizeBodyText(String raw) {
    if (raw.isEmpty) return '';
    return raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(_excessBlankLines, '\n\n')
        .trim();
  }

  /// Uses exponential galloping + binary search on character end offset so
  /// each page measures in O(log(charsPerPage)) rather than O(log(chapterLen)).
  static int _findMaxFittingEnd({
    required TextPainter painter,
    required String text,
    required int start,
    required double maxWidth,
    required double maxHeight,
    required TextStyle bodyStyle,
    required double fontSize,
    required double singleLineHeight,
  }) {
    final int remaining = text.length - start;
    if (remaining <= 1) return text.length;

    bool fits(int len) {
      painter.text = TextSpan(
        text: text.substring(start, start + len),
        style: bodyStyle,
      );
      painter.layout(maxWidth: maxWidth);
      return painter.height <= maxHeight + 0.5;
    }

    // Fast path: if the entire remainder fits on this page, return immediately.
    final int estCharsPerLine =
        math.max(8, (maxWidth / (fontSize * 0.54)).floor());
    final int estLines = math.max(1, (maxHeight / singleLineHeight).floor());
    final int initialGuess =
        (estCharsPerLine * estLines).clamp(1, remaining).toInt();

    if (remaining <= initialGuess * 2 && fits(remaining)) {
      return text.length;
    }

    int lo = 1;
    int hi = initialGuess;

    if (fits(hi)) {
      lo = hi;
      while (hi < remaining) {
        final int nextHi = math.min(remaining, hi * 2);
        if (fits(nextHi)) {
          lo = nextHi;
          hi = nextHi;
        } else {
          hi = nextHi;
          break;
        }
      }
      if (lo == remaining) {
        return text.length;
      }
    } else {
      // Initial guess overflowed; shrink upper bound cleanly before binary search.
      lo = 1;
      hi = initialGuess;
    }

    while (lo < hi) {
      final int mid = (lo + hi + 1) >> 1;
      if (fits(mid)) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }

    return start + math.max(1, lo);
  }

  /// Snaps [candidateEnd] back to the nearest newline or whitespace boundary
  /// so words are never cut in half, while always guaranteeing forward progress.
  static int _snapToWordBoundary({
    required String text,
    required int start,
    required int candidateEnd,
  }) {
    if (candidateEnd >= text.length) return text.length;
    if (candidateEnd <= start + 1) return candidateEnd;

    final int prevChar = text.codeUnitAt(candidateEnd - 1);
    final int nextChar = text.codeUnitAt(candidateEnd);
    if (_isWhitespace(prevChar) || _isWhitespace(nextChar)) {
      return candidateEnd;
    }

    // Search backward for a clean paragraph/line break or word space.
    for (int i = candidateEnd - 1; i > start; i--) {
      if (_isWhitespace(text.codeUnitAt(i))) {
        return i;
      }
    }

    // No whitespace found (e.g. a very long URL or unbreakable token): keep
    // candidateEnd to guarantee forward progress and prevent infinite loops,
    // while avoiding splitting a UTF-16 surrogate pair.
    int result = candidateEnd;
    if (result > start + 1 &&
        result < text.length &&
        _isHighSurrogate(text.codeUnitAt(result - 1)) &&
        _isLowSurrogate(text.codeUnitAt(result))) {
      result -= 1;
    }
    return result;
  }

  static bool _isHighSurrogate(int codeUnit) =>
      codeUnit >= 0xD800 && codeUnit <= 0xDBFF;

  static bool _isLowSurrogate(int codeUnit) =>
      codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;

  static bool _isWhitespace(int codeUnit) {
    return codeUnit == 0x20 || // space
        codeUnit == 0x0A || // \n
        codeUnit == 0x09 || // \t
        codeUnit == 0x0D || // \r
        codeUnit == 0x00A0; // nbsp
  }
}
