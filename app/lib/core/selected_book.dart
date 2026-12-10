import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'api_client.dart';

/// Windows at least this wide show the shelf and the open book side by side
/// (landscape tablets, desktop); narrower ones show one or the other.
const splitPaneMinWidth = 1100.0;

const _selectedBookKey = 'home_selected_book';
const _shelfHiddenKey = 'home_shelf_hidden';

/// The book open on the home screen. One selection drives both layouts, so
/// rotating never loses or strands it. Remembered on the device.
final selectedBookProvider = NotifierProvider<SelectedBook, String?>(
  SelectedBook.new,
);

class SelectedBook extends Notifier<String?> {
  @override
  String? build() =>
      ref.watch(sharedPreferencesProvider)?.getString(_selectedBookKey);

  void set(String? bookId) {
    state = bookId;
    final prefs = ref.read(sharedPreferencesProvider);
    if (bookId == null) {
      prefs?.remove(_selectedBookKey);
    } else {
      prefs?.setString(_selectedBookKey, bookId);
    }
  }
}

/// In the two-panel view, whether the reader hid the shelf to give the book
/// the whole window. Remembered on the device.
final shelfHiddenProvider = NotifierProvider<ShelfHidden, bool>(
  ShelfHidden.new,
);

class ShelfHidden extends Notifier<bool> {
  @override
  bool build() =>
      ref.watch(sharedPreferencesProvider)?.getBool(_shelfHiddenKey) ?? false;

  void set(bool hidden) {
    state = hidden;
    ref.read(sharedPreferencesProvider)?.setBool(_shelfHiddenKey, hidden);
  }
}

/// The chapter reader is open in the book panel; the shelf steps aside
/// while it is, and comes back when the reader closes.
final readerOpenProvider = StateProvider<bool>((ref) => false);

/// Selects [bookId] on the home screen (without navigating).
void selectBook(WidgetRef ref, String bookId) {
  ref.read(readerOpenProvider.notifier).state = false;
  ref.read(selectedBookProvider.notifier).set(bookId);
}

/// Opens [bookId] on the home screen, from anywhere in the app.
void openBookOnShelf(BuildContext context, WidgetRef ref, String bookId) {
  selectBook(ref, bookId);
  context.go('/');
}

/// Back to the shelf with nothing selected.
void closeSelectedBook(WidgetRef ref) {
  ref.read(readerOpenProvider.notifier).state = false;
  ref.read(selectedBookProvider.notifier).set(null);
  ref.read(shelfHiddenProvider.notifier).set(false);
}
