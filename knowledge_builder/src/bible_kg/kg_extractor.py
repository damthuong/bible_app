"""Chapter-level Knowledge Graph extraction using Gemini structured JSON output."""

from __future__ import annotations

import json
import sqlite3
import time
from collections.abc import Callable
from datetime import datetime, timezone
from typing import Any

import httpx

from bible_kg.models import (
    EntityType,
    ExtractedChapterKG,
    ExtractedPassageKG,
    Passage,
    Verse,
)
from bible_kg.schema import init_staging_db

DEFAULT_KG_MODEL = "gemini-3.1-flash-lite"

_ENTITY_TYPES_LIST = ", ".join(et.value for et in EntityType)
_TRANSIENT_TOKENS = (
    "429",
    "rate limit",
    "resource_exhausted",
    "quota",
    "500",
    "502",
    "503",
    "504",
    "unavailable",
    "timeout",
    "timed out",
    "connection",
)


def _resolve_passage_verses(
    idx: int,
    passage: Passage,
    verses_by_passage: dict[int, list[Verse]],
) -> list[Verse]:
    """Resolve verses for a passage regardless of whether keys are 0-based index, start_verse, or DB id."""
    if 0 in verses_by_passage:
        return verses_by_passage.get(idx, [])

    direct = verses_by_passage.get(passage.start_verse)
    if direct is not None and (
        not direct
        or all(passage.start_verse <= v.verse <= passage.end_verse for v in direct)
    ):
        return direct

    matched = [
        v
        for group in verses_by_passage.values()
        for v in group
        if passage.start_verse <= v.verse <= passage.end_verse
    ]
    if matched:
        return sorted(matched, key=lambda v: v.verse)
    return verses_by_passage.get(idx, [])


def build_chapter_prompt(
    book_name: str,
    chapter: int,
    passages: list[Passage],
    verses_by_passage: dict[int, list[Verse]],
) -> str:
    """Build a concise Vietnamese prompt packing all passages of a chapter."""
    lines = [
        f"Trích xuất đồ thị tri thức Kinh Thánh cho {book_name} chương {chapter}.",
        "Với mỗi đoạn dưới đây, trả về JSON đúng schema ExtractedChapterKG gồm:",
        "- start_verse, end_verse khớp đúng phạm vi câu của đoạn.",
        "- summary: tóm tắt 1-2 câu tiếng Việt súc tích.",
        f"- entities: thực thể (name, type thuộc [{_ENTITY_TYPES_LIST}], aliases, description ngắn).",
        "- relations: quan hệ giữa thực thể (source, target, relation_type, description).",
        "",
    ]

    for idx, passage in enumerate(passages):
        heading = f" — {passage.title}" if passage.title else ""
        lines.append(f"### Đoạn {passage.start_verse}-{passage.end_verse}{heading}")
        for verse in _resolve_passage_verses(idx, passage, verses_by_passage):
            lines.append(f"Câu {verse.verse}: {verse.text}")
        lines.append("")

    return "\n".join(lines).strip()


def _extract_status_code(exc: Exception) -> int | None:
    code = getattr(exc, "code", None)
    if isinstance(code, int):
        return code
    status_code = getattr(exc, "status_code", None)
    return status_code if isinstance(status_code, int) else None


def _is_transient_error(exc: Exception) -> bool:
    if isinstance(
        exc,
        (ConnectionError, TimeoutError, httpx.TransportError, httpx.TimeoutException),
    ):
        return True
    code = _extract_status_code(exc)
    if code is not None:
        return code == 429 or 500 <= code < 600
    msg = str(exc).lower()
    return any(tok in msg for tok in _TRANSIENT_TOKENS)


def _is_fatal_config_error(exc: Exception) -> bool:
    code = _extract_status_code(exc)
    return code in (401, 403) or isinstance(exc, (TypeError, AttributeError))


def _parse_response(response: Any) -> ExtractedChapterKG:
    parsed = getattr(response, "parsed", None)
    if parsed is not None:
        if isinstance(parsed, ExtractedChapterKG):
            return parsed
        return ExtractedChapterKG.model_validate(parsed)

    raw_text = getattr(response, "text", None) or ""
    return ExtractedChapterKG.model_validate_json(raw_text)


def extract_chapter_kg(
    client: Any,
    book_name: str,
    chapter: int,
    passages: list[Passage],
    verses_by_passage: dict[int, list[Verse]],
    model: str = DEFAULT_KG_MODEL,
    max_retries: int = 5,
    base_backoff: float = 2.0,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> ExtractedChapterKG:
    """Extract structured KG for all passages of a single chapter with retry backoff."""
    if max_retries < 0:
        raise ValueError("max_retries must be >= 0")

    prompt = build_chapter_prompt(book_name, chapter, passages, verses_by_passage)
    config = {
        "response_mime_type": "application/json",
        "response_schema": ExtractedChapterKG,
    }

    for attempt in range(max_retries + 1):
        try:
            response = client.models.generate_content(
                model=model,
                contents=prompt,
                config=config,
            )
            return _parse_response(response)
        except Exception as exc:
            if attempt >= max_retries or not _is_transient_error(exc):
                raise
            sleep_fn(base_backoff * (2**attempt))

    raise RuntimeError("Unreachable retry loop termination")


def _match_passage_id(
    extracted: ExtractedPassageKG,
    index: int,
    db_passages: list[tuple[int, Passage]],
) -> int | None:
    """Match an extracted passage back to its staging DB passage id."""
    for p_id, passage in db_passages:
        if (
            passage.start_verse == extracted.start_verse
            and passage.end_verse == extracted.end_verse
        ):
            return p_id
    for p_id, passage in db_passages:
        if (
            passage.start_verse <= extracted.end_verse
            and extracted.start_verse <= passage.end_verse
        ):
            return p_id
    if 0 <= index < len(db_passages):
        return db_passages[index][0]
    return db_passages[0][0] if db_passages else None


def _save_chapter_kg(
    conn: sqlite3.Connection,
    book_slug: str,
    chapter: int,
    db_passages: list[tuple[int, Passage]],
    kg: ExtractedChapterKG,
) -> None:
    passage_ids = [p_id for p_id, _ in db_passages]
    now_iso = datetime.now(timezone.utc).isoformat()

    with conn:
        if passage_ids:
            placeholders = ",".join("?" for _ in passage_ids)
            conn.execute(
                f"DELETE FROM raw_entities WHERE passage_id IN ({placeholders})",
                passage_ids,
            )
            conn.execute(
                f"DELETE FROM raw_relations WHERE passage_id IN ({placeholders})",
                passage_ids,
            )

        for idx, ext_passage in enumerate(kg.passages):
            p_id = _match_passage_id(ext_passage, idx, db_passages)
            if p_id is None:
                continue
            conn.execute(
                "UPDATE passages SET summary = ? WHERE id = ?",
                (ext_passage.summary, p_id),
            )
            for entity in ext_passage.entities:
                conn.execute(
                    """
                    INSERT INTO raw_entities (passage_id, name, type, aliases_json, description)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    (
                        p_id,
                        entity.name,
                        entity.type.value,
                        json.dumps(entity.aliases, ensure_ascii=False),
                        entity.description,
                    ),
                )
            for rel in ext_passage.relations:
                conn.execute(
                    """
                    INSERT INTO raw_relations (passage_id, source_name, target_name, relation_type, description)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    (
                        p_id,
                        rel.source,
                        rel.target,
                        rel.relation_type,
                        rel.description,
                    ),
                )

        conn.execute(
            """
            INSERT OR REPLACE INTO chapter_checkpoints (book_slug, chapter, stage, status, updated_at)
            VALUES (?, ?, 'extract-kg', 'done', ?)
            """,
            (book_slug, chapter, now_iso),
        )


def _load_chapter_inputs(
    conn: sqlite3.Connection,
    book_slug: str,
    chapter: int,
) -> tuple[list[tuple[int, Passage]], dict[int, list[Verse]]]:
    p_rows = conn.execute(
        """
        SELECT id, book_slug, chapter, start_verse, end_verse, title, summary
        FROM passages
        WHERE book_slug = ? AND chapter = ?
        ORDER BY start_verse, id
        """,
        (book_slug, chapter),
    ).fetchall()
    db_passages = [
        (row[0], Passage(row[1], row[2], row[3], row[4], row[5], row[6]))
        for row in p_rows
    ]

    v_rows = conn.execute(
        """
        SELECT book_slug, chapter, verse, passage_id, text
        FROM verses
        WHERE book_slug = ? AND chapter = ?
        ORDER BY verse
        """,
        (book_slug, chapter),
    ).fetchall()

    verses_by_passage: dict[int, list[Verse]] = {
        p.start_verse: [] for _, p in db_passages
    }
    id_to_start = {p_id: p.start_verse for p_id, p in db_passages}

    for b_slug, ch, v_num, p_id, text in v_rows:
        verse = Verse(b_slug, ch, v_num, text)
        target_key = id_to_start.get(p_id)
        if target_key is None:
            for _, p in db_passages:
                if p.start_verse <= v_num <= p.end_verse:
                    target_key = p.start_verse
                    break
        if target_key is not None:
            verses_by_passage[target_key].append(verse)

    return db_passages, verses_by_passage


def run_extract_stage(
    conn: sqlite3.Connection,
    client: Any,
    rpm: int = 15,
    book_filter: list[str] | None = None,
    model: str = DEFAULT_KG_MODEL,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> dict[str, int]:
    """Run resumable chapter-level KG extraction across all pending chapters."""
    if rpm < 0:
        raise ValueError("rpm must be >= 0")

    init_staging_db(conn)

    if book_filter is not None and not book_filter:
        return {"processed": 0, "skipped": 0, "failed": 0}

    where_clause = ""
    params: tuple[Any, ...] = ()
    if book_filter is not None:
        placeholders = ",".join("?" for _ in book_filter)
        where_clause = f"WHERE p.book_slug IN ({placeholders})"
        params = tuple(book_filter)

    chapters = conn.execute(
        f"""
        SELECT DISTINCT p.book_slug, p.chapter, COALESCE(b.name, p.book_slug)
        FROM passages p
        LEFT JOIN books b ON b.slug = p.book_slug
        {where_clause}
        ORDER BY COALESCE(b.id, 0), p.book_slug, p.chapter
        """,
        params,
    ).fetchall()

    processed = 0
    skipped = 0
    failed = 0
    api_calls_made = 0

    for book_slug, chapter, book_name in chapters:
        done = conn.execute(
            """
            SELECT 1 FROM chapter_checkpoints
            WHERE book_slug = ? AND chapter = ? AND stage = 'extract-kg' AND status = 'done'
            """,
            (book_slug, chapter),
        ).fetchone()
        if done is not None:
            skipped += 1
            continue

        if api_calls_made > 0 and rpm > 0:
            sleep_fn(60.0 / rpm)

        db_passages, verses_by_passage = _load_chapter_inputs(conn, book_slug, chapter)
        passages = [p for _, p in db_passages]
        api_calls_made += 1

        try:
            kg = extract_chapter_kg(
                client=client,
                book_name=book_name,
                chapter=chapter,
                passages=passages,
                verses_by_passage=verses_by_passage,
                model=model,
                sleep_fn=sleep_fn,
            )
            _save_chapter_kg(conn, book_slug, chapter, db_passages, kg)
            processed += 1
        except Exception as exc:
            if _is_fatal_config_error(exc):
                raise
            failed += 1

    return {"processed": processed, "skipped": skipped, "failed": failed}
