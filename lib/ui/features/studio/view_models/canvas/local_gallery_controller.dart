import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../../../data/models/nai_generation_params.dart';
import '../../../../../data/models/nai_image_result.dart';
import '../../../../../data/repositories/novelai_repository.dart';
import '../../../../../data/services/image_thumbnail_service.dart';

/// 本地图源扫描与缩略图缓存，独立于 SourceGalleryView 的 UI 状态。
class LocalGalleryController extends ChangeNotifier {
  LocalGalleryController({
    required this.saveDirectory,
    required this.historyEntries,
  });

  final String Function() saveDirectory;
  final List<NaiGeneratedImage> Function() historyEntries;

  List<NaiGeneratedImage> _images = const [];
  bool _scanning = false;
  bool _disposed = false;
  int _scanEpoch = 0;
  final Map<String, Future<Uint8List?>> _thumbFutures = {};
  final LinkedHashMap<String, Uint8List> _thumbBytes =
      LinkedHashMap<String, Uint8List>();

  List<NaiGeneratedImage> get images => _images;
  bool get scanning => _scanning;

  Future<void> scan() async {
    if (_disposed) return;
    final epoch = ++_scanEpoch;
    final dir = saveDirectory().trim();
    if (dir.isEmpty) {
      _images = const [];
      _scanning = false;
      _notify();
      return;
    }
    _scanning = true;
    _notify();
    final scanned = <NaiGeneratedImage>[];
    var succeeded = false;
    try {
      final historyByPath = <String, NaiGeneratedImage>{};
      for (final image in historyEntries()) {
        final path = image.displayFilePath;
        if (path != null && path.isNotEmpty) historyByPath[path] = image;
      }
      final files = await Isolate.run(() => _scanLocalImagePaths(dir));
      for (final file in files) {
        final path = file['path']! as String;
        final known = historyByPath[path];
        if (known != null) {
          scanned.add(known);
          continue;
        }
        scanned.add(
          NaiGeneratedImage(
            id: 'local:$path',
            bytes: Uint8List(0),
            localFilePath: path,
            params: const NaiGenerationParams(prompt: ''),
            createdAt: DateTime.fromMillisecondsSinceEpoch(
              file['modified']! as int,
            ),
            seed: 0,
            isOpusFree: false,
          ),
        );
      }
      succeeded = true;
    } on Object {
      // 目录不可读时保留已有列表。
    }
    if (!succeeded) {
      if (_disposed || epoch != _scanEpoch) return;
      _scanning = false;
      _notify();
      return;
    }
    scanned.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (_disposed || epoch != _scanEpoch) return;
    _images = scanned;
    _scanning = false;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<Uint8List?> thumbnailFor(NaiGeneratedImage image) {
    final existing = image.thumbnailBytes;
    if (existing != null && existing.isNotEmpty) return Future.value(existing);
    final path = image.displayFilePath;
    if (path == null || path.isEmpty) return Future.value(null);
    final cached = _thumbBytes.remove(path);
    if (cached != null) {
      _thumbBytes[path] = cached;
      return Future.value(cached);
    }
    final future = _thumbFutures.putIfAbsent(
      path,
      () => ImageThumbnailService.load(
        sourcePath: path,
        cacheDirectory: NovelAiRepository.thumbnailDirOf(saveDirectory()),
      ).then((bytes) {
        if (bytes != null && bytes.isNotEmpty) {
          _thumbBytes.remove(path);
          _thumbBytes[path] = bytes;
          while (_thumbBytes.length > 320) {
            _thumbBytes.remove(_thumbBytes.keys.first);
          }
        }
        return bytes;
      }).catchError((Object _) {
        _thumbFutures.remove(path);
        return null;
      }),
    );
    while (_thumbFutures.length > 600) {
      _thumbFutures.remove(_thumbFutures.keys.first);
    }
    return future;
  }
}

List<Map<String, Object>> _scanLocalImagePaths(String saveDir) {
  final result = <Map<String, Object>>[];
  final cacheSegment =
      '${p.separator}${NovelAiRepository.kCacheDirName}${p.separator}';
  final thumbSegment = '${p.separator}thumbnails${p.separator}';
  try {
    for (final entity in Directory(saveDir).listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final lower = entity.path.toLowerCase();
      if (!lower.endsWith('.png') &&
          !lower.endsWith('.jpg') &&
          !lower.endsWith('.jpeg') &&
          !lower.endsWith('.webp')) {
        continue;
      }
      if (lower.contains(cacheSegment) ||
          lower.contains(thumbSegment) ||
          lower.endsWith('_raw.png') ||
          lower.endsWith('_raw.jpg') ||
          lower.endsWith('_raw.webp')) {
        continue;
      }
      FileStat stat;
      try {
        stat = entity.statSync();
      } on Object {
        continue;
      }
      result.add({
        'path': entity.path,
        'modified': stat.modified.millisecondsSinceEpoch,
      });
    }
  } on Object {
    // 返回已收集部分。
  }
  return result;
}
