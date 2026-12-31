"""HTML parsers for kinhthanh.httlvn.org book index and chapter pages."""

from __future__ import annotations

import re
from urllib.parse import parse_qs, urlsplit

from bs4 import BeautifulSoup, Tag

from bible_kg.models import Book, CrossRef, Verse
from bible_kg.text_utils import parse_cross_ref_tooltip

_CHAPTER_LINK_RE = re.compile(r"^/?doc-kinh-thanh/([^/]+)/(\d+)/?$")
_VERSE_CLASS_RE = re.compile(r"^.+_\d+_(\d+)$")


def parse_books_from_home(html: str, version: str = "VI1934") -> list[Book]:
    """Extract ordered Bible books from the kinhthanh.httlvn.org homepage HTML."""
    soup = BeautifulSoup(html, "html.parser")
    books_by_slug: dict[str, dict[str, object]] = {}

    for anchor in soup.find_all("a", href=True):
        parts = urlsplit(anchor["href"])
        match = _CHAPTER_LINK_RE.match(parts.path)
        if not match:
            continue

        if parts.query:
            query_versions = parse_qs(parts.query).get("v")
            if query_versions and version not in query_versions:
                continue

        slug = match.group(1)
        chapter = int(match.group(2))
        link_text = " ".join(anchor.get_text(" ", strip=True).split())

        entry = books_by_slug.setdefault(
            slug, {"name": None, "fallback": None, "max_chapter": 0}
        )
        if chapter > int(entry["max_chapter"]):  # type: ignore[arg-type]
            entry["max_chapter"] = chapter

        if link_text:
            if entry["fallback"] is None:
                entry["fallback"] = link_text
            if entry["name"] is None and not link_text.isdigit():
                entry["name"] = link_text

    return [
        Book(
            slug=slug,
            name=str(data["name"] or data["fallback"] or slug),
            testament="OT" if idx < 39 else "NT",
            chapter_count=int(data["max_chapter"]),  # type: ignore[arg-type]
        )
        for idx, (slug, data) in enumerate(books_by_slug.items())
    ]


def _extract_verse_number(verse_el: Tag) -> int | None:
    for cls in verse_el.get("class") or []:
        if cls == "verse":
            continue
        match = _VERSE_CLASS_RE.match(cls)
        if match:
            return int(match.group(1))
    sup = verse_el.find("sup")
    if sup:
        sup_text = sup.get_text(strip=True)
        if sup_text.isdigit():
            return int(sup_text)
    return None


def parse_chapter_html(
    html: str, book_slug: str, chapter: int
) -> tuple[list[Verse], list[CrossRef], dict[int, str]]:
    """Parse verses, cross-references, and section headings from a chapter page."""
    soup = BeautifulSoup(html, "html.parser")
    container = soup.select_one("div.bible-read") or soup

    verses: list[Verse] = []
    cross_refs: list[CrossRef] = []
    headings: dict[int, str] = {}
    pending_heading: str | None = None

    for el in container.find_all(["h3", "span"]):
        if el.name == "h3":
            heading_text = " ".join(el.get_text(" ", strip=True).split())
            if heading_text:
                pending_heading = heading_text
            continue

        if "verse" not in (el.get("class") or []):
            continue

        verse_num = _extract_verse_number(el)
        if verse_num is None:
            continue

        if pending_heading is not None:
            headings[verse_num] = pending_heading
            pending_heading = None

        for anchor in el.select('a[data-toggle="tooltip"]'):
            tooltip = str(anchor.get("title") or "")
            for to_slug, to_ch, to_v_start, to_v_end in parse_cross_ref_tooltip(tooltip):
                cross_refs.append(
                    CrossRef(
                        from_book_slug=book_slug,
                        from_chapter=chapter,
                        from_verse=verse_num,
                        to_book_slug=to_slug,
                        to_chapter=to_ch,
                        to_verse_start=to_v_start,
                        to_verse_end=to_v_end,
                    )
                )

        for tag in el.find_all(["sup", "a"]):
            tag.decompose()

        clean_text = " ".join(el.get_text().split())
        verses.append(
            Verse(
                book_slug=book_slug,
                chapter=chapter,
                verse=verse_num,
                text=clean_text,
            )
        )

    verses.sort(key=lambda v: v.verse)
    return verses, cross_refs, headings
