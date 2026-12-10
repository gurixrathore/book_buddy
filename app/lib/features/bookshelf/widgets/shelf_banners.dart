import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api_client.dart';

const _aiBannerDismissedKey = 'ai_key_banner_dismissed';

/// Whether the reader chose "Not now" on the Gemini key banner (remembered
/// on the device).
final aiKeyBannerDismissedProvider = StateProvider<bool>((ref) {
  return ref.watch(sharedPreferencesProvider)?.getBool(_aiBannerDismissedKey) ??
      false;
});

/// Banners at the top of the shelf: the server can't be reached, or no
/// Gemini key is set yet (summaries and quizzes need one).
class ShelfBanners extends ConsumerWidget {
  const ShelfBanners({super.key, required this.listFailed});

  /// The shelf itself failed to load and already explains the problem.
  final bool listFailed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final health = ref.watch(serverHealthProvider);
    final offline =
        health.hasError || (health.valueOrNull?.isOnline == false);
    if (offline) {
      if (listFailed) return const SizedBox.shrink();
      return _Banner(
        key: const Key('offline_banner'),
        icon: Icons.cloud_off_rounded,
        tone: _Tone.warning,
        message:
            health.valueOrNull?.errorMessage ??
            'Can’t reach the Book Buddy server. Changes won’t be saved.',
        actions: [
          TextButton(
            onPressed: () => context.push('/settings'),
            child: const Text('Server settings'),
          ),
          FilledButton.tonal(
            key: const Key('offline_banner_retry'),
            onPressed: () {
              ref.invalidate(serverHealthProvider);
              ref.invalidate(bookshelfListProvider);
            },
            child: const Text('Retry'),
          ),
        ],
      );
    }

    if (health.valueOrNull?.isOnline != true) return const SizedBox.shrink();
    final ai = ref.watch(aiSettingsProvider).valueOrNull;
    final dismissed = ref.watch(aiKeyBannerDismissedProvider);
    if (ai == null || ai.isConfigured || dismissed) {
      return const SizedBox.shrink();
    }
    return _Banner(
      key: const Key('ai_key_banner'),
      icon: Icons.auto_awesome_rounded,
      tone: _Tone.info,
      message:
          'Add a Gemini API key to get spoiler-safe summaries and retention '
          'quizzes.',
      actions: [
        TextButton(
          key: const Key('ai_key_banner_dismiss'),
          onPressed: () {
            ref.read(aiKeyBannerDismissedProvider.notifier).state = true;
            ref
                .read(sharedPreferencesProvider)
                ?.setBool(_aiBannerDismissedKey, true);
          },
          child: const Text('Not now'),
        ),
        FilledButton.tonal(
          key: const Key('ai_key_banner_add'),
          onPressed: () => context.push('/settings'),
          child: const Text('Add key'),
        ),
      ],
    );
  }
}

enum _Tone { info, warning }

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.icon,
    required this.tone,
    required this.message,
    required this.actions,
  });

  final IconData icon;
  final _Tone tone;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (tone) {
      _Tone.info => (scheme.secondaryContainer, scheme.onSecondaryContainer),
      _Tone.warning => (scheme.errorContainer, scheme.onErrorContainer),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: fg),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(message, style: TextStyle(color: fg)),
                  ),
                ],
              ),
              Wrap(spacing: 4, children: actions),
            ],
          ),
        ),
      ),
    );
  }
}
