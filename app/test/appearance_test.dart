import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/app/appearance.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_api_client.dart';

/// The reader's color scheme and light/dark mode.
void main() {
  final now = DateTime.utc(2026, 12, 12);

  Future<SharedPreferences> launch(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final prefs = await SharedPreferences.getInstance();
    final api = FakeBookBuddyApiClient([
      Book(
        id: '11111111-1111-4111-8111-111111111111',
        userId: UserAccount.localOwnerId,
        title: 'The Valley Mill',
        authors: const ['Mara Hart'],
        medium: BookMedium.physical,
        status: ReadingStatus.reading,
        createdAt: now,
        updatedAt: now,
      ),
    ]);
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

  MaterialApp app(WidgetTester tester) =>
      tester.widget<MaterialApp>(find.byType(MaterialApp));

  Color seedOf(String id) => themePalettes.firstWhere((p) => p.id == id).seed;

  testWidgets('the shelf bar picks a scheme and mode, kept between launches', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await launch(tester, const Size(1440, 1000));
    expect(
      app(tester).theme!.colorScheme.primary,
      ColorScheme.fromSeed(seedColor: seedOf('terracotta')).primary,
    );
    expect(app(tester).themeMode, ThemeMode.system);

    await tester.tap(find.byKey(const Key('appearance_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('palette_teal')));
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();

    expect(
      app(tester).theme!.colorScheme.primary,
      ColorScheme.fromSeed(seedColor: seedOf('teal')).primary,
    );
    expect(app(tester).themeMode, ThemeMode.dark);
    expect(prefs.getString(themePalettePrefsKey), 'teal');
    expect(prefs.getString(themeModePrefsKey), 'dark');

    // "Relaunch" with the same device storage.
    await launch(tester, const Size(1440, 1000));
    expect(app(tester).themeMode, ThemeMode.dark);
    expect(
      app(tester).darkTheme!.colorScheme.primary,
      ColorScheme.fromSeed(
        seedColor: seedOf('teal'),
        brightness: Brightness.dark,
      ).primary,
    );
  });

  testWidgets('beside an open book the button stays in the shelf bar', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await launch(tester, const Size(1440, 1000));
    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shelf_more_menu')), findsOneWidget);

    await tester.tap(find.byKey(const Key('appearance_button')));
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePicker), findsOneWidget);
  });

  testWidgets('the book page has it when the shelf is hidden or on a phone', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await launch(tester, const Size(1440, 1000));
    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pumpAndSettle();
    // Beside the shelf, the shelf bar already has it.
    expect(find.byKey(const Key('hub_appearance_button')), findsNothing);

    await tester.tap(find.byKey(const Key('toggle_shelf')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hub_appearance_button')));
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePicker), findsOneWidget);
    Navigator.of(tester.element(find.byType(AppearancePicker))).pop();
    await tester.pumpAndSettle();

    SharedPreferences.setMockInitialValues({});
    await launch(tester, const Size(400, 860));
    await tester.tap(
      find.byKey(const Key('book_card_11111111-1111-4111-8111-111111111111')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('hub_appearance_button')), findsOneWidget);
  });

  testWidgets('on a phone it is in the menu, and in Settings', (tester) async {
    SharedPreferences.setMockInitialValues({themePalettePrefsKey: 'plum'});
    await launch(tester, const Size(400, 860));

    await tester.tap(find.byKey(const Key('shelf_more_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('palette_plum')), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(const Key('palette_plum'))),
      isSemantics(isSelected: true),
    );
    Navigator.of(tester.element(find.byType(AppearancePicker))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('shelf_more_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePicker), findsOneWidget);
    await tester.tap(find.byKey(const Key('palette_sage')));
    await tester.pumpAndSettle();
    expect(
      app(tester).theme!.colorScheme.primary,
      ColorScheme.fromSeed(seedColor: seedOf('sage')).primary,
    );
  });
}
