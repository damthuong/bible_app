import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mobile_app/models/bible_models.dart';

/// Categorized error codes for AI proxy API calls.
enum GeminiErrorCode {
  misconfigured,
  quotaExceeded,
  networkError,
  parseError,
  serverError,
}

/// Exception thrown by [GeminiClient] with a polite Vietnamese message.
class GeminiException implements Exception {
  const GeminiException(this.code, this.message);

  final GeminiErrorCode code;
  final String message;

  @override
  String toString() => 'GeminiException($code): $message';
}

/// Minimal REST client for AI embeddings and grounded answer generation via
/// the configured Cloudflare Worker proxy.
class GeminiClient {
  GeminiClient({
    http.Client? client,
    Duration timeout = const Duration(seconds: 25),
    String proxyBaseUrl = defaultProxyUrl,
    String proxyToken = defaultProxyToken,
    Future<String> Function()? deviceIdProvider,
  })  : _client = client ?? http.Client(),
        _timeout = timeout,
        _proxyBaseUrl = _normalizeBaseUrl(proxyBaseUrl),
        _proxyToken = proxyToken.trim(),
        _deviceIdProvider = deviceIdProvider;

  static const String defaultProxyUrl = String.fromEnvironment('AI_PROXY_URL');
  static const String defaultProxyToken =
      String.fromEnvironment('AI_PROXY_TOKEN');
  static const int embeddingDim = 768;

  final http.Client _client;
  final Duration _timeout;
  final String _proxyBaseUrl;
  final String _proxyToken;
  final Future<String> Function()? _deviceIdProvider;

  static String _normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  /// Embeds [query] into a 768-dimensional vector via `POST /v1/embed`.
  Future<List<double>> embedQuery(String query) async {
    final json = await _postJson('/v1/embed', {'query': query});

    try {
      final embedding = json['embedding'] as Map<String, dynamic>;
      final rawValues = embedding['values'] as List<dynamic>;
      if (rawValues.length != embeddingDim) {
        throw GeminiException(
          GeminiErrorCode.parseError,
          'Kích thước vector trả về không hợp lệ (${rawValues.length}/$embeddingDim).',
        );
      }
      return rawValues
          .map((e) => (e as num).toDouble())
          .toList(growable: false);
    } on GeminiException {
      rethrow;
    } catch (_) {
      throw const GeminiException(
        GeminiErrorCode.parseError,
        'Không thể đọc dữ liệu embedding từ máy chủ AI. Vui lòng thử lại.',
      );
    }
  }

  /// Generates a grounded Vietnamese [AiAnswer] from [query] and [contextBlock]
  /// via `POST /v1/answer`.
  Future<AiAnswer> answerWithContext(
    String query,
    String contextBlock,
  ) async {
    final json = await _postJson(
      '/v1/answer',
      {
        'query': query,
        'contextBlock': contextBlock,
      },
    );

    try {
      final candidates = json['candidates'] as List<dynamic>;
      final first = candidates.first as Map<String, dynamic>;
      final content = first['content'] as Map<String, dynamic>;
      final parts = content['parts'] as List<dynamic>;
      final text = (parts.first as Map<String, dynamic>)['text'] as String;

      final decoded = jsonDecode(text) as Map<String, dynamic>;
      final answer = decoded['answer'] as String;
      final rawRefs = (decoded['references'] as List<dynamic>?) ?? const [];

      final citations = rawRefs.map((item) {
        final ref = item as Map<String, dynamic>;
        final verseStart = (ref['verse_start'] as num).toInt();
        final verseEnd =
            (ref['verse_end'] as num?)?.toInt() ?? verseStart;
        return AiCitation(
          bookSlug: ref['book_slug'] as String,
          chapter: (ref['chapter'] as num).toInt(),
          verseStart: verseStart,
          verseEnd: verseEnd,
          reason: (ref['reason'] as String?) ?? '',
        );
      }).toList(growable: false);

      return AiAnswer(
        query: query,
        answer: answer,
        citations: citations,
        relatedEntities: const [],
        createdAt: DateTime.now(),
      );
    } catch (_) {
      throw const GeminiException(
        GeminiErrorCode.parseError,
        'Phản hồi từ máy chủ AI không đúng định dạng mong đợi. Vui lòng thử lại.',
      );
    }
  }

  Uri _endpointUri(String path) {
    if (_proxyBaseUrl.isEmpty) {
      throw const GeminiException(
        GeminiErrorCode.misconfigured,
        'Chưa cấu hình địa chỉ máy chủ AI (AI_PROXY_URL). Vui lòng kiểm tra cấu hình bản dựng.',
      );
    }
    final uri = Uri.tryParse('$_proxyBaseUrl$path');
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const GeminiException(
        GeminiErrorCode.misconfigured,
        'Địa chỉ máy chủ AI (AI_PROXY_URL) không hợp lệ.',
      );
    }
    return uri;
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    final uri = _endpointUri(path);
    final deviceIdProvider = _deviceIdProvider;
    final rawDeviceId =
        deviceIdProvider != null ? (await deviceIdProvider()).trim() : '';
    final deviceId = rawDeviceId.isNotEmpty ? rawDeviceId : 'anonymous';

    final http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'X-App-Token': _proxyToken,
              'X-Device-Id': deviceId,
            },
            body: jsonEncode(body),
          )
          .timeout(_timeout);
    } on SocketException {
      throw const GeminiException(
        GeminiErrorCode.networkError,
        'Không có kết nối mạng. Vui lòng kiểm tra Internet và thử lại.',
      );
    } on TimeoutException {
      throw const GeminiException(
        GeminiErrorCode.networkError,
        'Kết nối tới máy chủ AI bị quá thời gian. Vui lòng thử lại.',
      );
    } on http.ClientException {
      throw const GeminiException(
        GeminiErrorCode.networkError,
        'Không thể kết nối tới máy chủ AI. Vui lòng kiểm tra mạng.',
      );
    }

    if (response.statusCode == 429) {
      final serverMessage = _extractErrorMessage(response.bodyBytes);
      throw GeminiException(
        GeminiErrorCode.quotaExceeded,
        serverMessage ??
            'Bạn đã vượt quá giới hạn lượt hỏi AI. Vui lòng thử lại sau.',
      );
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const GeminiException(
        GeminiErrorCode.misconfigured,
        'Ứng dụng chưa được xác thực với máy chủ AI. Vui lòng cập nhật hoặc kiểm tra cấu hình.',
      );
    }
    if (response.statusCode >= 500) {
      throw const GeminiException(
        GeminiErrorCode.serverError,
        'Máy chủ AI đang gặp sự cố. Vui lòng thử lại sau.',
      );
    }
    if (response.statusCode != 200) {
      throw GeminiException(
        GeminiErrorCode.serverError,
        'Yêu cầu AI thất bại (mã ${response.statusCode}). Vui lòng thử lại.',
      );
    }

    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Expected JSON object');
      }
      return decoded;
    } catch (_) {
      throw const GeminiException(
        GeminiErrorCode.parseError,
        'Không thể phân tích dữ liệu JSON từ máy chủ AI. Vui lòng thử lại.',
      );
    }
  }

  String? _extractErrorMessage(List<int> bodyBytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bodyBytes));
      if (decoded is Map<String, dynamic>) {
        final message = decoded['message'];
        if (message is String && message.trim().isNotEmpty) {
          return message.trim();
        }
      }
    } catch (_) {
      // Ignore malformed error body and fall back to default message.
    }
    return null;
  }
}
