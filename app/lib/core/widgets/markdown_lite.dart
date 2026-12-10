import 'package:flutter/material.dart';

/// Small Markdown subset for notes and AI summaries: `#`–`###` headings,
/// **bold**, *italic*, `code`, and "- " / "* " bullet lines. Anything else
/// is shown as written.
class MarkdownLite extends StatelessWidget {
  const MarkdownLite(this.source, {super.key, this.selectable = false});

  final String source;

  /// Lets the reader select and copy text (used for summaries).
  final bool selectable;

  static final _inline = RegExp(r'\*\*(.+?)\*\*|\*(.+?)\*|`(.+?)`');
  static final _bullet = RegExp(r'^\s*[-*] ');
  static final _heading = RegExp(r'^(#{1,3})\s+(.*)$');

  List<InlineSpan> _spans(String line, TextStyle base) {
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _inline.allMatches(line)) {
      if (m.start > last) {
        spans.add(TextSpan(text: line.substring(last, m.start)));
      }
      if (m.group(1) != null) {
        spans.add(
          TextSpan(
            text: m.group(1),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      } else if (m.group(2) != null) {
        spans.add(
          TextSpan(
            text: m.group(2),
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: m.group(3),
            style: base.copyWith(fontFamily: 'monospace'),
          ),
        );
      }
      last = m.end;
    }
    if (last < line.length) spans.add(TextSpan(text: line.substring(last)));
    return spans;
  }

  Widget _text(TextSpan span) =>
      selectable ? SelectableText.rich(span) : Text.rich(span);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final base = theme.bodyMedium ?? const TextStyle();
    final children = <Widget>[];
    var afterBreak = true; // at the start, or right after a heading/blank
    for (final line in source.trim().split('\n')) {
      // Headings and bullets carry their own spacing; keep at most one
      // blank line elsewhere.
      if (line.trim().isEmpty) {
        if (!afterBreak) children.add(const SizedBox(height: 8));
        afterBreak = true;
        continue;
      }
      final heading = _heading.firstMatch(line);
      afterBreak = heading != null;
      if (heading != null) {
        final level = heading.group(1)!.length;
        final style =
            (level == 1
                    ? theme.titleLarge
                    : level == 2
                    ? theme.titleMedium
                    : theme.titleSmall)
                ?.copyWith(fontWeight: FontWeight.w700) ??
            base;
        children.add(
          Padding(
            padding: EdgeInsets.only(top: children.isEmpty ? 0 : 12, bottom: 4),
            child: _text(
              TextSpan(
                style: style,
                children: _spans(heading.group(2)!, style),
              ),
            ),
          ),
        );
      } else if (_bullet.hasMatch(line)) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('•  ', style: base),
                Expanded(
                  child: _text(
                    TextSpan(
                      style: base,
                      children: _spans(line.replaceFirst(_bullet, ''), base),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      } else {
        children.add(
          _text(TextSpan(style: base, children: _spans(line, base))),
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}
