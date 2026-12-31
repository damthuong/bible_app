import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mobile_app/models/bible_models.dart';

/// Categorized error codes for Gemini REST API calls.
enum GeminiErrorCode {
  invalidKey,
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

/// Minimal REST client for Gemini embeddings and grounded answer generation.
class GeminiClient {
  GeminiClient({
    http.Client? client,
    Duration timeout = const Duration(seconds: 25),
  })  : _client = client ?? http.Client(),
        _timeout = timeout;

  static const String embeddingModel = 'gemini-embedding-001';
  static const String answerModel = 'gemini-3.1-flash-lite';
  static const int embeddingDim = 768;

  static const String _baseUrl =
      'https://generativelanguage.googleapis.com/v1beta/models';

  final http.Client _client;
  final Duration _timeout;

  /// Embeds [query] into a 768-dimensional vector using `gemini-embedding-001`.
  Future<List<double>> embedQuery(String query, String apiKey) async {
    final json = await _postJson(
      _endpointUri(embeddingModel, 'embedContent', apiKey),
      {
        'model': 'models/$embeddingModel',
        'content': {
          'parts': [
            {'text': query},
          ],
        },
        'taskType': 'RETRIEVAL_QUERY',
        'outputDimensionality': embeddingDim,
      },
    );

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
        'Không thể đọc dữ liệu embedding từ Gemini. Vui lòng thử lại.',
      );
    }
  }

  /// Generates a grounded Vietnamese [AiAnswer] from [query] and [contextBlock].
  Future<AiAnswer> answerWithContext(
    String query,
    String contextBlock,
    String apiKey,
  ) async {
    final prompt = '''
Bạn là trợ lý tra cứu Kinh Thánh tiếng Việt. Chỉ trả lời dựa trên ngữ cảnh được cung cấp dưới đây; nếu ngữ cảnh không đủ thông tin, hãy nói rõ.
Trả về JSON hợp lệ theo đúng cấu trúc:
{"answer": "câu trả lời ngắn gọn, chính xác bằng tiếng Việt", "references": [{"book_slug": "mã sách", "chapter": 1, "verse_start": 1, "verse_end": 1, "reason": "lý do trích dẫn"}]}

Ngữ cảnh Kinh Thánh:
$contextBlock

Câu hỏi: $query
''';

    final json = await _postJson(
      _endpointUri(answerModel, 'generateContent', apiKey),
      {
        'contents': [
          {
            'parts': [
              {'text': prompt},
            ],
          },
        ],
        'generationConfig': {
          'responseMimeType': 'application/json',
          'temperature': 0.2,
        },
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
        'Phản hồi từ Gemini không đúng định dạng mong đợi. Vui lòng thử lại.',
      );
    }
  }

  /// Performs a lightweight embedding request to verify that [apiKey] works.
  Future<bool> verifyApiKey(String apiKey) async {
    await embedQuery('test', apiKey);
    return true;
  }

  Uri _endpointUri(String model, String method, String apiKey) {
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isEmpty) {
      throw const GeminiException(
        GeminiErrorCode.invalidKey,
        'Vui lòng nhập Gemini API key trước khi sử dụng.',
      );
    }
    return Uri.parse(
      '$_baseUrl/$model:$method?key=${Uri.encodeQueryComponent(trimmedKey)}',
    );
  }

  Future<Map<String, dynamic>> _postJson(
    Uri uri,
    Map<String, dynamic> body,
  ) async {
    final http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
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
        'Kết nối tới Gemini bị quá thời gian. Vui lòng thử lại.',
      );
    } on http.ClientException {
      throw const GeminiException(
        GeminiErrorCode.networkError,
        'Không thể kết nối tới máy chủ Gemini. Vui lòng kiểm tra mạng.',
      );
    }

    if (response.statusCode == 400 ||
        response.statusCode == 401 ||
        response.statusCode == 403) {
      throw const GeminiException(
        GeminiErrorCode.invalidKey,
        'API key không hợp lệ hoặc chưa có quyền truy cập Gemini API. Vui lòng kiểm tra lại.',
      );
    }
    if (response.statusCode == 429) {
      throw const GeminiException(
        GeminiErrorCode.quotaExceeded,
        'API key đã vượt quá hạn mức sử dụng (quota). Vui lòng thử lại sau.',
      );
    }
    if (response.statusCode >= 500) {
      throw const GeminiException(
        GeminiErrorCode.serverError,
        'Máy chủ Gemini đang gặp sự cố. Vui lòng thử lại sau.',
      );
    }
    if (response.statusCode != 200) {
      throw GeminiException(
        GeminiErrorCode.serverError,
        'Yêu cầu Gemini thất bại (mã ${response.statusCode}). Vui lòng thử lại.',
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
        'Không thể phân tích dữ liệu JSON từ Gemini. Vui lòng thử lại.',
      );
    }
  }
}
