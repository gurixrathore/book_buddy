import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'heading_locator.dart';
import 'image_locator.dart';
import 'list_text.dart';
import 'style_locator.dart';
import 'parsed_book_models.dart';

class TxtHtmlParser {
  const TxtHtmlParser._();

  static final RegExp _gutenbergStart = RegExp(
    r'\*\*\*\s*START OF (?:THE|THIS) PROJECT GUTENBERG EBOOK[^*]*\*\*\*',
    caseSensitive: false,
  );

  static final RegExp _gutenbergEnd = RegExp(
    r'\*\*\*\s*END OF (?:THE|THIS) PROJECT GUTENBERG EBOOK[^*]*\*\*\*',
    caseSensitive: false,
  );

  static final RegExp _chapterHeadingPattern = RegExp(
    r'^(?:(?:chapter|book|part|act|stave|letter|volume|section)\s+(?:[ivxlcdm\d]+|[a-z\-]+)(?:[\.:\s—\-].*)?|prologue|epilogue|[ivxlcdm]{1,7}\.?)$',
    caseSensitive: false,
  );

  static String stripGutenbergBoilerplate(String input) {
    var result = input;
    final startMatch = _gutenbergStart.firstMatch(result);
    if (startMatch != null) {
      result = result.substring(startMatch.end);
    }
    final endMatch = _gutenbergEnd.firstMatch(result);
    if (endMatch != null) {
      result = result.substring(0, endMatch.start);
    }
    return result.trim();
  }

  static ParsedVirtualBook parsePlainText(String rawText) {
    final cleaned = stripGutenbergBoilerplate(
      rawText.replaceAll('\r\n', '\n').replaceAll('\r', '\n'),
    );
    final lines = cleaned.split('\n');

    final drafts = <RawChapterDraft>[];
    var currentTitle = 'Opening';
    final buffer = StringBuffer();

    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trim();
      final prevBlank = i == 0 || lines[i - 1].trim().isEmpty;
      final isHeading =
          prevBlank &&
          trimmed.isNotEmpty &&
          trimmed.length <= 90 &&
          _chapterHeadingPattern.hasMatch(trimmed);

      if (isHeading) {
        final accumulated = buffer.toString().trim();
        // Avoid splitting dense TOC lines that have virtually no body text
        if (accumulated.length >= 160) {
          drafts.add(RawChapterDraft(title: currentTitle, text: accumulated));
          buffer.clear();
          currentTitle = _prettifyHeading(trimmed);
          continue;
        } else if (accumulated.isEmpty && drafts.isEmpty) {
          currentTitle = _prettifyHeading(trimmed);
          continue;
        }
      }

      buffer.writeln(lines[i]);
    }

    final trailing = buffer.toString().trim();
    if (trailing.isNotEmpty) {
      drafts.add(RawChapterDraft(title: currentTitle, text: trailing));
    }

    if (drafts.length <= 1 && cleaned.length > 22000) {
      return ParsedVirtualBook.fromDrafts(
        VirtualCopyFormat.txt,
        _chunkLongText(cleaned),
      );
    }

    return ParsedVirtualBook.fromDrafts(VirtualCopyFormat.txt, drafts);
  }

  static ParsedVirtualBook parseHtml(
    String rawHtml, {
    VirtualCopyFormat format = VirtualCopyFormat.html,
  }) {
    final doc = html_parser.parse(rawHtml);
    for (final selector in const ['script', 'style', 'noscript', 'head']) {
      for (final el in doc.querySelectorAll(selector)) {
        el.remove();
      }
    }

    final body = doc.body;
    if (body == null) {
      return parsePlainText(rawHtml);
    }

    final drafts = <RawChapterDraft>[];
    var currentTitle =
        doc.querySelector('title')?.text.trim().isNotEmpty == true
        ? doc.querySelector('title')!.text.trim()
        : 'Opening';
    final buffer = CountingBuffer();
    final lists = ListTextWriter(buffer);
    var hints = <HeadingHint>[];
    var marks = <StyleMark>[];

    void walk(dom.Node node) {
      if (node is dom.Element) {
        final tag = node.localName?.toLowerCase() ?? '';
        lists.open(node);
        if (tag == 'h1' || tag == 'h2' || tag == 'h3') {
          final headingText = node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          final shouldSplit =
              headingText.isNotEmpty &&
              headingText.length <= 120 &&
              (tag == 'h1' ||
                  tag == 'h2' ||
                  _chapterHeadingPattern.hasMatch(headingText));
          if (shouldSplit) {
            final accumulated = stripGutenbergBoilerplate(
              buffer.toString(),
            ).trim();
            if (accumulated.length >= 160) {
              drafts.add(
                RawChapterDraft(
                  title: currentTitle,
                  text: accumulated,
                  headingHints: hints,
                  styleMarks: _marksForKept(
                    buffer.toString(),
                    accumulated,
                    marks,
                  ),
                ),
              );
              hints = [];
              marks = [];
              buffer.clear();
              currentTitle = headingText;
              return;
            } else if (accumulated.isEmpty) {
              currentTitle = headingText;
              return;
            }
          }
        }
        // A heading that didn't start a chapter is a section inside it.
        final sectionLevel = _sectionLevels[tag];
        if (sectionLevel != null) {
          final headingText = node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          if (headingText.isNotEmpty) {
            hints.add(HeadingHint(headingText, sectionLevel));
          }
        }

        const blockTags = {
          'p',
          'div',
          'section',
          'article',
          'blockquote',
          'li',
          'pre',
          'h1',
          'h2',
          'h3',
          'h4',
          'h5',
          'h6',
        };
        final styled = htmlStyleKinds(tag, node.attributes['style']);
        final styleStart = buffer.nonSpace;
        for (final child in node.nodes) {
          walk(child);
        }
        for (final kind in styled) {
          if (buffer.nonSpace > styleStart) {
            marks.add(StyleMark(kind, styleStart, buffer.nonSpace));
          }
        }
        if (blockTags.contains(tag)) {
          buffer.write('\n\n');
          lists.closeBlock(node);
        } else if (tag == 'br') {
          buffer.write('\n');
        }
      } else if (node is dom.Text) {
        final collapsed = node.text.replaceAll(RegExp(r'[ \t\n\r]+'), ' ');
        lists.text(collapsed);
      }
    }

    walk(body);

    final trailing = stripGutenbergBoilerplate(buffer.toString()).trim();
    if (trailing.isNotEmpty) {
      drafts.add(
        RawChapterDraft(
          title: currentTitle,
          text: trailing,
          headingHints: hints,
          styleMarks: _marksForKept(buffer.toString(), trailing, marks),
        ),
      );
    }

    if (drafts.isEmpty) {
      return parsePlainText(body.text);
    }
    if (drafts.length == 1) {
      final plainAttempt = parsePlainText(drafts.first.text);
      if (plainAttempt.chapters.length > 1) {
        return ParsedVirtualBook(
          format: format,
          chapters: plainAttempt.chapters,
          totalCharLength: plainAttempt.totalCharLength,
          totalWords: plainAttempt.totalWords,
        );
      }
    }

    return ParsedVirtualBook.fromDrafts(format, drafts);
  }

  /// Extracts clean readable text from a single XHTML chapter inside an EPUB.
  ///
  /// With [image], each `<img>` (or SVG `<image>`) whose source it turns
  /// into a hint is marked in the text with an [imageMarker].
  static ({
    String? detectedHeading,
    String text,
    List<HeadingHint> hints,
    List<ImageHint> images,
    List<StyleMark> styles,
  })
  extractXhtmlChapterText(
    String rawXhtml, {
    ImageHint? Function(String src, String? alt)? image,
  }) {
    final doc = html_parser.parse(rawXhtml);
    for (final selector in const ['script', 'style', 'noscript', 'head']) {
      for (final el in doc.querySelectorAll(selector)) {
        el.remove();
      }
    }
    String? heading;
    for (final h in doc.querySelectorAll('h1, h2, h3')) {
      final candidate = h.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (candidate.isNotEmpty) {
        heading = candidate;
        break;
      }
    }

    // Every heading after the chapter's own title is a section, one level
    // per heading tag below the title's.
    final hints = <HeadingHint>[];
    int? titleTag;
    for (final h in doc.querySelectorAll('h1, h2, h3, h4, h5, h6')) {
      final text = h.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isEmpty) continue;
      final tag = int.parse(h.localName!.substring(1));
      if (titleTag == null) {
        titleTag = tag;
        continue;
      }
      hints.add(HeadingHint(text, (tag - titleTag).clamp(1, maxHeadingLevel)));
    }

    final body = doc.body;
    if (body == null) {
      return (
        detectedHeading: heading,
        text: '',
        hints: hints,
        images: const <ImageHint>[],
        styles: const <StyleMark>[],
      );
    }

    final buffer = CountingBuffer();
    final lists = ListTextWriter(buffer);
    final images = <ImageHint>[];
    final styles = <StyleMark>[];
    void extract(dom.Node node) {
      if (node is dom.Element) {
        final tag = node.localName?.toLowerCase() ?? '';
        lists.open(node);
        if (image != null && (tag == 'img' || tag == 'image')) {
          final src =
              node.attributes['src'] ??
              node.attributes['xlink:href'] ??
              node.attributes['href'];
          final hint = src == null
              ? null
              : image(src, node.attributes['alt']?.trim());
          if (hint != null) {
            images.add(hint);
            buffer.write(imageMarker);
          }
        }
        final styled = htmlStyleKinds(tag, node.attributes['style']);
        final styleStart = buffer.nonSpace;
        for (final child in node.nodes) {
          extract(child);
        }
        for (final kind in styled) {
          if (buffer.nonSpace > styleStart) {
            styles.add(StyleMark(kind, styleStart, buffer.nonSpace));
          }
        }
        if (const {
          'p',
          'div',
          'blockquote',
          'li',
          'h1',
          'h2',
          'h3',
          'h4',
          'h5',
          'h6',
          'section',
        }.contains(tag)) {
          buffer.write('\n\n');
          lists.closeBlock(node);
        } else if (tag == 'br') {
          buffer.write('\n');
        }
      } else if (node is dom.Text) {
        lists.text(node.text.replaceAll(RegExp(r'[ \t\r\n]+'), ' '));
      }
    }

    extract(body);
    return (
      detectedHeading: heading,
      text: ParsedVirtualBook.normalizeExtractedText(buffer.toString()),
      hints: hints,
      images: images,
      styles: styles,
    );
  }

  /// [marks] counted in [raw], for [kept]: what's left of [raw] once
  /// Project Gutenberg's header and footer are cut off and it's trimmed.
  static List<StyleMark> _marksForKept(
    String raw,
    String kept,
    List<StyleMark> marks,
  ) {
    if (marks.isEmpty || kept.isEmpty) return const [];
    final at = raw.indexOf(kept.substring(0, kept.length.clamp(0, 80)));
    if (at < 0) return const [];
    final skipped = countNonSpace(raw.substring(0, at));
    final total = countNonSpace(kept);
    return [
      for (final m in marks)
        if (m.end - skipped > 0 && m.start - skipped < total)
          StyleMark(
            m.kind,
            (m.start - skipped).clamp(0, total),
            (m.end - skipped).clamp(0, total),
          ),
    ];
  }

  static List<RawChapterDraft> _chunkLongText(String text) {
    final paragraphs = text.split(RegExp(r'\n\s*\n'));
    final drafts = <RawChapterDraft>[];
    final buf = StringBuffer();
    var idx = 1;

    for (final para in paragraphs) {
      if (buf.length > 14000 && para.trim().isNotEmpty) {
        drafts.add(RawChapterDraft(title: 'Section $idx', text: buf.toString()));
        buf.clear();
        idx++;
      }
      buf.writeln(para);
      buf.writeln();
    }
    if (buf.toString().trim().isNotEmpty) {
      drafts.add(RawChapterDraft(title: 'Section $idx', text: buf.toString()));
    }
    return drafts;
  }

  /// Section level for headings inside an HTML chapter (h1/h2 normally
  /// start chapters).
  static const _sectionLevels = {
    'h1': 1,
    'h2': 1,
    'h3': 1,
    'h4': 2,
    'h5': 3,
    'h6': 4,
  };

  static String _prettifyHeading(String raw) {
    return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}
