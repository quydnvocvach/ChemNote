import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models/note_page.dart';
import '../../core/models/notebook.dart';
import '../../core/providers/app_state.dart';
import '../../core/services/app_updater_service.dart';
import '../canvas/note_editor_screen.dart';
import '../canvas/paper_templates.dart';
import 'book_edge_scrubber.dart';
import 'book_flip_sound_service.dart';
import 'book_models.dart';
import 'book_page_flip_view.dart';
import 'book_paginator.dart';
import 'book_reader_sheets.dart';
import 'book_tts_service.dart';

const Color _kReaderAccent = Color(0xFFA85D2E);
const Color _kReaderAccentSoft = Color(0x28A85D2E);

/// Trình đọc sách chuyên biệt, thuần đọc & mượt 144Hz cho Thế giới Sách ChemNote.
///
/// - Không có bút vẽ / highlight / lasso / canvas ghi chú gây nặng hoặc rối mắt.
/// - Sách EPUB / MOBI / TXT / MD dàn trang tức thì bằng [BookPaginator] (0ms chờ PDF),
///   giữ nguyên đúng câu đang đọc khi đổi cỡ chữ, giãn dòng, lề hoặc xoay màn hình.
/// - 4 bề mặt giấy đọc thật (Trắng, Kem, Giấy mịn, Kraft vàng nhạt) áp dụng trực tiếp
///   lên vùng trang sách cho cả Ebook và PDF/DOCX.
/// - Thanh trượt phải [BookEdgeScrubber] tự thu gọn gọn sát mép phải khi không chạm.
class BookReaderScreen extends StatefulWidget {
  final String bookId;
  final int? initialPageIndex;

  const BookReaderScreen({
    super.key,
    required this.bookId,
    this.initialPageIndex,
  });

  @override
  State<BookReaderScreen> createState() => _BookReaderScreenState();
}

class _BookReaderScreenState extends State<BookReaderScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _scrollController = ScrollController();

  late PageController _pageController;
  late final AppState _appStateRef;

  BookTextContent? _textContent;
  bool _isLoadingContent = true;
  bool _chromeVisible = true;
  bool _appliedInitialCharRestore = false;
  bool _hasReadingProgressDirty = false;
  bool _lastControllerTwoPageSpread = false;

  int _currentPageIndex = 0;
  int _currentCharOffset = 0;

  // Async time-sliced pagination cache for reflowable ebooks (EPUB/MOBI/TXT/MD).
  String? _paginationCacheKey;
  String? _inFlightPaginationKey;
  BookPaginationResult? _cachedPagination;
  int _paginationGeneration = 0;
  bool _isPaginating = false;
  Timer? _paginationDebounceTimer;
  int _lastPersistedBookTotalPages = 0;
  double _lastScrollItemExtent = 680.0;
  Timer? _viewportSaveTimer;

  @override
  void initState() {
    super.initState();
    _appStateRef = context.read<AppState>();
    final Notebook? initialBook = _appStateRef.getNotebookById(widget.bookId);
    final int initialPage = math.max(
      0,
      widget.initialPageIndex ?? initialBook?.lastPageIndex ?? 0,
    );
    _currentPageIndex = initialPage;
    if (widget.initialPageIndex == null &&
        initialBook?.lastScrollOffsetY != null &&
        initialBook!.lastScrollOffsetY! > 0) {
      _currentCharOffset = initialBook.lastScrollOffsetY!.round();
    }
    _pageController = PageController(initialPage: _currentPageIndex);
    unawaited(BookFlipSoundService.instance.preload());
    unawaited(_loadBookContent());
  }

  Future<void> _loadBookContent() async {
    try {
      final loaded = await _appStateRef.loadBookTextContent(widget.bookId);
      if (!mounted) return;
      setState(() {
        _textContent = loaded;
        _isLoadingContent = false;
        _paginationGeneration++;
        _paginationDebounceTimer?.cancel();
        _paginationCacheKey = null;
        _inFlightPaginationKey = null;
        _cachedPagination = null;
        _isPaginating = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoadingContent = false;
      });
    }
  }

  @override
  void dispose() {
    _paginationGeneration++;
    _paginationDebounceTimer?.cancel();
    _viewportSaveTimer?.cancel();
    if (_hasReadingProgressDirty) {
      _saveReadingProgress(flushImmediately: true);
    }
    unawaited(BookTtsService.instance.stop());
    _pageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  bool get _hasReflowableChapters =>
      _textContent != null && _textContent!.chapters.isNotEmpty;

  String? _dartFontFamily(BookFontFamily family) {
    switch (family) {
      case BookFontFamily.serif:
        return 'serif';
      case BookFontFamily.literary:
        return 'WatermarkCormorant';
      case BookFontFamily.sans:
        return null;
    }
  }

  TextStyle _buildBodyStyle(AppState appState, BookReadingTheme theme) {
    final double fontSize = appState.bookFontSize.clamp(13.0, 28.0).toDouble();
    final double lineHeight =
        appState.bookLineHeight.clamp(1.2, 2.2).toDouble();
    return TextStyle(
      fontFamily: _dartFontFamily(appState.bookFontFamily),
      fontSize: fontSize,
      height: lineHeight,
      color: theme.textColor,
      letterSpacing: 0.1,
    );
  }

  TextStyle _buildHeadingStyle(AppState appState, BookReadingTheme theme) {
    final double fontSize = appState.bookFontSize.clamp(13.0, 28.0).toDouble();
    return TextStyle(
      fontFamily: _dartFontFamily(appState.bookFontFamily),
      fontSize: (fontSize * 1.32).clamp(18.0, 34.0).toDouble(),
      fontWeight: FontWeight.w700,
      height: 1.32,
      color: theme.textColor,
    );
  }

  // Exact vertical chrome reserved inside `_buildReflowablePage`:
  // top pad (56) + bottom pad (16) + running header (22) + header gap (8)
  // + footer gap (10) + footer (20) + bottom safety cushion (18) = 150px.
  static const double _kReflowPageTopPad = 56.0;
  static const double _kReflowPageBottomPad = 16.0;
  static const double _kReflowHeaderHeight = 22.0;
  static const double _kReflowHeaderGap = 8.0;
  static const double _kReflowFooterGap = 10.0;
  static const double _kReflowFooterHeight = 20.0;
  static const double _kReflowBottomSafetyCushion = 18.0;
  static const double _kReflowVerticalChrome = _kReflowPageTopPad +
      _kReflowPageBottomPad +
      _kReflowHeaderHeight +
      _kReflowHeaderGap +
      _kReflowFooterGap +
      _kReflowFooterHeight +
      _kReflowBottomSafetyCushion;

  int _controllerIndexForPage(
    int pageIdx, {
    required bool isTwoPageSpread,
  }) {
    final int safe = math.max(0, pageIdx);
    return isTwoPageSpread ? (safe ~/ 2) : safe;
  }

  double _computeSpreadHorizontalMargin(double hMargin, Size viewportSize) {
    final double bookTotalWidth = math.max(520.0, viewportSize.width - 28.0);
    final double halfPageWidth = (bookTotalWidth - 8.0) / 2.0;
    return math
        .min(hMargin * 0.65, halfPageWidth * 0.14)
        .clamp(16.0, 48.0)
        .toDouble();
  }

  void _syncPageControllerForSpread(bool isTwoPageSpread, int safePageIdx) {
    if (_lastControllerTwoPageSpread == isTwoPageSpread) return;
    _lastControllerTwoPageSpread = isTwoPageSpread;
    final int targetCtrlIdx = _controllerIndexForPage(
      safePageIdx,
      isTwoPageSpread: isTwoPageSpread,
    );
    if (!_pageController.hasClients) {
      _pageController.dispose();
      _pageController = PageController(initialPage: targetCtrlIdx);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_pageController.hasClients) {
        _pageController.jumpToPage(targetCtrlIdx);
      }
    });
  }

  void _ensureAsyncPaginationScheduled({
    required AppState appState,
    required BookReadingTheme theme,
    required Size viewportSize,
    required bool isFlipMode,
    required bool isTwoPageSpread,
  }) {
    final chapters = _textContent?.chapters ?? const <BookChapterData>[];
    if (chapters.isEmpty) return;

    final double hMargin =
        appState.bookHorizontalMargin.clamp(20.0, 96.0).toDouble();
    final double fontSize = appState.bookFontSize.clamp(13.0, 28.0).toDouble();
    final double lineHeight =
        appState.bookLineHeight.clamp(1.2, 2.2).toDouble();

    // Match BookPageFlipView(showBottomBar: false, isTwoPageSpread, fillViewport: true)
    // and ListView card dimensions pixel-for-pixel.
    final double contentWidth;
    final double contentHeight;
    final double effectiveMargin;

    if (isTwoPageSpread) {
      final double bookTotalWidth = math.max(520.0, viewportSize.width - 28.0);
      final double halfPageWidth = (bookTotalWidth - 8.0) / 2.0;
      effectiveMargin = _computeSpreadHorizontalMargin(hMargin, viewportSize);
      contentWidth = math.max(160.0, halfPageWidth - (effectiveMargin * 2.0));
      final double pageCardHeight =
          math.max(240.0, viewportSize.height - 28.0);
      contentHeight = math.max(160.0, pageCardHeight - _kReflowVerticalChrome);
    } else {
      effectiveMargin = hMargin;
      final bool isPortrait = viewportSize.height >= viewportSize.width;
      final double frameHorizontalInset = isFlipMode
          ? ((isPortrait ? 16.0 : 32.0) + 16.0)
          : 20.0;
      // showBottomBar == false: full vertical height is available for book pages!
      final double frameVerticalInset = isFlipMode
          ? (isPortrait ? 12.0 : 20.0)
          : 20.0;
      final double pageCardHeight = isFlipMode
          ? math.max(240.0, viewportSize.height - frameVerticalInset)
          : math.max(480.0, viewportSize.height - frameVerticalInset);

      contentWidth = math.max(
        140.0,
        viewportSize.width - frameHorizontalInset - (effectiveMargin * 2.0),
      );
      contentHeight = math.max(
        160.0,
        pageCardHeight - _kReflowVerticalChrome,
      );
    }

    final String chaptersSig =
        '${chapters.length}_${chapters.first.plainText.length}_${chapters.last.plainText.length}_${chapters.first.title.hashCode}';
    final String cacheKey = [
      contentWidth.round(),
      contentHeight.round(),
      appState.bookFontFamily.storageValue,
      fontSize.toStringAsFixed(1),
      lineHeight.toStringAsFixed(2),
      effectiveMargin.round(),
      isFlipMode ? 'f' : 's',
      isTwoPageSpread ? '2p' : '1p',
      chaptersSig,
    ].join('|');

    if (_paginationCacheKey == cacheKey || _inFlightPaginationKey == cacheKey) {
      return;
    }

    // Cancel any previous in-flight pagination immediately.
    final int gen = ++_paginationGeneration;
    _paginationDebounceTimer?.cancel();
    _paginationDebounceTimer = null;
    _inFlightPaginationKey = cacheKey;

    final bool hadPreviousPagination = _cachedPagination != null;
    int anchorChar = _currentCharOffset;
    if (_cachedPagination != null && _cachedPagination!.pages.isNotEmpty) {
      final int prevIdx = _currentPageIndex
          .clamp(0, _cachedPagination!.pages.length - 1)
          .toInt();
      anchorChar = _cachedPagination!.pages[prevIdx].globalCharStart;
    }

    final TextStyle bodyStyle = _buildBodyStyle(appState, theme);
    final TextStyle headingStyle = _buildHeadingStyle(appState, theme);
    final Size contentSize = Size(contentWidth, contentHeight);

    void launch() {
      if (!mounted || gen != _paginationGeneration) return;
      _runAsyncPagination(
        generation: gen,
        cacheKey: cacheKey,
        chapters: chapters,
        contentSize: contentSize,
        bodyStyle: bodyStyle,
        headingStyle: headingStyle,
        anchorChar: anchorChar,
        hadPreviousPagination: hadPreviousPagination,
      );
    }

    if (!hadPreviousPagination) {
      // First open: start immediately on the next frame (0ms debounce).
      WidgetsBinding.instance.addPostFrameCallback((_) => launch());
    } else {
      // Live typography/layout reflow: debounce 130ms so sliders stay 144Hz smooth.
      _paginationDebounceTimer = Timer(
        const Duration(milliseconds: 130),
        launch,
      );
    }
  }

  void _runAsyncPagination({
    required int generation,
    required String cacheKey,
    required List<BookChapterData> chapters,
    required Size contentSize,
    required TextStyle bodyStyle,
    required TextStyle headingStyle,
    required int anchorChar,
    required bool hadPreviousPagination,
  }) {
    _isPaginating = true;
    bool syncedAnchorOnce = false;

    unawaited(
      BookPaginator.paginateAsync(
        chapters: chapters,
        contentAreaSize: contentSize,
        bodyStyle: bodyStyle,
        headingStyle: headingStyle,
        targetCharOffset: anchorChar,
        frameBudgetMs: 6,
        isCancelled: () => !mounted || generation != _paginationGeneration,
        onProgress: (BookPaginationResult partial, bool isComplete) {
          if (!mounted || generation != _paginationGeneration) return;

          final bool reachedAnchor = isComplete ||
              anchorChar <= 0 ||
              (partial.pages.isNotEmpty &&
                  partial.pages.last.globalCharEnd >= anchorChar);

          int nextPageIdx = _currentPageIndex;
          bool shouldJumpPage = false;

          if (!syncedAnchorOnce && reachedAnchor && partial.pages.isNotEmpty) {
            syncedAnchorOnce = true;
            if (hadPreviousPagination) {
              nextPageIdx = partial.pageIndexForCharOffset(anchorChar);
              shouldJumpPage = true;
            } else if (!_appliedInitialCharRestore &&
                widget.initialPageIndex == null &&
                anchorChar > 0) {
              _appliedInitialCharRestore = true;
              nextPageIdx = partial.pageIndexForCharOffset(anchorChar);
              shouldJumpPage = true;
            } else {
              _appliedInitialCharRestore = true;
              nextPageIdx = _currentPageIndex
                  .clamp(0, math.max(0, partial.pages.length - 1))
                  .toInt();
              shouldJumpPage = nextPageIdx > 0;
            }
          } else if (partial.pages.isNotEmpty) {
            nextPageIdx = _currentPageIndex
                .clamp(0, math.max(0, partial.pages.length - 1))
                .toInt();
          }

          setState(() {
            _cachedPagination = partial;
            if (isComplete) {
              _paginationCacheKey = cacheKey;
              _inFlightPaginationKey = null;
              _isPaginating = false;
            }
            _currentPageIndex = nextPageIdx;
            if (partial.pages.isNotEmpty &&
                nextPageIdx >= 0 &&
                nextPageIdx < partial.pages.length) {
              _currentCharOffset = partial.pages[nextPageIdx].globalCharStart;
            }
          });

          if (shouldJumpPage) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || generation != _paginationGeneration) return;
              if (_pageController.hasClients) {
                _pageController.jumpToPage(
                  _controllerIndexForPage(
                    nextPageIdx,
                    isTwoPageSpread: _lastControllerTwoPageSpread,
                  ),
                );
              }
            });
          }

          if (isComplete && partial.pages.isNotEmpty) {
            final int finalTotal = partial.pages.length;
            if (_lastPersistedBookTotalPages != finalTotal) {
              _lastPersistedBookTotalPages = finalTotal;
              final Notebook? liveNb =
                  _appStateRef.getNotebookById(widget.bookId);
              if (liveNb != null && liveNb.bookTotalPages != finalTotal) {
                unawaited(
                  _appStateRef.saveNotebookViewportState(
                    liveNb.id,
                    lastPageIndex: nextPageIdx
                        .clamp(0, math.max(0, finalTotal - 1))
                        .toInt(),
                    lastScrollOffsetY: _currentCharOffset.toDouble(),
                    bookTotalPages: finalTotal,
                    flushImmediately: true,
                  ),
                );
              }
            }
          }
        },
      ),
    );
  }

  void _scheduleSaveReadingProgress() {
    _hasReadingProgressDirty = true;
    _viewportSaveTimer?.cancel();
    _viewportSaveTimer = Timer(
      const Duration(milliseconds: 450),
      () => _saveReadingProgress(flushImmediately: false),
    );
  }

  void _saveReadingProgress({required bool flushImmediately}) {
    _hasReadingProgressDirty = false;
    final Notebook? nb = _appStateRef.getNotebookById(widget.bookId);
    if (nb == null) return;
    final int? resolvedBookTotalPages = _hasReflowableChapters
        ? (_cachedPagination?.pages.length ?? nb.bookTotalPages)
        : null;
    final int effectiveTotal = math.max(
      nb.pages.length,
      resolvedBookTotalPages ?? 0,
    );
    final int safeNotebookPageIdx = effectiveTotal <= 0
        ? 0
        : _currentPageIndex.clamp(0, effectiveTotal - 1).toInt();
    final double? savedCharOffset =
        _hasReflowableChapters ? _currentCharOffset.toDouble() : null;
    unawaited(
      _appStateRef.saveNotebookViewportState(
        nb.id,
        lastPageIndex: safeNotebookPageIdx,
        lastScrollOffsetY: savedCharOffset,
        bookTotalPages: resolvedBookTotalPages,
        flushImmediately: flushImmediately,
      ),
    );
  }

  void _onPageIndexChanged(
    int newIndex, {
    BookPaginationResult? pagination,
    int? totalPages,
  }) {
    final int maxIdx = math.max(0, (totalPages ?? 1) - 1);
    final int clamped = newIndex.clamp(0, maxIdx).toInt();
    if (clamped == _currentPageIndex) return;
    setState(() {
      _currentPageIndex = clamped;
      if (pagination != null &&
          clamped >= 0 &&
          clamped < pagination.pages.length) {
        _currentCharOffset = pagination.pages[clamped].globalCharStart;
      }
    });
    _scheduleSaveReadingProgress();
  }

  void _jumpToPage(
    int targetIndex, {
    required int totalPages,
    required BookViewMode viewMode,
    BookPaginationResult? pagination,
    bool playSound = false,
  }) {
    final int maxIdx = math.max(0, totalPages - 1);
    final int clamped = targetIndex.clamp(0, maxIdx).toInt();
    final bool forward = clamped >= _currentPageIndex;
    setState(() {
      _currentPageIndex = clamped;
      if (pagination != null &&
          clamped >= 0 &&
          clamped < pagination.pages.length) {
        _currentCharOffset = pagination.pages[clamped].globalCharStart;
      }
    });
    if (viewMode == BookViewMode.flip) {
      if (_pageController.hasClients) {
        _pageController.jumpToPage(
          _controllerIndexForPage(
            clamped,
            isTwoPageSpread: _lastControllerTwoPageSpread,
          ),
        );
      }
    } else if (_scrollController.hasClients && _lastScrollItemExtent > 0) {
      final double maxScroll = _scrollController.position.maxScrollExtent;
      final double targetOffset =
          (clamped * _lastScrollItemExtent).clamp(0.0, maxScroll).toDouble();
      _scrollController.jumpTo(targetOffset);
    }
    if (playSound) {
      unawaited(
        BookFlipSoundService.instance.playFlip(
          enabled: _appStateRef.bookFlipSoundEnabled,
          volume: _appStateRef.bookFlipSoundVolume,
          forward: forward,
          intensity: 0.9,
          styleIndex: _appStateRef.bookFlipSoundStyle.nativeStyleIndex,
        ),
      );
    }
    _scheduleSaveReadingProgress();
  }

  void _switchBookViewMode(
    BookViewMode nextMode, {
    required int totalPages,
  }) {
    final appState = context.read<AppState>();
    if (appState.bookViewMode == nextMode) return;
    final int targetPage =
        _currentPageIndex.clamp(0, math.max(0, totalPages - 1)).toInt();
    appState.setBookViewMode(nextMode);
    if (nextMode == BookViewMode.flip) {
      final int targetCtrlIdx = _controllerIndexForPage(
        targetPage,
        isTwoPageSpread: _lastControllerTwoPageSpread,
      );
      if (!_pageController.hasClients) {
        _pageController.dispose();
        _pageController = PageController(initialPage: targetCtrlIdx);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_pageController.hasClients) {
          _pageController.jumpToPage(
            _controllerIndexForPage(
              targetPage,
              isTwoPageSpread: _lastControllerTwoPageSpread,
            ),
          );
        }
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_scrollController.hasClients && _lastScrollItemExtent > 0) {
          final double maxScroll = _scrollController.position.maxScrollExtent;
          final double targetOffset = (targetPage * _lastScrollItemExtent)
              .clamp(0.0, maxScroll)
              .toDouble();
          _scrollController.jumpTo(targetOffset);
        }
      });
    }
    _scheduleSaveReadingProgress();
  }

  bool _isCurrentPageBookmarked(Notebook book, int safePageIdx) {
    if (book.pages.isEmpty) return false;
    final int idx =
        safePageIdx.clamp(0, book.pages.length - 1).toInt();
    return book.pages[idx].isBookmarked;
  }

  void _toggleCurrentPageBookmark(Notebook book, int safePageIdx) {
    if (book.pages.isEmpty) return;
    final int idx = safePageIdx.clamp(0, book.pages.length - 1).toInt();
    context.read<AppState>().toggleBookmark(book.id, book.pages[idx].id);
  }

  String _currentPageReadableText(
    int safePageIdx,
    BookPaginationResult? pagination,
  ) {
    if (pagination != null &&
        safePageIdx >= 0 &&
        safePageIdx < pagination.pages.length) {
      return pagination.pages[safePageIdx].text;
    }
    final texts = _textContent?.pageTexts;
    if (texts != null && safePageIdx >= 0 && safePageIdx < texts.length) {
      return texts[safePageIdx];
    }
    return '';
  }

  Future<void> _openAppearanceSheet(AppState appState) async {
    await showBookAppearanceSheet(
      context: context,
      appState: appState,
      hasReflowableChapters: _hasReflowableChapters,
    );
  }

  Future<void> _openTocAndToolsSheet({
    required AppState appState,
    required Notebook book,
    required int safePageIdx,
    required int totalPages,
    required BookViewMode viewMode,
    BookPaginationResult? pagination,
    int initialTabIndex = 0,
  }) async {
    await showBookTocAndToolsSheet(
      context: context,
      appState: appState,
      book: book,
      currentPageIndex: safePageIdx,
      textContent: _textContent,
      overrideToc: pagination?.toc,
      overrideCurrentPageText:
          _currentPageReadableText(safePageIdx, pagination),
      overrideTotalPages: totalPages,
      initialTabIndex: initialTabIndex,
      onJumpToPage: (idx) => _jumpToPage(
        idx,
        totalPages: totalPages,
        viewMode: viewMode,
        pagination: pagination,
      ),
      onCreateNoteFromExcerpt: (excerpt, targetNotebookId) =>
          _handleCreateNoteFromExcerpt(
        book: book,
        pageNumber: safePageIdx + 1,
        excerpt: excerpt,
        targetNotebookId: targetNotebookId,
      ),
    );
  }

  Future<void> _handleCreateNoteFromExcerpt({
    required Notebook book,
    required int pageNumber,
    required String excerpt,
    String? targetNotebookId,
  }) async {
    final appState = context.read<AppState>();
    final created = await appState.createNoteFromBookExcerpt(
      bookTitle: book.title,
      pageNumber: pageNumber,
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

  Future<void> _handleCheckForUpdate() async {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        duration: Duration(seconds: 1),
        content: Text('Đang kiểm tra bản cập nhật ChemNote...'),
      ),
    );
    final info = await AppUpdaterService.checkForUpdate();
    if (!mounted) return;
    if (info.hasUpdate) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Có phiên bản mới v${info.latestVersion}'),
          content: Text(
            info.releaseNotes.isNotEmpty
                ? info.releaseNotes
                : 'Phiên bản mới đã sẵn sàng trên GitHub Releases.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Để sau'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                if (info.downloadUrl.isNotEmpty) {
                  unawaited(AppUpdaterService.openDownloadUrl(info.downloadUrl));
                }
              },
              child: const Text('Tải APK'),
            ),
          ],
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Bạn đang dùng phiên bản mới nhất (v${info.currentVersion})',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final Notebook? book = appState.getNotebookById(widget.bookId);

    if (book == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Thế giới Sách')),
        body: const Center(child: Text('Không tìm thấy cuốn sách này.')),
      );
    }

    final BookReadingTheme theme = appState.bookReadingTheme;
    final BookViewMode viewMode = appState.bookViewMode;
    final bool isReflowable = _hasReflowableChapters;
    final String formatBadge = isReflowable
        ? (_textContent!.sourceFormat.isEmpty
            ? 'EBOOK'
            : _textContent!.sourceFormat.toUpperCase())
        : 'PDF';

    final BookPaginationResult? pagination =
        isReflowable ? _cachedPagination : null;
    final int totalPages = isReflowable
        ? math.max(
            1,
            pagination?.pages.length ?? book.bookTotalPages ?? book.pages.length,
          )
        : math.max(1, book.pages.length);
    final int safePageIdx = _currentPageIndex.clamp(0, totalPages - 1).toInt();
    final bool isBookmarked = _isCurrentPageBookmarked(book, safePageIdx);
    final bool showOpeningLoader =
        _isLoadingContent || (isReflowable && pagination == null);

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: theme.backdropColor,
      endDrawer: _BookSettingsDrawer(
        book: book,
        appState: appState,
        currentPageIndex: safePageIdx,
        totalPages: totalPages,
        isPaginating: _isPaginating,
        formatBadge: formatBadge,
        isReflowable: isReflowable,
        isCurrentPageBookmarked: isBookmarked,
        onSwitchViewMode: (mode) =>
            _switchBookViewMode(mode, totalPages: totalPages),
        onToggleBookmark: () => _toggleCurrentPageBookmark(book, safePageIdx),
        onOpenTocAndTts: () => unawaited(
          _openTocAndToolsSheet(
            appState: appState,
            book: book,
            safePageIdx: safePageIdx,
            totalPages: totalPages,
            viewMode: viewMode,
            pagination: pagination,
            initialTabIndex: 0,
          ),
        ),
        onOpenExcerptToNote: () => unawaited(
          _openTocAndToolsSheet(
            appState: appState,
            book: book,
            safePageIdx: safePageIdx,
            totalPages: totalPages,
            viewMode: viewMode,
            pagination: pagination,
            initialTabIndex: 1,
          ),
        ),
        onCheckForUpdate: () => unawaited(_handleCheckForUpdate()),
      ),
      body: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (ctx, safeConstraints) {
            // Invariant full SafeArea viewport: toggling _chromeVisible NEVER changes
            // viewportSize and NEVER triggers re-pagination!
            final Size readerViewport = Size(
              math.max(240.0, safeConstraints.maxWidth),
              math.max(320.0, safeConstraints.maxHeight),
            );
            final bool isTwoPageSpread = viewMode == BookViewMode.flip &&
                safeConstraints.maxWidth > safeConstraints.maxHeight &&
                safeConstraints.maxWidth >= 720.0;
            final double? spreadHorizontalMargin = isTwoPageSpread
                ? _computeSpreadHorizontalMargin(
                    appState.bookHorizontalMargin.clamp(20.0, 96.0).toDouble(),
                    readerViewport,
                  )
                : null;

            _syncPageControllerForSpread(isTwoPageSpread, safePageIdx);

            if (isReflowable && !_isLoadingContent) {
              _ensureAsyncPaginationScheduled(
                appState: appState,
                theme: theme,
                viewportSize: readerViewport,
                isFlipMode: viewMode == BookViewMode.flip,
                isTwoPageSpread: isTwoPageSpread,
              );
            }

            return Stack(
              children: [
                if (showOpeningLoader)
                  Positioned.fill(
                    child: _BookPaperSurface(
                      theme: theme,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.4,
                                color: _kReaderAccent,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Đang mở sách...',
                              textScaler: TextScaler.noScaling,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: theme.textColor.withAlpha(180),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else if (viewMode == BookViewMode.flip)
                  Positioned.fill(
                    child: BookPageFlipView(
                      pageController: _pageController,
                      pageCount: totalPages,
                      currentPageIndex: safePageIdx,
                      canSwipeFlip: true,
                      allowTapEdgeFlip: true,
                      isDarkBackdrop: false,
                      fillViewport: isReflowable,
                      isTwoPageSpread: isTwoPageSpread,
                      showBottomBar: false,
                      paperSurfaceColor: theme.paperColor,
                      customBackdropColor: theme.backdropColor,
                      onCenterTap: () =>
                          setState(() => _chromeVisible = !_chromeVisible),
                      onPageChanged: (i) => _onPageIndexChanged(
                        i,
                        pagination: pagination,
                        totalPages: totalPages,
                      ),
                      onFlipSoundTrigger: (forward, intensity) {
                        unawaited(
                          BookFlipSoundService.instance.playFlip(
                            enabled: appState.bookFlipSoundEnabled,
                            volume: appState.bookFlipSoundVolume,
                            forward: forward,
                            intensity: intensity,
                            styleIndex:
                                appState.bookFlipSoundStyle.nativeStyleIndex,
                          ),
                        );
                      },
                      pageBuilder: (ctx, i) => _buildPageContent(
                        appState: appState,
                        book: book,
                        theme: theme,
                        pageIndex: i,
                        totalPages: totalPages,
                        isReflowable: isReflowable,
                        pagination: pagination,
                        viewportSize: readerViewport,
                        isTwoPageSpread: isTwoPageSpread,
                        overrideHorizontalMargin: spreadHorizontalMargin,
                      ),
                      pageSizeForIndex: (i) {
                        if (isReflowable) {
                          return Size(
                            math.max(240.0, readerViewport.width - 16.0),
                            math.max(320.0, readerViewport.height - 16.0),
                          );
                        }
                        final int safeI = i
                            .clamp(0, math.max(0, book.pages.length - 1))
                            .toInt();
                        final NotePage p = book.pages[safeI];
                        return PaperMetrics.pageSize(
                          isLandscape: p.isLandscape,
                          isInfiniteWhiteboard: p.isInfiniteWhiteboard,
                        );
                      },
                    ),
                  )
                else
                  Positioned.fill(
                    child: _buildScrollModeList(
                      appState: appState,
                      book: book,
                      theme: theme,
                      totalPages: totalPages,
                      isReflowable: isReflowable,
                      pagination: pagination,
                      viewportSize: readerViewport,
                    ),
                  ),

                // Auto-collapsing right-edge page scrubber (never obscures portrait text when idle!)
                if (!showOpeningLoader && totalPages > 1)
                  Positioned(
                    right: 0,
                    top: 50,
                    bottom: 0,
                    child: BookEdgeScrubber(
                      currentPageIndex: safePageIdx,
                      totalPages: totalPages,
                      accentColor: _kReaderAccent,
                      isDark: false,
                      onScrubToPage: (idx) => _jumpToPage(
                        idx,
                        totalPages: totalPages,
                        viewMode: viewMode,
                        pagination: pagination,
                      ),
                      onTapPill: () => unawaited(
                        _openTocAndToolsSheet(
                          appState: appState,
                          book: book,
                          safePageIdx: safePageIdx,
                          totalPages: totalPages,
                          viewMode: viewMode,
                          pagination: pagination,
                        ),
                      ),
                    ),
                  ),

                // Floating Top Bar Overlay — never alters reader viewport dimensions!
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    ignoring: !_chromeVisible,
                    child: AnimatedSlide(
                      offset:
                          _chromeVisible ? Offset.zero : const Offset(0, -1),
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      child: AnimatedOpacity(
                        opacity: _chromeVisible ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 160),
                        child: _BookTopBar(
                          bookTitle: book.title,
                          theme: theme,
                          viewMode: viewMode,
                          isBookmarked: isBookmarked,
                          onBack: () {
                            _saveReadingProgress(flushImmediately: true);
                            Navigator.of(context).maybePop();
                          },
                          onToggleViewMode: () => _switchBookViewMode(
                            viewMode == BookViewMode.flip
                                ? BookViewMode.scroll
                                : BookViewMode.flip,
                            totalPages: totalPages,
                          ),
                          onOpenAppearance: () =>
                              unawaited(_openAppearanceSheet(appState)),
                          onOpenTocTools: () => unawaited(
                            _openTocAndToolsSheet(
                              appState: appState,
                              book: book,
                              safePageIdx: safePageIdx,
                              totalPages: totalPages,
                              viewMode: viewMode,
                              pagination: pagination,
                            ),
                          ),
                          onToggleBookmark: () =>
                              _toggleCurrentPageBookmark(book, safePageIdx),
                          onOpenSettings: () =>
                              _scaffoldKey.currentState?.openEndDrawer(),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildScrollModeList({
    required AppState appState,
    required Notebook book,
    required BookReadingTheme theme,
    required int totalPages,
    required bool isReflowable,
    required BookPaginationResult? pagination,
    required Size viewportSize,
  }) {
    final double pageHeight = isReflowable
        ? math.max(480.0, viewportSize.height - 20.0)
        : math.max(460.0, (viewportSize.width - 20.0) * 1.414);
    _lastScrollItemExtent = pageHeight + 14.0;

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollUpdateNotification &&
            _lastScrollItemExtent > 0) {
          final int visibleIdx =
              (notification.metrics.pixels / _lastScrollItemExtent)
                  .round()
                  .clamp(0, math.max(0, totalPages - 1))
                  .toInt();
          if (visibleIdx != _currentPageIndex) {
            _onPageIndexChanged(
              visibleIdx,
              pagination: pagination,
              totalPages: totalPages,
            );
          }
        }
        return false;
      },
      child: ListView.builder(
        controller: _scrollController,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 28),
        itemCount: totalPages,
        itemBuilder: (ctx, i) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: SizedBox(
              height: pageHeight,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withAlpha(24),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: _buildPageContent(
                    appState: appState,
                    book: book,
                    theme: theme,
                    pageIndex: i,
                    totalPages: totalPages,
                    isReflowable: isReflowable,
                    pagination: pagination,
                    viewportSize: viewportSize,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPageContent({
    required AppState appState,
    required Notebook book,
    required BookReadingTheme theme,
    required int pageIndex,
    required int totalPages,
    required bool isReflowable,
    required BookPaginationResult? pagination,
    required Size viewportSize,
    bool isTwoPageSpread = false,
    double? overrideHorizontalMargin,
  }) {
    final Widget inner = isReflowable
        ? _buildReflowablePage(
            appState: appState,
            theme: theme,
            page: pagination!.pages[
                pageIndex.clamp(0, pagination.pages.length - 1).toInt()],
            totalPages: totalPages,
            isBookmarked: _isCurrentPageBookmarked(book, pageIndex),
            isTwoPageSpread: isTwoPageSpread,
            overrideHorizontalMargin: overrideHorizontalMargin,
          )
        : _buildPdfOrStaticPage(
            book: book,
            theme: theme,
            pageIndex: pageIndex,
            totalPages: totalPages,
            isTwoPageSpread: isTwoPageSpread,
          );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapUp: (details) {
        // Tap center 50% band toggles immersive chrome without fighting edge-tap flip.
        final double w = viewportSize.width;
        if (w <= 0) return;
        final double dx = details.globalPosition.dx;
        if (dx >= w * 0.25 && dx <= w * 0.75) {
          setState(() => _chromeVisible = !_chromeVisible);
        }
      },
      child: RepaintBoundary(child: inner),
    );
  }

  Widget _buildReflowablePage({
    required AppState appState,
    required BookReadingTheme theme,
    required BookPaginatedPage page,
    required int totalPages,
    required bool isBookmarked,
    bool isTwoPageSpread = false,
    double? overrideHorizontalMargin,
  }) {
    final double hMargin = overrideHorizontalMargin ??
        appState.bookHorizontalMargin.clamp(20.0, 96.0).toDouble();
    final TextStyle bodyStyle = _buildBodyStyle(appState, theme);
    final TextStyle headingStyle = _buildHeadingStyle(appState, theme);
    final Color subtleMeta = theme.textColor.withAlpha(140);
    final bool isSpreadRightPage = isTwoPageSpread && page.pageIndex.isOdd;
    final int percent = totalPages <= 1
        ? 100
        : (((page.pageIndex + 1) / totalPages) * 100)
            .round()
            .clamp(0, 100)
            .toInt();

    final String pageNumText =
        'Trang ${page.pageIndex + 1} / $totalPages${_isPaginating ? '+' : ''}';
    final TextStyle footerStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: subtleMeta,
    );

    return _BookPaperSurface(
      theme: theme,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          hMargin,
          _kReflowPageTopPad,
          hMargin,
          _kReflowPageBottomPad,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Subtle running chapter header
            SizedBox(
              height: _kReflowHeaderHeight,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      page.chapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: isSpreadRightPage
                          ? TextAlign.right
                          : TextAlign.left,
                      textScaler: TextScaler.noScaling,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: subtleMeta,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                  if (isBookmarked) ...[
                    const SizedBox(width: 6),
                    const Icon(
                      Icons.bookmark_rounded,
                      size: 15,
                      color: Color(0xFFD97706),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: _kReflowHeaderGap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (page.isChapterStart && page.chapterTitle.isNotEmpty) ...[
                    Text(
                      page.chapterTitle,
                      textScaler: TextScaler.noScaling,
                      style: headingStyle,
                    ),
                    const SizedBox(height: 16),
                  ],
                  Expanded(
                    child: Text(
                      page.text,
                      textScaler: TextScaler.noScaling,
                      style: bodyStyle,
                      softWrap: true,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: _kReflowFooterGap),
            // Subtle running page footer (outer corner in 2-page spread like a printed book!)
            SizedBox(
              height: _kReflowFooterHeight,
              child: Row(
                children: isSpreadRightPage
                    ? [
                        Text(
                          '$percent%',
                          textScaler: TextScaler.noScaling,
                          style: footerStyle,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            pageNumText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            textScaler: TextScaler.noScaling,
                            style: footerStyle,
                          ),
                        ),
                      ]
                    : [
                        Expanded(
                          child: Text(
                            pageNumText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textScaler: TextScaler.noScaling,
                            style: footerStyle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '$percent%',
                          textScaler: TextScaler.noScaling,
                          style: footerStyle,
                        ),
                      ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPdfOrStaticPage({
    required Notebook book,
    required BookReadingTheme theme,
    required int pageIndex,
    required int totalPages,
    bool isTwoPageSpread = false,
  }) {
    if (book.pages.isEmpty) {
      return _BookPaperSurface(
        theme: theme,
        child: Center(
          child: Text(
            'Sách chưa có trang nào.',
            style: TextStyle(color: theme.textColor),
          ),
        ),
      );
    }

    final int safeIdx = pageIndex.clamp(0, book.pages.length - 1).toInt();
    final NotePage page = book.pages[safeIdx];
    final String? pdfPath = page.pdfBackgroundPath;
    final bool hasPdfFile = pdfPath != null &&
        pdfPath.isNotEmpty &&
        File(pdfPath).existsSync();
    final bool isOuterRight = isTwoPageSpread && safeIdx.isOdd;

    return _BookPaperSurface(
      theme: theme,
      showBaseTexture: !hasPdfFile,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasPdfFile)
            Image.file(
              File(pdfPath),
              fit: BoxFit.contain,
              gaplessPlayback: true,
              color: theme == BookReadingTheme.white ? null : theme.paperColor,
              colorBlendMode:
                  theme == BookReadingTheme.white ? null : BlendMode.multiply,
              errorBuilder: (_, __, ___) => _missingPdfFallback(
                theme: theme,
                pageIndex: safeIdx,
                totalPages: totalPages,
              ),
            )
          else
            _staticTextFallback(
              theme: theme,
              page: page,
              pageIndex: safeIdx,
              totalPages: totalPages,
            ),
          if (hasPdfFile &&
              theme.paperTextureAsset != null &&
              theme.pdfTextureOverlayOpacity > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: Opacity(
                  opacity:
                      theme.pdfTextureOverlayOpacity.clamp(0.0, 1.0).toDouble(),
                  child: Image.asset(
                    theme.paperTextureAsset!,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          // Clean subtle outer-corner page number (replaces removed bottom bar)
          Positioned(
            bottom: 10,
            left: isOuterRight ? null : 14,
            right: isOuterRight ? 14 : null,
            child: IgnorePointer(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: theme.paperColor.withAlpha(205),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Trang ${safeIdx + 1} / $totalPages',
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: theme.textColor.withAlpha(155),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _missingPdfFallback({
    required BookReadingTheme theme,
    required int pageIndex,
    required int totalPages,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.menu_book_outlined,
              size: 42,
              color: theme.textColor.withAlpha(110),
            ),
            const SizedBox(height: 10),
            Text(
              'Trang ${pageIndex + 1} / $totalPages',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: theme.textColor,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _staticTextFallback({
    required BookReadingTheme theme,
    required NotePage page,
    required int pageIndex,
    required int totalPages,
  }) {
    final String joinedText = page.textElements
        .map((e) => e.text.trim())
        .where((s) => s.isNotEmpty)
        .join('\n\n');
    if (joinedText.isEmpty) {
      return _missingPdfFallback(
        theme: theme,
        pageIndex: pageIndex,
        totalPages: totalPages,
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
      child: SingleChildScrollView(
        child: Text(
          joinedText,
          style: TextStyle(
            fontSize: 17,
            height: 1.6,
            color: theme.textColor,
          ),
        ),
      ),
    );
  }
}

/// Bề mặt giấy đọc sách với màu nền & chất liệu giấy thật (`paper_matte.jpg` / `paper_kraft.jpg`).
class _BookPaperSurface extends StatelessWidget {
  final BookReadingTheme theme;
  final Widget child;
  final bool showBaseTexture;

  const _BookPaperSurface({
    required this.theme,
    required this.child,
    this.showBaseTexture = true,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: theme.paperColor),
        if (showBaseTexture && theme.paperTextureAsset != null)
          Positioned.fill(
            child: IgnorePointer(
              child: Image.asset(
                theme.paperTextureAsset!,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          ),
        child,
      ],
    );
  }
}

/// Thanh tiêu đề tối giản của trình đọc sách (KHÔNG có thanh công cụ viết/vẽ).
class _BookTopBar extends StatelessWidget {
  final String bookTitle;
  final BookReadingTheme theme;
  final BookViewMode viewMode;
  final bool isBookmarked;
  final VoidCallback onBack;
  final VoidCallback onToggleViewMode;
  final VoidCallback onOpenAppearance;
  final VoidCallback onOpenTocTools;
  final VoidCallback onToggleBookmark;
  final VoidCallback onOpenSettings;

  const _BookTopBar({
    required this.bookTitle,
    required this.theme,
    required this.viewMode,
    required this.isBookmarked,
    required this.onBack,
    required this.onToggleViewMode,
    required this.onOpenAppearance,
    required this.onOpenTocTools,
    required this.onToggleBookmark,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    final Color bg = Color.lerp(theme.backdropColor, theme.paperColor, 0.45)!;
    final Color fg = theme.textColor;
    final Color border = fg.withAlpha(24);

    return Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: bg,
        border: Border(bottom: BorderSide(color: border)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Quay lại Thế giới Sách',
            onPressed: onBack,
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.arrow_back_ios_new_rounded, size: 19, color: fg),
          ),
          Expanded(
            child: Text(
              bookTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
          ),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: (MediaQuery.sizeOf(context).width * 0.65)
                  .clamp(210.0, 440.0)
                  .toDouble(),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message: viewMode == BookViewMode.flip
                        ? 'Đang ở chế độ Lật trang (Nhấn chuyển Lướt trang)'
                        : 'Đang ở chế độ Lướt trang (Nhấn chuyển Lật trang)',
                    child: InkWell(
                      onTap: onToggleViewMode,
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 9),
                        decoration: BoxDecoration(
                          color: _kReaderAccentSoft,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _kReaderAccent.withAlpha(130),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              viewMode == BookViewMode.flip
                                  ? Icons.auto_stories_outlined
                                  : Icons.view_day_outlined,
                              size: 15,
                              color: _kReaderAccent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              viewMode.labelVi,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: _kReaderAccent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Giao diện đọc (4 nền giấy · Cỡ chữ · Lề)',
                    onPressed: onOpenAppearance,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.text_fields_rounded, size: 20, color: fg),
                  ),
                  IconButton(
                    tooltip: 'Mục lục · Nghe đọc TTS · Trích ghi chú',
                    onPressed: onOpenTocTools,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.menu_book_rounded, size: 20, color: fg),
                  ),
                  IconButton(
                    tooltip: isBookmarked
                        ? 'Bỏ đánh dấu trang này'
                        : 'Đánh dấu trang này',
                    onPressed: onToggleBookmark,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      isBookmarked
                          ? Icons.bookmark_rounded
                          : Icons.bookmark_border_rounded,
                      size: 20,
                      color: isBookmarked ? const Color(0xFFD97706) : fg,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cài đặt đọc sách',
                    onPressed: onOpenSettings,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.more_vert_rounded, size: 21, color: fg),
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

/// Ngăn kéo Cài đặt 3 chấm dành riêng cho trình đọc sách.
class _BookSettingsDrawer extends StatelessWidget {
  final Notebook book;
  final AppState appState;
  final int currentPageIndex;
  final int totalPages;
  final bool isPaginating;
  final String formatBadge;
  final bool isReflowable;
  final bool isCurrentPageBookmarked;
  final ValueChanged<BookViewMode> onSwitchViewMode;
  final VoidCallback onToggleBookmark;
  final VoidCallback onOpenTocAndTts;
  final VoidCallback onOpenExcerptToNote;
  final VoidCallback onCheckForUpdate;

  const _BookSettingsDrawer({
    required this.book,
    required this.appState,
    required this.currentPageIndex,
    required this.totalPages,
    this.isPaginating = false,
    required this.formatBadge,
    required this.isReflowable,
    required this.isCurrentPageBookmarked,
    required this.onSwitchViewMode,
    required this.onToggleBookmark,
    required this.onOpenTocAndTts,
    required this.onOpenExcerptToNote,
    required this.onCheckForUpdate,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color drawerBg =
        isDark ? const Color(0xFF1A1715) : const Color(0xFFFBF8F2);
    final Color fg =
        isDark ? const Color(0xFFF2EAE0) : const Color(0xFF241D17);
    final Color muted =
        isDark ? const Color(0xFFA3988C) : const Color(0xFF6B5F52);
    final Color pillBg =
        isDark ? const Color(0xFF26221F) : const Color(0xFFEFE8DC);
    final Color borderColor =
        isDark ? Colors.white.withAlpha(24) : const Color(0xFFD8CEBD);

    final BookReadingTheme activeTheme = appState.bookReadingTheme;
    final BookFontFamily activeFont = appState.bookFontFamily;
    final double flipVolume =
        appState.bookFlipSoundVolume.clamp(0.0, 1.0).toDouble();
    final double fontSize = appState.bookFontSize.clamp(13.0, 28.0).toDouble();
    final double lineHeight =
        appState.bookLineHeight.clamp(1.2, 2.2).toDouble();
    final double horizontalMargin =
        appState.bookHorizontalMargin.clamp(20.0, 96.0).toDouble();

    return Drawer(
      width: 320,
      backgroundColor: drawerBg,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Trang ${currentPageIndex + 1} / $totalPages${isPaginating ? '+' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _kReaderAccentSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    formatBadge,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: _kReaderAccent,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // 1. Chế độ xem sách
            _sectionHeader('Chế độ xem sách'),
            Row(
              children: [
                for (final mode in BookViewMode.values) ...[
                  Expanded(
                    child: InkWell(
                      onTap: () => onSwitchViewMode(mode),
                      borderRadius: BorderRadius.circular(11),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: appState.bookViewMode == mode
                              ? _kReaderAccentSoft
                              : pillBg,
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(
                            color: appState.bookViewMode == mode
                                ? _kReaderAccent
                                : Colors.transparent,
                            width: 1.2,
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              mode == BookViewMode.flip
                                  ? Icons.auto_stories_outlined
                                  : Icons.view_day_outlined,
                              size: 16,
                              color: appState.bookViewMode == mode
                                  ? _kReaderAccent
                                  : fg,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                mode.labelVi,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: appState.bookViewMode == mode
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: appState.bookViewMode == mode
                                      ? _kReaderAccent
                                      : fg,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (mode == BookViewMode.flip) const SizedBox(width: 8),
                ],
              ],
            ),
            const Divider(height: 22),

            // 2. Âm thanh lật giấy + Thanh trượt âm lượng 0%–100%
            _sectionHeader('Âm thanh lật giấy'),
            SwitchListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 2),
              secondary: Icon(
                appState.bookFlipSoundEnabled
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                size: 20,
                color: appState.bookFlipSoundEnabled ? _kReaderAccent : muted,
              ),
              title: Text(
                'Âm thanh lật sách chân thật',
                style: TextStyle(fontSize: 13.5, color: fg),
              ),
              subtitle: Text(
                'Phát tiếng lật giấy thật khi chuyển trang',
                style: TextStyle(fontSize: 11.5, color: muted),
              ),
              value: appState.bookFlipSoundEnabled,
              onChanged: (enabled) {
                appState.setBookFlipSoundEnabled(enabled);
                if (enabled) {
                  unawaited(
                    BookFlipSoundService.instance.playFlip(
                      enabled: true,
                      volume: appState.bookFlipSoundVolume,
                      forward: true,
                      intensity: 0.95,
                      styleIndex:
                          appState.bookFlipSoundStyle.nativeStyleIndex,
                    ),
                  );
                }
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Âm lượng lật giấy',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: fg,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${(flipVolume * 100).round()}%',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: _kReaderAccent,
                        ),
                      ),
                    ],
                  ),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: _kReaderAccent,
                      thumbColor: _kReaderAccent,
                      overlayColor: _kReaderAccent.withAlpha(36),
                      trackHeight: 3.0,
                    ),
                    child: Slider(
                      value: flipVolume,
                      min: 0.0,
                      max: 1.0,
                      divisions: 20,
                      onChanged: appState.bookFlipSoundEnabled
                          ? appState.setBookFlipSoundVolume
                          : null,
                      onChangeEnd: appState.bookFlipSoundEnabled
                          ? (v) {
                              unawaited(
                                BookFlipSoundService.instance.playFlip(
                                  enabled: true,
                                  volume: v,
                                  forward: true,
                                  intensity: 0.95,
                                  styleIndex: appState
                                      .bookFlipSoundStyle.nativeStyleIndex,
                                ),
                              );
                            }
                          : null,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Kiểu âm thanh lật giấy',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: fg,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          appState.bookFlipSoundStyle.labelVi,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: _kReaderAccent,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final style in BookFlipSoundStyle.values)
                        Tooltip(
                          message: style.labelVi,
                          child: InkWell(
                            onTap: () {
                              appState.setBookFlipSoundStyle(style);
                              if (!appState.bookFlipSoundEnabled) {
                                appState.setBookFlipSoundEnabled(true);
                              }
                              unawaited(
                                BookFlipSoundService.instance.playFlip(
                                  enabled: true,
                                  volume: appState.bookFlipSoundVolume,
                                  forward: true,
                                  intensity: 0.95,
                                  styleIndex: style.nativeStyleIndex,
                                ),
                              );
                            },
                            borderRadius: BorderRadius.circular(10),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 130),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: appState.bookFlipSoundStyle == style
                                    ? _kReaderAccentSoft
                                    : pillBg,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: appState.bookFlipSoundStyle == style
                                      ? _kReaderAccent
                                      : borderColor,
                                  width: appState.bookFlipSoundStyle == style
                                      ? 1.2
                                      : 1.0,
                                ),
                              ),
                              child: Text(
                                style.shortLabelVi,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight:
                                      appState.bookFlipSoundStyle == style
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                  color: appState.bookFlipSoundStyle == style
                                      ? _kReaderAccent
                                      : fg,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 22),

            // 3. 4 Màu nền vùng giấy đọc thật
            _sectionHeader('Màu nền vùng giấy đọc'),
            Row(
              children: [
                for (int i = 0; i < BookReadingTheme.values.length; i++) ...[
                  Expanded(
                    child: _DrawerPaperThemeSwatch(
                      theme: BookReadingTheme.values[i],
                      selected: activeTheme == BookReadingTheme.values[i],
                      isDarkUi: isDark,
                      onTap: () => appState.setBookReadingTheme(
                        BookReadingTheme.values[i],
                      ),
                    ),
                  ),
                  if (i < BookReadingTheme.values.length - 1)
                    const SizedBox(width: 6),
                ],
              ],
            ),
            const Divider(height: 22),

            // 4. Tùy chỉnh dàn trang tức thì (Ebook)
            if (isReflowable) ...[
              _sectionHeader('Dàn trang tức thì'),
              Row(
                children: [
                  for (int i = 0; i < BookFontFamily.values.length; i++) ...[
                    Expanded(
                      child: InkWell(
                        onTap: () => appState.setBookFontFamily(
                          BookFontFamily.values[i],
                        ),
                        borderRadius: BorderRadius.circular(10),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 130),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: activeFont == BookFontFamily.values[i]
                                ? _kReaderAccentSoft
                                : pillBg,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: activeFont == BookFontFamily.values[i]
                                  ? _kReaderAccent
                                  : borderColor,
                            ),
                          ),
                          child: Text(
                            BookFontFamily.values[i].labelVi,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: activeFont == BookFontFamily.values[i]
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: activeFont == BookFontFamily.values[i]
                                  ? _kReaderAccent
                                  : fg,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (i < BookFontFamily.values.length - 1)
                      const SizedBox(width: 6),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              _drawerSlider(
                context: context,
                label: 'Cỡ chữ',
                badge: '${fontSize.round()} pt',
                value: fontSize,
                min: 13.0,
                max: 28.0,
                divisions: 15,
                fg: fg,
                onChanged: appState.setBookFontSize,
              ),
              _drawerSlider(
                context: context,
                label: 'Giãn dòng',
                badge: '${lineHeight.toStringAsFixed(2)}×',
                value: lineHeight,
                min: 1.2,
                max: 2.2,
                divisions: 20,
                fg: fg,
                onChanged: appState.setBookLineHeight,
              ),
              _drawerSlider(
                context: context,
                label: 'Lề ngang',
                badge: '${horizontalMargin.round()} px',
                value: horizontalMargin,
                min: 20.0,
                max: 96.0,
                divisions: 19,
                fg: fg,
                onChanged: appState.setBookHorizontalMargin,
              ),
              const Divider(height: 22),
            ],

            // 5. Thao tác đọc & ghi chú liên kết
            _sectionHeader('Tiện ích đọc sách'),
            _tile(
              icon: isCurrentPageBookmarked
                  ? Icons.bookmark_rounded
                  : Icons.bookmark_border_rounded,
              title: isCurrentPageBookmarked
                  ? 'Bỏ đánh dấu trang này'
                  : 'Đánh dấu trang này',
              color: isCurrentPageBookmarked ? const Color(0xFFD97706) : fg,
              onTap: () {
                Navigator.of(context).pop();
                onToggleBookmark();
              },
            ),
            _tile(
              icon: Icons.menu_book_rounded,
              title: 'Mục lục & Nghe đọc TTS',
              color: fg,
              onTap: () {
                Navigator.of(context).pop();
                onOpenTocAndTts();
              },
            ),
            _tile(
              icon: Icons.note_add_outlined,
              title: 'Tạo trang ghi chú từ trang này',
              color: _kReaderAccent,
              onTap: () {
                Navigator.of(context).pop();
                onOpenExcerptToNote();
              },
            ),
            SwitchListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 2),
              title: Text(
                'Luôn bật màn hình',
                style: TextStyle(fontSize: 13.5, color: fg),
              ),
              value: appState.keepScreenAwake,
              onChanged: (v) => appState.setKeepScreenAwake(v),
            ),
            const Divider(height: 20),
            _tile(
              icon: Icons.system_update_alt_rounded,
              title: 'Kiểm tra cập nhật APK (v$kAppVersion)',
              color: _kReaderAccent,
              onTap: () {
                Navigator.of(context).pop();
                onCheckForUpdate();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 7),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: _kReaderAccent,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _tile({
    required IconData icon,
    required String title,
    required Color color,
    required VoidCallback onTap,
  }) {
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 2),
      leading: Icon(icon, size: 20, color: color),
      title: Text(title, style: TextStyle(fontSize: 13.5, color: color)),
      onTap: onTap,
    );
  }

  Widget _drawerSlider({
    required BuildContext context,
    required String label,
    required String badge,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required Color fg,
    required ValueChanged<double> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                badge,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: _kReaderAccent,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: _kReaderAccent,
              thumbColor: _kReaderAccent,
              overlayColor: _kReaderAccent.withAlpha(36),
              trackHeight: 2.8,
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
      ),
    );
  }
}

class _DrawerPaperThemeSwatch extends StatelessWidget {
  final BookReadingTheme theme;
  final bool selected;
  final bool isDarkUi;
  final VoidCallback onTap;

  const _DrawerPaperThemeSwatch({
    required this.theme,
    required this.selected,
    required this.isDarkUi,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final border = selected
        ? _kReaderAccent
        : (isDarkUi ? Colors.white.withAlpha(36) : const Color(0xFFCFC4B2));
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Column(
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            height: 44,
            decoration: BoxDecoration(
              color: theme.paperColor,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: border,
                width: selected ? 2.0 : 1.0,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8.5),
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
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: theme.textColor,
                      ),
                    ),
                  ),
                  if (selected)
                    const Positioned(
                      right: 3,
                      top: 3,
                      child: Icon(
                        Icons.check_circle_rounded,
                        size: 13,
                        color: _kReaderAccent,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            theme.labelVi,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? _kReaderAccent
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
