import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// The book's bold, italic, underlined and code text in the reader.
void main() {
  final now = DateTime.utc(2026, 12, 10);
  const millId = '33333333-3333-4333-8333-333333333333';
  const start = 500;
  const text =
      'Caching is hard.\n\n'
      'A system must stay correct and keep working under adversity, '
      'run SELECT * FROM users, and be maintainable.';
  int at(String s) => start + text.indexOf(s);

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
    api.sliceOverrides[0] = ChapterContentSlice(
      chapterIndex: 0,
      title: 'Styles',
      visibleText: text,
      isTruncatedAtBookmark: false,
      isLockedBeyondBookmark: false,
      startCharOffset: start,
      visibleEndCharOffset: start + text.length,
      fullEndCharOffset: start + text.length,
      headings: [
        ChapterHeading(
          title: 'Caching is hard.',
          level: 1,
          startCharOffset: start,
          endCharOffset: at('Caching is hard.') + 16,
        ),
      ],
      styles: [
        // Overlaps the heading: the heading's own style wins.
        TextStyleRun(
          kind: TextStyleKind.italic,
          startCharOffset: start,
          endCharOffset: start + 7,
        ),
        TextStyleRun(
          kind: TextStyleKind.italic,
          startCharOffset: at('correct'),
          endCharOffset: at('correct') + 7,
        ),
        TextStyleRun(
          kind: TextStyleKind.bold,
          startCharOffset: at('adversity'),
          endCharOffset: at('adversity') + 9,
        ),
        TextStyleRun(
          kind: TextStyleKind.code,
          startCharOffset: at('SELECT'),
          endCharOffset: at('users') + 5,
        ),
        TextStyleRun(
          kind: TextStyleKind.underline,
          startCharOffset: at('maintainable'),
          endCharOffset: at('maintainable') + 12,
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

  /// Every piece of the chapter's text with the style it's drawn in.
  Map<String, TextStyle?> pieces(WidgetTester tester) {
    final out = <String, TextStyle?>{};
    for (final e
        in find.byWidgetPredicate((w) => w is SelectableText).evaluate()) {
      final root = (e.widget as SelectableText).textSpan!;
      root.visitChildren((span) {
        if (span is TextSpan && span.text != null) {
          out[span.text!] = root.style?.merge(span.style) ?? span.style;
        }
        return true;
      });
    }
    return out;
  }

  testWidgets('bold, italic, underlined and code text show as set', (
    tester,
  ) async {
    await openReader(tester);
    final p = pieces(tester);

    expect(p['correct']?.fontStyle, FontStyle.italic);
    expect(p['adversity']?.fontWeight, FontWeight.w700);
    expect(p['maintainable']?.decoration, TextDecoration.underline);
    expect(p['SELECT * FROM users']?.fontFamily, 'monospace');
    // Plain text around them stays plain.
    final plain = p[' and keep working under '];
    expect(plain?.fontStyle, isNot(FontStyle.italic));
    expect(plain?.fontWeight, isNot(FontWeight.w700));
    expect(plain?.fontFamily, isNot('monospace'));
    // The text itself is unchanged, so selection offsets still match.
    final all = find
        .byWidgetPredicate((w) => w is SelectableText)
        .evaluate()
        .map((e) => (e.widget as SelectableText).textSpan!.toPlainText())
        .join('\n\n');
    expect(all, text);
  });

  testWidgets('a heading keeps its own style over the book\'s', (tester) async {
    await openReader(tester);
    final p = pieces(tester);
    expect(p['Caching']?.fontWeight, FontWeight.w800);
    expect(p['Caching']?.fontStyle, isNot(FontStyle.italic));
  });
}
