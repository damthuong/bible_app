import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../models/bible_models.dart';

typedef EmbedQueryFn = Future<List<double>> Function(String query);
typedef AnswerWithContextFn = Future<AiAnswer> Function(
  String query,
  String contextBlock,
);

typedef _LegacyEmbedQueryFn = Future<List<double>> Function(
  String query,
  String apiKey,
);
typedef _LegacyAnswerWithContextFn = Future<AiAnswer> Function(
  String query,
  String contextBlock,
  String apiKey,
);

@immutable
class RetrievedPassage {
  const RetrievedPassage({
    required this.passageId,
    required this.bookSlug,
    required this.bookName,
    required this.chapter,
    required this.startVerse,
    required this.endVerse,
    required this.title,
    required this.summary,
    required this.verses,
    required this.score,
  });

  final int passageId;
  final String bookSlug;
  final String bookName;
  final int chapter;
  final int startVerse;
  final int endVerse;
  final String title;
  final String summary;
  final List<BibleVerse> verses;
  final double score;
}

@immutable
class RetrievedContext {
  const RetrievedContext({
    required this.passages,
    required this.entities,
    required this.formattedContext,
  });

  final List<RetrievedPassage> passages;
  final List<RelatedEntity> entities;
  final String formattedContext;
}

class GraphRagEngine {
  static const int _rrfK = 60;

  static Future<List<MapEntry<int, double>>> topKInt8Cosine(
    List<double> queryVec,
    List<MapEntry<int, Uint8List>> rows,
    int k,
  ) {
    if (queryVec.isEmpty || rows.isEmpty || k <= 0) {
      return Future.value(const []);
    }

    final queryCopy = Float64List.fromList(queryVec);
    final rowPairs = <(int, Uint8List)>[
      for (final entry in rows) (entry.key, entry.value),
    ];

    return Isolate.run(() {
      var normSq = 0.0;
      for (var i = 0; i < queryCopy.length; i++) {
        final v = queryCopy[i];
        normSq += v * v;
      }
      final norm = math.sqrt(normSq);
      if (norm == 0.0) return <MapEntry<int, double>>[];

      final normalizedQuery = Float64List(queryCopy.length);
      for (var i = 0; i < queryCopy.length; i++) {
        normalizedQuery[i] = queryCopy[i] / norm;
      }

      final scored = <MapEntry<int, double>>[];
      for (final (id, blob) in rowPairs) {
        final vec = Int8List.sublistView(blob);
        final len = math.min(normalizedQuery.length, vec.length);
        var dot = 0.0;
        for (var i = 0; i < len; i++) {
          dot += normalizedQuery[i] * (vec[i] / 127.0);
        }
        scored.add(MapEntry(id, dot));
      }

      scored.sort((a, b) => b.value.compareTo(a.value));
      return scored.length <= k ? scored : scored.sublist(0, k);
    });
  }

  Future<RetrievedContext> retrieveLocalContext({
    required String dbPath,
    required String query,
    required List<double> queryVec,
    int topPassages = 8,
  }) async {
    final db = await openDatabase(dbPath, readOnly: true, singleInstance: false);
    try {
      // 1. Vector similarity on passage_embeddings (top 15)
      final passageVecRows = await db.query(
        'passage_embeddings',
        columns: ['passage_id', 'vec'],
      );
      final topPassageVec = await topKInt8Cosine(
        queryVec,
        [
          for (final r in passageVecRows)
            MapEntry(r['passage_id'] as int, r['vec'] as Uint8List),
        ],
        15,
      );
      final vectorBranch = [for (final e in topPassageVec) e.key];

      // 2. Knowledge Graph: entity_embeddings + entity_aliases -> 1-hop relations -> entity_passages
      final kgResult = await _retrieveKnowledgeGraphBranch(
        db,
        query: query,
        queryVec: queryVec,
      );

      // 3. FTS5 search on verses_fts (accented & stripVietnamese unaccented -> top 10 passages)
      final ftsBranch = await _retrieveFtsBranch(db, query);

      // 4. Cross-references from top 5 preliminary passages
      final prelimScores = <int, double>{};
      _accumulateRrf(prelimScores, vectorBranch);
      _accumulateRrf(prelimScores, kgResult.passageIds);
      _accumulateRrf(prelimScores, ftsBranch);
      final prelimTop5 = _sortedKeys(prelimScores).take(5).toList();
      final crossRefBranch = await _retrieveCrossRefBranch(db, prelimTop5);

      // Reciprocal Rank Fusion across all 4 branches
      final fusedScores = <int, double>{};
      _accumulateRrf(fusedScores, vectorBranch);
      _accumulateRrf(fusedScores, kgResult.passageIds);
      _accumulateRrf(fusedScores, ftsBranch);
      _accumulateRrf(fusedScores, crossRefBranch);

      final rankedIds = _sortedKeys(fusedScores).take(topPassages).toList();
      final passages = await _loadPassages(db, rankedIds, fusedScores);
      final formattedContext = _formatVietnameseContext(
        passages,
        kgResult.entities,
        kgResult.relationNotes,
      );

      return RetrievedContext(
        passages: passages,
        entities: kgResult.entities,
        formattedContext: formattedContext,
      );
    } finally {
      await db.close();
    }
  }

  Future<AiAnswer> searchAndAnswer({
    required String dbPath,
    required String query,
    String apiKey = '',
    required Function embedQuery,
    required Function answerWithContext,
  }) async {
    final List<double> queryVec;
    if (embedQuery is EmbedQueryFn) {
      queryVec = await embedQuery(query);
    } else if (embedQuery is _LegacyEmbedQueryFn) {
      queryVec = await embedQuery(query, apiKey);
    } else {
      throw ArgumentError.value(
        embedQuery,
        'embedQuery',
        'Expected EmbedQueryFn',
      );
    }

    final context = await retrieveLocalContext(
      dbPath: dbPath,
      query: query,
      queryVec: queryVec,
    );

    final AiAnswer rawAnswer;
    if (answerWithContext is AnswerWithContextFn) {
      rawAnswer = await answerWithContext(query, context.formattedContext);
    } else if (answerWithContext is _LegacyAnswerWithContextFn) {
      rawAnswer =
          await answerWithContext(query, context.formattedContext, apiKey);
    } else {
      throw ArgumentError.value(
        answerWithContext,
        'answerWithContext',
        'Expected AnswerWithContextFn',
      );
    }

    final groundedCitations =
        await _groundCitations(dbPath, rawAnswer.citations);

    return rawAnswer.copyWith(
      citations: groundedCitations,
      relatedEntities: rawAnswer.relatedEntities.isNotEmpty
          ? rawAnswer.relatedEntities
          : context.entities,
    );
  }

  Future<({
    List<int> passageIds,
    List<RelatedEntity> entities,
    List<String> relationNotes,
  })> _retrieveKnowledgeGraphBranch(
    Database db, {
    required String query,
    required List<double> queryVec,
  }) async {
    final entityVecRows = await db.query(
      'entity_embeddings',
      columns: ['entity_id', 'vec'],
    );
    final topEntityVec = await topKInt8Cosine(
      queryVec,
      [
        for (final r in entityVecRows)
          MapEntry(r['entity_id'] as int, r['vec'] as Uint8List),
      ],
      8,
    );

    final normalizedQuery = stripVietnamese(query).toLowerCase();
    final seedIds = <int>{};

    // Keyword match against entity_aliases and entities
    final aliasRows = await db.query(
      'entity_aliases',
      columns: ['alias', 'entity_id'],
    );
    for (final row in aliasRows) {
      final aliasNorm = stripVietnamese(row['alias'] as String).toLowerCase();
      if (aliasNorm.length >= 2 && normalizedQuery.contains(aliasNorm)) {
        seedIds.add(row['entity_id'] as int);
      }
    }

    final allEntityRows = await db.query(
      'entities',
      columns: ['id', 'name', 'canonical_name', 'type', 'description'],
    );
    final entityById = <int, Map<String, Object?>>{
      for (final row in allEntityRows) row['id'] as int: row,
    };

    for (final row in allEntityRows) {
      final nameNorm = stripVietnamese(row['name'] as String).toLowerCase();
      final canonNorm =
          stripVietnamese(row['canonical_name'] as String).toLowerCase();
      if ((nameNorm.length >= 2 && normalizedQuery.contains(nameNorm)) ||
          (canonNorm.length >= 2 && normalizedQuery.contains(canonNorm))) {
        seedIds.add(row['id'] as int);
      }
    }

    for (final entry in topEntityVec) {
      if (seedIds.length >= 8) break;
      seedIds.add(entry.key);
    }

    if (seedIds.isEmpty) {
      return (passageIds: const <int>[], entities: const <RelatedEntity>[], relationNotes: const <String>[]);
    }

    // 1-hop expansion via relations
    final seedList = seedIds.toList();
    final placeholders = List.filled(seedList.length, '?').join(',');
    final relRows = await db.rawQuery(
      '''
      SELECT source_entity_id, target_entity_id, relation_type, description, weight
      FROM relations
      WHERE source_entity_id IN ($placeholders)
         OR target_entity_id IN ($placeholders)
      ORDER BY weight DESC
      LIMIT 24
      ''',
      [...seedList, ...seedList],
    );

    final expandedIds = <int>{...seedIds};
    final relationNotes = <String>[];
    for (final row in relRows) {
      final srcId = row['source_entity_id'] as int;
      final dstId = row['target_entity_id'] as int;
      expandedIds.add(srcId);
      expandedIds.add(dstId);
      final srcName = entityById[srcId]?['name'] as String?;
      final dstName = entityById[dstId]?['name'] as String?;
      final relType = (row['relation_type'] as String?) ?? '';
      final relDesc = (row['description'] as String?) ?? '';
      if (srcName != null && dstName != null) {
        final detail = relDesc.isEmpty ? relType : '$relType: $relDesc';
        relationNotes.add('$srcName --[$detail]--> $dstName');
      }
    }

    final expandedList = expandedIds.toList();
    final expPlaceholders = List.filled(expandedList.length, '?').join(',');
    final epRows = await db.rawQuery(
      '''
      SELECT passage_id, MAX(relevance) AS max_rel
      FROM entity_passages
      WHERE entity_id IN ($expPlaceholders)
      GROUP BY passage_id
      ORDER BY max_rel DESC
      LIMIT 20
      ''',
      expandedList,
    );

    final relatedEntities = <RelatedEntity>[];
    for (final id in expandedList.take(10)) {
      final row = entityById[id];
      if (row == null) continue;
      relatedEntities.add(
        RelatedEntity(
          name: (row['name'] as String?) ?? '',
          type: (row['type'] as String?) ?? '',
          description: (row['description'] as String?) ?? '',
        ),
      );
    }

    return (
      passageIds: [for (final r in epRows) r['passage_id'] as int],
      entities: relatedEntities,
      relationNotes: relationNotes,
    );
  }

  Future<List<int>> _retrieveFtsBranch(Database db, String query) async {
    final accentedMatch = _buildFtsQuery(query);
    final asciiMatch = _buildFtsQuery(stripVietnamese(query));
    final seen = <int>{};
    final result = <int>[];

    for (final matchExpr in {
      if (accentedMatch.isNotEmpty) accentedMatch,
      if (asciiMatch.isNotEmpty) asciiMatch,
    }) {
      try {
        final rows = await db.rawQuery(
          '''
          SELECT v.passage_id, MIN(bm25(verses_fts)) AS rank_score
          FROM verses_fts f
          JOIN verses v ON v.id = f.verse_id
          WHERE verses_fts MATCH ? AND v.passage_id IS NOT NULL
          GROUP BY v.passage_id
          ORDER BY rank_score ASC
          LIMIT 10
          ''',
          [matchExpr],
        );
        for (final row in rows) {
          final pid = row['passage_id'] as int?;
          if (pid != null && seen.add(pid)) {
            result.add(pid);
            if (result.length >= 10) return result;
          }
        }
      } catch (_) {
        // Ignore malformed FTS edge cases gracefully
      }
    }
    return result;
  }

  Future<List<int>> _retrieveCrossRefBranch(
    Database db,
    List<int> sourcePassageIds,
  ) async {
    if (sourcePassageIds.isEmpty) return const [];

    final pPlaceholders = List.filled(sourcePassageIds.length, '?').join(',');
    final verseRows = await db.rawQuery(
      'SELECT id FROM verses WHERE passage_id IN ($pPlaceholders)',
      sourcePassageIds,
    );
    if (verseRows.isEmpty) return const [];

    final verseIds = [for (final r in verseRows) r['id'] as int];
    final vPlaceholders = List.filled(verseIds.length, '?').join(',');
    final xrefRows = await db.rawQuery(
      '''
      SELECT to_book_slug, to_chapter, to_verse_start, to_verse_end
      FROM cross_references
      WHERE from_verse_id IN ($vPlaceholders)
      ''',
      verseIds,
    );
    if (xrefRows.isEmpty) return const [];

    final sourceSet = sourcePassageIds.toSet();
    final seen = <int>{};
    final targets = <int>[];

    for (final xref in xrefRows) {
      final rows = await db.rawQuery(
        '''
        SELECT DISTINCT passage_id
        FROM verses
        WHERE book_slug = ? AND chapter = ? AND verse BETWEEN ? AND ?
          AND passage_id IS NOT NULL
        ORDER BY verse ASC
        ''',
        [
          xref['to_book_slug'],
          xref['to_chapter'],
          xref['to_verse_start'],
          xref['to_verse_end'],
        ],
      );
      for (final row in rows) {
        final pid = row['passage_id'] as int?;
        if (pid != null && !sourceSet.contains(pid) && seen.add(pid)) {
          targets.add(pid);
        }
      }
    }
    return targets;
  }

  Future<List<RetrievedPassage>> _loadPassages(
    Database db,
    List<int> passageIds,
    Map<int, double> scores,
  ) async {
    if (passageIds.isEmpty) return const [];

    final placeholders = List.filled(passageIds.length, '?').join(',');
    final passageRows = await db.rawQuery(
      '''
      SELECT p.id, p.book_slug, b.name AS book_name, p.chapter,
             p.start_verse, p.end_verse, p.title, p.summary
      FROM passages p
      JOIN books b ON b.slug = p.book_slug
      WHERE p.id IN ($placeholders)
      ''',
      passageIds,
    );
    final passageById = <int, Map<String, Object?>>{
      for (final r in passageRows) r['id'] as int: r,
    };

    final verseRows = await db.rawQuery(
      '''
      SELECT passage_id, verse, text
      FROM verses
      WHERE passage_id IN ($placeholders)
      ORDER BY chapter ASC, verse ASC
      ''',
      passageIds,
    );
    final versesByPassage = <int, List<BibleVerse>>{};
    for (final r in verseRows) {
      final pid = r['passage_id'] as int?;
      if (pid == null) continue;
      versesByPassage.putIfAbsent(pid, () => []).add(
            BibleVerse(
              verse: r['verse'] as int,
              text: r['text'] as String,
            ),
          );
    }

    final result = <RetrievedPassage>[];
    for (final pid in passageIds) {
      final row = passageById[pid];
      if (row == null) continue;
      result.add(
        RetrievedPassage(
          passageId: pid,
          bookSlug: row['book_slug'] as String,
          bookName: row['book_name'] as String,
          chapter: row['chapter'] as int,
          startVerse: row['start_verse'] as int,
          endVerse: row['end_verse'] as int,
          title: (row['title'] as String?) ?? '',
          summary: (row['summary'] as String?) ?? '',
          verses: versesByPassage[pid] ?? const [],
          score: scores[pid] ?? 0.0,
        ),
      );
    }
    return result;
  }

  Future<List<AiCitation>> _groundCitations(
    String dbPath,
    List<AiCitation> citations,
  ) async {
    if (citations.isEmpty) return const [];

    final db = await openDatabase(dbPath, readOnly: true, singleInstance: false);
    try {
      final grounded = <AiCitation>[];
      for (final citation in citations) {
        if (citation.chapter < 1 ||
            citation.verseStart < 1 ||
            citation.verseEnd < citation.verseStart) {
          continue;
        }

        final bookRows = await db.query(
          'books',
          columns: ['name'],
          where: 'slug = ?',
          whereArgs: [citation.bookSlug],
          limit: 1,
        );
        if (bookRows.isEmpty) continue;
        final bookName = bookRows.first['name'] as String;

        final verseRows = await db.query(
          'verses',
          columns: ['verse', 'text'],
          where: 'book_slug = ? AND chapter = ? AND verse BETWEEN ? AND ?',
          whereArgs: [
            citation.bookSlug,
            citation.chapter,
            citation.verseStart,
            citation.verseEnd,
          ],
          orderBy: 'verse ASC',
        );
        if (verseRows.isEmpty) continue;

        final verseText =
            verseRows.map((r) => r['text'] as String).join(' ');
        final clampedStart = verseRows.first['verse'] as int;
        final clampedEnd = verseRows.last['verse'] as int;
        grounded.add(
          citation.copyWith(
            verseStart: clampedStart,
            verseEnd: clampedEnd,
            bookName: bookName,
            verseText: verseText,
          ),
        );
      }
      return grounded;
    } finally {
      await db.close();
    }
  }

  void _accumulateRrf(Map<int, double> scores, List<int> rankedIds) {
    for (var i = 0; i < rankedIds.length; i++) {
      final id = rankedIds[i];
      scores[id] = (scores[id] ?? 0.0) + 1.0 / (_rrfK + i + 1);
    }
  }

  List<int> _sortedKeys(Map<int, double> scores) {
    final entries = scores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return [for (final e in entries) e.key];
  }

  String _buildFtsQuery(String input) {
    final tokens = RegExp(r'[\p{L}\p{N}]+', unicode: true)
        .allMatches(input)
        .map((m) => m.group(0)!)
        .where((t) => t.length >= 2)
        .toList();
    if (tokens.isEmpty) return '';
    return tokens.map((t) => '"$t"').join(' OR ');
  }

  String _formatVietnameseContext(
    List<RetrievedPassage> passages,
    List<RelatedEntity> entities,
    List<String> relationNotes,
  ) {
    final buf = StringBuffer();
    if (passages.isNotEmpty) {
      buf.writeln('[Đoạn Kinh Thánh liên quan]');
      for (final p in passages) {
        buf.writeln(
          '- ${p.bookName} (${p.bookSlug}) ${p.chapter}:${p.startVerse}-${p.endVerse} — ${p.title}',
        );
        for (final v in p.verses) {
          buf.writeln('  [${v.verse}] ${v.text}');
        }
      }
    }
    if (entities.isNotEmpty) {
      buf.writeln('\n[Thực thể liên quan]');
      for (final e in entities) {
        buf.writeln('- ${e.name} (${e.type}): ${e.description}');
      }
    }
    if (relationNotes.isNotEmpty) {
      buf.writeln('\n[Mối quan hệ]');
      for (final note in relationNotes.take(8)) {
        buf.writeln('- $note');
      }
    }
    return buf.toString().trim();
  }
}
