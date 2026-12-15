import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// OpenAI 兼容 /v1/embeddings 客户端；用于可选的远程真实语义向量。
class EmbeddingClient {
  EmbeddingClient({
    required this.endpoint,
    required this.apiKey,
    required this.model,
    http.Client? httpClient,
  }) : _client = httpClient;

  final String endpoint;
  final String apiKey;
  final String model;
  final http.Client? _client;

  Uri? get _uri {
    var base = endpoint.trim();
    if (base.isEmpty) return null;
    if (!base.contains('://')) base = 'https://$base';
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (!base.endsWith('/embeddings')) base = '$base/embeddings';
    final uri = Uri.tryParse(base);
    if (uri == null || !uri.hasAuthority) return null;
    if (uri.scheme == 'http') {
      final host = uri.host.toLowerCase();
      if (host != 'localhost' && host != '127.0.0.1' && host != '::1') {
        return null;
      }
    }
    return uri;
  }

  bool get isConfigured =>
      _uri != null && apiKey.trim().isNotEmpty && model.trim().isNotEmpty;

  Future<List<Float32List>> embed(List<String> texts) async {
    final uri = _uri;
    if (uri == null || !isConfigured) {
      throw StateError('Embedding 服务未配置或地址不安全');
    }
    if (texts.isEmpty) return const [];
    final client = _client ?? http.Client();
    final ownsClient = _client == null;
    try {
      final response = await client
          .post(
            uri,
            headers: {
              'Authorization': 'Bearer ${apiKey.trim()}',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'model': model.trim(), 'input': texts}),
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError(
          'Embedding 请求失败 (HTTP ${response.statusCode})：${response.body}',
        );
      }
      final decoded = jsonDecode(response.body);
      final data = decoded is Map ? decoded['data'] : null;
      if (data is! List) throw StateError('Embedding 响应缺少 data');
      final result = <Float32List>[];
      for (final item in data) {
        final embedding = item is Map ? item['embedding'] : null;
        if (embedding is! List) throw StateError('Embedding 响应格式无效');
        final vector = Float32List(embedding.length);
        for (var i = 0; i < embedding.length; i++) {
          vector[i] = (embedding[i] as num).toDouble();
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
        result.add(vector);
      }
      if (result.length != texts.length) {
        throw StateError('Embedding 返回数量与输入不一致');
      }
      return result;
    } finally {
      if (ownsClient) client.close();
    }
  }
}
