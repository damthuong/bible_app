"""Tests for Knowledge Graph entity & relation merger."""

from __future__ import annotations

import json
import sqlite3

from bible_kg.kg_merger import merge_knowledge_graph
from bible_kg.schema import init_staging_db


def _seed_base_bible_data(conn: sqlite3.Connection) -> tuple[int, int]:
    """Seed books, passages, verses, and cross_references to verify preservation."""
    conn.execute(
        """
        INSERT INTO books (slug, name, testament, chapter_count)
        VALUES ('mat', 'Ma-thi-ơ', 'NT', 28)
        """
    )
    cur1 = conn.execute(
        """
        INSERT INTO passages (book_slug, chapter, start_verse, end_verse, title, summary)
        VALUES ('mat', 1, 1, 17, 'Gia phả', 'Gia phả Chúa Giê-su')
        """
    )
    cur2 = conn.execute(
        """
        INSERT INTO passages (book_slug, chapter, start_verse, end_verse, title, summary)
        VALUES ('mat', 2, 1, 12, 'Các bác sĩ', 'Các bác sĩ tìm Chúa')
        """
    )
    p1_id = int(cur1.lastrowid)
    p2_id = int(cur2.lastrowid)

    conn.execute(
        """
        INSERT INTO verses (book_slug, chapter, verse, passage_id, text)
        VALUES ('mat', 1, 1, ?, 'Gia phả Đức Chúa Jêsus Christ')
        """,
        (p1_id,),
    )
    conn.execute(
        """
        INSERT INTO verses (book_slug, chapter, verse, passage_id, text)
        VALUES ('mat', 2, 1, ?, 'Khi Đức Chúa Jêsus đã sanh tại thành Bết-lê-hem')
        """,
        (p2_id,),
    )
    conn.execute(
        """
        INSERT INTO cross_references (
            from_verse_id, to_book_slug, to_chapter, to_verse_start, to_verse_end, source
        )
        VALUES (1, 'lu', 3, 23, 38, 'httlvn')
        """
    )
    conn.commit()
    return p1_id, p2_id


def test_deduplicates_vietnamese_variants_and_aliases_across_passages():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    p1_id, p2_id = _seed_base_bible_data(conn)

    # Passage 1: accented name + alias; Passage 2: unaccented spelling; Passage 3 (reuse p2): via alias
    conn.execute(
        """
        INSERT INTO raw_entities (passage_id, name, type, aliases_json, description)
        VALUES (?, ?, ?, ?, ?)
        """,
        (
            p1_id,
            "Đức Chúa Jêsus",
            "PERSON",
            json.dumps(["Chúa Giê-su"], ensure_ascii=False),
            "Con Đức Chúa Trời",
        ),
    )
    conn.execute(
        """
        INSERT INTO raw_entities (passage_id, name, type, aliases_json, description)
        VALUES (?, ?, ?, ?, ?)
        """,
        (
            p2_id,
            "Duc Chua Jesus",
            "PERSON",
            json.dumps(["Giê-su"], ensure_ascii=False),
            "Đấng Cứu Thế được nhắc đến trong Tin Lành",
        ),
    )
    conn.execute(
        """
        INSERT INTO raw_entities (passage_id, name, type, aliases_json, description)
        VALUES (?, ?, ?, ?, ?)
        """,
        (
            p2_id,
            "Chúa Giê-su",
            "PERSON",
            json.dumps([], ensure_ascii=False),
            "Ngắn",
        ),
    )
    conn.commit()

    counts = merge_knowledge_graph(conn)

    assert counts["entities"] == 1
    assert counts["entity_passages"] == 2

    entity = conn.execute(
        "SELECT id, name, canonical_name, type, description FROM entities"
    ).fetchone()
    assert entity is not None
    entity_id, name, canonical_name, etype, description = entity
    assert name == "Đức Chúa Jêsus"
    assert canonical_name == "duc chua jesus"
    assert etype == "PERSON"
    assert description == "Đấng Cứu Thế được nhắc đến trong Tin Lành"

    aliases = {
        row[0]
        for row in conn.execute(
            "SELECT alias FROM entity_aliases WHERE entity_id = ?", (entity_id,)
        ).fetchall()
    }
    assert {
        "Đức Chúa Jêsus",
        "Duc Chua Jesus",
        "Chúa Giê-su",
        "Chua Gie-su",
        "Giê-su",
        "Gie-su",
    }.issubset(aliases)
    assert counts["aliases"] == len(aliases)

    passage_links = conn.execute(
        "SELECT passage_id, relevance FROM entity_passages WHERE entity_id = ? ORDER BY passage_id",
        (entity_id,),
    ).fetchall()
    assert [row[0] for row in passage_links] == [p1_id, p2_id]
    assert passage_links[0][1] == 1.0
    assert passage_links[1][1] >= 1.0
    conn.close()


def test_merges_duplicate_relations_and_skips_self_loops_and_unresolved():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    p1_id, p2_id = _seed_base_bible_data(conn)

    conn.executemany(
        """
        INSERT INTO raw_entities (passage_id, name, type, aliases_json, description)
        VALUES (?, ?, ?, ?, ?)
        """,
        [
            (p1_id, "Áp-ra-ham", "PERSON", json.dumps(["Abraham"]), "Tổ phụ"),
            (p1_id, "Đa-vít", "PERSON", json.dumps(["David"]), "Vua Y-sơ-ra-ên"),
            (p2_id, "Abraham", "PERSON", json.dumps([]), "Tổ phụ đức tin"),
            (p2_id, "Đa-vít", "PERSON", json.dumps([]), ""),
        ],
    )
    conn.executemany(
        """
        INSERT INTO raw_relations (passage_id, source_name, target_name, relation_type, description)
        VALUES (?, ?, ?, ?, ?)
        """,
        [
            (p1_id, "Áp-ra-ham", "Đa-vít", "ANCESTOR_OF", "Tổ tiên"),
            (p2_id, "Abraham", "David", "ancestor_of", "Tổ tiên của vua Đa-vít"),
            # Self-loop after alias normalization (Abraham -> Áp-ra-ham)
            (p2_id, "Abraham", "Áp-ra-ham", "SAME_AS", "Should be skipped"),
            # Unresolved endpoint
            (p2_id, "Áp-ra-ham", "Unknown Entity", "KNOWS", "Should be skipped"),
        ],
    )
    conn.commit()

    counts = merge_knowledge_graph(conn)

    assert counts["entities"] == 2
    assert counts["relations"] == 1

    rel = conn.execute(
        """
        SELECT s.name, t.name, r.relation_type, r.description, r.weight
        FROM relations r
        JOIN entities s ON s.id = r.source_entity_id
        JOIN entities t ON t.id = r.target_entity_id
        """
    ).fetchone()
    assert rel is not None
    assert rel[0] == "Áp-ra-ham"
    assert rel[1] == "Đa-vít"
    assert rel[3] == "Tổ tiên của vua Đa-vít"
    assert rel[4] == 2.0
    conn.close()


def test_same_normalized_name_different_types_does_not_raise_integrity_error():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    p1_id, p2_id = _seed_base_bible_data(conn)

    conn.executemany(
        """
        INSERT INTO raw_entities (passage_id, name, type, aliases_json, description)
        VALUES (?, ?, ?, ?, ?)
        """,
        [
            (p1_id, "Giu-đa", "PERSON", json.dumps([]), "Con trai Gia-cốp"),
            (p2_id, "Giu-đa", "PLACE", json.dumps([]), "Xứ Giu-đa"),
        ],
    )
    conn.commit()

    counts = merge_knowledge_graph(conn)

    assert counts["entities"] == 2
    rows = conn.execute(
        "SELECT name, canonical_name, type FROM entities ORDER BY type"
    ).fetchall()
    assert len(rows) == 2
    assert {r[2] for r in rows} == {"PERSON", "PLACE"}
    assert len({r[1] for r in rows}) == 2
    conn.close()


def test_merge_is_idempotent_and_preserves_bible_tables():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    p1_id, p2_id = _seed_base_bible_data(conn)

    conn.executemany(
        """
        INSERT INTO raw_entities (passage_id, name, type, aliases_json, description)
        VALUES (?, ?, ?, ?, ?)
        """,
        [
            (p1_id, "Đức Chúa Jêsus", "PERSON", json.dumps(["Chúa Giê-su"]), "Đấng Christ"),
            (p2_id, "Bết-lê-hem", "PLACE", json.dumps(["Bethlehem"]), "Thành của Đa-vít"),
        ],
    )
    conn.execute(
        """
        INSERT INTO raw_relations (passage_id, source_name, target_name, relation_type, description)
        VALUES (?, ?, ?, ?, ?)
        """,
        (p2_id, "Chúa Giê-su", "Bethlehem", "BORN_IN", "Sanh tại Bết-lê-hem"),
    )
    conn.commit()

    first_counts = merge_knowledge_graph(conn)
    second_counts = merge_knowledge_graph(conn)

    assert first_counts == second_counts
    assert first_counts == {
        "entities": 2,
        "aliases": 7,
        "relations": 1,
        "entity_passages": 2,
    }

    assert conn.execute("SELECT COUNT(*) FROM books").fetchone()[0] == 1
    assert conn.execute("SELECT COUNT(*) FROM passages").fetchone()[0] == 2
    assert conn.execute("SELECT COUNT(*) FROM verses").fetchone()[0] == 2
    assert conn.execute("SELECT COUNT(*) FROM cross_references").fetchone()[0] == 1
    conn.close()


def test_merge_empty_staging_tables_returns_zero_counts():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)

    counts = merge_knowledge_graph(conn)

    assert counts == {
        "entities": 0,
        "aliases": 0,
        "relations": 0,
        "entity_passages": 0,
    }
    conn.close()


def test_merge_clears_stale_entity_embeddings():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    p1_id, _ = _seed_base_bible_data(conn)

    conn.execute(
        """
        INSERT INTO raw_entities (passage_id, name, type, aliases_json, description)
        VALUES (?, 'Đa-vít', 'PERSON', '[]', 'Vua')
        """,
        (p1_id,),
    )
    conn.execute(
        "INSERT INTO entity_embeddings (entity_id, vec) VALUES (1, ?)",
        (b"\x01\x02\x03\x04",),
    )
    conn.commit()

    merge_knowledge_graph(conn)

    remaining = conn.execute("SELECT COUNT(*) FROM entity_embeddings").fetchone()[0]
    assert remaining == 0
    conn.close()
