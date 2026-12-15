part of 'studio_view_model.dart';

/// 回溯后放回输入框的一次草稿 (文本 + 图片附件)。
class ComposerRestore {
  final int epoch;
  final String text;
  final List<AgentMessageImage> images;

  /// true 时把图片追加到输入栏现有附件，而不是替换。
  final bool appendImages;

  const ComposerRestore({
    required this.epoch,
    required this.text,
    required this.images,
    this.appendImages = false,
  });
}

/// 词库角色发送到输入框的一次文本插入请求。
/// 预计消耗 <= 阈值（且阈值 > 0）时跳过付费确认。
bool shouldAutoApproveGeneration(int estimatedCost, int threshold) =>
    estimatedCost > 0 && threshold > 0 && estimatedCost <= threshold;

class ComposerInsertion {
  final int epoch;
  final String text;
  final bool focus;
  final bool asTagChip;
  final String? displayTitle;
  final String? entryId;

  const ComposerInsertion({
    required this.epoch,
    required this.text,
    this.focus = true,
    this.asTagChip = false,
    this.displayTitle,
    this.entryId,
  });
}

/// 只翻译应用内置错误；供应商返回的详情与协议原文保持不变。
String localizeHarnessError(AppLocalizations l10n, ErrorEvent event) =>
    switch (event.code) {
      HarnessErrorCode.providerNotConfigured =>
        l10n.vmChatProviderNotConfigured,
      HarnessErrorCode.apiKeyMissing => l10n.vmChatApiKeyMissing,
      HarnessErrorCode.contextWindowInsufficient =>
        l10n.vmChatContextWindowInsufficient,
      HarnessErrorCode.modelRequestFailed => l10n.vmChatModelRequestFailed,
      null => event.error,
    };

/// 对话流 / ask_user 提问 / 付费确认 / Token 用量记录
mixin _StudioChatMixin on _StudioCore {


  /// 立即全局刷新：仅用于低频结构变化 (消息列表变更 / 流开始结束 / 错误等)。
  /// 思考链与正文的高频增量由 [streamingText] 控制器局部刷新，
  /// 不再触发全工作台 notifyListeners()。
  void _notifyNow() => notifyListeners();

  /// 当前 Agent 对话草稿输入文本
  String get chatDraft => _chatComposer.chatDraft;

  /// 回溯后待输入栏套用的草稿；没有待套用内容时为 null。
  ComposerRestore? get composerRestore => _chatComposer.composerRestore;

  /// 输入栏已把该次回溯草稿放进输入框后调用，避免重复套用。
  void acknowledgeComposerRestore(int epoch) =>
      _chatComposer.acknowledgeRestore(epoch);

  /// 待插入输入框的词库角色文本事件；没有待插入内容时为 null。
  ComposerInsertion? get composerInsertion => _chatComposer.composerInsertion;

  /// 输入栏已把该次文本插入到输入框后调用，避免重复插入。
  void acknowledgeComposerInsertion(int epoch) =>
      _chatComposer.acknowledgeInsertion(epoch);

  /// 把词库条目发送到对话输入框：统一插入完整 tag 串。
  void insertComboToChatInput(PromptComboEntry combo) =>
      _chatComposer.insertComboToChatInput(combo);

  void insertTagToChatInput(
    String tag, {
    String? title,
    String? entryId,
  }) => _chatComposer.insertTagToChatInput(tag, title: title, entryId: entryId);

  void insertCharacterToChatInput(PromptComboEntry combo) =>
      _chatComposer.insertCharacterToChatInput(combo);

  void updateChatDraft(String draft) {
    _chatComposer.updateDraft(draft);
  }

  /// 发送对话消息 (支持 Slash 命令行；[images] 为用户粘贴/上传的图片附件，
  /// 仅普通对话路径生效，斜杠指令不支持附带图片)
  @override
  Future<void> sendChatMessage(
    String text, {
    List<AgentMessageImage>? images,
  }) => _chatSession.sendChatMessage(text, images: images);

  /// 强行中止当前对话生成与工具执行 (ESC 触发)
  @override
  @override
  Future<void> abortChat() => _chatSession.abortChat();

  @override
  // ignore: unused_element
  void _recomputeSessionUsage() =>
      _chatSession._recomputeSessionUsage();

  // ------------------------- ask_user 与付费确认 -------------------------

  /// 呈现 AI 提问卡片 (内嵌于 AgentCard 对话流中)
  @override
  @override
  Future<List<String>?> _presentQuestionsToUser(
    List<AgentQuestion> questions,
  ) => _chatSession._presentQuestionsToUser(questions);

  @override
  Future<bool> _confirmPaidGeneration({
    required NaiGenerationParams params,
    required int estimatedCost,
  }) => _chatSession._confirmPaidGeneration(
    params: params,
    estimatedCost: estimatedCost,
  );

  @override
  Future<bool> _confirmCharacterTagChange(String summary) =>
      _chatSession._confirmCharacterTagChange(summary);

  @override
  Future<bool> _confirmPaidUpscale({
    required int estimatedCost,
    required int inputWidth,
    required int inputHeight,
  }) => _chatSession._confirmPaidUpscale(
    estimatedCost: estimatedCost,
    inputWidth: inputWidth,
    inputHeight: inputHeight,
  );

  // ------------------------- Token 用量 -------------------------

  /// 记录一次模型响应的 Token 用量: 会话内聚合 + 持久化账本
}
