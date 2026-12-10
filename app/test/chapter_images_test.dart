import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// Pictures in the chapter reader.
void main() {
  final now = DateTime.utc(2026, 12, 10);
  const millId = '33333333-3333-4333-8333-333333333333';
  const start = 1000;

  String body(String topic) => List.filled(
    6,
    'This paragraph is about $topic and keeps going for a good while so '
    'that the chapter is long enough to scroll.',
  ).join('\n\n');
  final text = [
    body('the opening'),
    'Figure 1-1. The valley from the hill.',
    body('the river'),
    'Rivers and Mills',
    body('the mill'),
  ].join('\n\n');
  final figureAt = text.indexOf('Figure 1-1.');
  final headingAt = text.indexOf('Rivers and Mills');
  final slice = ChapterContentSlice(
    chapterIndex: 0,
    title: 'The Valley',
    visibleText: text,
    isTruncatedAtBookmark: false,
    isLockedBeyondBookmark: false,
    startCharOffset: start,
    visibleEndCharOffset: start + text.length,
    fullEndCharOffset: start + text.length,
    headings: [
      ChapterHeading(
        title: 'Rivers and Mills',
        level: 1,
        startCharOffset: start + headingAt,
        endCharOffset: start + headingAt + 'Rivers and Mills'.length,
      ),
    ],
    images: [
      ChapterImage(
        index: 0,
        startCharOffset: start + figureAt,
        width: 368,
        height: 184,
      ),
      // A picture at the very end of the chapter.
      ChapterImage(
        index: 1,
        startCharOffset: start + text.length,
        width: 300,
        height: 300,
        alt: 'A map',
      ),
    ],
  );

  Future<FakeBookBuddyApiClient> openReader(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FakeBookBuddyApiClient([
      Book(
        id: millId,
        userId: UserAccount.localOwnerId,
        title: 'The Valley Mill',
        authors: const ['Mara Hart'],
        totalPages: 300,
        medium: BookMedium.physical,
        status: ReadingStatus.reading,
        createdAt: now,
        updatedAt: now,
        hasVirtualCopy: true,
      ),
    ]);
    api.copies[millId] = api.buildOverviewFor(millId);
    api.sliceOverrides[0] = slice;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    GoRouter.of(
      tester.element(find.byType(Scaffold).first),
    ).push('/books/$millId/chapters/0');
    await tester.pumpAndSettle();
    return api;
  }

  EditableTextState block(WidgetTester tester, String key) =>
      tester.state<EditableTextState>(
        find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(EditableText),
        ),
      );

  testWidgets('Pictures sit between the paragraphs, in the shape of the '
      'picture, and the text around them is unchanged', (tester) async {
    await openReader(tester);
    final first = block(tester, 'chapter_text').textEditingValue.text;
    final second = block(tester, 'chapter_text_1').textEditingValue.text;
    expect(first, text.substring(0, figureAt - 2));
    expect(second, text.substring(figureAt));
    expect(second, startsWith('Figure 1-1.'));

    final picture = find.byKey(const Key('chapter_image_0'));
    expect(
      tester.getTopLeft(picture).dy,
      greaterThan(
        tester.getBottomLeft(find.byKey(const Key('chapter_text'))).dy - 1,
      ),
    );
    expect(
      tester.getTopLeft(find.byKey(const Key('chapter_text_1'))).dy,
      greaterThan(tester.getBottomLeft(picture).dy - 1),
    );
    final shape = tester.getSize(
      find.descendant(of: picture, matching: find.byType(AspectRatio)),
    );
    expect(shape.width / shape.height, closeTo(2, 0.01));

    // The last picture comes after all the text.
    await tester.scrollUntilVisible(
      find.byKey(const Key('chapter_image_1')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      tester.getTopLeft(find.byKey(const Key('chapter_image_1'))).dy,
      greaterThan(
        tester.getBottomLeft(find.byKey(const Key('chapter_text_1'))).dy - 1,
      ),
    );
  });

  testWidgets('Highlighting after a picture stores book offsets', (
    tester,
  ) async {
    final api = await openReader(tester);
    const target = 'The valley from the hill';
    final state = block(tester, 'chapter_text_1');
    final at = state.textEditingValue.text.indexOf(target);
    state.userUpdateTextEditingValue(
      state.textEditingValue.copyWith(
        selection: TextSelection(
          baseOffset: at,
          extentOffset: at + target.length,
        ),
      ),
      SelectionChangedCause.longPress,
    );
    state.showToolbar();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Highlight'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer_save')));
    await tester.pumpAndSettle();

    final req = api.lastCreateAnnotation!;
    expect(req.highlightedText, target);
    expect(req.startCharOffset, start + text.indexOf(target));
    expect(req.endCharOffset, start + text.indexOf(target) + target.length);
  });

  testWidgets('Tapping a picture opens it full screen; Jump to section '
      'reaches headings after it', (tester) async {
    await openReader(tester);
    await tester.tap(find.byKey(const Key('chapter_image_0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('picture_viewer')), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('picture_viewer')), findsNothing);

    await tester.tap(find.byKey(const Key('jump_to_section')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('section_${start + headingAt}')));
    await tester.pumpAndSettle();
    final scrolled = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    expect(scrolled, greaterThan(800));
  });
}
