import '../tools/agent_tool.dart';
import '../types.dart';

/// 供应商额外注入的协议文本，供无 usage 锚点时估算上下文。
abstract interface class LlmRequestOverhead {
  String get requestProtocolPrompt;
}

/// 支持中段系统指令、动态工具差量与禁用工具调用的协议能力接口。
abstract interface class LlmMidConversationCapable {
  bool get supportsMidConversationSystemInput;

  Stream<HarnessEvent> streamChatWithOptions({
    required List<AgentMessage> messages,
    required List<AgentTool> tools,
    double temperature = 0.7,
    String? promptCacheKey,
    bool disableToolCalling = false,
  });
}

/// LLM 提供商通用接口
abstract class LlmProvider {
  /// 当前使用的模型 ID (用于会话记录元数据)
  String get modelId;

  /// 发起流式对话并生成 Harness 事件流。
  ///
  /// [promptCacheKey] 为会话级稳定缓存路由键 (可为空)：供应商支持时
  /// 用于把同一会话的请求路由到同一 KV Cache 分片 (OpenAI `prompt_cache_key`)。
  Stream<HarnessEvent> streamChat({
    required List<AgentMessage> messages,
    required List<AgentTool> tools,
    double temperature = 0.7,
    String? promptCacheKey,
  });

  /// 释放底层 HTTP 连接池等资源 (注入外部共享 client 时可不关闭)。
  void close() {}
}
