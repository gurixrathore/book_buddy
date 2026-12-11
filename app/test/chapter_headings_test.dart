import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// Section headings in the chapter reader, and "Jump to section".
void main() {
  final now = DateTime.utc(2026, 12, 10);
  const millId = '33333333-3333-4333-8333-333333333333';

  // A long chapter: an opening, then three sections (one a sub-section).
  String body(String topic) => List.filled(
    8,
    'This paragraph is about $topic and keeps going for a good while so '
    'that the chapter is long enough to scroll.',
  ).join('\n\n');
  final sections = [
    ('Who Should Read this Book?', 1),
    ('Hardware faults', 2),
    ('Scope of this Book', 1),
  ];
  final buffer = StringBuffer(body('the opening'));
  final headings = <ChapterHeading>[];
  for (final (title, level) in sections) {
    buffer.write('\n\n');
    headings.add(
      ChapterHeading(
        title: title,
        level: level,
        startCharOffset: buffer.length,
        endCharOffset: buffer.length + title.length,
      ),
    );
    buffer
      ..write(title)
      ..write('\n\n')
      ..write(body(title.toLowerCase()));
  }
  final text = buffer.toString();
  final slice = ChapterContentSlice(
    chapterIndex: 0,
    title: 'About this Book',
    visibleText: text,
    isTruncatedAtBookmark: false,
    isLockedBeyondBookmark: false,
    startCharOffset: 0,
    visibleEndCharOffset: text.length,
    fullEndCharOffset: text.length,
    headings: headings,
  );

  Future<FakeBookBuddyApiClient> openReader(
    WidgetTester tester, {
    bool withHeadings = true,
  }) async {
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
    if (withHeadings) api.sliceOverrides[0] = slice;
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

  /// Styled runs of the chapter text, as (text, style).
  List<(String, TextStyle?)> runs(WidgetTester tester) {
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('chapter_text')),
        matching: find.byType(EditableText),
      ),
    );
    final span = editable.controller.buildTextSpan(
      context: tester.element(find.byKey(const Key('chapter_text'))),
      withComposing: false,
    );
    final out = <(String, TextStyle?)>[];
    span.visitChildren((s) {
      if (s is TextSpan && s.text != null) out.add((s.text!, s.style));
      return true;
    });
    return out;
  }

  double scrolled(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .ancestor(
              of: find.byKey(const Key('chapter_text')),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position
      .pixels;

  testWidgets('Section headings are set in heading type, by level', (
    tester,
  ) async {
    await openReader(tester);
    final styled = {for (final (t, s) in runs(tester)) t: s};
    final section = styled['Who Should Read this Book?'];
    final sub = styled['Hardware faults'];
    expect(section?.fontWeight, FontWeight.w800);
    expect(section?.fontSize, 22);
    expect(sub?.fontWeight, FontWeight.w700);
    expect(sub?.fontSize, 19.5);
    // The text itself is unchanged, so offsets still match the book.
    expect(runs(tester).map((r) => r.$1).join(), text);
  });

  testWidgets('Jump to section scrolls to the picked heading and marks it '
      'as current', (tester) async {
    await openReader(tester);
    expect(scrolled(tester), 0);

    await tester.tap(find.byKey(const Key('jump_to_section')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('section_list')), findsOneWidget);
    final last = Key('section_${headings.last.startCharOffset}');
    expect(find.byKey(last), findsOneWidget);
    // Sub-sections are indented further.
    final firstLeft = tester
        .getTopLeft(find.text('Who Should Read this Book?').last)
        .dx;
    final subLeft = tester.getTopLeft(find.text('Hardware faults').last).dx;
    expect(subLeft, greaterThan(firstLeft));

    await tester.tap(find.byKey(last));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('section_list')), findsNothing);
    expect(scrolled(tester), greaterThan(500));

    await tester.tap(find.byKey(const Key('jump_to_section')));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(find.byKey(last)).selected, isTrue);
    expect(
      tester
          .widget<ListTile>(
            find.byKey(Key('section_${headings.first.startCharOffset}')),
          )
          .selected,
      isFalse,
    );
  });

  testWidgets('Jump to section is greyed out for a chapter without '
      'headings, keeping its place', (tester) async {
    await openReader(tester, withHeadings: false);
    expect(find.byKey(const Key('chapter_notes_button')), findsOneWidget);
    final button = tester.widget<IconButton>(
      find.byKey(const Key('jump_to_section')),
    );
    expect(button.onPressed, isNull);
  });
}
