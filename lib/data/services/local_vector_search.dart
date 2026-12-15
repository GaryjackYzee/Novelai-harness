import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'embedding_client.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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
  EmbeddingClient? _remote;
  String _remoteModel = '';
  bool remoteOnly = false;
  final LinkedHashMap<String, Float32List> _remoteVectors =
      LinkedHashMap<String, Float32List>();
  final LinkedHashMap<String, Float32List> _vectors =
      LinkedHashMap<String, Float32List>();

  void configureEmbedding(EmbeddingClient? client, {String mode = 'auto'}) {
    remoteOnly = mode == 'remote';
    final next = client != null && client.isConfigured ? client : null;
    final nextModel = next?.model ?? '';
    if (nextModel != _remoteModel) {
      // 不同模型维度/语义空间不通用，切换时必须清空旧缓存。
      _remoteVectors.clear();
    }
    _remote = next;
    _remoteModel = nextModel;
  }

  Future<File> _cacheFile() async {
    final root = await getApplicationSupportDirectory();
    return File(p.join(root.path, 'embedding_vector_cache.json'));
  }

  Future<void> loadRemoteCache() async {
    if (_remote == null || _remoteModel.isEmpty) return;
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map || data['model'] != _remoteModel) return;
      final vectors = data['vectors'];
      if (vectors is! Map) return;
      for (final entry in vectors.entries) {
        if (entry.value is! List) continue;
        final values = (entry.value as List).whereType<num>().toList();
        if (values.length != dimensions) continue;
        _remoteVectors[entry.key.toString()] = Float32List.fromList(
          values.map((e) => e.toDouble()).toList(),
        );
      }
      while (_remoteVectors.length > 1500) {
        _remoteVectors.remove(_remoteVectors.keys.first);
      }
    } on Object {
      // 缓存损坏或平台不支持时按需重建。
    }
  }

  Future<void> saveRemoteCache() async {
    if (_remote == null || _remoteModel.isEmpty) return;
    try {
      final file = await _cacheFile();
      await file.writeAsString(
        jsonEncode({
          'model': _remoteModel,
          'vectors': {
            for (final entry in _remoteVectors.entries)
              entry.key: entry.value.toList(growable: false),
          },
        }),
        flush: true,
      );
    } on Object {
      // best-effort
    }
  }

  bool get hasRemoteEmbedding => _remote != null;

  /// 使用真实 Embedding 计算文档/查询分数；失败返回 null，由调用方保留本地哈希结果。
  Future<Map<String, double>?> remoteScores(
    String query,
    Map<String, String> texts,
  ) async {
    final client = _remote;
    if (client == null || texts.isEmpty) return null;
    try {
      final q = (await client.embed([query])).first;
      final missing = <String, String>{};
      for (final entry in texts.entries) {
        if (!_remoteVectors.containsKey(entry.value)) {
          missing[entry.key] = entry.value;
        }
      }
      if (missing.isNotEmpty) {
        final values = missing.values.toList(growable: false);
        final vectors = await client.embed(values);
        for (var i = 0; i < values.length; i++) {
          _remoteVectors[values[i]] = vectors[i];
        }
        while (_remoteVectors.length > 1500) {
          _remoteVectors.remove(_remoteVectors.keys.first);
        }
        await saveRemoteCache();
      }
      return {
        for (final entry in texts.entries)
          entry.key: cosine(q, _remoteVectors[entry.value]!),
      };
    } on Object {
      return null;
    }
  }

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
