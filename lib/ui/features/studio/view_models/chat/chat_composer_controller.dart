part of '../studio_view_model.dart';

/// Agent 对话输入框草稿状态；只负责文本、防抖落盘与清空。
class ChatComposerController {
  ChatComposerController({required this.saveDraft});

  late StudioViewModel host;
  final Future<void> Function(String draft) saveDraft;

  void attachImage(AgentMessageImage image) {
    _publish(draft, <AgentMessageImage>[image], appendImages: true);
    host._notifyNow();
  }

  void attachSource({required String text, AgentMessageImage? image}) {
    _publish(
      text,
      image == null ? const <AgentMessageImage>[] : <AgentMessageImage>[image],
    );
    host._notifyNow();
  }

  void attachText(String text) => attachSource(text: text);

  void publishRestore(
    String text,
    List<AgentMessageImage> images, {
    bool appendImages = false,
  }) {
    _publish(text, images, appendImages: appendImages);
  }

  void _publish(
    String text,
    List<AgentMessageImage> images, {
    bool appendImages = false,
  }) {
    restoreEpoch++;
    restoreState = ComposerRestore(
      epoch: restoreEpoch,
      text: text,
      images: List<AgentMessageImage>.unmodifiable(images),
      appendImages: appendImages,
    );
    restore(text);
    unawaited(host._configService.saveChatDraft(text));
  }

  String _draft = '';
  Timer? _saveTimer;
  bool _dirty = false;
  ComposerRestore? restoreState;
  int restoreEpoch = 0;
  ComposerInsertion? insertion;
  int insertionEpoch = 0;

  String get draft => _draft;

  void restore(String value) {
    _saveTimer?.cancel();
    _draft = value;
    _dirty = false;
  }

  void update(String value) {
    if (_draft == value) return;
    _draft = value;
    _dirty = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 300), () {
      final value = _draft;
      unawaited(
        saveDraft(value).then((_) {
          if (_draft == value) _dirty = false;
        }),
      );
    });
  }

  void clear() {
    _saveTimer?.cancel();
    _draft = '';
    _dirty = false;
    unawaited(saveDraft(''));
  }

  void cancelSave() => _saveTimer?.cancel();

  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    _dirty = false;
    await saveDraft(_draft);
  }

  void dispose() {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (_dirty) {
      _dirty = false;
      unawaited(saveDraft(_draft));
    }
  }

  void insertComboToChatInput(PromptComboEntry combo) {
    insertTagToChatInput(
      promptComboTagText(combo),
      title: combo.title,
      entryId: combo.id,
    );
  }

  /// 把任意词库 tag 插入对话输入框，供 Agent 直接使用。
  void insertTagToChatInput(
    String tag, {
    String? title,
    String? entryId,
  }) {
    final value = tag.trim();
    if (value.isEmpty) return;
    final current = draft;
    final needsSpace =
        current.isNotEmpty && !RegExp(r'\s$').hasMatch(current);
    final inserted = needsSpace ? ' $value' : value;
    update('$current$inserted');
    insertionEpoch++;
    insertion = ComposerInsertion(
      epoch: insertionEpoch,
      text: inserted,
      focus: true,
      asTagChip: true,
      displayTitle: title,
      entryId: entryId,
    );
    host._notifyNow();
  }

  void insertCharacterToChatInput(PromptComboEntry combo) {
    final mention = '${formatCharacterMention(combo.title)} ';
    final current = draft;
    final needsSpace =
        current.isNotEmpty && !RegExp(r'\s$').hasMatch(current);
    final inserted = needsSpace ? ' $mention' : mention;
    update('$current$inserted');
    insertionEpoch++;
    insertion = ComposerInsertion(
      epoch: insertionEpoch,
      text: inserted,
      focus: true,
    );
    host._notifyNow();
  }

  /// 更新 Agent 对话草稿输入文本 (300ms 防抖落盘)

  String get chatDraft => _draft;

  ComposerRestore? get composerRestore => restoreState;

  ComposerInsertion? get composerInsertion => insertion;

  void acknowledgeRestore(int epoch) {
    if (restoreState?.epoch == epoch) restoreState = null;
  }

  void acknowledgeInsertion(int epoch) {
    if (insertion?.epoch == epoch) insertion = null;
  }

  void updateDraft(String value) => update(value);
}
