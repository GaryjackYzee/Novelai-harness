import 'dart:collection';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

class VectorSearchHit<T> {
  const VectorSearchHit(this.item, this.score);
  final T item;
  final double score;
}

/// 零依赖本地向量检索：哈希词袋 + 字符 n-gram，适合中文提示词与 Danbooru 标签。
class LocalVectorSearch {
  LocalVectorSearch._();

  LocalVectorSearch._isolate();

  static final LocalVectorSearch instance = LocalVectorSearch._();

  static const int dimensions = 512;
  final LinkedHashMap<String, Float32List> _vectors =
      LinkedHashMap<String, Float32List>();

  Float32List embed(String text) {
    final cached = _vectors.remove(text);
    if (cached != null) {
      _vectors[text] = cached;
      return cached;
    }
    final vector = _embed(text);
    _vectors[text] = vector;
    while (_vectors.length > 2000) {
      _vectors.remove(_vectors.keys.first);
    }
    return vector;
  }

  /// 在后台预热词条向量，避免首次搜索把全部分词与哈希压到 UI 线程。
  Future<void> warmAsync(Iterable<String> texts) async {
    final pending = texts
        .map((text) => text.trim())
        .where((text) => text.isNotEmpty && !_vectors.containsKey(text))
        .toSet()
        .toList(growable: false);
    if (pending.isEmpty) return;
    try {
      final vectors = await Isolate.run(
        () => [for (final text in pending) LocalVectorSearch._isolate()._embed(text)],
      );
      for (var i = 0; i < pending.length; i++) {
        _vectors[pending[i]] = vectors[i];
      }
      while (_vectors.length > 2000) {
        _vectors.remove(_vectors.keys.first);
      }
    } on Object {
      // 后台预热失败时保留按需计算。
    }
  }

  Float32List _embed(String text) {
    final vector = Float32List(dimensions);
    final lower = text.toLowerCase();
    final words = RegExp(r'[a-z0-9_]+').allMatches(lower);
    for (final match in words) {
      _add(vector, match.group(0)!, 1.0);
      final token = match.group(0)!;
      if (token.length > 3) {
        for (var i = 0; i + 2 < token.length; i++) {
          _add(vector, token.substring(i, i + 3), 0.35);
        }
      }
    }
    final cjk = RegExp(r'[\u4e00-\u9fff]').allMatches(lower).toList();
    for (var i = 0; i < cjk.length; i++) {
      _add(vector, cjk[i].group(0)!, 1.2);
      if (i + 1 < cjk.length) {
        _add(vector, '${cjk[i].group(0)}${cjk[i + 1].group(0)}', 0.8);
      }
    }
    var norm = 0.0;
    for (final value in vector) {
      norm += value * value;
    }
    if (norm > 0) {
      final scale = 1 / math.sqrt(norm);
      for (var i = 0; i < vector.length; i++) {
        vector[i] *= scale;
      }
    }
    return vector;
  }

  void _add(Float32List vector, String token, double weight) {
    var hash = 2166136261;
    for (final code in token.codeUnits) {
      hash ^= code;
      hash = (hash * 16777619) & 0x7fffffff;
    }
    vector[hash % dimensions] += weight;
  }

  double cosine(Float32List a, Float32List b) {
    var dot = 0.0;
    for (var i = 0; i < dimensions; i++) {
      dot += a[i] * b[i];
    }
    return dot;
  }

  List<VectorSearchHit<T>> rank<T>(
    Iterable<T> items,
    String query,
    String Function(T item) textOf, {
    int limit = 30,
    double minScore = 0.08,
  }) {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final queryVector = embed(q);
    final hits = <VectorSearchHit<T>>[];
    for (final item in items) {
      final score = cosine(queryVector, embed(textOf(item)));
      if (score >= minScore) hits.add(VectorSearchHit(item, score));
    }
    hits.sort((a, b) => b.score.compareTo(a.score));
    return hits.take(limit).toList(growable: false);
  }
}
