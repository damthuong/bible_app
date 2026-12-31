import 'dart:convert';

import 'package:mobile_app/models/bible_models.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Offline SQLite store for cached chapters, books, bookmarks, and AI history.
class ReaderDb {
  ReaderDb(this._db);

  final Database _db;

  /// Opens (or creates) the SQLite database at [dbPath].
  static Future<ReaderDb> open({
    String? dbPath,
    DatabaseFactory? factory,
  }) async {
    final dbFactory = factory ?? databaseFactory;
    final resolvedPath =
        dbPath ?? p.join(await getDatabasesPath(), 'bible_reader.db');
    final db = await dbFactory.openDatabase(
      resolvedPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => createSchema(db),
      ),
    );
    return ReaderDb(db);
  }

  /// Creates the reader database schema.
  static Future<void> createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cached_books (
        version_code TEXT NOT NULL,
        id INTEGER NOT NULL,
        slug TEXT NOT NULL,
        name TEXT NOT NULL,
        testament TEXT NOT NULL,
        chapter_count INTEGER NOT NULL,
        PRIMARY KEY (version_code, slug)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cached_chapters (
        version_code TEXT NOT NULL,
        book_slug TEXT NOT NULL,
        chapter INTEGER NOT NULL,
        book_name TEXT,
        cached_at TEXT NOT NULL,
        PRIMARY KEY (version_code, book_slug, chapter)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cached_verses (
        version_code TEXT NOT NULL,
        book_slug TEXT NOT NULL,
        chapter INTEGER NOT NULL,
        verse INTEGER NOT NULL,
        text TEXT NOT NULL,
        heading TEXT,
        PRIMARY KEY (version_code, book_slug, chapter, verse)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS bookmarks (
        version_code TEXT NOT NULL,
        book_slug TEXT NOT NULL,
        chapter INTEGER NOT NULL,
        verse INTEGER NOT NULL,
        snippet TEXT NOT NULL,
        created_at TEXT NOT NULL,
        PRIMARY KEY (version_code, book_slug, chapter, verse)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ai_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        query TEXT NOT NULL,
        answer TEXT NOT NULL,
        citations_json TEXT NOT NULL,
        related_entities_json TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
  }

  Future<void> saveBooks(String versionCode, List<BibleBook> books) async {
    await _db.transaction((txn) async {
      await txn.delete(
        'cached_books',
        where: 'version_code = ?',
        whereArgs: [versionCode],
      );
      final batch = txn.batch();
      for (final book in books) {
        batch.insert(
          'cached_books',
          {
            'version_code': versionCode,
            'id': book.id,
            'slug': book.slug,
            'name': book.name,
            'testament': book.testament,
            'chapter_count': book.chapterCount,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<BibleBook>> getBooks(String versionCode) async {
    final rows = await _db.query(
      'cached_books',
      where: 'version_code = ?',
      whereArgs: [versionCode],
      orderBy: 'id ASC',
    );
    return rows
        .map(
          (r) => BibleBook(
            id: r['id'] as int,
            slug: r['slug'] as String,
            name: r['name'] as String,
            testament: r['testament'] as String,
            chapterCount: r['chapter_count'] as int,
          ),
        )
        .toList();
  }

  Future<void> saveChapter(ChapterData chapter) async {
    await _db.transaction((txn) async {
      await txn.insert(
        'cached_chapters',
        {
          'version_code': chapter.versionCode,
          'book_slug': chapter.bookSlug,
          'chapter': chapter.chapter,
          'book_name': chapter.bookName,
          'cached_at': DateTime.now().toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.delete(
        'cached_verses',
        where: 'version_code = ? AND book_slug = ? AND chapter = ?',
        whereArgs: [chapter.versionCode, chapter.bookSlug, chapter.chapter],
      );
      final batch = txn.batch();
      for (final verse in chapter.verses) {
        batch.insert(
          'cached_verses',
          {
            'version_code': chapter.versionCode,
            'book_slug': chapter.bookSlug,
            'chapter': chapter.chapter,
            'verse': verse.verse,
            'text': verse.text,
            'heading': verse.heading,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<ChapterData?> getChapter(
    String versionCode,
    String bookSlug,
    int chapter,
  ) async {
    final chapterRows = await _db.query(
      'cached_chapters',
      where: 'version_code = ? AND book_slug = ? AND chapter = ?',
      whereArgs: [versionCode, bookSlug, chapter],
      limit: 1,
    );
    if (chapterRows.isEmpty) return null;

    final verseRows = await _db.query(
      'cached_verses',
      where: 'version_code = ? AND book_slug = ? AND chapter = ?',
      whereArgs: [versionCode, bookSlug, chapter],
      orderBy: 'verse ASC',
    );
    final verses = verseRows
        .map(
          (r) => BibleVerse(
            verse: r['verse'] as int,
            text: r['text'] as String,
            heading: r['heading'] as String?,
          ),
        )
        .toList();

    return ChapterData(
      versionCode: versionCode,
      bookSlug: bookSlug,
      chapter: chapter,
      verses: verses,
      bookName: chapterRows.first['book_name'] as String?,
    );
  }

  Future<Set<String>> listCachedChapterKeys(String versionCode) async {
    final rows = await _db.query(
      'cached_chapters',
      columns: ['book_slug', 'chapter'],
      where: 'version_code = ?',
      whereArgs: [versionCode],
    );
    return rows.map((r) => '${r['book_slug']}:${r['chapter']}').toSet();
  }

  Future<int> countCachedChapters(String versionCode) async {
    final result = await _db.rawQuery(
      'SELECT COUNT(*) FROM cached_chapters WHERE version_code = ?',
      [versionCode],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  Future<void> deleteVersionCache(String versionCode) async {
    await _db.transaction((txn) async {
      await txn.delete(
        'cached_verses',
        where: 'version_code = ?',
        whereArgs: [versionCode],
      );
      await txn.delete(
        'cached_chapters',
        where: 'version_code = ?',
        whereArgs: [versionCode],
      );
      await txn.delete(
        'cached_books',
        where: 'version_code = ?',
        whereArgs: [versionCode],
      );
    });
  }

  Future<bool> toggleBookmark(Bookmark bookmark) async {
    final deleted = await _db.delete(
      'bookmarks',
      where: 'version_code = ? AND book_slug = ? AND chapter = ? AND verse = ?',
      whereArgs: [
        bookmark.versionCode,
        bookmark.bookSlug,
        bookmark.chapter,
        bookmark.verse,
      ],
    );
    if (deleted > 0) return false;

    await _db.insert(
      'bookmarks',
      {
        'version_code': bookmark.versionCode,
        'book_slug': bookmark.bookSlug,
        'chapter': bookmark.chapter,
        'verse': bookmark.verse,
        'snippet': bookmark.snippet,
        'created_at': bookmark.createdAt.toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<List<Bookmark>> listBookmarks() async {
    final rows = await _db.query(
      'bookmarks',
      orderBy: 'created_at DESC',
    );
    return rows
        .map(
          (r) => Bookmark(
            versionCode: r['version_code'] as String,
            bookSlug: r['book_slug'] as String,
            chapter: r['chapter'] as int,
            verse: r['verse'] as int,
            snippet: r['snippet'] as String,
            createdAt: DateTime.parse(r['created_at'] as String),
          ),
        )
        .toList();
  }

  Future<bool> isBookmarked(
    String versionCode,
    String bookSlug,
    int chapter,
    int verse,
  ) async {
    final rows = await _db.query(
      'bookmarks',
      columns: ['verse'],
      where: 'version_code = ? AND book_slug = ? AND chapter = ? AND verse = ?',
      whereArgs: [versionCode, bookSlug, chapter, verse],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> saveAiHistory(AiAnswer answer) async {
    await _db.insert('ai_history', {
      'query': answer.query,
      'answer': answer.answer,
      'citations_json':
          jsonEncode(answer.citations.map((c) => c.toJson()).toList()),
      'related_entities_json':
          jsonEncode(answer.relatedEntities.map((e) => e.toJson()).toList()),
      'created_at': answer.createdAt.toUtc().toIso8601String(),
    });
  }

  Future<List<AiAnswer>> listAiHistory({int limit = 20}) async {
    final rows = await _db.query(
      'ai_history',
      orderBy: 'created_at DESC, id DESC',
      limit: limit,
    );
    return rows
        .map(
          (r) => AiAnswer(
            query: r['query'] as String,
            answer: r['answer'] as String,
            citations: (jsonDecode(r['citations_json'] as String)
                    as List<dynamic>)
                .map((e) => AiCitation.fromJson(e as Map<String, dynamic>))
                .toList(),
            relatedEntities:
                (jsonDecode(r['related_entities_json'] as String)
                        as List<dynamic>)
                    .map(
                      (e) => RelatedEntity.fromJson(e as Map<String, dynamic>),
                    )
                    .toList(),
            createdAt: DateTime.parse(r['created_at'] as String),
          ),
        )
        .toList();
  }

  Future<void> close() => _db.close();
}
