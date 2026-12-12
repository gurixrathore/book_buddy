import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'router.dart';
import 'appearance.dart';

class BookBuddyApp extends ConsumerWidget {
  const BookBuddyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);
    final palette = ref.watch(themePaletteProvider);

    return MaterialApp.router(
      title: 'Book Buddy',
      debugShowCheckedModeBanner: false,
      theme: palette.light(),
      darkTheme: palette.dark(),
      themeMode: ref.watch(themeModeProvider),
      routerConfig: router,
    );
  }
}
