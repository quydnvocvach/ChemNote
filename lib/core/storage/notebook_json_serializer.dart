import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models/note_page.dart';
import '../models/notebook.dart';

TransferableTypedData _encodeSinglePageUtf8Transferable(NotePage page) {
  final bytes = Uint8List.fromList(utf8.encode(jsonEncode(page.toJson())));
  return TransferableTypedData.fromList([bytes]);
}

/// Per-page cached UTF-8 JSON streaming serializer for [Notebook].
///
/// Caches encoded UTF-8 bytes per immutable [NotePage] instance via an [Expando]
/// so saving a 100-page notebook after editing 1 page only serializes the 1
/// modified page and streams cached bytes for the remaining 99 pages without
/// deep-copying the full [Notebook] graph across isolates or triggering large
/// synchronous `utf8.encode` / Major GC stalls on the UI thread.
class NotebookJsonSerializer {
  NotebookJsonSerializer._();

  static final Expando<Uint8List> _pageUtf8Cache =
      Expando<Uint8List>('chemnote_page_utf8_json');
  static final Uint8List _commaBytes = Uint8List.fromList(const [0x2C]);
  static final Uint8List _suffixBytes = Uint8List.fromList(const [0x5D, 0x7D]);

  /// Returns whether [page] currently has cached UTF-8 JSON bytes.
  static bool isPageCached(NotePage page) => _pageUtf8Cache[page] != null;

  /// Encodes a single [NotePage] to UTF-8 JSON bytes, caching the result on
  /// the [NotePage] instance.
  static Future<Uint8List> encodePageUtf8(NotePage page) async {
    final cached = _pageUtf8Cache[page];
    if (cached != null) return cached;

    final bool shouldOffload = !kIsWeb &&
        (page.strokes.length >= 80 || page.imageElements.length >= 10);
    Uint8List bytes;
    if (shouldOffload) {
      try {
        final transferable =
            await Isolate.run(() => _encodeSinglePageUtf8Transferable(page));
        bytes = transferable.materialize().asUint8List();
      } catch (_) {
        bytes = Uint8List.fromList(utf8.encode(jsonEncode(page.toJson())));
      }
    } else {
      bytes = Uint8List.fromList(utf8.encode(jsonEncode(page.toJson())));
    }
    _pageUtf8Cache[page] = bytes;
    return bytes;
  }

  static Uint8List _encodeNotebookHeaderPrefix(Notebook notebook) {
    final meta = <String, dynamic>{
      'id': notebook.id,
      'title': notebook.title,
      'folderId': notebook.folderId,
      'coverStyle': notebook.coverStyle,
      'coverColorValue': notebook.coverColorValue,
      'defaultTemplate': notebook.defaultTemplate.name,
      'defaultPaperColor': notebook.defaultPaperColor.name,
      'defaultOrientationLandscape': notebook.defaultOrientationLandscape,
      'createdAt': notebook.createdAt.toIso8601String(),
      'updatedAt': notebook.updatedAt.toIso8601String(),
      'lastOpenedAt': notebook.lastOpenedAt?.toIso8601String(),
      'syncStatus': notebook.syncStatus.name,
      'driveFileId': notebook.driveFileId,
      'drivePdfFileId': notebook.drivePdfFileId,
      'isFavorite': notebook.isFavorite,
      'isLocked': notebook.isLocked,
      'pinCode': notebook.pinCode,
      'isTrashed': notebook.isTrashed,
      'trashedAt': notebook.trashedAt?.toIso8601String(),
      'isWhiteboard': notebook.isWhiteboard,
      'customCoverImagePath': notebook.customCoverImagePath,
      'useFirstPageAsCover': notebook.useFirstPageAsCover,
      'lastPageIndex': notebook.lastPageIndex,
      'lastScrollOffsetX': notebook.lastScrollOffsetX,
      'lastScrollOffsetY': notebook.lastScrollOffsetY,
      'lastZoomScale': notebook.lastZoomScale,
      'isBook': notebook.isBook,
      'bookAuthor': notebook.bookAuthor,
      'bookTotalPages': notebook.bookTotalPages,
    };
    final metaJson = jsonEncode(meta);
    return Uint8List.fromList(
      utf8.encode('${metaJson.substring(0, metaJson.length - 1)},"pages":['),
    );
  }

  /// Encodes a full [Notebook] to UTF-8 JSON bytes using per-page cached chunks.
  static Future<Uint8List> encodeNotebookUtf8Bytes(Notebook notebook) async {
    final prefix = _encodeNotebookHeaderPrefix(notebook);
    final builder = BytesBuilder(copy: false)..add(prefix);
    final pages = notebook.pages;
    for (int i = 0; i < pages.length; i++) {
      if (i > 0) {
        builder.add(_commaBytes);
      }
      builder.add(await encodePageUtf8(pages[i]));
    }
    builder.add(_suffixBytes);
    return builder.takeBytes();
  }

  /// Atomically streams [notebook] UTF-8 JSON bytes directly to [target] via a
  /// sibling `.tmp` file + rename using per-page cached chunks.
  static Future<void> writeNotebookAtomic(
    File target,
    Notebook notebook, {
    bool flush = true,
    int tmpSeq = 0,
  }) async {
    final prefix = _encodeNotebookHeaderPrefix(notebook);
    final pages = notebook.pages;
    final pageChunks = <Uint8List>[];
    for (int i = 0; i < pages.length; i++) {
      pageChunks.add(await encodePageUtf8(pages[i]));
    }

    final parent = target.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }

    Future<void> streamToFile(File dest) async {
      RandomAccessFile? raf;
      try {
        raf = await dest.open(mode: FileMode.write);
        await raf.writeFrom(prefix);
        for (int i = 0; i < pageChunks.length; i++) {
          if (i > 0) {
            await raf.writeFrom(_commaBytes);
          }
          await raf.writeFrom(pageChunks[i]);
        }
        await raf.writeFrom(_suffixBytes);
        if (flush) {
          await raf.flush();
        }
      } finally {
        await raf?.close();
      }
    }

    final tmp = File(
      '${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}.$tmpSeq',
    );
    try {
      await streamToFile(tmp);
      await tmp.rename(target.path);
    } catch (_) {
      try {
        await streamToFile(target);
      } finally {
        try {
          if (await tmp.exists()) {
            await tmp.delete();
          }
        } catch (_) {}
      }
    }
  }
}
