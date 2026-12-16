part of '../studio_view_model.dart';

/// 会话列表与导航代次；避免切换会话的迟到回调覆盖新一轮导航。
class ChatModelError {
  const ChatModelError({
    required this.message,
    required this.modelLabel,
    required this.attemptReasons,
    required this.occurredAt,
  });

  final String message;
  final String? modelLabel;
  final List<String> attemptReasons;
  final DateTime occurredAt;
}

class ChatSessionController {
  ChatSessionController(this._host);

  final StudioViewModel _host;
  List<SessionInfo> _sessions = const [];
  int _navigationEpoch = 0;
  final List<QueuedChatMessage> queue = <QueuedChatMessage>[];
  bool paused = false;
  bool suppressDrain = false;
  // ignore: cancel_subscriptions
  StreamSubscription<HarnessEvent>? chatSubscription;
  final StreamingTextController streamingText = StreamingTextController();
  Completer<void>? chatCompletion;
  ChatModelError? _lastModelError;

  ChatModelError? get lastModelError => _lastModelError;

  void dismissModelError() {
    if (_lastModelError == null) return;
    _lastModelError = null;
    _host._notifyNow();
  }

  List<SessionInfo> get sessions => List.unmodifiable(_sessions);

  void setSessions(List<SessionInfo> sessions) {
    _sessions = List<SessionInfo>.unmodifiable(sessions);
  }

  int beginNavigation() => ++_navigationEpoch;

  bool isCurrent(int epoch) => epoch == _navigationEpoch;

  void invalidate() => _navigationEpoch++;
  Future<void> queueChatMessage(
    String text, {
    List<AgentMessageImage>? images,
  }) async {
    final trimmed = text.trim();
    final attachments = images ?? const <AgentMessageImage>[];
    if (trimmed.isEmpty && attachments.isEmpty) return;
    final message = QueuedChatMessage(content: trimmed, images: attachments);
    queue.add(message);
    try {
      await ChatQueueStore.instance.add(message);
    } on Object {
      // 存储失败仍保留内存队列。
    }
    _host._harness.addInfoMessage(
      '已加入队列（${queue.length} 条），本轮结束后自动发送',
    );
    _host._notifyNow();
  }

  Future<void> togglePaused() async {
    paused = !paused;
    await _host._configService.saveChatQueuePaused(paused);
    _host._harness.addInfoMessage(paused ? '已暂停发送队列' : '已恢复发送队列');
    _host._notifyNow();
  }

  Future<void> move(int from, int to) async {
    if (from < 0 || from >= queue.length) return;
    var target = to;
    if (target < 0) target = 0;
    if (target >= queue.length) target = queue.length - 1;
    if (from == target) return;
    final message = queue.removeAt(from);
    queue.insert(target, message);
    await _persist();
  }

  Future<void> _persist() async {
    try {
      await ChatQueueStore.instance.replaceAll(queue);
    } on Object {
      // 存储失败忽略。
    }
    _host._notifyNow();
  }

  Future<void> edit(int index, String text) async {
    if (index < 0 || index >= queue.length) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    queue[index] = QueuedChatMessage(
      content: trimmed,
      images: queue[index].images,
    );
    await _persist();
  }

  Future<void> remove(int index) async {
    if (index < 0 || index >= queue.length) return;
    queue.removeAt(index);
    await _persist();
  }

  Future<void> sendNow(int index) async {
    if (index < 0 || index >= queue.length) return;
    final message = queue.removeAt(index);
    await _persist();
    if (_host._isChatStreaming) {
      suppressDrain = true;
      try {
        await _host.abortChat();
        for (var attempt = 0; attempt < 100; attempt += 1) {
          if (!_host._isChatStreaming) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      } finally {
        suppressDrain = false;
      }
    }
    await _host.sendChatMessage(message.content, images: message.images);
  }

  Future<void> handleSlashCommand(String command) =>
      SlashCommandDispatcher.dispatch(command, _StudioSlashHost(_host));

  Future<void> refreshSessions() async {
    if (_host._disposed || !_host._sessionLog.isInitialized) return;
    setSessions(await _host._sessionLog.listSessions());
    if (_host._disposed) return;
    _host._notifyNow();
  }

  Future<void> renameSession(String sessionId, String newTitle) async {
    await _host._sessionLog.renameSession(sessionId, newTitle);
    await refreshSessions();
    _host._notifyNow();
  }

  Future<void> switchSession(String sessionId) async {
    final epoch = beginNavigation();
    _host._activeChatBranchId = null;
    if (_host._isChatStreaming) await _host.abortChat();
    _host._harness.memoryChanged();
    await _host._sessionLog.flush();
    if (!isCurrent(epoch)) return;
    final snapshot = await _host._sessionLog.loadSessionAsync(sessionId);
    if (!isCurrent(epoch)) return;
    if (snapshot != null) {
      _host._harness.setMessages(snapshot.messages);
      _host._harness.restoreContextState(
        _host._sessionLog.loadContextState(),
      );
      _host._sessionModelUsage = {
        for (final e in snapshot.sessionUsage.entries)
          _host.displayNameForModelKey(e.key): e.value,
      };
      if (snapshot.thinkingLevel != null) {
        final effort = _host._config.activeLlmProvider.activeModel
            .normalizeThinkingEffort(
              ThinkingEffort.fromId(snapshot.thinkingLevel),
            );
        if (effort != _host._currentThinkingEffort) {
          _host._currentThinkingEffort = effort;
          _host._setupHarnessAndTools();
        }
      }
      _host._statusMessage = _host.vmL10n.vmSessionSwitched(
        snapshot.sessionTitle ?? sessionId,
      );
    } else {
      _host._harness.setMessages([]);
      _host._sessionModelUsage = {};
    }
    _host._paramJournal.reset(_host._params);
    _host._chatComposer.restoreState = null;
    await refreshSessions();
    _host._notifyNow();
  }

  Future<void> createNewSession({String? title}) async {
    final epoch = beginNavigation();
    _host._activeChatBranchId = null;
    if (_host._isChatStreaming) await _host.abortChat();
    _host._harness.memoryChanged();
    if (!isCurrent(epoch)) return;
    await _host._sessionLog.createSession(title: title);
    if (!isCurrent(epoch)) return;
    _host._harness.setMessages([]);
    _host._sessionModelUsage = {};
    _host._paramJournal.reset(_host._params);
    _host._chatComposer.restoreState = null;
    _host._statusMessage = _host.vmL10n.vmSessionCreated;
    await refreshSessions();
    _host._notifyNow();
  }

  Future<void> deleteSession(String sessionId) => deleteSessions([sessionId]);

  Future<void> deleteSessions(Iterable<String> sessionIds) async {
    final ids = sessionIds.toSet();
    if (ids.isEmpty) return;
    if (ids.contains(_host._activeChatBranchId)) {
      _host._activeChatBranchId = null;
    }
    invalidate();
    final isCurrent = ids.contains(_host.currentSessionId);
    if (isCurrent && _host._isChatStreaming) await _host.abortChat();
    if (isCurrent) _host._harness.memoryChanged();
    for (final id in ids) {
      await _host._sessionLog.deleteSession(id);
    }
    final removedBranches = _host._chatBranches
        .where((branch) => ids.contains(branch.sessionId))
        .toList(growable: false);
    if (removedBranches.isNotEmpty) {
      _host._chatBranches.removeWhere((branch) => ids.contains(branch.sessionId));
      for (final branch in removedBranches) {
        await _host._sessionLog.deleteBranchFile(branch.filePath);
      }
      await _host._configService.saveChatBranches(
        _host._chatBranches.map(chatBranchToJson).toList(growable: false),
      );
    }
    if (isCurrent) {
      final remaining = await _host._sessionLog.listSessions();
      if (remaining.isNotEmpty) {
        await switchSession(remaining.first.id);
      } else {
        await createNewSession();
      }
    } else {
      await refreshSessions();
    }
    _host._statusMessage = _host.vmL10n.vmSessionDeleted;
    _host._notifyNow();
  }

  Future<void> restoreChatBranch(String branchId) async {
    if (_host._isChatStreaming) await _host.abortChat();
    final branch = _host._chatBranches
        .where((item) => item.id == branchId)
        .firstOrNull;
    if (branch == null) return;
    var messages = List<AgentMessage>.from(branch.messages);
    final stored = branch.filePath;
    if (stored != null && stored.isNotEmpty) {
      final resolved = File(stored).existsSync()
          ? stored
          : _host._sessionLog.resolveBranchFile(stored);
      if (resolved != null) {
        try {
          final restored = await _host._sessionLog.loadMessagesFromFile(resolved);
          if (restored != null && restored.isNotEmpty) messages = restored;
        } on Object {
          // 恢复失败时退回内存分支快照。
        }
      }
    }
    _host._harness.setMessages(messages);
    await _host._sessionLog.replaceCurrentSessionMessages(messages);
    _host._activeChatBranchId = branch.id;
    _host._chatComposer.restoreState = null;
    _recomputeSessionUsage();
    _host._statusMessage = _host.vmL10n.vmBranchRestored(branch.label);
    _host._notifyNow();
    unawaited(refreshSessions());
  }

  Future<void> rewindToMessage(String messageId) async {
    if (_host._isChatStreaming) {
      await _host.abortChat();
    }

    AgentMessage? target;
    for (final msg in _host._harness.messages) {
      if (msg.id == messageId) {
        target = msg;
        break;
      }
    }
    if (target == null) return;

    final snapshot = List<AgentMessage>.from(_host._harness.messages);
    final targetIndex = snapshot.indexWhere((msg) => msg.id == messageId);
    if (targetIndex >= 0 && snapshot.length > targetIndex) {
      var forkAnchor = messageId;
      for (var i = targetIndex - 1; i >= 0; i -= 1) {
        if (snapshot[i].role == AgentRole.user) {
          forkAnchor = snapshot[i].id;
          break;
        }
      }
      final branchId = 'b-${DateTime.now().microsecondsSinceEpoch}';
      String? branchPath;
      try {
        final snapshotPath = await _host._sessionLog.snapshotCurrentSession(branchId);
        branchPath = snapshotPath == null
            ? null
            : _host._sessionLog.branchFileName(snapshotPath);
      } on Object {
        branchPath = null;
      }
      final duplicate = _host._chatBranches.any(
        (branch) =>
            branch.sessionId == (_host.currentSessionId ?? '') &&
            branch.forkMessageId == forkAnchor &&
            branch.messages.length == snapshot.length &&
            branch.messages.last.id == snapshot.last.id,
      );
      if (!duplicate) {
        _host._chatBranches.insert(
          0,
          ChatBranch(
          id: branchId,
          sessionId: _host.currentSessionId ?? '',
          forkMessageId: forkAnchor,
          label: target.content.trim().isEmpty
              ? target.role.name
              : target.content.trim(),
          createdAt: DateTime.now(),
          messages: snapshot,
          filePath: branchPath,
          parentBranchId: _host._activeChatBranchId,
        ),
      );
        if (_host._chatBranches.length > 20) {
          final removed = _host._chatBranches.removeLast();
          if (_host._activeChatBranchId == removed.id) {
            _host._activeChatBranchId = null;
          }
          await _host._sessionLog.deleteBranchFile(removed.filePath);
        }
        await _host._configService.saveChatBranches(
          _host._chatBranches.map(chatBranchToJson).toList(growable: false),
        );
      }
    }

    final targetTime = target.createdAt;
    final restoreToInput = target.role == AgentRole.user;
    final removed = restoreToInput
        ? _host._harness.rewindBeforeMessage(messageId)
        : null;
    final truncated = restoreToInput
        ? removed != null
        : _host._harness.rewindToMessage(messageId);
    if (!truncated) return;

    final restoredParams = _host._paramJournal.stateAt(targetTime);
    if (restoredParams != null) {
      _host._paramJournal.truncateAfter(targetTime);
    }
    if (removed != null) {
      _host._chatComposer.publishRestore(removed.content, removed.images);
    }
    var paramsRewound = false;
    if (restoredParams != null) {
      _host.updateParams(restoredParams);
      paramsRewound = true;
    }
    _recomputeSessionUsage();
    _host._statusMessage = restoreToInput
        ? (paramsRewound
              ? _host.vmL10n.vmRewindToInputWithParams
              : _host.vmL10n.vmRewindToInput)
        : (paramsRewound
              ? _host.vmL10n.vmRewindChatAndParams
              : _host.vmL10n.vmRewindChatOnly);
    // 先把截断结果交回界面，会话目录刷新放后台，避免确认回溯时停在回溯页。
    _host._notifyNow();
    unawaited(refreshSessions());
  }

  /// 把外部图片放到 Agent 输入栏作为待发送附件 (不直接发送)。
  /// 保留当前草稿文字，附件列表由输入栏按 composerRestore 重建。

  Future<void> sendChatMessage(
    String text, {
    List<AgentMessageImage>? images,
  }) async {
    final trimmed = text.trim();
    final hasImages = images != null && images.isNotEmpty;
    if (trimmed.isEmpty && !hasImages) return;

    // 斜杠指令不支持附带图片
    if (trimmed.startsWith('/') && hasImages) {
      _host.reportError(_host.vmL10n.vmChatSlashNoImage, source: AppNoticeSource.agent);
      return;
    }

    // 流式进行中禁止重入：并发监听会往同一流式缓冲写入，造成重复文本
    if (_host._isChatStreaming) {
      await queueChatMessage(trimmed, images: images);
      return;
    }

    // 发送消息后清空草稿
    _host._chatComposer.clear();

    // 1. 处理 Slash 指令 (指令内部可能发起网络请求，统一兜底避免未捕获异常)
    if (trimmed.startsWith('/')) {
      try {
        await _host._handleSlashCommand(trimmed);
      } catch (e) {
        _host.reportError(
          _host.vmL10n.vmChatSlashFailed('$e'),
          source: AppNoticeSource.agent,
        );
      }
      return;
    }

    // 2. 正常 Agent 对话循环 (发出前记录参数快照，供回溯时回滚)
    _host._isChatStreaming = true;
    _lastModelError = null;
    streamingText.reset();
    _host._errorMessage = null;
    _host._paramJournal.record(_host._params);
    _host._notifyNow();

    final completer = Completer<void>();
    chatCompletion = completer;
    final attemptReasons = <String>[];

    try {
      final characterContext = resolveLibraryCharactersForMessage(
        trimmed,
        _host._promptLibraryEntries,
        sanitizeText: _host._params.textForAgent,
      );
      final entryContext = resolveLibraryEntriesForMessage(
        trimmed,
        _host._promptLibraryEntries,
        sanitizeText: _host._params.textForAgent,
      );
      final llmContext = [
        ?characterContext,
        ?entryContext,
      ].join('\n\n');
      final stream = _host._harness.send(
        trimmed,
        temperature: _host._config.llmTemperature,
        images: images,
        llmContext: llmContext.trim().isEmpty ? null : llmContext,
      );

      chatSubscription = stream.listen(
        (event) {
          if (event is ThoughtDeltaEvent) {
            // 高频增量：只驱动对话气泡局部刷新 (40ms 批量)
            streamingText.appendThoughts(event.delta);
          } else if (event is ContentDeltaEvent) {
            streamingText.appendContent(event.delta);
          } else if (event is TurnStartEvent) {
            // 工具循环每轮开始：清空流式气泡，上一轮正文已作为独立消息
            // 落入列表，若不清会把上一轮文本残留拼进本轮造成“重复语句”
            streamingText.reset();
            // 上一轮消息已定稿入列，消息列表结构变化需全局通知
            _host._notifyNow();
          } else if (event is RetryEvent) {
            final reason = event.reason.trim();
            if (reason.isNotEmpty) {
              attemptReasons.add('#${event.attempt}: $reason');
            }
            // 瞬态错误自动重试：在流式气泡顶部提示用户，等待退避后重发
            // (低频但即时可见，局部立即刷新)
            streamingText.setNotice(
              _host.vmL10n.vmChatRetryNotice(
                event.attempt,
                event.maxAttempts,
                event.reason,
                event.delay.inSeconds > 0
                    ? _host.vmL10n.vmChatRetryDelayed(event.delay.inSeconds)
                    : _host.vmL10n.vmChatRetrySoon,
              ),
            );
          } else if (event is UsageEvent) {
            _recordModelUsage(event.usage);
          } else if (event is CompactionEvent) {
            // 上下文自动压缩完成：状态栏提示 (原始消息仍完整保留在对话流中)
            _host._statusMessage = _host.vmL10n.vmChatCompacted(
              event.tokensBefore,
              event.tokensAfter,
            );
            _host._notifyNow();
          } else if (event is ToolResultEvent) {
            _host._notifyNow();
          } else if (event is ErrorEvent) {
            final localized = localizeHarnessError(_host.vmL10n, event);
            final providerLabel = _host._harness.providerLabel?.trim();
            final modelId = _host._harness.provider?.modelId.trim();
            _lastModelError = ChatModelError(
              message: localized,
              modelLabel: providerLabel == null || providerLabel.isEmpty
                  ? modelId
                  : (modelId == null || modelId.isEmpty
                      ? providerLabel
                      : '$providerLabel / $modelId'),
              attemptReasons: List<String>.unmodifiable(attemptReasons),
              occurredAt: DateTime.now(),
            );
            _host.reportError(
              localized,
              source: AppNoticeSource.agent,
              notify: false,
            );
            _host._notifyNow();
          }
        },
        onError: (e) {
          _host.reportError(
            _host.vmL10n.vmChatError('$e'),
            source: AppNoticeSource.agent,
            notify: false,
          );
          if (!completer.isCompleted) completer.complete();
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
        cancelOnError: true,
      );

      await completer.future;
    } catch (e) {
      _host.reportError(
        _host.vmL10n.vmChatError('$e'),
        source: AppNoticeSource.agent,
        notify: false,
      );
    } finally {
      chatSubscription = null;
      chatCompletion = null;
      _host._isChatStreaming = false;
      streamingText.reset();
      // 先提交最终气泡与停止键状态，不等会话目录扫描/日志落盘。
      _host._notifyNow();
      await refreshSessions();
      if (!paused && !suppressDrain && queue.isNotEmpty) {
        final next = queue.removeAt(0);
        unawaited(ChatQueueStore.instance.removeFirst());
        await sendChatMessage(next.content, images: next.images);
      }
    }
  }


  Future<void> abortChat() async {
    if (!_host._isChatStreaming) return;
    final completion = chatCompletion;
    _host._harness.abort();
    final question = _host._activeQuestionPrompt;
    if (question != null && !question.completer.isCompleted) {
      question.completer.complete(null);
    }
    // 由正常 onDone 收尾，避免 cancel() 等待网络、且不再令 send 的 Future 永久挂起。
    await completion?.future;
    _host._statusMessage = _host.vmL10n.vmChatForceAborted;
    _host._notifyNow();
  }


  Future<List<String>?> _presentQuestionsToUser(
    List<AgentQuestion> questions,
  ) async {
    final completer = Completer<List<String>?>();
    _host._activeQuestionPrompt = AgentQuestionPrompt(
      questions: questions,
      completer: completer,
    );
    _host._notifyNow();

    try {
      final answers = await completer.future;
      return answers;
    } finally {
      _host._activeQuestionPrompt = null;
      _host._notifyNow();
    }
  }

  /// 付费生图申请确认 (内嵌于对话流，纯选择按钮，禁止自定义文本框)
  Future<bool> _confirmPaidGeneration({
    required NaiGenerationParams params,
    required int estimatedCost,
  }) async {
    final threshold = _host._config.agentAutoApproveAnlas;
    if (shouldAutoApproveGeneration(estimatedCost, threshold)) {
      return true;
    }
    final reasons = buildPaidGenerationReasons(params);
    final reasonText = reasons.isEmpty
        ? _host.vmL10n.vmCostNoOpusQuota
        : reasons.join('、');
    final costText = estimatedCost > 0
        ? _host.vmL10n.vmCostEstimate(estimatedCost)
        : _host.vmL10n.vmCostWillCost;
    final answer = await _presentQuestionsToUser([
      AgentQuestion(
        header: _host.vmL10n.vmCostTitle,
        question: _host.vmL10n.vmCostGenQuestion(reasonText, costText),
        allowCustomInput: false,
        options: [
          AgentQuestionOption(
            label: _host.vmL10n.vmCostGenConfirm,
            description: _host.vmL10n.vmCostGenConfirmDesc,
          ),
          AgentQuestionOption(
            label: _host.vmL10n.vmCostGenCancel,
            description: _host.vmL10n.vmCostGenCancelDesc,
          ),
        ],
      ),
    ]);

    if (answer == null || answer.isEmpty) return false;
    return answer.first.contains(_host.vmL10n.vmCostGenConfirm);
  }

  Future<bool> _confirmCharacterTagChange(String summary) async {
    final answer = await _presentQuestionsToUser([
      AgentQuestion(
        header: _host.vmL10n.vmCharTagConfirmTitle,
        question: summary,
        allowCustomInput: false,
        options: [
          AgentQuestionOption(label: _host.vmL10n.vmCharTagConfirm),
          AgentQuestionOption(label: _host.vmL10n.vmCharTagCancel),
        ],
      ),
    ]);
    if (answer == null || answer.isEmpty) return false;
    return answer.first.contains(_host.vmL10n.vmCharTagConfirm);
  }

  /// 付费超分确认 (内嵌于对话流，纯选择按钮)
  Future<bool> _confirmPaidUpscale({
    required int estimatedCost,
    required int inputWidth,
    required int inputHeight,
  }) async {
    final answer = await _presentQuestionsToUser([
      AgentQuestion(
        header: _host.vmL10n.vmCostTitle,
        question: _host.vmL10n.vmCostUpscaleQuestion(
          inputWidth,
          inputHeight,
          estimatedCost,
        ),
        allowCustomInput: false,
        options: [
          AgentQuestionOption(
            label: _host.vmL10n.vmCostUpscaleConfirm,
            description: _host.vmL10n.vmCostUpscaleConfirmDesc,
          ),
          AgentQuestionOption(
            label: _host.vmL10n.vmCostUpscaleCancel,
            description: _host.vmL10n.vmCostUpscaleCancelDesc,
          ),
        ],
      ),
    ]);

    if (answer == null || answer.isEmpty) return false;
    return answer.first.contains(_host.vmL10n.vmCostUpscaleConfirm);
  }


  void _recordModelUsage(TokenUsage usage) {
    final providerId = _host._harness.providerLabel ?? 'unknown';
    final modelId = _host._harness.provider?.modelId ?? 'unknown';
    final key = '$providerId/$modelId';
    _host._sessionModelUsage[key] = (_host._sessionModelUsage[key] ?? const TokenUsage())
        .add(usage);
    _host._usageLedger.record(
      key: 'usage_${DateTime.now().microsecondsSinceEpoch}',
      provider: providerId,
      model: modelId,
      usage: usage,
    );
    _host._notifyNow();
  }

  /// 从剩余消息中重新聚合本会话各模型用量 (回溯/清空后调用)
  void _recomputeSessionUsage() {
    final updatedUsage = <String, TokenUsage>{};
    for (final msg in _host._harness.messages) {
      if (msg.role == AgentRole.assistant &&
          msg.providerModelKey != null &&
          (msg.usage?.total ?? 0) > 0) {
        final key = _host.displayNameForModelKey(msg.providerModelKey!);
        updatedUsage[key] = (updatedUsage[key] ?? const TokenUsage()).add(
          msg.usage!,
        );
      }
    }
    _host._sessionModelUsage = updatedUsage;
  }

}
