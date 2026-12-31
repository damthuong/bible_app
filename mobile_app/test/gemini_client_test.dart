import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/api_key_service.dart';
import 'package:mobile_app/services/gemini_client.dart';

class _FakeSecureStorage extends FlutterSecureStorage {
  final Map<String, String> _store = {};

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _store.remove(key);
    } else {
      _store[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    return _store[key];
  }

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _store.remove(key);
  }
}

void main() {
  group('ApiKeyService', () {
    test('exposes AI Studio API key URI', () {
      expect(
        ApiKeyService.aiStudioKeyUri.toString(),
        'https://aistudio.google.com/apikey',
      );
    });

    test('saves (trimmed), reads, checks, and deletes API key', () async {
      final service = ApiKeyService(storage: _FakeSecureStorage());

      expect(await service.hasKey(), isFalse);
      expect(await service.readKey(), isNull);

      await service.saveKey('  AIza-test-key  ');
      expect(await service.hasKey(), isTrue);
      expect(await service.readKey(), 'AIza-test-key');

      await service.deleteKey();
      expect(await service.hasKey(), isFalse);
      expect(await service.readKey(), isNull);
    });
  });

  group('GeminiClient.embedQuery', () {
    test('posts to gemini-embedding-001 with 768 dims and RETRIEVAL_QUERY',
        () async {
      late Uri capturedUri;
      late Map<String, dynamic> capturedBody;

      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'embedding': {
              'values': List<double>.generate(768, (i) => i * 0.001),
            },
          }),
          200,
        );
      });

      final client = GeminiClient(client: mockClient);
      final vector = await client.embedQuery('tình yêu thương', 'my-api-key');

      expect(
        capturedUri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key=my-api-key',
      );
      expect(capturedBody['outputDimensionality'], 768);
      expect(capturedBody['taskType'], 'RETRIEVAL_QUERY');
      expect(vector.length, 768);
      expect(vector[1], closeTo(0.001, 1e-9));
    });

    test('throws parseError when embedding length is not 768', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'embedding': {
              'values': [0.1, 0.2, 0.3],
            },
          }),
          200,
        );
      });

      final client = GeminiClient(client: mockClient);
      expect(
        () => client.embedQuery('query', 'key'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.parseError),
        ),
      );
    });
  });

  group('GeminiClient.answerWithContext', () {
    test('posts to gemini-3.1-flash-lite with JSON mime type and parses AiAnswer',
        () async {
      late Uri capturedUri;
      late Map<String, dynamic> capturedBody;

      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        final innerJson = jsonEncode({
          'answer': 'Đức Chúa Trời yêu thương thế gian.',
          'references': [
            {
              'book_slug': 'gi',
              'chapter': 3,
              'verse_start': 16,
              'verse_end': 16,
              'reason': 'Khẳng định tình yêu của Đức Chúa Trời.',
            },
          ],
        });
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': innerJson},
                    ],
                  },
                },
              ],
            }),
          ),
          200,
        );
      });

      final client = GeminiClient(client: mockClient);
      final result = await client.answerWithContext(
        'Tình yêu của Đức Chúa Trời là gì?',
        '[gi 3:16] Vì Đức Chúa Trời yêu thương thế gian...',
        'my-api-key',
      );

      expect(
        capturedUri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.1-flash-lite:generateContent?key=my-api-key',
      );
      final genConfig =
          capturedBody['generationConfig'] as Map<String, dynamic>;
      expect(genConfig['responseMimeType'], 'application/json');
      expect(genConfig['temperature'], 0.2);

      expect(result, isA<AiAnswer>());
      expect(result.query, 'Tình yêu của Đức Chúa Trời là gì?');
      expect(result.answer, 'Đức Chúa Trời yêu thương thế gian.');
      expect(result.citations, hasLength(1));
      expect(
        result.citations.first,
        const AiCitation(
          bookSlug: 'gi',
          chapter: 3,
          verseStart: 16,
          verseEnd: 16,
          reason: 'Khẳng định tình yêu của Đức Chúa Trời.',
        ),
      );
    });
  });

  group('GeminiClient error handling', () {
    for (final status in [400, 401, 403]) {
      test('HTTP $status throws GeminiErrorCode.invalidKey', () async {
        final mockClient =
            MockClient((_) async => http.Response('{"error":{}}', status));
        final client = GeminiClient(client: mockClient);

        expect(
          () => client.embedQuery('test', 'bad-key'),
          throwsA(
            isA<GeminiException>()
                .having((e) => e.code, 'code', GeminiErrorCode.invalidKey)
                .having((e) => e.message, 'message', isNotEmpty),
          ),
        );
      });
    }

    test('HTTP 429 throws GeminiErrorCode.quotaExceeded', () async {
      final mockClient =
          MockClient((_) async => http.Response('{"error":{}}', 429));
      final client = GeminiClient(client: mockClient);

      expect(
        () => client.answerWithContext('q', 'ctx', 'key'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.quotaExceeded)
              .having((e) => e.message, 'message', isNotEmpty),
        ),
      );
    });

    test('HTTP 500 throws GeminiErrorCode.serverError', () async {
      final mockClient =
          MockClient((_) async => http.Response('Internal Error', 500));
      final client = GeminiClient(client: mockClient);

      expect(
        () => client.embedQuery('q', 'key'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.serverError),
        ),
      );
    });

    test('SocketException throws GeminiErrorCode.networkError', () async {
      final mockClient = MockClient((_) async {
        throw const SocketException('No internet');
      });
      final client = GeminiClient(client: mockClient);

      expect(
        () => client.embedQuery('q', 'key'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.networkError),
        ),
      );
    });

    test('TimeoutException throws GeminiErrorCode.networkError', () async {
      final mockClient = MockClient((_) async {
        throw TimeoutException('Timed out');
      });
      final client = GeminiClient(client: mockClient);

      expect(
        () => client.embedQuery('q', 'key'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.networkError),
        ),
      );
    });

    test('malformed JSON throws GeminiErrorCode.parseError', () async {
      final mockClient =
          MockClient((_) async => http.Response('{not-valid-json', 200));
      final client = GeminiClient(client: mockClient);

      expect(
        () => client.answerWithContext('q', 'ctx', 'key'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.parseError),
        ),
      );
    });

    test('malformed inner JSON in answerWithContext throws parseError',
        () async {
      final mockClient = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'not json at all'},
                  ],
                },
              },
            ],
          }),
          200,
        );
      });
      final client = GeminiClient(client: mockClient);

      expect(
        () => client.answerWithContext('q', 'ctx', 'key'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.parseError),
        ),
      );
    });
  });

  group('GeminiClient.verifyApiKey', () {
    test('returns true when embedQuery succeeds', () async {
      final mockClient = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'embedding': {
              'values': List<double>.filled(768, 0.0),
            },
          }),
          200,
        );
      });
      final client = GeminiClient(client: mockClient);

      expect(await client.verifyApiKey('valid-key'), isTrue);
    });

    test('throws GeminiException when key is invalid', () async {
      final mockClient =
          MockClient((_) async => http.Response('{"error":{}}', 401));
      final client = GeminiClient(client: mockClient);

      expect(
        () => client.verifyApiKey('invalid-key'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.invalidKey),
        ),
      );
    });
  });
}
