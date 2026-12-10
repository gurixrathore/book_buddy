import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// Milestone 5 widget tests: highlights, layered notes, auto-anchored
/// physical quotes, links, backlinks, search and "Add to shelf".
void main() {
  final now = DateTime.utc(2026, 12, 9);
  const millId = '33333333-3333-4333-8333-333333333333';
  const duneId = '44444444-4444-4444-8444-444444444444';

  Book book(String id, String title, {bool linked = false}) => Book(
    id: id,
    userId: UserAccount.localOwnerId,
    title: title,
    authors: const ['Mara Hart'],
    totalPages: 300,
    medium: BookMedium.physical,
    status: ReadingStatus.reading,
    createdAt: now,
    updatedAt: now,
    hasVirtualCopy: linked,
  );

  Future<FakeBookBuddyApiClient> pumpApp(
    WidgetTester tester,
    List<Book> books, {
    String? location,
    void Function(FakeBookBuddyApiClient api)? seed,
  }) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FakeBookBuddyApiClient(books);
    seed?.call(api);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    if (location != null) {
      GoRouter.of(tester.element(find.byType(Scaffold).first)).push(location);
      await tester.pumpAndSettle();
    }
    return api;
  }

  /// Highlight spans painted into the chapter text, as (text, color).
  List<(String, Color)> paintedHighlights(WidgetTester tester) {
    final out = <(String, Color)>[];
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
    span.visitChildren((s) {
      final bg = s.style?.backgroundColor;
      if (s is TextSpan && bg != null && s.text != null) out.add((s.text!, bg));
      return true;
    });
    return out;
  }

  testWidgets('Physical quote with page, tags and a threaded follow-up', (
    tester,
  ) async {
    final api = await pumpApp(tester, [book(millId, 'The Valley Mill')]);

    await tester.tap(find.text('The Valley Mill').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('notebook_card')), findsOneWidget);
    await tester.tap(find.byKey(const Key('notebook_card')));
    await tester.pumpAndSettle();
    expect(find.text('No highlights or notes yet'), findsOneWidget);

    await tester.tap(find.byKey(const Key('notebook_add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add_quote')));
    await tester.pumpAndSettle();

    // Saving an empty quote is refused with a clear message.
    await tester.tap(find.byKey(const Key('composer_save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('composer_error')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('composer_quote')),
      'The river ran fast.',
    );
    await tester.enterText(find.byKey(const Key('composer_page')), '12');
    await tester.enterText(find.byKey(const Key('composer_chapter')), 'Ch. 1');
    await tester.tap(find.byKey(const Key('swatch_sage')));
    await tester.enterText(
      find.byKey(const Key('composer_note')),
      'Sets the **mood** #setting',
    );
    await tester.enterText(find.byKey(const Key('composer_tags')), '#Quote');
    await tester.tap(find.byKey(const Key('composer_save')));
    await tester.pumpAndSettle();

    final saved = api.annotations.single;
    expect(saved.kind, AnnotationKind.highlight);
    expect(saved.pageNumber, 12);
    expect(saved.chapterLabel, 'Ch. 1');
    expect(saved.color, HighlightColor.sage);
    expect(saved.tags, ['quote', 'setting']);
    expect(find.text('The river ran fast.'), findsOneWidget);
    expect(find.text('p. 12 · Ch. 1'), findsOneWidget);
    expect(find.text('#quote'), findsWidgets);
    // Not anchored yet: no virtual copy linked.
    expect(find.text('Not found in the linked text'), findsOneWidget);

    // Layered follow-up from the menu.
    await tester.tap(find.byKey(Key('annotation_menu_${saved.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add follow-up'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('composer_note')),
      'On re-reading: it foreshadows the flood.',
    );
    await tester.tap(find.byKey(const Key('composer_save')));
    await tester.pumpAndSettle();
    expect(api.annotations.last.parentAnnotationId, saved.id);
    // Rendered inside the same thread card.
    expect(
      find.descendant(
        of: find.byKey(Key('annotation_${saved.id}')),
        matching: find.textContaining('foreshadows the flood'),
      ),
      findsOneWidget,
    );

    // Notebook search filters threads; tag chip filters too.
    await tester.enterText(find.byKey(const Key('notebook_search')), 'flood');
    await tester.pumpAndSettle();
    expect(find.byKey(Key('annotation_${saved.id}')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('notebook_search')), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('Nothing matches.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('notebook_search')), '');
    await tester.tap(find.byKey(const Key('filter_color_rose')));
    await tester.pumpAndSettle();
    expect(find.text('Nothing matches.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('filter_color_rose')));
    await tester.tap(find.byKey(const Key('filter_tag_setting')));
    await tester.pumpAndSettle();
    expect(find.byKey(Key('annotation_${saved.id}')), findsOneWidget);

    // Deleting the highlight removes its follow-up too.
    await tester.tap(find.byKey(Key('annotation_menu_${saved.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm_delete_annotation')));
    await tester.pumpAndSettle();
    expect(api.annotations, isEmpty);
  });

  testWidgets('Select text in a chapter and highlight it in a colour', (
    tester,
  ) async {
    final api = await pumpApp(
      tester,
      [book(millId, 'The Valley Mill', linked: true)],
      seed: (api) {
        api.copies[millId] = api.buildOverviewFor(millId);
      },
      location: '/books/$millId/chapters/0',
    );

    // Read ahead so the whole chapter is visible.
    await tester.tap(find.byKey(const Key('read_ahead_button')).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm_read_ahead')));
    await tester.pumpAndSettle();

    const chapter = 'Mara walked down to the old mill carrying a lantern.';
    const target = 'the old mill';
    final start = chapter.indexOf(target);

    final state = tester.state<EditableTextState>(
      find.descendant(
        of: find.byKey(const Key('chapter_text')),
        matching: find.byType(EditableText),
      ),
    );
    // Include stray spaces: they should be trimmed off the highlight.
    state.userUpdateTextEditingValue(
      state.textEditingValue.copyWith(
        selection: TextSelection(
          baseOffset: start - 1,
          extentOffset: start + target.length + 1,
        ),
      ),
      SelectionChangedCause.longPress,
    );
    state.showToolbar();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Highlight'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('swatch_sky')));
    await tester.enterText(find.byKey(const Key('composer_note')), 'Setting');
    await tester.tap(find.byKey(const Key('composer_save')));
    await tester.pumpAndSettle();

    final req = api.lastCreateAnnotation!;
    expect(req.highlightedText, target);
    expect(req.startCharOffset, start);
    expect(req.endCharOffset, start + target.length);
    expect(req.chapterIndex, 0);
    expect(req.color, HighlightColor.sky);

    final painted = paintedHighlights(tester);
    expect(painted.map((p) => p.$1), [target]);

    // The chapter notes badge opens the highlight with its margin note.
    await tester.tap(find.byKey(const Key('chapter_notes_button')));
    await tester.pumpAndSettle();
    expect(find.text('Notes in this chapter'), findsOneWidget);
    expect(find.text('Setting'), findsOneWidget);
  });

  testWidgets('Typed physical quote is painted inside the virtual text', (
    tester,
  ) async {
    await pumpApp(
      tester,
      [book(millId, 'The Valley Mill', linked: true)],
      seed: (api) {
        api.copies[millId] = api.buildOverviewFor(millId);
        api.createAnnotation(
          millId,
          const CreateAnnotationRequest(
            kind: AnnotationKind.highlight,
            highlightedText: 'ledger filled with names',
            pageNumber: 2,
            color: HighlightColor.rose,
          ),
        );
      },
      location: '/books/$millId/chapters/1',
    );
    await tester.tap(find.byKey(const Key('read_ahead_button')).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm_read_ahead')));
    await tester.pumpAndSettle();

    final painted = paintedHighlights(tester);
    expect(painted.map((p) => p.$1), ['ledger filled with names']);
  });

  testWidgets('Link a highlight to another shelf book; backlink appears there', (
    tester,
  ) async {
    final api = await pumpApp(
      tester,
      [book(millId, 'The Valley Mill'), book(duneId, 'Dune')],
      seed: (api) {
        api.createAnnotation(
          millId,
          const CreateAnnotationRequest(
            kind: AnnotationKind.highlight,
            highlightedText: 'The miller said nothing.',
            pageNumber: 5,
          ),
        );
      },
      location: '/books/$millId/notebook',
    );
    final source = api.annotations.single;

    await tester.tap(find.byKey(Key('annotation_menu_${source.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Link to…'));
    await tester.pumpAndSettle();

    // Validation before a book is picked.
    await tester.tap(find.byKey(const Key('reference_save')));
    await tester.pumpAndSettle();
    expect(find.text('Pick a book from your shelf.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('reference_target_book')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dune').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('reference_target_page')), '142');
    await tester.tap(find.byKey(const Key('relation_supports')));
    await tester.enterText(find.byKey(const Key('reference_note')), 'Same silence');
    await tester.tap(find.byKey(const Key('reference_save')));
    await tester.pumpAndSettle();

    final link = api.references.single;
    expect(link.refType, ReferenceType.shelfBook);
    expect(link.targetBookId, duneId);
    expect(link.targetPageNumber, 142);
    expect(link.relationLabel, ReferenceRelation.supports);
    expect(find.text('Supports'), findsOneWidget);
    expect(find.text('Dune, p. 142'), findsOneWidget);

    // Tapping the link opens Dune's notebook with the backlink.
    await tester.tap(find.byKey(Key('reference_${link.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('backlinks_header')), findsOneWidget);
    expect(find.text('Supports · from The Valley Mill, p. 5'), findsOneWidget);
    expect(find.textContaining('The miller said nothing.'), findsOneWidget);
  });

  testWidgets('Cited external book is added to the shelf in one tap', (
    tester,
  ) async {
    final api = await pumpApp(
      tester,
      [book(millId, 'The Valley Mill')],
      seed: (api) {
        api.createReference(
          const CreateReferenceRequest(
            sourceBookId: millId,
            refType: ReferenceType.externalBook,
            relationLabel: ReferenceRelation.cites,
            externalTitle: 'Mills of the North',
            externalAuthors: 'Ada Stone',
          ),
        );
      },
      location: '/books/$millId/notebook',
    );
    final link = api.references.single;
    expect(find.text('Links from this book'), findsOneWidget);
    expect(find.text('Mills of the North — Ada Stone'), findsOneWidget);

    await tester.tap(find.byKey(Key('promote_${link.id}')));
    await tester.pumpAndSettle();

    expect(find.text('Added “Mills of the North” to your shelf.'), findsOneWidget);
    final newBook = (await api.listBooks()).firstWhere(
      (b) => b.title == 'Mills of the North',
    );
    expect(api.references.single.refType, ReferenceType.shelfBook);
    expect(api.references.single.targetBookId, newBook.id);
    // No more "Add to shelf" button: it's a shelf link now.
    expect(find.byKey(Key('promote_${link.id}')), findsNothing);
  });

  testWidgets('Search highlights and notes across the whole shelf', (
    tester,
  ) async {
    await pumpApp(
      tester,
      [book(millId, 'The Valley Mill'), book(duneId, 'Dune')],
      seed: (api) {
        api.createAnnotation(
          millId,
          const CreateAnnotationRequest(
            kind: AnnotationKind.note,
            noteText: 'The mill is a feedback loop of debt.',
            pageNumber: 40,
          ),
        );
        api.createAnnotation(
          duneId,
          const CreateAnnotationRequest(
            kind: AnnotationKind.highlight,
            highlightedText: 'Spice drives a feedback loop.',
            tags: ['economics'],
          ),
        );
      },
    );

    await tester.tap(find.byKey(const Key('search_notes_button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('annotation_search_field')),
      'feedback',
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('The Valley Mill · p. 40'), findsOneWidget);
    expect(find.text('Dune'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('annotation_search_field')),
      '#economics',
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Dune'), findsOneWidget);
    expect(find.text('The Valley Mill · p. 40'), findsNothing);

    await tester.tap(find.text('Spice drives a feedback loop.'));
    await tester.pumpAndSettle();
    expect(find.text('Dune · Notebook'), findsOneWidget);
  });
}
