"""SQLite knowledge database packer, manifest generator, and smoke tester."""

from __future__ import annotations

import gzip
import hashlib
import json
import re
import shutil
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from bible_kg.embedder import DEFAULT_EMBED_MODEL, EMBEDDING_DIM
from bible_kg.schema import SCHEMA_VERSION, init_knowledge_db
from bible_kg.text_utils import strip_vietnamese

_COPY_TABLES: tuple[tuple[str, str], ...] = (
    ("books", "id, slug, name, testament, chapter_count"),
    ("passages", "id, book_slug, chapter, start_verse, end_verse, title, summary"),
    ("verses", "id, book_slug, chapter, verse, passage_id, text"),
    ("entities", "id, name, canonical_name, type, description"),
    ("entity_aliases", "alias, entity_id"),
    (
        "relations",
        "id, source_entity_id, target_entity_id, relation_type, description, weight",
    ),
    ("entity_passages", "entity_id, passage_id, relevance"),
    (
        "cross_references",
        "id, from_verse_id, to_book_slug, to_chapter, to_verse_start, to_verse_end, source",
    ),
    ("passage_embeddings", "passage_id, vec"),
    ("entity_embeddings", "entity_id, vec"),
)


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def pack_knowledge_db(
    staging_db: Path,
    output_db: Path,
    bible_version: str = "VI1934",
    download_url: str = "",
) -> dict[str, Any]:
    """Export a clean read-only bible_knowledge.db, .db.gz, and manifest.json."""
    staging_db = Path(staging_db)
    output_db = Path(output_db)
    if not staging_db.exists():
        raise FileNotFoundError(f"Staging DB not found: {staging_db}")
    if staging_db.resolve() == output_db.resolve():
        raise ValueError("staging_db and output_db must be different files.")

    output_db.parent.mkdir(parents=True, exist_ok=True)
    for suffix in ("", "-wal", "-shm"):
        candidate = Path(f"{output_db}{suffix}")
        if candidate.exists():
            candidate.unlink()

    built_at = datetime.now(timezone.utc).isoformat()
    src_conn = sqlite3.connect(staging_db)
    out_conn = sqlite3.connect(output_db)
    try:
        init_knowledge_db(out_conn)

        for table, cols in _COPY_TABLES:
            rows = src_conn.execute(f"SELECT {cols} FROM {table}").fetchall()
            if rows:
                placeholders = ", ".join("?" for _ in cols.split(","))
                out_conn.executemany(
                    f"INSERT INTO {table} ({cols}) VALUES ({placeholders})",
                    rows,
                )

        verse_rows = out_conn.execute(
            "SELECT id, book_slug, chapter, verse, text FROM verses ORDER BY id"
        ).fetchall()
        if verse_rows:
            fts_rows = [
                (vid, slug, ch, v_num, text, strip_vietnamese(text))
                for vid, slug, ch, v_num, text in verse_rows
            ]
            out_conn.executemany(
                """
                INSERT INTO verses_fts (verse_id, book_slug, chapter, verse, text, text_ascii)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                fts_rows,
            )

        verse_count = int(out_conn.execute("SELECT COUNT(*) FROM verses").fetchone()[0])
        passage_count = int(out_conn.execute("SELECT COUNT(*) FROM passages").fetchone()[0])
        entity_count = int(out_conn.execute("SELECT COUNT(*) FROM entities").fetchone()[0])

        meta_rows = [
            ("schema_version", SCHEMA_VERSION),
            ("bible_version", bible_version),
            ("embedding_model", DEFAULT_EMBED_MODEL),
            ("embedding_dim", str(EMBEDDING_DIM)),
            ("built_at", built_at),
            ("verse_count", str(verse_count)),
            ("passage_count", str(passage_count)),
            ("entity_count", str(entity_count)),
        ]
        out_conn.executemany(
            "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)",
            meta_rows,
        )

        out_conn.commit()
        out_conn.execute("VACUUM")
        out_conn.execute("ANALYZE")
        out_conn.commit()
    finally:
        src_conn.close()
        out_conn.close()

    gz_path = Path(f"{output_db}.gz")
    with output_db.open("rb") as src_f, gzip.open(gz_path, "wb") as gz_f:
        shutil.copyfileobj(src_f, gz_f)

    manifest: dict[str, Any] = {
        "schema_version": SCHEMA_VERSION,
        "bible_version": bible_version,
        "sha256": _sha256_file(output_db),
        "gz_sha256": _sha256_file(gz_path),
        "size_bytes": output_db.stat().st_size,
        "gz_size_bytes": gz_path.stat().st_size,
        "verse_count": verse_count,
        "passage_count": passage_count,
        "entity_count": entity_count,
        "built_at": built_at,
        "download_url": download_url,
    }
    manifest_path = output_db.parent / "manifest.json"
    manifest_path.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    return manifest


def _build_fts_expr(query: str) -> str | None:
    raw_tokens = re.findall(r"\w+", query)
    ascii_tokens = re.findall(r"\w+", strip_vietnamese(query))
    if not raw_tokens and not ascii_tokens:
        return None
    raw_terms = " ".join(f'"{tok}"' for tok in raw_tokens)
    ascii_terms = " ".join(f'"{tok}"' for tok in ascii_tokens)
    if raw_terms and ascii_terms and raw_terms != ascii_terms:
        return f"({raw_terms}) OR ({ascii_terms})"
    return raw_terms or ascii_terms


def smoke_test_db(
    db_path: Path,
    query: str,
    limit: int = 5,
) -> list[dict[str, Any]]:
    """Run an offline FTS5 + entity + cross-reference lookup against bible_knowledge.db."""
    db_path = Path(db_path)
    if not db_path.exists():
        raise FileNotFoundError(f"Knowledge DB not found: {db_path}")

    fts_expr = _build_fts_expr(query)
    if fts_expr is None:
        return []

    conn = sqlite3.connect(db_path)
    try:
        fts_rows = conn.execute(
            """
            SELECT v.passage_id, bm25(verses_fts) AS rank
            FROM verses_fts
            JOIN verses v ON v.id = verses_fts.verse_id
            WHERE verses_fts MATCH ? AND v.passage_id IS NOT NULL
            ORDER BY rank, v.id
            LIMIT ?
            """,
            (fts_expr, limit * 5),
        ).fetchall()
        passage_ids = list(dict.fromkeys(int(row[0]) for row in fts_rows))[:limit]

        if not passage_ids:
            ascii_like = f"%{strip_vietnamese(query).strip().lower()}%"
            raw_like = f"%{query.strip()}%"
            ent_rows = conn.execute(
                """
                SELECT DISTINCT ep.passage_id
                FROM entity_passages ep
                JOIN entities e ON e.id = ep.entity_id
                LEFT JOIN entity_aliases ea ON ea.entity_id = e.id
                WHERE e.canonical_name LIKE ?
                   OR e.name LIKE ?
                   OR ea.alias LIKE ?
                ORDER BY ep.relevance DESC, ep.passage_id
                LIMIT ?
                """,
                (ascii_like, raw_like, raw_like, limit),
            ).fetchall()
            passage_ids = [int(row[0]) for row in ent_rows]

        results: list[dict[str, Any]] = []
        for p_id in passage_ids:
            p_row = conn.execute(
                """
                SELECT p.id, p.book_slug, COALESCE(b.name, p.book_slug),
                       p.chapter, p.start_verse, p.end_verse, p.title, p.summary
                FROM passages p
                LEFT JOIN books b ON b.slug = p.book_slug
                WHERE p.id = ?
                """,
                (p_id,),
            ).fetchone()
            if p_row is None:
                continue

            verse_rows = conn.execute(
                """
                SELECT id, verse, text
                FROM verses
                WHERE passage_id = ?
                ORDER BY verse
                """,
                (p_id,),
            ).fetchall()

            entity_rows = conn.execute(
                """
                SELECT e.id, e.name, e.type, e.description, ep.relevance
                FROM entity_passages ep
                JOIN entities e ON e.id = ep.entity_id
                WHERE ep.passage_id = ?
                ORDER BY ep.relevance DESC, e.id
                """,
                (p_id,),
            ).fetchall()

            xref_rows = conn.execute(
                """
                SELECT v.verse, cr.to_book_slug, cr.to_chapter,
                       cr.to_verse_start, cr.to_verse_end, cr.source
                FROM cross_references cr
                JOIN verses v ON v.id = cr.from_verse_id
                WHERE v.passage_id = ?
                ORDER BY v.verse, cr.id
                """,
                (p_id,),
            ).fetchall()

            results.append(
                {
                    "passage_id": p_row[0],
                    "book_slug": p_row[1],
                    "book_name": p_row[2],
                    "chapter": p_row[3],
                    "start_verse": p_row[4],
                    "end_verse": p_row[5],
                    "title": p_row[6],
                    "summary": p_row[7],
                    "verses": [
                        {"verse_id": r[0], "verse": r[1], "text": r[2]}
                        for r in verse_rows
                    ],
                    "entities": [
                        {
                            "id": r[0],
                            "name": r[1],
                            "type": r[2],
                            "description": r[3],
                            "relevance": r[4],
                        }
                        for r in entity_rows
                    ],
                    "cross_references": [
                        {
                            "from_verse": r[0],
                            "to_book_slug": r[1],
                            "to_chapter": r[2],
                            "to_verse_start": r[3],
                            "to_verse_end": r[4],
                            "source": r[5],
                        }
                        for r in xref_rows
                    ],
                }
            )
        return results
    finally:
        conn.close()
