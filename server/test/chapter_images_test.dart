import 'dart:io';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:test/test.dart';

import 'fixtures/virtual_book_fixtures.dart';

/// Pictures inside chapters: PDF figures and EPUB images.
void main() {
  const hint = ImageHint(source: {'kind': 'test'});

  group('placeImages', () {
    test('an image goes before the paragraph that follows it, and the text '
        'is as if there were no image', () {
      const raw =
          'First paragraph.\n\n$imageMarker\n\nSecond paragraph.\n\n'
          'Third $imageMarker paragraph.\n\nFourth.';
      final placed = placeImages(raw, const [
        hint,
        hint,
      ], ParsedVirtualBook.normalizeExtractedText);
      expect(
        placed.text,
        'First paragraph.\n\nSecond paragraph.\n\nThird  paragraph.\n\nFourth.',
      );
      final at = [for (final i in placed.images) i.offset];
      expect(placed.text.substring(at[0]), startsWith('Second paragraph.'));
      // Mid-paragraph: moved to the next paragraph.
      expect(placed.text.substring(at[1]), 'Fourth.');
      expect(placed.images.first.anchorKey, 'secondparagraph');
    });

    test('an image at the very end sits at the end of the chapter', () {
      final placed = placeImages(
        'Only paragraph.\n\n$imageMarker',
        const [hint],
        ParsedVirtualBook.normalizeExtractedText,
      );
      expect(placed.text, 'Only paragraph.');
      expect(placed.images.single.offset, placed.text.length);
      expect(placed.images.single.anchorKey, '');
    });

    test('relocates images in text that changed since', () {
      final placed = placeImages(
        'Intro.\n\n${imageMarker}Figure 1-1. A map.\n\nAfter.',
        const [hint],
        ParsedVirtualBook.normalizeExtractedText,
      );
      const stored =
          'Intro, cleaned differently.\n\nFigure 1‑1. A map!\n\nAfter.';
      final moved = relocateImages(stored, placed.images);
      expect(stored.substring(moved.single.offset), startsWith('Figure 1‑1.'));
      expect(relocateImages('Nothing like it.', placed.images), isEmpty);
    });

    test('reads PNG, GIF and JPEG sizes', () {
      expect(imageSize(fakePng(640, 480)), (width: 640, height: 480));
      expect(
        imageSize([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x20, 0x01, 0x10, 0, 0]),
        (width: 288, height: 16),
      );
      final jpeg = [
        0xFF, 0xD8, //
        0xFF, 0xE0, 0, 4, 0, 0, // APP0, skipped
        0xFF, 0xC0, 0, 11, 8, 0x01, 0x2C, 0x01, 0x90, 3, 0, 0, 0,
      ];
      expect(imageSize(jpeg), (width: 400, height: 300));
      expect(imageSize([1, 2, 3]), isNull);
    });
  });

  group('PDF figures', () {
    PdfLine line(String text, double y, {double x = 72, double w = 360}) =>
        PdfLine(text: text, xMin: x, yMin: y, xMax: x + w, yMax: y + 12);
    const prose =
        'Body text that runs right across the column and goes on for a '
        'while, as paragraphs do.';

    PdfPageLayout page(List<PdfBlock> blocks) =>
        PdfPageLayout(width: 504, height: 661.5, blocks: blocks);

    test('the gap between the text above and the caption is the figure, '
        'labels included', () {
      final cleaner = PdfLayoutCleaner([
        page([
          PdfBlock([line(prose, 80), line(prose, 94), line(prose, 108)]),
          // Diagram labels inside the drawing.
          PdfBlock([line('Leader', 160, x: 100, w: 40)]),
          PdfBlock([line('Follower', 200, x: 250, w: 50)]),
          PdfBlock([line('Replication', 240, x: 160, w: 60)]),
          PdfBlock([
            line('Figure 5-1. Leader-based replication.', 300, w: 220),
          ]),
          PdfBlock([line(prose, 330), line(prose, 344)]),
        ]),
      ]);
      final figure = cleaner.figuresForPages(1, 1).single;
      expect(figure.page, 1);
      // From under the paragraph (ends at 120) to over the caption (300).
      expect(figure.y, closeTo(124, 0.01));
      expect(figure.y + figure.height, closeTo(296, 0.01));
      expect(figure.x, lessThanOrEqualTo(72));
      final text = cleaner.textForPages(1, 1);
      expect(text, contains('\n\n${imageMarker}Figure 5-1.'));
      expect(text, isNot(contains('Leader\n')));
    });

    test('long labels in small type are part of the figure, not text '
        'above it', () {
      PdfLine small(String text, double y, {double x = 100}) =>
          PdfLine(text: text, xMin: x, yMin: y, xMax: x + 300, yMax: y + 8);
      final cleaner = PdfLayoutCleaner([
        page([
          PdfBlock([line(prose, 80), line(prose, 94), line(prose, 108)]),
          // A note inside the diagram: sentence-length, but small.
          PdfBlock([
            small('conflict: can’t change title from A to C, because', 150),
            small('title is now B, so the second write is rejected', 158),
          ]),
          PdfBlock([small('69 69 69 69 74 31 31 31 31 29 30 30 31 31', 200)]),
          PdfBlock([
            line(
              'Figure 5-7. A write conflict between two leaders.',
              300,
              w: 260,
            ),
          ]),
          PdfBlock([line(prose, 330), line(prose, 344)]),
        ]),
      ]);
      final figure = cleaner.figuresForPages(1, 1).single;
      // From under the paragraph (ends at 120), labels included.
      expect(figure.y, closeTo(124, 0.01));
      final text = cleaner.textForPages(1, 1);
      expect(text, isNot(contains('rejected')));
      expect(text, isNot(contains('69 69')));
    });

    test('text inside a figure stays out of the reading text, even when it '
        'looks like a sentence or a footnote', () {
      PdfLine small(String text, double y, double x) =>
          PdfLine(text: text, xMin: x, yMin: y, xMax: x + 90, yMax: y + 7);
      final cleaner = PdfLayoutCleaner([
        page([
          // Plenty of body text, so 12pt is the body size.
          for (var i = 0; i < 4; i++) PdfBlock([line(prose, 60.0 + i * 14)]),
          PdfBlock([line('Read requests', 300, x: 100, w: 70)]),
          // A five-word label in small type, low on the page.
          PdfBlock([small('first check if data is cached', 320, 100)]),
          PdfBlock([small('Apply updates to search index', 400, 260)]),
          PdfBlock([
            line('Figure 1-1. One possible architecture.', 470, w: 240),
          ]),
          PdfBlock([line(prose, 500), line(prose, 514)]),
          // A real footnote, below the figure.
          PdfBlock([
            small('1. A footnote that explains a little more.', 600, 72),
          ]),
        ]),
      ]);
      final figure = cleaner.figuresForPages(1, 1).single;
      expect(figure.y, lessThan(300));
      final text = cleaner.textForPages(1, 1);
      expect(text, isNot(contains('Read requests')));
      expect(text, isNot(contains('first check if data is cached')));
      expect(text, isNot(contains('Apply updates')));
      expect(text, contains('Figure 1-1.'));
      expect(text, contains('A footnote that explains'));
    });

    test('a caption above its figure looks below; tables and tiny gaps are '
        'not pictures', () {
      final cleaner = PdfLayoutCleaner([
        page([
          PdfBlock([line(prose, 80), line(prose, 94)]),
          PdfBlock([line('Figure 2-1. Caption on top.', 120, w: 200)]),
          PdfBlock([line(prose, 260), line(prose, 274)]),
          PdfBlock([line('Table 2-1. A table.', 300, w: 150)]),
          PdfBlock([line(prose, 320), line(prose, 334)]),
          PdfBlock([line('Figure 2-2. Squeezed.', 360, w: 150)]),
          PdfBlock([line(prose, 380), line(prose, 394)]),
        ]),
      ]);
      final figure = cleaner.figuresForPages(1, 1).single;
      expect(figure.y, closeTo(136, 0.01));
      expect(figure.y + figure.height, closeTo(256, 0.01));
      final text = cleaner.textForPages(1, 1);
      expect(imageMarker.allMatches(text), hasLength(1));
    });

    test('figures become chapter images before their captions', () {
      final parsed = PdfParser.fromLayout(
        [
          page([
            PdfBlock([line('Chapter 1. Maps', 60, w: 200)]),
            PdfBlock([line(prose, 80), line(prose, 94)]),
            PdfBlock([line('Figure 1-1. The valley.', 300, w: 150)]),
          ]),
          page([
            PdfBlock([line('Chapter 2. Rivers', 60, w: 200)]),
            PdfBlock([line(prose, 80), line(prose, 94)]),
          ]),
        ],
        [
          PdfOutlineItem(title: 'Chapter 1. Maps', page: 1),
          PdfOutlineItem(title: 'Chapter 2. Rivers', page: 2),
        ],
      );
      final ch = parsed.chapters.first;
      expect(ch.extractedText, isNot(contains(imageMarker)));
      final image = ch.images.single;
      expect(
        ch.extractedText.substring(image.offset),
        startsWith('Figure 1-1. The valley.'),
      );
      expect(image.source['kind'], 'pdf');
      expect(image.source['page'], 1);
      expect(image.width, greaterThan(300));
      expect(parsed.chapters.last.images, isEmpty);
    });
  });

  test('EPUB images are placed and sized; decorations are left out', () async {
    final parsed = EpubParser.parseBytes(buildEpub(withImages: true));
    final ch = parsed.chapters.first;
    final image = ch.images.single;
    expect(image.source, {'kind': 'epub', 'path': 'OEBPS/images/map.png'});
    expect((image.width, image.height), (600, 400));
    expect(image.alt, 'A map of the valley');
    // After the title and the first paragraph: before "The miller read".
    expect(
      ch.extractedText.substring(image.offset),
      startsWith('The miller read the letter twice'),
    );
    expect(ch.extractedText, isNot(contains(imageMarker)));
    // Same text as the book without pictures.
    expect(
      ch.extractedText,
      EpubParser.parseBytes(buildEpub()).chapters.first.extractedText,
    );
  });

  test(
    'the image service reads EPUB pictures out once and keeps them',
    () async {
      final dir = await Directory.systemTemp.createTemp('bb_images_');
      addTearDown(() => dir.delete(recursive: true));
      final book = File('${dir.path}/virtual_copy.epub');
      await book.writeAsBytes(buildEpub(withImages: true));
      final image = EpubParser.parseBytes(
        await book.readAsBytes(),
      ).chapters.first.images.single;

      final service = ChapterImageService();
      final made = await service.imageFile(book.path, image);
      expect(made!.contentType, 'image/png');
      expect(await made.file.readAsBytes(), fakePng(600, 400));
      expect(made.file.parent.path, '${dir.path}/images');
      expect(
        ChapterImageService.cacheName({
          'kind': 'pdf',
          'page': 3,
          'x': 67.9,
          'y': 120.2,
          'w': 368,
          'h': 90.6,
        }),
        'pdf_p3_68_120_368_91.png',
      );
      expect(
        await service.imageFile('${dir.path}/missing.epub', image),
        isNull,
      );
    },
  );

  test('spoiler-safe slices only include pictures before the bookmark', () {
    const text = 'Opening.\n\nFigure 1. Map.\n\nBody.\n\nFigure 2. River.';
    final chapter = VirtualChapter(
      id: 'c',
      userId: 'u',
      virtualCopyId: 'v',
      chapterIndex: 0,
      title: 'One',
      startCharOffset: 100,
      endCharOffset: 100 + text.length,
      wordCount: 8,
      extractedText: text,
      images: [
        ChapterImage(index: 0, startCharOffset: 100 + text.indexOf('Figure 1')),
        ChapterImage(index: 1, startCharOffset: 100 + text.indexOf('Figure 2')),
        ChapterImage(index: 2, startCharOffset: 100 + text.length),
      ],
    );
    final cut = 100 + text.indexOf('Body.') + 5;
    final slice = BookmarkPositionResolver.sliceChapter(
      chapter,
      spoilerSafe: true,
      maxCharOffset: cut,
    );
    expect(slice.images.map((i) => i.index), [0]);
    final full = BookmarkPositionResolver.sliceChapter(
      chapter,
      spoilerSafe: false,
    );
    expect(full.images.map((i) => i.index), [0, 1, 2]);
    final back = ChapterContentSlice.fromJson(full.toJson());
    expect(back.images.last.startCharOffset, 100 + text.length);
  });
}
