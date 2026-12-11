import 'package:book_buddy_server/book_buddy_server.dart';

/// Embeds text as a bag of words in which words with related meanings
/// share a dimension, so "a parent kept from his child" lands near "her
/// long-lost father" without sharing a word: enough to test matching by
/// meaning without calling a model.
class FakeEmbeddingProvider implements EmbeddingProvider {
  FakeEmbeddingProvider({this.failWith});

  AiProviderException? failWith;

  /// Fail with [failWith] only this many more times (null: always).
  int? failTimes;

  /// Every embed call: the task, the texts and the titles.
  final List<({EmbeddingTask task, List<EmbeddingInput> inputs, String model})>
  calls = [];

  static const _concepts = {
    'family': [
      'father',
      'parent',
      'parents',
      'child',
      'children',
      'son',
      'daughter',
      'mother',
      'brother',
      'family',
      'sister',
    ],
    'loop': [
      'feedback',
      'loop',
      'loops',
      'cycle',
      'cycles',
      'reinforcing',
      'spiral',
      'compounding',
    ],
    'city': ['city', 'cities', 'urban', 'traffic', 'streets', 'town'],
    'secret': ['secret', 'hidden', 'truth', 'suspected', 'concealed', 'kept'],
  };

  static final _conceptOf = {
    for (final MapEntry(:key, :value) in _concepts.entries)
      for (final w in value) w: key,
  };

  @override
  String get id => 'gemini';

  int get textsEmbedded => calls.fold(0, (n, c) => n + c.inputs.length);

  @override
  Future<EmbeddingResult> embed({
    required String apiKey,
    required String model,
    required List<EmbeddingInput> inputs,
    required EmbeddingTask task,
    required int dimensions,
  }) async {
    calls.add((task: task, inputs: inputs, model: model));
    final error = failWith;
    if (error != null && (failTimes == null || failTimes! > 0)) {
      if (failTimes != null) failTimes = failTimes! - 1;
      throw error;
    }
    return EmbeddingResult(
      modelId: model,
      vectors: [for (final i in inputs) vectorFor(i.text, dimensions)],
    );
  }

  static List<double> vectorFor(String text, int dimensions) {
    final v = List<double>.filled(dimensions, 0);
    for (final m in RegExp(r'[a-z]+').allMatches(text.toLowerCase())) {
      final word = m[0]!;
      if (word.length < 3) continue;
      final concept = _conceptOf[word];
      final slot = (concept ?? word).hashCode % dimensions;
      v[slot] += concept != null ? 1.0 : 0.15;
    }
    // A constant component keeps an all-unknown text from being zero.
    v[dimensions - 1] += 0.05;
    return v;
  }
}
