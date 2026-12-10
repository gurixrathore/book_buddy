import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';

class BookCoverArtwork extends StatelessWidget {
  const BookCoverArtwork({
    super.key,
    required this.title,
    this.authors = const [],
    this.primaryImageUrl,
    this.fallbackImageUrl,
    this.medium = BookMedium.physical,
    this.borderRadius = 10,
  });

  final String title;
  final List<String> authors;
  final String? primaryImageUrl;
  final String? fallbackImageUrl;
  final BookMedium medium;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final primary = primaryImageUrl?.trim();
    final fallback = fallbackImageUrl?.trim();

    Widget content;
    if (primary != null && primary.isNotEmpty) {
      content = Image.network(
        primary,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        errorBuilder: (context, _, _) {
          if (fallback != null && fallback.isNotEmpty && fallback != primary) {
            return Image.network(
              fallback,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              errorBuilder: (context, _, _) => _PlaceholderSpine(
                title: title,
                authors: authors,
                medium: medium,
              ),
            );
          }
          return _PlaceholderSpine(
            title: title,
            authors: authors,
            medium: medium,
          );
        },
      );
    } else if (fallback != null && fallback.isNotEmpty) {
      content = Image.network(
        fallback,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        errorBuilder: (context, _, _) => _PlaceholderSpine(
          title: title,
          authors: authors,
          medium: medium,
        ),
      );
    } else {
      content = _PlaceholderSpine(
        title: title,
        authors: authors,
        medium: medium,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: content,
    );
  }
}

class _PlaceholderSpine extends StatelessWidget {
  const _PlaceholderSpine({
    required this.title,
    required this.authors,
    required this.medium,
  });

  final String title;
  final List<String> authors;
  final BookMedium medium;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer,
            scheme.secondaryContainer,
          ],
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            color: scheme.primary.withValues(alpha: 0.35),
          ),
          Expanded(
            // Small thumbnails (e.g. search results) drop the icon/author
            // and let the title shrink, so long titles never overflow.
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxHeight < 120;
                final textTheme = Theme.of(context).textTheme;
                return ClipRect(
                  child: Padding(
                    padding: EdgeInsets.all(compact ? 5 : 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: compact
                          ? MainAxisAlignment.end
                          : MainAxisAlignment.spaceBetween,
                      children: [
                        if (!compact)
                          Icon(
                            medium == BookMedium.ebook
                                ? Icons.tablet_mac_rounded
                                : Icons.menu_book_rounded,
                            size: 20,
                            color: scheme.onPrimaryContainer.withValues(
                              alpha: 0.75,
                            ),
                          ),
                        Flexible(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Flexible(
                                child: Text(
                                  title,
                                  maxLines: compact ? 4 : 3,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      (compact
                                              ? textTheme.labelSmall
                                              : textTheme.labelMedium)
                                          ?.copyWith(
                                            color: scheme.onPrimaryContainer,
                                            fontWeight: FontWeight.w700,
                                          ),
                                ),
                              ),
                              if (!compact && authors.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  authors.first,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.labelSmall?.copyWith(
                                    color: scheme.onPrimaryContainer
                                        .withValues(alpha: 0.8),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
