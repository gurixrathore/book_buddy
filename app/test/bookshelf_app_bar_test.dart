import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_api_client.dart';

Future<void> _pumpShelf(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(FakeBookBuddyApiClient(const [])),
      ],
      child: const BookBuddyApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _inAppBar(Finder f) =>
    find.descendant(of: find.byType(AppBar), matching: f);

void main() {
  for (final width in [320.0, 360.0, 412.0]) {
    testWidgets(
      'Phone width $width: title stays on one line, extras in More menu',
      (tester) async {
        await _pumpShelf(tester, Size(width, 900));
        expect(tester.takeException(), isNull);

        final title = tester.widget<Text>(find.byKey(const Key('shelf_title')));
        expect(title.maxLines, 1);
        expect(title.softWrap, isFalse);
        // Sync status is an icon, not a "Synced" chip, on phones.
        expect(find.text('Synced'), findsNothing);
        expect(
          _inAppBar(find.byIcon(Icons.check_circle_rounded)),
          findsOneWidget,
        );
        expect(
          _inAppBar(find.byIcon(Icons.qr_code_scanner_rounded)),
          findsNothing,
        );
        expect(_inAppBar(find.byIcon(Icons.tune_rounded)), findsNothing);

        await tester.tap(find.byKey(const Key('shelf_more_menu')));
        await tester.pumpAndSettle();
        expect(find.text('Scan ISBN Barcode'), findsOneWidget);
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('server_url_field')), findsOneWidget);
      },
    );
  }

  for (final width in [360.0, 1200.0]) {
    testWidgets('Width $width: the app icon is beside the title', (
      tester,
    ) async {
      await _pumpShelf(tester, Size(width, 900));
      final icon = find.byKey(const Key('shelf_app_icon'));
      expect(_inAppBar(icon), findsOneWidget);
      final image = tester.widget<Image>(
        find.descendant(of: icon, matching: find.byType(Image)),
      );
      expect(
        (image.image as AssetImage).assetName,
        'assets/images/app_icon.png',
      );
      expect(_inAppBar(find.byIcon(Icons.auto_stories_rounded)), findsNothing);
      // Before the title, in the same row.
      expect(
        tester.getCenter(icon).dx,
        lessThan(tester.getTopLeft(find.byKey(const Key('shelf_title'))).dx),
      );
    });
  }

  testWidgets('Tablet width keeps the full action row', (tester) async {
    await _pumpShelf(tester, const Size(1200, 900));
    expect(find.text('Synced'), findsOneWidget);
    expect(
      _inAppBar(find.byIcon(Icons.qr_code_scanner_rounded)),
      findsOneWidget,
    );
    expect(_inAppBar(find.byIcon(Icons.tune_rounded)), findsOneWidget);
    expect(find.byKey(const Key('shelf_more_menu')), findsNothing);
  });
}
