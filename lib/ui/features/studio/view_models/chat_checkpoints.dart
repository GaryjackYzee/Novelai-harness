import '../../../../core/harness/types.dart';

/// 对话轮次时刻 (由一次 User 提问以及随后的 Assistant/Tool 回复构成)
class ChatCheckpoint {
  final int index;
  final AgentMessage userMessage;
  final AgentMessage? assistantMessage;
  final List<AgentMessage> toolMessages;

  const ChatCheckpoint({
    required this.index,
    required this.userMessage,
    this.assistantMessage,
    this.toolMessages = const [],
  });
}

/// 将消息流按“用户提问 -> 助手/工具回复”聚合成轮次时刻列表 (回溯视图使用)。
///
/// 规则：每条 user 消息开启一个新轮次；其后连续的 assistant/tool 消息归入该轮。
/// 连续两条 user 消息 (如中途被中止的轮次) 会各自成轮。
List<ChatCheckpoint> extractChatCheckpoints(List<AgentMessage> messages) {
  final checkpoints = <ChatCheckpoint>[];

  AgentMessage? currentUser;
  AgentMessage? currentAssistant;
  final currentTools = <AgentMessage>[];

  void flush() {
    if (currentUser == null) return;
    checkpoints.add(
      ChatCheckpoint(
        index: checkpoints.length + 1,
        userMessage: currentUser!,
        assistantMessage: currentAssistant,
        toolMessages: List.of(currentTools),
      ),
    );
    currentUser = null;
    currentAssistant = null;
    currentTools.clear();
  }

  for (final msg in messages) {
    if (msg.role == AgentRole.user) {
      flush();
      currentUser = msg;
    } else if (msg.role == AgentRole.assistant) {
      currentAssistant = msg;
    } else if (msg.role == AgentRole.tool) {
      currentTools.add(msg);
    }
  }
  flush();

  return checkpoints;
}


/// 一次回溯前保留的旧分支快照。
class ChatBranch {
  final String id;
  final String sessionId;
  final String forkMessageId;
  final String label;
  final DateTime createdAt;
  final List<AgentMessage> messages;
  final String? filePath;

  /// 回溯来源分支；为 null 时表示从主时间线回溯。
  final String? parentBranchId;

  const ChatBranch({
    required this.id,
    required this.sessionId,
    required this.forkMessageId,
    required this.label,
    required this.createdAt,
    required this.messages,
    this.filePath,
    this.parentBranchId,
  });
}


Map<String, dynamic> chatBranchToJson(ChatBranch branch) => {
  'id': branch.id,
  'sessionId': branch.sessionId,
  'forkMessageId': branch.forkMessageId,
  'label': branch.label,
  'createdAt': branch.createdAt.toIso8601String(),
  'filePath': branch.filePath,
  'parentBranchId': branch.parentBranchId,
};

ChatBranch chatBranchFromJson(Map<String, dynamic> json) => ChatBranch(
  id: '${json['id'] ?? ''}',
  sessionId: '${json['sessionId'] ?? ''}',
  forkMessageId: '${json['forkMessageId'] ?? ''}',
  label: '${json['label'] ?? ''}',
  createdAt: DateTime.tryParse('${json['createdAt'] ?? ''}') ?? DateTime.now(),
  messages: const [],
  filePath: json['filePath'] is String ? json['filePath'] as String : null,
  parentBranchId: json['parentBranchId'] is String
      ? json['parentBranchId'] as String
      : null,
);
