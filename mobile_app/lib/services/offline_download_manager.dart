import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';

enum DownloadState {
  idle,
  downloading,
  paused,
  completed,
  error,
}

@immutable
class DownloadProgress {
  const DownloadProgress({
    required this.versionCode,
    required this.completed,
    required this.total,
    required this.state,
    this.currentBookName,
    this.errorMessage,
  });

  final String versionCode;
  final int completed;
  final int total;
  final DownloadState state;
  final String? currentBookName;
  final String? errorMessage;
}

class _ChapterTask {
  const _ChapterTask(this.book, this.chapter);

  final BibleBook book;
  final int chapter;
}

/// Foreground-only resumable offline chapter downloader with polite rate limiting.
class OfflineDownloadManager {
  OfflineDownloadManager({
    required HttlvnClient client,
    required ReaderDb readerDb,
    int maxConcurrent = 1,
    Duration delay = const Duration(milliseconds: 1500),
  })  : _client = client,
        _readerDb = readerDb,
        _maxConcurrent = maxConcurrent < 1 ? 1 : maxConcurrent,
        _delay = delay;

  final HttlvnClient _client;
  final ReaderDb _readerDb;
  final int _maxConcurrent;
  final Duration _delay;

  final StreamController<DownloadProgress> _controller =
      StreamController<DownloadProgress>.broadcast();

  DownloadProgress _currentProgress = const DownloadProgress(
    versionCode: '',
    completed: 0,
    total: 0,
    state: DownloadState.idle,
  );

  bool _isRunning = false;
  bool _paused = false;
  bool _disposed = false;
  String? _activeVersionCode;
  List<BibleBook>? _activeBooks;

  Stream<DownloadProgress> get progressStream => _controller.stream;

  DownloadProgress get currentProgress => _currentProgress;

  Future<void> downloadBook(String versionCode, BibleBook book) =>
      downloadVersion(versionCode, [book]);

  Future<void> downloadVersion(String versionCode, List<BibleBook> books) =>
      _runDownload(versionCode, books);

  void pause() {
    _paused = true;
  }

  Future<void> resume() async {
    if (_isRunning || _disposed) return;
    final versionCode = _activeVersionCode;
    final books = _activeBooks;
    if (versionCode == null || books == null) return;
    if (_currentProgress.state != DownloadState.paused &&
        _currentProgress.state != DownloadState.error) {
      return;
    }
    await _runDownload(versionCode, books);
  }

  Future<void> _runDownload(String versionCode, List<BibleBook> books) async {
    if (_isRunning || _disposed) return;

    _isRunning = true;
    _paused = false;
    _activeVersionCode = versionCode;
    _activeBooks = List.unmodifiable(books);

    try {
      final allTasks = <_ChapterTask>[
        for (final book in books)
          for (var ch = 1; ch <= book.chapterCount; ch++) _ChapterTask(book, ch),
      ];
      final total = allTasks.length;
      final cachedKeys = await _readerDb.listCachedChapterKeys(versionCode);

      final pending = <_ChapterTask>[];
      var completed = 0;
      for (final task in allTasks) {
        if (cachedKeys.contains('${task.book.slug}:${task.chapter}')) {
          completed++;
        } else {
          pending.add(task);
        }
      }

      _emit(
        DownloadProgress(
          versionCode: versionCode,
          completed: completed,
          total: total,
          state: DownloadState.downloading,
        ),
      );

      if (pending.isEmpty) {
        _emit(
          DownloadProgress(
            versionCode: versionCode,
            completed: completed,
            total: total,
            state: DownloadState.completed,
          ),
        );
        return;
      }

      var nextIndex = 0;
      Object? failure;

      Future<void> worker() async {
        while (!_paused && !_disposed && failure == null) {
          if (nextIndex >= pending.length) break;
          final task = pending[nextIndex++];

          try {
            final chapterData = await _client.fetchChapter(
              versionCode: versionCode,
              bookSlug: task.book.slug,
              chapter: task.chapter,
              bookName: task.book.name,
            );
            await _readerDb.saveChapter(chapterData);
            completed++;
            _emit(
              DownloadProgress(
                versionCode: versionCode,
                completed: completed,
                total: total,
                state: _paused ? DownloadState.paused : DownloadState.downloading,
                currentBookName: task.book.name,
              ),
            );
          } catch (e) {
            failure = e;
            break;
          }

          if (!_paused &&
              !_disposed &&
              nextIndex < pending.length &&
              _delay > Duration.zero) {
            await Future<void>.delayed(_delay);
          }
        }
      }

      final workerCount =
          _maxConcurrent < pending.length ? _maxConcurrent : pending.length;
      await Future.wait(List.generate(workerCount, (_) => worker()));

      if (_disposed) return;

      if (failure != null) {
        _emit(
          DownloadProgress(
            versionCode: versionCode,
            completed: completed,
            total: total,
            state: DownloadState.error,
            errorMessage: failure.toString(),
          ),
        );
      } else if (_paused) {
        _emit(
          DownloadProgress(
            versionCode: versionCode,
            completed: completed,
            total: total,
            state: DownloadState.paused,
          ),
        );
      } else {
        _emit(
          DownloadProgress(
            versionCode: versionCode,
            completed: completed,
            total: total,
            state: DownloadState.completed,
          ),
        );
      }
    } finally {
      _isRunning = false;
    }
  }

  void _emit(DownloadProgress progress) {
    _currentProgress = progress;
    if (!_disposed && !_controller.isClosed) {
      _controller.add(progress);
    }
  }

  void dispose() {
    _disposed = true;
    _paused = true;
    _controller.close();
  }
}
