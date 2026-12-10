import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../api_client.dart';

/// A plain-language error panel with Retry, and a shortcut to the server
/// address in Settings when the server couldn't be reached.
class ErrorState extends StatelessWidget {
  const ErrorState({
    super.key,
    required this.title,
    required this.error,
    this.onRetry,
    this.compact = false,
  });

  final String title;
  final Object error;
  final VoidCallback? onRetry;

  /// Inline (inside a list or card) rather than filling the screen.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final offline = isConnectionError(error);
    final actions = Wrap(
      alignment: compact ? WrapAlignment.start : WrapAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        if (onRetry != null)
          FilledButton.tonalIcon(
            key: const Key('error_retry'),
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Retry'),
          ),
        if (offline)
          OutlinedButton.icon(
            key: const Key('error_server_settings'),
            onPressed: () => context.push('/settings'),
            icon: const Icon(Icons.dns_rounded),
            label: const Text('Server settings'),
          ),
      ],
    );

    if (compact) {
      return Padding(
        key: const Key('error_state'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: text.titleSmall),
            const SizedBox(height: 4),
            Text(describeApiError(error), style: text.bodySmall),
            const SizedBox(height: 8),
            actions,
          ],
        ),
      );
    }

    return Center(
      key: const Key('error_state'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                offline ? Icons.cloud_off_rounded : Icons.error_outline_rounded,
                size: 48,
                color: Theme.of(context).colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(title, style: text.titleMedium, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(
                describeApiError(error),
                textAlign: TextAlign.center,
                style: text.bodyMedium,
              ),
              const SizedBox(height: 16),
              actions,
            ],
          ),
        ),
      ),
    );
  }
}
