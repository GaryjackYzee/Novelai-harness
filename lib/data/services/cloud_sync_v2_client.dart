import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/prompt_library_sync_models.dart';

class CloudSyncV2Exception implements Exception {
  const CloudSyncV2Exception(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Cloudflare Worker v2 批量同步协议客户端。
///
/// 只负责 /api/v2 协议和 Bearer 鉴权；本地 scope 编解码与冲突合并由上层注入。
class CloudSyncV2Client {
  CloudSyncV2Client({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
  }) : _injectedClient = httpClient;

  final http.Client? _injectedClient;
  final Duration timeout;

  /// 读取健康信息与 scope 版本。
  Future<Map<String, dynamic>> health(
    PromptLibrarySyncConfig config,
  ) => _request('GET', config, '/api/health');

  /// 批量拉取。
  Future<Map<String, dynamic>> pull(
    PromptLibrarySyncConfig config, {
    List<String> scopes = const [
      'prompt_library',
      'prompt_inbox',
      'library_vectors',
      'preferences',
      'usage_ledger',
    ],
    Map<String, int>? cursors,
    List<String> fullScopes = const [],
  }) => _request('POST', config, '/api/v2/sync/pull', {
    'namespace': config.normalizedNamespace,
    'scopes': scopes,
    if (cursors != null && cursors.isNotEmpty) 'cursors': cursors,
    if (fullScopes.isNotEmpty) 'fullScopes': fullScopes,
  });

  /// 批量推送；[payload] 直接遵循 Worker v2 的 scope 结构。
  Future<Map<String, dynamic>> push(
    PromptLibrarySyncConfig config,
    Map<String, dynamic> payload, {
    String mode = 'merge',
  }) => _request('POST', config, '/api/v2/sync/push', {
    ...payload,
    'namespace': config.normalizedNamespace,
    'mode': mode,
  });

  Future<Map<String, dynamic>> _request(
    String method,
    PromptLibrarySyncConfig config,
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    if (!config.isConfigured) {
      throw const CloudSyncV2Exception('同步服务地址或 Token 未配置');
    }
    final uri = config.resolveApiUri(path);
    if (uri == null) {
      throw const CloudSyncV2Exception('同步服务地址格式无效（远程地址需 HTTPS）');
    }
    final headers = <String, String>{
      'Accept': 'application/json',
      'Authorization': 'Bearer ${config.token.trim()}',
      if (body != null) 'Content-Type': 'application/json',
    };
    final client = _injectedClient ?? http.Client();
    final ownsClient = _injectedClient == null;
    try {
      final request = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) request.body = jsonEncode(body);
      final streamed = await client.send(request).timeout(timeout);
      final response = await http.Response.fromStream(streamed).timeout(timeout);
      final decoded = response.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(response.body);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final message = decoded is Map
            ? '${decoded['error'] ?? decoded['message'] ?? response.body}'
            : response.body;
        throw CloudSyncV2Exception(
          '同步服务请求失败 (HTTP ${response.statusCode})：$message',
        );
      }
      if (decoded is! Map) {
        throw const CloudSyncV2Exception('同步服务返回了非对象响应');
      }
      return Map<String, dynamic>.from(decoded);
    } on CloudSyncV2Exception {
      rethrow;
    } on Object catch (error) {
      throw CloudSyncV2Exception('同步服务请求异常：$error');
    } finally {
      if (ownsClient) client.close();
    }
  }
}
