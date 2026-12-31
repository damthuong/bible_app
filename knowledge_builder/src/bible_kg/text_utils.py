"""Vietnamese text normalization and Bible cross-reference parsing utilities."""

from __future__ import annotations

import re
import unicodedata

# Mapping of lowercase, accent-stripped Vietnamese & English book abbreviations/names
# to kinhthanh.httlvn.org canonical slugs (66 books).
_SLUG_ALIASES: dict[str, tuple[str, ...]] = {
    # Old Testament (39)
    "sa": ("sa", "sang", "sang the", "sang the ky", "st", "stk", "gen", "genesis"),
    "xu": ("xu", "xuat", "xuat e dip to", "xuat edipto", "xt", "ex", "exod", "exodus"),
    "le": ("le", "le vi", "le vi ky", "lv", "lev", "leviticus"),
    "dan": ("dan", "dan so", "dan so ky", "ds", "num", "numbers"),
    "phu": ("phu", "phuc", "phuc truyen", "phuc truyen luat le ky", "ptl", "deut", "deuteronomy"),
    "gios": ("gios", "giosue", "gio sue", "gs", "josh", "joshua"),
    "cac": ("cac", "cac quan xet", "quan xet", "qx", "judg", "judges"),
    "ru": ("ru", "rut", "ruth"),
    "1sa": ("1sa", "1 sa", "1sam", "1 sam", "1 samuen", "1 samuel", "1samuel"),
    "2sa": ("2sa", "2 sa", "2sam", "2 sam", "2 samuen", "2 samuel", "2samuel"),
    "1vua": ("1vua", "1 vua", "1v", "1kgs", "1 kgs", "1kings", "1 kings"),
    "2vua": ("2vua", "2 vua", "2v", "2kgs", "2 kgs", "2kings", "2 kings"),
    "1su": ("1su", "1 su", "1 su ky", "1sk", "1chr", "1 chr", "1chronicles", "1 chronicles"),
    "2su": ("2su", "2 su", "2 su ky", "2sk", "2chr", "2 chr", "2chronicles", "2 chronicles"),
    "exo": ("exo", "exora", "e xo ra", "ezra"),
    "ne": ("ne", "nehemi", "ne he mi", "neh", "nehemiah"),
    "et": ("et", "esote", "e xo te", "esth", "esther"),
    "giop": ("giop", "job"),
    "tv": ("tv", "thi", "thi thien", "ps", "psa", "psalm", "psalms"),
    "ch": ("ch", "cham", "cham ngon", "cn", "prov", "proverbs"),
    "tr": ("tr", "truyen", "truyen dao", "td", "eccl", "ecclesiastes"),
    "nha": ("nha", "nha ca", "nc", "song", "sos", "song of songs", "song of solomon"),
    "es": ("es", "esai", "e sai", "is", "isa", "isaiah"),
    "gie": ("gie", "gieremi", "gie re mi", "gr", "jer", "jeremiah"),
    "ca": ("ca", "ca thuong", "ct", "lam", "lamentations"),
    "exe": ("exe", "exechen", "e xe chen", "exc", "ezek", "ezekiel"),
    "da": ("da", "da ni en", "danien", "dn", "daniel"),
    "os": ("os", "ose", "o se", "hos", "hosea"),
    "gioe": ("gioe", "gio en", "gioen", "joel"),
    "am": ("am", "amot", "a mot", "amos"),
    "ap": ("ap", "apdia", "ap dia", "obad", "obadiah"),
    "gio": ("gio", "giona", "gio na", "jon", "jonah"),
    "mi": ("mi", "miche", "mi che", "mic", "micah"),
    "na": ("na", "nahum", "na hum", "nah"),
    "ha": ("ha", "habacuc", "ha ba cuc", "hab", "habakkuk"),
    "so": ("so", "sophoni", "so pho ni", "zeph", "zephaniah"),
    "ag": ("ag", "age", "a ge", "hag", "haggai"),
    "xa": ("xa", "xachari", "xa cha ri", "zech", "zechariah"),
    "ma": ("ma", "malachi", "ma la chi", "mal"),
    # New Testament (27)
    "mat": ("mat", "mathio", "ma thi o", "mt", "matt", "matthew"),
    "mac": ("mac", "mc", "mark", "mk"),
    "lu": ("lu", "luca", "lu ca", "lc", "luke", "lk"),
    "gi": ("gi", "giang", "g", "john", "jn"),
    "cv": ("cv", "cong", "cong vu", "cong vu cac su do", "acts"),
    "ro": ("ro", "roma", "ro ma", "rm", "rom", "romans"),
    "1co": ("1co", "1 co", "1cor", "1 cor", "1 corinto", "1 co rinh to", "1corinthians", "1 corinthians"),
    "2co": ("2co", "2 co", "2cor", "2 cor", "2 corinto", "2 co rinh to", "2corinthians", "2 corinthians"),
    "ga": ("ga", "galati", "ga la ti", "gl", "gal", "galatians"),
    "eph": ("eph", "epheso", "e phe so", "ephesians"),
    "phi": ("phi", "philip", "phi lip", "pl", "phil", "philippians"),
    "co": ("co", "colose", "co lo se", "cl", "col", "colossians"),
    "1te": ("1te", "1 te", "1 thesalonica", "1 te sa lo ni ca", "1thess", "1 thess", "1thessalonians"),
    "2te": ("2te", "2 te", "2 thesalonica", "2 te sa lo ni ca", "2thess", "2 thess", "2thessalonians"),
    "1ti": ("1ti", "1 ti", "1 timothe", "1 ti mo the", "1tim", "1 tim", "1timothy"),
    "2ti": ("2ti", "2 ti", "2 timothe", "2 ti mo the", "2tim", "2 tim", "2timothy"),
    "tit": ("tit", "titus", "ti to"),
    "phm": ("phm", "philemon", "phi le mon", "phlm"),
    "he": ("he", "heboro", "he bo ro", "hb", "heb", "hebrews"),
    "gia": ("gia", "giaco", "gia co", "jas", "james"),
    "1phi": ("1phi", "1 phi", "1 phiero", "1 phi e ro", "1pet", "1 pet", "1peter"),
    "2phi": ("2phi", "2 phi", "2 phiero", "2 phi e ro", "2pet", "2 pet", "2peter"),
    "1gi": ("1gi", "1 gi", "1 giang", "1jn", "1 jn", "1john", "1 john"),
    "2gi": ("2gi", "2 gi", "2 giang", "2jn", "2 jn", "2john", "2 john"),
    "3gi": ("3gi", "3 gi", "3 giang", "3jn", "3 jn", "3john", "3 john"),
    "giu": ("giu", "giude", "giu de", "jude"),
    "kh": ("kh", "khai", "khai huyen", "rev", "revelation"),
}

BOOK_ABBREV_TO_SLUG: dict[str, str] = {
    alias: slug
    for slug, aliases in _SLUG_ALIASES.items()
    for alias in aliases
}

_CLAUSE_RE = re.compile(
    r"^(?P<book>[1-3]?\s*[A-Za-zÀ-ỹà-ỹ.\-\s]+?)\s+(?P<chapter>\d+):(?P<verses>.+)$"
)
_VERSE_RANGE_RE = re.compile(r"^(\d+)(?:\s*[-–]\s*(\d+))?$")


def strip_vietnamese(text: str) -> str:
    """Remove Vietnamese diacritics and convert đ/Đ to d/D."""
    if not text:
        return ""
    text = text.replace("đ", "d").replace("Đ", "D")
    decomposed = unicodedata.normalize("NFKD", text)
    return "".join(ch for ch in decomposed if unicodedata.category(ch) != "Mn")


def normalize_entity_key(name: str) -> str:
    """Normalize an entity name into a canonical lowercase ASCII key."""
    if not name:
        return ""
    stripped = strip_vietnamese(name).lower()
    cleaned = re.sub(r"[^a-z0-9\s]", " ", stripped)
    return " ".join(cleaned.split())


def _resolve_book_slug(raw_book: str) -> str | None:
    key = normalize_entity_key(raw_book)
    if key in BOOK_ABBREV_TO_SLUG:
        return BOOK_ABBREV_TO_SLUG[key]
    compact = key.replace(" ", "")
    return BOOK_ABBREV_TO_SLUG.get(compact)


def parse_cross_ref_tooltip(tooltip: str) -> list[tuple[str, int, int, int]]:
    """Parse a cross-reference tooltip string into (book_slug, chapter, v_start, v_end) tuples.

    Unrecognized or malformed segments are safely skipped. Never raises.
    """
    if not tooltip or not tooltip.strip():
        return []

    results: list[tuple[str, int, int, int]] = []
    for segment in tooltip.split(";"):
        segment = segment.strip()
        if not segment:
            continue
        match = _CLAUSE_RE.match(segment)
        if not match:
            continue

        slug = _resolve_book_slug(match.group("book"))
        if slug is None:
            continue

        chapter = int(match.group("chapter"))
        verses_part = match.group("verses")
        for token in verses_part.split(","):
            token = token.strip()
            if not token:
                continue
            v_match = _VERSE_RANGE_RE.match(token)
            if not v_match:
                continue
            v_start = int(v_match.group(1))
            v_end = int(v_match.group(2)) if v_match.group(2) else v_start
            if v_end < v_start:
                v_start, v_end = v_end, v_start
            results.append((slug, chapter, v_start, v_end))

    return results
