"""Tests for chapter-level Knowledge Graph extractor (gemini-3.1-flash-lite)."""

from __future__ import annotations

import json
import sqlite3
from types import SimpleNamespace

import pytest
from pydantic import ValidationError

from bible_kg.kg_extractor import (
    DEFAULT_KG_MODEL,
    build_chapter_prompt,
    extract_chapter_kg,
    run_extract_stage,
)
from bible_kg.models import (
    EntityType,
    ExtractedChapterKG,
    ExtractedEntity,
    ExtractedPassageKG,
    ExtractedRelation,
    Passage,
    Verse,
)
from bible_kg.schema import init_staging_db


class _FakeHttpError(Exception):
    def __init__(self, message: str, code: int) -> None:
        super().__init__(message)
        self.code = code


class _FakeModels:
    def __init__(self, handler) -> None:
        self._handler = handler
        self.calls: list[dict] = []

    def generate_content(self, *, model: str, contents: str, config: dict):
        self.calls.append({"model": model, "contents": contents, "config": config})
        return self._handler(model=model, contents=contents, config=config)


class _FakeClient:
    def __init__(self, handler) -> None:
        self.models = _FakeModels(handler)


def _sample_chapter_payload(start_v1: int = 1, end_v1: int = 2) -> ExtractedChapterKG:
    return ExtractedChapterKG(
        passages=[
            ExtractedPassageKG(
                start_verse=start_v1,
                end_verse=end_v1,
                summary="Đức Chúa Trời dựng nên trời đất.",
                entities=[
                    ExtractedEntity(
                        name="Đức Chúa Trời",
                        type=EntityType.PERSON,
                        aliases=["Chúa", "Thượng Đế"],
                        description="Đấng Sáng Tạo",
                    ),
                    ExtractedEntity(
                        name="Trời đất",
                        type=EntityType.PLACE,
                        aliases=[],
                        description="Vũ trụ được tạo dựng",
                    ),
                ],
                relations=[
                    ExtractedRelation(
                        source="Đức Chúa Trời",
                        target="Trời đất",
                        relation_type="CREATED",
                        description="Đức Chúa Trời dựng nên trời đất",
                    )
                ],
            )
        ]
    )


def _seed_chapter(
    conn: sqlite3.Connection,
    book_slug: str,
    book_name: str,
    chapter: int,
    passages_spec: list[tuple[int, int, str | None]],
) -> list[int]:
    conn.execute(
        """
        INSERT OR IGNORE INTO books (slug, name, testament, chapter_count)
        VALUES (?, ?, 'OT', 50)
        """,
        (book_slug, book_name),
    )
    passage_ids: list[int] = []
    for start_v, end_v, title in passages_spec:
        cur = conn.execute(
            """
            INSERT INTO passages (book_slug, chapter, start_verse, end_verse, title)
            VALUES (?, ?, ?, ?, ?)
            """,
            (book_slug, chapter, start_v, end_v, title),
        )
        p_id = cur.lastrowid
        assert p_id is not None
        passage_ids.append(p_id)
        for v_num in range(start_v, end_v + 1):
            conn.execute(
                """
                INSERT INTO verses (book_slug, chapter, verse, passage_id, text)
                VALUES (?, ?, ?, ?, ?)
                """,
                (book_slug, chapter, v_num, p_id, f"Nội dung câu {v_num}."),
            )
    conn.commit()
    return passage_ids


def test_build_chapter_prompt_includes_passages_verses_and_entity_types():
    assert DEFAULT_KG_MODEL == "gemini-3.1-flash-lite"

    passages = [
        Passage(
            book_slug="sa",
            chapter=1,
            start_verse=1,
            end_verse=2,
            title="Tạo thành trời đất",
        )
    ]
    verses_by_passage = {
        1: [
            Verse("sa", 1, 1, "Ban đầu Đức Chúa Trời dựng nên trời đất."),
            Verse("sa", 1, 2, "Vả, đất là vô hình và trống không."),
        ]
    }

    prompt = build_chapter_prompt("Sáng-thế Ký", 1, passages, verses_by_passage)
    assert "Sáng-thế Ký" in prompt
    assert "1-2" in prompt
    assert "Tạo thành trời đất" in prompt
    assert "Ban đầu Đức Chúa Trời dựng nên trời đất." in prompt
    for et in EntityType:
        assert et.value in prompt


def test_extract_chapter_kg_uses_structured_schema_and_parses_json_fallback():
    payload = _sample_chapter_payload()

    def handler(**kwargs):
        return SimpleNamespace(parsed=None, text=payload.model_dump_json())

    client = _FakeClient(handler)
    passages = [Passage("sa", 1, 1, 2, title="Tạo thành trời đất")]
    verses_by_passage = {1: [Verse("sa", 1, 1, "Câu 1"), Verse("sa", 1, 2, "Câu 2")]}

    result = extract_chapter_kg(
        client,
        "Sáng-thế Ký",
        1,
        passages,
        verses_by_passage,
        sleep_fn=lambda _: None,
    )

    assert result == payload
    assert len(client.models.calls) == 1
    call = client.models.calls[0]
    assert call["model"] == "gemini-3.1-flash-lite"
    assert call["config"]["response_mime_type"] == "application/json"
    assert call["config"]["response_schema"] is ExtractedChapterKG


def test_extract_chapter_kg_retries_on_429_with_exponential_backoff():
    payload = _sample_chapter_payload()
    attempts = 0
    sleeps: list[float] = []

    def handler(**kwargs):
        nonlocal attempts
        attempts += 1
        if attempts <= 2:
            raise _FakeHttpError("429 Too Many Requests", code=429)
        return SimpleNamespace(parsed=payload, text=None)

    client = _FakeClient(handler)
    passages = [Passage("sa", 1, 1, 2, title="Tạo thành trời đất")]
    verses_by_passage = {1: [Verse("sa", 1, 1, "Câu 1"), Verse("sa", 1, 2, "Câu 2")]}

    result = extract_chapter_kg(
        client,
        "Sáng-thế Ký",
        1,
        passages,
        verses_by_passage,
        max_retries=5,
        base_backoff=2.0,
        sleep_fn=sleeps.append,
    )

    assert result == payload
    assert attempts == 3
    assert sleeps == [2.0, 4.0]


def test_extract_chapter_kg_exhausted_retries_and_invalid_json_raise():
    sleeps: list[float] = []

    def always_503(**kwargs):
        raise _FakeHttpError("503 Service Unavailable", code=503)

    client_503 = _FakeClient(always_503)
    passages = [Passage("sa", 1, 1, 2)]
    verses_by_passage = {1: [Verse("sa", 1, 1, "Câu 1")]}

    with pytest.raises(_FakeHttpError):
        extract_chapter_kg(
            client_503,
            "Sáng-thế Ký",
            1,
            passages,
            verses_by_passage,
            max_retries=2,
            base_backoff=1.5,
            sleep_fn=sleeps.append,
        )
    assert sleeps == [1.5, 3.0]
    assert len(client_503.models.calls) == 3

    def bad_json(**kwargs):
        return SimpleNamespace(parsed=None, text="{not valid json")

    client_bad = _FakeClient(bad_json)
    with pytest.raises(ValidationError):
        extract_chapter_kg(
            client_bad,
            "Sáng-thế Ký",
            1,
            passages,
            verses_by_passage,
            max_retries=3,
            sleep_fn=lambda _: None,
        )
    assert len(client_bad.models.calls) == 1


def test_run_extract_stage_persists_kg_and_checkpoint_done():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    passage_ids = _seed_chapter(conn, "sa", "Sáng-thế Ký", 1, [(1, 2, "Tạo dựng")])

    payload = _sample_chapter_payload(1, 2)
    client = _FakeClient(lambda **_: SimpleNamespace(parsed=payload, text=None))

    stats = run_extract_stage(conn, client, rpm=15, sleep_fn=lambda _: None)
    assert stats == {"processed": 1, "skipped": 0, "failed": 0}

    summary = conn.execute(
        "SELECT summary FROM passages WHERE id = ?", (passage_ids[0],)
    ).fetchone()[0]
    assert summary == "Đức Chúa Trời dựng nên trời đất."

    raw_entities = conn.execute(
        "SELECT passage_id, name, type, aliases_json, description FROM raw_entities ORDER BY id"
    ).fetchall()
    assert len(raw_entities) == 2
    assert raw_entities[0][0] == passage_ids[0]
    assert raw_entities[0][1] == "Đức Chúa Trời"
    assert raw_entities[0][2] == "PERSON"
    assert json.loads(raw_entities[0][3]) == ["Chúa", "Thượng Đế"]

    raw_relations = conn.execute(
        "SELECT passage_id, source_name, target_name, relation_type FROM raw_relations"
    ).fetchall()
    assert raw_relations == [
        (passage_ids[0], "Đức Chúa Trời", "Trời đất", "CREATED")
    ]

    ckpt = conn.execute(
        """
        SELECT status, updated_at FROM chapter_checkpoints
        WHERE book_slug = 'sa' AND chapter = 1 AND stage = 'extract-kg'
        """
    ).fetchone()
    assert ckpt is not None
    assert ckpt[0] == "done"
    assert ckpt[1]
    conn.close()


def test_run_extract_stage_does_not_mark_failed_chapter_done_and_resumes():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    p_ch1 = _seed_chapter(conn, "sa", "Sáng-thế Ký", 1, [(1, 2, "Chương 1")])
    p_ch2 = _seed_chapter(conn, "sa", "Sáng-thế Ký", 2, [(1, 2, "Chương 2")])

    fail_ch2 = True

    def handler(*, contents: str, **kwargs):
        if "Nội dung câu 1." in contents and "Chương 2" in contents and fail_ch2:
            return SimpleNamespace(parsed=None, text="{truncated json")
        return SimpleNamespace(parsed=_sample_chapter_payload(1, 2), text=None)

    client = _FakeClient(handler)
    stats1 = run_extract_stage(conn, client, rpm=15, sleep_fn=lambda _: None)
    assert stats1 == {"processed": 1, "skipped": 0, "failed": 1}

    ckpts1 = conn.execute(
        "SELECT chapter, status FROM chapter_checkpoints WHERE book_slug = 'sa' ORDER BY chapter"
    ).fetchall()
    assert ckpts1 == [(1, "done")]

    ch2_summary = conn.execute(
        "SELECT summary FROM passages WHERE id = ?", (p_ch2[0],)
    ).fetchone()[0]
    assert ch2_summary is None

    # Resume with ch2 now succeeding; ch1 must be skipped cleanly
    fail_ch2 = False
    client.models.calls.clear()
    stats2 = run_extract_stage(conn, client, rpm=15, sleep_fn=lambda _: None)
    assert stats2 == {"processed": 1, "skipped": 1, "failed": 0}
    assert len(client.models.calls) == 1
    assert "Chương 2" in client.models.calls[0]["contents"]

    ckpts2 = conn.execute(
        "SELECT chapter, status FROM chapter_checkpoints WHERE book_slug = 'sa' ORDER BY chapter"
    ).fetchall()
    assert ckpts2 == [(1, "done"), (2, "done")]
    assert (
        conn.execute(
            "SELECT summary FROM passages WHERE id = ?", (p_ch1[0],)
        ).fetchone()[0]
        is not None
    )
    assert (
        conn.execute(
            "SELECT summary FROM passages WHERE id = ?", (p_ch2[0],)
        ).fetchone()[0]
        is not None
    )
    conn.close()


def test_run_extract_stage_applies_book_filter_and_rpm_pacing():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    _seed_chapter(conn, "sa", "Sáng-thế Ký", 1, [(1, 2, "Sa 1")])
    _seed_chapter(conn, "sa", "Sáng-thế Ký", 2, [(1, 2, "Sa 2")])
    _seed_chapter(conn, "gi", "Giăng", 1, [(1, 2, "Gi 1")])

    sleeps: list[float] = []
    client = _FakeClient(
        lambda **_: SimpleNamespace(parsed=_sample_chapter_payload(1, 2), text=None)
    )

    stats = run_extract_stage(
        conn,
        client,
        rpm=15,
        book_filter=["sa"],
        sleep_fn=sleeps.append,
    )
    assert stats == {"processed": 2, "skipped": 0, "failed": 0}
    assert len(client.models.calls) == 2
    assert sleeps == [4.0]
    conn.close()
