import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/offline_download_manager.dart';
import 'package:mobile_app/services/reading_state_service.dart';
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
}
