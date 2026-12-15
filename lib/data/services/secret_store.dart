import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:win32/win32.dart' as win32;

/// 敏感凭证存储抽象边界，隔离 API Key / Token 与普通应用偏好配置。
abstract interface class SecretStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

/// SharedPreferences + Windows DPAPI。
///
/// Windows 上写入前用当前 Windows 用户的 DPAPI 加密，磁盘值带 `enc:v1:` 前缀；
/// 旧明文值仍可读取，下一次写入自动迁移。非 Windows 平台保持 SharedPreferences。
class SharedPreferencesSecretStore implements SecretStore {
  const SharedPreferencesSecretStore();

  static const _prefix = 'enc:v1:';

  @override
  Future<String?> read(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(key);
    if (value == null) return null;
    if (!value.startsWith(_prefix)) return value;
    if (!Platform.isWindows) return null;
    try {
      return _unprotect(value.substring(_prefix.length));
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    final stored = Platform.isWindows && value.isNotEmpty
        ? '$_prefix${_protect(value)}'
        : value;
    if (!await prefs.setString(key, stored)) {
      throw StateError('密钥保存失败: $key');
    }
  }

  @override
  Future<void> delete(String key) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(key)) {
      throw StateError('密钥删除失败: $key');
    }
  }

  String _protect(String value) {
    final inputBytes = utf8.encode(value);
    final inputPtr = calloc<Uint8>(inputBytes.length);
    final inputBlob = calloc<win32.CRYPT_INTEGER_BLOB>();
    final outputBlob = calloc<win32.CRYPT_INTEGER_BLOB>();
    try {
      inputPtr.asTypedList(inputBytes.length).setAll(0, inputBytes);
      inputBlob.ref
        ..cbData = inputBytes.length
        ..pbData = inputPtr;
      final ok = win32.CryptProtectData(
        inputBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        0,
        outputBlob,
      );
      if (ok == 0) {
        throw StateError('DPAPI 加密失败');
      }
      final size = outputBlob.ref.cbData;
      final bytes = outputBlob.ref.pbData.asTypedList(size);
      final encoded = base64Encode(bytes);
      win32.LocalFree(outputBlob.ref.pbData.cast());
      outputBlob.ref.pbData = nullptr;
      return encoded;
    } finally {
      calloc.free(inputBlob);
      calloc.free(inputPtr);
      calloc.free(outputBlob);
    }
  }

  String _unprotect(String encoded) {
    final inputBytes = base64Decode(encoded);
    final inputPtr = calloc<Uint8>(inputBytes.length);
    final inputBlob = calloc<win32.CRYPT_INTEGER_BLOB>();
    final outputBlob = calloc<win32.CRYPT_INTEGER_BLOB>();
    try {
      inputPtr.asTypedList(inputBytes.length).setAll(0, inputBytes);
      inputBlob.ref
        ..cbData = inputBytes.length
        ..pbData = inputPtr;
      final ok = win32.CryptUnprotectData(
        inputBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        0,
        outputBlob,
      );
      if (ok == 0) {
        throw StateError('DPAPI 解密失败');
      }
      final size = outputBlob.ref.cbData;
      final bytes = outputBlob.ref.pbData.asTypedList(size);
      final value = utf8.decode(bytes);
      win32.LocalFree(outputBlob.ref.pbData.cast());
      outputBlob.ref.pbData = nullptr;
      return value;
    } finally {
      calloc.free(inputBlob);
      calloc.free(inputPtr);
      calloc.free(outputBlob);
    }
  }
}
