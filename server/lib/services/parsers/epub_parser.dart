import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'image_locator.dart';
import 'parsed_book_models.dart';
import 'txt_html_parser.dart';

class EpubParser {
  const EpubParser._();

  static ParsedVirtualBook parseBytes(List<int> bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final filesByPath = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (file.isFile) {
        filesByPath[_normalizeArchivePath(file.name)] = file;
      }
    }

    final containerFile = filesByPath['META-INF/container.xml'];
    if (containerFile == null) {
      throw const FormatException('Invalid EPUB: missing META-INF/container.xml');
    }

    final containerXml = XmlDocument.parse(_decodeUtf8(containerFile));
    final rootfileEl = containerXml
        .findAllElements('rootfile')
        .firstWhere(
          (el) => el.getAttribute('full-path') != null,
          orElse: () =>
              throw const FormatException('Invalid EPUB: missing OPF rootfile'),
        );
    final opfPath = _normalizeArchivePath(
      rootfileEl.getAttribute('full-path')!,
    );
    final opfDir = p.posix.dirname(opfPath) == '.'
        ? ''
        : p.posix.dirname(opfPath);

    final opfFile = filesByPath[opfPath];
    if (opfFile == null) {
      throw FormatException('Invalid EPUB: OPF file not found at $opfPath');
    }

    final opfXml = XmlDocument.parse(_decodeUtf8(opfFile));
    final manifestById =
        <String, ({String path, String mediaType, String properties})>{};
    for (final item in opfXml.findAllElements('item')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      if (id == null || href == null) continue;
      final cleanHref = Uri.decodeFull(href.split('#').first);
      final resolved = _normalizeArchivePath(
        opfDir.isEmpty ? cleanHref : p.posix.join(opfDir, cleanHref),
      );
      manifestById[id] = (
        path: resolved,
        mediaType: item.getAttribute('media-type') ?? '',
        properties: item.getAttribute('properties') ?? '',
      );
    }

    final tocLabelsByPath = _extractTocTitles(
      opfXml: opfXml,
      manifestById: manifestById,
      filesByPath: filesByPath,
    );

    final drafts = <RawChapterDraft>[];
    final spineItems = opfXml.findAllElements('itemref');

    for (final itemref in spineItems) {
      if (itemref.getAttribute('linear') == 'no') continue;
      final idref = itemref.getAttribute('idref');
      if (idref == null) continue;
      final manifestItem = manifestById[idref];
      if (manifestItem == null) continue;

      if (manifestItem.properties.split(' ').contains('nav')) continue;
      final archiveEntry = filesByPath[manifestItem.path];
      if (archiveEntry == null) continue;

      final rawXhtml = _decodeUtf8(archiveEntry);
      final chapterDir = p.posix.dirname(manifestItem.path);
      final extracted = TxtHtmlParser.extractXhtmlChapterText(
        rawXhtml,
        image: (src, alt) => _imageHint(
          filesByPath,
          _normalizeArchivePath(
            chapterDir == '.'
                ? Uri.decodeFull(src.split('#').first)
                : p.posix.join(chapterDir, Uri.decodeFull(src.split('#').first)),
          ),
          alt,
        ),
      );
      if (extracted.text.length < 30) continue;

      final title =
          tocLabelsByPath[manifestItem.path] ??
          extracted.detectedHeading ??
          'Chapter ${drafts.length + 1}';

      drafts.add(
        RawChapterDraft(
          title: title,
          text: extracted.text,
          headingHints: extracted.hints,
          imageHints: extracted.images,
          styleMarks: extracted.styles,
          sourcePath: manifestItem.path,
        ),
      );
    }

    return ParsedVirtualBook.fromDrafts(VirtualCopyFormat.epub, drafts);
  }

  static Map<String, String> _extractTocTitles({
    required XmlDocument opfXml,
    required Map<String, ({String path, String mediaType, String properties})>
        manifestById,
    required Map<String, ArchiveFile> filesByPath,
  }) {
    final titles = <String, String>{};

    // 1. EPUB 2 NCX TOC
    final ncxItem = manifestById.values
        .where((m) => m.mediaType.contains('dtbncx'))
        .firstOrNull;
    if (ncxItem != null && filesByPath.containsKey(ncxItem.path)) {
      try {
        final ncxDir = p.posix.dirname(ncxItem.path) == '.'
            ? ''
            : p.posix.dirname(ncxItem.path);
        final ncxXml = XmlDocument.parse(_decodeUtf8(filesByPath[ncxItem.path]!));
        for (final navPoint in ncxXml.findAllElements('navPoint')) {
          final label = navPoint
              .findAllElements('text')
              .firstOrNull
              ?.innerText
              .trim();
          final src = navPoint
              .findAllElements('content')
              .firstOrNull
              ?.getAttribute('src');
          if (label != null && label.isNotEmpty && src != null) {
            final cleanSrc = Uri.decodeFull(src.split('#').first);
            final targetPath = _normalizeArchivePath(
              ncxDir.isEmpty ? cleanSrc : p.posix.join(ncxDir, cleanSrc),
            );
            titles.putIfAbsent(targetPath, () => label);
          }
        }
      } catch (_) {
        // Ignore malformed NCX and fall back to XHTML headings
      }
    }

    // 2. EPUB 3 Nav Document
    final navItem = manifestById.values
        .where((m) => m.properties.split(' ').contains('nav'))
        .firstOrNull;
    if (navItem != null && filesByPath.containsKey(navItem.path)) {
      try {
        final navDir = p.posix.dirname(navItem.path) == '.'
            ? ''
            : p.posix.dirname(navItem.path);
        final navXml = XmlDocument.parse(_decodeUtf8(filesByPath[navItem.path]!));
        for (final anchor in navXml.findAllElements('a')) {
          final href = anchor.getAttribute('href');
          final label = anchor.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
          if (href != null && label.isNotEmpty) {
            final cleanSrc = Uri.decodeFull(href.split('#').first);
            if (cleanSrc.isEmpty) continue;
            final targetPath = _normalizeArchivePath(
              navDir.isEmpty ? cleanSrc : p.posix.join(navDir, cleanSrc),
            );
            titles.putIfAbsent(targetPath, () => label);
          }
        }
      } catch (_) {
        // Fall back to NCX / XHTML headings
      }
    }

    return titles;
  }

  /// Pictures smaller than this (either side, in pixels) are decoration:
  /// rules, bullets, spacers.
  static const _minImageSide = 48;

  /// An image hint for the EPUB file at [path], or null for files that
  /// aren't there, aren't PNG/JPEG/GIF (the reader can't show SVG), or are
  /// too small to be worth a place in the text.
  static ImageHint? _imageHint(
    Map<String, ArchiveFile> filesByPath,
    String path,
    String? alt,
  ) {
    final file = filesByPath[path];
    if (file == null ||
        !RegExp(r'\.(png|jpe?g|gif)$', caseSensitive: false).hasMatch(path)) {
      return null;
    }
    final content = file.content;
    final size = imageSize(
      content.length > 65536 ? content.sublist(0, 65536) : content,
    );
    if (size == null ||
        size.width < _minImageSide ||
        size.height < _minImageSide) {
      return null;
    }
    return ImageHint(
      source: {'kind': 'epub', 'path': path},
      width: size.width.toDouble(),
      height: size.height.toDouble(),
      alt: alt == null || alt.isEmpty ? null : alt,
    );
  }

  static String _decodeUtf8(ArchiveFile file) {
    final content = file.content;
    return utf8.decode(content, allowMalformed: true);
  }

  static String _normalizeArchivePath(String rawPath) {
    final normalized = p.posix.normalize(rawPath.replaceAll('\\', '/'));
    return normalized.startsWith('/') ? normalized.substring(1) : normalized;
  }
}
