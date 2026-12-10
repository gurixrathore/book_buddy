import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';

/// Picks a file from the device. Overridable in tests.
typedef VirtualCopyFilePicker =
    Future<({String name, List<int> bytes})?> Function();

Future<({String name, List<int> bytes})?> _defaultFilePicker() async {
  final files = await FilePicker.pickFiles(
    dialogTitle: 'Choose an ebook',
    type: FileType.custom,
    allowedExtensions: const ['epub', 'pdf', 'txt', 'html', 'htm', 'xhtml'],
  );
  if (files.isEmpty) return null;
  final file = files.first;
  return (name: file.name, bytes: await file.readAsBytes());
}

final virtualCopyFilePickerProvider = Provider<VirtualCopyFilePicker>(
  (ref) => _defaultFilePicker,
);

const int _maxUploadBytes = 80 * 1024 * 1024;

/// Bottom sheet for attaching a virtual copy to a book: a free Project
/// Gutenberg edition, any downloadable URL, or a local file.
class LinkVirtualCopySheet extends ConsumerStatefulWidget {
  const LinkVirtualCopySheet({super.key, required this.book});

  final Book book;

  static Future<VirtualCopyOverview?> show(
    BuildContext context, {
    required Book book,
  }) {
    return showModalBottomSheet<VirtualCopyOverview>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => LinkVirtualCopySheet(book: book),
    );
  }

  @override
  ConsumerState<LinkVirtualCopySheet> createState() =>
      _LinkVirtualCopySheetState();
}

class _LinkVirtualCopySheetState extends ConsumerState<LinkVirtualCopySheet> {
  final _urlController = TextEditingController();
  String? _busyMessage;
  String? _error;

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _run(
    String busyMessage,
    Future<VirtualCopyOverview> Function(BookBuddyApiClient api) action,
  ) async {
    setState(() {
      _busyMessage = busyMessage;
      _error = null;
    });
    try {
      final overview = await action(ref.read(apiClientProvider));
      ref.invalidate(virtualCopyProvider(widget.book.id));
      ref.invalidate(bookDetailProvider(widget.book.id));
      ref.invalidate(bookshelfListProvider);
      if (!mounted) return;
      Navigator.of(context).pop(overview);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busyMessage = null;
        _error = describeApiError(e);
      });
    }
  }

  void _linkCandidate(FreeEbookCandidate candidate) {
    final url = candidate.preferredDownloadUrl;
    if (url == null) return;
    _run(
      'Downloading "${candidate.title}" from Project Gutenberg and splitting chapters…',
      (api) => api.linkVirtualCopyUrl(
        widget.book.id,
        url,
        sourceType: VirtualCopySourceType.gutenberg,
      ),
    );
  }

  void _linkUrl() {
    final url = _urlController.text.trim();
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      setState(() => _error = 'Enter a full http(s) link to an ebook file.');
      return;
    }
    _run(
      'Downloading and parsing the ebook…',
      (api) => api.linkVirtualCopyUrl(widget.book.id, url),
    );
  }

  Future<void> _pickFile() async {
    setState(() => _error = null);
    final ({String name, List<int> bytes})? picked;
    try {
      picked = await ref.read(virtualCopyFilePickerProvider)();
    } catch (e) {
      setState(() => _error = 'Could not open the file: $e');
      return;
    }
    if (picked == null) return;
    if (picked.bytes.length > _maxUploadBytes) {
      setState(() => _error = 'That file is larger than the 80 MB limit.');
      return;
    }
    final file = picked;
    _run(
      'Uploading "${file.name}" and splitting chapters…',
      (api) => api.uploadVirtualCopy(
        widget.book.id,
        fileName: file.name,
        bytes: file.bytes,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final busy = _busyMessage != null;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
          maxWidth: 640,
        ),
        child: busy
            ? Padding(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 48),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 20),
                    Text(
                      _busyMessage!,
                      key: const Key('link_busy_message'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge,
                    ),
                  ],
                ),
              )
            : ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
                children: [
                  Text(
                    'Link a Virtual Copy',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Attach an ebook of "${widget.book.title}" so Book Buddy can '
                    'line up your bookmarks with the text. Anything past your '
                    'bookmark stays hidden unless you choose to read ahead.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      key: const Key('link_error'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _error!,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  _SectionHeader(
                    icon: Icons.public_rounded,
                    title: 'Free public-domain editions',
                  ),
                  const SizedBox(height: 8),
                  _FreeEbookSuggestions(
                    bookId: widget.book.id,
                    onLink: _linkCandidate,
                  ),
                  const SizedBox(height: 22),
                  _SectionHeader(
                    icon: Icons.link_rounded,
                    title: 'From a link',
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('virtual_copy_url_input'),
                          controller: _urlController,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            hintText: 'https://…/book.epub',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onSubmitted: (_) => _linkUrl(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.tonal(
                        key: const Key('virtual_copy_url_submit'),
                        onPressed: _linkUrl,
                        child: const Text('Link'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  _SectionHeader(
                    icon: Icons.upload_file_rounded,
                    title: 'From a file on this device',
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('virtual_copy_pick_file'),
                    onPressed: _pickFile,
                    icon: const Icon(Icons.folder_open_rounded),
                    label: const Text('Choose EPUB, PDF, TXT or HTML'),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'DRM-protected ebooks and scanned (image-only) PDFs can’t be read.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 18, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _FreeEbookSuggestions extends ConsumerWidget {
  const _FreeEbookSuggestions({required this.bookId, required this.onLink});

  final String bookId;
  final ValueChanged<FreeEbookCandidate> onLink;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(freeEbooksProvider(bookId));
    final theme = Theme.of(context);
    return async.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Searching Project Gutenberg… this can take up to 20 seconds.',
              ),
            ),
          ],
        ),
      ),
      error: (e, _) => Row(
        key: const Key('free_ebooks_error'),
        children: [
          Icon(
            Icons.cloud_off_rounded,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Project Gutenberg is slow or unavailable right now. '
              'Try again, or use a link or file below.',
              style: theme.textTheme.bodySmall,
            ),
          ),
          TextButton(
            key: const Key('free_ebooks_retry'),
            onPressed: () => ref.invalidate(freeEbooksProvider(bookId)),
            child: const Text('Retry'),
          ),
        ],
      ),
      data: (candidates) {
        if (candidates.isEmpty) {
          return Text(
            'No free edition found. Most books still under copyright won’t '
            'appear here — use a link or a file instead.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          );
        }
        return Column(
          children: [
            for (final c in candidates)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  key: Key('free_ebook_${c.gutenbergId}'),
                  title: Text(
                    c.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      if (c.authors.isNotEmpty) c.authors.join(', '),
                      c.preferredFormat.wireValue.toUpperCase(),
                      '${c.downloadCount} downloads',
                    ].join(' · '),
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: () => onLink(c),
                    child: const Text('Link'),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
