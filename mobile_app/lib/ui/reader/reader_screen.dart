import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';
import 'package:mobile_app/services/reading_state_service.dart';
import 'package:mobile_app/ui/reader/book_chapter_verse_picker.dart';

/// Controller managing Bible reading state, offline-first chapter loading, and persistence.
class ReaderController extends ChangeNotifier {
  ReaderController({
    required ReaderDb readerDb,
    required ReadingStateService readingStateService,
    HttlvnClient? client,
    KnowledgePackService? knowledgePackService,
  })  : _readerDb = readerDb,
        _readingStateService = readingStateService,
        _client = client ?? HttlvnClient(),
        _knowledgePackService =
            knowledgePackService ?? KnowledgePackService();

  static const String _canonicalVersion = 'VI1934';
  static const String _offlineFallbackBanner =
      'Đang ngoại tuyến — hiển thị tạm bản VI1934 offline';
  static const List<BibleVersion> defaultVersions = [
    BibleVersion(code: 'VI1934', name: 'Truyền Thống 1934'),
    BibleVersion(code: 'RVV11', name: 'Truyền Thống Hiệu Đính 2010'),
    BibleVersion(code: 'BD2011', name: 'Bản Dịch 2011'),
  ];

  final ReaderDb _readerDb;
  final ReadingStateService _readingStateService;
  final HttlvnClient _client;
  final KnowledgePackService _knowledgePackService;

  ReadingPosition _position = ReadingPosition.defaultPosition;
  ChapterData? _chapter;
  int? _highlightedVerse;
  bool _isLoading = false;
  bool _isInitialized = false;
  bool _disposed = false;
  String? _offlineBanner;
  String? _errorMessage;
  List<BibleVersion> _versions = List.of(defaultVersions);
  List<BibleBook> _books = const [];
  int _loadGeneration = 0;

  ReadingPosition get position => _position;
  ChapterData? get chapter => _chapter;
  int? get highlightedVerse => _highlightedVerse;
  bool get isLoading => _isLoading;
  bool get isInitialized => _isInitialized;
  String? get offlineBanner => _offlineBanner;
  String? get errorMessage => _errorMessage;
  List<BibleVersion> get versions => _versions;
  List<BibleBook> get books => _books;

  String get currentBookName {
    final fromBooks = _findBookName(_position.bookSlug);
    if (fromBooks != null && fromBooks.isNotEmpty) return fromBooks;
    final fromChapter = _chapter?.bookName;
    if (fromChapter != null && fromChapter.isNotEmpty) return fromChapter;
    return _position.bookSlug;
  }

  bool get canGoPrevious {
    final idx = _books.indexWhere((b) => b.slug == _position.bookSlug);
    if (idx != -1) {
      return idx > 0 || _position.chapter > 1;
    }
    return _position.chapter > 1;
  }

  bool get canGoNext {
    final idx = _books.indexWhere((b) => b.slug == _position.bookSlug);
    if (idx != -1) {
      return idx < _books.length - 1 ||
          _position.chapter < _books[idx].chapterCount;
    }
    return true;
  }

  Future<void> initialize() async {
    final gen = ++_loadGeneration;
    _isLoading = true;
    _errorMessage = null;
    _notify();

    final saved = await _readingStateService.loadPosition();
    if (gen != _loadGeneration || _disposed) return;

    _position = saved;
    _highlightedVerse = saved.anchorVerse > 1 ? saved.anchorVerse : null;
    _ensureVersionPresent(saved.versionCode);

    await _loadCachedBooks(saved.versionCode);
    if (gen != _loadGeneration || _disposed) return;

    await _loadChapter(saved, gen);
    if (gen != _loadGeneration || _disposed) return;

    await _tryFetchVersions();
    if (gen != _loadGeneration || _disposed) return;

    _isInitialized = true;
    _isLoading = false;
    _notify();
  }

  Future<void> _tryFetchVersions() async {
    try {
      final fetched = await _client.fetchVersions();
      if (fetched.isNotEmpty && !_disposed) {
        final seen = <String>{for (final v in fetched) v.code};
        _versions = [
          ...fetched,
          for (final fallback in defaultVersions)
            if (!seen.contains(fallback.code)) fallback,
        ];
        _ensureVersionPresent(_position.versionCode);
      }
    } catch (_) {
      // Offline or transient failure: keep defaultVersions.
    }
  }

  Future<void> jumpTo(
    ReadingPosition pos, {
    bool highlightVerse = true,
  }) async {
    final gen = ++_loadGeneration;
    _position = pos;
    _highlightedVerse = highlightVerse ? pos.anchorVerse : null;
    _ensureVersionPresent(pos.versionCode);

    await _readingStateService.savePosition(pos);
    if (gen != _loadGeneration || _disposed) return;

    final loadedSameChapter = _chapter != null &&
        _errorMessage == null &&
        _offlineBanner == null &&
        _chapter!.versionCode == pos.versionCode &&
        _chapter!.bookSlug == pos.bookSlug &&
        _chapter!.chapter == pos.chapter;

    if (loadedSameChapter) {
      _notify();
      return;
    }

    _isLoading = true;
    _errorMessage = null;
    _notify();

    await _loadCachedBooks(pos.versionCode);
    if (gen != _loadGeneration || _disposed) return;

    await _loadChapter(pos, gen);
    if (gen != _loadGeneration || _disposed) return;

    _isLoading = false;
    _notify();
  }

  Future<void> reload() async {
    final gen = ++_loadGeneration;
    _isLoading = true;
    _errorMessage = null;
    _notify();

    await _loadChapter(_position, gen);
    if (gen != _loadGeneration || _disposed) return;

    _isLoading = false;
    _notify();
  }

  Future<void> nextChapter() async {
    final idx = _books.indexWhere((b) => b.slug == _position.bookSlug);
    ReadingPosition? target;
    if (idx != -1) {
      final currentBook = _books[idx];
      if (_position.chapter < currentBook.chapterCount) {
        target = _position.copyWith(
          chapter: _position.chapter + 1,
          anchorVerse: 1,
        );
      } else if (idx + 1 < _books.length) {
        target = _position.copyWith(
          bookSlug: _books[idx + 1].slug,
          chapter: 1,
          anchorVerse: 1,
        );
      }
    } else {
      target = _position.copyWith(
        chapter: _position.chapter + 1,
        anchorVerse: 1,
      );
    }

    if (target != null) {
      await jumpTo(target, highlightVerse: false);
    }
  }

  Future<void> previousChapter() async {
    final idx = _books.indexWhere((b) => b.slug == _position.bookSlug);
    ReadingPosition? target;
    if (_position.chapter > 1) {
      target = _position.copyWith(
        chapter: _position.chapter - 1,
        anchorVerse: 1,
      );
    } else if (idx > 0) {
      final prevBook = _books[idx - 1];
      target = _position.copyWith(
        bookSlug: prevBook.slug,
        chapter: prevBook.chapterCount,
        anchorVerse: 1,
      );
    }

    if (target != null) {
      await jumpTo(target, highlightVerse: false);
    }
  }

  Future<void> ensureBooksLoaded() async {
    await _loadCachedBooks(_position.versionCode);
    if (_books.isEmpty) {
      await _tryFetchAndCacheBooks(_position.versionCode);
    }
    if (_books.isEmpty && _position.versionCode != _canonicalVersion) {
      final fallbackBooks = await _readerDb.getBooks(_canonicalVersion);
      if (fallbackBooks.isNotEmpty) {
        _books = fallbackBooks;
      }
    }
  }

  Future<void> _loadCachedBooks(String versionCode) async {
    var cachedBooks = await _readerDb.getBooks(versionCode);
    if (cachedBooks.isEmpty && versionCode != _canonicalVersion) {
      cachedBooks = await _readerDb.getBooks(_canonicalVersion);
    }
    if (cachedBooks.isNotEmpty) {
      _books = cachedBooks;
    }
  }

  Future<void> _tryFetchAndCacheBooks(String versionCode) async {
    try {
      final fetched = await _client.fetchBooks(versionCode: versionCode);
      if (fetched.isNotEmpty && !_disposed) {
        _books = fetched;
        await _readerDb.saveBooks(versionCode, fetched);
      }
    } catch (_) {
      // Offline or transient failure: keep whatever cached books exist.
    }
  }

  Future<void> _loadChapter(ReadingPosition pos, int gen) async {
    // 1. Local ReaderDb cache
    final cached = await _readerDb.getChapter(
      pos.versionCode,
      pos.bookSlug,
      pos.chapter,
    );
    if (gen != _loadGeneration || _disposed) return;
    if (cached != null) {
      _chapter = cached;
      _offlineBanner = null;
      _errorMessage = null;
      return;
    }

    // 2. Canonical VI1934 offline knowledge pack
    if (pos.versionCode == _canonicalVersion) {
      final canonical = await _knowledgePackService.getCanonicalChapter(
        pos.bookSlug,
        pos.chapter,
      );
      if (gen != _loadGeneration || _disposed) return;
      if (canonical != null) {
        _chapter = canonical;
        _offlineBanner = null;
        _errorMessage = null;
        return;
      }
    }

    // 3. Remote fetch via HttlvnClient and cache in ReaderDb
    try {
      final fetched = await _client.fetchChapter(
        versionCode: pos.versionCode,
        bookSlug: pos.bookSlug,
        chapter: pos.chapter,
        bookName: _findBookName(pos.bookSlug),
      );
      if (gen != _loadGeneration || _disposed) return;
      await _readerDb.saveChapter(fetched);
      if (_books.isEmpty) {
        await _tryFetchAndCacheBooks(pos.versionCode);
      }
      if (gen != _loadGeneration || _disposed) return;
      _chapter = fetched;
      _offlineBanner = null;
      _errorMessage = null;
      return;
    } catch (_) {
      if (gen != _loadGeneration || _disposed) return;
    }

    // 4. Offline fallback to canonical VI1934 pack for non-VI1934 versions
    if (pos.versionCode != _canonicalVersion) {
      final fallback = await _knowledgePackService.getCanonicalChapter(
        pos.bookSlug,
        pos.chapter,
      );
      if (gen != _loadGeneration || _disposed) return;
      if (fallback != null) {
        _chapter = fallback;
        _offlineBanner = _offlineFallbackBanner;
        _errorMessage = null;
        return;
      }
    }

    // 5. Offline empty state
    _chapter = null;
    _offlineBanner = null;
    _errorMessage =
        'Chưa có dữ liệu ngoại tuyến cho đoạn này. Hãy kết nối mạng hoặc tải gói đọc ngoại tuyến.';
  }

  String? _findBookName(String slug) {
    for (final book in _books) {
      if (book.slug == slug) return book.name;
    }
    return null;
  }

  void _ensureVersionPresent(String code) {
    if (_versions.any((v) => v.code == code)) return;
    _versions = [
      ..._versions,
      BibleVersion(code: code, name: code),
    ];
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Primary Bible Reader view with version selector, book/chapter/verse picker,
/// verse highlighting, auto-scroll, and verse action sheet.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.controller,
    required this.readingStateService,
    required this.readerDb,
    required this.fontSize,
    required this.onToggleTheme,
    required this.onFontSizeChanged,
    this.onAskAiAboutVerse,
    this.onOpenOfflineSettings,
  });

  final ReaderController controller;
  final ReadingStateService readingStateService;
  final ReaderDb readerDb;
  final double fontSize;
  final VoidCallback onToggleTheme;
  final ValueChanged<double> onFontSizeChanged;
  final ValueChanged<String>? onAskAiAboutVerse;
  final VoidCallback? onOpenOfflineSettings;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  static const double _minFontSize = 12.0;
  static const double _maxFontSize = 30.0;
  static const double _fontStep = 2.0;

  final Map<int, GlobalKey> _verseKeys = {};
  String? _lastScrolledChapterKey;
  int? _lastScrolledVerse;

  @override
  void initState() {
    super.initState();
    _initIfNeeded();
  }

  @override
  void didUpdateWidget(covariant ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _lastScrolledChapterKey = null;
      _lastScrolledVerse = null;
      _initIfNeeded();
    }
  }

  void _initIfNeeded() {
    if (!widget.controller.isInitialized && !widget.controller.isLoading) {
      Future.microtask(() {
        if (mounted &&
            !widget.controller.isInitialized &&
            !widget.controller.isLoading) {
          widget.controller.initialize();
        }
      });
    }
  }

  void _scheduleScrollToHighlightedVerse() {
    final verse = widget.controller.highlightedVerse;
    final chapter = widget.controller.chapter;
    if (verse == null || chapter == null) return;

    final chapterKey =
        '${chapter.versionCode}:${chapter.bookSlug}:${chapter.chapter}';
    if (_lastScrolledChapterKey == chapterKey && _lastScrolledVerse == verse) {
      return;
    }
    _lastScrolledChapterKey = chapterKey;
    _lastScrolledVerse = verse;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _verseKeys[verse]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
          alignment: 0.2,
        );
      }
    });
  }

  Future<void> _openBookPicker() async {
    await widget.controller.ensureBooksLoaded();
    if (!mounted) return;
    final selected = await BookChapterVersePicker.show(
      context,
      books: widget.controller.books,
      current: widget.controller.position,
      currentChapterVerseCount: widget.controller.chapter?.verses.length,
    );
    if (selected != null && mounted) {
      await widget.controller.jumpTo(
        selected,
        highlightVerse: selected.anchorVerse > 1,
      );
    }
  }

  void _adjustFontSize(double delta) {
    final next = (widget.fontSize + delta).clamp(_minFontSize, _maxFontSize);
    if (next != widget.fontSize) {
      widget.onFontSizeChanged(next);
    }
  }

  Future<void> _showVerseActions(
    ChapterData chapter,
    BibleVerse verse,
  ) async {
    final bookName = widget.controller.currentBookName;
    final isBookmarked = await widget.readerDb.isBookmarked(
      chapter.versionCode,
      chapter.bookSlug,
      chapter.chapter,
      verse.verse,
    );
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  '$bookName ${chapter.chapter}:${verse.verse}',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.copy_outlined),
                title: const Text('Sao chép'),
                onTap: () async {
                  final ref =
                      '$bookName ${chapter.chapter}:${verse.verse} — ${verse.text}';
                  await Clipboard.setData(ClipboardData(text: ref));
                  if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Đã sao chép câu Kinh Thánh')),
                    );
                  }
                },
              ),
              ListTile(
                leading: Icon(
                  isBookmarked ? Icons.bookmark : Icons.bookmark_border,
                ),
                title: Text(isBookmarked ? 'Bỏ đánh dấu' : 'Đánh dấu'),
                onTap: () async {
                  final saved = await widget.readerDb.toggleBookmark(
                    Bookmark(
                      versionCode: chapter.versionCode,
                      bookSlug: chapter.bookSlug,
                      chapter: chapter.chapter,
                      verse: verse.verse,
                      snippet: verse.text,
                      createdAt: DateTime.now().toUtc(),
                    ),
                  );
                  if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          saved
                              ? 'Đã đánh dấu câu ${verse.verse}'
                              : 'Đã bỏ đánh dấu',
                        ),
                      ),
                    );
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.auto_awesome_outlined),
                title: const Text('Hỏi AI về câu này'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  widget.onAskAiAboutVerse?.call(
                    'Giải thích $bookName ${chapter.chapter}:${verse.verse}: "${verse.text}"',
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        _scheduleScrollToHighlightedVerse();
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final pos = widget.controller.position;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 8,
            title: Row(
              children: [
                DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: pos.versionCode,
                    isDense: true,
                    items: widget.controller.versions
                        .map(
                          (v) => DropdownMenuItem<String>(
                            value: v.code,
                            child: Text(
                              v.code,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (code) {
                      if (code != null && code != pos.versionCode) {
                        widget.controller.jumpTo(
                          pos.copyWith(versionCode: code),
                          highlightVerse: false,
                        );
                      }
                    },
                  ),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: TextButton(
                    onPressed: _openBookPicker,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            '${widget.controller.currentBookName} ${pos.chapter}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 2),
                        const Icon(Icons.arrow_drop_down, size: 20),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => _adjustFontSize(-_fontStep),
                style: TextButton.styleFrom(
                  minimumSize: const Size(36, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                child: const Text('A-'),
              ),
              TextButton(
                onPressed: () => _adjustFontSize(_fontStep),
                style: TextButton.styleFrom(
                  minimumSize: const Size(36, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                child: const Text('A+'),
              ),
              IconButton(
                icon: Icon(isDark ? Icons.light_mode : Icons.dark_mode),
                tooltip: isDark ? 'Chế độ sáng' : 'Chế độ tối',
                onPressed: widget.onToggleTheme,
              ),
            ],
          ),
          body: Column(
            children: [
              if (widget.controller.offlineBanner != null)
                _OfflineBanner(message: widget.controller.offlineBanner!),
              Expanded(child: _buildBody(context)),
            ],
          ),
          bottomNavigationBar: _buildChapterNavBar(),
        );
      },
    );
  }

  Widget _buildBody(BuildContext context) {
    if (widget.controller.isLoading && widget.controller.chapter == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final errorMessage = widget.controller.errorMessage;
    final chapter = widget.controller.chapter;
    if (chapter == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_outlined,
                size: 48,
                color: Theme.of(context).colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(
                errorMessage ?? 'Không có dữ liệu đoạn Kinh Thánh này.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: widget.controller.reload,
                icon: const Icon(Icons.refresh),
                label: const Text('Thử lại'),
              ),
              if (widget.onOpenOfflineSettings != null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: widget.onOpenOfflineSettings,
                  icon: const Icon(Icons.download_for_offline_outlined),
                  label: const Text('Tải dữ liệu ngoại tuyến'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final colorScheme = Theme.of(context).colorScheme;
    final highlighted = widget.controller.highlightedVerse;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final verse in chapter.verses) ...[
            if (verse.heading != null && verse.heading!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 6),
                child: Text(
                  verse.heading!,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        fontSize: widget.fontSize + 1,
                      ),
                ),
              ),
            KeyedSubtree(
              key: _verseKeys.putIfAbsent(verse.verse, GlobalKey.new),
              child: InkWell(
                onTap: () => _showVerseActions(chapter, verse),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  key: ValueKey('verse_container_${verse.verse}'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: highlighted == verse.verse
                      ? BoxDecoration(
                          color: colorScheme.primaryContainer.withOpacity(0.45),
                          borderRadius: BorderRadius.circular(8),
                        )
                      : null,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${verse.verse} ',
                          style: TextStyle(
                            fontSize:
                                (widget.fontSize * 0.78).clamp(11.0, 24.0),
                            fontWeight: FontWeight.bold,
                            color: colorScheme.primary,
                          ),
                        ),
                        TextSpan(
                          text: verse.text,
                          style: TextStyle(
                            fontSize: widget.fontSize,
                            height: 1.55,
                            color: colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildChapterNavBar() {
    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: Theme.of(context).dividerColor,
            ),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed: widget.controller.canGoPrevious
                  ? widget.controller.previousChapter
                  : null,
              icon: const Icon(Icons.chevron_left),
              label: const Text('Đoạn trước'),
            ),
            TextButton(
              onPressed: widget.controller.canGoNext
                  ? widget.controller.nextChapter
                  : null,
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Đoạn sau'),
                  SizedBox(width: 4),
                  Icon(Icons.chevron_right),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 18,
              color: colorScheme.onSecondaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 13,
                  color: colorScheme.onSecondaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
