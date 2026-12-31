import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:mobile_app/models/bible_models.dart';

/// Parses HTML pages from `kinhthanh.httlvn.org`.
class HttlvnParser {
  HttlvnParser._();

  static final RegExp _whitespaceRe = RegExp(r'\s+');
  static final RegExp _bookChapterRe =
      RegExp(r'/doc-kinh-thanh/([^/?#]+)/(\d+)');
  static final RegExp _verseClassRe = RegExp(r'_(\d+)$');

  static String _normalizeText(String raw) =>
      raw.replaceAll('\u00A0', ' ').replaceAll(_whitespaceRe, ' ').trim();

  /// Extracts unique [BibleVersion] entries from `?v=<CODE>` links.
  static List<BibleVersion> parseVersions(String html) {
    final doc = html_parser.parse(html);
    final seen = <String>{};
    final versions = <BibleVersion>[];

    for (final anchor in doc.querySelectorAll('a[href]')) {
      final href = anchor.attributes['href'];
      if (href == null) continue;
      final uri = Uri.tryParse(href);
      if (uri == null || (uri.path.isNotEmpty && uri.path != '/')) continue;
      final code = uri.queryParameters['v']?.trim();
      if (code == null || code.isEmpty || !seen.add(code)) continue;
      final label = _normalizeText(anchor.text);
      versions.add(
        BibleVersion(code: code, name: label.isEmpty ? code : label),
      );
    }
    return versions;
  }

  /// Extracts [BibleBook] entries from `/doc-kinh-thanh/<slug>/<chapter>` links.
  static List<BibleBook> parseBooks(
    String html, {
    String versionCode = 'VI1934',
  }) {
    final doc = html_parser.parse(html);
    final orderedSlugs = <String>[];
    final maxChapterBySlug = <String, int>{};
    final nameBySlug = <String, String>{};

    for (final anchor in doc.querySelectorAll('a[href]')) {
      final href = anchor.attributes['href'];
      if (href == null) continue;
      final match = _bookChapterRe.firstMatch(href);
      if (match == null) continue;

      final slug = match.group(1)!;
      final chapter = int.tryParse(match.group(2)!);
      if (chapter == null) continue;

      if (!maxChapterBySlug.containsKey(slug)) {
        orderedSlugs.add(slug);
        maxChapterBySlug[slug] = chapter;
      } else if (chapter > maxChapterBySlug[slug]!) {
        maxChapterBySlug[slug] = chapter;
      }

      final text = _normalizeText(anchor.text);
      if (text.isNotEmpty && int.tryParse(text) == null) {
        nameBySlug.putIfAbsent(slug, () => text);
      }
    }

    return [
      for (var i = 0; i < orderedSlugs.length; i++)
        BibleBook(
          id: i + 1,
          slug: orderedSlugs[i],
          name: nameBySlug[orderedSlugs[i]] ?? orderedSlugs[i],
          testament: i < 39 ? 'OT' : 'NT',
          chapterCount: maxChapterBySlug[orderedSlugs[i]] ?? 1,
        ),
    ];
  }

  /// Parses chapter HTML (`div.bible-read`) into [ChapterData].
  static ChapterData parseChapter(
    String html, {
    required String versionCode,
    required String bookSlug,
    required int chapter,
    String? bookName,
  }) {
    final doc = html_parser.parse(html);
    final container = doc.querySelector('div.bible-read') ?? doc.body;
    if (container == null) {
      return ChapterData(
        versionCode: versionCode,
        bookSlug: bookSlug,
        chapter: chapter,
        verses: const [],
        bookName: bookName,
      );
    }

    final verses = <BibleVerse>[];
    String? pendingHeading;

    for (final el in container.querySelectorAll('h3, span.verse')) {
      if (el.localName == 'h3') {
        final heading = _normalizeText(el.text);
        if (heading.isNotEmpty) {
          pendingHeading = heading;
        }
        continue;
      }

      final verseNum = _extractVerseNumber(el);
      if (verseNum == null) continue;

      final buffer = StringBuffer();
      _collectVerseText(el, buffer);
      final text = _normalizeText(buffer.toString());

      verses.add(
        BibleVerse(
          verse: verseNum,
          text: text,
          heading: pendingHeading,
        ),
      );
      pendingHeading = null;
    }

    return ChapterData(
      versionCode: versionCode,
      bookSlug: bookSlug,
      chapter: chapter,
      verses: verses,
      bookName: bookName,
    );
  }

  static int? _extractVerseNumber(Element el) {
    for (final cls in el.classes) {
      final match = _verseClassRe.firstMatch(cls);
      if (match != null) {
        return int.tryParse(match.group(1)!);
      }
    }
    final sup = el.querySelector('sup');
    if (sup != null) {
      return int.tryParse(_normalizeText(sup.text));
    }
    return null;
  }

  static void _collectVerseText(Node node, StringBuffer buffer) {
    for (final child in node.nodes) {
      if (child is Text) {
        buffer.write(child.text);
      } else if (child is Element) {
        if (child.localName == 'sup' || child.localName == 'a') continue;
        _collectVerseText(child, buffer);
      }
    }
  }
}
