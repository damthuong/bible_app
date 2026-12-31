import 'package:flutter/foundation.dart';

const Map<String, String> _vietnameseCharMap = {
  'á': 'a', 'à': 'a', 'ả': 'a', 'ã': 'a', 'ạ': 'a',
  'ă': 'a', 'ắ': 'a', 'ằ': 'a', 'ẳ': 'a', 'ẵ': 'a', 'ặ': 'a',
  'â': 'a', 'ấ': 'a', 'ầ': 'a', 'ẩ': 'a', 'ẫ': 'a', 'ậ': 'a',
  'Á': 'A', 'À': 'A', 'Ả': 'A', 'Ã': 'A', 'Ạ': 'A',
  'Ă': 'A', 'Ắ': 'A', 'Ằ': 'A', 'Ẳ': 'A', 'Ẵ': 'A', 'Ặ': 'A',
  'Â': 'A', 'Ấ': 'A', 'Ầ': 'A', 'Ẩ': 'A', 'Ẫ': 'A', 'Ậ': 'A',
  'é': 'e', 'è': 'e', 'ẻ': 'e', 'ẽ': 'e', 'ẹ': 'e',
  'ê': 'e', 'ế': 'e', 'ề': 'e', 'ể': 'e', 'ễ': 'e', 'ệ': 'e',
  'É': 'E', 'È': 'E', 'Ẻ': 'E', 'Ẽ': 'E', 'Ẹ': 'E',
  'Ê': 'E', 'Ế': 'E', 'Ề': 'E', 'Ể': 'E', 'Ễ': 'E', 'Ệ': 'E',
  'í': 'i', 'ì': 'i', 'ỉ': 'i', 'ĩ': 'i', 'ị': 'i',
  'Í': 'I', 'Ì': 'I', 'Ỉ': 'I', 'Ĩ': 'I', 'Ị': 'I',
  'ó': 'o', 'ò': 'o', 'ỏ': 'o', 'õ': 'o', 'ọ': 'o',
  'ô': 'o', 'ố': 'o', 'ồ': 'o', 'ổ': 'o', 'ỗ': 'o', 'ộ': 'o',
  'ơ': 'o', 'ớ': 'o', 'ờ': 'o', 'ở': 'o', 'ỡ': 'o', 'ợ': 'o',
  'Ó': 'O', 'Ò': 'O', 'Ỏ': 'O', 'Õ': 'O', 'Ọ': 'O',
  'Ô': 'O', 'Ố': 'O', 'Ồ': 'O', 'Ổ': 'O', 'Ỗ': 'O', 'Ộ': 'O',
  'Ơ': 'O', 'Ớ': 'O', 'Ờ': 'O', 'Ở': 'O', 'Ỡ': 'O', 'Ợ': 'O',
  'ú': 'u', 'ù': 'u', 'ủ': 'u', 'ũ': 'u', 'ụ': 'u',
  'ư': 'u', 'ứ': 'u', 'ừ': 'u', 'ử': 'u', 'ữ': 'u', 'ự': 'u',
  'Ú': 'U', 'Ù': 'U', 'Ủ': 'U', 'Ũ': 'U', 'Ụ': 'U',
  'Ư': 'U', 'Ứ': 'U', 'Ừ': 'U', 'Ử': 'U', 'Ữ': 'U', 'Ự': 'U',
  'ý': 'y', 'ỳ': 'y', 'ỷ': 'y', 'ỹ': 'y', 'ỵ': 'y',
  'Ý': 'Y', 'Ỳ': 'Y', 'Ỷ': 'Y', 'Ỹ': 'Y', 'Ỵ': 'Y',
  'đ': 'd', 'Đ': 'D',
};

final RegExp _combiningMarks = RegExp(r'[\u0300-\u036f]');

/// Removes Vietnamese diacritics and folds `đ`/`Đ` to `d`/`D`.
String stripVietnamese(String input) {
  if (input.isEmpty) return '';
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    final ch = String.fromCharCode(rune);
    buffer.write(_vietnameseCharMap[ch] ?? ch);
  }
  return buffer.toString().replaceAll(_combiningMarks, '');
}

@immutable
class BibleVersion {
  const BibleVersion({
    required this.code,
    required this.name,
  });

  final String code;
  final String name;

  factory BibleVersion.fromJson(Map<String, dynamic> json) => BibleVersion(
        code: json['code'] as String,
        name: json['name'] as String,
      );

  Map<String, dynamic> toJson() => {
        'code': code,
        'name': name,
      };

  BibleVersion copyWith({String? code, String? name}) => BibleVersion(
        code: code ?? this.code,
        name: name ?? this.name,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BibleVersion && code == other.code && name == other.name;

  @override
  int get hashCode => Object.hash(code, name);
}

@immutable
class BibleBook {
  const BibleBook({
    required this.id,
    required this.slug,
    required this.name,
    required this.testament,
    required this.chapterCount,
  });

  final int id;
  final String slug;
  final String name;
  final String testament;
  final int chapterCount;

  factory BibleBook.fromJson(Map<String, dynamic> json) => BibleBook(
        id: json['id'] as int,
        slug: json['slug'] as String,
        name: json['name'] as String,
        testament: json['testament'] as String,
        chapterCount: json['chapterCount'] as int,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'slug': slug,
        'name': name,
        'testament': testament,
        'chapterCount': chapterCount,
      };

  BibleBook copyWith({
    int? id,
    String? slug,
    String? name,
    String? testament,
    int? chapterCount,
  }) =>
      BibleBook(
        id: id ?? this.id,
        slug: slug ?? this.slug,
        name: name ?? this.name,
        testament: testament ?? this.testament,
        chapterCount: chapterCount ?? this.chapterCount,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BibleBook &&
          id == other.id &&
          slug == other.slug &&
          name == other.name &&
          testament == other.testament &&
          chapterCount == other.chapterCount;

  @override
  int get hashCode => Object.hash(id, slug, name, testament, chapterCount);
}

@immutable
class BibleVerse {
  const BibleVerse({
    required this.verse,
    required this.text,
    this.heading,
  });

  final int verse;
  final String text;
  final String? heading;

  factory BibleVerse.fromJson(Map<String, dynamic> json) => BibleVerse(
        verse: json['verse'] as int,
        text: json['text'] as String,
        heading: json['heading'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'verse': verse,
        'text': text,
        if (heading != null) 'heading': heading,
      };

  BibleVerse copyWith({
    int? verse,
    String? text,
    String? heading,
  }) =>
      BibleVerse(
        verse: verse ?? this.verse,
        text: text ?? this.text,
        heading: heading ?? this.heading,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BibleVerse &&
          verse == other.verse &&
          text == other.text &&
          heading == other.heading;

  @override
  int get hashCode => Object.hash(verse, text, heading);
}

@immutable
class ChapterData {
  const ChapterData({
    required this.versionCode,
    required this.bookSlug,
    required this.chapter,
    required this.verses,
    this.bookName,
  });

  final String versionCode;
  final String bookSlug;
  final int chapter;
  final List<BibleVerse> verses;
  final String? bookName;

  factory ChapterData.fromJson(Map<String, dynamic> json) => ChapterData(
        versionCode: json['versionCode'] as String,
        bookSlug: json['bookSlug'] as String,
        chapter: json['chapter'] as int,
        verses: (json['verses'] as List<dynamic>)
            .map((e) => BibleVerse.fromJson(e as Map<String, dynamic>))
            .toList(),
        bookName: json['bookName'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'versionCode': versionCode,
        'bookSlug': bookSlug,
        'chapter': chapter,
        'verses': verses.map((v) => v.toJson()).toList(),
        if (bookName != null) 'bookName': bookName,
      };

  ChapterData copyWith({
    String? versionCode,
    String? bookSlug,
    int? chapter,
    List<BibleVerse>? verses,
    String? bookName,
  }) =>
      ChapterData(
        versionCode: versionCode ?? this.versionCode,
        bookSlug: bookSlug ?? this.bookSlug,
        chapter: chapter ?? this.chapter,
        verses: verses ?? this.verses,
        bookName: bookName ?? this.bookName,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChapterData &&
          versionCode == other.versionCode &&
          bookSlug == other.bookSlug &&
          chapter == other.chapter &&
          bookName == other.bookName &&
          listEquals(verses, other.verses);

  @override
  int get hashCode => Object.hash(
        versionCode,
        bookSlug,
        chapter,
        bookName,
        Object.hashAll(verses),
      );
}

@immutable
class ReadingPosition {
  const ReadingPosition({
    required this.versionCode,
    required this.bookSlug,
    required this.chapter,
    required this.anchorVerse,
  });

  static const ReadingPosition defaultPosition = ReadingPosition(
    versionCode: 'VI1934',
    bookSlug: 'sa',
    chapter: 1,
    anchorVerse: 1,
  );

  final String versionCode;
  final String bookSlug;
  final int chapter;
  final int anchorVerse;

  factory ReadingPosition.fromJson(Map<String, dynamic> json) =>
      ReadingPosition(
        versionCode: json['versionCode'] as String,
        bookSlug: json['bookSlug'] as String,
        chapter: json['chapter'] as int,
        anchorVerse: json['anchorVerse'] as int,
      );

  Map<String, dynamic> toJson() => {
        'versionCode': versionCode,
        'bookSlug': bookSlug,
        'chapter': chapter,
        'anchorVerse': anchorVerse,
      };

  ReadingPosition copyWith({
    String? versionCode,
    String? bookSlug,
    int? chapter,
    int? anchorVerse,
  }) =>
      ReadingPosition(
        versionCode: versionCode ?? this.versionCode,
        bookSlug: bookSlug ?? this.bookSlug,
        chapter: chapter ?? this.chapter,
        anchorVerse: anchorVerse ?? this.anchorVerse,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReadingPosition &&
          versionCode == other.versionCode &&
          bookSlug == other.bookSlug &&
          chapter == other.chapter &&
          anchorVerse == other.anchorVerse;

  @override
  int get hashCode => Object.hash(versionCode, bookSlug, chapter, anchorVerse);
}

@immutable
class Bookmark {
  const Bookmark({
    required this.versionCode,
    required this.bookSlug,
    required this.chapter,
    required this.verse,
    required this.snippet,
    required this.createdAt,
  });

  final String versionCode;
  final String bookSlug;
  final int chapter;
  final int verse;
  final String snippet;
  final DateTime createdAt;

  factory Bookmark.fromJson(Map<String, dynamic> json) => Bookmark(
        versionCode: json['versionCode'] as String,
        bookSlug: json['bookSlug'] as String,
        chapter: json['chapter'] as int,
        verse: json['verse'] as int,
        snippet: json['snippet'] as String,
        createdAt: DateTime.parse(json['createdAt'] as String),
      );

  Map<String, dynamic> toJson() => {
        'versionCode': versionCode,
        'bookSlug': bookSlug,
        'chapter': chapter,
        'verse': verse,
        'snippet': snippet,
        'createdAt': createdAt.toIso8601String(),
      };

  Bookmark copyWith({
    String? versionCode,
    String? bookSlug,
    int? chapter,
    int? verse,
    String? snippet,
    DateTime? createdAt,
  }) =>
      Bookmark(
        versionCode: versionCode ?? this.versionCode,
        bookSlug: bookSlug ?? this.bookSlug,
        chapter: chapter ?? this.chapter,
        verse: verse ?? this.verse,
        snippet: snippet ?? this.snippet,
        createdAt: createdAt ?? this.createdAt,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Bookmark &&
          versionCode == other.versionCode &&
          bookSlug == other.bookSlug &&
          chapter == other.chapter &&
          verse == other.verse &&
          snippet == other.snippet &&
          createdAt == other.createdAt;

  @override
  int get hashCode =>
      Object.hash(versionCode, bookSlug, chapter, verse, snippet, createdAt);
}

@immutable
class AiCitation {
  const AiCitation({
    required this.bookSlug,
    required this.chapter,
    required this.verseStart,
    required this.verseEnd,
    required this.reason,
    this.bookName,
    this.verseText,
  });

  final String bookSlug;
  final int chapter;
  final int verseStart;
  final int verseEnd;
  final String reason;
  final String? bookName;
  final String? verseText;

  factory AiCitation.fromJson(Map<String, dynamic> json) => AiCitation(
        bookSlug: json['bookSlug'] as String,
        chapter: json['chapter'] as int,
        verseStart: json['verseStart'] as int,
        verseEnd: json['verseEnd'] as int,
        reason: json['reason'] as String,
        bookName: json['bookName'] as String?,
        verseText: json['verseText'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'bookSlug': bookSlug,
        'chapter': chapter,
        'verseStart': verseStart,
        'verseEnd': verseEnd,
        'reason': reason,
        if (bookName != null) 'bookName': bookName,
        if (verseText != null) 'verseText': verseText,
      };

  AiCitation copyWith({
    String? bookSlug,
    int? chapter,
    int? verseStart,
    int? verseEnd,
    String? reason,
    String? bookName,
    String? verseText,
  }) =>
      AiCitation(
        bookSlug: bookSlug ?? this.bookSlug,
        chapter: chapter ?? this.chapter,
        verseStart: verseStart ?? this.verseStart,
        verseEnd: verseEnd ?? this.verseEnd,
        reason: reason ?? this.reason,
        bookName: bookName ?? this.bookName,
        verseText: verseText ?? this.verseText,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiCitation &&
          bookSlug == other.bookSlug &&
          chapter == other.chapter &&
          verseStart == other.verseStart &&
          verseEnd == other.verseEnd &&
          reason == other.reason &&
          bookName == other.bookName &&
          verseText == other.verseText;

  @override
  int get hashCode => Object.hash(
        bookSlug,
        chapter,
        verseStart,
        verseEnd,
        reason,
        bookName,
        verseText,
      );
}

@immutable
class RelatedEntity {
  const RelatedEntity({
    required this.name,
    required this.type,
    required this.description,
  });

  final String name;
  final String type;
  final String description;

  factory RelatedEntity.fromJson(Map<String, dynamic> json) => RelatedEntity(
        name: json['name'] as String,
        type: json['type'] as String,
        description: json['description'] as String,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'type': type,
        'description': description,
      };

  RelatedEntity copyWith({
    String? name,
    String? type,
    String? description,
  }) =>
      RelatedEntity(
        name: name ?? this.name,
        type: type ?? this.type,
        description: description ?? this.description,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RelatedEntity &&
          name == other.name &&
          type == other.type &&
          description == other.description;

  @override
  int get hashCode => Object.hash(name, type, description);
}

@immutable
class AiAnswer {
  const AiAnswer({
    required this.query,
    required this.answer,
    required this.citations,
    required this.relatedEntities,
    required this.createdAt,
  });

  final String query;
  final String answer;
  final List<AiCitation> citations;
  final List<RelatedEntity> relatedEntities;
  final DateTime createdAt;

  factory AiAnswer.fromJson(Map<String, dynamic> json) => AiAnswer(
        query: json['query'] as String,
        answer: json['answer'] as String,
        citations: (json['citations'] as List<dynamic>)
            .map((e) => AiCitation.fromJson(e as Map<String, dynamic>))
            .toList(),
        relatedEntities: (json['relatedEntities'] as List<dynamic>)
            .map((e) => RelatedEntity.fromJson(e as Map<String, dynamic>))
            .toList(),
        createdAt: DateTime.parse(json['createdAt'] as String),
      );

  Map<String, dynamic> toJson() => {
        'query': query,
        'answer': answer,
        'citations': citations.map((c) => c.toJson()).toList(),
        'relatedEntities': relatedEntities.map((e) => e.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
      };

  AiAnswer copyWith({
    String? query,
    String? answer,
    List<AiCitation>? citations,
    List<RelatedEntity>? relatedEntities,
    DateTime? createdAt,
  }) =>
      AiAnswer(
        query: query ?? this.query,
        answer: answer ?? this.answer,
        citations: citations ?? this.citations,
        relatedEntities: relatedEntities ?? this.relatedEntities,
        createdAt: createdAt ?? this.createdAt,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiAnswer &&
          query == other.query &&
          answer == other.answer &&
          createdAt == other.createdAt &&
          listEquals(citations, other.citations) &&
          listEquals(relatedEntities, other.relatedEntities);

  @override
  int get hashCode => Object.hash(
        query,
        answer,
        createdAt,
        Object.hashAll(citations),
        Object.hashAll(relatedEntities),
      );
}
