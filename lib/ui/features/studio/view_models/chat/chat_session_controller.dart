part of '../studio_view_model.dart';

/// 会话列表与导航代次；避免切换会话的迟到回调覆盖新一轮导航。
class ChatSessionController {
  List<SessionInfo> _sessions = const [];
  int _navigationEpoch = 0;

  List<SessionInfo> get sessions => List.unmodifiable(_sessions);

  void setSessions(List<SessionInfo> sessions) {
    _sessions = List<SessionInfo>.unmodifiable(sessions);
  }

  int beginNavigation() => ++_navigationEpoch;

  bool isCurrent(int epoch) => epoch == _navigationEpoch;

  void invalidate() => _navigationEpoch++;
}
