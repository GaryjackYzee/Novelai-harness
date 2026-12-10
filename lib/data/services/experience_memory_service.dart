import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 跨会话经验档案：memory.md 的滚动不会丢弃这里的历史偏好。
class ExperienceMemoryService {
  ExperienceMemoryService._();

  static final ExperienceMemoryService instance =
      ExperienceMemoryService._();

  static const int _maxRecordedEntries = 800;
  final List<String> _records = <String>[];
  String _markdown = '';
  bool _loaded = false;
  String? _lastError;

  String get markdown => _markdown;
  String? get lastError => _lastError;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final text = await file.readAsString();
      _records
        ..clear()
        ..addAll(_parseRecords(text));
      _markdown = text.trim();
    } on Object catch (error) {
      _lastError = error.toString();
    }
  }

  /// 把一条长期记忆归档；重复内容只保留一次，不随 memory 300 条滚动删除。
  Future<void> observe(String text) async {
    final value = text.trim();
    if (value.isEmpty) return;
    if (_records.contains(value)) return;
    _records.insert(0, value);
    if (_records.length > _maxRecordedEntries) {
      _records.removeRange(_maxRecordedEntries, _records.length);
    }
    await _rebuild();
  }

  Future<void> observeAll(Iterable<String> entries) async {
    var changed = false;
    for (final entry in entries) {
      final value = entry.trim();
      if (value.isEmpty || _records.contains(value)) continue;
      _records.add(value);
      changed = true;
    }
    if (_records.length > _maxRecordedEntries) {
      _records.removeRange(_maxRecordedEntries, _records.length);
    }
    if (changed) await _rebuild();
  }

  Future<void> _rebuild() async {
    final stable = <String>[];
    final hotspots = <String>[];
    for (final record in _records) {
      final lower = record.toLowerCase();
      if (RegExp(
        r'偏好|喜欢|常用|固定|默认|习惯|风格|画风|角色|模型|尺寸|工作流',
      ).hasMatch(lower)) {
        stable.add(record);
      } else {
        hotspots.add(record);
      }
    }
    final buffer = StringBuffer()
      ..writeln('# 用户经验档案')
      ..writeln()
      ..writeln('> 由长期记忆自动归档，不随 memory 的 300 条滚动而丢失。')
      ..writeln()
      ..writeln('## 稳定偏好')
      ..writeln();
    if (stable.isEmpty) {
      buffer.writeln('- （暂无）');
    } else {
      for (final item in stable.take(200)) {
        buffer.writeln('- $item');
      }
    }
    buffer
      ..writeln()
      ..writeln('## 近期热点')
      ..writeln();
    if (hotspots.isEmpty) {
      buffer.writeln('- （暂无）');
    } else {
      for (final item in hotspots.take(120)) {
        buffer.writeln('- $item');
      }
    }
    final topics = _topTopics(_records);
    buffer
      ..writeln()
      ..writeln('## 高频主题')
      ..writeln();
    if (topics.isEmpty) {
      buffer.writeln('- （暂无）');
    } else {
      for (final item in topics) {
        buffer.writeln('- ${item.key} × ${item.value}');
      }
    }
    buffer
      ..writeln()
      ..writeln('## 经验记录')
      ..writeln();
    for (final item in _records) {
      buffer.writeln('- $item');
    }
    _markdown = buffer.toString().trim();
    try {
      final file = await _file();
      await file.writeAsString(_markdown, flush: true);
      _lastError = null;
    } on Object catch (error) {
      _lastError = error.toString();
    }
  }

  List<MapEntry<String, int>> _topTopics(List<String> records) {
    const stopWords = <String>{
      'the', 'and', 'for', 'with', 'that', 'this', 'from', 'have', 'has',
      'not', 'are', 'was', 'were', 'you', 'your', 'user', 'prefer', 'prefers',
      '使用', '用户', '一个', '可以', '需要', '不要', '已经', '没有', '这个', '那个',
    };
    final counts = <String, int>{};
    void add(String token) {
      final value = token.trim().toLowerCase();
      if (value.length < 2 || stopWords.contains(value)) return;
      counts[value] = (counts[value] ?? 0) + 1;
    }

    for (final record in records) {
      for (final match in RegExp(r'[a-z0-9_]{3,}').allMatches(record.toLowerCase())) {
        add(match.group(0)!);
      }
      for (final run in RegExp(r'[\u4e00-\u9fff]{2,}').allMatches(record)) {
        final text = run.group(0)!;
        for (var size = 2; size <= 4 && size <= text.length; size++) {
          for (var i = 0; i + size <= text.length; i++) {
            add(text.substring(i, i + size));
          }
        }
      }
    }
    final entries = counts.entries
        .where((entry) => entry.value >= 2)
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.take(12).toList(growable: false);
  }

  Future<File> _file() async {
    final root = await getApplicationSupportDirectory();
    final dir = Directory(p.join(root.path, 'memory'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return File(p.join(dir.path, 'experience.md'));
  }

  List<String> _parseRecords(String markdown) {
    final records = <String>[];
    var inRecords = false;
    for (final line in const LineSplitter().convert(markdown)) {
      if (line.trim() == '## 经验记录') {
        inRecords = true;
        continue;
      }
      if (inRecords && line.startsWith('## ')) break;
      if (!inRecords || !line.startsWith('- ')) continue;
      final value = line.substring(2).trim();
      if (value.isNotEmpty) records.add(value);
    }
    return records;
  }
}
