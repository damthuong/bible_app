import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';
import 'package:mobile_app/services/reading_state_service.dart';
import 'package:mobile_app/ui/reader/book_chapter_verse_picker.dart';
import 'package:mobile_app/ui/reader/reader_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeHttlvnClient extends HttlvnClient {
  _FakeHttlvnClient({
    this.shouldFail = false,
    this.versionsResponse,
  });

  final bool shouldFail;
  final List<BibleVersion>? versionsResponse;

  int fetchChapterCalls = 0;
  int fetchBooksCalls = 0;
  int fetchVersionsCalls = 0;

  @override
  Future<List<BibleVersion>> fetchVersions() async {
    fetchVersionsCalls++;
    if (shouldFail) throw Exception('Offline');
    return versionsResponse ??
        const [
          BibleVersion(code: 'VI1934', name: 'Truyền Thống 1934'),
          BibleVersion(code: 'BD2011', name: 'Bản Dịch 2011'),
        ];
  }

  @override
  Future<List<BibleBook>> fetchBooks({String versionCode = 'VI1934'}) async {
    fetchBooksCalls++;
    if (shouldFail) throw Exception('Offline');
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
    fetchChapterCalls++;
    if (shouldFail) throw Exception('Offline');
    return ChapterData(
      versionCode: versionCode,
      bookSlug: bookSlug,
      chapter: chapter,
      bookName: bookName,
      verses: [
        BibleVerse(verse: 1, text: 'Online verse $bookSlug $chapter:1'),
      ],
    );
  }
}

class _FakeKnowledgePackService extends KnowledgePackService {
  _FakeKnowledgePackService({Map<String, ChapterData>? chapters})
      : _chapters = chapters ?? {};

  final Map<String, ChapterData> _chapters;

  @override
  Future<ChapterData?> getCanonicalChapter(String bookSlug, int chapter) async {
    return _chapters['$bookSlug:$chapter'];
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

  Widget buildReaderApp({
    required ReaderController controller,
    double fontSize = 18.0,
    VoidCallback? onToggleTheme,
    ValueChanged<double>? onFontSizeChanged,
    ValueChanged<String>? onAskAiAboutVerse,
    VoidCallback? onOpenOfflineSettings,
  }) {
    return MaterialApp(
      home: ReaderScreen(
        controller: controller,
        readingStateService: readingStateService,
        readerDb: readerDb,
        fontSize: fontSize,
        onToggleTheme: onToggleTheme ?? () {},
        onFontSizeChanged: onFontSizeChanged ?? (_) {},
        onAskAiAboutVerse: onAskAiAboutVerse,
        onOpenOfflineSettings: onOpenOfflineSettings,
      ),
    );
  }

  testWidgets(
    'loads saved ReadingPosition and displays cached verses from ReaderDb offline without calling HttlvnClient',
    (tester) async {
      const savedPos = ReadingPosition(
        versionCode: 'VI1934',
        bookSlug: 'gi',
        chapter: 3,
        anchorVerse: 16,
      );
      await readingStateService.savePosition(savedPos);
      await readerDb.saveBooks('VI1934', const [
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
          bookSlug: 'gi',
          chapter: 3,
          bookName: 'Giăng',
          verses: [
            BibleVerse(
              verse: 16,
              heading: 'Tình yêu thương của Đức Chúa Trời',
              text: 'Vì Đức Chúa Trời yêu thương thế gian.',
            ),
          ],
        ),
      );

      final client = _FakeHttlvnClient(shouldFail: true);
      final controller = ReaderController(
        client: client,
        readerDb: readerDb,
        readingStateService: readingStateService,
        knowledgePackService: _FakeKnowledgePackService(),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildReaderApp(controller: controller));
      await tester.pumpAndSettle();

      expect(client.fetchChapterCalls, 0);
      expect(client.fetchBooksCalls, 0);
      expect(controller.versions, ReaderController.defaultVersions);
      expect(controller.position, savedPos);
      expect(find.text('Giăng 3'), findsOneWidget);
      expect(find.text('Tình yêu thương của Đức Chúa Trời'), findsOneWidget);
      expect(
        find.textContaining('Vì Đức Chúa Trời yêu thương thế gian.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'falls back to VI1934 KnowledgePackService with banner when BD2011 uncached offline, and shows empty state when neither exists',
    (tester) async {
      await readingStateService.savePosition(
        const ReadingPosition(
          versionCode: 'BD2011',
          bookSlug: 'sa',
          chapter: 1,
          anchorVerse: 1,
        ),
      );

      final client = _FakeHttlvnClient(shouldFail: true);
      final knowledgePack = _FakeKnowledgePackService(
        chapters: {
          'sa:1': const ChapterData(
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
        },
      );

      final controller = ReaderController(
        client: client,
        readerDb: readerDb,
        readingStateService: readingStateService,
        knowledgePackService: knowledgePack,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildReaderApp(controller: controller));
      await tester.pumpAndSettle();

      expect(
        find.text('Đang ngoại tuyến — hiển thị tạm bản VI1934 offline'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Ban đầu Đức Chúa Trời dựng nên trời đất.'),
        findsOneWidget,
      );

      // Switching directly from offline fallback to VI1934 clears the stale banner
      await controller.jumpTo(
        const ReadingPosition(
          versionCode: 'VI1934',
          bookSlug: 'sa',
          chapter: 1,
          anchorVerse: 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.offlineBanner, isNull);
      expect(
        find.text('Đang ngoại tuyến — hiển thị tạm bản VI1934 offline'),
        findsNothing,
      );

      // Jump to an uncached chapter that is also absent from knowledge pack
      var openedOfflineSettings = false;
      await tester.pumpWidget(
        buildReaderApp(
          controller: controller,
          onOpenOfflineSettings: () => openedOfflineSettings = true,
        ),
      );
      await controller.jumpTo(
        const ReadingPosition(
          versionCode: 'BD2011',
          bookSlug: 'xu',
          chapter: 2,
          anchorVerse: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(controller.chapter, isNull);
      expect(controller.errorMessage, isNotNull);
      expect(find.text('Thử lại'), findsOneWidget);
      expect(find.text('Tải dữ liệu ngoại tuyến'), findsOneWidget);

      await tester.tap(find.text('Tải dữ liệu ngoại tuyến'));
      await tester.pumpAndSettle();
      expect(openedOfflineSettings, isTrue);
    },
  );

  testWidgets(
    'controller.jumpTo highlights target verse and persists ReadingPosition',
    (tester) async {
      await readerDb.saveChapter(
        const ChapterData(
          versionCode: 'VI1934',
          bookSlug: 'sa',
          chapter: 1,
          bookName: 'Sáng-thế Ký',
          verses: [
            BibleVerse(verse: 1, text: 'Ban đầu Đức Chúa Trời dựng nên trời đất.'),
            BibleVerse(verse: 2, text: 'Vả, đất là vô hình và trống không.'),
          ],
        ),
      );

      final client = _FakeHttlvnClient(shouldFail: true);
      final controller = ReaderController(
        client: client,
        readerDb: readerDb,
        readingStateService: readingStateService,
        knowledgePackService: _FakeKnowledgePackService(),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildReaderApp(controller: controller));
      await tester.pumpAndSettle();

      const target = ReadingPosition(
        versionCode: 'VI1934',
        bookSlug: 'sa',
        chapter: 1,
        anchorVerse: 2,
      );
      await controller.jumpTo(target);
      await tester.pumpAndSettle();

      expect(controller.highlightedVerse, 2);
      expect(await readingStateService.loadPosition(), target);

      final verseBox = tester.widget<Container>(
        find.byKey(const ValueKey('verse_container_2')),
      );
      final decoration = verseBox.decoration as BoxDecoration?;
      expect(decoration?.color, isNotNull);
    },
  );

  testWidgets(
    'BookChapterVersePicker navigates Sách -> Đoạn -> Câu and returns ReadingPosition',
    (tester) async {
      ReadingPosition? picked;
      const books = [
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

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  picked = await BookChapterVersePicker.show(
                    context,
                    books: books,
                    current: ReadingPosition.defaultPosition,
                    currentChapterVerseCount: 31,
                  );
                },
                child: const Text('Mở bộ chọn'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Mở bộ chọn'));
      await tester.pumpAndSettle();

      // Switch to Tân Ước tab
      await tester.tap(find.text('Tân Ước'));
      await tester.pumpAndSettle();

      // Step 1: Select Giăng
      await tester.tap(find.text('Giăng'));
      await tester.pumpAndSettle();

      // Step 2: Select chapter 3
      await tester.tap(find.text('3'));
      await tester.pumpAndSettle();

      // Step 3: Select verse 16
      await tester.tap(find.text('16'));
      await tester.pumpAndSettle();

      expect(
        picked,
        const ReadingPosition(
          versionCode: 'VI1934',
          bookSlug: 'gi',
          chapter: 3,
          anchorVerse: 16,
        ),
      );
    },
  );

  testWidgets(
    'tapping a verse shows copy, bookmark toggle, and ask AI actions',
    (tester) async {
      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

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

      String? aiPrompt;
      final controller = ReaderController(
        client: _FakeHttlvnClient(shouldFail: true),
        readerDb: readerDb,
        readingStateService: readingStateService,
        knowledgePackService: _FakeKnowledgePackService(),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        buildReaderApp(
          controller: controller,
          onAskAiAboutVerse: (prompt) => aiPrompt = prompt,
        ),
      );
      await tester.pumpAndSettle();

      // Tap verse -> Bookmark
      await tester.tap(find.byKey(const ValueKey('verse_container_1')));
      await tester.pumpAndSettle();
      expect(find.text('Sao chép'), findsOneWidget);
      expect(find.text('Đánh dấu'), findsOneWidget);
      expect(find.text('Hỏi AI về câu này'), findsOneWidget);

      await tester.tap(find.text('Đánh dấu'));
      await tester.pumpAndSettle();
      expect(await readerDb.isBookmarked('VI1934', 'sa', 1, 1), isTrue);

      // Tap verse again -> Bỏ đánh dấu
      await tester.tap(find.byKey(const ValueKey('verse_container_1')));
      await tester.pumpAndSettle();
      expect(find.text('Bỏ đánh dấu'), findsOneWidget);
      await tester.tap(find.text('Bỏ đánh dấu'));
      await tester.pumpAndSettle();
      expect(await readerDb.isBookmarked('VI1934', 'sa', 1, 1), isFalse);

      // Tap verse -> Sao chép
      await tester.tap(find.byKey(const ValueKey('verse_container_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sao chép'));
      await tester.pumpAndSettle();
      expect(copiedText, contains('Ban đầu Đức Chúa Trời dựng nên trời đất.'));

      // Tap verse -> Hỏi AI về câu này
      await tester.tap(find.byKey(const ValueKey('verse_container_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hỏi AI về câu này'));
      await tester.pumpAndSettle();
      expect(aiPrompt, isNotNull);
      expect(aiPrompt, contains('1:1'));
    },
  );

  testWidgets(
    'fetches uncached chapter online, caches to ReaderDb, and supports next/previous chapter, font size, and theme controls',
    (tester) async {
      var themeToggled = false;
      double? updatedFontSize;

      final client = _FakeHttlvnClient(shouldFail: false);
      final controller = ReaderController(
        client: client,
        readerDb: readerDb,
        readingStateService: readingStateService,
        knowledgePackService: _FakeKnowledgePackService(),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        buildReaderApp(
          controller: controller,
          fontSize: 18.0,
          onToggleTheme: () => themeToggled = true,
          onFontSizeChanged: (size) => updatedFontSize = size,
        ),
      );
      await tester.pumpAndSettle();

      expect(client.fetchChapterCalls, 1);
      expect(find.textContaining('Online verse sa 1:1'), findsOneWidget);
      expect(await readerDb.getChapter('VI1934', 'sa', 1), isNotNull);

      // Next chapter
      await tester.tap(find.text('Đoạn sau'));
      await tester.pumpAndSettle();
      expect(controller.position.chapter, 2);
      expect(find.textContaining('Online verse sa 2:1'), findsOneWidget);

      // Previous chapter (uses cached sa:1 without calling HttlvnClient again)
      final callsBeforeBack = client.fetchChapterCalls;
      await tester.tap(find.text('Đoạn trước'));
      await tester.pumpAndSettle();
      expect(controller.position.chapter, 1);
      expect(client.fetchChapterCalls, callsBeforeBack);

      // Font size & theme controls
      await tester.tap(find.text('A+'));
      await tester.pump();
      expect(updatedFontSize, 20.0);

      await tester.tap(find.byIcon(Icons.dark_mode));
      await tester.pump();
      expect(themeToggled, isTrue);
    },
  );

  testWidgets(
    'initialize populates versions from fetchVersions() online and falls back to defaultVersions offline',
    (tester) async {
      final onlineVersions = List.generate(
        18,
        (i) => BibleVersion(code: 'V${i + 1}', name: 'Bản dịch ${i + 1}'),
      );
      final onlineController = ReaderController(
        client: _FakeHttlvnClient(
          shouldFail: false,
          versionsResponse: onlineVersions,
        ),
        readerDb: readerDb,
        readingStateService: readingStateService,
        knowledgePackService: _FakeKnowledgePackService(),
      );
      addTearDown(onlineController.dispose);

      await onlineController.initialize();
      expect(
        onlineController.versions.map((v) => v.code),
        containsAll(onlineVersions.map((v) => v.code)),
      );

      final offlineController = ReaderController(
        client: _FakeHttlvnClient(shouldFail: true),
        readerDb: readerDb,
        readingStateService: readingStateService,
        knowledgePackService: _FakeKnowledgePackService(),
      );
      addTearDown(offlineController.dispose);

      await offlineController.initialize();
      expect(offlineController.versions, ReaderController.defaultVersions);
    },
  );
}
