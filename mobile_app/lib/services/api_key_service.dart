import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';

/// Manages the user's BYOK Gemini API key in secure storage and provides a
/// one-tap helper to open Google AI Studio to create a key.
class ApiKeyService {
  ApiKeyService({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const String _storageKey = 'gemini_api_key';

  /// Official Google AI Studio page where users can create a free Gemini API key.
  static final Uri aiStudioKeyUri =
      Uri.parse('https://aistudio.google.com/apikey');

  final FlutterSecureStorage _storage;

  /// Persists [apiKey] after trimming surrounding whitespace.
  Future<void> saveKey(String apiKey) async {
    await _storage.write(key: _storageKey, value: apiKey.trim());
  }

  /// Reads the stored API key, or returns `null` if none is saved.
  Future<String?> readKey() async {
    final value = await _storage.read(key: _storageKey);
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Removes the stored API key.
  Future<void> deleteKey() async {
    await _storage.delete(key: _storageKey);
  }

  /// Returns `true` when a non-empty API key is stored.
  Future<bool> hasKey() async => (await readKey()) != null;

  /// Opens [aiStudioKeyUri] in the device's external browser.
  Future<bool> openAiStudioKeyPage() {
    return launchUrl(aiStudioKeyUri, mode: LaunchMode.externalApplication);
  }
}
