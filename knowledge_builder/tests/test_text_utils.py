import pytest
from pydantic import ValidationError

from bible_kg.models import (
    Book,
    CrossRef,
    EntityType,
    ExtractedChapterKG,
    ExtractedEntity,
    ExtractedPassageKG,
    ExtractedRelation,
    Passage,
    Verse,
)
from bible_kg.text_utils import (
    BOOK_ABBREV_TO_SLUG,
    normalize_entity_key,
    parse_cross_ref_tooltip,
    strip_vietnamese,
)


def test_strip_vietnamese():
    assert strip_vietnamese("Đức Chúa Trời") == "Duc Chua Troi"
    assert strip_vietnamese("đất hứa") == "dat hua"
    assert strip_vietnamese("Giê-xu Christ") == "Gie-xu Christ"
    assert strip_vietnamese("Sáng-thế Ký") == "Sang-the Ky"
    assert strip_vietnamese("") == ""


def test_normalize_entity_key():
    assert normalize_entity_key("Đức Chúa Giê-xu") == "duc chua gie xu"
    assert normalize_entity_key("  Sáng-thế Ký,  chương 1! ") == "sang the ky chuong 1"
    assert normalize_entity_key("Áp-ra-ham / Áp-ram") == "ap ra ham ap ram"
    assert normalize_entity_key("") == ""


def test_book_abbrev_covers_all_66_slugs():
    expected_slugs = {
        "sa", "xu", "le", "dan", "phu", "gios", "cac", "ru", "1sa", "2sa",
        "1vua", "2vua", "1su", "2su", "exo", "ne", "et", "giop", "tv", "ch",
        "tr", "nha", "es", "gie", "ca", "exe", "da", "os", "gioe", "am",
        "ap", "gio", "mi", "na", "ha", "so", "ag", "xa", "ma",
        "mat", "mac", "lu", "gi", "cv", "ro", "1co", "2co", "ga", "eph",
        "phi", "co", "1te", "2te", "1ti", "2ti", "tit", "phm", "he", "gia",
        "1phi", "2phi", "1gi", "2gi", "3gi", "giu", "kh",
    }
    assert len(expected_slugs) == 66
    assert expected_slugs.issubset(set(BOOK_ABBREV_TO_SLUG.values()))


@pytest.mark.parametrize(
    ("tooltip", "expected"),
    [
        ("2Co 4:6", [("2co", 4, 6, 6)]),
        ("2Phi 3:5-7", [("2phi", 3, 5, 7)]),
        ("Sa 1:1, 3", [("sa", 1, 1, 1), ("sa", 1, 3, 3)]),
        ("Sa 1:1-2, 5", [("sa", 1, 1, 2), ("sa", 1, 5, 5)]),
        ("Sa 1:1; Xu 2:3", [("sa", 1, 1, 1), ("xu", 2, 3, 3)]),
        ("1 Giăng 4:8", [("1gi", 4, 8, 8)]),
        ("Gen 1:1; John 3:16", [("sa", 1, 1, 1), ("gi", 3, 16, 16)]),
        ("", []),
        ("   ", []),
        ("UnknownBook 1:1", []),
        ("malformed text without numbers", []),
        ("Sa 1:1; BadBook 2:3; Xu 4:5", [("sa", 1, 1, 1), ("xu", 4, 5, 5)]),
    ],
)
def test_parse_cross_ref_tooltip(tooltip, expected):
    assert parse_cross_ref_tooltip(tooltip) == expected


def test_entity_type_and_models():
    expected_types = {"PERSON", "PLACE", "EVENT", "THEME", "CONCEPT", "GROUP", "OBJECT"}
    assert {e.value for e in EntityType} == expected_types

    entity = ExtractedEntity(name="Môi-se", type=EntityType.PERSON, aliases=["Moses"])
    assert entity.type == EntityType.PERSON
    assert entity.description == ""

    with pytest.raises(ValidationError):
        ExtractedEntity(name="Invalid", type="INVALID_TYPE")

    rel = ExtractedRelation(source="Môi-se", target="Y-sơ-ra-ên", relation_type="LEADS")
    passage_kg = ExtractedPassageKG(
        start_verse=1,
        end_verse=5,
        summary="Sự sáng tạo",
        entities=[entity],
        relations=[rel],
    )
    chapter_kg = ExtractedChapterKG(passages=[passage_kg])
    assert len(chapter_kg.passages) == 1

    book = Book(slug="sa", name="Sáng-thế Ký", testament="OT", chapter_count=50)
    verse = Verse(book_slug="sa", chapter=1, verse=1, text="Ban đầu Đức Chúa Trời dựng nên trời đất.")
    passage = Passage(book_slug="sa", chapter=1, start_verse=1, end_verse=5)
    cross_ref = CrossRef(
        from_book_slug="sa",
        from_chapter=1,
        from_verse=1,
        to_book_slug="gi",
        to_chapter=1,
        to_verse_start=1,
        to_verse_end=3,
    )
    assert book.testament == "OT"
    assert verse.verse == 1
    assert passage.title is None
    assert cross_ref.source == "httlvn"
