import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models/notebook.dart';
import '../../core/providers/app_state.dart';
import 'book_models.dart';
import 'book_tts_service.dart';

const Color _kBookAccent = Color(0xFFC47A2C);
const Color _kBookAccentSoftDark = Color(0x38C47A2C);
const Color _kBookAccentSoftLight = Color(0x22C47A2C);

/// Bottom sheet tùy chỉnh giao diện đọc sách:
/// - 4 nền giấy đọc thật (Trắng, Kem, Giấy mịn, Kraft vàng nhạt) áp dụng tức thì.
/// - Phông chữ, cỡ chữ (13..28pt), giãn dòng (1.2..2.2), lề ngang (20..96px) dàn trang ngay lập tức.
Future<void> showBookAppearanceSheet({
  required BuildContext context,
  required AppState appState,
  bool hasReflowableChapters = false,
  Future<void> Function()? onReformatEbook,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetCtx) {
      return AnimatedBuilder(
        animation: appState,
        builder: (ctx, _) {
          final isDark = Theme.of(ctx).brightness == Brightness.dark;
          final fg =
              isDark ? const Color(0xFFF3ECE1) : const Color(0xFF231C16);
          final muted =
              isDark ? const Color(0xFFA79C8E) : const Color(0xFF6B5E50);
          final cardBg =
              isDark ? const Color(0xFF1F1C19) : const Color(0xFFF5EFE5);
          final borderColor = isDark
              ? Colors.white.withAlpha(22)
              : const Color(0xFFD9CEBC);
          final activeTheme = appState.bookReadingTheme;
          final activeFont = appState.bookFontFamily;
          final fontSize = appState.bookFontSize.clamp(13.0, 28.0).toDouble();
          final lineHeight =
              appState.bookLineHeight.clamp(1.2, 2.2).toDouble();
          final horizontalMargin =
              appState.bookHorizontalMargin.clamp(20.0, 96.0).toDouble();

          return DraggableScrollableSheet(
            initialChildSize: 0.80,
            minChildSize: 0.48,
            maxChildSize: 0.92,
            expand: false,
            builder: (_, scrollController) {
              return ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(18, 2, 18, 24),
                children: [
                  Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: isDark
                              ? _kBookAccentSoftDark
                              : _kBookAccentSoftLight,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.text_fields_rounded,
                          size: 19,
                          color: _kBookAccent,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Giao diện đọc sách',
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                            Text(
                              '4 nền đọc dịu mắt · Phông chữ · Cỡ chữ · Lề trang',
                              style: TextStyle(fontSize: 12, color: muted),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Đóng',
                        onPressed: () => Navigator.of(sheetCtx).pop(),
                        icon: Icon(Icons.close_rounded, color: muted),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _sheetSectionTitle('Màu nền đọc (Áp dụng ngay)', muted),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (int i = 0;
                          i < BookReadingTheme.values.length;
                          i++) ...[
                        Expanded(
                          child: _ThemeSwatchCard(
                            theme: BookReadingTheme.values[i],
                            selected:
                                activeTheme == BookReadingTheme.values[i],
                            isDarkUi: isDark,
                            onTap: () => appState.setBookReadingTheme(
                              BookReadingTheme.values[i],
                            ),
                          ),
                        ),
                        if (i < BookReadingTheme.values.length - 1)
                          const SizedBox(width: 8),
                      ],
                    ],
                  ),
                  const SizedBox(height: 18),
                  _sheetSectionTitle('Phông chữ đọc sách', muted),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (int i = 0;
                          i < BookFontFamily.values.length;
                          i++) ...[
                        Expanded(
                          child: _FontFamilyChip(
                            family: BookFontFamily.values[i],
                            selected: activeFont == BookFontFamily.values[i],
                            isDarkUi: isDark,
                            cardBg: cardBg,
                            borderColor: borderColor,
                            fg: fg,
                            onTap: () => appState.setBookFontFamily(
                              BookFontFamily.values[i],
                            ),
                          ),
                        ),
                        if (i < BookFontFamily.values.length - 1)
                          const SizedBox(width: 8),
                      ],
                    ],
                  ),
                  const SizedBox(height: 18),
                  _TypographySliderTile(
                    icon: Icons.format_size_rounded,
                    label: 'Cỡ chữ',
                    valueBadge: '${fontSize.round()} pt',
                    value: fontSize,
                    min: 13.0,
                    max: 28.0,
                    divisions: 15,
                    fg: fg,
                    muted: muted,
                    onChanged: appState.setBookFontSize,
                  ),
                  const SizedBox(height: 8),
                  _TypographySliderTile(
                    icon: Icons.format_line_spacing_rounded,
                    label: 'Giãn dòng',
                    valueBadge: '${lineHeight.toStringAsFixed(2)}×',
                    value: lineHeight,
                    min: 1.2,
                    max: 2.2,
                    divisions: 20,
                    fg: fg,
                    muted: muted,
                    onChanged: appState.setBookLineHeight,
                  ),
                  const SizedBox(height: 8),
                  _TypographySliderTile(
                    icon: Icons.space_bar_rounded,
                    label: 'Lề ngang trang',
                    valueBadge: '${horizontalMargin.round()} px',
                    value: horizontalMargin,
                    min: 20.0,
                    max: 96.0,
                    divisions: 19,
                    fg: fg,
                    muted: muted,
                    onChanged: appState.setBookHorizontalMargin,
                  ),
                  const SizedBox(height: 14),
                  // Compact live preview card matching chosen paper/texture/text/font/spacing
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      decoration: BoxDecoration(
                        color: activeTheme.paperColor,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: borderColor),
                      ),
                      child: Stack(
                        children: [
                          if (activeTheme.paperTextureAsset != null)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: Image.asset(
                                  activeTheme.paperTextureAsset!,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, __, ___) =>
                                      const SizedBox.shrink(),
                                ),
                              ),
                            ),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: (horizontalMargin * 0.45)
                                  .clamp(12.0, 42.0)
                                  .toDouble(),
                              vertical: 14,
                            ),
                            child: Text(
                              'Mỗi trang sách mở ra một chân trời yên tĩnh — '
                              'đọc sâu trên bề mặt giấy dịu mắt và trích nhanh ý hay sang sổ ghi chú.',
                              style: TextStyle(
                                color: activeTheme.textColor,
                                fontFamily: activeFont == BookFontFamily.literary
                                    ? 'WatermarkCormorant'
                                    : null,
                                fontSize: (fontSize * 0.85)
                                    .clamp(12.0, 22.0)
                                    .toDouble(),
                                height: lineHeight,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cardBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: borderColor),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.bolt_rounded,
                          size: 18,
                          color: _kBookAccent,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            hasReflowableChapters
                                ? 'Thay đổi cỡ chữ, giãn dòng, lề và nền giấy áp dụng ngay lập tức!'
                                : 'Thay đổi cỡ chữ, giãn dòng, lề và nền giấy áp dụng ngay lập tức! (Sách PDF áp dụng trực tiếp 4 bề mặt giấy lên trang đọc.)',
                            style: TextStyle(
                              fontSize: 12,
                              color: muted,
                              height: 1.38,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          );
        },
      );
    },
  );
}

/// Bottom sheet 2 tab cho Book Reader:
/// - Tab 1: Mục lục (TOC) + danh sách trang đã đánh dấu (Bookmarks).
/// - Tab 2: Nghe đọc (TTS) + chọn đoạn trích & "Tạo trang ghi chú từ đoạn này".
Future<void> showBookTocAndToolsSheet({
  required BuildContext context,
  required AppState appState,
  required Notebook book,
  required int currentPageIndex,
  required BookTextContent? textContent,
  required ValueChanged<int> onJumpToPage,
  required Future<void> Function(String excerpt, String? targetNotebookId)
      onCreateNoteFromExcerpt,
  int initialTabIndex = 0,
  List<BookTocEntry>? overrideToc,
  String? overrideCurrentPageText,
  int? overrideTotalPages,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetCtx) {
      return _BookTocAndToolsSheetBody(
        appState: appState,
        book: book,
        currentPageIndex: currentPageIndex,
        textContent: textContent,
        onJumpToPage: onJumpToPage,
        onCreateNoteFromExcerpt: onCreateNoteFromExcerpt,
        initialTabIndex: initialTabIndex,
        overrideToc: overrideToc,
        overrideCurrentPageText: overrideCurrentPageText,
        overrideTotalPages: overrideTotalPages,
      );
    },
  );
}

class _BookTocAndToolsSheetBody extends StatefulWidget {
  final AppState appState;
  final Notebook book;
  final int currentPageIndex;
  final BookTextContent? textContent;
  final ValueChanged<int> onJumpToPage;
  final Future<void> Function(String excerpt, String? targetNotebookId)
      onCreateNoteFromExcerpt;
  final int initialTabIndex;
  final List<BookTocEntry>? overrideToc;
  final String? overrideCurrentPageText;
  final int? overrideTotalPages;

  const _BookTocAndToolsSheetBody({
    required this.appState,
    required this.book,
    required this.currentPageIndex,
    required this.textContent,
    required this.onJumpToPage,
    required this.onCreateNoteFromExcerpt,
    required this.initialTabIndex,
    this.overrideToc,
    this.overrideCurrentPageText,
    this.overrideTotalPages,
  });

  @override
  State<_BookTocAndToolsSheetBody> createState() =>
      _BookTocAndToolsSheetBodyState();
}

class _BookTocAndToolsSheetBodyState extends State<_BookTocAndToolsSheetBody>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  late final TextEditingController _excerptController;
  late String _languageCode;
  late double _rate;
  String? _selectedTargetNotebookId;
  int? _selectedParagraphIndex;
  bool _isCreatingNote = false;

  int get _effectiveTotalPages => math.max(
        1,
        widget.overrideTotalPages ?? widget.book.pages.length,
      );

  int get _safePageIndex =>
      widget.currentPageIndex.clamp(0, _effectiveTotalPages - 1).toInt();

  String get _currentPageText {
    if (widget.overrideCurrentPageText != null) {
      return widget.overrideCurrentPageText!.trim();
    }
    final texts = widget.textContent?.pageTexts;
    if (texts == null || _safePageIndex < 0 || _safePageIndex >= texts.length) {
      return '';
    }
    return texts[_safePageIndex].trim();
  }

  List<String> get _paragraphs {
    final raw = _currentPageText;
    if (raw.isEmpty) return const [];
    final split = raw
        .split(RegExp(r'\n\s*\n+|\n'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return split;
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 1).toInt(),
    );
    _languageCode = BookTtsService.instance.currentLanguageCode;
    _rate = BookTtsService.instance.currentRate;
    final initialParagraphs = _paragraphs;
    _excerptController = TextEditingController(
      text: initialParagraphs.isNotEmpty ? initialParagraphs.first : '',
    );
    if (initialParagraphs.isNotEmpty) {
      _selectedParagraphIndex = 0;
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _excerptController.dispose();
    super.dispose();
  }

  void _selectLanguage(String code) {
    BookTtsService.instance.setLanguage(code);
    setState(() {
      _languageCode = code;
    });
  }

  void _selectRate(double rate) {
    BookTtsService.instance.setRate(rate);
    setState(() {
      _rate = rate;
    });
  }

  Future<void> _speakText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Chưa có văn bản để đọc. Hãy nhập hoặc dán đoạn cần nghe đọc.',
          ),
        ),
      );
      return;
    }
    await BookTtsService.instance.speak(
      trimmed,
      languageCode: _languageCode,
      rate: _rate,
    );
  }

  Future<void> _handleCreateNote() async {
    final excerpt = _excerptController.text.trim();
    if (excerpt.isEmpty || _isCreatingNote) return;
    setState(() => _isCreatingNote = true);
    try {
      await widget.onCreateNoteFromExcerpt(excerpt, _selectedTargetNotebookId);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() => _isCreatingNote = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = isDark ? const Color(0xFFF3ECE1) : const Color(0xFF231C16);
    final muted = isDark ? const Color(0xFFA79C8E) : const Color(0xFF6B5E50);
    final cardBg = isDark ? const Color(0xFF1F1C19) : const Color(0xFFF5EFE5);
    final borderColor =
        isDark ? Colors.white.withAlpha(22) : const Color(0xFFD9CEBC);
    final double sheetHeight =
        (MediaQuery.sizeOf(context).height * 0.78).clamp(420.0, 760.0).toDouble();

    return SizedBox(
      height: sheetHeight,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 10, 6),
            child: Row(
              children: [
                const Icon(
                  Icons.menu_book_rounded,
                  size: 20,
                  color: _kBookAccent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: fg,
                        ),
                      ),
                      Text(
                        'Trang ${_safePageIndex + 1} / $_effectiveTotalPages',
                        style: TextStyle(fontSize: 12, color: muted),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Đóng',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: muted),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabController,
            labelColor: _kBookAccent,
            unselectedLabelColor: muted,
            indicatorColor: _kBookAccent,
            tabs: const [
              Tab(
                icon: Icon(Icons.toc_rounded, size: 18),
                text: 'Mục lục (TOC)',
              ),
              Tab(
                icon: Icon(Icons.record_voice_over_rounded, size: 18),
                text: 'Đọc & Trích chú',
              ),
            ],
          ),
          Divider(height: 1, color: borderColor),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildTocTab(
                  isDark: isDark,
                  fg: fg,
                  muted: muted,
                  cardBg: cardBg,
                  borderColor: borderColor,
                ),
                _buildTtsAndExcerptTab(
                  isDark: isDark,
                  fg: fg,
                  muted: muted,
                  cardBg: cardBg,
                  borderColor: borderColor,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTocTab({
    required bool isDark,
    required Color fg,
    required Color muted,
    required Color cardBg,
    required Color borderColor,
  }) {
    final toc =
        widget.overrideToc ?? widget.textContent?.toc ?? const <BookTocEntry>[];
    final pageTexts = widget.textContent?.pageTexts ?? const <String>[];
    final bookmarkedIndices = <int>[
      for (int i = 0; i < widget.book.pages.length; i++)
        if (widget.book.pages[i].isBookmarked) i,
    ];

    int activeTocIdx = -1;
    for (int i = 0; i < toc.length; i++) {
      if (toc[i].pageIndex <= _safePageIndex) {
        activeTocIdx = i;
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      children: [
        _sheetSectionTitle(
          'Mục lục chương (${toc.length})',
          muted,
        ),
        const SizedBox(height: 8),
        if (toc.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor),
            ),
            child: Text(
              'Cuốn sách này chưa có mục lục chương tự động. '
              'Sách EPUB, Markdown (.md) hoặc văn bản có tiêu đề chương sẽ tự động tạo mục lục tại đây.',
              style: TextStyle(fontSize: 12.5, color: muted, height: 1.45),
            ),
          )
        else
          Material(
            color: cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: borderColor),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (int i = 0; i < toc.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: borderColor),
                  InkWell(
                    onTap: () {
                      Navigator.of(context).pop();
                      widget.onJumpToPage(toc[i].pageIndex);
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: EdgeInsets.fromLTRB(
                        14.0 + (toc[i].level.clamp(0, 4).toInt()) * 14.0,
                        11,
                        14,
                        11,
                      ),
                      decoration: BoxDecoration(
                        color: i == activeTocIdx
                            ? (isDark
                                ? _kBookAccentSoftDark
                                : _kBookAccentSoftLight)
                            : Colors.transparent,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            i == activeTocIdx
                                ? Icons.play_arrow_rounded
                                : Icons.chevron_right_rounded,
                            size: 17,
                            color: i == activeTocIdx ? _kBookAccent : muted,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              toc[i].title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: toc[i].level <= 0 ? 13.5 : 12.5,
                                fontWeight: i == activeTocIdx
                                    ? FontWeight.w700
                                    : (toc[i].level <= 0
                                        ? FontWeight.w600
                                        : FontWeight.w400),
                                color: i == activeTocIdx ? _kBookAccent : fg,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Tr. ${toc[i].pageIndex + 1}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: i == activeTocIdx ? _kBookAccent : muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        const SizedBox(height: 18),
        _sheetSectionTitle(
          'Trang đã đánh dấu (${bookmarkedIndices.length})',
          muted,
        ),
        const SizedBox(height: 8),
        if (bookmarkedIndices.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor),
            ),
            child: Text(
              'Chưa có trang nào được đánh dấu. Nhấn biểu tượng dấu trang trên thanh trên cùng để lưu nhanh vị trí đọc quan trọng.',
              style: TextStyle(fontSize: 12.5, color: muted, height: 1.45),
            ),
          )
        else
          Material(
            color: cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: borderColor),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (int i = 0; i < bookmarkedIndices.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: borderColor),
                  Builder(
                    builder: (_) {
                      final pageIdx = bookmarkedIndices[i];
                      final snippet = (pageIdx < pageTexts.length)
                          ? pageTexts[pageIdx]
                              .replaceAll(RegExp(r'\s+'), ' ')
                              .trim()
                          : '';
                      return ListTile(
                        dense: true,
                        leading: const Icon(
                          Icons.bookmark_rounded,
                          color: Color(0xFFFACC15),
                          size: 20,
                        ),
                        title: Text(
                          'Trang ${pageIdx + 1}',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: fg,
                          ),
                        ),
                        subtitle: snippet.isNotEmpty
                            ? Text(
                                snippet,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: muted),
                              )
                            : null,
                        trailing: Icon(
                          Icons.arrow_forward_ios_rounded,
                          size: 14,
                          color: muted,
                        ),
                        onTap: () {
                          Navigator.of(context).pop();
                          widget.onJumpToPage(pageIdx);
                        },
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildTtsAndExcerptTab({
    required bool isDark,
    required Color fg,
    required Color muted,
    required Color cardBg,
    required Color borderColor,
  }) {
    final paragraphs = _paragraphs;
    final pageText = _currentPageText;
    final activeNotes = widget.appState.activeNotebooks;
    const speeds = <double>[0.8, 1.0, 1.25, 1.5];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      children: [
        // TTS Voice Reading Controls
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.volume_up_rounded,
                    size: 19,
                    color: _kBookAccent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Nghe đọc bằng giọng nói (TTS)',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: fg,
                      ),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: BookTtsService.instance.isSpeakingNotifier,
                    builder: (_, isSpeaking, __) {
                      return FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: isSpeaking
                              ? const Color(0xFFDC2626)
                              : _kBookAccent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          minimumSize: const Size(0, 34),
                        ),
                        onPressed: () {
                          if (isSpeaking) {
                            unawaited(BookTtsService.instance.stop());
                          } else {
                            final textToRead =
                                _excerptController.text.trim().isNotEmpty
                                    ? _excerptController.text.trim()
                                    : pageText;
                            unawaited(_speakText(textToRead));
                          }
                        },
                        icon: Icon(
                          isSpeaking
                              ? Icons.stop_rounded
                              : Icons.play_arrow_rounded,
                          size: 18,
                        ),
                        label: Text(
                          isSpeaking ? 'Dừng đọc' : 'Đọc ngay',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _ChoicePill(
                      label: 'EN Tiếng Anh',
                      selected: _languageCode.toLowerCase().startsWith('en'),
                      isDark: isDark,
                      fg: fg,
                      borderColor: borderColor,
                      onTap: () => _selectLanguage('en-US'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _ChoicePill(
                      label: 'VI Tiếng Việt',
                      selected: _languageCode.toLowerCase().startsWith('vi'),
                      isDark: isDark,
                      fg: fg,
                      borderColor: borderColor,
                      onTap: () => _selectLanguage('vi-VN'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Text(
                    'Tốc độ:',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: muted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  for (final spd in speeds) ...[
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: _ChoicePill(
                          label: '${spd}x',
                          selected: (_rate - spd).abs() < 0.05,
                          isDark: isDark,
                          fg: fg,
                          borderColor: borderColor,
                          compact: true,
                          onTap: () => _selectRate(spd),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (pageText.isNotEmpty) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: _kBookAccent,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => unawaited(_speakText(pageText)),
                    icon: const Icon(Icons.menu_book_outlined, size: 16),
                    label: Text(
                      'Đọc cả Trang ${_safePageIndex + 1}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Paragraph picker (when reflowable text exists on current page)
        if (paragraphs.isNotEmpty) ...[
          _sheetSectionTitle(
            'Chạm đoạn văn trên Trang ${_safePageIndex + 1} để chọn nhanh',
            muted,
          ),
          const SizedBox(height: 8),
          for (int i = 0; i < paragraphs.length; i++) ...[
            InkWell(
              onTap: () {
                setState(() {
                  _selectedParagraphIndex = i;
                  _excerptController.text = paragraphs[i];
                });
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: _selectedParagraphIndex == i
                      ? (isDark
                          ? _kBookAccentSoftDark
                          : _kBookAccentSoftLight)
                      : cardBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _selectedParagraphIndex == i
                        ? _kBookAccent
                        : borderColor,
                  ),
                ),
                child: Text(
                  paragraphs[i],
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: fg, height: 1.4),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
        ],

        // Excerpt editor + Create Note from Excerpt
        _sheetSectionTitle(
          'Đoạn trích gửi sang Ghi chú ChemNote',
          muted,
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _excerptController,
          minLines: 3,
          maxLines: 5,
          onChanged: (_) => setState(() {}),
          style: TextStyle(fontSize: 13.5, color: fg, height: 1.45),
          decoration: InputDecoration(
            hintText: paragraphs.isEmpty
                ? 'Nhập hoặc dán câu trích dẫn từ trang sách PDF này để nghe đọc hoặc tạo trang ghi chú...'
                : 'Chỉnh sửa đoạn trích đã chọn trước khi tạo trang ghi chú...',
            hintStyle: TextStyle(fontSize: 12.5, color: muted),
            filled: true,
            fillColor: cardBg,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: borderColor),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: borderColor),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: _kBookAccent, width: 1.4),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _sheetSectionTitle('Nơi lưu trang ghi chú', muted),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: const Text('Tạo sổ ghi chú mới'),
                  selected: _selectedTargetNotebookId == null,
                  selectedColor:
                      isDark ? _kBookAccentSoftDark : _kBookAccentSoftLight,
                  onSelected: (_) =>
                      setState(() => _selectedTargetNotebookId = null),
                ),
              ),
              for (final nb in activeNotes)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: Text(
                        nb.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    selected: _selectedTargetNotebookId == nb.id,
                    selectedColor:
                        isDark ? _kBookAccentSoftDark : _kBookAccentSoftLight,
                    onSelected: (_) =>
                        setState(() => _selectedTargetNotebookId = nb.id),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: _kBookAccent,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed:
              (_isCreatingNote || _excerptController.text.trim().isEmpty)
                  ? null
                  : _handleCreateNote,
          icon: _isCreatingNote
              ? const SizedBox(
                  width: 17,
                  height: 17,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.note_add_rounded, size: 19),
          label: const Text(
            'Tạo trang ghi chú từ đoạn này',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

Widget _sheetSectionTitle(String text, Color color) {
  return Text(
    text,
    style: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      color: color,
      letterSpacing: 0.2,
    ),
  );
}

class _ThemeSwatchCard extends StatelessWidget {
  final BookReadingTheme theme;
  final bool selected;
  final bool isDarkUi;
  final VoidCallback onTap;

  const _ThemeSwatchCard({
    required this.theme,
    required this.selected,
    required this.isDarkUi,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final border = selected
        ? _kBookAccent
        : (isDarkUi ? Colors.white.withAlpha(32) : const Color(0xFFCFC4B2));
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            height: 52,
            decoration: BoxDecoration(
              color: theme.paperColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: border,
                width: selected ? 2.2 : 1.0,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: _kBookAccent.withAlpha(64),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10.5),
              child: Stack(
                children: [
                  if (theme.paperTextureAsset != null)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Image.asset(
                          theme.paperTextureAsset!,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) =>
                              const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  Center(
                    child: Text(
                      'Aa',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: theme.textColor,
                      ),
                    ),
                  ),
                  if (selected)
                    const Positioned(
                      right: 5,
                      top: 5,
                      child: Icon(
                        Icons.check_circle_rounded,
                        size: 15,
                        color: _kBookAccent,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            theme.labelVi,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? _kBookAccent
                  : (isDarkUi
                      ? const Color(0xFFD6CEC2)
                      : const Color(0xFF4C4339)),
            ),
          ),
        ],
      ),
    );
  }
}

class _FontFamilyChip extends StatelessWidget {
  final BookFontFamily family;
  final bool selected;
  final bool isDarkUi;
  final Color cardBg;
  final Color borderColor;
  final Color fg;
  final VoidCallback onTap;

  const _FontFamilyChip({
    required this.family,
    required this.selected,
    required this.isDarkUi,
    required this.cardBg,
    required this.borderColor,
    required this.fg,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? (isDarkUi ? _kBookAccentSoftDark : _kBookAccentSoftLight)
              : cardBg,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: selected ? _kBookAccent : borderColor,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Text(
          family.labelVi,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily:
                family == BookFontFamily.literary ? 'WatermarkCormorant' : null,
            fontSize: family == BookFontFamily.literary ? 14 : 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? _kBookAccent : fg,
          ),
        ),
      ),
    );
  }
}

class _TypographySliderTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String valueBadge;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final Color fg;
  final Color muted;
  final ValueChanged<double> onChanged;

  const _TypographySliderTile({
    required this.icon,
    required this.label,
    required this.valueBadge,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.fg,
    required this.muted,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Icon(icon, size: 17, color: muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              valueBadge,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: _kBookAccent,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: _kBookAccent,
            thumbColor: _kBookAccent,
            overlayColor: _kBookAccent.withAlpha(36),
            trackHeight: 3.0,
          ),
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

class _ChoicePill extends StatelessWidget {
  final String label;
  final bool selected;
  final bool isDark;
  final Color fg;
  final Color borderColor;
  final bool compact;
  final VoidCallback onTap;

  const _ChoicePill({
    required this.label,
    required this.selected,
    required this.isDark,
    required this.fg,
    required this.borderColor,
    this.compact = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 6 : 10,
          vertical: compact ? 6 : 8,
        ),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? (isDark ? _kBookAccentSoftDark : _kBookAccentSoftLight)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? _kBookAccent : borderColor,
            width: selected ? 1.3 : 1.0,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: compact ? 11.5 : 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? _kBookAccent : fg,
          ),
        ),
      ),
    );
  }
}
