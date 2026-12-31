"""Passage chunking along section headings with bounded verse windows."""

from __future__ import annotations

from bible_kg.models import Passage, Verse


def chunk_chapter_into_passages(
    book_slug: str,
    chapter: int,
    verses: list[Verse],
    headings: dict[int, str],
    max_verses: int = 10,
) -> list[Passage]:
    """Split chapter verses into passages by headings, capping each window at max_verses."""
    if max_verses < 1:
        raise ValueError("max_verses must be >= 1")
    if not verses:
        return []

    ordered_verses = sorted(verses, key=lambda v: v.verse)
    sections: list[tuple[str | None, list[Verse]]] = []
    current_title: str | None = None
    current_verses: list[Verse] = []

    for verse in ordered_verses:
        if verse.verse in headings:
            if current_verses:
                sections.append((current_title, current_verses))
            current_title = headings[verse.verse]
            current_verses = [verse]
        else:
            current_verses.append(verse)

    if current_verses:
        sections.append((current_title, current_verses))

    passages: list[Passage] = []
    for title, sec_verses in sections:
        for start in range(0, len(sec_verses), max_verses):
            window = sec_verses[start : start + max_verses]
            passages.append(
                Passage(
                    book_slug=book_slug,
                    chapter=chapter,
                    start_verse=window[0].verse,
                    end_verse=window[-1].verse,
                    title=title,
                )
            )

    return passages
