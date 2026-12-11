import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import 'annotation_thread_card.dart';

/// A sheet of the highlight and note threads whose first annotation passes
/// [include], each with its follow-ups. It stays current as they are
/// edited from it.
Future<void> showAnnotationThreadsSheet(
  BuildContext context, {
  required String bookId,
  required String title,
  required bool Function(Annotation root) include,
  String emptyText = 'Select text and tap Highlight to keep a passage.',
  Widget? footer,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.95,
      builder: (ctx, controller) => Consumer(
        builder: (ctx, ref, _) {
          final all =
              ref.watch(annotationsProvider(bookId)).valueOrNull ??
              const <Annotation>[];
          final threads = threadAnnotations(
            all,
          ).where((t) => include(t.root)).toList();
          return ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
            children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(title, style: Theme.of(ctx).textTheme.titleLarge),
              ),
              if (threads.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(emptyText),
                ),
              for (final t in threads)
                AnnotationThreadCard(
                  bookId: bookId,
                  root: t.root,
                  replies: t.replies,
                ),
              ?footer,
            ],
          );
        },
      ),
    ),
  );
}
