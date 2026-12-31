import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/main.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/api_key_service.dart';
import 'package:mobile_app/services/gemini_client.dart';
import 'package:mobile_app/services/graphrag_engine.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';
import 'package:mobile_app/services/offline_download_manager.dart';
import 'package:mobile_app/services/reading_state_service.dart';
import 'package:mobile_app/ui/ai/ai_search_screen.dart';
import 'package:mobile_app/ui/home_shell.dart';
import 'package:mobile_app/ui/reader/reader_screen.dart';
import 'package:mobile_app/ui/settings/offline_settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeApiKeyService extends ApiKeyService {
  _FakeApiKeyService({String? initialKey}) : _key = initialKey;

  String? _key;
  int openAiStudioCalls = 0;

  @override
  Future<void> saveKey(String apiKey) async {
    _key = apiKey.trim();
  }

  @override
  Future<String?> readKey() async {
    final k = _key?.trim();
    return (k == null || k.isEmpty) ? null : k;
  }

  @override
  Future<void> deleteKey() async {
    _key = null;
  }

  @override
  Future<bool> hasKey() async => (await readKey()) != null;

  @override
  Future<bool> openAiStudioKeyPage() async {
    openAiStudioCalls++;
    return true;
  }
}

class _FakeGeminiClient extends GeminiClient {
  _FakeGeminiClient({this.errorToThrow, this.fallbackCitations = const []});

  final GeminiException? errorToThrow;
  final List<AiCitation> fallbackCitations;
  String? lastVerifiedKey;

  @override
  Future<bool> verifyApiKey(String apiKey) async {
    lastVerifiedKey = apiKey;
    if (errorToThrow != null) throw errorToThrow!;
    return true;
  }

  @override
  Future<List<double>> embedQuery(String query, String apiKey) async {
    if (errorToThrow != null) throw errorToThrow!;
    return List<double>.filled(GeminiClient.embeddingDim, 0.1);
  }

  @override
  Future<AiAnswer> answerWithContext(
    String query,
    String contextBlock,
    String apiKey,
  ) async {
    if (errorToThrow != null) throw errorToThrow!;
    return AiAnswer(
      query: query,
      answer: 'Câu trả lời dự phòng cho: $query',
      citations: fallbackCitations,
      relatedEntities: const [],
      createdAt: DateTime.utc(2026, 12, 31),
    );
  }
}

class _FakeKnowledgePackService extends KnowledgePackService {
  _FakeKnowledgePackService({
    KnowledgePackStatus? status,
    Map<String, ChapterData>? chapters,
  })  : _status = status ??
            const KnowledgePackStatus(
              isInstalled: false,
              dbPath: '/tmp/bible_knowledge.db',
            ),
        _chapters = chapters ?? {};

  KnowledgePackStatus _status;
  final Map<String, ChapterData> _chapters;
  String? lastImportedPath;
  Uri? lastManifestUri;
  int deleteCalls = 0;

  @override
  Future<KnowledgePackStatus> getStatus() async => _status;

  @override
  Future<KnowledgePackStatus> importLocalFile(
    String sourcePath, {
    String? expectedSha256,
  }) async {
    lastImportedPath = sourcePath;
    _status = const KnowledgePackStatus(
      isInstalled: true,
      dbPath: '/tmp/bible_knowledge.db',
      bibleVersion: 'VI1934',
      verseCount: 31102,
      entityCount: 520,
      sizeBytes: 12 * 1024 * 1024,
    );
    return _status;
  }

  @override
  Future<KnowledgePackStatus> downloadFromManifest(
    Uri manifestUri, {
    void Function(double progress)? onProgress,
  }) async {
    lastManifestUri = manifestUri;
    onProgress?.call(1.0);
    _status = const KnowledgePackStatus(
      isInstalled: true,
      dbPath: '/tmp/bible_knowledge.db',
      bibleVersion: 'VI1934',
      verseCount: 31102,
      entityCount: 520,
      sizeBytes: 12 * 1024 * 1024,
    );
    return _status;
  }

  @override
  Future<void> deletePack() async {
    deleteCalls++;
    _status = const KnowledgePackStatus(
      isInstalled: false,
      dbPath: '/tmp/bible_knowledge.db',
    );
  }

  @override
  Future<ChapterData?> getCanonicalChapter(String bookSlug, int chapter) async {
    return _chapters['$bookSlug:$chapter'];
  }
}

class _FakeGraphRagEngine extends GraphRagEngine {
  _FakeGraphRagEngine({this.answerToReturn});

  final AiAnswer? answerToReturn;

  @override
  Future<AiAnswer> searchAndAnswer({
    required String dbPath,
    required String query,
    required String apiKey,
    required EmbedQueryFn embedQuery,
    required AnswerWithContextFn answerWithContext,
  }) async {
    return answerToReturn!;
  }
}

class _FakeHttlvnClient extends HttlvnClient {
  _FakeHttlvnClient({this.failFetchBooks = false, this.failFetchVersions = false});

  final bool failFetchBooks;
  final bool failFetchVersions;

  @override
  Future<List<BibleVersion>> fetchVersions() async {
    if (failFetchVersions) throw Exception('Offline');
    return const [
      BibleVersion(code: 'VI1934', name: 'Truyền Thống 1934'),
      BibleVersion(code: 'RVV11', name: 'Truyền Thống Hiệu Đính 2010'),
      BibleVersion(code: 'BD2011', name: 'Bản Dịch 2011'),
    ];
  }

  @override
  Future<List<BibleBook>> fetchBooks({String versionCode = 'VI1934'}) async {
    if (failFetchBooks) throw Exception('Network unreachable');
    return const [
      BibleBook(
        id: 1,
        slug: 'sa',
        name: 'Sáng-thế Ký',
        testament: 'OT',
        chapterCount: 50,
      ),
      BibleBook(
        id: 43,
        slug: 'gi',
        name: 'Giăng',
        testament: 'NT',
        chapterCount: 21,
      ),
    ];
  }

  @override
  Future<ChapterData> fetchChapter({
    required String versionCode,
    required String bookSlug,
    required int chapter,
    String? bookName,
  }) async {
    return ChapterData(
      versionCode: versionCode,
      bookSlug: bookSlug,
      chapter: chapter,
      bookName: bookName ?? bookSlug,
      verses: const [
        BibleVerse(verse: 1, text: 'Câu 1'),
        BibleVerse(verse: 16, text: 'Vì Đức Chúa Trời yêu thương thế gian...'),
      ],
    );
  }
}

class _SpyReaderController extends ReaderController {
  _SpyReaderController({
    required super.readerDb,
    required super.readingStateService,
    super.client,
    super.knowledgePackService,
  });

  final List<ReadingPosition> jumpCalls = [];

  @override
  Future<void> jumpTo(
    ReadingPosition pos, {
    bool highlightVerse = true,
  }) async {
    jumpCalls.add(pos);
    await super.jumpTo(pos, highlightVerse: highlightVerse);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late ReaderDb readerDb;
  late ReadingStateService readingStateService;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    readingStateService = ReadingStateService();
    readerDb = await ReaderDb.open(
      dbPath: inMemoryDatabasePath,
      factory: databaseFactoryFfiNoIsolate,
    );
  });

  tearDown(() async {
    await readerDb.close();
  });

  testWidgets(
    'AiSearchScreen shows 3-step Vietnamese guide and AI Studio button when no API key is saved',
    (tester) async {
      final apiKeyService = _FakeApiKeyService();
      final geminiClient = _FakeGeminiClient();
      final knowledgePackService = _FakeKnowledgePackService();
      final graphRagEngine = _FakeGraphRagEngine();

      await tester.pumpWidget(
        MaterialApp(
          home: AiSearchScreen(
            apiKeyService: apiKeyService,
            geminiClient: geminiClient,
            knowledgePackService: knowledgePackService,
            graphRagEngine: graphRagEngine,
            readerDb: readerDb,
            onJumpToCitation: (_) {},
            onOpenOfflineSettings: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Bước 1'), findsOneWidget);
      expect(find.textContaining('Bước 2'), findsOneWidget);
      expect(find.textContaining('Bước 3'), findsOneWidget);
      expect(find.text('Lấy Gemini API Key miễn phí'), findsOneWidget);

      await tester.tap(find.text('Lấy Gemini API Key miễn phí'));
      await tester.pump();
      expect(apiKeyService.openAiStudioCalls, 1);

      await tester.enterText(
        find.byKey(const Key('ai_api_key_field')),
        'AIzaTestKey123',
      );
      await tester.tap(find.text('Lưu & Kiểm tra'));
      await tester.pumpAndSettle();

      expect(geminiClient.lastVerifiedKey, 'AIzaTestKey123');
      expect(await apiKeyService.readKey(), 'AIzaTestKey123');
      expect(find.text('Lấy Gemini API Key miễn phí'), findsNothing);
    },
  );

  testWidgets(
    'Submitting query renders AI answer + grounded citations; tapping citation jumps HomeShell to Tab 0 and calls ReaderController.jumpTo',
    (tester) async {
      await readerDb.saveBooks('VI1934', const [
        BibleBook(
          id: 1,
          slug: 'sa',
          name: 'Sáng-thế Ký',
          testament: 'OT',
          chapterCount: 50,
        ),
        BibleBook(
          id: 43,
          slug: 'gi',
          name: 'Giăng',
          testament: 'NT',
          chapterCount: 21,
        ),
      ]);
      await readerDb.saveChapter(
        const ChapterData(
          versionCode: 'VI1934',
          bookSlug: 'sa',
          chapter: 1,
          bookName: 'Sáng-thế Ký',
          verses: [
            BibleVerse(verse: 1, text: 'Ban đầu Đức Chúa Trời dựng nên trời đất.'),
          ],
        ),
      );
      await readerDb.saveChapter(
        const ChapterData(
          versionCode: 'VI1934',
          bookSlug: 'gi',
          chapter: 3,
          bookName: 'Giăng',
          verses: [
            BibleVerse(
              verse: 16,
              text:
                  'Vì Đức Chúa Trời yêu thương thế gian, đến nỗi đã ban Con một của Ngài.',
            ),
          ],
        ),
      );

      final httlvnClient = _FakeHttlvnClient();
      final knowledgePackService = _FakeKnowledgePackService(
        status: const KnowledgePackStatus(
          isInstalled: true,
          dbPath: '/tmp/bible_knowledge.db',
          bibleVersion: 'VI1934',
          verseCount: 31102,
          entityCount: 500,
          sizeBytes: 1024 * 1024,
        ),
      );
      final readerController = _SpyReaderController(
        readerDb: readerDb,
        readingStateService: readingStateService,
        client: httlvnClient,
        knowledgePackService: knowledgePackService,
      );
      final offlineManager = OfflineDownloadManager(
        client: httlvnClient,
        readerDb: readerDb,
        delay: Duration.zero,
      );
      addTearDown(offlineManager.dispose);

      final apiKeyService = _FakeApiKeyService(initialKey: 'AIzaValidKey');
      final geminiClient = _FakeGeminiClient();
      final graphRagEngine = _FakeGraphRagEngine(
        answerToReturn: AiAnswer(
          query: 'Tình yêu thương của Đức Chúa Trời',
          answer: 'Đức Chúa Trời yêu thương nhân loại và ban Con Một.',
          citations: const [
            AiCitation(
              bookSlug: 'gi',
              chapter: 3,
              verseStart: 16,
              verseEnd: 16,
              bookName: 'Giăng',
              verseText:
                  'Vì Đức Chúa Trời yêu thương thế gian, đến nỗi đã ban Con một của Ngài.',
              reason: 'Nêu rõ tình yêu thương của Đức Chúa Trời.',
            ),
          ],
          relatedEntities: const [
            RelatedEntity(
              name: 'Đức Chúa Trời',
              type: 'Person',
              description: 'Đấng Tạo Hóa',
            ),
          ],
          createdAt: DateTime.utc(2026, 12, 31),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: HomeShell(
            readerController: readerController,
            readingStateService: readingStateService,
            readerDb: readerDb,
            httlvnClient: httlvnClient,
            offlineDownloadManager: offlineManager,
            apiKeyService: apiKeyService,
            geminiClient: geminiClient,
            knowledgePackService: knowledgePackService,
            graphRagEngine: graphRagEngine,
            fontSize: 18.0,
            themeMode: ThemeMode.light,
            onToggleTheme: () {},
            onFontSizeChanged: (_) {},
            onThemeModeChanged: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Tab 1 (Hỏi AI)
      await tester.tap(find.text('Hỏi AI'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('ai_query_field')),
        'Tình yêu thương của Đức Chúa Trời',
      );
      await tester.tap(find.byKey(const Key('ai_submit_button')));
      await tester.pumpAndSettle();

      expect(
        find.text('Đức Chúa Trời yêu thương nhân loại và ban Con Một.'),
        findsOneWidget,
      );
      expect(find.textContaining('Giăng 3:16'), findsOneWidget);
      expect(
        find.textContaining('Vì Đức Chúa Trời yêu thương thế gian'),
        findsOneWidget,
      );
      expect(find.text('Đức Chúa Trời'), findsOneWidget);

      // Tap citation card -> jumps to Tab 0 (Đọc) and calls ReaderController.jumpTo
      await tester.tap(find.byKey(const Key('citation_card_0')));
      await tester.pumpAndSettle();

      expect(readerController.jumpCalls, isNotEmpty);
      expect(
        readerController.jumpCalls.last,
        const ReadingPosition(
          versionCode: 'VI1934',
          bookSlug: 'gi',
          chapter: 3,
          anchorVerse: 16,
        ),
      );
      // Verify Reader tab is active and displays Giăng 3:16
      expect(find.textContaining('Giăng 3'), findsWidgets);
      expect(
        find.textContaining('Vì Đức Chúa Trời yêu thương thế gian'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'OfflineSettingsScreen displays kinhthanh.httlvn.org attribution, offline download controls, and Knowledge Pack controls',
    (tester) async {
      await readerDb.saveBooks('VI1934', const [
        BibleBook(
          id: 1,
          slug: 'sa',
          name: 'Sáng-thế Ký',
          testament: 'OT',
          chapterCount: 2,
        ),
      ]);

      final httlvnClient = _FakeHttlvnClient();
      final offlineManager = OfflineDownloadManager(
        client: httlvnClient,
        readerDb: readerDb,
        delay: Duration.zero,
      );
      addTearDown(offlineManager.dispose);

      final knowledgePackService = _FakeKnowledgePackService();
      final apiKeyService = _FakeApiKeyService();
      final geminiClient = _FakeGeminiClient();

      await tester.pumpWidget(
        MaterialApp(
          home: OfflineSettingsScreen(
            knowledgePackService: knowledgePackService,
            offlineDownloadManager: offlineManager,
            apiKeyService: apiKeyService,
            geminiClient: geminiClient,
            readerDb: readerDb,
            httlvnClient: httlvnClient,
            fontSize: 18.0,
            themeMode: ThemeMode.system,
            onFontSizeChanged: (_) {},
            onThemeModeChanged: (_) {},
            pickKnowledgePackFile: () async => '/tmp/picked_pack.db.gz',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Tải gói tri thức'), findsOneWidget);
      expect(find.text('Nhập file từ máy (.db / .db.gz)'), findsOneWidget);

      // Test importing a local Knowledge Pack file
      await tester.tap(find.text('Nhập file từ máy (.db / .db.gz)'));
      await tester.pumpAndSettle();

      expect(knowledgePackService.lastImportedPath, '/tmp/picked_pack.db.gz');
      expect(find.textContaining('Đã cài đặt'), findsWidgets);

      await tester.scrollUntilVisible(
        find.text('Tải toàn bộ bản dịch'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Tải toàn bộ bản dịch'), findsOneWidget);
      expect(find.text('Xóa cache bản dịch'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.textContaining('https://kinhthanh.httlvn.org/'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.textContaining('https://kinhthanh.httlvn.org/'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Reader "Hỏi AI về câu này" switches HomeShell to Tab 1 with prefilled question and shows missing pack banner',
    (tester) async {
      await readerDb.saveBooks('VI1934', const [
        BibleBook(
          id: 1,
          slug: 'sa',
          name: 'Sáng-thế Ký',
          testament: 'OT',
          chapterCount: 50,
        ),
      ]);
      await readerDb.saveChapter(
        const ChapterData(
          versionCode: 'VI1934',
          bookSlug: 'sa',
          chapter: 1,
          bookName: 'Sáng-thế Ký',
          verses: [
            BibleVerse(
              verse: 1,
              text: 'Ban đầu Đức Chúa Trời dựng nên trời đất.',
            ),
          ],
        ),
      );

      final httlvnClient = _FakeHttlvnClient();
      final knowledgePackService = _FakeKnowledgePackService();
      final readerController = ReaderController(
        readerDb: readerDb,
        readingStateService: readingStateService,
        client: httlvnClient,
        knowledgePackService: knowledgePackService,
      );
      final offlineManager = OfflineDownloadManager(
        client: httlvnClient,
        readerDb: readerDb,
        delay: Duration.zero,
      );
      addTearDown(offlineManager.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: HomeShell(
            readerController: readerController,
            readingStateService: readingStateService,
            readerDb: readerDb,
            httlvnClient: httlvnClient,
            offlineDownloadManager: offlineManager,
            apiKeyService: _FakeApiKeyService(initialKey: 'AIzaValidKey'),
            geminiClient: _FakeGeminiClient(),
            knowledgePackService: knowledgePackService,
            graphRagEngine: _FakeGraphRagEngine(),
            fontSize: 18.0,
            themeMode: ThemeMode.system,
            onToggleTheme: () {},
            onFontSizeChanged: (_) {},
            onThemeModeChanged: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.textContaining('Ban đầu Đức Chúa Trời'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Hỏi AI về câu này'));
      await tester.pumpAndSettle();

      final queryField = tester.widget<TextField>(
        find.byKey(const Key('ai_query_field')),
      );
      expect(
        queryField.controller?.text,
        contains('Sáng-thế Ký 1:1'),
      );
      expect(find.text('Mở Cài đặt Offline'), findsOneWidget);

      await tester.tap(find.text('Mở Cài đặt Offline'));
      await tester.pumpAndSettle();

      expect(find.text('Gói tri thức GraphRAG (bible_knowledge.db)'), findsOneWidget);
    },
  );

  testWidgets(
    'AiSearchScreen supports Clipboard paste and shows Vietnamese error + settings action on GeminiException.invalidKey',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': 'AIzaClipboardKey'};
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final apiKeyService = _FakeApiKeyService();
      final geminiClient = _FakeGeminiClient(
        errorToThrow: const GeminiException(
          GeminiErrorCode.invalidKey,
          'API key không hợp lệ hoặc đã hết hạn.',
        ),
      );
      var openedSettings = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: AiSearchScreen(
            apiKeyService: apiKeyService,
            geminiClient: geminiClient,
            knowledgePackService: _FakeKnowledgePackService(),
            graphRagEngine: _FakeGraphRagEngine(),
            readerDb: readerDb,
            onJumpToCitation: (_) {},
            onOpenOfflineSettings: () => openedSettings++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Dán'));
      await tester.pump();
      await tester.tap(find.text('Lưu & Kiểm tra'));
      await tester.pumpAndSettle();

      expect(geminiClient.lastVerifiedKey, 'AIzaClipboardKey');
      expect(find.text('API key không hợp lệ hoặc đã hết hạn.'), findsOneWidget);

      await apiKeyService.saveKey('AIzaBadSavedKey');
      await tester.pumpWidget(
        MaterialApp(
          home: AiSearchScreen(
            key: UniqueKey(),
            apiKeyService: apiKeyService,
            geminiClient: geminiClient,
            knowledgePackService: _FakeKnowledgePackService(),
            graphRagEngine: _FakeGraphRagEngine(),
            readerDb: readerDb,
            onJumpToCitation: (_) {},
            onOpenOfflineSettings: () => openedSettings++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('ai_query_field')),
        'Đức tin là gì?',
      );
      await tester.tap(find.byKey(const Key('ai_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('API key không hợp lệ hoặc đã hết hạn.'), findsOneWidget);
      await tester.tap(find.text('Kiểm tra API Key trong Cài đặt'));
      expect(openedSettings, 1);
    },
  );

  testWidgets('BibleApp wires HomeShell with 3-tab NavigationBar', (tester) async {
    await readerDb.saveBooks('VI1934', const [
      BibleBook(
        id: 1,
        slug: 'sa',
        name: 'Sáng-thế Ký',
        testament: 'OT',
        chapterCount: 50,
      ),
    ]);
    await readerDb.saveChapter(
      const ChapterData(
        versionCode: 'VI1934',
        bookSlug: 'sa',
        chapter: 1,
        bookName: 'Sáng-thế Ký',
        verses: [BibleVerse(verse: 1, text: 'Ban đầu Đức Chúa Trời.')],
      ),
    );

    await tester.pumpWidget(
      BibleApp(
        readerDb: readerDb,
        readingStateService: readingStateService,
        httlvnClient: _FakeHttlvnClient(),
        knowledgePackService: _FakeKnowledgePackService(),
        apiKeyService: _FakeApiKeyService(),
        geminiClient: _FakeGeminiClient(),
        graphRagEngine: _FakeGraphRagEngine(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.text('Đọc'), findsOneWidget);
    expect(find.text('Hỏi AI'), findsOneWidget);
    expect(find.text('Offline & Cài đặt'), findsOneWidget);
  });

  testWidgets(
    'AiSearchScreen fallback mode strips unverified citations when knowledge pack is missing',
    (tester) async {
      final apiKeyService = _FakeApiKeyService(initialKey: 'AIzaValidKey');
      final geminiClient = _FakeGeminiClient(
        fallbackCitations: const [
          AiCitation(
            bookSlug: 'gi',
            chapter: 3,
            verseStart: 16,
            verseEnd: 16,
            bookName: 'Giăng',
            reason: 'Hallucinated ref without pack',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AiSearchScreen(
            apiKeyService: apiKeyService,
            geminiClient: geminiClient,
            knowledgePackService: _FakeKnowledgePackService(),
            graphRagEngine: _FakeGraphRagEngine(),
            readerDb: readerDb,
            onJumpToCitation: (_) {},
            onOpenOfflineSettings: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('ai_query_field')),
        'Đức tin là gì?',
      );
      await tester.tap(find.byKey(const Key('ai_submit_button')));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Câu trả lời dự phòng cho: Đức tin là gì?'),
        findsWidgets,
      );
      expect(
        find.textContaining('Cần cài đặt gói tri thức bible_knowledge.db'),
        findsWidgets,
      );
      expect(find.byKey(const Key('citation_card_0')), findsNothing);
      expect(find.textContaining('Hallucinated ref without pack'), findsNothing);
    },
  );

  testWidgets(
    'OfflineSettingsScreen handles offline fetchBooks error gracefully with Vietnamese message',
    (tester) async {
      final httlvnClient = _FakeHttlvnClient(
        failFetchBooks: true,
        failFetchVersions: true,
      );
      final offlineManager = OfflineDownloadManager(
        client: httlvnClient,
        readerDb: readerDb,
        delay: Duration.zero,
      );
      addTearDown(offlineManager.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: OfflineSettingsScreen(
            knowledgePackService: _FakeKnowledgePackService(),
            offlineDownloadManager: offlineManager,
            apiKeyService: _FakeApiKeyService(),
            geminiClient: _FakeGeminiClient(),
            readerDb: readerDb,
            httlvnClient: httlvnClient,
            fontSize: 18.0,
            themeMode: ThemeMode.system,
            onFontSizeChanged: (_) {},
            onThemeModeChanged: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Tải toàn bộ bản dịch'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Tải toàn bộ bản dịch'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Không thể tải danh sách sách cho bản VI1934'),
        findsOneWidget,
      );
    },
  );
}
