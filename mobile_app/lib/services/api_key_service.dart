import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Provides a stable per-device anonymous identifier stored in secure storage
/// for AI proxy rate limiting.
class ApiKeyService {
  ApiKeyService({
    FlutterSecureStorage? storage,
    Random? random,
  })  : _storage = storage ?? const FlutterSecureStorage(),
        _random = random ?? Random.secure();

  static const String _deviceIdKey = 'ai_device_id';

  final FlutterSecureStorage _storage;
  final Random _random;

  /// Returns the persisted 32-character hex device ID, creating and storing one
  /// on first use.
  Future<String> getOrCreateDeviceId() async {
    final existing = await _storage.read(key: _deviceIdKey);
    if (existing != null && existing.trim().isNotEmpty) {
      return existing.trim();
    }

    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    final generated = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    await _storage.write(key: _deviceIdKey, value: generated);
    return generated;
  }
}
