import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists reading position and reader preferences using [SharedPreferences].
class ReadingStateService {
  ReadingStateService({SharedPreferences? prefs}) : _prefs = prefs;

  static const String _positionKey = 'reading_position';
  static const String _fontSizeKey = 'reader_font_size';
  static const String _themeModeKey = 'reader_theme_mode';
  static const double defaultFontSize = 18.0;

  SharedPreferences? _prefs;

  Future<SharedPreferences> _getPrefs() async =>
      _prefs ??= await SharedPreferences.getInstance();

  Future<ReadingPosition> loadPosition() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_positionKey);
    if (raw == null || raw.isEmpty) {
      return ReadingPosition.defaultPosition;
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return ReadingPosition.fromJson(decoded);
    } catch (_) {
      return ReadingPosition.defaultPosition;
    }
  }

  Future<void> savePosition(ReadingPosition pos) async {
    final prefs = await _getPrefs();
    await prefs.setString(_positionKey, jsonEncode(pos.toJson()));
  }

  Future<double> loadFontSize() async {
    final prefs = await _getPrefs();
    return prefs.getDouble(_fontSizeKey) ?? defaultFontSize;
  }

  Future<void> saveFontSize(double size) async {
    final prefs = await _getPrefs();
    await prefs.setDouble(_fontSizeKey, size);
  }

  Future<ThemeMode> loadThemeMode() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_themeModeKey);
    if (raw == null) return ThemeMode.system;
    return ThemeMode.values.firstWhere(
      (mode) => mode.name == raw,
      orElse: () => ThemeMode.system,
    );
  }

  Future<void> saveThemeMode(ThemeMode mode) async {
    final prefs = await _getPrefs();
    await prefs.setString(_themeModeKey, mode.name);
  }
}
