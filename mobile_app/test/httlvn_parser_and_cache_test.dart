import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/httlvn_parser.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('HttlvnParser', () {
    test('parseVersions extracts unique versions from links', () {
      const html = '''
      <html><body>
        <nav>
          <a href="https://kinhthanh.httlvn.org/?v=VI1934">Truyền Thống 1934</a>
          <a href="/?v=RVV11">Truyền Thống Hiệu Đính 2010</a>
          <a href="/?v=BD2011">Bản Dịch 2011</a>
          <a href="/?v=VI1934">Truyền Thống 1934</a>
          <a href="/gioi-thieu">Giới thiệu</a>
        </nav>
      </body></html>
      ''';

      final versions = HttlvnParser.parseVersions(html);
      expect(versions, [
        const BibleVersion(code: 'VI1934', name: 'Truyền Thống 1934'),
        const BibleVersion(
          code: 'RVV11',
          name: 'Truyền Thống Hiệu Đính 2010',
        ),
        const BibleVersion(code: 'BD2011', name: 'Bản Dịch 2011'),
      ]);
    });

    test('parseVersions ignores non-root links such as /so-sanh-ban-dich', () {
      const html = '''
      <html><body>
        <nav>
          <a href="/so-sanh-ban-dich?v=VI1934">So Sánh</a>
          <a href="https://kinhthanh.httlvn.org/?v=VI1934">Kinh Thánh 1925</a>
          <a href="?v=RVV11">RVV11</a>
        </nav>
      </body></html>
      ''';

      final versions = HttlvnParser.parseVersions(html);
      expect(versions, [
        const BibleVersion(code: 'VI1934', name: 'Kinh Thánh 1925'),
        const BibleVersion(code: 'RVV11', name: 'RVV11'),
      ]);
    });

    test('parseBooks extracts books, chapter counts, and OT/NT split', () {
      final buffer = StringBuffer('<html><body><ul>');
      // Generate 41 books (first 39 OT, remaining 2 NT)
      for (var i = 1; i <= 41; i++) {
        final slug = 'b$i';
        final chapters = i == 1 ? 50 : (i == 40 ? 28 : 5);
        buffer.write(
          '<li><a href="/doc-kinh-thanh/$slug/1?v=VI1934">Sách $i</a>',
        );
        for (var ch = 1; ch <= chapters; ch++) {
          buffer.write(
            '<a href="/doc-kinh-thanh/$slug/$ch?v=VI1934">$ch</a>',
          );
        }
        buffer.write('</li>');
      }
      buffer.write('</ul></body></html>');

      final books = HttlvnParser.parseBooks(buffer.toString());
      expect(books.length, 41);
      expect(books[0], const BibleBook(
        id: 1,
        slug: 'b1',
        name: 'Sách 1',
        testament: 'OT',
        chapterCount: 50,
      ));
      expect(books[38].testament, 'OT');
      expect(books[39], const BibleBook(
        id: 40,
        slug: 'b40',
        name: 'Sách 40',
        testament: 'NT',
        chapterCount: 28,
      ));
      expect(books[40].testament, 'NT');
    });

    test('parseChapter parses verses, strips sup and anchor, preserves h3 heading', () {
      const html = '''
      <html><body>
        <div class="col-md-12 bible-read">
          <h3>Đức Chúa Trời dựng nên trời đất</h3>
          <span class="verse sa_1_1"><sup>1</sup>&nbsp;Ban đầu Đức Chúa Trời dựng nên trời đất.<a href="#1" title="Anchor">⚓</a></span>
          <span class="verse sa_1_2"><sup>2</sup>&nbsp;Vả, đất là vô hình và trống không.<a href="#2">⚓</a></span>
          <h3>Ngày thứ nhất</h3>
          <span class="verse sa_1_3"><sup>3</sup>&nbsp;Đức Chúa Trời phán rằng: Phải có sự sáng.<a href="#3">⚓</a></span>
        </div>
      </body></html>
      ''';

      final chapter = HttlvnParser.parseChapter(
        html,
        versionCode: 'VI1934',
        bookSlug: 'sa',
        chapter: 1,
        bookName: 'Sáng-thế Ký',
      );

      expect(chapter.versionCode, 'VI1934');
      expect(chapter.bookSlug, 'sa');
      expect(chapter.chapter, 1);
      expect(chapter.bookName, 'Sáng-thế Ký');
      expect(chapter.verses, [
        const BibleVerse(
          verse: 1,
          text: 'Ban đầu Đức Chúa Trời dựng nên trời đất.',
          heading: 'Đức Chúa Trời dựng nên trời đất',
        ),
        const BibleVerse(
          verse: 2,
          text: 'Vả, đất là vô hình và trống không.',
        ),
        const BibleVerse(
          verse: 3,
          text: 'Đức Chúa Trời phán rằng: Phải có sự sáng.',
          heading: 'Ngày thứ nhất',
        ),
      ]);
    });
  });

  group('HttlvnClient', () {
    test('decodes UTF-8 and parses chapter', () async {
      final mockClient = MockClient((request) async {
        expect(
          request.url.toString(),
          'https://kinhthanh.httlvn.org/doc-kinh-thanh/sa/1?v=VI1934',
        );
        return http.Response(
          '<div class="col-md-12 bible-read">'
          '<span class="verse sa_1_1"><sup>1</sup>&nbsp;Ban đầu Đức Chúa Trời.</span>'
          '</div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });

      final client = HttlvnClient(client: mockClient);
      final chapter = await client.fetchChapter(
        versionCode: 'VI1934',
        bookSlug: 'sa',
        chapter: 1,
      );
      expect(chapter.verses.single.text, 'Ban đầu Đức Chúa Trời.');
    });

    test('throws exception on non-200 status', () async {
      final mockClient = MockClient(
        (_) async => http.Response('Not Found', 404),
      );
      final client = HttlvnClient(client: mockClient);
      expect(
        () => client.fetchVersions(),
        throwsException,
      );
    });
  });

  group('ReaderDb', () {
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

    test('saves and retrieves books per version', () async {
      const books = [
        BibleBook(
          id: 1,
          slug: 'sa',
          name: 'Sáng-thế Ký',
          testament: 'OT',
          chapterCount: 50,
        ),
      ];
      await db.saveBooks('VI1934', books);
      final loaded = await db.getBooks('VI1934');
      expect(loaded, books);
      expect(await db.getBooks('RVV11'), isEmpty);
    });

    test('saves and retrieves chapter offline, returns null when uncached, deletes version cache', () async {
      expect(await db.getChapter('VI1934', 'sa', 1), isNull);

      const chapter = ChapterData(
        versionCode: 'VI1934',
        bookSlug: 'sa',
        chapter: 1,
        bookName: 'Sáng-thế Ký',
        verses: [
          BibleVerse(
            verse: 1,
            text: 'Ban đầu Đức Chúa Trời dựng nên trời đất.',
            heading: 'Sáng tạo',
          ),
          BibleVerse(verse: 2, text: 'Vả, đất là vô hình.'),
        ],
      );

      await db.saveChapter(chapter);
      final loaded = await db.getChapter('VI1934', 'sa', 1);
      expect(loaded, chapter);
      expect(await db.listCachedChapterKeys('VI1934'), {'sa:1'});
      expect(await db.countCachedChapters('VI1934'), 1);

      await db.deleteVersionCache('VI1934');
      expect(await db.getChapter('VI1934', 'sa', 1), isNull);
      expect(await db.countCachedChapters('VI1934'), 0);
    });

    test('toggles bookmarks and lists them', () async {
      final bookmark = Bookmark(
        versionCode: 'VI1934',
        bookSlug: 'gi',
        chapter: 3,
        verse: 16,
        snippet: 'Vì Đức Chúa Trời yêu thương thế gian',
        createdAt: DateTime.utc(2026, 1, 1, 12, 0),
      );

      expect(await db.isBookmarked('VI1934', 'gi', 3, 16), isFalse);
      expect(await db.toggleBookmark(bookmark), isTrue);
      expect(await db.isBookmarked('VI1934', 'gi', 3, 16), isTrue);
      expect(await db.listBookmarks(), [bookmark]);

      expect(await db.toggleBookmark(bookmark), isFalse);
      expect(await db.isBookmarked('VI1934', 'gi', 3, 16), isFalse);
      expect(await db.listBookmarks(), isEmpty);
    });

    test('saves and lists AI history', () async {
      final answer = AiAnswer(
        query: 'Tình yêu thương là gì?',
        answer: 'Đức Chúa Trời là sự yêu thương.',
        citations: const [
          AiCitation(
            bookSlug: '1gi',
            chapter: 4,
            verseStart: 8,
            verseEnd: 8,
            reason: 'Định nghĩa bản chất Đức Chúa Trời',
            bookName: '1 Giăng',
            verseText: 'Đức Chúa Trời là sự yêu thương.',
          ),
        ],
        relatedEntities: const [
          RelatedEntity(
            name: 'Giăng',
            type: 'person',
            description: 'Sứ đồ Giăng',
          ),
        ],
        createdAt: DateTime.utc(2026, 1, 1, 12, 0),
      );

      await db.saveAiHistory(answer);
      final history = await db.listAiHistory(limit: 20);
      expect(history, [answer]);
    });
  });
}
