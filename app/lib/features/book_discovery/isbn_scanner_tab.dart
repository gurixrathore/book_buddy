import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/api_client.dart';
import 'confirm_add_book_sheet.dart';

class IsbnScannerTab extends ConsumerStatefulWidget {
  const IsbnScannerTab({
    super.key,
    required this.onBookAdded,
    required this.onFallbackToManualWithIsbn,
    this.enableLiveCamera = true,
  });

  final ValueChanged<Book> onBookAdded;
  final ValueChanged<String> onFallbackToManualWithIsbn;
  final bool enableLiveCamera;

  @override
  ConsumerState<IsbnScannerTab> createState() => _IsbnScannerTabState();
}

class _IsbnScannerTabState extends ConsumerState<IsbnScannerTab> {
  final TextEditingController _isbnController = TextEditingController();
  MobileScannerController? _scannerController;
  bool _lookingUp = false;
  String? _lastScannedIsbn;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    if (widget.enableLiveCamera) {
      _scannerController = MobileScannerController(
        formats: const [
          BarcodeFormat.ean13,
          BarcodeFormat.upcA,
        ],
      );
    }
  }

  @override
  void dispose() {
    _isbnController.dispose();
    _scannerController?.dispose();
    super.dispose();
  }

  Future<void> _lookupIsbnCode(String rawInput) async {
    final clean = IsbnUtils.normalize(rawInput);
    if (!IsbnUtils.isValidIsbn(clean)) {
      setState(() {
        _statusMessage =
            '"$rawInput" is not a valid 10- or 13-digit ISBN check code.';
      });
      return;
    }

    if (_lookingUp) return;
    setState(() {
      _lookingUp = true;
      _statusMessage = 'Looking up ISBN $clean...';
    });
    HapticFeedback.mediumImpact();

    try {
      final api = ref.read(apiClientProvider);
      final lookup = await api.lookupIsbn(clean);
      if (!mounted) return;
      setState(() {
        _lookingUp = false;
        _statusMessage = null;
      });

      if (lookup.result != null) {
        final addedOrSelected = await ConfirmAddBookSheet.show(
          context,
          discovered: lookup.result!,
          existingShelfBook: lookup.existingShelfBook,
        );
        if (addedOrSelected != null && mounted) {
          widget.onBookAdded(addedOrSelected);
        } else {
          _lastScannedIsbn = null;
        }
      } else if (lookup.existingShelfBook != null) {
        widget.onBookAdded(lookup.existingShelfBook!);
      } else {
        setState(() {
          _statusMessage =
              'No catalog match found for ISBN $clean. You can add it manually.';
        });
        _promptManualFallback(clean);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _lookingUp = false;
        _statusMessage = 'Lookup failed: $e';
        _lastScannedIsbn = null;
      });
    }
  }

  void _promptManualFallback(String isbn) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('ISBN $isbn not found in catalog.'),
        action: SnackBarAction(
          label: 'Fill Manual Form',
          onPressed: () => widget.onFallbackToManualWithIsbn(isbn),
        ),
      ),
    );
  }

  void _onBarcodeDetect(BarcodeCapture capture) {
    if (_lookingUp) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      final clean = IsbnUtils.normalize(raw);
      if (!IsbnUtils.isValidIsbn(clean)) continue;
      if (clean == _lastScannedIsbn) continue;

      _lastScannedIsbn = clean;
      _isbnController.text = clean;
      _lookupIsbnCode(clean);
      break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _scannerController;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: controller == null
                  ? _CameraFallbackPlaceholder()
                  : Stack(
                      fit: StackFit.expand,
                      children: [
                        MobileScanner(
                          controller: controller,
                          onDetect: _onBarcodeDetect,
                          errorBuilder: (context, error, _) {
                            return _CameraFallbackPlaceholder(
                              details: error.errorDetails?.message,
                            );
                          },
                        ),
                        Center(
                          child: Container(
                            width: 250,
                            height: 140,
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.85),
                                width: 2.5,
                              ),
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 12,
                          right: 12,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton.filledTonal(
                                tooltip: 'Toggle Flash',
                                onPressed: () => controller.toggleTorch(),
                                icon: const Icon(Icons.flash_on_rounded),
                              ),
                              const SizedBox(width: 8),
                              IconButton.filledTonal(
                                tooltip: 'Switch Camera',
                                onPressed: () => controller.switchCamera(),
                                icon: const Icon(Icons.cameraswitch_rounded),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          bottom: 12,
                          left: 16,
                          right: 16,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Text(
                              'Align the book’s back-cover ISBN barcode inside the frame',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('isbn_manual_input'),
                  controller: _isbnController,
                  textInputAction: TextInputAction.search,
                  onSubmitted: _lookupIsbnCode,
                  decoration: const InputDecoration(
                    labelText: 'Or type / paste ISBN-10 or ISBN-13',
                    hintText: 'e.g. 978-0-441-17271-9',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.qr_code_rounded),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                key: const Key('isbn_lookup_button'),
                onPressed: _lookingUp
                    ? null
                    : () => _lookupIsbnCode(_isbnController.text),
                icon: _lookingUp
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.search_rounded),
                label: const Text('Lookup'),
              ),
            ],
          ),
          if (_statusMessage != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _statusMessage!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (_isbnController.text.trim().isNotEmpty && !_lookingUp)
                  TextButton(
                    onPressed: () => widget.onFallbackToManualWithIsbn(
                      IsbnUtils.normalize(_isbnController.text),
                    ),
                    child: const Text('Add Manually'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CameraFallbackPlaceholder extends StatelessWidget {
  const _CameraFallbackPlaceholder({this.details});

  final String? details;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surfaceContainerHighest,
      padding: const EdgeInsets.all(24),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.qr_code_scanner_rounded, size: 52, color: scheme.primary),
          const SizedBox(height: 12),
          Text(
            'Camera scanner unavailable',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            details ??
                'Grant camera access to scan barcodes live, or type/paste the ISBN below.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
