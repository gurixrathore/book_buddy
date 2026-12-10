import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';

/// A short multiple-choice retention quiz: a cool-down on what was just read
/// (before shelving) or a warm-up on everything so far (before resuming).
class TriviaScreen extends ConsumerStatefulWidget {
  const TriviaScreen({super.key, required this.bookId, required this.mode});

  final String bookId;
  final TriviaMode mode;

  @override
  ConsumerState<TriviaScreen> createState() => _TriviaScreenState();
}

class _TriviaScreenState extends ConsumerState<TriviaScreen> {
  TriviaSession? _session;
  Object? _error;
  int _index = 0;
  bool _answering = false;
  bool _showScore = false;

  bool get _coolDown => widget.mode == TriviaMode.preShelf;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() {
      _session = null;
      _error = null;
      _index = 0;
      _showScore = false;
    });
    try {
      final session = await ref
          .read(apiClientProvider)
          .generateTrivia(widget.bookId, widget.mode);
      if (!mounted) return;
      setState(() => _session = session);
      ref.invalidate(triviaHistoryProvider(widget.bookId));
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  Future<void> _answer(TriviaQuestion q, int option) async {
    if (_answering || q.isAnswered) return;
    setState(() => _answering = true);
    try {
      final updated = await ref
          .read(apiClientProvider)
          .answerTrivia(_session!.id, q.id, option);
      if (!mounted) return;
      final result = updated.questions.firstWhere((x) => x.id == q.id);
      HapticFeedback.selectionClick();
      setState(() {
        _session = updated;
        _answering = false;
      });
      if (result.isCorrect) HapticFeedback.lightImpact();
      if (updated.isCompleted) {
        ref.invalidate(triviaHistoryProvider(widget.bookId));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _answering = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not save your answer: ${describeApiError(e)}'),
        ),
      );
    }
  }

  void _next() {
    final session = _session!;
    if (_index + 1 < session.questions.length) {
      setState(() => _index++);
    } else {
      setState(() => _showScore = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final title = _coolDown ? 'Cool-down quiz' : 'Warm-up quiz';
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          if (session != null && !_showScore)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Text(
                  '${_index + 1} / ${session.questions.length}',
                  key: const Key('trivia_progress'),
                ),
              ),
            ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: _error != null
              ? _TriviaError(
                  error: _error!,
                  bookId: widget.bookId,
                  onRetry: _generate,
                )
              : session == null
              ? _Loading(coolDown: _coolDown)
              : _showScore
              ? _ScoreCard(session: session, coolDown: _coolDown)
              : _QuestionCard(
                  key: ValueKey(session.questions[_index].id),
                  question: session.questions[_index],
                  isLast: _index + 1 == session.questions.length,
                  busy: _answering,
                  onAnswer: (i) => _answer(session.questions[_index], i),
                  onNext: _next,
                ),
        ),
      ),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading({required this.coolDown});

  final bool coolDown;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        key: const Key('trivia_loading'),
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 48),
          const CircularProgressIndicator(),
          const SizedBox(height: 20),
          Text(
            coolDown
                ? 'Writing a few questions on what you just read…'
                : 'Writing a few questions on what you’ve read so far…',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            'Only pages before your bookmark are used.',
            style: Theme.of(context).textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          TextButton(
            key: const Key('trivia_skip'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Skip'),
          ),
        ],
      ),
    );
  }
}

class _QuestionCard extends StatelessWidget {
  const _QuestionCard({
    super.key,
    required this.question,
    required this.isLast,
    required this.busy,
    required this.onAnswer,
    required this.onNext,
  });

  final TriviaQuestion question;
  final bool isLast;
  final bool busy;
  final ValueChanged<int> onAnswer;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final answered = question.isAnswered;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        if (question.chapterLabel != null)
          Align(
            alignment: Alignment.centerLeft,
            child: Chip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.menu_book_rounded, size: 16),
              label: Text(question.chapterLabel!),
            ),
          ),
        const SizedBox(height: 8),
        Text(
          question.questionText,
          key: const Key('trivia_question'),
          style: text.titleLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 20),
        for (var i = 0; i < question.options.length; i++) ...[
          _OptionTile(
            key: Key('trivia_option_$i'),
            label: question.options[i],
            letter: String.fromCharCode(65 + i),
            state: !answered
                ? _OptionState.open
                : i == question.correctOptionIndex
                ? _OptionState.correct
                : i == question.selectedOptionIndex
                ? _OptionState.wrong
                : _OptionState.dimmed,
            onTap: answered || busy ? null : () => onAnswer(i),
          ),
          const SizedBox(height: 10),
        ],
        if (answered) ...[
          const SizedBox(height: 6),
          Card(
            key: const Key('trivia_feedback'),
            color: question.isCorrect
                ? scheme.primaryContainer
                : scheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    question.isCorrect ? 'Right!' : 'Not quite.',
                    style: text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: question.isCorrect
                          ? scheme.onPrimaryContainer
                          : scheme.onErrorContainer,
                    ),
                  ),
                  if ((question.explanation ?? '').isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      question.explanation!,
                      style: TextStyle(
                        color: question.isCorrect
                            ? scheme.onPrimaryContainer
                            : scheme.onErrorContainer,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              key: const Key('trivia_next'),
              onPressed: onNext,
              icon: Icon(
                isLast ? Icons.flag_rounded : Icons.arrow_forward_rounded,
              ),
              label: Text(isLast ? 'See score' : 'Next'),
            ),
          ),
        ],
      ],
    );
  }
}

enum _OptionState { open, correct, wrong, dimmed }

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    super.key,
    required this.label,
    required this.letter,
    required this.state,
    required this.onTap,
  });

  final String label;
  final String letter;
  final _OptionState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (Color bg, Color fg, IconData? icon) = switch (state) {
      _OptionState.open => (
        scheme.surfaceContainerHigh,
        scheme.onSurface,
        null,
      ),
      _OptionState.correct => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        Icons.check_circle_rounded,
      ),
      _OptionState.wrong => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        Icons.cancel_rounded,
      ),
      _OptionState.dimmed => (
        scheme.surfaceContainerLow,
        scheme.onSurface.withValues(alpha: 0.55),
        null,
      ),
    };
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(
            children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: fg.withValues(alpha: 0.12),
                child: Text(
                  letter,
                  style: TextStyle(color: fg, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(label, style: TextStyle(color: fg, fontSize: 16)),
              ),
              if (icon != null) ...[
                const SizedBox(width: 8),
                Icon(icon, color: fg),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ScoreCard extends StatelessWidget {
  const _ScoreCard({required this.session, required this.coolDown});

  final TriviaSession session;
  final bool coolDown;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final total = session.questions.length;
    final correct = session.questions.where((q) => q.isCorrect).length;
    final ratio = total == 0 ? 0.0 : correct / total;
    final message = ratio >= 0.8
        ? 'Great recall — this is sticking.'
        : ratio >= 0.5
        ? 'Solid. A quick look back at the ones you missed will help.'
        : coolDown
        ? 'Worth a quick skim of those pages before you move on.'
        : 'A quick skim of the last chapter may help before you dive in.';
    final missed = session.questions.where((q) => !q.isCorrect).toList();

    return ListView(
      key: const Key('trivia_score'),
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 32),
      children: [
        Center(
          child: SizedBox(
            width: 140,
            height: 140,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CircularProgressIndicator(
                  value: ratio,
                  strokeWidth: 10,
                  backgroundColor: scheme.surfaceContainerHighest,
                ),
                Center(
                  child: Text(
                    '$correct/$total',
                    key: const Key('trivia_score_text'),
                    style: text.displaySmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text('retained', textAlign: TextAlign.center, style: text.titleMedium),
        const SizedBox(height: 12),
        Text(message, textAlign: TextAlign.center, style: text.bodyLarge),
        if (missed.isNotEmpty) ...[
          const SizedBox(height: 24),
          Text('To revisit', style: text.titleSmall),
          const SizedBox(height: 8),
          for (final q in missed)
            Card(
              child: ListTile(
                title: Text(q.questionText),
                subtitle: Text(
                  [
                    if (q.correctOptionIndex != null)
                      'Answer: ${q.options[q.correctOptionIndex!]}',
                    ?q.chapterLabel,
                  ].join(' · '),
                ),
              ),
            ),
        ],
        const SizedBox(height: 24),
        FilledButton(
          key: const Key('trivia_done'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(coolDown ? 'Done' : 'Start reading'),
        ),
      ],
    );
  }
}

class _TriviaError extends StatelessWidget {
  const _TriviaError({
    required this.error,
    required this.bookId,
    required this.onRetry,
  });

  final Object error;
  final String bookId;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final code = apiErrorCode(error);
    final scheme = Theme.of(context).colorScheme;
    final (String label, VoidCallback action)? fix = switch (code) {
      'ai_invalidKey' => ('Open AI settings', () => context.push('/settings')),
      'no_virtual_copy' => (
        'Link a virtual copy',
        () => openBookPage(context, '/books/$bookId/virtual-copy'),
      ),
      'no_bookmark' ||
      'no_new_reading' ||
      'too_little_read' ||
      'nothing_read' => null,
      _ => ('Try again', onRetry),
    };
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          key: const Key('trivia_error'),
          color: scheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        describeApiError(error),
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                    if (fix != null)
                      FilledButton.tonal(
                        key: const Key('trivia_error_action'),
                        onPressed: fix.$2,
                        child: Text(fix.$1),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
