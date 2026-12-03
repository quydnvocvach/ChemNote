import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/note_page.dart';
import '../../core/models/notebook.dart';
import '../../core/services/hardware_service.dart';
import '../pdf/pdf_import_service.dart';
import 'book_models.dart';

/// Kết quả sau khi nhập tệp Ebook (`.epub`, `.txt`, `.md`) thành các trang đọc + sidecar TOC/TTS.
class EbookImportResult {
  final String suggestedTitle;
  final String? suggestedAuthor;
  final String sourceFormat;
  final List<NotePage> pages;
  final BookTextContent content;

  const EbookImportResult({
    required this.suggestedTitle,
    this.suggestedAuthor,
    required this.sourceFormat,
    required this.pages,
    required this.content,
  });
}

/// Dịch vụ nhập và dàn trang lại sách điện tử `.epub`, `.txt`, `.md` thuần Dart + `Printing.convertHtml`
/// mà không cần thêm phụ thuộc ngoài. Kết xuất trang khóa cố định ở `pdfBackgroundPath` kèm mục lục (TOC)
/// và văn bản sạch theo trang cho giọng đọc TTS & trích chú.
class EbookImportService {
  EbookImportService({
    Uuid? uuid,
    Directory? overrideBaseDir,
    PdfImportService? pdfImportService,
  })  : _uuid = uuid ?? const Uuid(),
        _pdfImportService = pdfImportService ??
            PdfImportService(
              uuid: uuid,
              overrideBaseDir: overrideBaseDir,
            );

  final Uuid _uuid;
  final PdfImportService _pdfImportService;

  static const List<String> supportedExtensions = <String>[
    'epub',
    'mobi',
    'txt',
    'md',
  ];

  /// Mở trình chọn tệp cho `.epub`, `.mobi`, `.txt`, `.md` và chuyển thành trang đọc + sidecar TOC/TTS.
  /// Trả về `null` nếu người dùng hủy chọn tệp.
  Future<EbookImportResult?> pickAndImportEbook({
    required BookReadingTheme theme,
    required BookFontFamily fontFamily,
    required double fontSize,
    required double lineHeight,
    required double horizontalMargin,
    String? initialDirectory,
    PdfImportProgressCallback? onProgress,
  }) async {
    final nativePick = await HardwareService.instance.pickDocumentFile(
      allowedExtensions: supportedExtensions,
      initialDirectory: initialDirectory,
    );

    Uint8List? bytes;
    String? pickedPath;
    String pickedName = 'sach_moi.epub';

    if (nativePick.handled) {
      final f = nativePick.file;
      if (f == null) return null;
      pickedPath = f.path;
      pickedName = f.name;
    } else {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: supportedExtensions,
        initialDirectory: initialDirectory,
        withData: kIsWeb,
      );
      if (result == null || result.files.isEmpty) {
        return null;
      }
      final picked = result.files.first;
      bytes = picked.bytes;
      pickedPath = picked.path;
      pickedName = picked.name;
    }

    if ((bytes == null || bytes.isEmpty) &&
        pickedPath != null &&
        pickedPath.isNotEmpty) {
      final file = File(pickedPath);
      if (!await file.exists()) {
        throw PdfImportException('Không tìm thấy tệp sách: $pickedPath');
      }
      bytes = await file.readAsBytes();
    }

    if (bytes == null || bytes.isEmpty) {
      throw const PdfImportException(
        'Không thể đọc dữ liệu từ tệp sách đã chọn.',
      );
    }

    return importEbookBytes(
      bytes,
      fileName: pickedName,
      bookId: _uuid.v4(),
      theme: theme,
      fontFamily: fontFamily,
      fontSize: fontSize,
      lineHeight: lineHeight,
      horizontalMargin: horizontalMargin,
      onProgress: onProgress,
    );
  }

  /// Nhập trực tiếp từ dữ liệu byte của tệp `.epub`, `.txt`, hoặc `.md`.
  Future<EbookImportResult> importEbookBytes(
    Uint8List bytes, {
    required String fileName,
    required String bookId,
    required BookReadingTheme theme,
    required BookFontFamily fontFamily,
    required double fontSize,
    required double lineHeight,
    required double horizontalMargin,
    PdfImportProgressCallback? onProgress,
  }) async {
    if (bytes.isEmpty) {
      throw const PdfImportException('Tệp sách trống hoặc không hợp lệ.');
    }

    final fallbackTitle = _stripExtension(fileName);
    final format = _detectFormat(fileName);

    onProgress?.call(0, null, 'Đang phân tích cấu trúc sách ($format)...');
    await Future<void>.delayed(Duration.zero);

    String suggestedTitle = fallbackTitle;
    String? suggestedAuthor;
    List<BookChapterData> chapters;

    if (format == 'epub') {
      final parsed = parseEpubBytes(bytes);
      if (parsed.title != null && parsed.title!.trim().isNotEmpty) {
        suggestedTitle = parsed.title!.trim();
      }
      if (parsed.author != null && parsed.author!.trim().isNotEmpty) {
        suggestedAuthor = parsed.author!.trim();
      }
      chapters = parsed.chapters;
    } else if (format == 'mobi') {
      final parsed = parseMobiBytes(bytes);
      if (parsed.title != null && parsed.title!.trim().isNotEmpty) {
        suggestedTitle = parsed.title!.trim();
      }
      if (parsed.author != null && parsed.author!.trim().isNotEmpty) {
        suggestedAuthor = parsed.author!.trim();
      }
      chapters = parsed.chapters;
    } else if (format == 'md') {
      final rawText = utf8.decode(bytes, allowMalformed: true);
      chapters = parseMarkdownText(rawText, fallbackTitle);
    } else {
      final rawText = utf8.decode(bytes, allowMalformed: true);
      chapters = parsePlainText(rawText, fallbackTitle);
    }

    if (chapters.isEmpty) {
      throw const PdfImportException(
        'Không tìm thấy nội dung văn bản đọc được trong tệp sách này.',
      );
    }

    final rendered = await _renderChaptersToPages(
      chapters: chapters,
      bookId: bookId,
      sourceFormat: format,
      fileName: fileName,
      theme: theme,
      fontFamily: fontFamily,
      fontSize: fontSize,
      lineHeight: lineHeight,
      horizontalMargin: horizontalMargin,
      onProgress: onProgress,
    );

    return EbookImportResult(
      suggestedTitle: suggestedTitle,
      suggestedAuthor: suggestedAuthor,
      sourceFormat: format,
      pages: rendered.pages,
      content: rendered.content,
    );
  }

  /// Dàn trang lại sách EPUB/TXT/MD với nền đọc, font, cỡ chữ, giãn dòng và lề mới,
  /// đồng thời bảo toàn nguyên vẹn nét viết tay (`strokes`), hộp văn bản (`textElements`),
  /// giấy nhớ (`stickyNotes`), và dấu trang (`isBookmarked`) theo từng chỉ mục trang khớp.
  Future<({List<NotePage> pages, BookTextContent content})> reformatEbook({
    required Notebook existingBook,
    required BookTextContent existingContent,
    required BookReadingTheme theme,
    required BookFontFamily fontFamily,
    required double fontSize,
    required double lineHeight,
    required double horizontalMargin,
    PdfImportProgressCallback? onProgress,
  }) async {
    if (existingContent.chapters.isEmpty) {
      return (pages: existingBook.pages, content: existingContent);
    }

    final rendered = await _renderChaptersToPages(
      chapters: existingContent.chapters,
      bookId: existingBook.id,
      sourceFormat: existingContent.sourceFormat,
      fileName: '${existingBook.title}.${existingContent.sourceFormat}',
      theme: theme,
      fontFamily: fontFamily,
      fontSize: fontSize,
      lineHeight: lineHeight,
      horizontalMargin: horizontalMargin,
      onProgress: onProgress,
    );

    final mergedPages = <NotePage>[];
    for (int i = 0; i < rendered.pages.length; i++) {
      final freshPage = rendered.pages[i];
      if (i < existingBook.pages.length) {
        final oldPage = existingBook.pages[i];
        mergedPages.add(
          freshPage.copyWith(
            strokes: oldPage.strokes,
            textElements: oldPage.textElements,
            imageElements: oldPage.imageElements,
            stencilElements: oldPage.stencilElements,
            tapeElements: oldPage.tapeElements,
            attachmentElements: oldPage.attachmentElements,
            audioRecordings: oldPage.audioRecordings,
            stickyNotes: oldPage.stickyNotes,
            isBookmarked: oldPage.isBookmarked,
          ),
        );
      } else {
        mergedPages.add(freshPage);
      }
    }

    return (pages: mergedPages, content: rendered.content);
  }

  Future<({List<NotePage> pages, BookTextContent content})>
      _renderChaptersToPages({
    required List<BookChapterData> chapters,
    required String bookId,
    required String sourceFormat,
    required String fileName,
    required BookReadingTheme theme,
    required BookFontFamily fontFamily,
    required double fontSize,
    required double lineHeight,
    required double horizontalMargin,
    PdfImportProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, null, 'Đang dàn trang sách theo bố cục chữ...');
    await Future<void>.delayed(Duration.zero);

    final html = buildStyledBookHtml(
      chapters: chapters,
      theme: theme,
      fontFamily: fontFamily,
      fontSize: fontSize,
      lineHeight: lineHeight,
      horizontalMargin: horizontalMargin,
    );

    final pageFormat = PdfPageFormat.a4.copyWith(
      marginTop: 0,
      marginBottom: 0,
      marginLeft: 0,
      marginRight: 0,
    );

    Uint8List pdfBytes;
    try {
      pdfBytes = await Printing.convertHtml(
        html: html,
        format: pageFormat,
      );
    } catch (e) {
      throw PdfImportException('Không thể dựng bố cục sách sang trang đọc: $e');
    }

    if (pdfBytes.isEmpty) {
      throw const PdfImportException(
        'Dựng trang sách thất bại: dữ liệu PDF trống.',
      );
    }

    PdfImportResult pdfResult;
    if (!kIsWeb) {
      File? tempPdfFile;
      try {
        tempPdfFile = File(
          '${Directory.systemTemp.path}${Platform.pathSeparator}chemnote_ebook_${_uuid.v4()}.pdf',
        );
        await tempPdfFile.writeAsBytes(pdfBytes, flush: true);
        pdfResult = await _pdfImportService.importPdfFile(
          tempPdfFile,
          fileNameOverride: fileName,
          onProgress: onProgress,
        );
      } catch (_) {
        pdfResult = await _pdfImportService.importPdfBytes(
          pdfBytes,
          fileName: fileName,
          onProgress: onProgress,
        );
      } finally {
        if (tempPdfFile != null) {
          try {
            if (await tempPdfFile.exists()) {
              await tempPdfFile.delete();
            }
          } catch (_) {}
        }
      }
    } else {
      pdfResult = await _pdfImportService.importPdfBytes(
        pdfBytes,
        fileName: fileName,
        onProgress: onProgress,
      );
    }

    final mapped = _mapChaptersToPages(
      chapters: chapters,
      pageCount: pdfResult.pages.length,
    );

    final titledPages = <NotePage>[
      for (int i = 0; i < pdfResult.pages.length; i++)
        pdfResult.pages[i].copyWith(
          index: i,
          isLandscape: false,
          title: mapped.pageTitles[i],
        ),
    ];

    final content = BookTextContent(
      bookId: bookId,
      sourceFormat: sourceFormat,
      toc: mapped.toc,
      pageTexts: mapped.pageTexts,
      chapters: chapters,
    );

    return (pages: titledPages, content: content);
  }

  /// Giải nén và phân tích tệp `.epub` thuần Dart:
  /// đọc `META-INF/container.xml` -> `.opf` metadata + manifest + spine + optional `toc.ncx`/`nav.xhtml`,
  /// và **gỡ bỏ triệt để** `<style>`, `<link stylesheet>`, `style="..."`, `color="..."`, `bgcolor="..."`
  /// để 4 chủ đề nền đọc của ChemNote không bao giờ bị ghi đè.
  static ({
    String? title,
    String? author,
    List<BookChapterData> chapters,
  }) parseEpubBytes(Uint8List bytes) {
    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      throw PdfImportException('Tệp EPUB không hợp lệ hoặc bị hỏng: $e');
    }

    final filesByPath = <String, ArchiveFile>{};
    final filesByLowerPath = <String, ArchiveFile>{};
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      final norm = _normalizeArchivePath(entry.name);
      filesByPath[norm] = entry;
      filesByLowerPath[norm.toLowerCase()] = entry;
    }

    ArchiveFile? lookupFile(String path) {
      final norm = _normalizeArchivePath(path);
      final direct = filesByPath[norm] ?? filesByLowerPath[norm.toLowerCase()];
      if (direct != null) return direct;
      try {
        final decoded = _normalizeArchivePath(Uri.decodeFull(norm));
        return filesByPath[decoded] ?? filesByLowerPath[decoded.toLowerCase()];
      } catch (_) {
        return null;
      }
    }

    String readUtf8(ArchiveFile file) {
      final raw = file.content as List<int>;
      return utf8.decode(raw, allowMalformed: true);
    }

    // 1. Tìm đường dẫn tệp .opf từ META-INF/container.xml (fallback quét .opf)
    String? opfPath;
    final containerFile = lookupFile('META-INF/container.xml');
    if (containerFile != null) {
      final containerXml = readUtf8(containerFile);
      final m = RegExp(
        r'''full-path\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      ).firstMatch(containerXml);
      if (m != null) {
        opfPath = _normalizeArchivePath(m.group(1) ?? '');
      }
    }
    if (opfPath == null || lookupFile(opfPath) == null) {
      for (final path in filesByPath.keys) {
        if (path.toLowerCase().endsWith('.opf')) {
          opfPath = path;
          break;
        }
      }
    }

    String? bookTitle;
    String? bookAuthor;
    final spinePaths = <String>[];
    final tocByHref = <String, ({String title, int level})>{};

    if (opfPath != null) {
      final opfFile = lookupFile(opfPath);
      if (opfFile != null) {
        final opfXml = readUtf8(opfFile);
        final opfDir = _dirname(opfPath);

        bookTitle = _extractXmlTagText(opfXml, const ['dc:title', 'title']);
        bookAuthor =
            _extractXmlTagText(opfXml, const ['dc:creator', 'creator']);

        final manifest = <String, ({String href, String mediaType, String props})>{};
        final itemRegex = RegExp(
          r'<item\b([^>]*?)/?>',
          caseSensitive: false,
          dotAll: true,
        );
        String? ncxHref;
        String? navHref;

        for (final m in itemRegex.allMatches(opfXml)) {
          final attrs = m.group(1) ?? '';
          final id = _extractXmlAttr(attrs, 'id');
          final href = _extractXmlAttr(attrs, 'href');
          if (id == null || href == null) continue;
          final mediaType = (_extractXmlAttr(attrs, 'media-type') ?? '').toLowerCase();
          final props = (_extractXmlAttr(attrs, 'properties') ?? '').toLowerCase();
          manifest[id] = (href: href, mediaType: mediaType, props: props);
          if (mediaType.contains('dtbncx') || href.toLowerCase().endsWith('.ncx')) {
            ncxHref ??= href;
          }
          if (props.split(RegExp(r'\s+')).contains('nav')) {
            navHref ??= href;
          }
        }

        // Phân tích mục lục từ nav.xhtml (EPUB 3) hoặc toc.ncx (EPUB 2)
        if (navHref != null) {
          final navPath = _resolveRelativePath(opfDir, navHref);
          final navFile = lookupFile(navPath);
          if (navFile != null) {
            _parseNavToc(readUtf8(navFile), _dirname(navPath), tocByHref);
          }
        }
        if (tocByHref.isEmpty && ncxHref != null) {
          final ncxPath = _resolveRelativePath(opfDir, ncxHref);
          final ncxFile = lookupFile(ncxPath);
          if (ncxFile != null) {
            _parseNcxToc(readUtf8(ncxFile), _dirname(ncxPath), tocByHref);
          }
        }

        final spineRegex = RegExp(
          r'<itemref\b([^>]*?)/?>',
          caseSensitive: false,
          dotAll: true,
        );
        final linearYes = <String>[];
        final allRefs = <String>[];
        for (final m in spineRegex.allMatches(opfXml)) {
          final attrs = m.group(1) ?? '';
          final idref = _extractXmlAttr(attrs, 'idref');
          if (idref == null) continue;
          final item = manifest[idref];
          if (item == null) continue;
          final resolved = _resolveRelativePath(opfDir, item.href);
          allRefs.add(resolved);
          final linear = (_extractXmlAttr(attrs, 'linear') ?? 'yes').toLowerCase();
          if (linear != 'no') {
            linearYes.add(resolved);
          }
        }
        spinePaths.addAll(linearYes.isNotEmpty ? linearYes : allRefs);
      }
    }

    // Fallback nếu EPUB thiếu spine/OPF chuẩn: quét toàn bộ tệp XHTML/HTML theo thứ tự đường dẫn
    if (spinePaths.isEmpty) {
      final htmlPaths = filesByPath.keys
          .where((p) {
            final lower = p.toLowerCase();
            return lower.endsWith('.xhtml') ||
                lower.endsWith('.html') ||
                lower.endsWith('.htm');
          })
          .toList()
        ..sort();
      spinePaths.addAll(htmlPaths);
    }

    final chapters = <BookChapterData>[];
    for (final chapterPath in spinePaths) {
      final file = lookupFile(chapterPath);
      if (file == null) continue;
      final rawHtml = readUtf8(file);
      final cleanedBody = _sanitizeEpubHtml(rawHtml);
      final plainText = _htmlToPlainText(cleanedBody);
      if (plainText.trim().isEmpty) continue;

      final normKey = _normalizeArchivePath(chapterPath).toLowerCase();
      final tocMatch = tocByHref[normKey];
      final headingTitle = _extractFirstHeading(cleanedBody) ??
          _extractXmlTagText(rawHtml, const ['title']);
      final title = (tocMatch != null && tocMatch.title.trim().isNotEmpty)
          ? tocMatch.title.trim()
          : (headingTitle != null && headingTitle.trim().isNotEmpty)
              ? headingTitle.trim()
              : 'Chương ${chapters.length + 1}';
      final level = tocMatch?.level ?? 0;

      chapters.add(
        BookChapterData(
          title: title,
          htmlBody: cleanedBody,
          plainText: plainText,
          level: level,
        ),
      );
    }

    return (
      title: bookTitle,
      author: bookAuthor,
      chapters: chapters,
    );
  }

  /// Phân tích tệp Markdown (`.md`) thành danh sách chương có HTML sạch & plainText.
  static List<BookChapterData> parseMarkdownText(
    String raw,
    String fallbackTitle,
  ) {
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');

    final sections = <({String title, int level, List<String> lines})>[];
    String currentTitle =
        fallbackTitle.trim().isEmpty ? 'Nội dung sách' : fallbackTitle.trim();
    int currentLevel = 0;
    var currentLines = <String>[];
    bool inFence = false;
    bool hasExplicitHeading = false;

    final headingRegex = RegExp(r'^(#{1,3})\s+(.+?)\s*#*$');

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('```')) {
        inFence = !inFence;
        currentLines.add(line);
        continue;
      }
      if (!inFence) {
        final match = headingRegex.firstMatch(trimmed);
        if (match != null) {
          final hasContent = currentLines.any((l) => l.trim().isNotEmpty);
          if (hasContent || hasExplicitHeading) {
            sections.add((
              title: currentTitle,
              level: currentLevel,
              lines: currentLines,
            ));
          }
          final hashes = match.group(1)!;
          currentTitle = _stripInlineMarkdown(match.group(2)!.trim());
          currentLevel = (hashes.length - 1).clamp(0, 2).toInt();
          currentLines = <String>[];
          hasExplicitHeading = true;
          continue;
        }
      }
      currentLines.add(line);
    }

    if (currentLines.any((l) => l.trim().isNotEmpty) || hasExplicitHeading) {
      sections.add((
        title: currentTitle,
        level: currentLevel,
        lines: currentLines,
      ));
    }

    final chapters = <BookChapterData>[];
    for (final sec in sections) {
      final htmlBuf = StringBuffer();
      final plainBuf = StringBuffer();
      final paraLines = <String>[];
      bool secInFence = false;
      final fenceBuf = StringBuffer();
      String? activeListTag;

      void flushParagraph() {
        if (paraLines.isEmpty) return;
        final joined = paraLines.join(' ').trim();
        paraLines.clear();
        if (joined.isEmpty) return;
        htmlBuf.writeln('<p>${_renderInlineMarkdown(joined)}</p>');
        if (plainBuf.isNotEmpty) plainBuf.write('\n\n');
        plainBuf.write(_stripInlineMarkdown(joined));
      }

      void closeList() {
        if (activeListTag != null) {
          htmlBuf.writeln('</$activeListTag>');
          activeListTag = null;
        }
      }

      for (final rawLine in sec.lines) {
        final trimmed = rawLine.trim();
        if (trimmed.startsWith('```')) {
          flushParagraph();
          closeList();
          if (!secInFence) {
            secInFence = true;
            fenceBuf.clear();
          } else {
            secInFence = false;
            final codeText = fenceBuf.toString().trimRight();
            htmlBuf.writeln('<pre><code>${_escapeHtml(codeText)}</code></pre>');
            if (codeText.isNotEmpty) {
              if (plainBuf.isNotEmpty) plainBuf.write('\n\n');
              plainBuf.write(codeText);
            }
          }
          continue;
        }

        if (secInFence) {
          fenceBuf.writeln(rawLine);
          continue;
        }

        if (trimmed.isEmpty) {
          flushParagraph();
          closeList();
          continue;
        }

        if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(trimmed)) {
          flushParagraph();
          closeList();
          htmlBuf.writeln('<hr/>');
          continue;
        }

        final subHeading = RegExp(r'^(#{4,6})\s+(.+?)\s*#*$').firstMatch(trimmed);
        if (subHeading != null) {
          flushParagraph();
          closeList();
          final lvl = subHeading.group(1)!.length.clamp(3, 6).toInt();
          final text = subHeading.group(2)!.trim();
          htmlBuf.writeln('<h$lvl>${_renderInlineMarkdown(text)}</h$lvl>');
          if (plainBuf.isNotEmpty) plainBuf.write('\n\n');
          plainBuf.write(_stripInlineMarkdown(text));
          continue;
        }

        final quoteMatch = RegExp(r'^>\s?(.*)$').firstMatch(trimmed);
        if (quoteMatch != null) {
          flushParagraph();
          closeList();
          final qText = quoteMatch.group(1)!.trim();
          htmlBuf.writeln(
            '<blockquote><p>${_renderInlineMarkdown(qText)}</p></blockquote>',
          );
          if (qText.isNotEmpty) {
            if (plainBuf.isNotEmpty) plainBuf.write('\n\n');
            plainBuf.write(_stripInlineMarkdown(qText));
          }
          continue;
        }

        final ulMatch = RegExp(r'^[-*+]\s+(.+)$').firstMatch(trimmed);
        if (ulMatch != null) {
          flushParagraph();
          if (activeListTag != 'ul') {
            closeList();
            activeListTag = 'ul';
            htmlBuf.writeln('<ul>');
          }
          final itemText = ulMatch.group(1)!.trim();
          htmlBuf.writeln('<li>${_renderInlineMarkdown(itemText)}</li>');
          if (plainBuf.isNotEmpty) plainBuf.write('\n');
          plainBuf.write('• ${_stripInlineMarkdown(itemText)}');
          continue;
        }

        final olMatch = RegExp(r'^\d+\.\s+(.+)$').firstMatch(trimmed);
        if (olMatch != null) {
          flushParagraph();
          if (activeListTag != 'ol') {
            closeList();
            activeListTag = 'ol';
            htmlBuf.writeln('<ol>');
          }
          final itemText = olMatch.group(1)!.trim();
          htmlBuf.writeln('<li>${_renderInlineMarkdown(itemText)}</li>');
          if (plainBuf.isNotEmpty) plainBuf.write('\n');
          plainBuf.write(_stripInlineMarkdown(itemText));
          continue;
        }

        closeList();
        paraLines.add(trimmed);
      }

      flushParagraph();
      closeList();
      if (secInFence && fenceBuf.isNotEmpty) {
        final codeText = fenceBuf.toString().trimRight();
        htmlBuf.writeln('<pre><code>${_escapeHtml(codeText)}</code></pre>');
        if (plainBuf.isNotEmpty) plainBuf.write('\n\n');
        plainBuf.write(codeText);
      }

      final plainText = plainBuf.toString().trim();
      final finalPlain = plainText.isNotEmpty ? plainText : sec.title;
      final finalHtml = htmlBuf.toString().trim().isNotEmpty
          ? htmlBuf.toString().trim()
          : '<p>${_escapeHtml(sec.title)}</p>';

      chapters.add(
        BookChapterData(
          title: sec.title,
          htmlBody: finalHtml,
          plainText: finalPlain,
          level: sec.level,
        ),
      );
    }

    return chapters;
  }

  /// Phân tích tệp văn bản thuần (`.txt`) thành danh sách chương theo mốc `Chương`/`Chapter`/`Phần`
  /// hoặc tách khối tự động theo ranh giới đoạn văn.
  static List<BookChapterData> parsePlainText(
    String raw,
    String fallbackTitle,
  ) {
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
    if (normalized.isEmpty) return const [];

    final safeFallback =
        fallbackTitle.trim().isEmpty ? 'Nội dung sách' : fallbackTitle.trim();
    final lines = normalized.split('\n');
    final chapterHeadingRegex = RegExp(
      r'^(chương|chuong|chapter|phần|phan|part|hồi|hoi|mục|quyển)\s+([0-9ivxlcdm]+)\b.*$',
      caseSensitive: false,
    );

    final sections = <({String title, List<String> lines})>[];
    String currentTitle = safeFallback;
    var currentLines = <String>[];
    bool foundChapterMarker = false;

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty &&
          trimmed.length <= 100 &&
          chapterHeadingRegex.hasMatch(trimmed)) {
        if (currentLines.any((l) => l.trim().isNotEmpty)) {
          sections.add((title: currentTitle, lines: currentLines));
        }
        currentTitle = trimmed;
        currentLines = <String>[];
        foundChapterMarker = true;
        continue;
      }
      currentLines.add(line);
    }
    if (currentLines.any((l) => l.trim().isNotEmpty) || foundChapterMarker) {
      sections.add((title: currentTitle, lines: currentLines));
    }

    if (foundChapterMarker && sections.isNotEmpty) {
      return sections
          .map((sec) => _plainLinesToChapter(sec.title, sec.lines))
          .where((c) => c.plainText.trim().isNotEmpty)
          .toList();
    }

    // Không có tiêu đề chương rõ ràng: gom thành các đoạn sạch và chia phần nếu văn bản rất dài
    final paragraphs = _splitPlainParagraphs(normalized);
    if (paragraphs.isEmpty) return const [];

    const int chunkCharTarget = 6500;
    if (normalized.length <= chunkCharTarget) {
      return [_paragraphsToChapter(safeFallback, paragraphs)];
    }

    final chapters = <BookChapterData>[];
    var bucket = <String>[];
    var bucketChars = 0;
    for (final p in paragraphs) {
      if (bucket.isNotEmpty && bucketChars + p.length > chunkCharTarget) {
        final idx = chapters.length + 1;
        chapters.add(_paragraphsToChapter('Phần $idx', bucket));
        bucket = <String>[];
        bucketChars = 0;
      }
      bucket.add(p);
      bucketChars += p.length;
    }
    if (bucket.isNotEmpty) {
      final idx = chapters.length + 1;
      chapters.add(_paragraphsToChapter('Phần $idx', bucket));
    }
    return chapters;
  }

  /// Dựng tài liệu HTML A4 dọc chuẩn in PDF theo đúng 4 nền đọc, bộ font, cỡ chữ, giãn dòng và lề ngang.
  static String buildStyledBookHtml({
    required List<BookChapterData> chapters,
    required BookReadingTheme theme,
    required BookFontFamily fontFamily,
    required double fontSize,
    required double lineHeight,
    required double horizontalMargin,
  }) {
    final safeFontSize = fontSize.clamp(13.0, 28.0).toDouble();
    final safeLineHeight = lineHeight.clamp(1.2, 2.2).toDouble();
    final safeMargin = horizontalMargin.clamp(20.0, 96.0).toDouble();
    final bgHex = theme.cssBackgroundHex;
    final textHex = theme.cssTextHex;
    final cssFont = fontFamily.cssFontFamily;
    final isDark = theme == BookReadingTheme.dark;
    final subtleBorder =
        isDark ? 'rgba(232,224,212,0.22)' : 'rgba(43,33,24,0.18)';
    final codeBg =
        isDark ? 'rgba(255,255,255,0.07)' : 'rgba(0,0,0,0.045)';

    final bodyBuf = StringBuffer();
    for (int i = 0; i < chapters.length; i++) {
      final ch = chapters[i];
      final breakClass = i > 0 ? ' chapter-break' : '';
      final headingTag = ch.level <= 0 ? 'h1' : (ch.level == 1 ? 'h2' : 'h3');
      bodyBuf.writeln('<section class="book-chapter$breakClass">');
      if (ch.title.trim().isNotEmpty && !_bodyStartsWithHeading(ch.htmlBody, ch.title)) {
        bodyBuf.writeln(
          '<$headingTag class="book-chapter-title">${_escapeHtml(ch.title.trim())}</$headingTag>',
        );
      }
      bodyBuf.writeln(ch.htmlBody);
      bodyBuf.writeln('</section>');
    }

    return '''<!DOCTYPE html>
<html lang="vi">
<head>
<meta charset="utf-8"/>
<style>
  @page {
    size: A4 portrait;
    margin: 44px ${safeMargin.toStringAsFixed(0)}px 48px ${safeMargin.toStringAsFixed(0)}px;
  }
  * {
    box-sizing: border-box;
    -webkit-print-color-adjust: exact !important;
    print-color-adjust: exact !important;
  }
  html, body {
    margin: 0;
    padding: 0;
    background-color: $bgHex !important;
    color: $textHex !important;
    font-family: $cssFont;
    font-size: ${safeFontSize.toStringAsFixed(1)}pt;
    line-height: ${safeLineHeight.toStringAsFixed(2)};
    text-align: justify;
    overflow-wrap: break-word;
    word-wrap: break-word;
  }
  body * {
    color: $textHex !important;
    background-color: transparent !important;
    font-family: inherit !important;
  }
  .book-chapter {
    margin: 0;
    padding: 0;
  }
  .chapter-break {
    page-break-before: always;
    break-before: page;
  }
  h1, h2, h3, h4, h5, h6, .book-chapter-title {
    text-align: left;
    line-height: 1.3;
    page-break-after: avoid;
    break-after: avoid;
    margin-top: 0.4em;
    margin-bottom: 0.65em;
    font-weight: 700;
  }
  h1, .book-chapter-title {
    font-size: 1.42em;
    padding-bottom: 0.25em;
    border-bottom: 1px solid $subtleBorder;
  }
  h2 { font-size: 1.24em; }
  h3 { font-size: 1.10em; }
  p {
    margin-top: 0;
    margin-bottom: 0.72em;
    orphans: 3;
    widows: 3;
  }
  blockquote {
    margin: 0.9em 0;
    padding: 0.45em 0.95em;
    border-left: 3px solid $subtleBorder;
    font-style: italic;
    opacity: 0.92;
  }
  ul, ol {
    margin: 0.5em 0 0.8em 0;
    padding-left: 1.45em;
  }
  li {
    margin-bottom: 0.3em;
  }
  pre {
    margin: 0.8em 0;
    padding: 0.7em 0.9em;
    border-radius: 6px;
    background-color: $codeBg !important;
    border: 1px solid $subtleBorder;
    white-space: pre-wrap;
    font-family: 'Courier New', monospace !important;
    font-size: 0.88em;
    line-height: 1.45;
  }
  code {
    background-color: $codeBg !important;
    padding: 0.08em 0.3em;
    border-radius: 4px;
    font-family: 'Courier New', monospace !important;
    font-size: 0.9em;
  }
  hr {
    border: none;
    border-top: 1px solid $subtleBorder;
    margin: 1.2em 0;
  }
  img {
    max-width: 100%;
    height: auto;
    display: block;
    margin: 0.8em auto;
  }
</style>
</head>
<body>
$bodyBuf
</body>
</html>''';
  }

  static ({
    List<BookTocEntry> toc,
    List<String> pageTexts,
    List<String> pageTitles,
  }) _mapChaptersToPages({
    required List<BookChapterData> chapters,
    required int pageCount,
  }) {
    if (pageCount <= 0) {
      return (toc: const [], pageTexts: const [], pageTitles: const []);
    }

    final toc = <BookTocEntry>[];
    final pageTexts = List<String>.filled(pageCount, '');
    final pageTitles = List<String>.generate(pageCount, (i) => 'Trang ${i + 1}');

    if (chapters.isEmpty) {
      return (toc: toc, pageTexts: pageTexts, pageTitles: pageTitles);
    }

    // Phân bổ tỷ lệ số trang tương ứng với độ dài văn bản của mỗi chương
    final weights = chapters
        .map((c) => c.plainText.length.clamp(220, 500000).toInt())
        .toList();
    final totalWeight = weights.fold<int>(0, (sum, w) => sum + w);

    final startPages = List<int>.filled(chapters.length, 0);
    int cumulative = 0;
    for (int i = 0; i < chapters.length; i++) {
      if (i == 0) {
        startPages[i] = 0;
      } else {
        int rawStart =
            ((cumulative / totalWeight) * pageCount).round().clamp(0, pageCount - 1).toInt();
        if (pageCount >= chapters.length) {
          final minStart = startPages[i - 1] + 1;
          final maxStart = pageCount - (chapters.length - i);
          rawStart = rawStart.clamp(minStart, maxStart).toInt();
        } else {
          rawStart = rawStart.clamp(startPages[i - 1], pageCount - 1).toInt();
        }
        startPages[i] = rawStart;
      }
      cumulative += weights[i];
      toc.add(
        BookTocEntry(
          title: chapters[i].title,
          pageIndex: startPages[i],
          level: chapters[i].level,
        ),
      );
    }

    for (int i = 0; i < chapters.length; i++) {
      final start = startPages[i];
      final int endExclusive = (i + 1 < chapters.length)
          ? (startPages[i + 1] > start ? startPages[i + 1] : start + 1)
          : pageCount;
      final clampedEnd = endExclusive.clamp(start + 1, pageCount).toInt();
      final span = clampedEnd - start;
      final chunks = _splitTextIntoChunks(chapters[i].plainText, span);
      for (int offset = 0; offset < span; offset++) {
        final pageIdx = start + offset;
        final chunk = offset < chunks.length ? chunks[offset] : '';
        if (pageTexts[pageIdx].isEmpty) {
          pageTexts[pageIdx] = chunk;
        } else if (chunk.isNotEmpty) {
          pageTexts[pageIdx] = '${pageTexts[pageIdx]}\n\n$chunk';
        }
        pageTitles[pageIdx] = chapters[i].title.trim().isNotEmpty
            ? chapters[i].title.trim()
            : 'Trang ${pageIdx + 1}';
      }
    }

    return (toc: toc, pageTexts: pageTexts, pageTitles: pageTitles);
  }

  static List<String> _splitTextIntoChunks(String text, int chunkCount) {
    final cleaned = text.trim();
    if (chunkCount <= 1) return [cleaned];
    if (cleaned.isEmpty) return List<String>.filled(chunkCount, '');

    final result = <String>[];
    int cursor = 0;
    final totalLen = cleaned.length;
    for (int i = 0; i < chunkCount; i++) {
      if (cursor >= totalLen) {
        result.add('');
        continue;
      }
      if (i == chunkCount - 1) {
        result.add(cleaned.substring(cursor).trim());
        break;
      }
      final remainingChunks = chunkCount - i;
      final targetLen = ((totalLen - cursor) / remainingChunks).round();
      var cut = (cursor + targetLen).clamp(cursor + 1, totalLen).toInt();
      if (cut < totalLen) {
        final searchStart = (cut - 140).clamp(cursor + 1, cut).toInt();
        final searchEnd = (cut + 140).clamp(cut, totalLen).toInt();
        final window = cleaned.substring(searchStart, searchEnd);
        final paraBreak = window.indexOf('\n\n');
        if (paraBreak >= 0) {
          cut = searchStart + paraBreak + 2;
        } else {
          final sentenceBreak = window.lastIndexOf(RegExp(r'[.!?…]\s'));
          if (sentenceBreak >= 0) {
            cut = searchStart + sentenceBreak + 2;
          } else {
            final spaceBreak = window.lastIndexOf(' ');
            if (spaceBreak >= 0) {
              cut = searchStart + spaceBreak + 1;
            }
          }
        }
      }
      result.add(cleaned.substring(cursor, cut).trim());
      cursor = cut;
    }
    return result;
  }

  static String _sanitizeEpubHtml(String rawHtml) {
    var html = rawHtml;
    // Lấy phần <body>...</body> nếu tồn tại
    final bodyMatch = RegExp(
      r'<body\b[^>]*>([\s\S]*?)</body>',
      caseSensitive: false,
    ).firstMatch(html);
    if (bodyMatch != null) {
      html = bodyMatch.group(1) ?? '';
    }

    // Xóa triệt để XML header, doctype, head, style, script, link stylesheet và comment
    html = html
        .replaceAll(RegExp(r'<\?xml[\s\S]*?\?>', caseSensitive: false), '')
        .replaceAll(RegExp(r'<!DOCTYPE[^>]*>', caseSensitive: false), '')
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .replaceAll(
          RegExp(r'<head\b[^>]*>[\s\S]*?</head>', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'<link\b[^>]*>', caseSensitive: false), '');

    // Gỡ bỏ các thuộc tính màu/CSS nội tuyến có thể phá vỡ 4 nền đọc của ChemNote
    html = html
        .replaceAll(
          RegExp(r'''\s+style\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)''', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'''\s+color\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)''', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'''\s+bgcolor\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)''', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'''\s+background\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)''', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'''\s+face\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)''', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'''\s+class\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)''', caseSensitive: false),
          '',
        );

    // Gỡ thẻ <img> dùng đường dẫn tương đối không nạp được trong HTML bộ nhớ (giữ lại data: URI)
    html = html.replaceAllMapped(
      RegExp(r'<img\b[^>]*>', caseSensitive: false),
      (m) {
        final tag = m.group(0) ?? '';
        return RegExp(r'''src\s*=\s*["']data:''', caseSensitive: false)
                .hasMatch(tag)
            ? tag
            : '';
      },
    );

    return html.trim();
  }

  static String _htmlToPlainText(String html) {
    var text = html
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(
          RegExp(
            r'</(?:p|div|h[1-6]|li|blockquote|tr|section|article)>',
            caseSensitive: false,
          ),
          '\n\n',
        )
        .replaceAll(RegExp(r'<[^>]+>'), ' ');
    text = _decodeHtmlEntities(text);
    text = text.replaceAll(RegExp(r'[ \t\u00A0]+'), ' ');
    text = text.replaceAll(RegExp(r' *\n *'), '\n');
    text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return text.trim();
  }

  static void _parseNcxToc(
    String ncxXml,
    String baseDir,
    Map<String, ({String title, int level})> out,
  ) {
    final navPointRegex = RegExp(
      r'<navPoint\b[^>]*>([\s\S]*?)</navPoint>',
      caseSensitive: false,
    );
    for (final m in navPointRegex.allMatches(ncxXml)) {
      final block = m.group(1) ?? '';
      final labelMatch = RegExp(
        r'<text\b[^>]*>([\s\S]*?)</text>',
        caseSensitive: false,
      ).firstMatch(block);
      final srcMatch = RegExp(
        r'''<content\b[^>]*src\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      ).firstMatch(block);
      if (labelMatch == null || srcMatch == null) continue;
      final label = _decodeHtmlEntities(
        (labelMatch.group(1) ?? '').replaceAll(RegExp(r'<[^>]+>'), '').trim(),
      );
      final rawHref = (srcMatch.group(1) ?? '').split('#').first.trim();
      if (label.isEmpty || rawHref.isEmpty) continue;
      final resolved = _resolveRelativePath(baseDir, rawHref).toLowerCase();
      out.putIfAbsent(resolved, () => (title: label, level: 0));
    }
  }

  static void _parseNavToc(
    String navXhtml,
    String baseDir,
    Map<String, ({String title, int level})> out,
  ) {
    final navMatch = RegExp(
      r'''<nav\b[^>]*epub:type\s*=\s*["'][^"']*toc[^"']*["'][^>]*>([\s\S]*?)</nav>''',
      caseSensitive: false,
    ).firstMatch(navXhtml);
    final scope = navMatch?.group(1) ?? navXhtml;
    final linkRegex = RegExp(
      r'''<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    );
    for (final m in linkRegex.allMatches(scope)) {
      final rawHref = (m.group(1) ?? '').split('#').first.trim();
      final label = _decodeHtmlEntities(
        (m.group(2) ?? '').replaceAll(RegExp(r'<[^>]+>'), '').trim(),
      );
      if (label.isEmpty || rawHref.isEmpty) continue;
      final resolved = _resolveRelativePath(baseDir, rawHref).toLowerCase();
      out.putIfAbsent(resolved, () => (title: label, level: 0));
    }
  }

  static String? _extractFirstHeading(String html) {
    final m = RegExp(
      r'<h[1-3]\b[^>]*>([\s\S]*?)</h[1-3]>',
      caseSensitive: false,
    ).firstMatch(html);
    if (m == null) return null;
    final cleaned = _decodeHtmlEntities(
      (m.group(1) ?? '').replaceAll(RegExp(r'<[^>]+>'), '').trim(),
    );
    return cleaned.isEmpty ? null : cleaned;
  }

  static bool _bodyStartsWithHeading(String htmlBody, String title) {
    final first = _extractFirstHeading(htmlBody);
    if (first == null) return false;
    return first.trim().toLowerCase() == title.trim().toLowerCase();
  }

  static String? _extractXmlTagText(String xml, List<String> tagNames) {
    for (final tag in tagNames) {
      final escaped = RegExp.escape(tag);
      final m = RegExp(
        '<$escaped\\b[^>]*>([\\s\\S]*?)</$escaped>',
        caseSensitive: false,
      ).firstMatch(xml);
      if (m != null) {
        final raw = (m.group(1) ?? '').replaceAll(RegExp(r'<[^>]+>'), '').trim();
        final decoded = _decodeHtmlEntities(raw).trim();
        if (decoded.isNotEmpty) return decoded;
      }
    }
    return null;
  }

  static String? _extractXmlAttr(String attrs, String name) {
    final escaped = RegExp.escape(name);
    final m = RegExp(
      '''\\b$escaped\\s*=\\s*(?:"([^"]*)"|'([^']*)')''',
      caseSensitive: false,
    ).firstMatch(attrs);
    return m?.group(1) ?? m?.group(2);
  }

  static BookChapterData _plainLinesToChapter(
    String title,
    List<String> lines,
  ) {
    final joined = lines.join('\n').trim();
    final paragraphs = _splitPlainParagraphs(joined);
    return _paragraphsToChapter(title, paragraphs);
  }

  static List<String> _splitPlainParagraphs(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const [];
    final hasDoubleBreak = trimmed.contains(RegExp(r'\n\s*\n'));
    final rawBlocks = hasDoubleBreak
        ? trimmed.split(RegExp(r'\n\s*\n+'))
        : trimmed.split('\n');
    return rawBlocks
        .map((b) => b.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((b) => b.isNotEmpty)
        .toList();
  }

  static BookChapterData _paragraphsToChapter(
    String title,
    List<String> paragraphs,
  ) {
    final htmlBuf = StringBuffer();
    for (final p in paragraphs) {
      htmlBuf.writeln('<p>${_escapeHtml(p)}</p>');
    }
    return BookChapterData(
      title: title,
      htmlBody: htmlBuf.toString().trim(),
      plainText: paragraphs.join('\n\n'),
      level: 0,
    );
  }

  static String _renderInlineMarkdown(String text) {
    var out = _escapeHtml(text);
    // [label](url) -> label
    out = out.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
      (m) => m.group(1) ?? '',
    );
    // `code`
    out = out.replaceAllMapped(
      RegExp(r'`([^`]+)`'),
      (m) => '<code>${m.group(1)}</code>',
    );
    // **bold** or __bold__
    out = out.replaceAllMapped(
      RegExp(r'\*\*([^*]+)\*\*|__([^_]+)__'),
      (m) => '<strong>${m.group(1) ?? m.group(2)}</strong>',
    );
    // *italic* or _italic_
    out = out.replaceAllMapped(
      RegExp(r'(?<!\*)\*([^*]+)\*(?!\*)|(?<!_)_([^_]+)_(?!_)'),
      (m) => '<em>${m.group(1) ?? m.group(2)}</em>',
    );
    return out;
  }

  static String _stripInlineMarkdown(String text) {
    return text
        .replaceAllMapped(RegExp(r'\[([^\]]+)\]\(([^)]+)\)'), (m) => m.group(1) ?? '')
        .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1) ?? '')
        .replaceAllMapped(
          RegExp(r'\*\*([^*]+)\*\*|__([^_]+)__'),
          (m) => m.group(1) ?? m.group(2) ?? '',
        )
        .replaceAllMapped(
          RegExp(r'(?<!\*)\*([^*]+)\*(?!\*)|(?<!_)_([^_]+)_(?!_)'),
          (m) => m.group(1) ?? m.group(2) ?? '',
        )
        .trim();
  }

  static String _escapeHtml(String raw) {
    return raw
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  static String _decodeHtmlEntities(String input) {
    var out = input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&mdash;', '—')
        .replaceAll('&ndash;', '–')
        .replaceAll('&hellip;', '…')
        .replaceAll('&ldquo;', '“')
        .replaceAll('&rdquo;', '”')
        .replaceAll('&lsquo;', '‘')
        .replaceAll('&rsquo;', '’');

    out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '', radix: 16);
      if (code == null || code <= 0 || code > 0x10FFFF) return m.group(0) ?? '';
      return String.fromCharCode(code);
    });
    out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      if (code == null || code <= 0 || code > 0x10FFFF) return m.group(0) ?? '';
      return String.fromCharCode(code);
    });
    return out;
  }

  static String _normalizeArchivePath(String raw) {
    var path = raw.replaceAll('\\', '/').trim();
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    final parts = <String>[];
    for (final segment in path.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(segment);
      }
    }
    return parts.join('/');
  }

  static String _dirname(String path) {
    final norm = _normalizeArchivePath(path);
    final idx = norm.lastIndexOf('/');
    return idx < 0 ? '' : norm.substring(0, idx);
  }

  static String _resolveRelativePath(String baseDir, String relativeHref) {
    final cleanHref = relativeHref.split('#').first.split('?').first.trim();
    if (baseDir.isEmpty) return _normalizeArchivePath(cleanHref);
    return _normalizeArchivePath('$baseDir/$cleanHref');
  }

  /// Giải mã và phân tích chuẩn tệp `.mobi` / `.prc` (PalmDB + PalmDOC LZ77 + MOBI + EXTH) thuần Dart:
  /// - Hỗ trợ không nén (`1`) và nén PalmDOC LZ77 (`2`), báo lỗi rõ ràng cho HUFF/CDIC (`17480`) và DRM (`encryptionType != 0`).
  /// - Tự động gỡ dữ liệu phụ trợ cuối bản ghi (`extraDataFlags`) trước khi giải nén LZ77.
  /// - Đọc metadata tiêu đề & tác giả từ MOBI header (`fullName`) và EXTH (`100` Author, `503` Updated Title).
  /// - Gỡ sạch CSS/màu nội tuyến, `<font>`, `<mbp:*>` và tách chương theo `<mbp:pagebreak/>` hoặc thẻ tiêu đề `<h1>`–`<h3>`.
  static ({
    String? title,
    String? author,
    List<BookChapterData> chapters,
  }) parseMobiBytes(Uint8List bytes) {
    if (bytes.length < 78) {
      throw const PdfImportException(
        'Tệp MOBI không hợp lệ hoặc bị hỏng (header PalmDB quá ngắn).',
      );
    }

    final fileBd = ByteData.sublistView(bytes);
    final int numRecords = fileBd.getUint16(76, Endian.big);
    if (numRecords < 2 || bytes.length < 78 + numRecords * 8) {
      throw const PdfImportException(
        'Tệp MOBI không hợp lệ: bảng bản ghi PalmDB bị thiếu hoặc lỗi.',
      );
    }

    final pdbNameBytes = <int>[];
    for (int i = 0; i < 32; i++) {
      final b = bytes[i];
      if (b == 0) break;
      pdbNameBytes.add(b);
    }
    final pdbName = _decodeWin1252(pdbNameBytes).replaceAll('_', ' ').trim();

    final recordOffsets = List<int>.filled(numRecords, 0);
    for (int i = 0; i < numRecords; i++) {
      recordOffsets[i] = fileBd.getUint32(78 + i * 8, Endian.big);
    }

    Uint8List sliceRecord(int index) {
      final start = recordOffsets[index];
      final end = (index + 1 < numRecords) ? recordOffsets[index + 1] : bytes.length;
      if (start < 0 || end < start || end > bytes.length) {
        return Uint8List(0);
      }
      return Uint8List.sublistView(bytes, start, end);
    }

    final rec0 = sliceRecord(0);
    if (rec0.length < 16) {
      throw const PdfImportException(
        'Tệp MOBI không hợp lệ: thiếu header PalmDOC (Record 0).',
      );
    }

    final rec0Bd = ByteData.sublistView(rec0);
    final int compression = rec0Bd.getUint16(0, Endian.big);
    final int textLength = rec0Bd.getUint32(4, Endian.big);
    final int rawTextRecordCount = rec0Bd.getUint16(8, Endian.big);
    final int encryptionType = rec0Bd.getUint16(12, Endian.big);

    if (encryptionType != 0) {
      throw const PdfImportException(
        'Tệp MOBI được bảo vệ bản quyền (DRM) nên không thể mở trong ChemNote.',
      );
    }
    if (compression == 17480) {
      throw const PdfImportException(
        'Tệp MOBI dùng chuẩn nén HUFF/CDIC hiện chưa được hỗ trợ. Vui lòng chuyển sang EPUB hoặc MOBI chuẩn PalmDOC.',
      );
    }
    if (compression != 1 && compression != 2) {
      throw PdfImportException(
        'Định dạng nén MOBI không được hỗ trợ (mã nén: $compression).',
      );
    }

    int textEncoding = 1252;
    int extraDataFlags = 0;
    String? mobiTitle = pdbName.isNotEmpty ? pdbName : null;
    String? mobiAuthor;

    final bool hasMobiMagic = rec0.length >= 24 &&
        rec0[16] == 0x4D && // M
        rec0[17] == 0x4F && // O
        rec0[18] == 0x42 && // B
        rec0[19] == 0x49; // I

    if (hasMobiMagic) {
      final int mobiHeaderLength = rec0Bd.getUint32(20, Endian.big);
      if (mobiHeaderLength >= 16 && rec0.length >= 32) {
        textEncoding = rec0Bd.getUint32(28, Endian.big);
      }
      if (mobiHeaderLength >= 76 && rec0.length >= 92) {
        final int fullNameOffset = rec0Bd.getUint32(84, Endian.big);
        final int fullNameLength = rec0Bd.getUint32(88, Endian.big);
        if (fullNameLength > 0 &&
            fullNameOffset >= 0 &&
            fullNameOffset + fullNameLength <= rec0.length) {
          final decodedName = _decodeMobiTextBytes(
            Uint8List.sublistView(
              rec0,
              fullNameOffset,
              fullNameOffset + fullNameLength,
            ),
            textEncoding,
          ).replaceAll('\u0000', '').trim();
          if (decodedName.isNotEmpty) {
            mobiTitle = decodedName;
          }
        }
      }
      if (mobiHeaderLength >= 228 && rec0.length >= 244) {
        extraDataFlags = rec0Bd.getUint16(242, Endian.big);
      }

      if (mobiHeaderLength >= 116 && rec0.length >= 132) {
        final int exthFlags = rec0Bd.getUint32(128, Endian.big);
        final int exthStart = 16 + mobiHeaderLength;
        if ((exthFlags & 0x40) != 0 &&
            exthStart + 12 <= rec0.length &&
            rec0[exthStart] == 0x45 && // E
            rec0[exthStart + 1] == 0x58 && // X
            rec0[exthStart + 2] == 0x54 && // T
            rec0[exthStart + 3] == 0x48) {
          // H
          final int exthLength = rec0Bd.getUint32(exthStart + 4, Endian.big);
          final int exthCount = rec0Bd.getUint32(exthStart + 8, Endian.big);
          final int exthLimit = (exthStart + exthLength)
              .clamp(exthStart + 12, rec0.length)
              .toInt();
          int pos = exthStart + 12;
          final authors = <String>[];
          for (int i = 0; i < exthCount && pos + 8 <= exthLimit; i++) {
            final int recType = rec0Bd.getUint32(pos, Endian.big);
            final int recLen = rec0Bd.getUint32(pos + 4, Endian.big);
            if (recLen < 8 || pos + recLen > exthLimit) break;
            if (recLen > 8 && (recType == 100 || recType == 503)) {
              final valBytes = Uint8List.sublistView(rec0, pos + 8, pos + recLen);
              final decoded = _decodeMobiTextBytes(valBytes, textEncoding)
                  .replaceAll('\u0000', '')
                  .trim();
              if (decoded.isNotEmpty) {
                if (recType == 100 && !authors.contains(decoded)) {
                  authors.add(decoded);
                } else if (recType == 503) {
                  mobiTitle = decoded;
                }
              }
            }
            pos += recLen;
          }
          if (authors.isNotEmpty) {
            mobiAuthor = authors.join(', ');
          }
        }
      }
    }

    final int textRecordCount =
        rawTextRecordCount.clamp(0, numRecords - 1).toInt();
    final decompressedBuilder = BytesBuilder(copy: false);
    for (int recIdx = 1; recIdx <= textRecordCount; recIdx++) {
      final rawRec = sliceRecord(recIdx);
      if (rawRec.isEmpty) continue;
      final stripped = extraDataFlags != 0
          ? _stripMobiExtraTrailingData(rawRec, extraDataFlags)
          : rawRec;
      if (stripped.isEmpty) continue;
      if (compression == 1) {
        decompressedBuilder.add(stripped);
      } else {
        decompressedBuilder.add(_decompressPalmDocLz77(stripped));
      }
    }

    var allTextBytes = decompressedBuilder.takeBytes();
    if (textLength > 0 && textLength < allTextBytes.length) {
      allTextBytes = Uint8List.sublistView(allTextBytes, 0, textLength);
    }

    final decodedHtml = _decodeMobiTextBytes(allTextBytes, textEncoding);
    final chapters = _splitMobiHtmlIntoChapters(
      decodedHtml,
      fallbackTitle: mobiTitle ?? 'Sách MOBI',
    );

    return (
      title: mobiTitle,
      author: mobiAuthor,
      chapters: chapters,
    );
  }

  static Uint8List _stripMobiExtraTrailingData(Uint8List record, int flags) {
    int end = record.length;
    int bitFlags = flags >> 1;
    while (bitFlags != 0 && end > 0) {
      if ((bitFlags & 1) != 0) {
        final trailingLen = _readBackwardVwi(record, end);
        if (trailingLen <= 0 || trailingLen > end) break;
        end -= trailingLen;
      }
      bitFlags >>= 1;
    }
    if ((flags & 1) != 0 && end > 0) {
      final overlapLen = (record[end - 1] & 0x03) + 1;
      end = (end - overlapLen).clamp(0, end).toInt();
    }
    if (end <= 0) return Uint8List(0);
    if (end == record.length) return record;
    return Uint8List.sublistView(record, 0, end);
  }

  static int _readBackwardVwi(Uint8List data, int endExclusive) {
    int value = 0;
    int shift = 0;
    int pos = endExclusive - 1;
    int count = 0;
    while (pos >= 0 && count < 4) {
      final b = data[pos];
      value |= (b & 0x7F) << shift;
      shift += 7;
      count++;
      pos--;
      if ((b & 0x80) != 0) break;
    }
    return value;
  }

  static Uint8List _decompressPalmDocLz77(Uint8List src) {
    final buf = <int>[];
    int i = 0;
    final len = src.length;
    while (i < len) {
      final b = src[i++];
      if (b == 0x00 || (b >= 0x09 && b <= 0x7F)) {
        buf.add(b);
      } else if (b >= 0x01 && b <= 0x08) {
        for (int k = 0; k < b && i < len; k++) {
          buf.add(src[i++]);
        }
      } else if (b >= 0x80 && b <= 0xBF) {
        if (i >= len) break;
        final next = src[i++];
        final pair = (b << 8) | next;
        final distance = (pair >> 3) & 0x7FF;
        final copyLen = (pair & 0x07) + 3;
        if (distance > 0 && distance <= buf.length) {
          for (int k = 0; k < copyLen; k++) {
            buf.add(buf[buf.length - distance]);
          }
        }
      } else {
        // 0xC0..0xFF: dấu cách (0x20) theo sau bởi ký tự (b ^ 0x80)
        buf.add(0x20);
        buf.add(b ^ 0x80);
      }
    }
    return Uint8List.fromList(buf);
  }

  static const List<int> _win1252ExtraTable = <int>[
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
  ];

  static String _decodeWin1252(List<int> bytes) {
    final codeUnits = List<int>.filled(bytes.length, 0);
    for (int i = 0; i < bytes.length; i++) {
      final b = bytes[i] & 0xFF;
      if (b >= 0x80 && b <= 0x9F) {
        codeUnits[i] = _win1252ExtraTable[b - 0x80];
      } else {
        codeUnits[i] = b;
      }
    }
    return String.fromCharCodes(codeUnits);
  }

  static String _decodeMobiTextBytes(Uint8List bytes, int textEncoding) {
    if (bytes.isEmpty) return '';
    if (textEncoding == 65001) {
      return utf8.decode(bytes, allowMalformed: true);
    }
    return _decodeWin1252(bytes);
  }

  static String _sanitizeMobiSectionHtml(String rawSection) {
    var html = rawSection
        .replaceAll(RegExp(r'</?mbp:[^>]*>', caseSensitive: false), '')
        .replaceAll(RegExp(r'</?font\b[^>]*>', caseSensitive: false), '')
        .replaceAll(
          RegExp(
            r'''\s+(?:filepos|recindex|mediarecindex|aid)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)''',
            caseSensitive: false,
          ),
          '',
        );
    return _sanitizeEpubHtml(html);
  }

  static List<BookChapterData> _splitMobiHtmlIntoChapters(
    String rawHtml, {
    required String fallbackTitle,
  }) {
    var working = rawHtml.trim();
    if (working.isEmpty) return const [];

    final bodyMatch = RegExp(
      r'<body\b[^>]*>([\s\S]*?)</body>',
      caseSensitive: false,
    ).firstMatch(working);
    if (bodyMatch != null) {
      working = bodyMatch.group(1) ?? working;
    }

    // Ưu tiên tách chương theo thẻ <mbp:pagebreak/> của chuẩn MOBI
    final pagebreakRegex = RegExp(
      r'<mbp:pagebreak\b[^>]*/?>',
      caseSensitive: false,
    );
    List<String> rawSections;
    if (pagebreakRegex.hasMatch(working)) {
      rawSections = working.split(pagebreakRegex);
    } else {
      // Nếu không có pagebreak, tách theo ranh giới tiêu đề <h1>–<h3>
      final headingSplit = working.split(
        RegExp(r'(?=<h[1-3]\b)', caseSensitive: false),
      );
      rawSections = headingSplit.length > 1 ? headingSplit : <String>[working];
    }

    final chapters = <BookChapterData>[];
    for (final rawSec in rawSections) {
      final cleanedHtml = _sanitizeMobiSectionHtml(rawSec);
      final plainText = _htmlToPlainText(cleanedHtml);
      if (plainText.trim().isEmpty) continue;

      final heading = _extractFirstHeading(cleanedHtml);
      final title = (heading != null && heading.trim().isNotEmpty)
          ? heading.trim()
          : (rawSections.length == 1
              ? fallbackTitle
              : 'Chương ${chapters.length + 1}');
      final bool looksHtml = RegExp(r'<[a-zA-Z][^>]*>').hasMatch(cleanedHtml);
      final finalHtml = looksHtml
          ? cleanedHtml
          : _paragraphsToChapter(title, _splitPlainParagraphs(plainText)).htmlBody;

      chapters.add(
        BookChapterData(
          title: title,
          htmlBody: finalHtml,
          plainText: plainText,
          level: 0,
        ),
      );
    }

    // Fallback tách đoạn nếu cả sách chỉ có 1 khối rất dài không có pagebreak/heading
    if (chapters.length == 1 && chapters.first.plainText.length > 8000) {
      final chunked = parsePlainText(chapters.first.plainText, fallbackTitle);
      if (chunked.length > 1) {
        return chunked;
      }
    }

    return chapters;
  }

  static String _detectFormat(String fileName) {
    final lower = fileName.trim().toLowerCase();
    if (lower.endsWith('.epub')) return 'epub';
    if (lower.endsWith('.mobi') || lower.endsWith('.prc')) return 'mobi';
    if (lower.endsWith('.md') || lower.endsWith('.markdown')) return 'md';
    return 'txt';
  }

  static String _stripExtension(String fileName) {
    final base = fileName.split('/').last.split('\\').last.trim();
    final dotIdx = base.lastIndexOf('.');
    final stripped = dotIdx > 0 ? base.substring(0, dotIdx) : base;
    return stripped.trim().isEmpty ? 'Sách mới' : stripped.trim();
  }
}
