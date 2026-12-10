import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_api_client.dart';

void main() {
  test('normalizeServerUrl accepts bare LAN addresses and rejects junk', () {
    expect(normalizeServerUrl('192.168.4.53:18085'), 'http://192.168.4.53:18085');
    expect(normalizeServerUrl(' http://192.168.4.53:18085/ '), 'http://192.168.4.53:18085');
    expect(normalizeServerUrl('https://books.example.org'), 'https://books.example.org');
    expect(normalizeServerUrl(''), isNull);
    expect(normalizeServerUrl('ftp://192.168.4.53'), isNull);
  });

  testWidgets('Server address typed in Settings is saved and used on next launch', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = FakeBookBuddyApiClient(const []);

    Widget app() => ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiClientProvider.overrideWithValue(api),
      ],
      child: const BookBuddyApp(),
    );

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    GoRouter.of(tester.element(find.byType(Scaffold).first)).push('/settings');
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('server_url_field')),
      '192.168.4.53:18085',
    );
    await tester.tap(find.byKey(const Key('apply_server_url')));
    await tester.pumpAndSettle();
    expect(prefs.getString(serverUrlPrefsKey), 'http://192.168.4.53:18085');
    expect(find.text('http://192.168.4.53:18085'), findsOneWidget);

    // "Restart": a fresh ProviderScope reads the saved address.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Scaffold).first),
    );
    expect(container.read(serverBaseUrlProvider), 'http://192.168.4.53:18085');
  });
}
