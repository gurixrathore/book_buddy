import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final TextEditingController _urlController;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(
      text: ref.read(serverBaseUrlProvider),
    );
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final healthAsync = ref.watch(serverHealthProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Book Buddy Server & PostgreSQL',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _urlController,
                    decoration: const InputDecoration(
                      labelText: 'Server Base URL',
                      hintText: 'http://127.0.0.1:18085',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        label: const Text('USB (adb reverse) / Local'),
                        onPressed: () {
                          _urlController.text = 'http://127.0.0.1:18085';
                        },
                      ),
                      ActionChip(
                        label: const Text('Android Emulator (10.0.2.2)'),
                        onPressed: () {
                          _urlController.text = 'http://10.0.2.2:18085';
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: () {
                          final trimmed = _urlController.text.trim();
                          if (trimmed.isNotEmpty) {
                            ref.read(serverBaseUrlProvider.notifier).state =
                                trimmed;
                            ref.invalidate(serverHealthProvider);
                          }
                        },
                        icon: const Icon(Icons.save_rounded),
                        label: const Text('Apply & Test Connection'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  healthAsync.when(
                    loading: () => const Text('Checking server health...'),
                    error: (err, _) => Text('Connection error: $err'),
                    data: (health) => Text(
                      health.isOnline
                          ? 'Status: Connected • pgvector: ${health.pgvectorEnabled ? 'Enabled' : 'Not detected'}'
                          : 'Status: Offline (${health.errorMessage ?? 'unreachable'})',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
