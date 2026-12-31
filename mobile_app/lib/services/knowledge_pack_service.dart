import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../models/bible_models.dart';

@immutable
class KnowledgePackStatus {
  const KnowledgePackStatus({
    required this.isInstalled,
    required this.dbPath,
    this.bibleVersion,
    this.verseCount = 0,
    this.entityCount = 0,
    this.sizeBytes = 0,
  });

  final bool isInstalled;
  final String dbPath;
  final String? bibleVersion;
  final int verseCount;
  final int entityCount;
  final int sizeBytes;
}

class KnowledgePackService {
  KnowledgePackService({
    Future<Directory> Function()? dirProvider,
    http.Client? httpClient,
  })  : _dirProvider = dirProvider ?? getApplicationDocumentsDirectory,
        _httpClient = httpClient ?? http.Client();

  static const String dbFileName = 'bible_knowledge.db';
  static const String expectedSchemaVersion = '1';
  static const List<String> requiredTables = [
    'meta',
    'books',
    'passages',
    'verses',
    'verses_fts',
    'entities',
    'entity_aliases',
    'relations',
    'entity_passages',
    'cross_references',
    'passage_embeddings',
    'entity_embeddings',
  ];

  final Future<Directory> Function() _dirProvider;
  final http.Client _httpClient;

  Future<String> _getDbPath() async {
    final dir = await _dirProvider();
    return p.join(dir.path, dbFileName);
  }

  Future<Database> _openReadOnly(String path) {
    return openDatabase(
      path,
      readOnly: true,
      singleInstance: false,
    );
  }

  Future<KnowledgePackStatus> getStatus() async {
    final dbPath = await _getDbPath();
    final file = File(dbPath);
    if (!await file.exists()) {
      return KnowledgePackStatus(isInstalled: false, dbPath: dbPath);
    }

    final sizeBytes = await file.length();
    Database? db;
    try {
      db = await _openReadOnly(dbPath);
      final meta = await _readMeta(db);
      final verseCount = int.tryParse(meta['verse_count'] ?? '') ??
          (Sqflite.firstIntValue(
                  await db.rawQuery('SELECT COUNT(*) FROM verses')) ??
              0);
      final entityCount = int.tryParse(meta['entity_count'] ?? '') ??
          (Sqflite.firstIntValue(
                  await db.rawQuery('SELECT COUNT(*) FROM entities')) ??
              0);
      return KnowledgePackStatus(
        isInstalled: true,
        dbPath: dbPath,
        bibleVersion: meta['bible_version'],
        verseCount: verseCount,
        entityCount: entityCount,
        sizeBytes: sizeBytes,
      );
    } catch (_) {
      return KnowledgePackStatus(isInstalled: false, dbPath: dbPath);
    } finally {
      await db?.close();
    }
  }

  Future<KnowledgePackStatus> importLocalFile(
    String sourcePath, {
    String? expectedSha256,
  }) async {
    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) {
      throw FileSystemException('Knowledge pack file not found', sourcePath);
    }

    if (expectedSha256 != null && expectedSha256.trim().isNotEmpty) {
      final actual = await _computeFileSha256(sourceFile);
      if (actual != expectedSha256.trim().toLowerCase()) {
        throw FormatException(
          'SHA-256 mismatch: expected $expectedSha256, got $actual',
        );
      }
    }

    final dir = await _dirProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final finalDbPath = p.join(dir.path, dbFileName);
    final tmpDbPath = p.join(dir.path, '$dbFileName.tmp');

    try {
      if (sourcePath.toLowerCase().endsWith('.gz')) {
        await _decompressGzipFile(sourceFile, File(tmpDbPath));
      } else {
        await sourceFile.copy(tmpDbPath);
      }
      await _validateAndSwap(tmpDbPath, finalDbPath);
      return getStatus();
    } finally {
      await _deleteIfExists(File(tmpDbPath));
    }
  }

  Future<KnowledgePackStatus> downloadFromManifest(
    Uri manifestUri, {
    void Function(double progress)? onProgress,
  }) async {
    final manifestResp = await _httpClient.get(manifestUri);
    if (manifestResp.statusCode != 200) {
      throw HttpException(
        'Failed to fetch manifest (${manifestResp.statusCode})',
        uri: manifestUri,
      );
    }

    final decoded = jsonDecode(manifestResp.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid manifest JSON');
    }

    final rawUrl = (decoded['gz_url'] ??
            decoded['url'] ??
            decoded['download_url'])
        ?.toString();
    if (rawUrl == null || rawUrl.isEmpty) {
      throw const FormatException('Manifest missing download URL');
    }

    final downloadUri = manifestUri.resolve(rawUrl);
    final gzSha256 = decoded['gz_sha256']?.toString().trim().toLowerCase();
    final dbSha256 = decoded['sha256']?.toString().trim().toLowerCase();

    final dir = await _dirProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final finalDbPath = p.join(dir.path, dbFileName);
    final tmpGzPath = p.join(dir.path, '$dbFileName.gz.tmp');
    final tmpDbPath = p.join(dir.path, '$dbFileName.tmp');
    final isGzip = downloadUri.path.toLowerCase().endsWith('.gz') ||
        (gzSha256 != null && gzSha256.isNotEmpty);

    try {
      final request = http.Request('GET', downloadUri);
      final streamed = await _httpClient.send(request);
      if (streamed.statusCode != 200) {
        throw HttpException(
          'Failed to download knowledge pack (${streamed.statusCode})',
          uri: downloadUri,
        );
      }

      final totalBytes = streamed.contentLength ?? 0;
      var receivedBytes = 0;
      final digestSink = _SingleDigestSink();
      final hashInput = sha256.startChunkedConversion(digestSink);
      final downloadTarget = File(isGzip ? tmpGzPath : tmpDbPath);
      final sink = downloadTarget.openWrite();

      try {
        await for (final chunk in streamed.stream) {
          sink.add(chunk);
          hashInput.add(chunk);
          receivedBytes += chunk.length;
          if (onProgress != null && totalBytes > 0) {
            onProgress((receivedBytes / totalBytes).clamp(0.0, 1.0));
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      hashInput.close();
      onProgress?.call(1.0);

      final downloadSha = digestSink.digest.toString().toLowerCase();
      final expectedDownloadSha =
          (gzSha256 != null && gzSha256.isNotEmpty) ? gzSha256 : dbSha256;
      if (expectedDownloadSha != null &&
          expectedDownloadSha.isNotEmpty &&
          downloadSha != expectedDownloadSha) {
        throw FormatException(
          'Downloaded file SHA-256 mismatch: expected $expectedDownloadSha, got $downloadSha',
        );
      }

      if (isGzip) {
        await _decompressGzipFile(downloadTarget, File(tmpDbPath));
        if (gzSha256 != null &&
            gzSha256.isNotEmpty &&
            dbSha256 != null &&
            dbSha256.isNotEmpty &&
            dbSha256 != gzSha256) {
          final actualDbSha = await _computeFileSha256(File(tmpDbPath));
          if (actualDbSha != dbSha256) {
            throw FormatException(
              'Decompressed DB SHA-256 mismatch: expected $dbSha256, got $actualDbSha',
            );
          }
        }
      }

      await _validateAndSwap(tmpDbPath, finalDbPath);
      return getStatus();
    } finally {
      await _deleteIfExists(File(tmpGzPath));
      await _deleteIfExists(File(tmpDbPath));
    }
  }

  Future<void> deletePack() async {
    final dir = await _dirProvider();
    await _deleteIfExists(File(p.join(dir.path, dbFileName)));
    await _deleteIfExists(File(p.join(dir.path, '$dbFileName.tmp')));
    await _deleteIfExists(File(p.join(dir.path, '$dbFileName.gz.tmp')));
  }

  Future<ChapterData?> getCanonicalChapter(String bookSlug, int chapter) async {
    final dbPath = await _getDbPath();
    if (!await File(dbPath).exists()) return null;

    Database? db;
    try {
      db = await _openReadOnly(dbPath);
      final bookRows = await db.query(
        'books',
        columns: ['name'],
        where: 'slug = ?',
        whereArgs: [bookSlug],
        limit: 1,
      );
      if (bookRows.isEmpty) return null;
      final bookName = bookRows.first['name'] as String;

      final verseRows = await db.query(
        'verses',
        columns: ['verse', 'text'],
        where: 'book_slug = ? AND chapter = ?',
        whereArgs: [bookSlug, chapter],
        orderBy: 'verse ASC',
      );
      if (verseRows.isEmpty) return null;

      final meta = await _readMeta(db);
      final versionCode = meta['bible_version'] ?? 'VI1934';

      return ChapterData(
        versionCode: versionCode,
        bookSlug: bookSlug,
        chapter: chapter,
        bookName: bookName,
        verses: verseRows
            .map(
              (r) => BibleVerse(
                verse: r['verse'] as int,
                text: r['text'] as String,
              ),
            )
            .toList(),
      );
    } finally {
      await db?.close();
    }
  }

  Future<void> _validateAndSwap(String tmpDbPath, String finalDbPath) async {
    Database? db;
    try {
      db = await _openReadOnly(tmpDbPath);
      final tableRows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')",
      );
      final existingTables =
          tableRows.map((row) => row['name'] as String).toSet();
      final missingTables =
          requiredTables.where((t) => !existingTables.contains(t)).toList();
      if (missingTables.isNotEmpty) {
        throw FormatException(
          'Knowledge pack missing required tables: ${missingTables.join(', ')}',
        );
      }

      final meta = await _readMeta(db);
      final schemaVersion = meta['schema_version'];
      if (schemaVersion != expectedSchemaVersion) {
        throw FormatException(
          'Unsupported schema_version: $schemaVersion (expected $expectedSchemaVersion)',
        );
      }
    } finally {
      await db?.close();
    }

    await File(tmpDbPath).rename(finalDbPath);
  }

  Future<Map<String, String>> _readMeta(Database db) async {
    final rows = await db.query('meta', columns: ['key', 'value']);
    return {
      for (final row in rows)
        row['key'] as String: row['value'].toString(),
    };
  }

  Future<String> _computeFileSha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  Future<void> _decompressGzipFile(File sourceGz, File targetDb) async {
    final sink = targetDb.openWrite();
    try {
      await sourceGz.openRead().transform(gzip.decoder).pipe(sink);
    } catch (e) {
      await sink.close();
      rethrow;
    }
  }

  Future<void> _deleteIfExists(File file) async {
    if (await file.exists()) {
      await file.delete();
    }
  }
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest {
    final value = _digest;
    if (value == null) {
      throw StateError('SHA-256 digest was not finalized');
    }
    return value;
  }

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}
