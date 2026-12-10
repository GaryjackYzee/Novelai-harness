part of '../studio_view_model.dart';

/// Agent 对话输入框草稿状态；只负责文本、防抖落盘与清空。
class ChatComposerController {
  ChatComposerController({required this.saveDraft});

  final Future<void> Function(String draft) saveDraft;

  String _draft = '';
  Timer? _saveTimer;
  bool _dirty = false;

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
}
