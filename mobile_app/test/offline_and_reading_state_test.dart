import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/app_update_service.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';
import 'package:mobile_app/services/offline_download_manager.dart';
import 'package:mobile_app/services/reading_state_service.dart';
import 'package:mobile_app/ui/settings/offline_settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeHttlvnClient extends HttlvnClient {
  _FakeHttlvnClient({this.onFetchChapter});

  final Future<ChapterData> Function(
    String versionCode,
    String bookSlug,
    int chapter,
    String? bookName,
  )? onFetchChapter;

  final List<String> fetchedKeys = [];

  @override
  Future<List<BibleVersion>> fetchVersions() async {
    return const [
      BibleVersion(code: 'VI1934', name: 'Truyền Thống 1934'),
    ];
  }

  @override
  Future<List<BibleBook>> fetchBooks({String versionCode = 'VI1934'}) async {
    return const [
      BibleBook(
        id: 1,
        slug: 'sa',
        name: 'Sáng-thế Ký',
        testament: 'OT',
        chapterCount: 50,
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
    fetchedKeys.add('$versionCode:$bookSlug:$chapter');
    if (onFetchChapter != null) {
      return onFetchChapter!(versionCode, bookSlug, chapter, bookName);
    }
    return ChapterData(
      versionCode: versionCode,
      bookSlug: bookSlug,
      chapter: chapter,
      bookName: bookName,
      verses: [
        BibleVerse(verse: 1, text: 'Nội dung $bookSlug $chapter:1'),
      ],
    );
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('ReadingStateService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('returns defaults initially', () async {
      final service = ReadingStateService();

      expect(await service.loadPosition(), ReadingPosition.defaultPosition);
      expect(await service.loadFontSize(), 18.0);
      expect(await service.loadThemeMode(), ThemeMode.system);
    });

    test('persists and restores reading position, font size, and theme mode', () async {
      final service = ReadingStateService();
      const targetPosition = ReadingPosition(
        versionCode: 'BD2011',
        bookSlug: 'gi',
        chapter: 3,
        anchorVerse: 16,
      );

      await service.savePosition(targetPosition);
      await service.saveFontSize(22.5);
      await service.saveThemeMode(ThemeMode.dark);

      final reloadedService = ReadingStateService();
      expect(await reloadedService.loadPosition(), targetPosition);
      expect(await reloadedService.loadFontSize(), 22.5);
      expect(await reloadedService.loadThemeMode(), ThemeMode.dark);
    });
  });

  group('OfflineDownloadManager', () {
    late ReaderDb db;

    setUp(() async {
      db = await ReaderDb.open(
        dbPath: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('skips already-cached chapters and saves new chapters to ReaderDb', () async {
      await db.saveChapter(
        const ChapterData(
          versionCode: 'VI1934',
          bookSlug: 'sa',
          chapter: 1,
          bookName: 'Sáng-thế Ký',
          verses: [BibleVerse(verse: 1, text: 'Cached verse')],
        ),
      );

      final client = _FakeHttlvnClient();
      final manager = OfflineDownloadManager(
        client: client,
        readerDb: db,
        delay: Duration.zero,
      );

      final events = <DownloadProgress>[];
      final sub = manager.progressStream.listen(events.add);

      const book = BibleBook(
        id: 1,
        slug: 'sa',
        name: 'Sáng-thế Ký',
        testament: 'OT',
        chapterCount: 3,
      );

      await manager.downloadBook('VI1934', book);
      await pumpEventQueue();
      await sub.cancel();

      expect(client.fetchedKeys, ['VI1934:sa:2', 'VI1934:sa:3']);
      expect(await db.countCachedChapters('VI1934'), 3);
      expect(manager.currentProgress.state, DownloadState.completed);
      expect(manager.currentProgress.completed, 3);
      expect(manager.currentProgress.total, 3);
      expect(events.last.state, DownloadState.completed);

      manager.dispose();
    });

    test('pauses cleanly mid-download and resumes without re-fetching completed chapters', () async {
      late OfflineDownloadManager manager;
      final client = _FakeHttlvnClient(
        onFetchChapter: (versionCode, bookSlug, chapter, bookName) async {
          if (bookSlug == 'sa' && chapter == 2) {
            manager.pause();
          }
          return ChapterData(
            versionCode: versionCode,
            bookSlug: bookSlug,
            chapter: chapter,
            bookName: bookName,
            verses: [BibleVerse(verse: 1, text: 'Verse $chapter')],
          );
        },
      );

      manager = OfflineDownloadManager(
        client: client,
        readerDb: db,
        delay: Duration.zero,
      );

      const books = [
        BibleBook(
          id: 1,
          slug: 'sa',
          name: 'Sáng-thế Ký',
          testament: 'OT',
          chapterCount: 2,
        ),
        BibleBook(
          id: 2,
          slug: 'xu',
          name: 'Xuất Ê-díp-tô Ký',
          testament: 'OT',
          chapterCount: 2,
        ),
      ];

      await manager.downloadVersion('VI1934', books);

      expect(manager.currentProgress.state, DownloadState.paused);
      expect(manager.currentProgress.completed, 2);
      expect(manager.currentProgress.total, 4);
      expect(client.fetchedKeys, ['VI1934:sa:1', 'VI1934:sa:2']);
      expect(await db.listCachedChapterKeys('VI1934'), {'sa:1', 'sa:2'});

      await manager.resume();

      expect(manager.currentProgress.state, DownloadState.completed);
      expect(manager.currentProgress.completed, 4);
      expect(manager.currentProgress.total, 4);
      expect(
        client.fetchedKeys,
        ['VI1934:sa:1', 'VI1934:sa:2', 'VI1934:xu:1', 'VI1934:xu:2'],
      );
      expect(
        await db.listCachedChapterKeys('VI1934'),
        {'sa:1', 'sa:2', 'xu:1', 'xu:2'},
      );

      manager.dispose();
    });
  });

  group('OfflineSettingsScreen online Knowledge Pack download', () {
    late ReaderDb db;

    setUp(() async {
      db = await ReaderDb.open(
        dbPath: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
    });

    testWidgets(
      'disables 1-tap button when packManifestUrl is omitted and defaultPackManifestUrl is empty',
      (tester) async {
        expect(OfflineSettingsScreen.defaultPackManifestUrl, isEmpty);

        final httlvnClient = _FakeHttlvnClient();
        final manager = OfflineDownloadManager(
          client: httlvnClient,
          readerDb: db,
          delay: Duration.zero,
        );
        addTearDown(manager.dispose);

        final packService = _FakePackService();

        await tester.pumpWidget(
          MaterialApp(
            home: OfflineSettingsScreen(
              knowledgePackService: packService,
              offlineDownloadManager: manager,
              readerDb: db,
              httlvnClient: httlvnClient,
              fontSize: 18.0,
              themeMode: ThemeMode.system,
              onFontSizeChanged: (_) {},
              onThemeModeChanged: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final buttonFinder = find.byKey(const Key('download_pack_button'));
        expect(buttonFinder, findsOneWidget);
        expect(tester.widget<FilledButton>(buttonFinder).onPressed, isNull);
      },
    );

    testWidgets(
      'disables 1-tap button when packManifestUrl is empty and keeps local import intact',
      (tester) async {
        final httlvnClient = _FakeHttlvnClient();
        final manager = OfflineDownloadManager(
          client: httlvnClient,
          readerDb: db,
          delay: Duration.zero,
        );
        addTearDown(manager.dispose);

        final packService = _FakePackService();

        await tester.pumpWidget(
          MaterialApp(
            home: OfflineSettingsScreen(
              knowledgePackService: packService,
              offlineDownloadManager: manager,
              readerDb: db,
              httlvnClient: httlvnClient,
              fontSize: 18.0,
              themeMode: ThemeMode.system,
              onFontSizeChanged: (_) {},
              onThemeModeChanged: (_) {},
              packManifestUrl: '',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final buttonFinder = find.byKey(const Key('download_pack_button'));
        expect(buttonFinder, findsOneWidget);
        expect(find.text('Tải gói tri thức (Online)'), findsOneWidget);
        expect(find.text('Nhập file từ máy (.db / .db.gz)'), findsOneWidget);

        final button = tester.widget<FilledButton>(buttonFinder);
        expect(button.onPressed, isNull);
      },
    );

    testWidgets(
      '1-tap online download shows progress, invokes downloadFromManifest, updates status and SnackBar',
      (tester) async {
        final httlvnClient = _FakeHttlvnClient();
        final manager = OfflineDownloadManager(
          client: httlvnClient,
          readerDb: db,
          delay: Duration.zero,
        );
        addTearDown(manager.dispose);

        final completer = Completer<KnowledgePackStatus>();
        final packService = _FakePackService(completer: completer);
        const manifestUrl = 'https://proxy.example.com/pack/manifest.json';

        await tester.pumpWidget(
          MaterialApp(
            home: OfflineSettingsScreen(
              knowledgePackService: packService,
              offlineDownloadManager: manager,
              readerDb: db,
              httlvnClient: httlvnClient,
              fontSize: 18.0,
              themeMode: ThemeMode.system,
              onFontSizeChanged: (_) {},
              onThemeModeChanged: (_) {},
              packManifestUrl: manifestUrl,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final buttonFinder = find.byKey(const Key('download_pack_button'));
        expect(buttonFinder, findsOneWidget);
        expect(find.text('Tải gói tri thức (Online)'), findsOneWidget);

        await tester.tap(buttonFinder);
        await tester.pump();

        expect(packService.lastManifestUri, Uri.parse(manifestUrl));
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.textContaining('50%'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(buttonFinder).onPressed,
          isNull,
        );

        const installedStatus = KnowledgePackStatus(
          isInstalled: true,
          dbPath: '/tmp/bible_knowledge.db',
          bibleVersion: 'VI1934',
          verseCount: 31102,
          entityCount: 520,
          sizeBytes: 12 * 1024 * 1024,
        );
        packService.currentStatus = installedStatus;
        completer.complete(installedStatus);
        await tester.pumpAndSettle();

        expect(find.text('Cập nhật gói tri thức'), findsOneWidget);
        expect(find.textContaining('Đã cài đặt (VI1934)'), findsOneWidget);
        expect(
          find.text('Đã tải và cài đặt gói tri thức thành công.'),
          findsWidgets,
        );
        expect(find.byType(SnackBar), findsOneWidget);
      },
    );

    testWidgets(
      '1-tap online download displays polite Vietnamese error in-card on failure',
      (tester) async {
        final httlvnClient = _FakeHttlvnClient();
        final manager = OfflineDownloadManager(
          client: httlvnClient,
          readerDb: db,
          delay: Duration.zero,
        );
        addTearDown(manager.dispose);

        final packService = _FakePackService(shouldFail: true);
        const manifestUrl = 'https://proxy.example.com/pack/manifest.json';

        await tester.pumpWidget(
          MaterialApp(
            home: OfflineSettingsScreen(
              knowledgePackService: packService,
              offlineDownloadManager: manager,
              readerDb: db,
              httlvnClient: httlvnClient,
              fontSize: 18.0,
              themeMode: ThemeMode.system,
              onFontSizeChanged: (_) {},
              onThemeModeChanged: (_) {},
              packManifestUrl: manifestUrl,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('download_pack_button')));
        await tester.pumpAndSettle();

        expect(packService.lastManifestUri, Uri.parse(manifestUrl));
        expect(
          find.textContaining('Không thể tải gói tri thức'),
          findsOneWidget,
        );
        expect(find.text('Trạng thái: Chưa cài đặt'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(
            find.byKey(const Key('download_pack_button')),
          ).onPressed,
          isNotNull,
        );
      },
    );

    testWidgets(
      'handles db closed during widget teardown gracefully without throwing',
      (tester) async {
        final httlvnClient = _FakeHttlvnClient();
        final manager = OfflineDownloadManager(
          client: httlvnClient,
          readerDb: db,
          delay: Duration.zero,
        );
        addTearDown(manager.dispose);

        final packService = _FakePackService();

        await tester.pumpWidget(
          MaterialApp(
            home: OfflineSettingsScreen(
              knowledgePackService: packService,
              offlineDownloadManager: manager,
              readerDb: db,
              httlvnClient: httlvnClient,
              fontSize: 18.0,
              themeMode: ThemeMode.system,
              onFontSizeChanged: (_) {},
              onThemeModeChanged: (_) {},
            ),
          ),
        );

        await tester.pump();
        await tester.runAsync(() => db.close());
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('OfflineSettingsScreen app update check', () {
    late ReaderDb db;

    setUp(() async {
      db = await ReaderDb.open(
        dbPath: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
    });

    testWidgets(
      'tapping Kiểm tra cập nhật shows up-to-date SnackBar when checkForUpdate returns null',
      (tester) async {
        final httlvnClient = _FakeHttlvnClient();
        final manager = OfflineDownloadManager(
          client: httlvnClient,
          readerDb: db,
          delay: Duration.zero,
        );
        addTearDown(manager.dispose);

        final updateService = _FakeAppUpdateService(infoToReturn: null);

        await tester.pumpWidget(
          MaterialApp(
            home: OfflineSettingsScreen(
              knowledgePackService: _FakePackService(),
              offlineDownloadManager: manager,
              readerDb: db,
              httlvnClient: httlvnClient,
              fontSize: 18.0,
              themeMode: ThemeMode.system,
              onFontSizeChanged: (_) {},
              onThemeModeChanged: (_) {},
              appUpdateService: updateService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final buttonFinder = find.byKey(const Key('check_app_update_button'));
        await tester.dragUntilVisible(
          buttonFinder,
          find.byType(ListView),
          const Offset(0, -300),
        );
        await tester.tap(buttonFinder);
        await tester.pumpAndSettle();

        expect(updateService.checkCalls, 1);
        expect(find.text('Bạn đang dùng phiên bản mới nhất.'), findsOneWidget);
        expect(find.byType(SnackBar), findsOneWidget);
      },
    );

    testWidgets(
      'tapping Kiểm tra cập nhật opens dialog on update and downloads + installs APK',
      (tester) async {
        final httlvnClient = _FakeHttlvnClient();
        final manager = OfflineDownloadManager(
          client: httlvnClient,
          readerDb: db,
          delay: Duration.zero,
        );
        addTearDown(manager.dispose);

        const updateInfo = AppUpdateInfo(
          currentVersion: '1.0.0',
          latestVersion: '1.2.0',
          tagName: 'v1.2.0',
          releaseNotes: 'Sửa lỗi và cải thiện hiệu năng.',
          apkDownloadUrl: 'https://example.com/app-release.apk',
          apkSizeBytes: 2048,
          htmlUrl: 'https://github.com/damthuong/bible_app/releases/tag/v1.2.0',
        );
        final downloadCompleter = Completer<File>();
        final updateService = _FakeAppUpdateService(
          infoToReturn: updateInfo,
          downloadCompleter: downloadCompleter,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: OfflineSettingsScreen(
              knowledgePackService: _FakePackService(),
              offlineDownloadManager: manager,
              readerDb: db,
              httlvnClient: httlvnClient,
              fontSize: 18.0,
              themeMode: ThemeMode.system,
              onFontSizeChanged: (_) {},
              onThemeModeChanged: (_) {},
              appUpdateService: updateService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final checkButton = find.byKey(const Key('check_app_update_button'));
        await tester.dragUntilVisible(
          checkButton,
          find.byType(ListView),
          const Offset(0, -300),
        );
        await tester.tap(checkButton);
        await tester.pumpAndSettle();

        expect(find.text('Có phiên bản mới (v1.2.0)'), findsOneWidget);
        expect(find.text('Phiên bản hiện tại: 1.0.0'), findsOneWidget);
        expect(find.text('Sửa lỗi và cải thiện hiệu năng.'), findsOneWidget);

        final confirmButton = find.byKey(const Key('confirm_update_button'));
        await tester.tap(confirmButton);
        await tester.pump();

        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.text('Đang tải bản cập nhật... 50%'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(confirmButton).onPressed,
          isNull,
        );

        downloadCompleter.complete(File('/tmp/updates/app-release.apk'));
        await tester.pumpAndSettle();

        expect(updateService.installedPaths, ['/tmp/updates/app-release.apk']);
        expect(find.text('Có phiên bản mới (v1.2.0)'), findsNothing);
      },
    );

    testWidgets(
      'tapping Kiểm tra cập nhật shows error SnackBar when checkForUpdate throws',
      (tester) async {
        final httlvnClient = _FakeHttlvnClient();
        final manager = OfflineDownloadManager(
          client: httlvnClient,
          readerDb: db,
          delay: Duration.zero,
        );
        addTearDown(manager.dispose);

        final updateService = _FakeAppUpdateService(shouldFailCheck: true);

        await tester.pumpWidget(
          MaterialApp(
            home: OfflineSettingsScreen(
              knowledgePackService: _FakePackService(),
              offlineDownloadManager: manager,
              readerDb: db,
              httlvnClient: httlvnClient,
              fontSize: 18.0,
              themeMode: ThemeMode.system,
              onFontSizeChanged: (_) {},
              onThemeModeChanged: (_) {},
              appUpdateService: updateService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final buttonFinder = find.byKey(const Key('check_app_update_button'));
        await tester.dragUntilVisible(
          buttonFinder,
          find.byType(ListView),
          const Offset(0, -300),
        );
        await tester.tap(buttonFinder);
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Không thể kiểm tra cập nhật lúc này. Vui lòng thử lại sau.',
          ),
          findsOneWidget,
        );
      },
    );
  });
}

class _FakeAppUpdateService extends AppUpdateService {
  _FakeAppUpdateService({
    this.infoToReturn,
    this.shouldFailCheck = false,
    this.downloadCompleter,
  });

  final AppUpdateInfo? infoToReturn;
  final bool shouldFailCheck;
  final Completer<File>? downloadCompleter;

  int checkCalls = 0;
  final List<String> installedPaths = [];

  @override
  Future<AppUpdateInfo?> checkForUpdate() async {
    checkCalls++;
    if (shouldFailCheck) {
      throw const HttpException('Network unreachable');
    }
    return infoToReturn;
  }

  @override
  Future<File> downloadApk(
    AppUpdateInfo info, {
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.5);
    if (downloadCompleter != null) {
      return downloadCompleter!.future;
    }
    onProgress?.call(1.0);
    return File('/tmp/updates/app-release.apk');
  }

  @override
  Future<bool> installApk(String apkPath) async {
    installedPaths.add(apkPath);
    return true;
  }
}

class _FakePackService extends KnowledgePackService {
  _FakePackService({
    this.completer,
    this.shouldFail = false,
  });

  final Completer<KnowledgePackStatus>? completer;
  final bool shouldFail;

  KnowledgePackStatus currentStatus = const KnowledgePackStatus(
    isInstalled: false,
    dbPath: '/tmp/bible_knowledge.db',
  );
  Uri? lastManifestUri;

  @override
  Future<KnowledgePackStatus> getStatus() async => currentStatus;

  @override
  Future<KnowledgePackStatus> downloadFromManifest(
    Uri manifestUri, {
    void Function(double progress)? onProgress,
  }) async {
    lastManifestUri = manifestUri;
    onProgress?.call(0.5);
    if (shouldFail) {
      throw Exception('Network error');
    }
    if (completer != null) {
      return completer!.future;
    }
    onProgress?.call(1.0);
    currentStatus = const KnowledgePackStatus(
      isInstalled: true,
      dbPath: '/tmp/bible_knowledge.db',
      bibleVersion: 'VI1934',
      verseCount: 31102,
      entityCount: 520,
      sizeBytes: 12 * 1024 * 1024,
    );
    return currentStatus;
  }
}
