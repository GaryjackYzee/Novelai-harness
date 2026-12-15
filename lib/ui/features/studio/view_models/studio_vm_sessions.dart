part of 'studio_view_model.dart';

/// 会话列表 / 切换 / 新建 / 删除 / 回溯
mixin _StudioSessionsMixin on _StudioCore {

  /// 刷新会话列表
  @override
  Future<void> refreshSessions() => _chatSession.refreshSessions();

  /// 切换至指定会话。
  Future<void> switchSession(String sessionId) =>
      _chatSession.switchSession(sessionId);

  @override
  Future<void> createNewSession({String? title}) =>
      _chatSession.createNewSession(title: title);

  /// 删除指定会话
  Future<void> deleteSession(String sessionId) => _chatSession.deleteSession(sessionId);

  Future<void> deleteSessions(Iterable<String> sessionIds) =>
      _chatSession.deleteSessions(sessionIds);

  /// 重命名指定会话
  @override
  Future<void> renameSession(String sessionId, String newTitle) =>
      _chatSession.renameSession(sessionId, newTitle);

  // ------------------------- 历史回溯 -------------------------

  /// 回退到指定历史消息。
  ///
  /// 用户消息：截断该条及之后的对话，文本和图片放回输入框，不发送。
  /// 其他消息：保留该条，只丢弃其后的内容。
  Future<void> restoreChatBranch(String branchId) =>
      _chatSession.restoreChatBranch(branchId);

  @override
  Future<void> rewindToMessage(String messageId) =>
      _chatSession.rewindToMessage(messageId);

  void attachImageToAgentComposer(AgentMessageImage image) =>
      _chatComposer.attachImage(image);

  void attachSourceToAgentComposer({
    required String text,
    AgentMessageImage? image,
  }) => _chatComposer.attachSource(text: text, image: image);

  void attachTextToAgentComposer(String text) =>
      _chatComposer.attachText(text);

}
