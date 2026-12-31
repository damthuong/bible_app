# Bible Knowledge Graph & Vector Index Builder Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a resumable Python CLI pipeline (`knowledge_builder/`) that crawls `kinhthanh.httlvn.org` (`VI1934`), extracts a Vietnamese Bible Knowledge Graph with `gemini-3.1-flash-lite`, generates `768`-dim `int8` embeddings with `gemini-embedding-001`, and packs a read-only `bible_knowledge.db` (+ `.gz` + `manifest.json`) verified end-to-end on 2 sample books (`sa`, `gi`) and ready to run on all 66 books.

**Architecture:** Five idempotent, checkpointed stages (`crawl` → `extract-kg` → `merge-kg` → `embed` → `pack`) backed by a working SQLite staging database so interrupted runs resume without re-fetching HTML or re-paying Gemini quota. Output conforms strictly to the shared `bible_knowledge.db` SQLite contract consumed by the Flutter mobile app.

**Tech Stack:** Python 3.10+, `httpx`, `beautifulsoup4`, `google-genai`, `numpy`, `sqlite3` (FTS5), `typer`, `pytest`, `respx`.

**Spec:** `docs/superpowers/specs/2026-12-31-bible-graphrag-app-design.md`

## Global Constraints

- Source website: `https://kinhthanh.httlvn.org/` (66 books, default canonical version `VI1934`, chapter URL `/doc-kinh-thanh/<book_slug>/<chapter>?v=<VERSION_CODE>`).
- Polite crawl rate limit: default `concurrency=1`, `delay=5.0s` between requests (configurable via CLI), raw HTML cached on disk per chapter for full resume.
- LLM model for KG extraction: exact ID `gemini-3.1-flash-lite` (Structured JSON Output, packed at chapter level ~1,189 calls for full Bible).
- Embedding model: exact ID `gemini-embedding-001`, `output_dimensionality=768`, `task_type="RETRIEVAL_DOCUMENT"`, L2-normalized and quantized to signed `int8` (`round(v * 127)`, 768 bytes/vector).
- Embeddings are generated for `passages` and `entities` only (not individual `verses`).
- Entity `type` enum is strictly: `PERSON`, `PLACE`, `EVENT`, `THEME`, `CONCEPT`, `GROUP`, `OBJECT`.
- Output SQLite `bible_knowledge.db` must include FTS5 (`verses_fts` with both accented `text` and accent-stripped `text_ascii`) and stay ≤ 80 MB uncompressed for the full 66-book Bible.
- Code discipline: keep implementation strictly minimal (YAGNI) and DRY — reuse shared models, Vietnamese text helpers, DB helpers, and retry/backoff utilities instead of duplicating logic across modules.

## Review Focus

1. **Malformed or missing cross-reference tooltip formats on `kinhthanh.httlvn.org`** (e.g., `"2Co 4:6"`, `"2Phi 3:5-7"`, `"Sa 1:1, 3"`, or unrecognized book abbreviations) — parser must normalize valid Vietnamese/English abbreviations to canonical `book_slug` and safely skip unparseable tooltips without crashing a chapter.
2. **Chapters with zero `<h3>` pericope headings (e.g., short Psalms or epistles)** — passage chunker must fall back to fixed-size 5–10 verse windows so every verse still belongs to a valid `passage_id`.
3. **Vietnamese diacritics & variant spellings during entity merging** (e.g., `"Đức Chúa Jêsus"`, `"Chúa Giê-su"`, `"Giê-xu"`) — `merge-kg` must fold accents/hyphens/case into a normalized key and preserve all variants in `entity_aliases` without duplicate `canonical_name` integrity errors.
4. **Gemini HTTP 429 rate-limit / transient JSON truncation mid-run** — `extract-kg` and `embed` must retry with exponential backoff, never mark a failed chapter as done, and resume cleanly from the exact unfinished chapter on restart.
5. **Zero-norm or unexpected-dimension embedding vectors** — quantizer must validate `len(vec) == 768`, handle zero-norm defensively without `NaN`/`ZeroDivisionError`, and clamp values strictly to `[-127, 127]`.

---

## File Structure

- `knowledge_builder/pyproject.toml` — package metadata, dependencies, CLI entry point `bible-kg`.
- `knowledge_builder/src/bible_kg/models.py` — dataclasses & enums (`Book`, `Verse`, `Passage`, `CrossRef`, `EntityType`, `ExtractedChapterKG`).
- `knowledge_builder/src/bible_kg/text_utils.py` — Vietnamese diacritic stripping (`strip_vietnamese`), canonical key normalization, cross-reference book abbreviation map.
- `knowledge_builder/src/bible_kg/parser.py` — HTML parsers for homepage book catalog and chapter pages (`<span class="verse ...">`, `<h3>` titles, `⚓` cross-refs).
- `knowledge_builder/src/bible_kg/crawler.py` — async rate-limited `httpx` fetcher with local HTML cache.
- `knowledge_builder/src/bible_kg/chunker.py` — splits chapter verses into pericope `passages` (by `<h3>` heading or 5–10 verse fallback).
- `knowledge_builder/src/bible_kg/schema.py` — SQLite schema creation for staging DB and final `bible_knowledge.db` (all tables + `verses_fts` + indexes).
- `knowledge_builder/src/bible_kg/kg_extractor.py` — chapter-level `gemini-3.1-flash-lite` structured JSON extractor with checkpointing & exponential backoff.
- `knowledge_builder/src/bible_kg/kg_merger.py` — deduplicates entities across books, populates `entity_aliases`, merges `relations` weights.
- `knowledge_builder/src/bible_kg/embedder.py` — batch `gemini-embedding-001` (`768` dim) client + L2-normalize + `int8` quantizer + checkpointing.
- `knowledge_builder/src/bible_kg/packer.py` — exports final `bible_knowledge.db`, populates `verses_fts` & `meta`, runs `VACUUM`/`ANALYZE`, compresses `.gz`, writes `manifest.json` with SHA-256.
- `knowledge_builder/src/bible_kg/cli.py` — Typer CLI (`crawl`, `extract-kg`, `merge-kg`, `embed`, `pack`, `build`, `smoke-test`).
- `knowledge_builder/tests/` — unit & integration tests mirroring each module.

---

### Task 1: Project Scaffold, Data Models & Vietnamese Text Utilities

**Files:**
- Create: `knowledge_builder/pyproject.toml`
- Create: `knowledge_builder/src/bible_kg/__init__.py`
- Create: `knowledge_builder/src/bible_kg/models.py`
- Create: `knowledge_builder/src/bible_kg/text_utils.py`
- Test: `knowledge_builder/tests/test_text_utils.py`

**Interfaces:**
- Produces:
  - `EntityType(str, Enum)` with values `PERSON`, `PLACE`, `EVENT`, `THEME`, `CONCEPT`, `GROUP`, `OBJECT`
  - `Book`, `Verse`, `Passage`, `CrossRef`, `ExtractedPassageKG`, `ExtractedEntity`, `ExtractedRelation`, `ExtractedChapterKG` dataclasses in `bible_kg.models`
  - `strip_vietnamese(text: str) -> str`
  - `normalize_entity_key(name: str) -> str`
  - `parse_cross_ref_tooltip(tooltip: str) -> list[tuple[str, int, int, int]]` (returns `(book_slug, chapter, verse_start, verse_end)`)

- [ ] **Step 1: Create `knowledge_builder/pyproject.toml` and package init**

Configure `src/` layout with dependencies (`httpx`, `beautifulsoup4`, `google-genai`, `numpy`, `typer`, `pydantic`), dev dependencies (`pytest`, `pytest-asyncio`, `respx`), and script `bible-kg = "bible_kg.cli:app"`.

- [ ] **Step 2: Write the failing tests in `knowledge_builder/tests/test_text_utils.py`**

```python
from bible_kg.text_utils import (
    strip_vietnamese,
    normalize_entity_key,
    parse_cross_ref_tooltip,
)

def test_strip_vietnamese_handles_d_and_diacritics():
    assert strip_vietnamese("Đức Chúa Trời dựng nên trời đất") == "Duc Chua Troi dung nen troi dat"

def test_normalize_entity_key_folds_hyphens_and_case():
    assert normalize_entity_key("Áp-ra-ham") == normalize_entity_key("Ap ra ham")
    assert normalize_entity_key("Đức Chúa Jêsus") == "duc chua jesus"

def test_parse_cross_ref_tooltip_valid_and_malformed():
    assert parse_cross_ref_tooltip("2Co 4:6") == [("2co", 4, 6, 6)]
    assert parse_cross_ref_tooltip("2Phi 3:5-7") == [("2phi", 3, 5, 7)]
    assert parse_cross_ref_tooltip("UnknownBook 99:1") == []
    assert parse_cross_ref_tooltip("") == []
```

- [ ] **Step 3: Run test to verify it fails**

Run: `pip install -e knowledge_builder[dev] ; pytest knowledge_builder/tests/test_text_utils.py -v`
Expected: FAIL with `ModuleNotFoundError` / `ImportError`.

- [ ] **Step 4: Implement `models.py` and `text_utils.py`**

Define all dataclasses/enums in `models.py`. In `text_utils.py`, implement `strip_vietnamese` (NFKD + `đ/Đ -> d/D`), `normalize_entity_key` (strip accents, replace hyphens/punctuation with spaces, collapse whitespace, lowercase), and `parse_cross_ref_tooltip` with a complete 66-book abbreviation-to-slug lookup table matching `kinhthanh.httlvn.org`.

- [ ] **Step 5: Run test to verify it passes**

Run: `pytest knowledge_builder/tests/test_text_utils.py -v`
Expected: PASS (3 passed).

- [ ] **Step 6: Commit**

```bash
git add knowledge_builder/pyproject.toml knowledge_builder/src/bible_kg knowledge_builder/tests/test_text_utils.py
git commit -m "feat(kg): scaffold knowledge_builder with models and Vietnamese text utilities"
```

---

### Task 2: HTML Parser, Rate-Limited Crawler & Passage Chunker

**Files:**
- Create: `knowledge_builder/src/bible_kg/parser.py`
- Create: `knowledge_builder/src/bible_kg/crawler.py`
- Create: `knowledge_builder/src/bible_kg/chunker.py`
- Test: `knowledge_builder/tests/test_parser_and_chunker.py`

**Interfaces:**
- Consumes: `Book`, `Verse`, `Passage`, `CrossRef`, `parse_cross_ref_tooltip` from Task 1
- Produces:
  - `parse_books_from_home(html: str, version: str = "VI1934") -> list[Book]`
  - `parse_chapter_html(html: str, book_slug: str, chapter: int) -> tuple[list[Verse], list[CrossRef], dict[int, str]]` (3rd element maps starting verse number → `<h3>` heading)
  - `chunk_chapter_into_passages(book_slug: str, chapter: int, verses: list[Verse], headings: dict[int, str], max_verses: int = 10) -> list[Passage]`
  - `BibleCrawler(cache_dir: Path, concurrency: int = 1, delay_sec: float = 5.0)` with `async def fetch_home(version: str) -> str` and `async def fetch_chapter(book_slug: str, chapter: int, version: str) -> str`

- [ ] **Step 1: Write failing tests in `knowledge_builder/tests/test_parser_and_chunker.py`**

```python
from bible_kg.parser import parse_chapter_html
from bible_kg.chunker import chunk_chapter_into_passages

SAMPLE_HTML = """
<div class="col-md-12 bible-read"><div id="sa_1">
<div class="title"><h1>1</h1><h3>Tạo thành trời đất</h3></div>
<span class="verse sa_1_1">&emsp;<sup>1</sup>&nbsp;Ban đầu Đức Chúa Trời dựng nên trời đất.</span>
<span class="verse sa_1_2"><sup>2</sup>&nbsp;Vả, đất là vô hình.<a data-toggle="tooltip" title="2Co 4:6">⚓</a></span>
<span class="verse sa_1_3"><sup>3</sup>&nbsp;Đức Chúa Trời phán rằng.<a data-toggle="tooltip" title="BADREF">⚓</a></span>
</div></div>
"""

def test_parse_chapter_extracts_verses_headings_and_valid_crossrefs():
    verses, refs, headings = parse_chapter_html(SAMPLE_HTML, "sa", 1)
    assert [v.verse for v in verses] == [1, 2, 3]
    assert verses[0].text == "Ban đầu Đức Chúa Trời dựng nên trời đất."
    assert headings == {1: "Tạo thành trời đất"}
    assert len(refs) == 1
    assert (refs[0].to_book_slug, refs[0].to_chapter, refs[0].to_verse_start) == ("2co", 4, 6)

def test_chunker_falls_back_when_chapter_has_no_headings():
    verses, _, _ = parse_chapter_html(SAMPLE_HTML, "sa", 1)
    # 15 synthetic verses without headings -> 2 passages of <= 10 verses
    many = [type(verses[0])("sa", 1, i, f"Câu {i}") for i in range(1, 16)]
    passages = chunk_chapter_into_passages("sa", 1, many, headings={}, max_verses=10)
    assert [(p.start_verse, p.end_verse) for p in passages] == [(1, 10), (11, 15)]
```

- [ ] **Step 2: Run test to verify it fails**

Run: `pytest knowledge_builder/tests/test_parser_and_chunker.py -v`
Expected: FAIL with `ModuleNotFoundError`.

- [ ] **Step 3: Implement `parser.py`, `chunker.py`, and `crawler.py`**

In `parser.py`, use `BeautifulSoup` to extract all 66 books & chapter counts from homepage links `/doc-kinh-thanh/<slug>/<ch>?v=...`, and parse `<span class="verse ...">`, `<h3>`, and `a[data-toggle="tooltip"]` (stripping `<sup>` and `<a>` tags cleanly from verse text). In `chunker.py`, split at `<h3>` boundaries and sub-split any section exceeding `max_verses` (or chapters with no headings) into 5–10 verse windows. In `crawler.py`, use `httpx.AsyncClient` with `asyncio.Semaphore(concurrency)`, `delay_sec` sleep, and disk cache under `cache_dir/<version>/<book_slug>/<chapter>.html`.

- [ ] **Step 4: Run test to verify it passes**

Run: `pytest knowledge_builder/tests/test_parser_and_chunker.py -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add knowledge_builder/src/bible_kg/parser.py knowledge_builder/src/bible_kg/crawler.py knowledge_builder/src/bible_kg/chunker.py knowledge_builder/tests/test_parser_and_chunker.py
git commit -m "feat(kg): add kinhthanh.httlvn.org HTML parser, rate-limited crawler, and passage chunker"
```

---

### Task 3: Shared SQLite Schema & Staging Store

**Files:**
- Create: `knowledge_builder/src/bible_kg/schema.py`
- Test: `knowledge_builder/tests/test_schema.py`

**Interfaces:**
- Consumes: `Book`, `Verse`, `Passage`, `CrossRef` from Task 1
- Produces:
  - `init_knowledge_db(conn: sqlite3.Connection) -> None` (creates exact Section 6 schema: `meta`, `books`, `passages`, `verses`, `verses_fts`, `entities`, `entity_aliases`, `relations`, `entity_passages`, `cross_references`, `passage_embeddings`, `entity_embeddings` + indexes)
  - `init_staging_db(conn: sqlite3.Connection) -> None` (adds `chapter_checkpoints(book_slug, chapter, stage, status, updated_at)`)

- [ ] **Step 1: Write failing test in `knowledge_builder/tests/test_schema.py`**

```python
import sqlite3
from bible_kg.schema import init_knowledge_db

def test_schema_creates_all_contract_tables_and_fts5():
    conn = sqlite3.connect(":memory:")
    init_knowledge_db(conn)
    tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    expected = {
        "meta", "books", "passages", "verses", "verses_fts",
        "entities", "entity_aliases", "relations", "entity_passages",
        "cross_references", "passage_embeddings", "entity_embeddings",
    }
    assert expected.issubset(tables)
```

- [ ] **Step 2: Run test to verify it fails**

Run: `pytest knowledge_builder/tests/test_schema.py -v`
Expected: FAIL with `ModuleNotFoundError`.

- [ ] **Step 3: Implement `schema.py`**

Create exact tables, foreign keys, `UNIQUE` constraints, and `CREATE VIRTUAL TABLE IF NOT EXISTS verses_fts USING fts5(verse_id UNINDEXED, book_slug UNINDEXED, chapter UNINDEXED, verse UNINDEXED, text, text_ascii, tokenize='unicode61 remove_diacritics 0')`, plus indexes on `verses(book_slug, chapter)`, `entity_passages(entity_id)`, `entity_passages(passage_id)`, `relations(source_entity_id)`, `relations(target_entity_id)`, `cross_references(from_verse_id)`.

- [ ] **Step 4: Run test to verify it passes**

Run: `pytest knowledge_builder/tests/test_schema.py -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add knowledge_builder/src/bible_kg/schema.py knowledge_builder/tests/test_schema.py
git commit -m "feat(kg): define shared bible_knowledge.db SQLite schema and FTS5 index"
```

---

### Task 4: Chapter-Level Knowledge Graph Extractor (`gemini-3.1-flash-lite`)

**Files:**
- Create: `knowledge_builder/src/bible_kg/kg_extractor.py`
- Test: `knowledge_builder/tests/test_kg_extractor.py`

**Interfaces:**
- Consumes: `Passage`, `Verse`, `EntityType`, `ExtractedChapterKG`, `init_staging_db`
- Produces:
  - `extract_chapter_kg(client: Any, book_name: str, chapter: int, passages: list[Passage], verses_by_passage: dict[int, list[Verse]], model: str = "gemini-3.1-flash-lite", max_retries: int = 5) -> ExtractedChapterKG`
  - `run_extract_stage(conn: sqlite3.Connection, client: Any, rpm: int = 15, book_filter: list[str] | None = None) -> dict[str, int]`

- [ ] **Step 1: Write failing tests in `knowledge_builder/tests/test_kg_extractor.py`**

Test (with mocked Gemini client):
1. Valid structured JSON response saves summaries, entities, relations, and marks chapter checkpoint `done`.
2. Simulated HTTP `429` error triggers exponential backoff retry and succeeds on retry.
3. Unrecoverable failure (exhausted retries or invalid JSON) does NOT mark chapter checkpoint `done`, so a second `run_extract_stage` resumes that exact chapter while skipping already-completed chapters.

- [ ] **Step 2: Run test to verify it fails**

Run: `pytest knowledge_builder/tests/test_kg_extractor.py -v`
Expected: FAIL.

- [ ] **Step 3: Implement `kg_extractor.py`**

Use `google.genai` `generate_content` with `model="gemini-3.1-flash-lite"` and Pydantic `response_schema` enforcing `ExtractedChapterKG` and `EntityType` enum. Pack all passages of a single chapter into one Vietnamese prompt. Add rate-limiter (`rpm`) and exponential backoff (`2^attempt` seconds) on 429/5xx. Commit each chapter atomically to staging SQLite with checkpoint `status='done'`.

- [ ] **Step 4: Run test to verify it passes**

Run: `pytest knowledge_builder/tests/test_kg_extractor.py -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add knowledge_builder/src/bible_kg/kg_extractor.py knowledge_builder/tests/test_kg_extractor.py
git commit -m "feat(kg): implement resumable chapter-level KG extractor with gemini-3.1-flash-lite"
```

---

### Task 5: Entity & Relation Merger (`merge-kg`)

**Files:**
- Create: `knowledge_builder/src/bible_kg/kg_merger.py`
- Test: `knowledge_builder/tests/test_kg_merger.py`

**Interfaces:**
- Consumes: `normalize_entity_key` from Task 1, staging KG tables from Task 4
- Produces:
  - `merge_knowledge_graph(conn: sqlite3.Connection) -> dict[str, int]` (populates deduplicated `entities`, `entity_aliases`, `relations`, `entity_passages` and returns counts)

- [ ] **Step 1: Write failing tests in `knowledge_builder/tests/test_kg_merger.py`**

```python
def test_merge_deduplicates_vietnamese_variants_and_sums_relation_weights():
    # Insert raw entities "Đức Chúa Jêsus" and "Duc Chua Jesus" (same type PERSON)
    # and alias "Chúa Giê-su", plus 2 identical relations across 2 chapters.
    # Assert 1 row in entities, all 3 forms in entity_aliases, relation weight == 2.0.
```

- [ ] **Step 2: Run test to verify it fails**

Run: `pytest knowledge_builder/tests/test_kg_merger.py -v`
Expected: FAIL.

- [ ] **Step 3: Implement `kg_merger.py`**

Group raw entities by `(normalize_entity_key(name), type)` (and also merge when a raw entity's alias matches an existing canonical key of the same type). Keep longest/most informative Vietnamese display `name`, union all variants into `entity_aliases`, remap `entity_passages` and `relations` IDs, and sum `weight` for duplicate `(source_entity_id, target_entity_id, relation_type)`.

- [ ] **Step 4: Run test to verify it passes**

Run: `pytest knowledge_builder/tests/test_kg_merger.py -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add knowledge_builder/src/bible_kg/kg_merger.py knowledge_builder/tests/test_kg_merger.py
git commit -m "feat(kg): implement Vietnamese entity deduplication and relation merger"
```

---

### Task 6: Batch Embedder (`gemini-embedding-001`) & `int8` Quantizer

**Files:**
- Create: `knowledge_builder/src/bible_kg/embedder.py`
- Test: `knowledge_builder/tests/test_embedder.py`

**Interfaces:**
- Consumes: `passages`, `verses`, `entities` tables in staging DB
- Produces:
  - `quantize_l2_int8(vec: list[float], expected_dim: int = 768) -> bytes`
  - `run_embed_stage(conn: sqlite3.Connection, client: Any, batch_size: int = 50, model: str = "gemini-embedding-001") -> dict[str, int]`

- [ ] **Step 1: Write failing tests in `knowledge_builder/tests/test_embedder.py`**

```python
import numpy as np
import pytest
from bible_kg.embedder import quantize_l2_int8

def test_quantize_l2_int8_normalizes_and_bounds():
    vec = [3.0, 4.0] + [0.0] * 766
    blob = quantize_l2_int8(vec)
    assert len(blob) == 768
    arr = np.frombuffer(blob, dtype=np.int8)
    assert arr[0] == 76 and arr[1] == 102  # round(0.6*127), round(0.8*127)
    assert arr.min() >= -127 and arr.max() <= 127

def test_quantize_l2_int8_handles_zero_vector_and_bad_dim():
    assert quantize_l2_int8([0.0] * 768) == bytes(768)
    with pytest.raises(ValueError):
        quantize_l2_int8([1.0] * 100)
```

- [ ] **Step 2: Run test to verify it fails**

Run: `pytest knowledge_builder/tests/test_embedder.py -v`
Expected: FAIL.

- [ ] **Step 3: Implement `embedder.py`**

Implement `quantize_l2_int8` using `numpy` (`float32`, validate `len == 768`, L2-normalize with zero-norm guard, `np.clip(np.round(v * 127), -127, 127).astype(np.int8).tobytes()`). Implement `run_embed_stage` skipping already-embedded IDs (checkpointing), calling `client.models.embed_content(model="gemini-embedding-001", contents=batch, config={"output_dimensionality": 768, "task_type": "RETRIEVAL_DOCUMENT"})` with 429 exponential backoff.

- [ ] **Step 4: Run test to verify it passes**

Run: `pytest knowledge_builder/tests/test_embedder.py -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add knowledge_builder/src/bible_kg/embedder.py knowledge_builder/tests/test_embedder.py
git commit -m "feat(kg): add gemini-embedding-001 batch embedder and int8 quantizer"
```

---

### Task 7: SQLite Packer, Manifest Generator, CLI & 2-Book Sample Verification

**Files:**
- Create: `knowledge_builder/src/bible_kg/packer.py`
- Create: `knowledge_builder/src/bible_kg/cli.py`
- Test: `knowledge_builder/tests/test_packer_and_cli.py`

**Interfaces:**
- Consumes: all stages from Tasks 1–6
- Produces:
  - `pack_knowledge_db(staging_db: Path, output_db: Path, bible_version: str = "VI1934") -> dict[str, Any]` (returns manifest dict with `schema_version`, `bible_version`, `sha256`, `size_bytes`, `gz_size_bytes`, `verse_count`, `entity_count`)
  - CLI commands: `bible-kg crawl`, `bible-kg extract-kg`, `bible-kg merge-kg`, `bible-kg embed`, `bible-kg pack`, `bible-kg build --books sa,gi` / `bible-kg build --all`, `bible-kg smoke-test`

- [ ] **Step 1: Write failing tests in `knowledge_builder/tests/test_packer_and_cli.py`**

Test that `pack_knowledge_db`:
1. Copies all contract tables cleanly (without staging checkpoint tables), populates `verses_fts` with both accented and `strip_vietnamese` text, populates `meta`, runs `VACUUM` + `ANALYZE`.
2. Creates `<output_db>.gz` and `manifest.json` whose `sha256` matches the actual `.db` file and `fts5` query without accents (`"duc chua troi"`) finds `"Đức Chúa Trời"`.

- [ ] **Step 2: Run test to verify it fails**

Run: `pytest knowledge_builder/tests/test_packer_and_cli.py -v`
Expected: FAIL.

- [ ] **Step 3: Implement `packer.py` and `cli.py`**

Write clean export + `gzip` + `hashlib.sha256` manifest generator in `packer.py`, and Typer CLI in `cli.py` with `--books` (comma-separated slugs for fast 2-book testing, e.g., `sa,gi`), `--all`, `--rpm`, and `smoke-test` (runs hybrid FTS + vector + graph query against `bible_knowledge.db`).

- [ ] **Step 4: Run full Python test suite**

Run: `pytest knowledge_builder/tests -v`
Expected: All tests PASS.

- [ ] **Step 5: Commit**

```bash
git add knowledge_builder/src/bible_kg/packer.py knowledge_builder/src/bible_kg/cli.py knowledge_builder/tests/test_packer_and_cli.py
git commit -m "feat(kg): add SQLite packer, manifest generator, and bible-kg CLI"
```
