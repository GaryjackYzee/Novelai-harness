import 'package:flutter/foundation.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:msgpack_dart/msgpack_dart.dart' as msgpack;
import '../models/novelai_models.dart';
import 'isolated_compute.dart';

/// 异步并发互斥锁 (保证严格单并发，防止触发官方 429)
class AsyncLock {
  Completer<void>? _completer;

  Future<void> acquire() async {
    while (_completer != null) {
      await _completer!.future;
    }
    _completer = Completer<void>();
  }

  void release() {
    final c = _completer;
    _completer = null;
    c?.complete();
  }

  Future<T> runExclusive<T>(Future<T> Function() callback) async {
    await acquire();
    try {
      return await callback();
    } finally {
      release();
    }
  }
}

/// NovelAI 官方 API 服务
class NovelAiService {
  static const String _host = 'https://image.novelai.net';
  static const String _generateEndpoint = '$_host/ai/generate-image';
  static const String _generateStreamEndpoint =
      '$_host/ai/generate-image-stream';
  static const String _upscaleEndpoint = '$_host/ai/upscale';

  /// V5 换代后 /ai/upscale 使用的固定模型与去模糊参数 (服务端不再接受 scale)
  static const String _upscaleModel = 'nai-diffusion-5-curated';
  static const int _upscaleDeclaredBlurSigma = 0;
  static const String _tagsEndpoint = '$_host/ai/generate-image/suggest-tags';
  static const String _userDataEndpoint = '$_host/user/data';

  static const Duration defaultRequestTimeout = Duration(seconds: 120);
  static const Duration defaultStreamIdleTimeout = Duration(seconds: 90);
  static const Duration defaultMetaTimeout = Duration(seconds: 25);

  static const String _correlationChars =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  static final Random _random = Random.secure();

  /// 超分请求上限 (图片上传 + 处理 + 回传)
  static const Duration _upscaleTimeout = Duration(minutes: 3);

  final AsyncLock _lock = AsyncLock();

  /// 同一账号、同一进程内已上传图片的缓存键（只存键，不存图片）。
  /// 账号切换时清空；第三方中转站不使用该缓存。
  final Map<String, String> _uploadTokens = <String, String>{};
  String _uploadTokenOwner = '';
  final http.Client _httpClient;
  final bool _ownsClient;
  final Duration requestTimeout;
  final Duration streamIdleTimeout;
  final Duration metaTimeout;
  final Duration retryDelay;

  NovelAiService({
    http.Client? httpClient,
    this.requestTimeout = defaultRequestTimeout,
    this.streamIdleTimeout = defaultStreamIdleTimeout,
    this.metaTimeout = defaultMetaTimeout,
    this.retryDelay = const Duration(milliseconds: 2500),
  }) : _httpClient = httpClient ?? http.Client(),
       _ownsClient = httpClient == null;

  /// 关闭内部自建的 HTTP 客户端；若由外部注入客户端则交由调用方管理。
  void close() {
    if (_ownsClient) {
      _httpClient.close();
    }
  }

  /// 实时流式生成插画 (输出中间去噪步数预览与最终成图)
  Stream<NaiStreamProgress> generateImageStream({
    required String apiKey,
    required NaiGenerationParams params,
  }) async* {
    if (apiKey.trim().isEmpty) {
      throw Exception('未配置 NovelAI API Key，请在设置中输入有效的 Token。');
    }

    // 官方流式端点仅支持 V4+ 模型，旧模型静默降级为标准 ZIP 归档模式
    // (必须在拿锁前判断：generateImage 内部会自行加锁，不可重入)
    // V5 精准参考官方要求 multipart 上传参考图；流式端点当前只发 JSON，
    // 会触发 400 参数校验失败。带 V5 精准参考时降级到标准 ZIP 生成。
    final hasV5PreciseReference =
        params.model.isV5 &&
        params.preciseReferences.any((reference) => reference.enabled);
    final hasV5ImageInput = params.model.isV5 && params.img2imgBytes != null;
    if (!params.model.isV4OrAbove ||
        hasV5PreciseReference ||
        hasV5ImageInput) {
      final images = await generateImage(apiKey: apiKey, params: params);
      if (images.isEmpty) {
        yield NaiStreamProgress.error('生图响应中未包含任何图片。');
      } else {
        yield NaiStreamProgress.finalResult(
          finalImage: images.first,
          totalSteps: params.effectiveSteps,
        );
      }
      return;
    }

    await _lock.acquire();
    try {
      final payload = params.toApiPayload(streaming: true);
      yield* _executeMsgpackStream(
        apiKey: apiKey,
        body: jsonEncode(payload),
        totalSteps: params.effectiveSteps,
        httpErrorPrefix: '流式生图请求失败',
        streamErrorFallback: '生图流异常中断',
        emptyStreamMessage: '流式响应已结束，但未收到任何成图数据。',
      );
    } finally {
      _lock.release();
    }
  }

  /// TLS 握手/连接被对端中断时自动重试（常见于代理与网络抖动）。
  Future<http.StreamedResponse> _sendWithHandshakeRetry(
    http.BaseRequest Function() createRequest, {
    int attempts = 3,
  }) async {
    Object? lastError;
    for (var attempt = 1; attempt <= attempts; attempt += 1) {
      try {
        return await _httpClient.send(createRequest()).timeout(requestTimeout);
      } on HandshakeException catch (error) {
        lastError = error;
      } on SocketException catch (error) {
        lastError = error;
      }
      if (attempt < attempts) {
        await Future.delayed(Duration(milliseconds: 400 * attempt));
      }
    }
    throw lastError ?? StateError('网络连接失败');
  }

  /// 生成插画 (标准 ZIP 归档模式)
  Future<List<Uint8List>> generateImage({
    required String apiKey,
    required NaiGenerationParams params,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw Exception('未配置 NovelAI API Key，请在设置中输入有效的 Token。');
    }

    final payload = params.toApiPayload();
    final body = jsonEncode(payload);
    final parameters = payload['parameters'];
    final useV5Multipart =
        '${payload['model']}'.startsWith('nai-diffusion-5') &&
        parameters is Map &&
        ((parameters['director_reference_images'] is List &&
                (parameters['director_reference_images'] as List).isNotEmpty) ||
            parameters['image'] is String);

    return await _lock.runExclusive(() async {
      Future<http.Response> send({bool forceUpload = false}) => useV5Multipart
          ? _postV5ReferenceMultipart(
              apiKey,
              payload,
              forceUpload: forceUpload,
            )
          : _postWithAuth(_generateEndpoint, apiKey, body);
      http.Response response = await send();

      // 429 智能重试
      if (response.statusCode == 429) {
        await Future.delayed(retryDelay);
        response = await send();
      }

      // V5 参考图官方走 multipart；部分代理/服务端版本仍只接受 JSON。
      if (useV5Multipart &&
          (response.statusCode == 400 || response.statusCode == 415)) {
        response = await send(forceUpload: true);
        if (response.statusCode == 400 || response.statusCode == 415) {
          response = await _postWithAuth(_generateEndpoint, apiKey, body);
        }
      }

      final zipBytes = response.bodyBytes;
      return _extractImagesFromZip(zipBytes);
    });
  }

  /// 实时流式局部重绘 (Infill)
  Stream<NaiStreamProgress> generateInfillStream({
    required String apiKey,
    required NaiGenerationParams params,
    required Uint8List sourceBytes,
    required Uint8List maskBytes,
    required int requestWidth,
    required int requestHeight,
    double strength = 0.70,
    double noise = 0.00,
  }) async* {
    if (apiKey.trim().isEmpty) {
      throw Exception('未配置 NovelAI API Key，请在设置中输入有效的 Token。');
    }

    if (!params.model.isV4OrAbove) {
      final images = await generateInfill(
        apiKey: apiKey,
        params: params,
        sourceBytes: sourceBytes,
        maskBytes: maskBytes,
        requestWidth: requestWidth,
        requestHeight: requestHeight,
        strength: strength,
        noise: noise,
      );
      if (images.isEmpty) {
        yield NaiStreamProgress.error('重绘响应中未包含任何图片。');
      } else {
        yield NaiStreamProgress.finalResult(
          finalImage: images.first,
          totalSteps: params.effectiveSteps,
        );
      }
      return;
    }

    await _lock.acquire();
    try {
      final payload = params.toInfillApiPayload(
        sourceBytes: sourceBytes,
        maskBytes: maskBytes,
        requestWidth: requestWidth,
        requestHeight: requestHeight,
        strength: strength,
        noise: noise,
        streaming: true,
      );
      yield* _executeMsgpackStream(
        apiKey: apiKey,
        body: jsonEncode(payload),
        totalSteps: params.effectiveSteps,
        httpErrorPrefix: '流式重绘请求失败',
        streamErrorFallback: '重绘流异常中断',
        emptyStreamMessage: '流式重绘响应已结束，但未收到任何成图数据。',
      );
    } finally {
      _lock.release();
    }
  }

  Stream<NaiStreamProgress> _executeMsgpackStream({
    required String apiKey,
    required String body,
    required int totalSteps,
    required String httpErrorPrefix,
    required String streamErrorFallback,
    required String emptyStreamMessage,
  }) async* {
    final requestHeaders = {
      'Content-Type': 'application/json',
      'Accept': 'application/x-msgpack',
      'Authorization': 'Bearer ${apiKey.trim()}',
      'x-correlation-id': _generateCorrelationId(),
      'x-initiated-at': DateTime.now().toUtc().toIso8601String(),
    };

    final uri = Uri.parse(_generateStreamEndpoint);

    http.Request createRequest() {
      final req = http.Request('POST', uri);
      req.headers.addAll(requestHeaders);
      req.body = body;
      return req;
    }

    http.StreamedResponse streamedResponse = await _sendWithHandshakeRetry(
      createRequest,
    );

    // 429 智能重试：先消费/取消废弃响应流，防止泄漏底层 socket 连接
    if (streamedResponse.statusCode == 429) {
      await _discardResponseStream(streamedResponse);
      await Future.delayed(retryDelay);
      streamedResponse = await _sendWithHandshakeRetry(createRequest);
    }

    if (streamedResponse.statusCode != 200) {
      final errorBytes = await streamedResponse.stream.toBytes().timeout(
        metaTimeout,
      );
      final errorBody = utf8.decode(errorBytes, allowMalformed: true);
      throw _parseHttpError(
        http.Response(errorBody, streamedResponse.statusCode),
        httpErrorPrefix,
      );
    }

    final buffer = _ByteFrameBuffer();
    var messageCount = 0;
    var hasYieldedFinal = false;
    Uint8List? lastReceivedImage;

    await for (final chunk in streamedResponse.stream.timeout(
      streamIdleTimeout,
    )) {
      buffer.append(chunk);

      while (buffer.available >= 4) {
        final messageLength = buffer.peekUint32BE();
        if (buffer.available < 4 + messageLength) {
          // 当前包不完整，等待后续数据到达
          break;
        }

        final messageBytes = buffer.takeFrame(messageLength);
        messageCount += 1;

        try {
          final decoded = msgpack.deserialize(messageBytes);
          if (decoded is! Map) continue;

          final msgMap = decoded.map(
            (key, value) => MapEntry(key.toString(), value),
          );

          final eventType = msgMap['event_type']?.toString();
          if (eventType == 'error' || msgMap.containsKey('error')) {
            final err =
                msgMap['message'] ?? msgMap['error'] ?? streamErrorFallback;
            yield NaiStreamProgress.error(err.toString());
            return;
          }

          final imageBytes = _decodeStreamImage(
            msgMap['image'] ?? msgMap['data'],
          );
          if (imageBytes == null || imageBytes.isEmpty) continue;

          lastReceivedImage = imageBytes;

          if (eventType == 'final') {
            hasYieldedFinal = true;
            yield NaiStreamProgress.finalResult(
              finalImage: imageBytes,
              totalSteps: totalSteps,
            );
          } else if (eventType == null ||
              eventType.isEmpty ||
              eventType == 'intermediate') {
            final stepIx = _asInt(msgMap['step_ix']);
            final currentStep = stepIx != null ? stepIx + 1 : messageCount;
            yield NaiStreamProgress.intermediate(
              previewImage: imageBytes,
              currentStep: currentStep,
              totalSteps: totalSteps,
            );
          }
        } catch (_) {
          // 容错忽略单帧解码失败
        }
      }
    }

    // 检查是否有未处理的 final 事件或降级数据
    if (!hasYieldedFinal) {
      if (buffer.available > 0) {
        final leftoverBytes = buffer.takeRemaining();
        if (_isZip(leftoverBytes)) {
          final images = await _extractImagesFromZip(leftoverBytes);
          if (images.isNotEmpty) {
            hasYieldedFinal = true;
            yield NaiStreamProgress.finalResult(
              finalImage: images.first,
              totalSteps: totalSteps,
            );
            return;
          }
        }
      }

      // 如果流已完成但未显式收到 final 标记，将最后接收到的去噪帧作为最终成图
      if (lastReceivedImage != null && lastReceivedImage.isNotEmpty) {
        hasYieldedFinal = true;
        yield NaiStreamProgress.finalResult(
          finalImage: lastReceivedImage,
          totalSteps: totalSteps,
        );
      }
    }

    // 流已结束但既无 final 成图也无任何中间帧：显式报错，避免静默失败
    if (!hasYieldedFinal) {
      yield NaiStreamProgress.error(emptyStreamMessage);
    }
  }

  Future<void> _discardResponseStream(http.StreamedResponse response) async {
    final sub = response.stream.listen((_) {}, onError: (_) {});
    try {
      await sub.asFuture<void>().timeout(const Duration(seconds: 2));
    } catch (_) {
    } finally {
      await sub.cancel();
    }
  }

  /// 执行局部重绘 (标准 ZIP 归档模式)
  Future<List<Uint8List>> generateInfill({
    required String apiKey,
    required NaiGenerationParams params,
    required Uint8List sourceBytes,
    required Uint8List maskBytes,
    required int requestWidth,
    required int requestHeight,
    double strength = 0.70,
    double noise = 0.00,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw Exception('未配置 NovelAI API Key，请在设置中输入有效的 Token。');
    }

    final payload = params.toInfillApiPayload(
      sourceBytes: sourceBytes,
      maskBytes: maskBytes,
      requestWidth: requestWidth,
      requestHeight: requestHeight,
      strength: strength,
      noise: noise,
      streaming: false,
    );
    final body = jsonEncode(payload);

    return await _lock.runExclusive(() async {
      http.Response response = await _postWithAuth(
        _generateEndpoint,
        apiKey,
        body,
      );

      if (response.statusCode == 429) {
        await Future.delayed(retryDelay);
        response = await _postWithAuth(_generateEndpoint, apiKey, body);
      }

      if (response.statusCode != 200) {
        throw _parseHttpError(response, '局部重绘请求失败');
      }

      final zipBytes = response.bodyBytes;
      return _extractImagesFromZip(zipBytes);
    });
  }

  /// 图像超分放大 (V5 换代后的官方新超分模型，固定倍率输出)
  ///
  /// 新协议为 multipart 表单：图片 PNG 文件 + request JSON 文件
  /// (固定模型与 declared_blur_sigma，不再接受 scale 参数)；
  /// 响应为 ZIP 归档，兼容非打包的裸图片字节。
  Future<Uint8List> upscaleImage({
    required String apiKey,
    required Uint8List imageBytes,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw Exception('未配置 NovelAI API Key。');
    }

    return await _lock.runExclusive(() async {
      http.Response response = await _postMultipartUpscale(
        apiKey: apiKey,
        imageBytes: imageBytes,
      ).timeout(_upscaleTimeout);

      if (response.statusCode == 429) {
        await Future.delayed(retryDelay);
        response = await _postMultipartUpscale(
          apiKey: apiKey,
          imageBytes: imageBytes,
        ).timeout(_upscaleTimeout);
      }

      if (response.statusCode != 200) {
        throw _parseHttpError(response, '图片放大失败');
      }

      final raw = response.bodyBytes;
      if (raw.isEmpty) {
        throw Exception('未从返回数据中解析到放大后的图片。');
      }

      // 优先按 ZIP 归档解包；非打包响应则直接作为裸图片字节返回
      if (_isZip(raw)) {
        try {
          final extracted = await _extractImagesFromZip(raw);
          if (extracted.isNotEmpty) return extracted.first;
        } catch (_) {
          // 非标准 ZIP，走裸字节回退
        }
      }
      return raw;
    });
  }

  /// 构建并发送 V5 换代后的 multipart 超分请求
  Future<http.Response> _postMultipartUpscale({
    required String apiKey,
    required Uint8List imageBytes,
  }) async {
    final requestJson = jsonEncode({
      'image': 'image',
      'model': _upscaleModel,
      'declared_blur_sigma': _upscaleDeclaredBlurSigma,
    });

    final request = http.MultipartRequest('POST', Uri.parse(_upscaleEndpoint))
      ..headers['Authorization'] = 'Bearer ${apiKey.trim()}'
      ..headers['Accept'] = 'application/x-zip-compressed'
      ..files.add(
        http.MultipartFile.fromBytes(
          'image',
          imageBytes,
          filename: 'blob',
          contentType: http.MediaType('image', 'png'),
        ),
      )
      ..files.add(
        http.MultipartFile.fromBytes(
          'request',
          utf8.encode(requestJson),
          filename: 'blob',
          contentType: http.MediaType('application', 'json'),
        ),
      );

    final streamed = await _httpClient.send(request).timeout(requestTimeout);
    return await http.Response.fromStream(streamed).timeout(requestTimeout);
  }

  /// 查询 Danbooru 标签联想建议
  Future<List<NaiTagSuggestion>> suggestTags({
    required String apiKey,
    required String query,
    NaiModel model = NaiModel.v5Full,
  }) async {
    if (apiKey.trim().isEmpty || query.trim().isEmpty) {
      return [];
    }

    final uri = Uri.parse(
      '$_tagsEndpoint?model=${model.id}&prompt=${Uri.encodeComponent(query.trim())}',
    );

    try {
      final response = await _httpClient
          .get(uri, headers: {'Authorization': 'Bearer ${apiKey.trim()}'})
        .timeout(metaTimeout);

      if (response.statusCode != 200) {
        return [];
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final rawList = data['tags'] as List<dynamic>? ?? [];
      return rawList
          .map(
            (item) => NaiTagSuggestion.fromJson(item as Map<String, dynamic>),
          )
          .toList();
    } catch (error) {
    debugPrint('[ignored] $error');
      return [];
    }
  }

  /// 查询账号与 V5 体力池信息
  Future<NaiAccountInfo> fetchAccountInfo({required String apiKey}) async {
    if (apiKey.trim().isEmpty) {
      throw Exception('未配置 NovelAI API Key。');
    }

    final uri = Uri.parse(_userDataEndpoint);
    final response = await _httpClient
        .get(uri, headers: {'Authorization': 'Bearer ${apiKey.trim()}'})
        .timeout(metaTimeout);

    if (response.statusCode != 200) {
      throw _parseHttpError(response, '查询账号信息失败');
    }

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return NaiAccountInfo.fromJson(data);
  }

  // --- 内部辅助方法 ---

  Future<http.Response> _postV5ReferenceMultipart(
    String apiKey,
    Map<String, dynamic> payload, {
    bool forceUpload = false,
  }) async {
    if (_uploadTokenOwner != apiKey) {
      _uploadTokenOwner = apiKey;
      _uploadTokens.clear();
    }
    final parameters = Map<String, dynamic>.from(
      payload['parameters'] as Map,
    );
    final rawImages = (parameters.remove('director_reference_images') as List?)
        ?.whereType<String>()
        .toList(growable: false) ??
        const <String>[];
    final cached = <Map<String, dynamic>>[];
    final request = http.MultipartRequest('POST', Uri.parse(_generateEndpoint))
      ..headers['Authorization'] = 'Bearer ${apiKey.trim()}'
      ..headers['Accept'] = 'application/x-zip-compressed';

    String tokenFor(String seed, Uint8List bytes) {
      final hash = crypto.sha256.convert(bytes).toString();
      final key = '$seed|$hash';
      if (!forceUpload) {
        final existing = _uploadTokens[key];
        if (existing != null) return existing;
      }
      final token = crypto.sha256.convert(utf8.encode('$key|$_uploadTokenOwner')).toString();
      _uploadTokens[key] = token;
      return token;
    }

    void addFile(String name, Uint8List bytes) {
      request.files.add(
        http.MultipartFile.fromBytes(
          name,
          bytes,
          filename: 'blob',
          contentType: MediaType('image', 'png'),
        ),
      );
    }

    final rawImage = parameters['image'];
    if (rawImage is String && rawImage.isNotEmpty) {
      final imageBytes = base64Decode(rawImage);
      final cacheKey = 'image|${crypto.sha256.convert(imageBytes)}';
      final hadCache = !forceUpload && _uploadTokens.containsKey(cacheKey);
      final token = tokenFor('image', imageBytes);
      if (!hadCache) addFile('image', imageBytes);
      parameters['image'] = 'image';
      parameters['image_cache_secret_key'] = token;
    }

    for (var index = 0; index < rawImages.length; index += 1) {
      final bytes = base64Decode(rawImages[index]);
      final name = 'director_ref_$index';
      final cacheKey = 'ref|${crypto.sha256.convert(bytes)}';
      final hadCache = !forceUpload && _uploadTokens.containsKey(cacheKey);
      final token = tokenFor('ref', bytes);
      if (!hadCache) addFile(name, bytes);
      cached.add({'cache_secret_key': token, 'data': name});
    }
    parameters['director_reference_images_cached'] = cached;
    final requestPayload = <String, dynamic>{
      ...payload,
      'parameters': parameters,
    };
    request.files.add(
      http.MultipartFile.fromBytes(
        'request',
        utf8.encode(jsonEncode(requestPayload)),
        filename: 'blob',
        contentType: MediaType('application', 'json'),
      ),
    );
    final streamed = await _httpClient.send(request).timeout(requestTimeout);
    return http.Response.fromStream(streamed);
  }

  Future<http.Response> _postWithAuth(
    String endpoint,
    String apiKey,
    String body,
  ) async {
    return await _httpClient
        .post(
          Uri.parse(endpoint),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${apiKey.trim()}',
          },
          body: body,
        )
        .timeout(requestTimeout);
  }

  Future<List<Uint8List>> _extractImagesFromZip(Uint8List zipBytes) async {
    try {
      return await runIsolated(
        _extractImagesFromZipIsolate,
        IsolateBytes(zipBytes),
      );
    } catch (e) {
      throw Exception('解析图片数据流失败: $e');
    }
  }

  Exception _parseHttpError(http.Response response, String defaultPrefix) {
    final status = response.statusCode;
    final body = response.body;

    if (status == 401) {
      return Exception('$defaultPrefix: API Key 无效或已过期 (HTTP 401)');
    }
    if (status == 402) {
      return Exception('$defaultPrefix: Anlas 点数不足或需要激活订阅 (HTTP 402)');
    }
    if (status == 429) {
      return Exception('$defaultPrefix: 官方并发超限，请稍后重试 (HTTP 429)');
    }
    if (status == 400) {
      return Exception('$defaultPrefix: 参数校验失败 (HTTP 400): $body');
    }
    return Exception('$defaultPrefix (HTTP $status): $body');
  }

  static String _generateCorrelationId() {
    return List.generate(
      6,
      (_) => _correlationChars[_random.nextInt(_correlationChars.length)],
      growable: false,
    ).join();
  }

  static bool _isZip(List<int> bytes) {
    return bytes.length > 4 && bytes[0] == 0x50 && bytes[1] == 0x4B;
  }

  static int? _asInt(dynamic val) {
    if (val is int) return val;
    if (val is num) return val.toInt();
    if (val is String) return int.tryParse(val);
    return null;
  }

  static Uint8List? _decodeStreamImage(dynamic value) {
    if (value is Uint8List) return value;
    if (value is List<int>) return Uint8List.fromList(value);
    if (value is String && value.isNotEmpty) {
      try {
        var str = value.trim();
        if (str.startsWith('data:image')) {
          final commaIdx = str.indexOf(',');
          if (commaIdx >= 0) {
            str = str.substring(commaIdx + 1);
          }
        }
        return Uint8List.fromList(base64Decode(str));
      } catch (error) {
    debugPrint('[ignored] $error');}
    }
    return null;
  }
}

class _ByteFrameBuffer {
  Uint8List _buffer = Uint8List(4096);
  int _readOffset = 0;
  int _writeOffset = 0;

  int get available => _writeOffset - _readOffset;

  void append(List<int> chunk) {
    if (chunk.isEmpty) return;
    final rem = available;
    final needed = rem + chunk.length;
    if (_writeOffset + chunk.length > _buffer.length) {
      if (needed <= _buffer.length) {
        if (rem > 0) {
          _buffer.setRange(0, rem, _buffer, _readOffset);
        }
        _readOffset = 0;
        _writeOffset = rem;
      } else {
        var newCap = _buffer.length * 2;
        while (newCap < needed) {
          newCap *= 2;
        }
        final next = Uint8List(newCap);
        if (rem > 0) {
          next.setRange(0, rem, _buffer, _readOffset);
        }
        _buffer = next;
        _readOffset = 0;
        _writeOffset = rem;
      }
    }
    _buffer.setRange(_writeOffset, _writeOffset + chunk.length, chunk);
    _writeOffset += chunk.length;
  }

  int peekUint32BE() {
    return (_buffer[_readOffset] << 24) |
        (_buffer[_readOffset + 1] << 16) |
        (_buffer[_readOffset + 2] << 8) |
        _buffer[_readOffset + 3];
  }

  Uint8List takeFrame(int messageLength) {
    final start = _readOffset + 4;
    final end = start + messageLength;
    final frame = _buffer.sublist(start, end);
    _readOffset = end;
    if (_readOffset == _writeOffset) {
      _readOffset = 0;
      _writeOffset = 0;
    }
    return frame;
  }

  Uint8List takeRemaining() {
    if (available <= 0) return Uint8List(0);
    final out = _buffer.sublist(_readOffset, _writeOffset);
    _readOffset = 0;
    _writeOffset = 0;
    return out;
  }
}

List<Uint8List> _extractImagesFromZipIsolate(IsolateBytes packed) {
  final zipBytes = packed.materialize();
  final archive = ZipDecoder().decodeBytes(zipBytes);
  final images = <Uint8List>[];

  for (final file in archive) {
    if (file.isFile && file.name.toLowerCase().endsWith('.png')) {
      final content = file.content;
      if (content is List<int>) {
        images.add(content is Uint8List ? content : Uint8List.fromList(content));
      }
    }
  }

  if (images.isEmpty && archive.isNotEmpty) {
    final first = archive.first;
    if (first.isFile && first.content is List<int>) {
      final content = first.content as List<int>;
      images.add(content is Uint8List ? content : Uint8List.fromList(content));
    }
  }

  if (images.isEmpty) {
    throw Exception('压缩包内未找到有效图像文件。');
  }

  return images;
}
