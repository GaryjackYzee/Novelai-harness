import 'dart:convert';
import 'dart:isolate';

import '../../../data/services/library_service.dart';
import '../types.dart';
import 'agent_tool.dart';

/// 在资料库文档里按正则 / 关键词检索，返回 文件:行号:内容。
///
/// 与 library 工具的 search 相比，这里支持正则、包含过滤与逐行结果，
/// 更适合 agent 精确查找设定、标签或代码片段。
class GrepTool extends AgentTool {
  GrepTool({
    required this.listFiles,
    required this.readFile,
  }) : super(
          name: 'grep',
          label: '正则检索',
          description:
              '在资料库文档中按正则检索文本，返回「文件:行号: 内容」。支持 include 过滤（如 *.md）、ignore_case 与 max_results。适合查找设定、标签、角色名等。',
          parameters: {
            'type': 'object',
            'properties': {
              'pattern': {
                'type': 'string',
                'description': '正则表达式或普通关键词',
              },
              'include': {
                'type': 'string',
                'description': '可选文件名过滤，如 *.md / *.txt',
              },
              'ignore_case': {
                'type': 'boolean',
                'description': '忽略大小写，默认 true',
              },
              'max_results': {
                'type': 'integer',
                'minimum': 1,
                'maximum': 200,
                'description': '最多返回条数，默认 50',
              },
            },
            'required': ['pattern'],
          },
        );

  final Future<List<LibraryFile>> Function() listFiles;
  final Future<String> Function(LibraryFile file) readFile;

  @override
  Future<ToolResult> execute(
    String toolCallId,
    Map<String, dynamic> args,
  ) async {
    final pattern = (args['pattern'] as String? ?? '').trim();
    if (pattern.isEmpty) {
      return ToolResult(
        toolCallId: toolCallId,
        content: 'grep 需要 pattern。',
        isError: true,
      );
    }
    if (pattern.length > 256) {
      return ToolResult(
        toolCallId: toolCallId,
        content: '正则长度不能超过 256 字符。',
        isError: true,
      );
    }
    final ignoreCase = args['ignore_case'] != false;
    final maxResults = ((args['max_results'] as num?)?.toInt() ?? 50)
        .clamp(1, 200)
        .toInt();
    final include = (args['include'] as String? ?? '').trim().toLowerCase();
    try {
      RegExp(pattern, caseSensitive: !ignoreCase);
    } on FormatException catch (error) {
      return ToolResult(
        toolCallId: toolCallId,
        content: '正则无效：${error.message}',
        isError: true,
      );
    }

    final List<LibraryFile> files;
    try {
      files = await listFiles();
    } on Object catch (error) {
      return ToolResult(
        toolCallId: toolCallId,
        content: '资料库不可用：$error',
        isError: true,
      );
    }
    if (files.isEmpty) {
      return ToolResult(toolCallId: toolCallId, content: '资料库为空。');
    }

    // 读取文本在宿主 isolate 完成，正则匹配放到独立 isolate，避免灾难性回溯阻塞 UI。
    final entries = <Map<String, String>>[];
    var scanned = 0;
    var totalChars = 0;
    for (final file in files) {
      if (entries.length >= 400) break;
      if (include.isNotEmpty && !_matchesInclude(file.name, include)) {
        continue;
      }
      scanned += 1;
      try {
        final text = await readFile(file);
        if (totalChars + text.length > 4 * 1024 * 1024) continue;
        totalChars += text.length;
        entries.add({'name': file.name, 'text': text});
      } on Object catch (error) {
        entries.add({'name': file.name, 'error': '$error'});
      }
    }
    final matchResult = await Isolate.run(
      () => _grepEntries(pattern, ignoreCase, maxResults, entries),
    ).timeout(
      const Duration(seconds: 5),
      onTimeout: () => <String, Object>{'timeout': true, 'hits': <String>[]},
    );
    if (matchResult['timeout'] == true) {
      return ToolResult(
        toolCallId: toolCallId,
        content: '正则检索超过 5 秒，已中止。请缩小范围或简化表达式。',
        isError: true,
      );
    }
    final hits = (matchResult['hits'] as List).cast<String>();

    if (hits.isEmpty) {
      return ToolResult(
        toolCallId: toolCallId,
        content: '没有匹配「$pattern」（扫描 $scanned 个文件）。',
      );
    }
    final header = '匹配 ${hits.length}${hits.length >= maxResults ? '+' : ''} 条'
        '（扫描 $scanned 个文件）：';
    return ToolResult(
      toolCallId: toolCallId,
      content: '$header\n${hits.join('\n')}',
    );
  }

  bool _matchesInclude(String name, String include) {
    final lower = name.toLowerCase();
    if (include.startsWith('*.')) {
      return lower.endsWith(include.substring(1));
    }
    return lower.contains(include);
  }
}

Map<String, Object> _grepEntries(
  String pattern,
  bool ignoreCase,
  int maxResults,
  List<Map<String, String>> entries,
) {
  final hits = <String>[];
  final regExp = RegExp(pattern, caseSensitive: !ignoreCase);
  for (final entry in entries) {
    if (hits.length >= maxResults) break;
    final name = entry['name'] ?? '';
    final error = entry['error'];
    if (error != null) {
      hits.add('$name: <读取失败：$error>');
      continue;
    }
    final lines = const LineSplitter().convert(entry['text'] ?? '');
    for (var index = 0; index < lines.length; index += 1) {
      if (!regExp.hasMatch(lines[index])) continue;
      final line = lines[index].trim();
      final clipped = line.length > 300 ? '${line.substring(0, 300)}…' : line;
      hits.add('$name:${index + 1}: $clipped');
      if (hits.length >= maxResults) break;
    }
  }
  return {'hits': hits, 'timeout': false};
}
