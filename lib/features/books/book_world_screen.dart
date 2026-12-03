import 'dart:async' show unawaited;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../core/models/notebook.dart';
import '../../core/providers/app_state.dart';
import '../../core/services/hardware_service.dart';
import '../../core/theme/app_theme.dart';
import '../pdf/pdf_import_progress_overlay.dart';
import '../pdf/pdf_import_service.dart';
import 'book_cover_card.dart';
import 'book_flip_sound_service.dart';
import 'book_models.dart';
import 'book_reader_screen.dart';
import 'ebook_import_service.dart';

enum _BookSortMode {
  recent,
  title,
  progress,
}

extension _BookSortModeX on _BookSortMode {
  String get labelVi => switch (this) {
        _BookSortMode.recent => 'Mở gần đây',
        _BookSortMode.title => 'Tên A-Z',
        _BookSortMode.progress => 'Tiến độ',
      };
}

class _BookPalette {
  final Color bg;
  final Color surface;
  final Color surfaceAlt;
  final Color border;
  final Color ink;
  final Color muted;
  final Color accent;
  final Color gold;
  final Color heroHighlight;

  const _BookPalette({
    required this.bg,
    required this.surface,
    required this.surfaceAlt,
    required this.border,
    required this.ink,
    required this.muted,
    required this.accent,
    required this.gold,
    required this.heroHighlight,
  });

  static const _BookPalette light = _BookPalette(
    bg: Color(0xFFF6F0E4),
    surface: Color(0xFFFFFDF7),
    surfaceAlt: Color(0xFFEDE4D3),
    border: Color(0xFFE2D6C2),
    ink: Color(0xFF231A14),
    muted: Color(0xFF6D5B4E),
    accent: Color(0xFFA85D2E),
    gold: Color(0xFFC98A42),
    heroHighlight: Color(0xFFFDF8EE),
  );

  static const _BookPalette dark = _BookPalette(
    bg: Color(0xFF13100E),
    surface: Color(0xFF1E1915),
    surfaceAlt: Color(0xFF29221C),
    border: Color(0xFF332A22),
    ink: Color(0xFFF3ECE0),
    muted: Color(0xFFA59686),
    accent: Color(0xFFDDA15E),
    gold: Color(0xFFE7B87D),
    heroHighlight: Color(0xFF241D17),
  );

  static _BookPalette of(bool isDark) => isDark ? dark : light;
}

/// Thế giới Sách — không gian đọc sách & ghi chú tĩnh lặng, ấm áp,
/// tối ưu cho giao diện dọc (Huawei MatePad 11.5"S) và tách biệt hoàn toàn khỏi kệ Ghi chú.
class BookWorldScreen extends StatefulWidget {
  const BookWorldScreen({super.key});

  @override
  State<BookWorldScreen> createState() => _BookWorldScreenState();
}

class _BookWorldScreenState extends State<BookWorldScreen> {
  static const List<int> _bookCoverPalette = <int>[
    0xFF6B3F27, // Nâu da cổ điển
    0xFF2D4A3E, // Xanh rừng thông
    0xFF4A2C3B, // Rượu vang mận
    0xFF2C3E55, // Xanh mực đêm
    0xFF7A4E2D, // Hổ phách trầm
    0xFF3F3B36, // Than đá ấm
  ];

  BookShelfFilter _filter = BookShelfFilter.all;
  _BookSortMode _sortMode = _BookSortMode.recent;
  bool _isSearching = false;
  String _searchQuery = '';
  bool _isImporting = false;

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(BookFlipSoundService.instance.preload());
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() {
      _isSearching = !_isSearching;
      if (!_isSearching) {
        _searchQuery = '';
        _searchController.clear();
        _searchFocusNode.unfocus();
      }
    });
    if (_isSearching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
    }
  }

  List<Notebook> _filteredAndSortedBooks(List<Notebook> books) {
    final String query = _searchQuery.trim().toLowerCase();
    final List<Notebook> filtered = books.where((book) {
      if (query.isNotEmpty) {
        final String title = book.title.toLowerCase();
        final String author = (book.bookAuthor ?? '').toLowerCase();
        if (!title.contains(query) && !author.contains(query)) {
          return false;
        }
      }
      final BookProgressInfo info = BookProgressInfo.fromNotebook(book);
      return switch (_filter) {
        BookShelfFilter.all => true,
        BookShelfFilter.reading => info.isReading,
        BookShelfFilter.favorites => book.isFavorite,
        BookShelfFilter.finished => info.isFinished,
      };
    }).toList();

    switch (_sortMode) {
      case _BookSortMode.recent:
        filtered.sort(
          (a, b) => b.effectiveOpenedAt.compareTo(a.effectiveOpenedAt),
        );
      case _BookSortMode.title:
        filtered.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
      case _BookSortMode.progress:
        filtered.sort((a, b) {
          final double pa = BookProgressInfo.fromNotebook(a).progress;
          final double pb = BookProgressInfo.fromNotebook(b).progress;
          final int cmp = pb.compareTo(pa);
          if (cmp != 0) return cmp;
          return b.effectiveOpenedAt.compareTo(a.effectiveOpenedAt);
        });
    }
    return filtered;
  }

  int _countForFilter(List<Notebook> books, BookShelfFilter filter) {
    return switch (filter) {
      BookShelfFilter.all => books.length,
      BookShelfFilter.reading =>
        books.where((b) => BookProgressInfo.fromNotebook(b).isReading).length,
      BookShelfFilter.favorites => books.where((b) => b.isFavorite).length,
      BookShelfFilter.finished =>
        books.where((b) => BookProgressInfo.fromNotebook(b).isFinished).length,
    };
  }

  String _filterLabel(BookShelfFilter filter) {
    return switch (filter) {
      BookShelfFilter.all => 'Tất cả',
      BookShelfFilter.reading => 'Đang đọc',
      BookShelfFilter.favorites => 'Yêu thích',
      BookShelfFilter.finished => 'Hoàn thành',
    };
  }

  Future<void> _openBook(Notebook book) async {
    final AppState appState = context.read<AppState>();
    final PageRoute<void> route = AppTheme.buildEditorRoute<void>(
      (_) => BookReaderScreen(bookId: book.id),
    );
    Navigator.of(context).push(route);

    bool marked = false;
    void markOnce() {
      if (marked) return;
      marked = true;
      unawaited(appState.markNotebookOpened(book.id, deferredSave: true));
    }

    final Animation<double>? anim = route.animation;
    if (anim != null) {
      if (anim.status == AnimationStatus.completed) {
        WidgetsBinding.instance.addPostFrameCallback((_) => markOnce());
      } else {
        void listener(AnimationStatus status) {
          if (status == AnimationStatus.completed) {
            anim.removeStatusListener(listener);
            markOnce();
          }
        }

        anim.addStatusListener(listener);
      }
    }
    unawaited(route.completed.then((_) => markOnce()));
  }

  void _showWarmSnackBar(
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    if (!mounted) return;
    final bool isDark = context.read<AppState>().isDarkMode;
    final _BookPalette palette = _BookPalette.of(isDark);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: isDark ? const Color(0xFF2B221B) : const Color(0xFF2C2017),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: palette.gold.withValues(alpha: 0.35)),
          ),
          content: Text(
            message,
            style: const TextStyle(
              color: Color(0xFFF7EFE2),
              fontWeight: FontWeight.w500,
            ),
          ),
          action: (actionLabel != null && onAction != null)
              ? SnackBarAction(
                  label: actionLabel,
                  textColor: const Color(0xFFF0C682),
                  onPressed: onAction,
                )
              : null,
        ),
      );
  }

  Future<void> _showImportBookSheet() async {
    if (_isImporting) return;
    final bool isDark = context.read<AppState>().isDarkMode;
    final _BookPalette palette = _BookPalette.of(isDark);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Nhập sách vào kệ',
                style: TextStyle(
                  fontFamily: 'WatermarkCormorant',
                  fontStyle: FontStyle.italic,
                  fontWeight: FontWeight.w600,
                  fontSize: 25,
                  color: palette.ink,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Hỗ trợ PDF · EPUB · MOBI · TXT · MD · DOCX — đọc sách tĩnh lặng 144Hz, lật trang âm thanh thật & 4 nền giấy êm mắt.',
                style: TextStyle(
                  color: palette.muted,
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 16),
              _ImportOptionTile(
                palette: palette,
                icon: Icons.picture_as_pdf_rounded,
                badge: 'Khuyên dùng',
                title: 'Nhập sách PDF (Khuyên dùng)',
                subtitle:
                    'Giữ nguyên bìa trang đầu & bố cục sách, hỗ trợ đọc dọc và 4 nền giấy êm mắt.',
                emphasized: true,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_importBook(isPdf: true));
                },
              ),
              const SizedBox(height: 10),
              _ImportOptionTile(
                palette: palette,
                icon: Icons.auto_stories_rounded,
                badge: 'Mở tức thì',
                title: 'Nhập Ebook (EPUB, MOBI, TXT, MD)',
                subtitle:
                    'Mở tức thì (< 1 giây), tự động dàn trang theo 4 nền giấy, cỡ chữ, mục lục (TOC) & nghe đọc TTS.',
                emphasized: true,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_importEbook());
                },
              ),
              const SizedBox(height: 10),
              _ImportOptionTile(
                palette: palette,
                icon: Icons.description_outlined,
                title: 'Nhập tài liệu Word (.docx)',
                subtitle:
                    'Chuyển đổi tệp Word thành từng trang sách gọn gàng để đọc và đánh dấu.',
                emphasized: false,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_importBook(isPdf: false));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _importEbook() async {
    if (_isImporting) return;
    setState(() => _isImporting = true);
    final PdfImportBottomProgressOverlay progressBar =
        PdfImportBottomProgressOverlay();
    try {
      final AppState appState = context.read<AppState>();
      final EbookImportResult? res =
          await EbookImportService().pickAndImportEbook(
        theme: appState.bookReadingTheme,
        fontFamily: appState.bookFontFamily,
        fontSize: appState.bookFontSize,
        lineHeight: appState.bookLineHeight,
        horizontalMargin: appState.bookHorizontalMargin,
        onProgress: (current, total, stage) {
          if (!mounted) return;
          progressBar.show(context, title: 'Đang nhập Ebook');
          progressBar.update(current, total, stage);
        },
      );
      progressBar.hide();
      if (!mounted ||
          res == null ||
          (res.pages.isEmpty && res.content.chapters.isEmpty)) {
        return;
      }

      final int colorValue = _bookCoverPalette[
          appState.activeBooks.length % _bookCoverPalette.length];
      final bool hasPdfFirstPage = res.pages.isNotEmpty &&
          (res.pages.first.pdfBackgroundPath ?? '').isNotEmpty;
      final Notebook createdBook = await appState.createBook(
        title: res.suggestedTitle,
        author: res.suggestedAuthor,
        pages: res.pages,
        coverColorValue: colorValue,
        useFirstPageAsCover: hasPdfFirstPage,
      );
      await appState.saveBookTextContent(
        BookTextContent(
          bookId: createdBook.id,
          sourceFormat: res.content.sourceFormat,
          toc: res.content.toc,
          pageTexts: res.content.pageTexts,
          chapters: res.content.chapters,
        ),
      );
      if (!mounted) return;
      final int chapterCount = res.content.chapters.length;
      final String countLabel = chapterCount > 0
          ? '$chapterCount chương'
          : '${createdBook.pages.length} trang';
      _showWarmSnackBar('Đã nhập "${createdBook.title}" ($countLabel)');
      unawaited(_openBook(createdBook));
    } catch (e) {
      progressBar.hide();
      if (!mounted) return;
      _showWarmSnackBar('Không thể nhập Ebook: $e');
    } finally {
      progressBar.hide();
      if (mounted) {
        setState(() => _isImporting = false);
      }
    }
  }

  Future<void> _importBook({required bool isPdf}) async {
    if (_isImporting) return;
    setState(() => _isImporting = true);
    final PdfImportBottomProgressOverlay progressBar =
        PdfImportBottomProgressOverlay();
    try {
      final AppState appState = context.read<AppState>();
      final PdfImportResult? result = isPdf
          ? await PdfImportService().pickAndImportPdf(
              initialDirectory: appState.defaultImportDirectory,
              onProgress: (current, total, stage) {
                if (!mounted) return;
                progressBar.show(context, title: 'Đang nhập sách PDF');
                progressBar.update(current, total, stage);
              },
            )
          : await PdfImportService().pickAndImportDocx(
              initialDirectory: appState.defaultImportDirectory,
              onProgress: (current, total, stage) {
                if (!mounted) return;
                progressBar.show(context, title: 'Đang nhập tài liệu Word');
                progressBar.update(current, total, stage);
              },
            );
      progressBar.hide();
      if (!mounted || result == null || result.pages.isEmpty) return;

      final int colorValue = _bookCoverPalette[
          appState.activeBooks.length % _bookCoverPalette.length];
      final Notebook createdBook = await appState.createBook(
        title: result.suggestedTitle,
        pages: result.pages,
        coverColorValue: colorValue,
        useFirstPageAsCover: true,
      );
      if (!mounted) return;
      _showWarmSnackBar(
        'Đã thêm "${createdBook.title}" (${createdBook.pages.length} trang)',
        actionLabel: 'Đọc ngay',
        onAction: () {
          if (mounted) {
            unawaited(_openBook(createdBook));
          }
        },
      );
    } catch (e) {
      progressBar.hide();
      if (!mounted) return;
      _showWarmSnackBar(
        isPdf
            ? 'Không thể nhập sách PDF: $e'
            : 'Không thể nhập tài liệu Word: $e',
      );
    } finally {
      progressBar.hide();
      if (mounted) {
        setState(() => _isImporting = false);
      }
    }
  }

  Future<void> _showBookOptionsSheet(Notebook book) async {
    final AppState appState = context.read<AppState>();
    final _BookPalette palette = _BookPalette.of(appState.isDarkMode);
    final BookProgressInfo info = BookProgressInfo.fromNotebook(book);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
                child: Row(
                  children: [
                    SizedBox(
                      width: 48,
                      child: BookCoverCard(
                        book: book,
                        showProgressBar: false,
                        elevation: 0.6,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            book.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.ink,
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            (book.bookAuthor ?? '').trim().isNotEmpty
                                ? '${book.bookAuthor!.trim()} · ${info.totalPages} trang (${info.percent}%)'
                                : '${info.totalPages} trang · Đã đọc ${info.percent}%',
                            style: TextStyle(
                              color: palette.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: palette.border),
              const SizedBox(height: 4),
              _BookActionTile(
                icon: Icons.auto_stories_rounded,
                label: 'Đọc sách',
                color: palette.accent,
                inkColor: palette.ink,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_openBook(book));
                },
              ),
              _BookActionTile(
                icon: book.isFavorite
                    ? Icons.star_rounded
                    : Icons.star_border_rounded,
                label: book.isFavorite ? 'Bỏ yêu thích' : 'Yêu thích',
                color: palette.gold,
                inkColor: palette.ink,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(appState.toggleFavorite(book.id));
                },
              ),
              _BookActionTile(
                icon: Icons.edit_outlined,
                label: 'Đổi tên & tác giả',
                color: palette.ink,
                inkColor: palette.ink,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_showEditBookMetaDialog(book));
                },
              ),
              _BookActionTile(
                icon: Icons.image_outlined,
                label: 'Đổi ảnh bìa',
                color: palette.ink,
                inkColor: palette.ink,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_showChangeCoverSheet(book));
                },
              ),
              _BookActionTile(
                icon: Icons.restart_alt_rounded,
                label: 'Đặt lại tiến độ đọc',
                color: palette.muted,
                inkColor: palette.ink,
                onTap: () async {
                  Navigator.of(ctx).pop();
                  await appState.resetBookProgress(book.id);
                  if (!mounted) return;
                  _showWarmSnackBar('Đã đặt lại tiến độ đọc của "${book.title}".');
                },
              ),
              Divider(height: 12, color: palette.border),
              _BookActionTile(
                icon: Icons.delete_outline_rounded,
                label: 'Xóa sách',
                color: const Color(0xFFDC4C3E),
                inkColor: const Color(0xFFDC4C3E),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_confirmDeleteBook(book));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showEditBookMetaDialog(Notebook book) async {
    final AppState appState = context.read<AppState>();
    final _BookPalette palette = _BookPalette.of(appState.isDarkMode);

    final ({String title, String author, int coverColorValue})? result =
        await showDialog<({String title, String author, int coverColorValue})>(
      context: context,
      builder: (_) => _EditBookMetaDialog(
        initialTitle: book.title,
        initialAuthor: book.bookAuthor ?? '',
        initialCoverColorValue: book.coverColorValue,
        coverPalette: _bookCoverPalette,
        palette: palette,
      ),
    );

    if (result != null && mounted) {
      final String trimmedTitle = result.title.trim();
      final String trimmedAuthor = result.author.trim();
      await appState.updateBookMeta(
        book.id,
        title: trimmedTitle.isEmpty ? book.title : trimmedTitle,
        author: trimmedAuthor.isEmpty ? null : trimmedAuthor,
        clearAuthor: trimmedAuthor.isEmpty,
        coverColorValue: result.coverColorValue,
      );
    }
  }

  Future<void> _showChangeCoverSheet(Notebook book) async {
    final AppState appState = context.read<AppState>();
    final _BookPalette palette = _BookPalette.of(appState.isDarkMode);
    final bool hasFirstPagePdf = book.pages.isNotEmpty &&
        (book.pages.first.pdfBackgroundPath ?? '').isNotEmpty;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                child: Text(
                  'Đổi ảnh bìa sách',
                  style: TextStyle(
                    fontFamily: 'WatermarkCormorant',
                    fontStyle: FontStyle.italic,
                    fontWeight: FontWeight.w600,
                    fontSize: 23,
                    color: palette.ink,
                  ),
                ),
              ),
              _BookActionTile(
                icon: Icons.photo_library_outlined,
                label: 'Chọn ảnh từ thư viện máy',
                color: palette.accent,
                inkColor: palette.ink,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_pickCustomCoverImage(book));
                },
              ),
              if (hasFirstPagePdf)
                _BookActionTile(
                  icon: Icons.first_page_rounded,
                  label: 'Dùng trang đầu tiên làm bìa',
                  color: palette.gold,
                  inkColor: palette.ink,
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    await appState.updateBookMeta(
                      book.id,
                      clearCustomCoverImagePath: true,
                      useFirstPageAsCover: true,
                    );
                    if (!mounted) return;
                    _showWarmSnackBar('Đã đặt trang 1 làm ảnh bìa.');
                  },
                ),
              _BookActionTile(
                icon: Icons.menu_book_rounded,
                label: 'Dùng bìa cứng cổ điển',
                color: palette.muted,
                inkColor: palette.ink,
                onTap: () async {
                  Navigator.of(ctx).pop();
                  await appState.updateBookMeta(
                    book.id,
                    clearCustomCoverImagePath: true,
                    useFirstPageAsCover: false,
                  );
                  if (!mounted) return;
                  _showWarmSnackBar('Đã chuyển sang bìa cứng cổ điển.');
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickCustomCoverImage(Notebook book) async {
    try {
      String? pickedPath =
          await HardwareService.instance.pickImageFromSystemGallery();
      if ((pickedPath == null || pickedPath.trim().isEmpty) && mounted) {
        final XFile? picked =
            await ImagePicker().pickImage(source: ImageSource.gallery);
        pickedPath = picked?.path;
      }
      if (pickedPath == null || pickedPath.trim().isEmpty || !mounted) return;

      final AppState appState = context.read<AppState>();
      final String savedPath = await appState.storage.saveImportedFile(
        File(pickedPath),
        subfolder: 'covers',
      );
      if (!mounted) return;
      await appState.updateBookMeta(
        book.id,
        customCoverImagePath: savedPath,
        useFirstPageAsCover: false,
      );
      if (!mounted) return;
      _showWarmSnackBar('Đã cập nhật ảnh bìa cho "${book.title}".');
    } catch (_) {
      if (!mounted) return;
      _showWarmSnackBar('Không thể chọn ảnh bìa lúc này.');
    }
  }

  Future<void> _confirmDeleteBook(Notebook book) async {
    final AppState appState = context.read<AppState>();
    final _BookPalette palette = _BookPalette.of(appState.isDarkMode);

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: palette.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: palette.border),
        ),
        title: Text(
          'Xóa cuốn sách này?',
          style: TextStyle(color: palette.ink, fontWeight: FontWeight.w700),
        ),
        content: Text(
          '"${book.title}" cùng các ghi chú trên sách sẽ bị xóa khỏi Thế giới Sách.',
          style: TextStyle(color: palette.muted, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Hủy', style: TextStyle(color: palette.muted)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC4C3E),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Xóa sách'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await appState.deleteNotebook(book.id);
      if (!mounted) return;
      _showWarmSnackBar('Đã xóa "${book.title}".');
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppState appState = context.watch<AppState>();
    final bool isDark = appState.isDarkMode;
    final _BookPalette palette = _BookPalette.of(isDark);
    final List<Notebook> allBooks = appState.activeBooks;
    final List<Notebook> visibleBooks = _filteredAndSortedBooks(allBooks);
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final int gridColumns = screenWidth < 560
        ? 2
        : (screenWidth <= 920 ? 3 : 4);
    final double hPad = screenWidth < 560 ? 16.0 : 22.0;

    return Scaffold(
      backgroundColor: palette.bg,
      body: SafeArea(
        child: CustomScrollView(
          controller: _scrollController,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            // Thanh điều hướng trên cùng + Tiêu đề Thế giới Sách
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildTopActionRow(appState, palette),
                    const SizedBox(height: 14),
                    _buildMasthead(allBooks.length, palette),
                    if (_isSearching) ...[
                      const SizedBox(height: 12),
                      _buildSearchField(palette),
                    ],
                  ],
                ),
              ),
            ),

            // Trạng thái trống mời gọi khi chưa có cuốn sách nào
            if (allBooks.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 32),
                  child: _buildEmptySanctuary(palette),
                ),
              )
            else ...[
              // Hero Card: Tiếp tục đọc (khi không tìm kiếm)
              if (!_isSearching)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 0),
                    child: _buildContinueReadingHero(
                      appState: appState,
                      book: allBooks.first,
                      palette: palette,
                      isCompact: screenWidth < 560,
                    ),
                  ),
                ),

              // Banner cảm hứng đọc sách & thống kê tinh gọn
              if (!_isSearching)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 0),
                    child: _buildMoodAndStatsBanner(allBooks, palette),
                  ),
                ),

              // Thanh bộ lọc & sắp xếp
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 18, hPad, 10),
                  child: _buildFilterAndSortBar(allBooks, palette),
                ),
              ),

              // Lưới kệ sách tối ưu cho giao diện dọc (2 / 3 / 4 cột)
              if (visibleBooks.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 36, hPad, 48),
                    child: _buildEmptyFilterState(palette),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 40),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: gridColumns,
                      mainAxisSpacing: 22,
                      crossAxisSpacing: screenWidth < 560 ? 14 : 18,
                      childAspectRatio: 0.56,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final Notebook book = visibleBooks[index];
                        return BookShelfCard(
                          key: ValueKey<String>(book.id),
                          book: book,
                          isDark: isDark,
                          onTap: () => unawaited(_openBook(book)),
                          onLongPress: () => unawaited(_showBookOptionsSheet(book)),
                          onMorePressed: () =>
                              unawaited(_showBookOptionsSheet(book)),
                          onFavoriteTap: () =>
                              unawaited(appState.toggleFavorite(book.id)),
                        );
                      },
                      childCount: visibleBooks.length,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTopActionRow(AppState appState, _BookPalette palette) {
    final bool isDark = appState.isDarkMode;
    return Row(
      children: [
        // Nút quay lại Thế giới Ghi chú
        Material(
          color: palette.surface,
          borderRadius: BorderRadius.circular(22),
          child: InkWell(
            onTap: () => Navigator.of(context).maybePop(),
            borderRadius: BorderRadius.circular(22),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: palette.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 14,
                    color: palette.ink,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'Ghi chú',
                    style: TextStyle(
                      color: palette.ink,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const Spacer(),
        // Nút tìm kiếm
        _CompactRoundAction(
          tooltip: _isSearching ? 'Đóng tìm kiếm' : 'Tìm sách',
          icon: _isSearching ? Icons.close_rounded : Icons.search_rounded,
          palette: palette,
          active: _isSearching,
          onTap: _toggleSearch,
        ),
        const SizedBox(width: 8),
        // Nút đổi không gian Sáng / Tối dịu mắt
        _CompactRoundAction(
          tooltip: isDark
              ? 'Chuyển sang ánh sáng ban ngày'
              : 'Chuyển sang ánh đèn đọc đêm',
          icon: isDark
              ? Icons.wb_sunny_outlined
              : Icons.nights_stay_outlined,
          palette: palette,
          onTap: () => appState.setDarkMode(!isDark),
        ),
        const SizedBox(width: 8),
        // Nút chính "+ Nhập sách"
        FilledButton.icon(
          onPressed: _isImporting ? null : () => unawaited(_showImportBookSheet()),
          style: FilledButton.styleFrom(
            backgroundColor: palette.accent,
            foregroundColor: const Color(0xFFFFFBF4),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
            ),
            elevation: 0,
          ),
          icon: _isImporting
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFFFFFBF4),
                  ),
                )
              : const Icon(Icons.add_rounded, size: 18),
          label: const Text(
            'Nhập sách',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.1,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMasthead(int bookCount, _BookPalette palette) {
    final String subtitle = bookCount == 0
        ? 'Không gian đọc sách tĩnh lặng & viết chú thích bằng bút'
        : '$bookCount cuốn sách trên kệ · Đọc tĩnh lặng & ghi chú trực tiếp';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Thế giới Sách',
                style: TextStyle(
                  fontFamily: 'WatermarkCormorant',
                  fontStyle: FontStyle.italic,
                  fontWeight: FontWeight.w600,
                  fontSize: 32,
                  height: 1.05,
                  color: palette.ink,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(
                  color: palette.muted,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSearchField(_BookPalette palette) {
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: TextField(
        controller: _searchController,
        focusNode: _searchFocusNode,
        style: TextStyle(color: palette.ink, fontSize: 14),
        onChanged: (value) => setState(() => _searchQuery = value),
        decoration: InputDecoration(
          hintText: 'Tìm theo tên sách hoặc tác giả...',
          hintStyle: TextStyle(color: palette.muted.withValues(alpha: 0.75)),
          prefixIcon: Icon(Icons.search_rounded, size: 20, color: palette.muted),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  tooltip: 'Xóa từ khóa',
                  icon: Icon(Icons.clear_rounded, size: 18, color: palette.muted),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _searchQuery = '');
                  },
                )
              : null,
          border: InputBorder.none,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        ),
      ),
    );
  }

  Widget _buildContinueReadingHero({
    required AppState appState,
    required Notebook book,
    required _BookPalette palette,
    required bool isCompact,
  }) {
    final BookProgressInfo info = BookProgressInfo.fromNotebook(book);
    final String author = (book.bookAuthor ?? '').trim();
    final BookViewMode viewMode = appState.bookViewMode;
    final bool soundOn = appState.bookFlipSoundEnabled;

    return Container(
      decoration: BoxDecoration(
        color: palette.heroHighlight,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(
              alpha: appState.isDarkMode ? 0.30 : 0.06,
            ),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => unawaited(_openBook(book)),
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: EdgeInsets.all(isCompact ? 14 : 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Bìa sách 3D bên trái
                SizedBox(
                  width: isCompact ? 102 : 120,
                  child: BookCoverCard(
                    book: book,
                    aspectRatio: 0.70,
                    showProgressBar: false,
                    showFavoriteBadge: book.isFavorite,
                    elevation: 1.15,
                  ),
                ),
                SizedBox(width: isCompact ? 14 : 18),

                // Thông tin tiến độ + chế độ đọc + CTA bên phải
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.auto_stories_rounded,
                            size: 13,
                            color: palette.gold,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            'TIẾP TỤC ĐỌC',
                            style: TextStyle(
                              color: palette.gold,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.1,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.ink,
                          fontSize: isCompact ? 16.5 : 18,
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                          letterSpacing: -0.2,
                        ),
                      ),
                      if (author.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.muted,
                            fontSize: 12.5,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),

                      // Thanh tiến độ giàu cảm xúc
                      Row(
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: LinearProgressIndicator(
                                value: info.progress.clamp(0.0, 1.0).toDouble(),
                                minHeight: 6,
                                backgroundColor: palette.surfaceAlt,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(palette.gold),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        info.totalPages > 0
                            ? 'Trang ${info.currentPageNumber} / ${info.totalPages} · ${info.percent}%'
                            : 'Sẵn sàng mở trang đầu tiên',
                        style: TextStyle(
                          color: palette.muted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 10),

                      // Chip đánh dấu, ghi chú tay và chuyển nhanh chế độ đọc + âm thanh
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _HeroMetaChip(
                            palette: palette,
                            icon: Icons.bookmark_outline_rounded,
                            label: '${info.bookmarkCount} đánh dấu',
                          ),
                          _HeroMetaChip(
                            palette: palette,
                            icon: Icons.edit_note_rounded,
                            label: '${info.annotatedPagesCount} ghi chú',
                          ),
                          InkWell(
                            onTap: () {
                              final BookViewMode next =
                                  viewMode == BookViewMode.flip
                                      ? BookViewMode.scroll
                                      : BookViewMode.flip;
                              appState.setBookViewMode(next);
                            },
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: palette.accent.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: palette.accent.withValues(alpha: 0.30),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    viewMode == BookViewMode.flip
                                        ? Icons.auto_stories_outlined
                                        : Icons.view_day_outlined,
                                    size: 12.5,
                                    color: palette.accent,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    viewMode.labelVi,
                                    style: TextStyle(
                                      color: palette.accent,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          InkWell(
                            onTap: () =>
                                appState.setBookFlipSoundEnabled(!soundOn),
                            borderRadius: BorderRadius.circular(12),
                            child: Tooltip(
                              message: soundOn
                                  ? 'Âm thanh lật sách: Đang bật'
                                  : 'Âm thanh lật sách: Đang tắt',
                              child: Container(
                                padding: const EdgeInsets.all(5),
                                decoration: BoxDecoration(
                                  color: palette.surfaceAlt,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: palette.border),
                                ),
                                child: Icon(
                                  soundOn
                                      ? Icons.volume_up_rounded
                                      : Icons.volume_off_rounded,
                                  size: 13.5,
                                  color: soundOn ? palette.gold : palette.muted,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // Nút CTA "Đọc tiếp"
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: () => unawaited(_openBook(book)),
                          style: FilledButton.styleFrom(
                            backgroundColor: palette.accent,
                            foregroundColor: const Color(0xFFFFFBF4),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(13),
                            ),
                            elevation: 0,
                          ),
                          icon: const Icon(Icons.play_arrow_rounded, size: 19),
                          label: const Text(
                            'Đọc tiếp',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMoodAndStatsBanner(
    List<Notebook> books,
    _BookPalette palette,
  ) {
    int totalPagesRead = 0;
    int totalBookmarks = 0;
    for (final Notebook b in books) {
      final BookProgressInfo info = BookProgressInfo.fromNotebook(b);
      if (info.isFinished) {
        totalPagesRead += info.totalPages;
      } else if (info.isReading) {
        totalPagesRead += info.currentPageNumber;
      }
      totalBookmarks += info.bookmarkCount;
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 3,
                height: 36,
                margin: const EdgeInsets.only(top: 2, right: 11),
                decoration: BoxDecoration(
                  color: palette.gold,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: Text(
                  '“Mỗi trang sách mở ra là một thế giới tĩnh lặng để tâm trí được lắng nghe.”',
                  style: TextStyle(
                    fontFamily: 'WatermarkCormorant',
                    fontStyle: FontStyle.italic,
                    fontWeight: FontWeight.w600,
                    fontSize: 17.5,
                    height: 1.25,
                    color: palette.ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 11),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _StatPill(
                palette: palette,
                icon: Icons.menu_book_rounded,
                text: '${books.length} cuốn',
              ),
              _StatPill(
                palette: palette,
                icon: Icons.chrome_reader_mode_outlined,
                text: '$totalPagesRead trang đã đọc',
              ),
              _StatPill(
                palette: palette,
                icon: Icons.bookmark_rounded,
                text: '$totalBookmarks đánh dấu',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFilterAndSortBar(List<Notebook> allBooks, _BookPalette palette) {
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: [
                for (final BookShelfFilter f in BookShelfFilter.values) ...[
                  _ShelfFilterChip(
                    label: _filterLabel(f),
                    count: _countForFilter(allBooks, f),
                    selected: _filter == f,
                    palette: palette,
                    onTap: () => setState(() => _filter = f),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(width: 6),
        PopupMenuButton<_BookSortMode>(
          tooltip: 'Sắp xếp kệ sách',
          color: palette.surface,
          initialValue: _sortMode,
          onSelected: (mode) => setState(() => _sortMode = mode),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: palette.border),
          ),
          itemBuilder: (_) => [
            for (final _BookSortMode mode in _BookSortMode.values)
              PopupMenuItem<_BookSortMode>(
                value: mode,
                child: Row(
                  children: [
                    Icon(
                      _sortMode == mode
                          ? Icons.check_rounded
                          : Icons.sort_rounded,
                      size: 16,
                      color:
                          _sortMode == mode ? palette.accent : palette.muted,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      mode.labelVi,
                      style: TextStyle(
                        color: palette.ink,
                        fontWeight: _sortMode == mode
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
          ],
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: palette.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.swap_vert_rounded, size: 15, color: palette.muted),
                const SizedBox(width: 4),
                Text(
                  _sortMode.labelVi,
                  style: TextStyle(
                    color: palette.ink,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptySanctuary(_BookPalette palette) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 34),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Tổ hợp biểu tượng sách nghệ thuật ấm áp
              SizedBox(
                width: 112,
                height: 112,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 104,
                      height: 104,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            palette.gold.withValues(alpha: 0.24),
                            palette.gold.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: palette.surfaceAlt,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: palette.gold.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Icon(
                        Icons.auto_stories_rounded,
                        size: 36,
                        color: palette.accent,
                      ),
                    ),
                    Positioned(
                      right: 12,
                      top: 14,
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: palette.surface,
                          shape: BoxShape.circle,
                          border: Border.all(color: palette.border),
                        ),
                        child: Icon(
                          Icons.edit_outlined,
                          size: 14,
                          color: palette.gold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Kệ sách đang chờ trang đầu tiên',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'WatermarkCormorant',
                  fontStyle: FontStyle.italic,
                  fontWeight: FontWeight.w600,
                  fontSize: 27,
                  height: 1.15,
                  color: palette.ink,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '“Một cuốn sách hay là người bạn trầm lặng — hãy nhập giáo trình, tiểu thuyết hay tài liệu để lật trang êm ái và ghi chú bằng bút ngay trên trang giấy.”',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: palette.muted,
                  fontSize: 13.5,
                  height: 1.48,
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed:
                    _isImporting ? null : () => unawaited(_showImportBookSheet()),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.accent,
                  foregroundColor: const Color(0xFFFFFBF4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 14,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  elevation: 0,
                ),
                icon: const Icon(Icons.library_add_rounded, size: 20),
                label: const Text(
                  'Nhập cuốn sách đầu tiên',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Hỗ trợ PDF · EPUB · MOBI · TXT · MD · DOCX',
                style: TextStyle(
                  color: palette.muted.withValues(alpha: 0.85),
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyFilterState(_BookPalette palette) {
    final bool hasQuery = _searchQuery.trim().isNotEmpty;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            hasQuery ? Icons.search_off_rounded : Icons.auto_stories_outlined,
            size: 42,
            color: palette.muted.withValues(alpha: 0.55),
          ),
          const SizedBox(height: 10),
          Text(
            hasQuery
                ? 'Không tìm thấy cuốn sách phù hợp'
                : 'Chưa có sách trong mục "${_filterLabel(_filter)}"',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: palette.ink,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: () {
              setState(() {
                _filter = BookShelfFilter.all;
                _searchQuery = '';
                _searchController.clear();
              });
            },
            child: Text(
              'Xem tất cả sách',
              style: TextStyle(
                color: palette.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactRoundAction extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final _BookPalette palette;
  final bool active;
  final VoidCallback onTap;

  const _CompactRoundAction({
    required this.tooltip,
    required this.icon,
    required this.palette,
    this.active = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active
            ? palette.accent.withValues(alpha: 0.16)
            : palette.surface,
        shape: CircleBorder(
          side: BorderSide(
            color: active ? palette.accent : palette.border,
          ),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(
              icon,
              size: 19,
              color: active ? palette.accent : palette.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _HeroMetaChip extends StatelessWidget {
  final _BookPalette palette;
  final IconData icon;
  final String label;

  const _HeroMetaChip({
    required this.palette,
    required this.icon,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: palette.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12.5, color: palette.muted),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: palette.ink,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatPill extends StatelessWidget {
  final _BookPalette palette;
  final IconData icon;
  final String text;

  const _StatPill({
    required this.palette,
    required this.icon,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: palette.surfaceAlt.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: palette.accent),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(
              color: palette.ink,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _ShelfFilterChip extends StatelessWidget {
  final String label;
  final int count;
  final bool selected;
  final _BookPalette palette;
  final VoidCallback onTap;

  const _ShelfFilterChip({
    required this.label,
    required this.count,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? palette.accent : palette.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? palette.accent : palette.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: selected ? const Color(0xFFFFFBF4) : palette.ink,
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                '$count',
                style: TextStyle(
                  color: selected
                      ? const Color(0xFFFFE7C4)
                      : palette.muted,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ImportOptionTile extends StatelessWidget {
  final _BookPalette palette;
  final IconData icon;
  final String? badge;
  final String title;
  final String subtitle;
  final bool emphasized;
  final VoidCallback onTap;

  const _ImportOptionTile({
    required this.palette,
    required this.icon,
    this.badge,
    required this.title,
    required this.subtitle,
    required this.emphasized,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: emphasized
          ? palette.accent.withValues(alpha: 0.10)
          : palette.surfaceAlt.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: emphasized
                  ? palette.accent.withValues(alpha: 0.45)
                  : palette.border,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: emphasized
                      ? palette.accent.withValues(alpha: 0.16)
                      : palette.surface,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  color: emphasized ? palette.accent : palette.muted,
                  size: 22,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: TextStyle(
                              color: palette.ink,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (badge != null) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: palette.gold.withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              badge!,
                              style: TextStyle(
                                color: palette.accent,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: palette.muted,
                        fontSize: 12,
                        height: 1.32,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                color: palette.muted,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BookActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final Color inkColor;
  final VoidCallback onTap;

  const _BookActionTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.inkColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: Icon(icon, size: 20, color: color),
      title: Text(
        label,
        style: TextStyle(
          color: inkColor,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
      onTap: onTap,
    );
  }
}

class _EditBookMetaDialog extends StatefulWidget {
  final String initialTitle;
  final String initialAuthor;
  final int initialCoverColorValue;
  final List<int> coverPalette;
  final _BookPalette palette;

  const _EditBookMetaDialog({
    required this.initialTitle,
    required this.initialAuthor,
    required this.initialCoverColorValue,
    required this.coverPalette,
    required this.palette,
  });

  @override
  State<_EditBookMetaDialog> createState() => _EditBookMetaDialogState();
}

class _EditBookMetaDialogState extends State<_EditBookMetaDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _authorCtrl;
  late int _selectedColor;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.initialTitle);
    _authorCtrl = TextEditingController(text: widget.initialAuthor);
    _selectedColor = widget.initialCoverColorValue;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _authorCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop((
      title: _titleCtrl.text,
      author: _authorCtrl.text,
      coverColorValue: _selectedColor,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final _BookPalette palette = widget.palette;
    return AlertDialog(
      backgroundColor: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: palette.border),
      ),
      title: Text(
        'Thông tin sách',
        style: TextStyle(
          fontFamily: 'WatermarkCormorant',
          fontStyle: FontStyle.italic,
          fontWeight: FontWeight.w600,
          fontSize: 24,
          color: palette.ink,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _titleCtrl,
              autofocus: true,
              style: TextStyle(color: palette.ink),
              decoration: InputDecoration(
                labelText: 'Tên sách',
                labelStyle: TextStyle(color: palette.muted),
                filled: true,
                fillColor: palette.surfaceAlt.withValues(alpha: 0.6),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _authorCtrl,
              style: TextStyle(color: palette.ink),
              decoration: InputDecoration(
                labelText: 'Tác giả (tùy chọn)',
                hintText: 'VD: Nguyễn Nhật Ánh, Atkins...',
                labelStyle: TextStyle(color: palette.muted),
                hintStyle: TextStyle(
                  color: palette.muted.withValues(alpha: 0.6),
                ),
                filled: true,
                fillColor: palette.surfaceAlt.withValues(alpha: 0.6),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Màu bìa cổ điển',
              style: TextStyle(
                color: palette.muted,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                for (final int colorVal in widget.coverPalette)
                  GestureDetector(
                    onTap: () => setState(() => _selectedColor = colorVal),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: Color(colorVal),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _selectedColor == colorVal
                              ? palette.gold
                              : Colors.transparent,
                          width: 2.6,
                        ),
                      ),
                      child: _selectedColor == colorVal
                          ? const Icon(
                              Icons.check_rounded,
                              size: 16,
                              color: Color(0xFFFFF8EB),
                            )
                          : null,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('Hủy', style: TextStyle(color: palette.muted)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: palette.accent,
            foregroundColor: const Color(0xFFFFFBF4),
          ),
          onPressed: _submit,
          child: const Text('Lưu'),
        ),
      ],
    );
  }
}
