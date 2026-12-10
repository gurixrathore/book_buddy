import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'router.dart';
import 'theme.dart';

class BookBuddyApp extends ConsumerWidget {
  const BookBuddyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);

    return MaterialApp.router(
      title: 'Book Buddy',
      debugShowCheckedModeBanner: false,
      theme: BookBuddyTheme.light(),
      darkTheme: BookBuddyTheme.dark(),
      routerConfig: router,
    );
  }
}
