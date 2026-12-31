import 'package:flutter/material.dart';
import 'package:mobile_app/models/bible_models.dart';

/// 3-step modal bottom sheet to pick Book (OT/NT) -> Chapter -> Verse.
class BookChapterVersePicker extends StatefulWidget {
  const BookChapterVersePicker({
    super.key,
    required this.books,
    required this.current,
    this.currentChapterVerseCount,
  });

  final List<BibleBook> books;
  final ReadingPosition current;
  final int? currentChapterVerseCount;

  static Future<ReadingPosition?> show(
    BuildContext context, {
    required List<BibleBook> books,
    required ReadingPosition current,
    int? currentChapterVerseCount,
  }) {
    return showModalBottomSheet<ReadingPosition>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => BookChapterVersePicker(
        books: books,
        current: current,
        currentChapterVerseCount: currentChapterVerseCount,
      ),
    );
  }

  @override
  State<BookChapterVersePicker> createState() => _BookChapterVersePickerState();
}

class _BookChapterVersePickerState extends State<BookChapterVersePicker> {
  static const int _fallbackVerseCount = 50;

  int _step = 0;
  BibleBook? _selectedBook;
  late int _selectedChapter;

  @override
  void initState() {
    super.initState();
    _selectedChapter = widget.current.chapter;
    for (final book in widget.books) {
      if (book.slug == widget.current.bookSlug) {
        _selectedBook = book;
        break;
      }
    }
  }

  void _selectPosition(int verse) {
    final book = _selectedBook;
    if (book == null) return;
    Navigator.of(context).pop(
      ReadingPosition(
        versionCode: widget.current.versionCode,
        bookSlug: book.slug,
        chapter: _selectedChapter,
        anchorVerse: verse,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * 0.78;
    return SizedBox(
      height: height,
      child: switch (_step) {
        1 => _buildChapterStep(),
        2 => _buildVerseStep(),
        _ => _buildBookStep(),
      },
    );
  }

  Widget _buildBookStep() {
    if (widget.books.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('Chưa có danh sách sách.'),
        ),
      );
    }

    final otBooks =
        widget.books.where((b) => b.testament.toUpperCase() != 'NT').toList();
    final ntBooks =
        widget.books.where((b) => b.testament.toUpperCase() == 'NT').toList();
    final initialTab =
        _selectedBook?.testament.toUpperCase() == 'NT' ? 1 : 0;

    return DefaultTabController(
      length: 2,
      initialIndex: initialTab,
      child: Column(
        children: [
          _PickerHeader(
            title: 'Chọn sách',
            onClose: () => Navigator.of(context).pop(),
          ),
          const TabBar(
            tabs: [
              Tab(text: 'Cựu Ước'),
              Tab(text: 'Tân Ước'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                _buildBookList(otBooks),
                _buildBookList(ntBooks),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBookList(List<BibleBook> items) {
    if (items.isEmpty) {
      return const Center(child: Text('Không có sách trong phần này.'));
    }
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final book = items[index];
        final isSelected = book.slug == widget.current.bookSlug;
        return ListTile(
          title: Text(
            book.name,
            style: TextStyle(
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
          trailing: Text(
            '${book.chapterCount} đoạn',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          selected: isSelected,
          onTap: () {
            setState(() {
              _selectedBook = book;
              _selectedChapter = isSelected ? widget.current.chapter : 1;
              _step = 1;
            });
          },
        );
      },
    );
  }

  Widget _buildChapterStep() {
    final book = _selectedBook!;
    return Column(
      children: [
        _PickerHeader(
          title: '${book.name} — Chọn đoạn',
          onBack: () => setState(() => _step = 0),
          onClose: () => Navigator.of(context).pop(),
        ),
        const Divider(height: 1),
        Expanded(
          child: _NumberGrid(
            count: book.chapterCount,
            selectedNumber: book.slug == widget.current.bookSlug
                ? widget.current.chapter
                : null,
            onTap: (chapter) {
              setState(() {
                _selectedChapter = chapter;
                _step = 2;
              });
            },
          ),
        ),
      ],
    );
  }

  Widget _buildVerseStep() {
    final book = _selectedBook!;
    final isCurrentChapter = book.slug == widget.current.bookSlug &&
        _selectedChapter == widget.current.chapter;
    final verseCount =
        isCurrentChapter && (widget.currentChapterVerseCount ?? 0) > 0
            ? widget.currentChapterVerseCount!
            : _fallbackVerseCount;

    return Column(
      children: [
        _PickerHeader(
          title: '${book.name} $_selectedChapter — Chọn câu',
          onBack: () => setState(() => _step = 1),
          onClose: () => Navigator.of(context).pop(),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () => _selectPosition(1),
              child: const Text('Đọc từ câu 1'),
            ),
          ),
        ),
        Expanded(
          child: _NumberGrid(
            count: verseCount,
            selectedNumber:
                isCurrentChapter ? widget.current.anchorVerse : null,
            onTap: _selectPosition,
          ),
        ),
      ],
    );
  }
}

class _PickerHeader extends StatelessWidget {
  const _PickerHeader({
    required this.title,
    this.onBack,
    required this.onClose,
  });

  final String title;
  final VoidCallback? onBack;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              icon: const Icon(Icons.arrow_back),
              tooltip: 'Quay lại',
              onPressed: onBack,
            )
          else
            const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Đóng',
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

class _NumberGrid extends StatelessWidget {
  const _NumberGrid({
    required this.count,
    required this.onTap,
    this.selectedNumber,
  });

  final int count;
  final int? selectedNumber;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 64,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      itemCount: count,
      itemBuilder: (context, index) {
        final number = index + 1;
        final isSelected = number == selectedNumber;
        return Material(
          color: isSelected
              ? colorScheme.primaryContainer
              : colorScheme.surfaceVariant.withOpacity(0.5),
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => onTap(number),
            child: Center(
              child: Text(
                '$number',
                style: TextStyle(
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isSelected
                      ? colorScheme.onPrimaryContainer
                      : colorScheme.onSurface,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
