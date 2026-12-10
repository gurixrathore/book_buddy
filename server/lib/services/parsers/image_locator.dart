/// Places a chapter's images between its paragraphs.
///
/// Parsers mark where each image sits by putting [imageMarker] into the
/// chapter text they build, and list the images in the same order as
/// [ImageHint]s. [placeImages] takes the markers out again and records,
/// for each image, the offset of the paragraph it comes before. The
/// chapter text itself ends up exactly as it would without images, so
/// character offsets used by highlights, bookmarks and summaries stay
/// valid.
library;

import 'heading_locator.dart' show headingKey;

/// Stands in for an image while a parser builds chapter text. A private
/// use character, so it never appears in a book's own text.
const imageMarker = '';

/// An image the parser found, in reading order.
class ImageHint {
  const ImageHint({required this.source, this.width, this.height, this.alt});

  /// Where to get the picture: `{'kind': 'pdf', 'page', 'x', 'y', 'w',
  /// 'h'}` (a region of a PDF page, in points) or `{'kind': 'epub',
  /// 'path'}` (a file inside the EPUB).
  final Map<String, dynamic> source;

  /// Natural size, when known, so the reader can make room before the
  /// picture has loaded.
  final double? width;
  final double? height;
  final String? alt;
}

/// An image placed in a chapter; [offset] is relative to the chapter text.
class LocatedImage {
  const LocatedImage({
    required this.offset,
    required this.anchorKey,
    required this.source,
    this.width,
    this.height,
    this.alt,
  });

  /// The image goes just before the paragraph starting here (or at the
  /// end of the chapter when this is the text's length).
  final int offset;

  /// The start of that paragraph's [headingKey], to find it again in text
  /// that a different parser version produced.
  final String anchorKey;
  final Map<String, dynamic> source;
  final double? width;
  final double? height;
  final String? alt;

  LocatedImage withOffset(int offset) => LocatedImage(
    offset: offset,
    anchorKey: anchorKey,
    source: source,
    width: width,
    height: height,
    alt: alt,
  );

  Map<String, dynamic> toJson() => {
    'offset': offset,
    'anchor': anchorKey,
    'source': source,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
    if (alt != null) 'alt': alt,
  };

  static LocatedImage fromJson(Map<String, dynamic> json) => LocatedImage(
    offset: json['offset'] as int,
    anchorKey: json['anchor'] as String? ?? '',
    source: (json['source'] as Map).cast<String, dynamic>(),
    width: (json['width'] as num?)?.toDouble(),
    height: (json['height'] as num?)?.toDouble(),
    alt: json['alt'] as String?,
  );
}

const _anchorKeyLength = 60;

/// Removes [imageMarker]s from [text] and matches them, in order, to
/// [hints]. [normalize] is applied to the text once the markers are gone
/// (it may only change whitespace).
({String text, List<LocatedImage> images}) placeImages(
  String text,
  List<ImageHint> hints,
  String Function(String) normalize,
) {
  if (!text.contains(imageMarker)) {
    return (text: normalize(text), images: const []);
  }
  // Count the non-space characters before each marker: whitespace
  // clean-up can't change that count.
  final before = <int>[];
  var nonSpace = 0;
  final plain = StringBuffer();
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    if (ch == imageMarker) {
      before.add(nonSpace);
      continue;
    }
    if (ch.trim().isNotEmpty) nonSpace += ch.length;
    plain.write(ch);
  }
  final cleaned = normalize(plain.toString());

  final images = <LocatedImage>[];
  var cursor = 0;
  var seen = 0;
  for (var i = 0; i < before.length && i < hints.length; i++) {
    // Walk to the first character after [before[i]] non-space ones.
    while (cursor < cleaned.length && seen < before[i]) {
      if (cleaned[cursor].trim().isNotEmpty) seen++;
      cursor++;
    }
    var at = cursor;
    while (at < cleaned.length && cleaned[at].trim().isEmpty) {
      at++;
    }
    final offset = _paragraphStartAtOrAfter(cleaned, at);
    final hint = hints[i];
    images.add(
      LocatedImage(
        offset: offset,
        anchorKey: _anchorKeyAt(cleaned, offset),
        source: hint.source,
        width: hint.width,
        height: hint.height,
        alt: hint.alt,
      ),
    );
  }
  return (text: cleaned, images: images);
}

/// [at] itself if a paragraph starts there, else the start of the next
/// paragraph (or the end of the text).
int _paragraphStartAtOrAfter(String text, int at) {
  if (at >= text.length) return text.length;
  // Only whitespace since the last paragraph break: a paragraph starts
  // here (some text indents paragraphs with a space).
  final previousBreak = text.lastIndexOf('\n\n', at);
  final lead = text.substring(previousBreak < 0 ? 0 : previousBreak + 2, at);
  if (lead.trim().isEmpty) return at;
  final next = text.indexOf('\n\n', at);
  if (next < 0) return text.length;
  var start = next;
  while (start < text.length && text[start].trim().isEmpty) {
    start++;
  }
  return start;
}

String _anchorKeyAt(String text, int offset) {
  if (offset >= text.length) return '';
  final end = text.indexOf('\n\n', offset);
  final key = headingKey(text.substring(offset, end < 0 ? text.length : end));
  return key.length > _anchorKeyLength
      ? key.substring(0, _anchorKeyLength)
      : key;
}

/// Finds [images] (placed in other text, in reading order) in [text], by
/// the paragraph each one comes before. Images whose paragraph isn't
/// found are left out.
List<LocatedImage> relocateImages(String text, List<LocatedImage> images) {
  if (images.isEmpty) return const [];
  final paragraphs = [
    for (final m in RegExp(r'[^\n](?:[^\n]|\n(?!\n))*').allMatches(text))
      if (m.group(0)!.trim().isNotEmpty)
        (
          start: m.start + (m.group(0)!.length - m.group(0)!.trimLeft().length),
          key: headingKey(m.group(0)!),
        ),
  ];
  final out = <LocatedImage>[];
  var next = 0;
  for (final image in images) {
    if (image.anchorKey.isEmpty) {
      out.add(image.withOffset(text.length));
      continue;
    }
    for (var j = next; j < paragraphs.length; j++) {
      if (paragraphs[j].key.startsWith(image.anchorKey)) {
        out.add(image.withOffset(paragraphs[j].start));
        // Two images can come before the same paragraph.
        next = j;
        break;
      }
    }
  }
  return out;
}

/// Width and height of a PNG, JPEG or GIF from its first bytes, or null.
({int width, int height})? imageSize(List<int> b) {
  int be16(int i) => (b[i] << 8) | b[i + 1];
  int be32(int i) => (be16(i) << 16) | be16(i + 2);
  if (b.length > 24 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E) {
    return (width: be32(16), height: be32(20));
  }
  if (b.length > 10 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    return (width: b[6] | (b[7] << 8), height: b[8] | (b[9] << 8));
  }
  if (b.length > 4 && b[0] == 0xFF && b[1] == 0xD8) {
    var i = 2;
    while (i + 9 < b.length) {
      if (b[i] != 0xFF) return null;
      final marker = b[i + 1];
      if (marker == 0xD8 || (marker >= 0xD0 && marker <= 0xD7)) {
        i += 2;
        continue;
      }
      final length = be16(i + 2);
      // Start-of-frame markers carry the size.
      if (marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC) {
        return (width: be16(i + 7), height: be16(i + 5));
      }
      i += 2 + length;
    }
  }
  return null;
}
