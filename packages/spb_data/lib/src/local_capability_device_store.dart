import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

/// 把高熵设备凭据保存在系统安全存储中，按用户与设备双重隔离。
class LocalCapabilityDeviceStore implements LocalCapabilityDeviceIdentityStore {
  LocalCapabilityDeviceStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String _prefix = 'spb.local_capability.device.v1.';
  final FlutterSecureStorage _storage;

  @override
  Future<void> save(LocalCapabilityDeviceIdentity identity) async {
    if (!identity.isValid) throw const ValidationError('设备身份无效');
    final value = jsonEncode({
      'user_id': identity.userId,
      'device_id': identity.deviceId,
      'credential': identity.credential,
    });
    try {
      await _storage.write(
        key: _key(identity.userId, identity.deviceId),
        value: value,
      );
    } on Object catch (error) {
      throw StorageError('保存设备凭据失败', cause: error);
    }
  }

  @override
  Future<LocalCapabilityDeviceIdentity?> read(
    String userId,
    String deviceId,
  ) async {
    try {
      final raw = await _storage.read(key: _key(userId, deviceId));
      if (raw == null || raw.isEmpty) return null;
      final value = jsonDecode(raw);
      if (value is! Map) return null;
      final identity = LocalCapabilityDeviceIdentity(
        userId: value['user_id'] is String ? value['user_id'] as String : '',
        deviceId: value['device_id'] is String
            ? value['device_id'] as String
            : '',
        credential: value['credential'] is String
            ? value['credential'] as String
            : '',
      );
      if (!identity.isValid ||
          identity.userId != userId ||
          identity.deviceId != deviceId) {
        SpbLog.warn('安全存储中的设备身份无效，忽略凭据');
        return null;
      }
      return identity;
    } on Object catch (error) {
      throw StorageError('读取设备凭据失败', cause: error);
    }
  }

  @override
  Future<List<LocalCapabilityDeviceIdentity>> listForUser(String userId) async {
    try {
      final all = await _storage.readAll();
      final prefix = _userPrefix(userId);
      final identities = <LocalCapabilityDeviceIdentity>[];
      for (final entry in all.entries) {
        if (!entry.key.startsWith(prefix)) continue;
        final value = jsonDecode(entry.value);
        if (value is! Map) continue;
        final identity = LocalCapabilityDeviceIdentity(
          userId: value['user_id'] is String ? value['user_id'] as String : '',
          deviceId: value['device_id'] is String
              ? value['device_id'] as String
              : '',
          credential: value['credential'] is String
              ? value['credential'] as String
              : '',
        );
        if (identity.isValid && identity.userId == userId) {
          identities.add(identity);
        }
      }
      return List<LocalCapabilityDeviceIdentity>.unmodifiable(identities);
    } on Object catch (error) {
      throw StorageError('列出设备凭据失败', cause: error);
    }
  }

  @override
  Future<void> clearForUser(String userId) async {
    try {
      final all = await _storage.readAll();
      final prefix = _userPrefix(userId);
      for (final key in all.keys.where((key) => key.startsWith(prefix))) {
        await _storage.delete(key: key);
      }
    } on Object catch (error) {
      throw StorageError('清除设备凭据失败', cause: error);
    }
  }

  static String _key(String userId, String deviceId) =>
      '${_userPrefix(userId)}${_encode(deviceId)}';

  static String _userPrefix(String userId) => '$_prefix${_encode(userId)}.';

  static String _encode(String value) =>
      base64Url.encode(utf8.encode(value)).replaceAll('=', '');
}
