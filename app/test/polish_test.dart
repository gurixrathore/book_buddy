import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/app/book_pages.dart';
import 'package:book_buddy_app/core/selected_book.dart';
import 'package:book_buddy_app/features/bookshelf/bookshelf_screen.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_app/features/book_discovery/add_book_screen.dart';
import 'package:book_buddy_app/features/reading_hub/reading_hub_screen.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_api_client.dart';

/// Milestone 8: error states, banners and the ISBN fallback.
void main() {
  final now = DateTime.utc(2026, 12, 10);

  Book book(String id, String title) => Book(
    id: id,
    userId: UserAccount.localOwnerId,
    title: title,
    authors: const ['Mara Hart'],
    medium: BookMedium.physical,
    status: ReadingStatus.reading,
    createdAt: now,
    updatedAt: now,
  );

  UserAiSettings ai({required bool key}) => UserAiSettings(
    userId: UserAccount.localOwnerId,
    preferredProvider: 'gemini',
    preferredModel: AiModels.defaultGeminiModel,
    hasByokKey: key,
    hasServerFallbackKey: false,
    updatedAt: now,
  );

  Future<FakeBookBuddyApiClient> pumpApp(
    WidgetTester tester, {
    List<Book>? books,
    void Function(FakeBookBuddyApiClient api)? seed,
  }) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FakeBookBuddyApiClient(
      books ??
          [book('11111111-1111-4111-8111-111111111111', 'The Valley Mill')],
    );
    seed?.call(api);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('Offline server: plain message, Retry and Server settings', (
    tester,
  ) async {
    final api = await pumpApp(tester, seed: (api) => api.offline = true);
    expect(find.text('Couldn’t load your bookshelf'), findsOneWidget);
    expect(
      find.textContaining(
        'Can’t reach the Book Buddy server at http://192.168.4.53:18085',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('DioException'), findsNothing);
    // The list already explains it, so no second banner.
    expect(find.byKey(const Key('offline_banner')), findsNothing);

    api.offline = false;
    await tester.tap(find.byKey(const Key('error_retry')));
    await tester.pumpAndSettle();
    expect(find.text('The Valley Mill'), findsWidgets);
    expect(find.byKey(const Key('error_state')), findsNothing);
  });

  testWidgets('Server settings shortcut opens Settings', (tester) async {
    await pumpApp(tester, seed: (api) => api.offline = true);
    await tester.tap(find.byKey(const Key('error_server_settings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('server_url_field')), findsOneWidget);
  });

  testWidgets('Missing Gemini key banner: Add key, or Not now hides it', (
    tester,
  ) async {
    await pumpApp(tester, seed: (api) => api.aiSettings = ai(key: false));
    expect(find.byKey(const Key('ai_key_banner')), findsOneWidget);
    await tester.tap(find.byKey(const Key('ai_key_banner_dismiss')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai_key_banner')), findsNothing);
  });

  testWidgets('No key banner once a key is set', (tester) async {
    await pumpApp(tester, seed: (api) => api.aiSettings = ai(key: true));
    expect(find.byKey(const Key('ai_key_banner')), findsNothing);
    expect(find.byKey(const Key('offline_banner')), findsNothing);
  });

  testWidgets('A search with no results says so and can be cleared', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.enterText(
      find.byKey(const Key('shelf_search_field')),
      'zebra',
    );
    await tester.pumpAndSettle();
    expect(find.text('No books match “zebra”.'), findsOneWidget);
    expect(find.text('Your bookshelf is waiting'), findsNothing);
    await tester.tap(find.text('Show all books'));
    await tester.pumpAndSettle();
    expect(find.text('The Valley Mill'), findsWidgets);
  });

  testWidgets('An ISBN no catalog knows leads to a pre-filled manual form', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FakeBookBuddyApiClient([]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const MaterialApp(
          home: AddBookScreen(initialTab: 1, enableLiveCamera: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('isbn_manual_input')),
      '978-0-441-17271-9',
    );
    await tester.tap(find.byKey(const Key('isbn_lookup_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('isbn_not_found')), findsOneWidget);
    expect(
      find.textContaining('No catalog has ISBN 9780441172719'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('isbn_not_found_add')));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const Key('manual_isbn_field')),
        matching: find.byType(TextField),
      ),
    );
    expect(field.controller!.text, '9780441172719');
  });

  Future<void> pumpSized(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FakeBookBuddyApiClient([
      book('11111111-1111-4111-8111-111111111111', 'The Valley Mill'),
      book('22222222-2222-4222-8222-222222222222', 'River Stones'),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Landscape: the book panel slides in and out; books rise '
      'and sink when switched', (tester) async {
    await pumpSized(tester, const Size(1440, 1000));
    double opacityOf(Finder inner) => tester
        .widget<FadeTransition>(
          find.ancestor(
            of: inner,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is FadeTransition &&
                  w.child is SlideTransition &&
                  (w.child! as SlideTransition).child is ScaleTransition,
            ),
          ),
        )
        .opacity
        .value;
    double panelLeft() =>
        tester.getTopLeft(find.byKey(const Key('book_panel'))).dx;
    const narrowShelf = 420.0; // 30% of 1440, capped at 420
    const valleyCard = Key('book_card_11111111-1111-4111-8111-111111111111');
    const riverCard = Key('book_card_22222222-2222-4222-8222-222222222222');
    final close = find.byKey(const Key('close_split_book'));

    // Nothing open: the shelf has the whole window.
    expectShelfAlone(tester);

    // Opening: the panel slides in over the shelf, which narrows once the
    // panel has arrived.
    await tester.tap(find.byKey(valleyCard));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(panelLeft(), inExclusiveRange(narrowShelf, 1440));
    expect(visibleShelfWidth(tester), 1440);
    expect(opacityOf(close), 1); // slides, doesn't also fade
    await tester.pumpAndSettle();
    expect(panelLeft(), moreOrLessEquals(narrowShelf));
    expect(visibleShelfWidth(tester), moreOrLessEquals(narrowShelf));

    // Switching: the old book sinks while the new one rises.
    await tester.tap(find.byKey(riverCard));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(close, findsNWidgets(2));
    expect(opacityOf(close.last), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(close, findsOneWidget);

    // Closing: the shelf widens at once and the panel slides away.
    await tester.tap(close);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(visibleShelfWidth(tester), 1440);
    expect(panelLeft(), inExclusiveRange(narrowShelf, 1440));
    expect(close, findsOneWidget);
    await tester.pumpAndSettle();
    expectShelfAlone(tester);
  });

  testWidgets('Portrait: the book rises over the shelf and sinks back', (
    tester,
  ) async {
    await pumpSized(tester, const Size(866, 1385));
    final search = find.byKey(const Key('shelf_search_field'));
    final back = find.byKey(const Key('back_to_shelf'));
    double bookOpacity() => tester
        .widget<FadeTransition>(
          find.ancestor(
            of: back,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is FadeTransition &&
                  w.child is SlideTransition &&
                  (w.child! as SlideTransition).child is ScaleTransition,
            ),
          ),
        )
        .opacity
        .value;

    await tester.enterText(search, 'Valley');
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(search, findsOneWidget); // shelf still visible underneath
    expect(bookOpacity(), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    expect(bookOpacity(), 1);

    await tester.tap(back);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(search, findsOneWidget); // revealed straight away
    expect(bookOpacity(), inExclusiveRange(0, 1)); // sinking
    await tester.pumpAndSettle();
    expect(back, findsNothing);
    // The shelf kept its search while the book was open.
    expect(tester.widget<TextField>(search).controller!.text, 'Valley');
  });

  testWidgets('Wide window: the shelf stays beside the open book', (
    tester,
  ) async {
    await pumpSized(tester, const Size(1440, 1000));
    expectShelfAlone(tester);

    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('close_split_book')), findsOneWidget);
    // The shelf is still there, so another book is one tap away.
    expect(find.byKey(const Key('shelf_search_field')), findsOneWidget);

    await tester.tap(
      find.byKey(const Key('book_card_22222222-2222-4222-8222-222222222222')),
    );
    await tester.pumpAndSettle();
    expect(find.text('River Stones'), findsWidgets);

    await tester.tap(find.byKey(const Key('close_split_book')));
    await tester.pumpAndSettle();
    expectShelfAlone(tester);
  });

  testWidgets('Beside an open book the shelf becomes a compact list', (
    tester,
  ) async {
    await pumpSized(tester, const Size(1440, 1000));
    final list = find.byKey(const Key('shelf_list'));
    expect(list, findsNothing); // covers grid

    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pumpAndSettle();
    expect(list, findsOneWidget);
    // Each book is a short row.
    expect(
      tester
          .getSize(
            find.byKey(
              const Key('book_card_22222222-2222-4222-8222-222222222222'),
            ),
          )
          .height,
      lessThan(100),
    );

    await tester.tap(find.byKey(const Key('close_split_book')));
    await tester.pumpAndSettle();
    expect(list, findsNothing);
  });

  testWidgets('Keyboard: ↑/↓ change book, Ctrl+\\ hides the shelf, Ctrl+F '
      'searches, Esc steps back', (tester) async {
    await pumpSized(tester, const Size(1440, 1000));
    const ids = [
      '11111111-1111-4111-8111-111111111111',
      '22222222-2222-4222-8222-222222222222',
    ];
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BookshelfScreen)),
    );
    String? selected() => container.read(selectedBookProvider);
    Future<void> press(LogicalKeyboardKey key, {bool ctrl = false}) async {
      if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byKey(Key('book_card_${ids[0]}')));
    await tester.pumpAndSettle();
    // Shelf order as shown in the list, top to bottom.
    final order = [...ids]
      ..sort(
        (a, b) => tester
            .getTopLeft(find.byKey(Key('book_card_$a')))
            .dy
            .compareTo(tester.getTopLeft(find.byKey(Key('book_card_$b'))).dy),
      );
    await tester.tap(find.byKey(Key('book_card_${order[0]}')));
    await tester.pumpAndSettle();

    await press(LogicalKeyboardKey.arrowDown);
    expect(selected(), order[1]);
    await press(LogicalKeyboardKey.arrowDown); // last → wraps to the first
    expect(selected(), order[0]);
    await press(LogicalKeyboardKey.arrowUp); // first → wraps to the last
    expect(selected(), order[1]);
    await press(LogicalKeyboardKey.arrowUp);
    expect(selected(), order[0]);

    await press(LogicalKeyboardKey.backslash, ctrl: true);
    expect(container.read(shelfHiddenProvider), isTrue);
    await press(LogicalKeyboardKey.backslash, ctrl: true);
    expect(container.read(shelfHiddenProvider), isFalse);

    // Ctrl+F brings the shelf back if needed and focuses the search.
    await press(LogicalKeyboardKey.backslash, ctrl: true);
    await press(LogicalKeyboardKey.keyF, ctrl: true);
    expect(container.read(shelfHiddenProvider), isFalse);
    final searchFocus = tester
        .widget<TextField>(find.byKey(const Key('shelf_search_field')))
        .focusNode!;
    expect(searchFocus.hasFocus, isTrue);

    // Esc first leaves the search field, then closes the book.
    await press(LogicalKeyboardKey.escape);
    expect(searchFocus.hasFocus, isFalse);
    expect(selected(), order[0]);
    await press(LogicalKeyboardKey.escape);
    expect(selected(), isNull);
  });

  testWidgets('Keyboard on the cover grid: arrows move between covers, '
      'Enter opens one', (tester) async {
    await pumpSized(tester, const Size(1440, 1000));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BookshelfScreen)),
    );
    Finder card(String id) => find.byKey(Key('book_card_$id'));
    // Covers left to right as shown.
    final order =
        [
          '11111111-1111-4111-8111-111111111111',
          '22222222-2222-4222-8222-222222222222',
        ]..sort(
          (a, b) => tester
              .getTopLeft(card(a))
              .dx
              .compareTo(tester.getTopLeft(card(b)).dx),
        );
    bool focused(String id) => tester
        .widget<InkWell>(
          find.descendant(of: card(id), matching: find.byType(InkWell)).first,
        )
        .focusNode!
        .hasPrimaryFocus;
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.arrowRight); // first press: first cover
    expect(focused(order[0]), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(focused(order[1]), isTrue);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(order[0]), isTrue);
    await press(LogicalKeyboardKey.arrowRight);

    await press(LogicalKeyboardKey.enter);
    expect(container.read(selectedBookProvider), order[1]);

    // After closing, the arrows pick up from the book that was open.
    await press(LogicalKeyboardKey.escape);
    expect(container.read(selectedBookProvider), isNull);
    await press(LogicalKeyboardKey.arrowDown);
    expect(focused(order[1]), isTrue);
  });

  testWidgets('Keyboard on the cover grid reaches every book and stays '
      'in the grid', (tester) async {
    // 900 wide: four covers per row, so the fifth starts a second row.
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final ids = [
      for (var i = 1; i <= 5; i++)
        '$i$i$i$i$i$i$i$i-1111-4111-8111-111111111111',
    ];
    final api = FakeBookBuddyApiClient([
      for (final (i, id) in ids.indexed)
        Book(
          id: id,
          userId: UserAccount.localOwnerId,
          title: 'Book $i',
          authors: const ['Mara Hart'],
          medium: BookMedium.physical,
          status: ReadingStatus.reading,
          createdAt: now,
          // Most recently read first, so shelf order is Book 0..4.
          updatedAt: now.subtract(Duration(days: i)),
        ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    int? focusedIndex() {
      for (final (i, id) in ids.indexed) {
        final node = tester
            .widget<InkWell>(
              find
                  .descendant(
                    of: find.byKey(Key('book_card_$id')),
                    matching: find.byType(InkWell),
                  )
                  .first,
            )
            .focusNode!;
        if (node.hasPrimaryFocus) return i;
      }
      return null;
    }

    Future<int?> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      return focusedIndex();
    }

    // → walks every book, wrapping onto the second row and from the last
    // book back to the first, never leaving the grid.
    final walked = [
      for (var i = 0; i < 6; i++) await press(LogicalKeyboardKey.arrowRight),
    ];
    expect(walked, [0, 1, 2, 3, 4, 0]);
    // ← from the first book wraps to the last.
    expect(await press(LogicalKeyboardKey.arrowLeft), 4);
    expect(await press(LogicalKeyboardKey.arrowUp), 0); // same column
    expect(await press(LogicalKeyboardKey.arrowUp), 0); // top row
    expect(await press(LogicalKeyboardKey.arrowDown), 4);
    expect(await press(LogicalKeyboardKey.arrowLeft), 3); // wraps back
  });

  testWidgets('Narrow window: the book replaces the shelf, Back returns', (
    tester,
  ) async {
    await pumpSized(tester, const Size(800, 1200));
    expect(find.byKey(const Key('split_pane')), findsNothing);
    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shelf_search_field')), findsNothing);
    expect(find.byKey(const Key('close_split_book')), findsNothing);
    expect(find.byKey(const Key('toggle_shelf')), findsNothing);
    await tester.tap(find.byKey(const Key('back_to_shelf')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shelf_search_field')), findsOneWidget);
  });

  Future<void> rotate(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    await tester.pumpAndSettle();
  }

  testWidgets('Rotating keeps the selected book, whichever way it was opened', (
    tester,
  ) async {
    const portrait = Size(866, 1385);
    const landscape = Size(1385, 866);
    const card = Key('book_card_11111111-1111-4111-8111-111111111111');

    // Opened in landscape → portrait shows the book, not the shelf.
    await pumpSized(tester, landscape);
    await tester.tap(find.byKey(card));
    await tester.pumpAndSettle();
    await rotate(tester, portrait);
    expect(find.byKey(const Key('back_to_shelf')), findsOneWidget);
    expect(find.byKey(const Key('shelf_search_field')), findsNothing);
    await rotate(tester, landscape);
    expect(find.byKey(const Key('split_pane')), findsOneWidget);
    expect(find.byKey(const Key('close_split_book')), findsOneWidget);
    expect(find.byKey(const Key('shelf_search_field')), findsOneWidget);

    // Closed in landscape → portrait shows the shelf.
    await tester.tap(find.byKey(const Key('close_split_book')));
    await tester.pumpAndSettle();
    await rotate(tester, portrait);
    expect(find.byKey(const Key('shelf_search_field')), findsOneWidget);

    // Opened in portrait → landscape shows both panels.
    await tester.tap(find.byKey(card));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('back_to_shelf')), findsOneWidget);
    await rotate(tester, landscape);
    expect(find.byKey(const Key('split_pane')), findsOneWidget);
    expect(find.byKey(const Key('shelf_search_field')), findsOneWidget);
    expect(find.byKey(const Key('close_split_book')), findsOneWidget);
  });

  testWidgets('The shelf can be hidden to give the book the whole window', (
    tester,
  ) async {
    await pumpSized(tester, const Size(1440, 1000));
    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Hide shelf'), findsOneWidget);

    double shelfWidth() => visibleShelfWidth(tester);
    expect(shelfWidth(), greaterThan(300));

    await tester.tap(find.byKey(const Key('toggle_shelf')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    final midway = shelfWidth();
    expect(midway, inExclusiveRange(0, 420)); // it slides
    await tester.pumpAndSettle();
    expect(shelfWidth(), 0);
    expect(find.byTooltip('Show shelf'), findsOneWidget);

    await tester.tap(find.byKey(const Key('toggle_shelf')));
    await tester.pumpAndSettle();
    expect(shelfWidth(), greaterThan(300));

    // Back closes the book.
    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(handled, isTrue);
    expectShelfAlone(tester);
  });

  testWidgets('A book that fails to load beside the shelf can still be '
      'closed', (tester) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FakeBookBuddyApiClient([
      book('11111111-1111-4111-8111-111111111111', 'The Valley Mill'),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    api.offline = true;
    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t load this book'), findsOneWidget);
    await tester.tap(find.byKey(const Key('close_split_book')));
    await tester.pumpAndSettle();
    expectShelfAlone(tester);
  });

  group('Pages inside the book panel', () {
    const card = Key('book_card_11111111-1111-4111-8111-111111111111');
    const portrait = Size(866, 1385);
    const landscape = Size(1385, 866);

    Future<void> openPage(WidgetTester tester, String path) async {
      final hub = tester.element(find.byType(ReadingHubScreen));
      openBookPage<void>(hub, path);
      await tester.pumpAndSettle();
    }

    Future<bool> back(WidgetTester tester) async {
      final handled = await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      return handled;
    }

    testWidgets('Summaries open beside the shelf; Back steps out, then '
        'closes the book', (tester) async {
      await pumpSized(tester, landscape);
      await tester.tap(find.byKey(card));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('summaries_card')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tab_current_chapter')), findsOneWidget);
      expect(find.byKey(const Key('shelf_search_field')), findsOneWidget);

      expect(await back(tester), isTrue);
      expect(find.byKey(const Key('tab_current_chapter')), findsNothing);
      expect(find.byKey(const Key('summaries_card')), findsOneWidget);

      expect(await back(tester), isTrue);
      expectShelfAlone(tester);
    });

    testWidgets('Rotating keeps the page that is open in the book', (
      tester,
    ) async {
      await pumpSized(tester, landscape);
      await tester.tap(find.byKey(card));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('summaries_card')));
      await tester.pumpAndSettle();

      tester.view.physicalSize = portrait;
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tab_current_chapter')), findsOneWidget);
      expect(find.byKey(const Key('shelf_search_field')), findsNothing);

      tester.view.physicalSize = landscape;
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tab_current_chapter')), findsOneWidget);
      expect(find.byKey(const Key('shelf_search_field')), findsOneWidget);
    });

    testWidgets('The chapter reader hides the shelf until it closes', (
      tester,
    ) async {
      await pumpSized(tester, landscape);
      await tester.tap(find.byKey(card));
      await tester.pumpAndSettle();
      double shelfWidth() => visibleShelfWidth(tester);
      expect(shelfWidth(), greaterThan(0));

      await openPage(
        tester,
        '/books/11111111-1111-4111-8111-111111111111/chapters/0',
      );
      expect(shelfWidth(), 0);

      // A sheet over the reader keeps the shelf hidden.
      await tester.tap(find.byKey(const Key('chapter_notes_button')));
      await tester.pumpAndSettle();
      expect(find.text('Notes in this chapter'), findsOneWidget);
      expect(shelfWidth(), 0);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(shelfWidth(), 0);

      expect(await back(tester), isTrue);
      expect(shelfWidth(), greaterThan(0));
      expect(find.byKey(const Key('summaries_card')), findsOneWidget);
    });
  });

  group('Remembered between launches', () {
    Future<SharedPreferences> launch(
      WidgetTester tester,
      Size size, {
      List<Book>? books,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final prefs = await SharedPreferences.getInstance();
      final api = FakeBookBuddyApiClient(
        books ??
            [book('11111111-1111-4111-8111-111111111111', 'The Valley Mill')],
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            sharedPreferencesProvider.overrideWithValue(prefs),
          ],
          child: const BookBuddyApp(),
        ),
      );
      await tester.pumpAndSettle();
      return prefs;
    }

    testWidgets('the open book and the hidden shelf', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await launch(tester, const Size(1440, 1000));
      await tester.tap(
        find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('toggle_shelf')));
      await tester.pumpAndSettle();

      // "Relaunch" with the same device storage.
      await launch(tester, const Size(1440, 1000));
      expect(find.byKey(const Key('close_split_book')), findsOneWidget);
      expect(find.byTooltip('Show shelf'), findsOneWidget);
      expect(visibleShelfWidth(tester), 0);
    });

    testWidgets('a remembered book that was removed falls back to the shelf', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'home_selected_book': '99999999-9999-4999-8999-999999999999',
      });
      final prefs = await launch(tester, const Size(800, 1200));
      expect(find.byKey(const Key('shelf_search_field')), findsOneWidget);
      expect(prefs.getString('home_selected_book'), isNull);
    });
  });
}

/// How much of the shelf is on screen (it slides off to the left when
/// hidden).
double visibleShelfWidth(WidgetTester tester) => tester
    .getRect(
      find
          .descendant(
            of: find.byKey(const Key('shelf_panel')),
            matching: find.byType(Scaffold),
          )
          .first,
    )
    .right
    .clamp(0, double.infinity);

/// No book open: the shelf fills the window and there is no book panel.
void expectShelfAlone(WidgetTester tester) {
  expect(find.byKey(const Key('close_split_book')), findsNothing);
  expect(visibleShelfWidth(tester), tester.view.physicalSize.width);
}
