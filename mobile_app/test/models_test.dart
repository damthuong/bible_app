import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/models/bible_models.dart';

void main() {
  group('ReadingPosition', () {
    test('defaultPosition matches VI1934 sa 1:1', () {
      expect(
        ReadingPosition.defaultPosition,
        const ReadingPosition(
          versionCode: 'VI1934',
          bookSlug: 'sa',
          chapter: 1,
          anchorVerse: 1,
        ),
      );
    });

    test('JSON round-trip and equality', () {
      const pos = ReadingPosition(
        versionCode: 'NVB',
        bookSlug: 'gi',
        chapter: 3,
        anchorVerse: 16,
      );
      final restored = ReadingPosition.fromJson(pos.toJson());
      expect(restored, pos);
      expect(restored.hashCode, pos.hashCode);
      expect(restored.copyWith(anchorVerse: 17).anchorVerse, 17);
    });
  });

  group('Bible models JSON round-trip', () {
    test('BibleVersion, BibleBook, BibleVerse, ChapterData', () {
      const version = BibleVersion(code: 'VI1934', name: 'Truyền Thống 1925');
      expect(BibleVersion.fromJson(version.toJson()), version);

      const book = BibleBook(
        id: 1,
        slug: 'sa',
        name: 'Sáng-thế Ký',
        testament: 'OT',
        chapterCount: 50,
      );
      expect(BibleBook.fromJson(book.toJson()), book);

      const chapter = ChapterData(
        versionCode: 'VI1934',
        bookSlug: 'sa',
        chapter: 1,
        bookName: 'Sáng-thế Ký',
        verses: [
          BibleVerse(
            verse: 1,
            text: 'Ban đầu Đức Chúa Trời dựng nên trời đất.',
            heading: 'Sự sáng tạo',
          ),
          BibleVerse(
            verse: 2,
            text: 'Vả, đất là vô-hình và trống-không.',
          ),
        ],
      );
      final restored = ChapterData.fromJson(chapter.toJson());
      expect(restored, chapter);
      expect(restored.hashCode, chapter.hashCode);
    });

    test('Bookmark JSON round-trip', () {
      final bookmark = Bookmark(
        versionCode: 'VI1934',
        bookSlug: 'th',
        chapter: 23,
        verse: 1,
        snippet: 'Đức Giê-hô-va là Đấng chăn-giữ tôi',
        createdAt: DateTime.utc(2026, 12, 31, 5, 0, 0),
      );
      final restored = Bookmark.fromJson(bookmark.toJson());
      expect(restored, bookmark);
      expect(restored.hashCode, bookmark.hashCode);
    });
  });

  group('AI models JSON round-trip', () {
    test('AiCitation, RelatedEntity, AiAnswer', () {
      const citation = AiCitation(
        bookSlug: 'sa',
        chapter: 1,
        verseStart: 1,
        verseEnd: 3,
        reason: 'Sáng tạo trời đất và ánh sáng',
        bookName: 'Sáng-thế Ký',
        verseText: 'Ban đầu Đức Chúa Trời dựng nên trời đất.',
      );
      expect(AiCitation.fromJson(citation.toJson()), citation);

      const entity = RelatedEntity(
        name: 'Đức Chúa Trời',
        type: 'Deity',
        description: 'Đấng Tạo Hóa',
      );
      expect(RelatedEntity.fromJson(entity.toJson()), entity);

      final answer = AiAnswer(
        query: 'Ai dựng nên trời đất?',
        answer: 'Ban đầu Đức Chúa Trời dựng nên trời đất.',
        citations: const [citation],
        relatedEntities: const [entity],
        createdAt: DateTime.utc(2026, 12, 31, 5, 30, 0),
      );
      final restored = AiAnswer.fromJson(answer.toJson());
      expect(restored, answer);
      expect(restored.hashCode, answer.hashCode);
    });
  });

  group('stripVietnamese', () {
    test('folds Vietnamese accents and đ/Đ', () {
      expect(
        stripVietnamese('Đức Chúa Trời dựng nên trời đất'),
        'Duc Chua Troi dung nen troi dat',
      );
      expect(stripVietnamese(''), '');
      expect(stripVietnamese('Á Ả Ã À Ạ Ă Ắ Ặ Â Ấ Ậ Ê Ế Ệ Ô Ố Ộ Ơ Ớ Ợ Ư Ứ Ự Ý Ỳ Ỹ Ỷ Ỵ đ Đ'),
          'A A A A A A A A A A A E E E O O O O O O U U U Y Y Y Y Y d D');
    });
  });
}
