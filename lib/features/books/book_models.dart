import 'dart:math' as math;
import 'dart:ui' show Color;

import '../../core/models/notebook.dart';

/// Chế độ đọc sách trong Book Reader.
enum BookViewMode {
  flip,
  scroll,
}

extension BookViewModeX on BookViewMode {
  String get labelVi {
    switch (this) {
      case BookViewMode.flip:
        return 'Lật trang';
      case BookViewMode.scroll:
        return 'Lướt trang';
    }
  }

  String get storageValue {
    switch (this) {
      case BookViewMode.flip:
        return 'flip';
      case BookViewMode.scroll:
        return 'scroll';
    }
  }

  static BookViewMode fromStorage(Object? raw) {
    if (raw == BookViewMode.scroll) return BookViewMode.scroll;
    if (raw is String && raw.trim().toLowerCase() == 'scroll') {
      return BookViewMode.scroll;
    }
    return BookViewMode.flip;
  }
}

/// Bộ lọc tủ sách trong màn hình Thư viện Sách.
enum BookShelfFilter {
  all,
  reading,
  favorites,
  finished,
}

/// Kiểu âm thanh lật trang sách thật (3 mẫu thu âm trực tiếp + chế độ ngẫu nhiên).
enum BookFlipSoundStyle {
  style1,
  style2,
  style3,
  random,
}

extension BookFlipSoundStyleX on BookFlipSoundStyle {
  String get labelVi {
    switch (this) {
      case BookFlipSoundStyle.style1:
        return 'Giấy nhẹ (Âm 1)';
      case BookFlipSoundStyle.style2:
        return 'Sách chuẩn (Âm 2)';
      case BookFlipSoundStyle.style3:
        return 'Giấy dày (Âm 3)';
      case BookFlipSoundStyle.random:
        return 'Ngẫu nhiên';
    }
  }

  String get shortLabelVi {
    switch (this) {
      case BookFlipSoundStyle.style1:
        return 'Âm 1';
      case BookFlipSoundStyle.style2:
        return 'Âm 2';
      case BookFlipSoundStyle.style3:
        return 'Âm 3';
      case BookFlipSoundStyle.random:
        return 'Ngẫu nhiên';
    }
  }

  String get storageValue {
    switch (this) {
      case BookFlipSoundStyle.style1:
        return 'style1';
      case BookFlipSoundStyle.style2:
        return 'style2';
      case BookFlipSoundStyle.style3:
        return 'style3';
      case BookFlipSoundStyle.random:
        return 'random';
    }
  }

  int get nativeStyleIndex {
    switch (this) {
      case BookFlipSoundStyle.style1:
        return 0;
      case BookFlipSoundStyle.style2:
        return 1;
      case BookFlipSoundStyle.style3:
        return 2;
      case BookFlipSoundStyle.random:
        return -1;
    }
  }

  static BookFlipSoundStyle fromStorage(Object? raw) {
    if (raw is BookFlipSoundStyle) return raw;
    if (raw is String) {
      switch (raw.trim().toLowerCase()) {
        case 'style1':
          return BookFlipSoundStyle.style1;
        case 'style2':
          return BookFlipSoundStyle.style2;
        case 'style3':
          return BookFlipSoundStyle.style3;
        case 'random':
          return BookFlipSoundStyle.random;
      }
    }
    return BookFlipSoundStyle.style1;
  }
}

/// Thông tin tiến độ đọc và ghi chú của một cuốn sách.
class BookProgressInfo {
  final int totalPages;
  final int currentPageIndex;
  final int currentPageNumber;
  final double progress;
  final int percent;
  final bool isFinished;
  final bool isReading;
  final int bookmarkCount;
  final int annotatedPagesCount;

  const BookProgressInfo({
    required this.totalPages,
    required this.currentPageIndex,
    required this.currentPageNumber,
    required this.progress,
    required this.percent,
    required this.isFinished,
    required this.isReading,
    required this.bookmarkCount,
    required this.annotatedPagesCount,
  });

  factory BookProgressInfo.fromNotebook(Notebook book) {
    final int total = math.max(book.pages.length, book.bookTotalPages ?? 0);
    final int currentIdx =
        total <= 0 ? 0 : book.lastPageIndex.clamp(0, total - 1).toInt();
    final int currentNum = total == 0 ? 0 : currentIdx + 1;
    final double prog = total <= 1
        ? (total == 1 && book.lastOpenedAt != null ? 1.0 : 0.0)
        : ((currentIdx + 1) / total).clamp(0.0, 1.0).toDouble();
    final int pct = (prog * 100).round();
    final bool finished = total > 0 &&
        currentIdx >= total - 1 &&
        (total > 1 || book.lastOpenedAt != null);
    final bool reading =
        total > 0 && !finished && (currentIdx > 0 || book.lastOpenedAt != null);
    final int bookmarks = book.pages.where((p) => p.isBookmarked).length;
    final int annotated = book.pages
        .where(
          (p) =>
              p.strokes.isNotEmpty ||
              p.textElements.isNotEmpty ||
              p.stickyNotes.isNotEmpty,
        )
        .length;

    return BookProgressInfo(
      totalPages: total,
      currentPageIndex: currentIdx,
      currentPageNumber: currentNum,
      progress: prog,
      percent: pct,
      isFinished: finished,
      isReading: reading,
      bookmarkCount: bookmarks,
      annotatedPagesCount: annotated,
    );
  }
}

/// 4 chủ đề giấy đọc sách chân thực (Trắng, Kem, Giấy mịn, Kraft vàng nhạt).
enum BookReadingTheme {
  white,
  cream,
  mattePaper,
  kraftYellow,
}

extension BookReadingThemeX on BookReadingTheme {
  String get labelVi {
    switch (this) {
      case BookReadingTheme.white:
        return 'Trắng';
      case BookReadingTheme.cream:
        return 'Kem';
      case BookReadingTheme.mattePaper:
        return 'Giấy mịn';
      case BookReadingTheme.kraftYellow:
        return 'Kraft vàng nhạt';
    }
  }

  String get storageValue {
    switch (this) {
      case BookReadingTheme.white:
        return 'white';
      case BookReadingTheme.cream:
        return 'cream';
      case BookReadingTheme.mattePaper:
        return 'mattePaper';
      case BookReadingTheme.kraftYellow:
        return 'kraftYellow';
    }
  }

  static BookReadingTheme fromStorage(Object? raw) {
    if (raw is BookReadingTheme) return raw;
    if (raw is String) {
      switch (raw.trim().toLowerCase()) {
        case 'white':
          return BookReadingTheme.white;
        case 'cream':
          return BookReadingTheme.cream;
        case 'mattepaper':
        case 'matte_paper':
        case 'einkgray':
        case 'eink_gray':
        case 'eink':
          return BookReadingTheme.mattePaper;
        case 'kraftyellow':
        case 'kraft_yellow':
        case 'kraft':
        case 'dark':
          return BookReadingTheme.kraftYellow;
      }
    }
    return BookReadingTheme.cream;
  }

  Color get paperColor {
    switch (this) {
      case BookReadingTheme.white:
        return const Color(0xFFFFFFFF);
      case BookReadingTheme.cream:
        return const Color(0xFFF6ECD7);
      case BookReadingTheme.mattePaper:
        return const Color(0xFFE4E6E8);
      case BookReadingTheme.kraftYellow:
        return const Color(0xFFEEE0B8);
    }
  }

  Color get textColor {
    switch (this) {
      case BookReadingTheme.white:
        return const Color(0xFF1C1E21);
      case BookReadingTheme.cream:
        return const Color(0xFF2B2016);
      case BookReadingTheme.mattePaper:
        return const Color(0xFF1F2225);
      case BookReadingTheme.kraftYellow:
        return const Color(0xFF2D2013);
    }
  }

  Color get backdropColor {
    switch (this) {
      case BookReadingTheme.white:
        return const Color(0xFFE8E6E1);
      case BookReadingTheme.cream:
        return const Color(0xFFE3D7BF);
      case BookReadingTheme.mattePaper:
        return const Color(0xFFD2D5D8);
      case BookReadingTheme.kraftYellow:
        return const Color(0xFFDCCEA6);
    }
  }

  String? get paperTextureAsset {
    switch (this) {
      case BookReadingTheme.white:
      case BookReadingTheme.cream:
        return null;
      case BookReadingTheme.mattePaper:
        return 'assets/textures/paper_matte.jpg';
      case BookReadingTheme.kraftYellow:
        return 'assets/textures/paper_kraft.jpg';
    }
  }

  double get pdfTextureOverlayOpacity {
    switch (this) {
      case BookReadingTheme.white:
      case BookReadingTheme.cream:
        return 0.0;
      case BookReadingTheme.mattePaper:
        return 0.34;
      case BookReadingTheme.kraftYellow:
        return 0.36;
    }
  }

  Color? get pdfTintColor {
    switch (this) {
      case BookReadingTheme.white:
        return null;
      case BookReadingTheme.cream:
        return const Color(0x2AE8C88A);
      case BookReadingTheme.mattePaper:
        return const Color(0x1C9EA3A8);
      case BookReadingTheme.kraftYellow:
        return const Color(0x30DFC47B);
    }
  }

  String get cssBackgroundHex {
    switch (this) {
      case BookReadingTheme.white:
        return '#FFFFFF';
      case BookReadingTheme.cream:
        return '#F6ECD7';
      case BookReadingTheme.mattePaper:
        return '#E4E6E8';
      case BookReadingTheme.kraftYellow:
        return '#EEE0B8';
    }
  }

  String get cssTextHex {
    switch (this) {
      case BookReadingTheme.white:
        return '#1C1E21';
      case BookReadingTheme.cream:
        return '#2B2016';
      case BookReadingTheme.mattePaper:
        return '#1F2225';
      case BookReadingTheme.kraftYellow:
        return '#2D2013';
    }
  }
}

/// Bộ font chữ cho sách điện tử reflowable (EPUB / TXT / Markdown).
enum BookFontFamily {
  serif,
  literary,
  sans,
}

extension BookFontFamilyX on BookFontFamily {
  String get labelVi {
    switch (this) {
      case BookFontFamily.serif:
        return 'Literata / Serif';
      case BookFontFamily.literary:
        return 'Cormorant';
      case BookFontFamily.sans:
        return 'Sans hiện đại';
    }
  }

  String get storageValue {
    switch (this) {
      case BookFontFamily.serif:
        return 'serif';
      case BookFontFamily.literary:
        return 'literary';
      case BookFontFamily.sans:
        return 'sans';
    }
  }

  String get cssFontFamily {
    switch (this) {
      case BookFontFamily.serif:
        return "Georgia, 'Times New Roman', serif";
      case BookFontFamily.literary:
        return "'Cormorant Garamond', Georgia, serif";
      case BookFontFamily.sans:
        return 'system-ui, -apple-system, Roboto, sans-serif';
    }
  }

  static BookFontFamily fromStorage(Object? raw) {
    if (raw is BookFontFamily) return raw;
    if (raw is String) {
      switch (raw.trim().toLowerCase()) {
        case 'serif':
          return BookFontFamily.serif;
        case 'literary':
          return BookFontFamily.literary;
        case 'sans':
          return BookFontFamily.sans;
      }
    }
    return BookFontFamily.serif;
  }
}

/// Một mục trong Mục lục (TOC) của sách.
class BookTocEntry {
  final String title;
  final int pageIndex;
  final int level;

  const BookTocEntry({
    required this.title,
    required this.pageIndex,
    this.level = 0,
  });

  Map<String, dynamic> toJson() {
    return {
      'title': title,
      'pageIndex': pageIndex,
      'level': level,
    };
  }

  factory BookTocEntry.fromJson(Map<String, dynamic> json) {
    return BookTocEntry(
      title: json['title'] as String? ?? '',
      pageIndex: (json['pageIndex'] as num?)?.toInt() ?? 0,
      level: (json['level'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Nội dung một chương sách đã tách sạch CSS để có thể dàn trang lại theo 4 nền đọc & typography.
class BookChapterData {
  final String title;
  final String htmlBody;
  final String plainText;
  final int level;

  const BookChapterData({
    required this.title,
    required this.htmlBody,
    required this.plainText,
    this.level = 0,
  });

  Map<String, dynamic> toJson() {
    return {
      'title': title,
      'htmlBody': htmlBody,
      'plainText': plainText,
      'level': level,
    };
  }

  factory BookChapterData.fromJson(Map<String, dynamic> json) {
    return BookChapterData(
      title: json['title'] as String? ?? '',
      htmlBody: json['htmlBody'] as String? ?? '',
      plainText: json['plainText'] as String? ?? '',
      level: (json['level'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Nội dung văn bản, mục lục (TOC) và các chương nguồn của sách,
/// được lưu trong tệp sidecar riêng (`books_content/<bookId>.json`), KHÔNG nhúng vào Notebook JSON.
class BookTextContent {
  final String bookId;
  final String sourceFormat;
  final List<BookTocEntry> toc;
  final List<String> pageTexts;
  final List<BookChapterData> chapters;

  const BookTextContent({
    required this.bookId,
    required this.sourceFormat,
    this.toc = const [],
    this.pageTexts = const [],
    this.chapters = const [],
  });

  BookTextContent copyWith({
    String? bookId,
    String? sourceFormat,
    List<BookTocEntry>? toc,
    List<String>? pageTexts,
    List<BookChapterData>? chapters,
  }) {
    return BookTextContent(
      bookId: bookId ?? this.bookId,
      sourceFormat: sourceFormat ?? this.sourceFormat,
      toc: toc ?? this.toc,
      pageTexts: pageTexts ?? this.pageTexts,
      chapters: chapters ?? this.chapters,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'bookId': bookId,
      'sourceFormat': sourceFormat,
      'toc': toc.map((e) => e.toJson()).toList(),
      'pageTexts': pageTexts,
      'chapters': chapters.map((c) => c.toJson()).toList(),
    };
  }

  factory BookTextContent.fromJson(Map<String, dynamic> json) {
    final rawToc = json['toc'] as List<dynamic>? ?? const [];
    final rawPageTexts = json['pageTexts'] as List<dynamic>? ?? const [];
    final rawChapters = json['chapters'] as List<dynamic>? ?? const [];
    return BookTextContent(
      bookId: json['bookId'] as String? ?? '',
      sourceFormat: json['sourceFormat'] as String? ?? 'txt',
      toc: rawToc
          .whereType<Map<String, dynamic>>()
          .map(BookTocEntry.fromJson)
          .toList(),
      pageTexts: rawPageTexts.map((e) => e.toString()).toList(),
      chapters: rawChapters
          .whereType<Map<String, dynamic>>()
          .map(BookChapterData.fromJson)
          .toList(),
    );
  }
}
