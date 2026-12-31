import sqlite3

from bible_kg.schema import SCHEMA_VERSION, init_knowledge_db, init_staging_db

EXPECTED_CONTRACT_TABLES = {
    "meta",
    "books",
    "passages",
    "verses",
    "verses_fts",
    "entities",
    "entity_aliases",
    "relations",
    "entity_passages",
    "cross_references",
    "passage_embeddings",
    "entity_embeddings",
}

EXPECTED_STAGING_TABLES = {
    "chapter_checkpoints",
    "raw_entities",
    "raw_relations",
}


def _get_tables(conn: sqlite3.Connection) -> set[str]:
    rows = conn.execute(
        "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')"
    ).fetchall()
    return {
        row[0]
        for row in rows
        if not row[0].startswith("sqlite_") and not row[0].startswith("verses_fts_")
    }


def _get_indexes(conn: sqlite3.Connection) -> set[str]:
    rows = conn.execute(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND name NOT LIKE 'sqlite_%'"
    ).fetchall()
    return {row[0] for row in rows}


def test_schema_version():
    assert SCHEMA_VERSION == "1"


def test_init_knowledge_db_creates_all_contract_tables_and_indexes_idempotently():
    conn = sqlite3.connect(":memory:")
    init_knowledge_db(conn)
    init_knowledge_db(conn)  # idempotent

    tables = _get_tables(conn)
    assert EXPECTED_CONTRACT_TABLES.issubset(tables)

    indexes = _get_indexes(conn)
    assert len(indexes) >= 7
    conn.close()


def test_verses_fts_accented_and_unaccented_match():
    conn = sqlite3.connect(":memory:")
    init_knowledge_db(conn)

    conn.execute(
        """
        INSERT INTO verses_fts(verse_id, book_slug, chapter, verse, text, text_ascii)
        VALUES (?, ?, ?, ?, ?, ?)
        """,
        (
            1,
            "sang-the-ky",
            1,
            1,
            "Ban đầu Đức Chúa Trời dựng nên trời đất.",
            "Ban dau Duc Chua Troi dung nen troi dat.",
        ),
    )

    accented_hits = conn.execute(
        "SELECT verse_id FROM verses_fts WHERE verses_fts MATCH ?",
        ("Đức Chúa Trời",),
    ).fetchall()
    assert [r[0] for r in accented_hits] == [1]

    ascii_hits = conn.execute(
        "SELECT verse_id FROM verses_fts WHERE verses_fts MATCH ?",
        ("duc chua troi",),
    ).fetchall()
    assert [r[0] for r in ascii_hits] == [1]
    conn.close()


def test_init_staging_db_creates_contract_and_staging_tables():
    conn = sqlite3.connect(":memory:")
    init_staging_db(conn)
    init_staging_db(conn)  # idempotent

    tables = _get_tables(conn)
    assert (EXPECTED_CONTRACT_TABLES | EXPECTED_STAGING_TABLES).issubset(tables)
    conn.close()
