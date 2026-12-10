import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// Bulleted and numbered lists in the chapter reader.
void main() {
  final now = DateTime.utc(2026, 12, 10);
  const millId = '33333333-3333-4333-8333-333333333333';
  const start = 500;
  const text =
      'Data systems need to:\n\n'
      '• Store data so that it can be found again later (databases),\n\n'
      '• Remember the result of an expensive operation (caches),\n\n'
      '\t◦ which may be nested,\n\n'
      '\t\tand run to a second paragraph.\n\n'
      'The steps are:\n\n'
      '1. Take a snapshot.\n\n'
      '2. Copy it to the follower.\n\n'
      '1. Introduction\n\n'
      'Back to prose.';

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
    final headingAt = text.indexOf('1. Introduction');
    api.sliceOverrides[0] = ChapterContentSlice(
      chapterIndex: 0,
      title: 'Lists',
      visibleText: text,
      isTruncatedAtBookmark: false,
      isLockedBeyondBookmark: false,
      startCharOffset: start,
      visibleEndCharOffset: start + text.length,
      fullEndCharOffset: start + text.length,
      headings: [
        // A numbered heading is a heading, not a list item.
        ChapterHeading(
          title: '1. Introduction',
          level: 1,
          startCharOffset: start + headingAt,
          endCharOffset: start + headingAt + '1. Introduction'.length,
        ),
      ],
    );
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

  /// Every text block's text, its left edge and its top, in order.
  List<(String, double, double)> blocks(WidgetTester tester) {
    final found = find.byWidgetPredicate(
      (w) =>
          w is SelectableText &&
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('chapter_text'),
    );
    return [
      for (final e in found.evaluate())
        (
          (e.widget as SelectableText).textSpan!.toPlainText(),
          tester.getTopLeft(find.byWidget(e.widget)).dx,
          tester.getTopLeft(find.byWidget(e.widget)).dy,
        ),
    ];
  }

  testWidgets('List items are indented under their bullets and numbers, '
      'nested items further', (tester) async {
    await openReader(tester);
    final shown = blocks(tester);
    expect(shown.map((b) => b.$1), [
      'Data systems need to:',
      'Store data so that it can be found again later (databases),',
      'Remember the result of an expensive operation (caches),',
      'which may be nested,',
      'and run to a second paragraph.',
      'The steps are:',
      'Take a snapshot.',
      'Copy it to the follower.',
      '1. Introduction\n\nBack to prose.',
    ]);
    final prose = shown[0].$2;
    final item = shown[1].$2;
    final nested = shown[3].$2;
    expect(item, greaterThan(prose + 20));
    expect(shown[2].$2, item);
    expect(nested, greaterThan(item + 20));
    // The nested item's second paragraph lines up with its text.
    expect(shown[4].$2, nested);
    expect(shown[6].$2, item);
    expect(shown.last.$2, prose);

    final markers = find.byWidgetPredicate(
      (w) =>
          w is Text &&
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('list_marker_'),
    );
    expect(markers.evaluate().map((e) => (e.widget as Text).data), [
      '•',
      '•',
      '◦',
      '1.',
      '2.',
    ]);
    // Items sit closer together than paragraphs.
    // (One-line blocks, so the distance between tops is the gap plus a line.)
    final itemGap = shown[7].$3 - shown[6].$3;
    final paragraphGap = shown[6].$3 - shown[5].$3;
    expect(itemGap, lessThan(paragraphGap));
  });

  testWidgets('Highlighting inside a list item stores book offsets', (
    tester,
  ) async {
    final api = await openReader(tester);
    const target = 'expensive operation';
    final state = tester.state<EditableTextState>(
      find.descendant(
        of: find.byKey(const Key('chapter_text_2')),
        matching: find.byType(EditableText),
      ),
    );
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
  });
}
