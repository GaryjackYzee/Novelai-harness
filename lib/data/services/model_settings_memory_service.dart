import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 单个模型的采样参数记忆。
class ModelSettingsMemory {
  const ModelSettingsMemory({
    required this.steps,
    required this.scale,
    required this.cfgRescale,
    required this.samplerId,
    required this.noiseScheduleId,
    this.varietyPlus = false,
  });

  final int steps;
  final double scale;
  final double cfgRescale;
  final String samplerId;
  final String noiseScheduleId;
  final bool varietyPlus;

  Map<String, Object?> toJson() => {
    'steps': steps,
    'scale': scale,
    'cfgRescale': cfgRescale,
    'sampler': samplerId,
    'noiseSchedule': noiseScheduleId,
    'varietyPlus': varietyPlus,
  };

  factory ModelSettingsMemory.fromJson(Map<String, dynamic> json) {
    return ModelSettingsMemory(
      steps: (json['steps'] as num?)?.toInt() ?? 28,
      scale: (json['scale'] as num?)?.toDouble() ?? 5.0,
      cfgRescale: (json['cfgRescale'] as num?)?.toDouble() ?? 0.0,
      samplerId: '${json['sampler'] ?? 'k_euler'}',
      noiseScheduleId: '${json['noiseSchedule'] ?? 'karras'}',
      varietyPlus: json['varietyPlus'] == true,
    );
  }
}

/// 按模型保存采样参数；只写本机 SharedPreferences，不进入云端同步。
class ModelSettingsMemoryService {
  ModelSettingsMemoryService._();

  static final ModelSettingsMemoryService instance =
      ModelSettingsMemoryService._();

  static const String _key = 'novelai_model_settings_memory_v1';

  Map<String, ModelSettingsMemory> _cache = const {};
  bool _loaded = false;

  Map<String, ModelSettingsMemory> get values => _cache;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      _cache = {
        for (final entry in decoded.entries)
          if (entry.value is Map)
            '${entry.key}': ModelSettingsMemory.fromJson(
              Map<String, dynamic>.from(entry.value as Map),
            ),
      };
    } on Object {
      _cache = const {};
    }
  }

  Future<void> save(Map<String, ModelSettingsMemory> values) async {
    _cache = Map.unmodifiable(values);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          for (final entry in values.entries)
            entry.key: entry.value.toJson(),
        }),
      );
    } on Object {
      // 本地记忆失败不影响生成。
    }
  }
}
