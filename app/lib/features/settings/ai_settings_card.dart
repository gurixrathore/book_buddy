import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';

/// Settings → AI: model choice, personal Gemini key, connection test.
class AiSettingsCard extends ConsumerStatefulWidget {
  const AiSettingsCard({super.key});

  @override
  ConsumerState<AiSettingsCard> createState() => _AiSettingsCardState();
}

class _AiSettingsCardState extends ConsumerState<AiSettingsCard> {
  final _keyController = TextEditingController();
  bool _saving = false;
  bool _testing = false;
  bool _obscure = true;
  AiConnectionTestResult? _testResult;

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _update(UpdateAiSettingsRequest request, {String? done}) async {
    setState(() {
      _saving = true;
      _testResult = null;
    });
    try {
      await ref.read(apiClientProvider).updateAiSettings(request);
      ref.invalidate(aiSettingsProvider);
      if (request.apiKey != null) _keyController.clear();
      if (mounted && done != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(done)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save: ${describeApiError(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final result = await ref.read(apiClientProvider).testAiConnection();
      if (mounted) setState(() => _testResult = result);
    } catch (e) {
      if (mounted) {
        setState(
          () => _testResult = AiConnectionTestResult(
            ok: false,
            message: describeApiError(e),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(aiSettingsProvider);
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: settingsAsync.when(
          loading: () => const Center(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: CircularProgressIndicator(),
            ),
          ),
          error: (e, _) =>
              Text('Could not load AI settings: ${describeApiError(e)}'),
          data: (settings) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.auto_awesome_rounded),
                  const SizedBox(width: 8),
                  Text(
                    'AI summaries',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Summaries use Google Gemini and only ever see the text before '
                'your bookmark.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                key: const Key('ai_model_dropdown'),
                initialValue:
                    settings.availableModels.any(
                      (m) => m.id == settings.preferredModel,
                    )
                    ? settings.preferredModel
                    : null,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Model',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final m in settings.availableModels)
                    DropdownMenuItem(
                      value: m.id,
                      child: Text(
                        '${m.label} — ${m.description}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (id) {
                        if (id != null && id != settings.preferredModel) {
                          _update(
                            UpdateAiSettingsRequest(preferredModel: id),
                            done: 'Model saved',
                          );
                        }
                      },
              ),
              const SizedBox(height: 16),
              if (settings.hasByokKey)
                Row(
                  children: [
                    const Icon(Icons.key_rounded, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Your Gemini key is saved (${settings.byokKeyHint ?? '…'})',
                        key: const Key('ai_key_saved'),
                      ),
                    ),
                    TextButton(
                      key: const Key('remove_ai_key'),
                      onPressed: _saving
                          ? null
                          : () => _update(
                              const UpdateAiSettingsRequest(clearApiKey: true),
                              done: 'Key removed',
                            ),
                      child: const Text('Remove'),
                    ),
                  ],
                )
              else
                Text(
                  settings.hasServerFallbackKey
                      ? 'Using the server’s Gemini key. You can add your own below.'
                      : 'Add a Gemini API key to turn on summaries. Get one free '
                            'at aistudio.google.com.',
                  key: const Key('ai_key_missing'),
                ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('ai_key_field'),
                controller: _keyController,
                obscureText: _obscure,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: settings.hasByokKey
                      ? 'Replace Gemini API key'
                      : 'Gemini API key',
                  border: const OutlineInputBorder(),
                  helperText:
                      'Stored encrypted on your Book Buddy server; never shown again.',
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Show key' : 'Hide key',
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_rounded
                          : Icons.visibility_off_rounded,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const Key('save_ai_key'),
                    onPressed: _saving
                        ? null
                        : () {
                            final key = _keyController.text.trim();
                            if (key.isEmpty) return;
                            _update(
                              UpdateAiSettingsRequest(apiKey: key),
                              done: 'Key saved',
                            );
                          },
                    icon: const Icon(Icons.save_rounded),
                    label: const Text('Save key'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('test_ai_connection'),
                    onPressed: _testing || !settings.isConfigured
                        ? null
                        : _test,
                    icon: _testing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.network_check_rounded),
                    label: const Text('Test AI connection'),
                  ),
                ],
              ),
              if (_testResult != null) ...[
                const SizedBox(height: 10),
                Row(
                  key: const Key('ai_test_result'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _testResult!.ok
                          ? Icons.check_circle_rounded
                          : Icons.error_outline_rounded,
                      size: 18,
                      color: _testResult!.ok
                          ? Colors.green
                          : theme.colorScheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _testResult!.ok && _testResult!.latencyMs != null
                            ? '${_testResult!.message} (${(_testResult!.latencyMs! / 1000).toStringAsFixed(1)} s)'
                            : _testResult!.message,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
