import 'dart:convert';

import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'epub_parser.dart';
import 'parsed_book_models.dart';
import 'pdf_parser.dart';
import 'txt_html_parser.dart';

class VirtualBookParser {
  const VirtualBookParser._();

  static VirtualCopyFormat detectFormat({
    required List<int> bytes,
    String? fileNameOrUrl,
    String? contentType,
    VirtualCopyFormat? explicitFormat,
  }) {
    if (explicitFormat != null) return explicitFormat;

    // 1. Magic byte signatures
    if (bytes.length >= 5 &&
        bytes[0] == 0x25 && // %
        bytes[1] == 0x50 && // P
        bytes[2] == 0x44 && // D
        bytes[3] == 0x46 && // F
        bytes[4] == 0x2D) {
      return VirtualCopyFormat.pdf;
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 && // P
        bytes[1] == 0x4B && // K
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      return VirtualCopyFormat.epub;
    }

    // 2. File extension / URL path
    final lowerName = (fileNameOrUrl ?? '').split('?').first.toLowerCase();
    if (lowerName.endsWith('.epub') || lowerName.endsWith('.epub.images') || lowerName.endsWith('.epub.noimages')) {
      return VirtualCopyFormat.epub;
    }
    if (lowerName.endsWith('.pdf')) {
      return VirtualCopyFormat.pdf;
    }
    if (lowerName.endsWith('.html') || lowerName.endsWith('.htm') || lowerName.endsWith('.xhtml')) {
      return VirtualCopyFormat.html;
    }
    if (lowerName.endsWith('.txt')) {
      return VirtualCopyFormat.txt;
    }

    // 3. HTTP Content-Type
    final lowerMime = (contentType ?? '').toLowerCase();
    if (lowerMime.contains('epub')) return VirtualCopyFormat.epub;
    if (lowerMime.contains('pdf')) return VirtualCopyFormat.pdf;
    if (lowerMime.contains('html')) return VirtualCopyFormat.html;

    // 4. Sniff leading text for HTML tags
    final previewLen = bytes.length < 512 ? bytes.length : 512;
    final preview = utf8
        .decode(bytes.sublist(0, previewLen), allowMalformed: true)
        .trimLeft()
        .toLowerCase();
    if (preview.startsWith('<!doctype html') ||
        preview.startsWith('<html') ||
        preview.contains('<body')) {
      return VirtualCopyFormat.html;
    }

    return VirtualCopyFormat.txt;
  }

  static Future<ParsedVirtualBook> parse({
    required List<int> bytes,
    required VirtualCopyFormat format,
  }) async {
    switch (format) {
      case VirtualCopyFormat.epub:
        return EpubParser.parseBytes(bytes);
      case VirtualCopyFormat.pdf:
        return PdfParser.parse(bytes);
      case VirtualCopyFormat.html:
        final decoded = utf8.decode(bytes, allowMalformed: true);
        return TxtHtmlParser.parseHtml(decoded);
      case VirtualCopyFormat.txt:
        final decoded = utf8.decode(bytes, allowMalformed: true);
        return TxtHtmlParser.parsePlainText(decoded);
    }
  }
}
