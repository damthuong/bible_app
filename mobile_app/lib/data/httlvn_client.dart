import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mobile_app/data/httlvn_parser.dart';
import 'package:mobile_app/models/bible_models.dart';

/// HTTP client for fetching Bible versions, books, and chapters from `kinhthanh.httlvn.org`.
class HttlvnClient {
  HttlvnClient({
    http.Client? client,
    Duration timeout = const Duration(seconds: 15),
  })  : _client = client ?? http.Client(),
        _timeout = timeout;

  static const String baseUrl = 'https://kinhthanh.httlvn.org';

  final http.Client _client;
  final Duration _timeout;

  Future<String> _getHtml(Uri uri) async {
    final resp = await _client.get(uri).timeout(_timeout);
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode} fetching $uri');
    }
    return utf8.decode(resp.bodyBytes);
  }

  /// Fetches available Bible translations from the home page.
  Future<List<BibleVersion>> fetchVersions() async {
    final html = await _getHtml(Uri.parse('$baseUrl/'));
    return HttlvnParser.parseVersions(html);
  }

  /// Fetches the book list for [versionCode].
  Future<List<BibleBook>> fetchBooks({String versionCode = 'VI1934'}) async {
    final encoded = Uri.encodeQueryComponent(versionCode);
    final html = await _getHtml(Uri.parse('$baseUrl/?v=$encoded'));
    return HttlvnParser.parseBooks(html, versionCode: versionCode);
  }

  /// Fetches and parses a single chapter.
  Future<ChapterData> fetchChapter({
    required String versionCode,
    required String bookSlug,
    required int chapter,
    String? bookName,
  }) async {
    final encodedVersion = Uri.encodeQueryComponent(versionCode);
    final uri = Uri.parse(
      '$baseUrl/doc-kinh-thanh/$bookSlug/$chapter?v=$encodedVersion',
    );
    final html = await _getHtml(uri);
    return HttlvnParser.parseChapter(
      html,
      versionCode: versionCode,
      bookSlug: bookSlug,
      chapter: chapter,
      bookName: bookName,
    );
  }
}
