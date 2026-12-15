import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novelai_harness/data/models/prompt_library_sync_models.dart';
import 'package:novelai_harness/data/services/cloud_sync_v2_client.dart';

void main() {
  test('pull uses v2 endpoint, bearer token, namespace and cursors', () async {
    late http.Request captured;
    final client = CloudSyncV2Client(
      httpClient: MockClient((request) async {
        captured = request;
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );
    const config = PromptLibrarySyncConfig(
      endpoint: 'https://sync.example.workers.dev',
      token: 'tok',
      namespace: 'work',
    );
    await client.pull(config, cursors: {'prompt_library': 3});
    expect(captured.url.path, '/api/v2/sync/pull');
    expect(captured.headers['Authorization'], 'Bearer tok');
    final body = jsonDecode(captured.body) as Map<String, dynamic>;
    expect(body['namespace'], 'work');
    expect(body['cursors'], {'prompt_library': 3});
  });

  test('rejects remote http endpoint', () {
    const config = PromptLibrarySyncConfig(
      endpoint: 'http://remote.example.com',
      token: 'tok',
    );
    expect(config.resolveApiUri('/api/health'), isNull);
  });
}
