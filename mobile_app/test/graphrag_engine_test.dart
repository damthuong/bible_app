import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/graphrag_engine.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Uint8List _quantizeUnitVec(List<double> raw) {
  final vec = List<double>.filled(768, 0.0);
  for (var i = 0; i < raw.length && i < 768; i++) {
    vec[i] = raw[i];
  }
  var normSq = 0.0;
  for (final v in vec) {
    normSq += v * v;
  }
  final norm = math.sqrt(normSq);
  final out = Int8List(768);
  if (norm > 0) {
    for (var i = 0; i < 768; i++) {
      out[i] = ((vec[i] / norm) * 127.0).round().clamp(-127, 127);
    }
  }
  return Uint8List.sublistView(out);
}

Future<void> _createSampleKnowledgeDb(
  String dbPath, {
  String schemaVersion = '1',
  String bibleVersion = 'VI1934',
}) async {
  final db = await databaseFactory.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(
      version: 1,
      singleInstance: false,
    ),
  );

  try {
    await db.execute('''
      CREATE TABLE meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');
    await db.execute('''
      CREATE TABLE books (
        id INTEGER PRIMARY KEY,
        slug TEXT NOT NULL UNIQUE,
        name TEXT NOT NULL,
        testament TEXT NOT NULL,
        chapter_count INTEGER NOT NULL
      );
    ''');
    await db.execute('''
      CREATE TABLE passages (
        id INTEGER PRIMARY KEY,
        book_slug TEXT NOT NULL,
        chapter INTEGER NOT NULL,
        start_verse INTEGER NOT NULL,
        end_verse INTEGER NOT NULL,
        title TEXT,
        summary TEXT
      );
    ''');
    await db.execute('''
      CREATE TABLE verses (
        id INTEGER PRIMARY KEY,
        book_slug TEXT NOT NULL,
        chapter INTEGER NOT NULL,
        verse INTEGER NOT NULL,
        passage_id INTEGER,
        text TEXT NOT NULL
      );
    ''');
    await db.execute('''
      CREATE VIRTUAL TABLE verses_fts USING fts5(
        verse_id UNINDEXED,
        book_slug UNINDEXED,
        chapter UNINDEXED,
        verse UNINDEXED,
        text,
        text_ascii
      );
    ''');
    await db.execute('''
      CREATE TABLE entities (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        canonical_name TEXT NOT NULL,
        type TEXT NOT NULL,
        description TEXT
      );
    ''');
    await db.execute('''
      CREATE TABLE entity_aliases (
        alias TEXT NOT NULL,
        entity_id INTEGER NOT NULL
      );
    ''');
    await db.execute('''
      CREATE TABLE relations (
        id INTEGER PRIMARY KEY,
        source_entity_id INTEGER NOT NULL,
        target_entity_id INTEGER NOT NULL,
        relation_type TEXT NOT NULL,
        description TEXT,
        weight REAL NOT NULL
      );
    ''');
    await db.execute('''
      CREATE TABLE entity_passages (
        entity_id INTEGER NOT NULL,
        passage_id INTEGER NOT NULL,
        relevance REAL NOT NULL
      );
    ''');
    await db.execute('''
      CREATE TABLE cross_references (
        id INTEGER PRIMARY KEY,
        from_verse_id INTEGER NOT NULL,
        to_book_slug TEXT NOT NULL,
        to_chapter INTEGER NOT NULL,
        to_verse_start INTEGER NOT NULL,
        to_verse_end INTEGER NOT NULL,
        source TEXT NOT NULL
      );
    ''');
    await db.execute('''
      CREATE TABLE passage_embeddings (
        passage_id INTEGER PRIMARY KEY,
        vec BLOB NOT NULL
      );
    ''');
    await db.execute('''
      CREATE TABLE entity_embeddings (
        entity_id INTEGER PRIMARY KEY,
        vec BLOB NOT NULL
      );
    ''');

    final metaRows = <String, String>{
      'schema_version': schemaVersion,
      'bible_version': bibleVersion,
      'embedding_model': 'gemini-embedding-001',
      'embedding_dim': '768',
      'verse_count': '4',
      'entity_count': '3',
    };
    for (final entry in metaRows.entries) {
      await db.insert('meta', {'key': entry.key, 'value': entry.value});
    }

    await db.insert('books', {
      'id': 1,
      'slug': 'sa',
      'name': 'Sáng-thế Ký',
      'testament': 'OT',
      'chapter_count': 50,
    });
    await db.insert('books', {
      'id': 43,
      'slug': 'gi',
      'name': 'Giăng',
      'testament': 'NT',
      'chapter_count': 21,
    });
    await db.insert('books', {
      'id': 19,
      'slug': 'th',
      'name': 'Thi-thiên',
      'testament': 'OT',
      'chapter_count': 150,
    });

    // Passage 1: Vector match (sa 1:1-2)
    await db.insert('passages', {
      'id': 1,
      'book_slug': 'sa',
      'chapter': 1,
      'start_verse': 1,
      'end_verse': 2,
      'title': 'Sự sáng tạo ban đầu',
      'summary': 'Đức Chúa Trời dựng nên trời đất.',
    });
    // Passage 2: Cross-referenced from sa 1:1 (gi 1:1)
    await db.insert('passages', {
      'id': 2,
      'book_slug': 'gi',
      'chapter': 1,
      'start_verse': 1,
      'end_verse': 1,
      'title': 'Ngôi Lời từ ban đầu',
      'summary': 'Ban đầu có Ngôi Lời.',
    });
    // Passage 3: Linked via 1-hop Knowledge Graph (th 23:1)
    await db.insert('passages', {
      'id': 3,
      'book_slug': 'th',
      'chapter': 23,
      'start_verse': 1,
      'end_verse': 1,
      'title': 'Đấng chăn giữ',
      'summary': 'Đức Giê-hô-va là Đấng chăn giữ tôi.',
    });
    // Passage 4: Matched via unaccented FTS5 (sa 1:3)
    await db.insert('passages', {
      'id': 4,
      'book_slug': 'sa',
      'chapter': 1,
      'start_verse': 3,
      'end_verse': 3,
      'title': 'Sự sáng được tạo nên',
      'summary': 'Đức Chúa Trời phán phải có sự sáng.',
    });

    final verses = [
      {
        'id': 1,
        'book_slug': 'sa',
        'chapter': 1,
        'verse': 1,
        'passage_id': 1,
        'text': 'Ban đầu Đức Chúa Trời dựng nên trời đất.',
      },
      {
        'id': 2,
        'book_slug': 'sa',
        'chapter': 1,
        'verse': 2,
        'passage_id': 1,
        'text': 'Vả, đất là vô-hình và trống-không.',
      },
      {
        'id': 3,
        'book_slug': 'gi',
        'chapter': 1,
        'verse': 1,
        'passage_id': 2,
        'text': 'Ban đầu có Ngôi Lời, Ngôi Lời ở cùng Đức Chúa Trời.',
      },
      {
        'id': 4,
        'book_slug': 'th',
        'chapter': 23,
        'verse': 1,
        'passage_id': 3,
        'text': 'Đức Giê-hô-va là Đấng chăn-giữ tôi: tôi sẽ chẳng thiếu-thốn gì.',
      },
      {
        'id': 5,
        'book_slug': 'sa',
        'chapter': 1,
        'verse': 3,
        'passage_id': 4,
        'text': 'Đức Chúa Trời phán rằng: Phải có sự sáng; thì có sự sáng.',
      },
    ];
    for (final v in verses) {
      await db.insert('verses', v);
      await db.insert('verses_fts', {
        'verse_id': v['id'],
        'book_slug': v['book_slug'],
        'chapter': v['chapter'],
        'verse': v['verse'],
        'text': v['text'],
        'text_ascii': stripVietnamese(v['text'] as String),
      });
    }

    // Entities + 1-hop relation: Entity 1 (Đức Chúa Trời) -> Entity 2 (Đức Giê-hô-va) -> Passage 3
    await db.insert('entities', {
      'id': 1,
      'name': 'Đức Chúa Trời',
      'canonical_name': 'duc chúa troi',
      'type': 'Deity',
      'description': 'Đấng Tạo Hóa dựng nên trời đất.',
    });
    await db.insert('entities', {
      'id': 2,
      'name': 'Đức Giê-hô-va',
      'canonical_name': 'duc gie ho va',
      'type': 'Deity',
      'description': 'Đấng chăn giữ dân sự.',
    });
    await db.insert('entities', {
      'id': 3,
      'name': 'Ngôi Lời',
      'canonical_name': 'ngoi loi',
      'type': 'Concept',
      'description': 'Ngôi Lời từ ban đầu.',
    });

    await db.insert('entity_aliases', {
      'alias': 'Chúa Tạo Hóa',
      'entity_id': 1,
    });
    await db.insert('relations', {
      'id': 1,
      'source_entity_id': 1,
      'target_entity_id': 2,
      'relation_type': 'SAME_AS',
      'description': 'Danh xưng giao ước của Đức Chúa Trời',
      'weight': 0.95,
    });

    await db.insert('entity_passages', {
      'entity_id': 1,
      'passage_id': 1,
      'relevance': 1.0,
    });
    await db.insert('entity_passages', {
      'entity_id': 2,
      'passage_id': 3,
      'relevance': 0.9,
    });

    // Cross reference: sa 1:1 -> gi 1:1
    await db.insert('cross_references', {
      'id': 1,
      'from_verse_id': 1,
      'to_book_slug': 'gi',
      'to_chapter': 1,
      'to_verse_start': 1,
      'to_verse_end': 1,
      'source': 'TSK',
    });

    // Embeddings: queryVec will be [1, 0, ...]
    await db.insert('passage_embeddings', {
      'passage_id': 1,
      'vec': _quantizeUnitVec([1.0, 0.0, 0.0]),
    });
    await db.insert('passage_embeddings', {
      'passage_id': 2,
      'vec': _quantizeUnitVec([0.0, 1.0, 0.0]),
    });
    await db.insert('passage_embeddings', {
      'passage_id': 3,
      'vec': _quantizeUnitVec([0.0, 0.0, 1.0]),
    });
    await db.insert('passage_embeddings', {
      'passage_id': 4,
      'vec': _quantizeUnitVec([0.2, 0.9, 0.0]),
    });

    await db.insert('entity_embeddings', {
      'entity_id': 1,
      'vec': _quantizeUnitVec([1.0, 0.0, 0.0]),
    });
    await db.insert('entity_embeddings', {
      'entity_id': 2,
      'vec': _quantizeUnitVec([0.0, 1.0, 0.0]),
    });
    await db.insert('entity_embeddings', {
      'entity_id': 3,
      'vec': _quantizeUnitVec([0.0, 0.0, 1.0]),
    });
  } finally {
    await db.close();
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory tempDir;
  late Directory installDir;
  late Directory sourceDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bible_graphrag_test_');
    installDir = Directory(p.join(tempDir.path, 'install'))..createSync();
    sourceDir = Directory(p.join(tempDir.path, 'source'))..createSync();
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('KnowledgePackService', () {
    test('getStatus returns uninstalled when DB does not exist', () async {
      final service = KnowledgePackService(dirProvider: () async => installDir);
      final status = await service.getStatus();

      expect(status.isInstalled, isFalse);
      expect(status.verseCount, 0);
      expect(status.entityCount, 0);
      expect(status.sizeBytes, 0);
    });

    test('importLocalFile installs .db, reads getCanonicalChapter, and deletePack removes it',
        () async {
      final srcDb = p.join(sourceDir.path, 'pack.db');
      await _createSampleKnowledgeDb(srcDb);

      final service = KnowledgePackService(dirProvider: () async => installDir);
      final status = await service.importLocalFile(srcDb);

      expect(status.isInstalled, isTrue);
      expect(status.bibleVersion, 'VI1934');
      expect(status.verseCount, 4);
      expect(status.entityCount, 3);
      expect(status.sizeBytes, greaterThan(0));
      expect(File(status.dbPath).existsSync(), isTrue);

      final chapter = await service.getCanonicalChapter('sa', 1);
      expect(chapter, isNotNull);
      expect(chapter!.bookName, 'Sáng-thế Ký');
      expect(chapter.versionCode, 'VI1934');
      expect(chapter.verses.length, 3);
      expect(chapter.verses.first.verse, 1);
      expect(chapter.verses.first.text, contains('Ban đầu Đức Chúa Trời'));

      await service.deletePack();
      final afterDelete = await service.getStatus();
      expect(afterDelete.isInstalled, isFalse);
      expect(await service.getCanonicalChapter('sa', 1), isNull);
    });

    test('importLocalFile installs .db.gz with SHA-256 and rejects corrupt/wrong schema without overwriting',
        () async {
      final validDbPath = p.join(sourceDir.path, 'valid.db');
      await _createSampleKnowledgeDb(validDbPath, bibleVersion: 'VI1934');

      final rawBytes = File(validDbPath).readAsBytesSync();
      final gzBytes = gzip.encode(rawBytes);
      final gzPath = p.join(sourceDir.path, 'valid.db.gz');
      File(gzPath).writeAsBytesSync(gzBytes);
      final gzSha = sha256.convert(gzBytes).toString();

      final service = KnowledgePackService(dirProvider: () async => installDir);
      final installed = await service.importLocalFile(gzPath, expectedSha256: gzSha);
      expect(installed.isInstalled, isTrue);
      expect(installed.bibleVersion, 'VI1934');

      // 1. Corrupt file must throw and leave valid DB intact
      final corruptPath = p.join(sourceDir.path, 'corrupt.db');
      File(corruptPath).writeAsStringSync('not a sqlite database');
      await expectLater(
        () => service.importLocalFile(corruptPath),
        throwsException,
      );
      expect((await service.getStatus()).isInstalled, isTrue);
      expect((await service.getCanonicalChapter('sa', 1))?.verses.length, 3);

      // 2. Wrong schema_version must throw and leave valid DB intact
      final badSchemaDb = p.join(sourceDir.path, 'bad_schema.db');
      await _createSampleKnowledgeDb(
        badSchemaDb,
        schemaVersion: '2',
        bibleVersion: 'BAD',
      );
      await expectLater(
        () => service.importLocalFile(badSchemaDb),
        throwsException,
      );
      final statusAfterFail = await service.getStatus();
      expect(statusAfterFail.isInstalled, isTrue);
      expect(statusAfterFail.bibleVersion, 'VI1934');

      // 3. Wrong SHA-256 must throw and leave valid DB intact
      await expectLater(
        () => service.importLocalFile(gzPath, expectedSha256: '0' * 64),
        throwsException,
      );
      expect((await service.getStatus()).bibleVersion, 'VI1934');
    });

    test('downloadFromManifest verifies gz_sha256, decompresses, and atomically installs',
        () async {
      final validDbPath = p.join(sourceDir.path, 'dl.db');
      await _createSampleKnowledgeDb(validDbPath, bibleVersion: 'VI1934');
      final gzBytes = gzip.encode(File(validDbPath).readAsBytesSync());
      final gzSha = sha256.convert(gzBytes).toString();

      final mockClient = MockClient.streaming((request, bodyStream) async {
        if (request.url.path.endsWith('/manifest.json')) {
          final manifest = jsonEncode({
            'gz_url': 'https://example.com/bible_knowledge.db.gz',
            'gz_sha256': gzSha,
          });
          final bytes = utf8.encode(manifest);
          return http.StreamedResponse(
            Stream.value(bytes),
            200,
            contentLength: bytes.length,
          );
        }
        if (request.url.path.endsWith('/bible_knowledge.db.gz')) {
          return http.StreamedResponse(
            Stream.value(gzBytes),
            200,
            contentLength: gzBytes.length,
          );
        }
        return http.StreamedResponse(const Stream.empty(), 404);
      });

      final service = KnowledgePackService(
        dirProvider: () async => installDir,
        httpClient: mockClient,
      );

      final progresses = <double>[];
      final status = await service.downloadFromManifest(
        Uri.parse('https://example.com/manifest.json'),
        onProgress: progresses.add,
      );

      expect(status.isInstalled, isTrue);
      expect(status.bibleVersion, 'VI1934');
      expect(progresses, isNotEmpty);
      expect(progresses.last, closeTo(1.0, 0.001));
    });

    test('downloadFromManifest verifies uncompressed sha256 when only sha256 is provided for .db.gz',
        () async {
      final validDbPath = p.join(sourceDir.path, 'dl_only_db_sha.db');
      await _createSampleKnowledgeDb(validDbPath, bibleVersion: 'VI1934');
      final rawBytes = File(validDbPath).readAsBytesSync();
      final dbSha = sha256.convert(rawBytes).toString();
      final gzBytes = gzip.encode(rawBytes);

      final mockClient = MockClient.streaming((request, bodyStream) async {
        if (request.url.path.endsWith('/manifest.json')) {
          final manifest = jsonEncode({
            'gz_url': 'https://example.com/bible_knowledge.db.gz',
            'sha256': dbSha,
          });
          final bytes = utf8.encode(manifest);
          return http.StreamedResponse(
            Stream.value(bytes),
            200,
            contentLength: bytes.length,
          );
        }
        if (request.url.path.endsWith('/bible_knowledge.db.gz')) {
          return http.StreamedResponse(
            Stream.value(gzBytes),
            200,
            contentLength: gzBytes.length,
          );
        }
        return http.StreamedResponse(const Stream.empty(), 404);
      });

      final service = KnowledgePackService(
        dirProvider: () async => installDir,
        httpClient: mockClient,
      );

      final status = await service.downloadFromManifest(
        Uri.parse('https://example.com/manifest.json'),
      );
      expect(status.isInstalled, isTrue);
      expect(status.bibleVersion, 'VI1934');
    });
  });

  group('GraphRagEngine', () {
    test('topKInt8Cosine computes normalized dot product in Isolate.run', () async {
      final rows = <MapEntry<int, Uint8List>>[
        MapEntry(10, _quantizeUnitVec([0.1, 0.9, 0.0])),
        MapEntry(20, _quantizeUnitVec([1.0, 0.0, 0.0])),
        MapEntry(30, _quantizeUnitVec([0.6, 0.8, 0.0])),
      ];

      final top = await GraphRagEngine.topKInt8Cosine([1.0, 0.0, 0.0], rows, 2);
      expect(top.length, 2);
      expect(top[0].key, 20);
      expect(top[1].key, 30);
      expect(top[0].value, greaterThan(top[1].value));
    });

    test('retrieveLocalContext fuses Vector + 1-hop KG + unaccented FTS5 + Cross-Reference branches via RRF',
        () async {
      final dbPath = p.join(tempDir.path, 'graphrag.db');
      await _createSampleKnowledgeDb(dbPath);

      final engine = GraphRagEngine();
      final queryVec = List<double>.filled(768, 0.0)..[0] = 1.0;

      // Query uses unaccented Vietnamese ("su sang") and entity alias ("Chua Tao Hoa")
      final ctx = await engine.retrieveLocalContext(
        dbPath: dbPath,
        query: 'Chua Tao Hoa va su sang',
        queryVec: queryVec,
        topPassages: 4,
      );

      final passageIds = ctx.passages.map((e) => e.passageId).toSet();
      // Passage 1: vector + entity 1; Passage 2: cross-ref from sa 1:1;
      // Passage 3: 1-hop KG relation (entity 1 -> entity 2 -> passage 3);
      // Passage 4: unaccented FTS5 ("su sang").
      expect(passageIds, containsAll(<int>[1, 2, 3, 4]));
      expect(ctx.entities.map((e) => e.name), containsAll(<String>['Đức Chúa Trời', 'Đức Giê-hô-va']));
      expect(ctx.formattedContext, contains('Sáng-thế Ký'));
      expect(ctx.formattedContext, contains('Đức Chúa Trời'));
    });

    test('searchAndAnswer drops hallucinated citations and enriches valid citations from SQLite',
        () async {
      final dbPath = p.join(tempDir.path, 'grounding.db');
      await _createSampleKnowledgeDb(dbPath);

      final engine = GraphRagEngine();
      final answer = await engine.searchAndAnswer(
        dbPath: dbPath,
        query: 'Ban đầu Đức Chúa Trời làm gì?',
        apiKey: 'test-key',
        embedQuery: (q, key) async => List<double>.filled(768, 0.0)..[0] = 1.0,
        answerWithContext: (q, contextBlock, key) async {
          return AiAnswer(
            query: q,
            answer: 'Đức Chúa Trời dựng nên trời đất.',
            citations: const [
              AiCitation(
                bookSlug: 'sa',
                chapter: 1,
                verseStart: 1,
                verseEnd: 999,
                reason: 'Câu gốc về sáng tạo',
              ),
              AiCitation(
                bookSlug: 'sa',
                chapter: 999,
                verseStart: 1,
                verseEnd: 1,
                reason: 'Hallucinated chapter',
              ),
              AiCitation(
                bookSlug: 'unknown',
                chapter: 1,
                verseStart: 1,
                verseEnd: 1,
                reason: 'Hallucinated book',
              ),
              AiCitation(
                bookSlug: 'sa',
                chapter: 1,
                verseStart: 50,
                verseEnd: 55,
                reason: 'Out-of-range verse',
              ),
            ],
            relatedEntities: const [
              RelatedEntity(
                name: 'Đức Chúa Trời',
                type: 'Deity',
                description: 'Đấng Tạo Hóa',
              ),
            ],
            createdAt: DateTime.utc(2026, 12, 31, 6, 0, 0),
          );
        },
      );

      expect(answer.citations.length, 1);
      final grounded = answer.citations.first;
      expect(grounded.bookSlug, 'sa');
      expect(grounded.chapter, 1);
      expect(grounded.verseStart, 1);
      expect(grounded.verseEnd, 3);
      expect(grounded.bookName, 'Sáng-thế Ký');
      expect(grounded.verseText, contains('Ban đầu Đức Chúa Trời dựng nên trời đất.'));
      expect(grounded.verseText, contains('Vả, đất là vô-hình và trống-không.'));
    });

    test('retrieveLocalContext handles NULL title/summary/description and NULL verses.passage_id',
        () async {
      final dbPath = p.join(tempDir.path, 'nullable.db');
      await _createSampleKnowledgeDb(dbPath);
      final db = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      try {
        await db.rawUpdate('UPDATE passages SET title = NULL, summary = NULL');
        await db.rawUpdate('UPDATE entities SET description = NULL');
        await db.rawUpdate('UPDATE relations SET description = NULL');
        await db.insert('verses', {
          'id': 99,
          'book_slug': 'sa',
          'chapter': 1,
          'verse': 4,
          'passage_id': null,
          'text': 'Đức Chúa Trời thấy sự sáng là tốt-lành.',
        });
        await db.insert('verses_fts', {
          'verse_id': 99,
          'book_slug': 'sa',
          'chapter': 1,
          'verse': 4,
          'text': 'Đức Chúa Trời thấy sự sáng là tốt-lành.',
          'text_ascii': 'Duc Chua Troi thay su sang la tot-lanh.',
        });
      } finally {
        await db.close();
      }

      final engine = GraphRagEngine();
      final queryVec = List<double>.filled(768, 0.0)..[0] = 1.0;
      final ctx = await engine.retrieveLocalContext(
        dbPath: dbPath,
        query: 'su sang tot lanh',
        queryVec: queryVec,
      );

      expect(ctx.passages, isNotEmpty);
      expect(ctx.passages.every((p) => p.title == '' && p.summary == ''), isTrue);
      expect(ctx.entities.every((e) => e.description == ''), isTrue);
    });
  });
}
