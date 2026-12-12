import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/appearance.dart';
import '../../core/api_client.dart';
import 'ai_settings_card.dart';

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
                    key: const Key('server_url_field'),
                    controller: _urlController,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Server Base URL',
                      hintText: 'http://127.0.0.1:18085',
                      helperText:
                          'Over Wi-Fi, use your computer’s network address, '
                          'e.g. http://192.168.1.20:18085. Saved on this device.',
                      helperMaxLines: 2,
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
                  Wrap(
                    children: [
                      FilledButton.icon(
                        key: const Key('apply_server_url'),
                        onPressed: () async {
                          final url = normalizeServerUrl(_urlController.text);
                          if (url == null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Enter an address like http://192.168.1.20:18085',
                                ),
                              ),
                            );
                            return;
                          }
                          _urlController.text = url;
                          await saveServerBaseUrl(ref, url);
                          ref.invalidate(serverHealthProvider);
                        },
                        icon: const Icon(Icons.save_rounded),
                        label: const Text('Apply & Test Connection'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  healthAsync.when(
                    loading: () => const Text('Checking server health...'),
                    error: (err, _) => Text(describeApiError(err)),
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
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Appearance',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const AppearancePicker(),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          const AiSettingsCard(),
        ],
      ),
    );
  }
}
