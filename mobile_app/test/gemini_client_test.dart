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
    test(
        'getOrCreateDeviceId generates and persists a 32-char hex ID in secure storage',
        () async {
      final storage = _FakeSecureStorage();
      final service = ApiKeyService(storage: storage);

      final first = await service.getOrCreateDeviceId();
      expect(first, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(await storage.read(key: 'ai_device_id'), first);

      final second = await service.getOrCreateDeviceId();
      expect(second, first);
    });

    test('getOrCreateDeviceId returns pre-existing stored ID', () async {
      final storage = _FakeSecureStorage();
      await storage.write(key: 'ai_device_id', value: '  existing-device-id  ');
      final service = ApiKeyService(storage: storage);

      expect(await service.getOrCreateDeviceId(), 'existing-device-id');
    });
  });

  group('GeminiClient.embedQuery', () {
    test('posts to /v1/embed with X-App-Token and X-Device-Id headers',
        () async {
      late Uri capturedUri;
      late Map<String, String> capturedHeaders;
      late Map<String, dynamic> capturedBody;

      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        capturedHeaders = request.headers;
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

      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com/',
        proxyToken: 'app-secret-token',
        deviceIdProvider: () async => 'device-abc-123',
      );
      final vector = await client.embedQuery('tình yêu thương');

      expect(capturedUri.toString(), 'https://proxy.example.com/v1/embed');
      expect(capturedHeaders['Content-Type'], startsWith('application/json'));
      expect(capturedHeaders['X-App-Token'], 'app-secret-token');
      expect(capturedHeaders['X-Device-Id'], 'device-abc-123');
      expect(capturedBody, {'query': 'tình yêu thương'});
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

      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'token',
      );
      expect(
        () => client.embedQuery('query'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.parseError),
        ),
      );
    });
  });

  group('GeminiClient.answerWithContext', () {
    test('posts to /v1/answer with proxy headers and parses AiAnswer',
        () async {
      late Uri capturedUri;
      late Map<String, String> capturedHeaders;
      late Map<String, dynamic> capturedBody;

      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        capturedHeaders = request.headers;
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

      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'app-secret-token',
        deviceIdProvider: () async => 'device-xyz',
      );
      final result = await client.answerWithContext(
        'Tình yêu của Đức Chúa Trời là gì?',
        '[gi 3:16] Vì Đức Chúa Trời yêu thương thế gian...',
      );

      expect(capturedUri.toString(), 'https://proxy.example.com/v1/answer');
      expect(capturedHeaders['X-App-Token'], 'app-secret-token');
      expect(capturedHeaders['X-Device-Id'], 'device-xyz');
      expect(capturedBody, {
        'query': 'Tình yêu của Đức Chúa Trời là gì?',
        'contextBlock': '[gi 3:16] Vì Đức Chúa Trời yêu thương thế gian...',
      });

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
    test('missing proxyBaseUrl throws GeminiErrorCode.misconfigured', () async {
      var httpCalled = false;
      final mockClient = MockClient((_) async {
        httpCalled = true;
        return http.Response('{}', 200);
      });
      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: '   ',
        proxyToken: 'token',
      );

      await expectLater(
        () => client.embedQuery('test'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.misconfigured)
              .having((e) => e.message, 'message', contains('AI_PROXY_URL')),
        ),
      );
      expect(httpCalled, isFalse);
    });

    for (final status in [401, 403]) {
      test('HTTP $status throws GeminiErrorCode.misconfigured', () async {
        final mockClient =
            MockClient((_) async => http.Response('{"error":"unauthorized"}', status));
        final client = GeminiClient(
          client: mockClient,
          proxyBaseUrl: 'https://proxy.example.com',
          proxyToken: 'bad-token',
        );

        expect(
          () => client.embedQuery('test'),
          throwsA(
            isA<GeminiException>()
                .having((e) => e.code, 'code', GeminiErrorCode.misconfigured)
                .having((e) => e.message, 'message', isNotEmpty),
          ),
        );
      });
    }

    test('HTTP 429 parses server message into GeminiErrorCode.quotaExceeded',
        () async {
      final mockClient = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'error': 'rate_limit_exceeded',
              'message': 'Bạn đã dùng hết 30 lượt hỏi hôm nay.',
            }),
          ),
          429,
        ),
      );
      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'token',
      );

      expect(
        () => client.answerWithContext('q', 'ctx'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.quotaExceeded)
              .having(
                (e) => e.message,
                'message',
                'Bạn đã dùng hết 30 lượt hỏi hôm nay.',
              ),
        ),
      );
    });

    test('HTTP 429 without message uses fallback Vietnamese quota message',
        () async {
      final mockClient =
          MockClient((_) async => http.Response('{"error":"rate_limit_exceeded"}', 429));
      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'token',
      );

      expect(
        () => client.answerWithContext('q', 'ctx'),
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
      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'token',
      );

      expect(
        () => client.embedQuery('q'),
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
      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'token',
      );

      expect(
        () => client.embedQuery('q'),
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
      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'token',
      );

      expect(
        () => client.embedQuery('q'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.networkError),
        ),
      );
    });

    test('malformed JSON throws GeminiErrorCode.parseError', () async {
      final mockClient =
          MockClient((_) async => http.Response('{not-valid-json', 200));
      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'token',
      );

      expect(
        () => client.answerWithContext('q', 'ctx'),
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
      final client = GeminiClient(
        client: mockClient,
        proxyBaseUrl: 'https://proxy.example.com',
        proxyToken: 'token',
      );

      expect(
        () => client.answerWithContext('q', 'ctx'),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.code, 'code', GeminiErrorCode.parseError),
        ),
      );
    });
  });
}
