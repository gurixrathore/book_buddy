import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// In-memory fixture builders for Milestone 4 parser & alignment tests.
/// Generated in code (instead of checked-in binaries) so the expected
/// chapter text is visible right next to the assertions.

const chapterOneBody =
    'It was a bright cold day in the valley and the river ran fast. '
    'Mara walked down to the old mill carrying a lantern and a letter. '
    'She had promised her brother she would deliver it before nightfall.\n\n'
    'The miller read the letter twice and folded it into his coat. '
    'He said nothing, but his hands were shaking as he lit the stove.';

const chapterTwoBody =
    'Morning came grey and quiet over the hills beyond the mill. '
    'Mara found the lantern still burning on the windowsill. '
    'The miller was gone and the door to the cellar stood open.\n\n'
    'Down below she found a ledger filled with names she recognised. '
    'At the very bottom of the last page was her own name, freshly inked.';

const chapterThreeBody =
    'The secret ending: the miller was her long-lost father all along. '
    'Nobody in the valley had ever suspected the truth about the ledger. '
    'This sentence must never be shown before the reader gets here.';

String buildGutenbergTxt() {
  return '''
The Project Gutenberg eBook of The Valley Mill

This eBook is for the use of anyone anywhere in the United States.

*** START OF THE PROJECT GUTENBERG EBOOK THE VALLEY MILL ***

CHAPTER I. The Letter

$chapterOneBody

CHAPTER II. The Ledger

$chapterTwoBody

CHAPTER III. The Truth

$chapterThreeBody

*** END OF THE PROJECT GUTENBERG EBOOK THE VALLEY MILL ***

Section 1. General Terms of Use and Redistributing Project Gutenberg License.
''';
}

String buildHtmlBook() {
  String para(String body) =>
      body.split('\n\n').map((p) => '<p>$p</p>').join('\n');
  return '''
<!DOCTYPE html>
<html>
<head><title>The Valley Mill</title><style>p { margin: 0 }</style></head>
<body>
<h2>Chapter I. The Letter</h2>
${para(chapterOneBody)}
<h2>Chapter II. The Ledger</h2>
${para(chapterTwoBody)}
<h2>Chapter III. The Truth</h2>
${para(chapterThreeBody)}
<script>console.log("should be stripped");</script>
</body>
</html>
''';
}

/// The start of a PNG file of the given size: enough for its size to be
/// read, not for it to be drawn.
Uint8List fakePng(int width, int height) {
  int b(int v, int shift) => (v >> shift) & 0xFF;
  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52,
    b(width, 24), b(width, 16), b(width, 8), b(width, 0),
    b(height, 24), b(height, 16), b(height, 8), b(height, 0),
    8, 6, 0, 0, 0, 0, 0, 0, 0,
  ]);
}

/// With [withImages], chapter one has a map after its first paragraph
/// (`OEBPS/images/map.png`, 600x400) and a tiny decorative dot inline.
/// With [withStyles], chapter one sets "bright cold day" in italics and
/// "old mill" in bold.
Uint8List buildEpub({bool withImages = false, bool withStyles = false}) {
  String xhtml(
    String heading,
    String body, {
    bool images = false,
    bool styles = false,
  }) {
    final paras = body.split('\n\n').map((p) => '<p>$p</p>').toList();
    if (styles) {
      paras[0] = paras[0]
          .replaceFirst('bright cold day', '<em>bright cold day</em>')
          .replaceFirst('old mill', '<b>old mill</b>');
    }
    if (images) {
      paras.insert(
        1,
        '<p><img src="../images/map.png" alt="A map of the valley"/></p>',
      );
      paras[0] = paras[0].replaceFirst(
        '</p>',
        ' <img src="../images/dot.png"/></p>',
      );
    }
    return '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>$heading</title></head>
<body>
<h1>$heading</h1>
${paras.join('\n')}
</body>
</html>''';
  }

  const container = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

  const opf = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">valley-mill</dc:identifier>
    <dc:title>The Valley Mill</dc:title>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="c3" href="text/ch3.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="nav" linear="no"/>
    <itemref idref="c1"/>
    <itemref idref="c2"/>
    <itemref idref="c3"/>
  </spine>
</package>''';

  const nav = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body>
<nav epub:type="toc"><ol>
  <li><a href="text/ch1.xhtml">The Letter</a></li>
  <li><a href="text/ch2.xhtml">The Ledger</a></li>
  <li><a href="text/ch3.xhtml">The Truth</a></li>
</ol></nav>
</body>
</html>''';

  final archive = Archive()
    ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
    ..addFile(ArchiveFile.string('META-INF/container.xml', container))
    ..addFile(ArchiveFile.string('OEBPS/content.opf', opf))
    ..addFile(ArchiveFile.string('OEBPS/nav.xhtml', nav))
    ..addFile(
      ArchiveFile.string(
        'OEBPS/text/ch1.xhtml',
        xhtml(
          'Chapter One',
          chapterOneBody,
          images: withImages,
          styles: withStyles,
        ),
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'OEBPS/text/ch2.xhtml',
        xhtml('Chapter Two', chapterTwoBody),
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'OEBPS/text/ch3.xhtml',
        xhtml('Chapter Three', chapterThreeBody),
      ),
    );
  if (withImages) {
    archive
      ..addFile(ArchiveFile('OEBPS/images/map.png', 33, fakePng(600, 400)))
      ..addFile(ArchiveFile('OEBPS/images/dot.png', 33, fakePng(8, 8)));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// Minimal uncompressed PDF: one text line per page, [pages] pages.
Uint8List buildSimplePdf(List<String> pages) {
  final objects = <String>[];
  final pageCount = pages.length;
  // 1: catalog, 2: pages, 3: font, then (page, content) pairs
  final kids = <String>[];
  for (var i = 0; i < pageCount; i++) {
    kids.add('${4 + i * 2} 0 R');
  }
  objects.add('<< /Type /Catalog /Pages 2 0 R >>');
  objects.add('<< /Type /Pages /Kids [${kids.join(' ')}] /Count $pageCount >>');
  objects.add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
  for (var i = 0; i < pageCount; i++) {
    final escaped = pages[i]
        .replaceAll(r'\', r'\\')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)');
    final stream = 'BT /F1 12 Tf 72 720 Td ($escaped) Tj ET';
    objects.add(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
      '/Resources << /Font << /F1 3 0 R >> >> /Contents ${5 + i * 2} 0 R >>',
    );
    objects.add(
      '<< /Length ${stream.length} >>\nstream\n$stream\nendstream',
    );
  }

  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xrefOffset = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    out.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return Uint8List.fromList(latin1.encode(out.toString()));
}
