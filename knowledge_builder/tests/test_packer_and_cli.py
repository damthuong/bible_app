from __future__ import annotations

import gzip
import hashlib
import json
import sqlite3
from pathlib import Path

import httpx
import pytest
import respx
from typer.testing import CliRunner

from bible_kg.cli import app
from bible_kg.embedder import EMBEDDING_DIM, quantize_l2_int8
from bible_kg.models import (
    EntityType,
    ExtractedChapterKG,
    ExtractedEntity,
    ExtractedPassageKG,
    ExtractedRelation,
)
from bible_kg.packer import pack_knowledge_db, smoke_test_db
from bible_kg.schema import SCHEMA_VERSION, init_staging_db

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


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _get_user_tables(conn: sqlite3.Connection) -> set[str]:
    rows = conn.execute(
        "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')"
    ).fetchall()
    return {
        row[0]
        for row in rows
        if not row[0].startswith("sqlite_") and not row[0].startswith("verses_fts_")
    }


def _seed_staging_db(db_path: Path, with_merged: bool = True) -> None:
    conn = sqlite3.connect(db_path)
    init_staging_db(conn)
    with conn:
        conn.execute(
            "INSERT INTO books (id, slug, name, testament, chapter_count) VALUES (?, ?, ?, ?, ?)",
            (1, "sa", "Sáng-thế Ký", "OT", 50),
        )
        conn.execute(
            "INSERT INTO passages (id, book_slug, chapter, start_verse, end_verse, title, summary) VALUES (?, ?, ?, ?, ?, ?, ?)",
            (
                1,
                "sa",
                1,
                1,
                2,
                "Sự sáng tạo trời đất",
                "Đức Chúa Trời dựng nên trời đất và Thần Ngài vận hành trên mặt nước.",
            ),
        )
        conn.execute(
            "INSERT INTO verses (id, book_slug, chapter, verse, passage_id, text) VALUES (?, ?, ?, ?, ?, ?)",
            (1, "sa", 1, 1, 1, "Ban đầu Đức Chúa Trời dựng nên trời đất."),
        )
        conn.execute(
            "INSERT INTO verses (id, book_slug, chapter, verse, passage_id, text) VALUES (?, ?, ?, ?, ?, ?)",
            (2, "sa", 1, 2, 1, "Vả, đất là vô hình và trống không, sự mờ tối ở trên mặt vực."),
        )
        conn.execute(
            "INSERT INTO cross_references (id, from_verse_id, to_book_slug, to_chapter, to_verse_start, to_verse_end, source) VALUES (?, ?, ?, ?, ?, ?, ?)",
            (1, 1, "gi", 1, 1, 3, "httlvn"),
        )
        conn.execute(
            "INSERT INTO chapter_checkpoints (book_slug, chapter, stage, status, updated_at) VALUES (?, ?, ?, ?, ?)",
            ("sa", 1, "crawl", "done", "2026-12-31T00:00:00+00:00"),
        )
        conn.execute(
            "INSERT INTO raw_entities (passage_id, name, type, aliases_json, description) VALUES (?, ?, ?, ?, ?)",
            (1, "Đức Chúa Trời", "PERSON", '["Thượng Đế"]', "Đấng Tạo Hóa"),
        )
        conn.execute(
            "INSERT INTO raw_entities (passage_id, name, type, aliases_json, description) VALUES (?, ?, ?, ?, ?)",
            (1, "Trời Đất", "PLACE", '["thiên địa"]', "Cõi sáng tạo"),
        )
        conn.execute(
            "INSERT INTO raw_relations (passage_id, source_name, target_name, relation_type, description) VALUES (?, ?, ?, ?, ?)",
            (1, "Đức Chúa Trời", "Trời Đất", "CREATED", "Dựng nên từ ban đầu"),
        )

        vec = quantize_l2_int8([1.0] + [0.0] * (EMBEDDING_DIM - 1))
        conn.execute(
            "INSERT INTO passage_embeddings (passage_id, vec) VALUES (?, ?)",
            (1, vec),
        )

        if with_merged:
            conn.execute(
                "INSERT INTO entities (id, name, canonical_name, type, description) VALUES (?, ?, ?, ?, ?)",
                (1, "Đức Chúa Trời", "duc chua troi", "PERSON", "Đấng Tạo Hóa"),
            )
            conn.execute(
                "INSERT INTO entities (id, name, canonical_name, type, description) VALUES (?, ?, ?, ?, ?)",
                (2, "Trời Đất", "troi dat", "PLACE", "Cõi sáng tạo"),
            )
            conn.execute(
                "INSERT INTO entity_aliases (alias, entity_id) VALUES (?, ?)",
                ("Duc Chua Troi", 1),
            )
            conn.execute(
                "INSERT INTO relations (id, source_entity_id, target_entity_id, relation_type, description, weight) VALUES (?, ?, ?, ?, ?, ?)",
                (1, 1, 2, "CREATED", "Dựng nên từ ban đầu", 1.0),
            )
            conn.execute(
                "INSERT INTO entity_passages (entity_id, passage_id, relevance) VALUES (?, ?, ?)",
                (1, 1, 1.0),
            )
            conn.execute(
                "INSERT INTO entity_embeddings (entity_id, vec) VALUES (?, ?)",
                (1, vec),
            )
    conn.close()


def test_pack_knowledge_db_exports_contract_tables_meta_fts_gz_and_manifest(tmp_path: Path):
    staging_db = tmp_path / "staging.db"
    output_db = tmp_path / "out" / "bible_knowledge.db"
    _seed_staging_db(staging_db, with_merged=True)

    manifest = pack_knowledge_db(
        staging_db=staging_db,
        output_db=output_db,
        bible_version="VI1934",
        download_url="https://example.com/bible_knowledge.db.gz",
    )

    gz_path = Path(f"{output_db}.gz")
    manifest_path = output_db.parent / "manifest.json"
    assert output_db.exists()
    assert gz_path.exists()
    assert manifest_path.exists()

    conn = sqlite3.connect(output_db)
    tables = _get_user_tables(conn)
    assert tables == EXPECTED_CONTRACT_TABLES
    assert EXPECTED_STAGING_TABLES.isdisjoint(tables)

    integrity = conn.execute("PRAGMA integrity_check").fetchone()[0]
    assert integrity == "ok"

    meta = dict(conn.execute("SELECT key, value FROM meta").fetchall())
    assert meta["schema_version"] == SCHEMA_VERSION
    assert meta["bible_version"] == "VI1934"
    assert meta["embedding_model"] == "gemini-embedding-001"
    assert meta["embedding_dim"] == "768"
    assert meta["verse_count"] == "2"
    assert meta["passage_count"] == "1"
    assert meta["entity_count"] == "2"
    assert meta["built_at"]

    accented_hits = conn.execute(
        "SELECT verse_id FROM verses_fts WHERE verses_fts MATCH ?",
        ("Đức Chúa Trời",),
    ).fetchall()
    unaccented_hits = conn.execute(
        "SELECT verse_id FROM verses_fts WHERE verses_fts MATCH ?",
        ("duc chua troi",),
    ).fetchall()
    assert [r[0] for r in accented_hits] == [1]
    assert [r[0] for r in unaccented_hits] == [1]
    conn.close()

    manifest_disk = json.loads(manifest_path.read_text(encoding="utf-8"))
    assert manifest_disk == manifest
    assert manifest["schema_version"] == "1"
    assert manifest["bible_version"] == "VI1934"
    assert manifest["sha256"] == _sha256(output_db)
    assert manifest["gz_sha256"] == _sha256(gz_path)
    assert manifest["size_bytes"] == output_db.stat().st_size
    assert manifest["gz_size_bytes"] == gz_path.stat().st_size
    assert manifest["verse_count"] == 2
    assert manifest["passage_count"] == 1
    assert manifest["entity_count"] == 2
    assert manifest["built_at"] == meta["built_at"]
    assert manifest["download_url"] == "https://example.com/bible_knowledge.db.gz"
    assert gzip.decompress(gz_path.read_bytes()) == output_db.read_bytes()


def test_smoke_test_db_finds_unaccented_and_accented_queries(tmp_path: Path):
    staging_db = tmp_path / "staging.db"
    output_db = tmp_path / "bible_knowledge.db"
    _seed_staging_db(staging_db, with_merged=True)
    pack_knowledge_db(staging_db, output_db)

    unaccented_results = smoke_test_db(output_db, "duc chua troi")
    assert len(unaccented_results) == 1
    hit = unaccented_results[0]
    assert hit["book_slug"] == "sa"
    assert hit["chapter"] == 1
    assert any("Đức Chúa Trời" in v["text"] for v in hit["verses"])
    assert any(e["name"] == "Đức Chúa Trời" for e in hit["entities"])
    assert any(cr["to_book_slug"] == "gi" and cr["to_chapter"] == 1 for cr in hit["cross_references"])

    accented_results = smoke_test_db(output_db, "Đức Chúa Trời")
    assert len(accented_results) == 1
    assert accented_results[0]["passage_id"] == hit["passage_id"]

    assert smoke_test_db(output_db, "khong ton tai xyz") == []


def test_cli_merge_kg_pack_and_smoke_test(tmp_path: Path):
    runner = CliRunner()
    staging_db = tmp_path / "staging.db"
    output_db = tmp_path / "dist" / "bible_knowledge.db"
    _seed_staging_db(staging_db, with_merged=False)

    res_merge = runner.invoke(app, ["merge-kg", "--staging-db", str(staging_db)])
    assert res_merge.exit_code == 0, res_merge.output

    conn = sqlite3.connect(staging_db)
    assert conn.execute("SELECT COUNT(*) FROM entities").fetchone()[0] == 2
    assert conn.execute("SELECT COUNT(*) FROM relations").fetchone()[0] == 1
    conn.close()

    res_pack = runner.invoke(
        app,
        [
            "pack",
            "--staging-db",
            str(staging_db),
            "--output-db",
            str(output_db),
            "--version",
            "VI1934",
        ],
    )
    assert res_pack.exit_code == 0, res_pack.output
    assert output_db.exists()
    assert Path(f"{output_db}.gz").exists()
    assert (output_db.parent / "manifest.json").exists()

    res_smoke = runner.invoke(
        app,
        ["smoke-test", "--db", str(output_db), "--query", "duc chua troi"],
    )
    assert res_smoke.exit_code == 0, res_smoke.output
    assert "Đức Chúa Trời" in res_smoke.output


def test_cli_crawl_and_build_end_to_end(tmp_path: Path, monkeypatch):
    home_html = """
    <html><body>
      <a href="/doc-kinh-thanh/sa/1?v=VI1934">Sáng-thế Ký</a>
    </body></html>
    """
    chapter_html = """
    <div class="bible-read">
      <h3>Sự sáng tạo</h3>
      <span class="verse sa_1_1"><sup>1</sup>Ban đầu Đức Chúa Trời dựng nên trời đất.
        <a data-toggle="tooltip" title="Gi 1:1">[*]</a>
      </span>
    </div>
    """

    class _FakeGenAIClient:
        class _Models:
            @staticmethod
            def generate_content(model, contents, config):
                kg = ExtractedChapterKG(
                    passages=[
                        ExtractedPassageKG(
                            start_verse=1,
                            end_verse=1,
                            summary="Đức Chúa Trời sáng tạo trời đất.",
                            entities=[
                                ExtractedEntity(
                                    name="Đức Chúa Trời",
                                    type=EntityType.PERSON,
                                    aliases=["Thượng Đế"],
                                    description="Đấng Tạo Hóa",
                                ),
                                ExtractedEntity(
                                    name="Trời Đất",
                                    type=EntityType.PLACE,
                                    aliases=[],
                                    description="Vũ trụ",
                                ),
                            ],
                            relations=[
                                ExtractedRelation(
                                    source="Đức Chúa Trời",
                                    target="Trời Đất",
                                    relation_type="CREATED",
                                    description="Dựng nên từ ban đầu",
                                )
                            ],
                        )
                    ]
                )
                return type("Resp", (), {"parsed": kg, "text": kg.model_dump_json()})()

            @staticmethod
            def embed_content(model, contents, config):
                embs = [
                    type("Emb", (), {"values": [1.0] + [0.0] * (EMBEDDING_DIM - 1)})()
                    for _ in contents
                ]
                return type("EmbResp", (), {"embeddings": embs})()

        def __init__(self, api_key: str):
            self.api_key = api_key
            self.models = self._Models()

    monkeypatch.setenv("GEMINI_API_KEY", "test-key")
    monkeypatch.setattr("bible_kg.cli.genai.Client", _FakeGenAIClient)

    runner = CliRunner()
    work_dir = tmp_path / "work"

    with respx.mock(assert_all_called=False) as router:
        router.get("https://kinhthanh.httlvn.org/?v=VI1934").mock(
            return_value=httpx.Response(200, text=home_html)
        )
        router.get("https://kinhthanh.httlvn.org/doc-kinh-thanh/sa/1?v=VI1934").mock(
            return_value=httpx.Response(200, text=chapter_html)
        )

        res_build = runner.invoke(
            app,
            [
                "build",
                "--books",
                "sa",
                "--version",
                "VI1934",
                "--delay",
                "0",
                "--concurrency",
                "1",
                "--rpm",
                "0",
                "--work-dir",
                str(work_dir),
            ],
        )
        assert res_build.exit_code == 0, res_build.output

        # Re-running crawl skips already-checkpointed chapters.
        res_recrawl = runner.invoke(
            app,
            [
                "crawl",
                "--books",
                "sa",
                "--version",
                "VI1934",
                "--delay",
                "0",
                "--cache-dir",
                str(work_dir / "cache"),
                "--staging-db",
                str(work_dir / "staging.db"),
            ],
        )
        assert res_recrawl.exit_code == 0, res_recrawl.output

    final_db = work_dir / "bible_knowledge.db"
    assert final_db.exists()
    assert (work_dir / "manifest.json").exists()
    hits = smoke_test_db(final_db, "duc chua troi")
    assert len(hits) == 1
    assert hits[0]["entities"]
    assert hits[0]["cross_references"]


def test_pack_knowledge_db_rejects_same_staging_and_output_path(tmp_path: Path):
    staging_db = tmp_path / "staging.db"
    _seed_staging_db(staging_db, with_merged=True)
    before_bytes = staging_db.read_bytes()

    with pytest.raises(ValueError, match="different files"):
        pack_knowledge_db(staging_db=staging_db, output_db=staging_db)

    assert staging_db.read_bytes() == before_bytes


def test_cli_crawl_preserves_canonical_book_ids_and_concurrent_fetch(tmp_path: Path):
    home_html = """
    <html><body>
      <a href="/doc-kinh-thanh/sa/1?v=VI1934">Sáng-thế Ký</a>
      <a href="/doc-kinh-thanh/gi/2?v=VI1934">Giăng</a>
    </body></html>
    """
    sa_ch1 = '<div class="bible-read"><span class="verse sa_1_1"><sup>1</sup>Ban đầu.</span></div>'
    gi_ch1 = '<div class="bible-read"><span class="verse gi_1_1"><sup>1</sup>Ban đầu có Ngôi Lời.</span></div>'
    gi_ch2 = '<div class="bible-read"><span class="verse gi_2_1"><sup>1</sup>Tiệc cưới Ca-na.</span></div>'

    runner = CliRunner()
    staging_db = tmp_path / "staging.db"
    cache_dir = tmp_path / "cache"

    with respx.mock(assert_all_called=False) as router:
        router.get("https://kinhthanh.httlvn.org/?v=VI1934").mock(
            return_value=httpx.Response(200, text=home_html)
        )
        router.get("https://kinhthanh.httlvn.org/doc-kinh-thanh/gi/1?v=VI1934").mock(
            return_value=httpx.Response(200, text=gi_ch1)
        )
        router.get("https://kinhthanh.httlvn.org/doc-kinh-thanh/gi/2?v=VI1934").mock(
            return_value=httpx.Response(200, text=gi_ch2)
        )
        router.get("https://kinhthanh.httlvn.org/doc-kinh-thanh/sa/1?v=VI1934").mock(
            return_value=httpx.Response(200, text=sa_ch1)
        )

        res_gi = runner.invoke(
            app,
            [
                "crawl",
                "--books",
                "gi",
                "--delay",
                "0",
                "--concurrency",
                "2",
                "--cache-dir",
                str(cache_dir),
                "--staging-db",
                str(staging_db),
            ],
        )
        assert res_gi.exit_code == 0, res_gi.output

        res_sa = runner.invoke(
            app,
            [
                "crawl",
                "--books",
                "sa",
                "--delay",
                "0",
                "--concurrency",
                "1",
                "--cache-dir",
                str(cache_dir),
                "--staging-db",
                str(staging_db),
            ],
        )
        assert res_sa.exit_code == 0, res_sa.output

    conn = sqlite3.connect(staging_db)
    book_rows = conn.execute("SELECT id, slug FROM books ORDER BY id").fetchall()
    gi_verses = conn.execute(
        "SELECT chapter, verse FROM verses WHERE book_slug = 'gi' ORDER BY chapter, verse"
    ).fetchall()
    conn.close()

    assert book_rows == [(1, "sa"), (2, "gi")]
    assert gi_verses == [(1, 1), (2, 1)]


def test_cli_build_aborts_nonzero_when_extract_kg_has_failures(tmp_path: Path, monkeypatch):
    home_html = """
    <html><body>
      <a href="/doc-kinh-thanh/sa/1?v=VI1934">Sáng-thế Ký</a>
    </body></html>
    """
    chapter_html = '<div class="bible-read"><span class="verse sa_1_1"><sup>1</sup>Ban đầu.</span></div>'

    called_downstream: list[str] = []

    monkeypatch.setenv("GEMINI_API_KEY", "test-key")
    monkeypatch.setattr("bible_kg.cli.genai.Client", lambda api_key: object())
    monkeypatch.setattr(
        "bible_kg.cli.run_extract_stage",
        lambda **kwargs: {"processed": 0, "skipped": 0, "failed": 1},
    )
    monkeypatch.setattr(
        "bible_kg.cli.merge_knowledge_graph",
        lambda conn: called_downstream.append("merge"),
    )
    monkeypatch.setattr(
        "bible_kg.cli.run_embed_stage",
        lambda **kwargs: called_downstream.append("embed"),
    )
    monkeypatch.setattr(
        "bible_kg.cli.pack_knowledge_db",
        lambda **kwargs: called_downstream.append("pack"),
    )

    runner = CliRunner()
    work_dir = tmp_path / "work"

    with respx.mock(assert_all_called=False) as router:
        router.get("https://kinhthanh.httlvn.org/?v=VI1934").mock(
            return_value=httpx.Response(200, text=home_html)
        )
        router.get("https://kinhthanh.httlvn.org/doc-kinh-thanh/sa/1?v=VI1934").mock(
            return_value=httpx.Response(200, text=chapter_html)
        )

        res = runner.invoke(
            app,
            [
                "build",
                "--books",
                "sa",
                "--delay",
                "0",
                "--rpm",
                "0",
                "--work-dir",
                str(work_dir),
            ],
        )

    assert res.exit_code == 1
    assert "failed=1" in res.output
    assert "bible-kg build" in res.output
    assert called_downstream == []
    assert not (work_dir / "bible_knowledge.db").exists()


def test_get_genai_client_loads_key_from_dotenv(tmp_path: Path, monkeypatch):
    from bible_kg.cli import _get_genai_client

    monkeypatch.delenv("GEMINI_API_KEY", raising=False)
    monkeypatch.chdir(tmp_path)
    (tmp_path / ".env").write_text('GEMINI_API_KEY="AIzaTestFromDotenv"\n', encoding="utf-8")

    captured: dict[str, str] = {}
    monkeypatch.setattr("bible_kg.cli.genai.Client", lambda api_key: captured.setdefault("key", api_key))
    _get_genai_client()
    assert captured["key"] == "AIzaTestFromDotenv"
