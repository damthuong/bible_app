"""Typer CLI (`bible-kg`) for building and inspecting Bible Knowledge Graph DBs."""

from __future__ import annotations

import asyncio
import os
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

import typer
import httpx
from google import genai

from bible_kg.chunker import chunk_chapter_into_passages
from bible_kg.crawler import BibleCrawler
from bible_kg.embedder import run_embed_stage
from bible_kg.kg_extractor import DEFAULT_KG_MODEL, run_extract_stage
from bible_kg.kg_merger import merge_knowledge_graph
from bible_kg.packer import pack_knowledge_db, smoke_test_db
from bible_kg.parser import parse_books_from_home, parse_chapter_html
from bible_kg.schema import init_staging_db

app = typer.Typer(name="bible-kg", help="Vietnamese Bible Knowledge Graph builder CLI.")

_DEFAULT_WORK_DIR = Path("knowledge_builder/output")


def _parse_books_option(books: str | None) -> list[str] | None:
    if books is None:
        return None
    slugs = [slug.strip() for slug in books.split(",") if slug.strip()]
    if not slugs:
        raise typer.BadParameter("--books must contain at least one book slug.")
    return slugs


def _resolve_book_selection(books: str | None, all_books: bool) -> list[str] | None:
    if all_books:
        return None
    if books is None:
        raise typer.BadParameter("Specify either --books or --all.")
    return _parse_books_option(books)


def _load_dotenv_key(key_name: str = "GEMINI_API_KEY") -> str:
    for candidate in (Path.cwd() / ".env", Path("knowledge_builder/.env")):
        if not candidate.is_file():
            continue
        for raw_line in candidate.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            if k.strip() == key_name:
                return v.strip().strip('"').strip("'")
    return ""


def _get_genai_client() -> genai.Client:
    api_key = os.environ.get("GEMINI_API_KEY", "").strip() or _load_dotenv_key()
    if not api_key:
        raise typer.BadParameter(
            "GEMINI_API_KEY is required (set env var or paste it into .env)."
        )
    return genai.Client(api_key=api_key)


def _open_existing_db(db_path: Path) -> sqlite3.Connection:
    if not db_path.exists():
        raise typer.BadParameter(f"Database not found: {db_path}")
    return sqlite3.connect(db_path)


def _save_crawled_chapter(
    conn: sqlite3.Connection,
    book_slug: str,
    chapter: int,
    html: str,
) -> None:
    verses, cross_refs, headings = parse_chapter_html(html, book_slug, chapter)
    passages = chunk_chapter_into_passages(book_slug, chapter, verses, headings)
    now_iso = datetime.now(timezone.utc).isoformat()

    with conn:
        conn.execute(
            """
            DELETE FROM cross_references
            WHERE from_verse_id IN (
                SELECT id FROM verses WHERE book_slug = ? AND chapter = ?
            )
            """,
            (book_slug, chapter),
        )
        conn.execute(
            "DELETE FROM verses WHERE book_slug = ? AND chapter = ?",
            (book_slug, chapter),
        )
        conn.execute(
            "DELETE FROM passages WHERE book_slug = ? AND chapter = ?",
            (book_slug, chapter),
        )

        passage_ranges: list[tuple[int, int, int]] = []
        for passage in passages:
            cur = conn.execute(
                """
                INSERT INTO passages (book_slug, chapter, start_verse, end_verse, title, summary)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (
                    passage.book_slug,
                    passage.chapter,
                    passage.start_verse,
                    passage.end_verse,
                    passage.title,
                    passage.summary,
                ),
            )
            passage_ranges.append(
                (int(cur.lastrowid), passage.start_verse, passage.end_verse)
            )

        verse_ids: dict[int, int] = {}
        for verse in verses:
            passage_id = next(
                (pid for pid, start_v, end_v in passage_ranges if start_v <= verse.verse <= end_v),
                None,
            )
            cur = conn.execute(
                """
                INSERT INTO verses (book_slug, chapter, verse, passage_id, text)
                VALUES (?, ?, ?, ?, ?)
                """,
                (verse.book_slug, verse.chapter, verse.verse, passage_id, verse.text),
            )
            verse_ids[verse.verse] = int(cur.lastrowid)

        for xref in cross_refs:
            from_verse_id = verse_ids.get(xref.from_verse)
            if from_verse_id is None:
                continue
            conn.execute(
                """
                INSERT INTO cross_references (
                    from_verse_id, to_book_slug, to_chapter, to_verse_start, to_verse_end, source
                )
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (
                    from_verse_id,
                    xref.to_book_slug,
                    xref.to_chapter,
                    xref.to_verse_start,
                    xref.to_verse_end,
                    xref.source,
                ),
            )

        conn.execute(
            """
            INSERT OR REPLACE INTO chapter_checkpoints (book_slug, chapter, stage, status, updated_at)
            VALUES (?, ?, 'crawl', 'done', ?)
            """,
            (book_slug, chapter, now_iso),
        )


async def _run_crawl_async(
    staging_db: Path,
    cache_dir: Path,
    version: str,
    book_filter: list[str] | None,
    delay: float,
    concurrency: int,
) -> dict[str, int]:
    staging_db.parent.mkdir(parents=True, exist_ok=True)
    async with httpx.AsyncClient(timeout=30.0, follow_redirects=True) as http_client:
        crawler = BibleCrawler(
            cache_dir=cache_dir,
            concurrency=concurrency,
            delay_sec=delay,
            client=http_client,
        )
        home_html = await crawler.fetch_home(version=version)
        all_books = parse_books_from_home(home_html, version=version)
        indexed_books = list(enumerate(all_books, start=1))

        if book_filter is not None:
            wanted = set(book_filter)
            indexed_books = [
                (canonical_id, book)
                for canonical_id, book in indexed_books
                if book.slug in wanted
            ]
            if not indexed_books:
                raise typer.BadParameter(
                    f"No matching books found for: {','.join(book_filter)}"
                )

        conn = sqlite3.connect(staging_db)
        try:
            init_staging_db(conn)
            with conn:
                for canonical_id, book in indexed_books:
                    conn.execute(
                        """
                        INSERT INTO books (id, slug, name, testament, chapter_count)
                        VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(slug) DO UPDATE SET
                            id = excluded.id,
                            name = excluded.name,
                            testament = excluded.testament,
                            chapter_count = excluded.chapter_count
                        """,
                        (
                            canonical_id,
                            book.slug,
                            book.name,
                            book.testament,
                            book.chapter_count,
                        ),
                    )

            pending: list[tuple[str, int]] = []
            skipped = 0
            for _, book in indexed_books:
                for chapter in range(1, book.chapter_count + 1):
                    done = conn.execute(
                        """
                        SELECT 1 FROM chapter_checkpoints
                        WHERE book_slug = ? AND chapter = ? AND stage = 'crawl' AND status = 'done'
                        """,
                        (book.slug, chapter),
                    ).fetchone()
                    if done is not None:
                        skipped += 1
                    else:
                        pending.append((book.slug, chapter))

            async def _fetch_one(slug: str, ch: int) -> tuple[str, int, str]:
                html = await crawler.fetch_chapter(slug, ch, version=version)
                return slug, ch, html

            crawled = 0
            for task in asyncio.as_completed(
                [_fetch_one(slug, ch) for slug, ch in pending]
            ):
                slug, ch, html = await task
                _save_crawled_chapter(conn, slug, ch, html)
                crawled += 1
        finally:
            conn.close()

    return {"books": len(indexed_books), "crawled": crawled, "skipped": skipped}


@app.command("crawl")
def crawl_cmd(
    version: str = typer.Option("VI1934", "--version", help="Bible version code."),
    books: Optional[str] = typer.Option(None, "--books", help="Comma-separated book slugs."),
    all_books: bool = typer.Option(False, "--all", help="Crawl all books."),
    delay: float = typer.Option(5.0, "--delay", help="Seconds to wait between HTTP requests."),
    concurrency: int = typer.Option(1, "--concurrency", help="Max concurrent HTTP requests."),
    cache_dir: Path = typer.Option(_DEFAULT_WORK_DIR / "cache", "--cache-dir", help="HTML cache directory."),
    staging_db: Path = typer.Option(_DEFAULT_WORK_DIR / "staging.db", "--staging-db", help="Staging SQLite path."),
) -> None:
    """Crawl Bible HTML, parse verses/cross-refs, and chunk into passages."""
    book_filter = _resolve_book_selection(books, all_books)
    stats = asyncio.run(
        _run_crawl_async(
            staging_db=staging_db,
            cache_dir=cache_dir,
            version=version,
            book_filter=book_filter,
            delay=delay,
            concurrency=concurrency,
        )
    )
    typer.echo(
        f"Crawled {stats['crawled']} chapters across {stats['books']} books "
        f"(skipped {stats['skipped']})."
    )


@app.command("extract-kg")
def extract_kg_cmd(
    staging_db: Path = typer.Option(_DEFAULT_WORK_DIR / "staging.db", "--staging-db", help="Staging SQLite path."),
    books: Optional[str] = typer.Option(None, "--books", help="Comma-separated book slugs."),
    rpm: int = typer.Option(15, "--rpm", help="Gemini requests per minute limit."),
    model: str = typer.Option(DEFAULT_KG_MODEL, "--model", help="Gemini model name."),
) -> None:
    """Extract chapter-level Knowledge Graph entities, relations, and summaries."""
    client = _get_genai_client()
    conn = _open_existing_db(staging_db)
    try:
        stats = run_extract_stage(
            conn=conn,
            client=client,
            rpm=rpm,
            book_filter=_parse_books_option(books),
            model=model,
        )
    finally:
        conn.close()
    typer.echo(
        f"Extracted KG: processed={stats['processed']}, "
        f"skipped={stats['skipped']}, failed={stats['failed']}."
    )


@app.command("merge-kg")
def merge_kg_cmd(
    staging_db: Path = typer.Option(_DEFAULT_WORK_DIR / "staging.db", "--staging-db", help="Staging SQLite path."),
) -> None:
    """Deduplicate raw entities and relations into canonical KG tables."""
    conn = _open_existing_db(staging_db)
    try:
        init_staging_db(conn)
        stats = merge_knowledge_graph(conn)
    finally:
        conn.close()
    typer.echo(
        f"Merged KG: entities={stats['entities']}, aliases={stats['aliases']}, "
        f"relations={stats['relations']}, entity_passages={stats['entity_passages']}."
    )


@app.command("embed")
def embed_cmd(
    staging_db: Path = typer.Option(_DEFAULT_WORK_DIR / "staging.db", "--staging-db", help="Staging SQLite path."),
    batch_size: int = typer.Option(50, "--batch-size", help="Embedding batch size."),
) -> None:
    """Generate L2-normalized int8 embeddings for passages and entities."""
    client = _get_genai_client()
    conn = _open_existing_db(staging_db)
    try:
        init_staging_db(conn)
        stats = run_embed_stage(conn=conn, client=client, batch_size=batch_size)
    finally:
        conn.close()
    typer.echo(
        f"Embedded passages={stats['passages_embedded']} (skipped {stats['passages_skipped']}), "
        f"entities={stats['entities_embedded']} (skipped {stats['entities_skipped']})."
    )


@app.command("pack")
def pack_cmd(
    staging_db: Path = typer.Option(_DEFAULT_WORK_DIR / "staging.db", "--staging-db", help="Staging SQLite path."),
    output_db: Path = typer.Option(_DEFAULT_WORK_DIR / "bible_knowledge.db", "--output-db", help="Output knowledge SQLite path."),
    version: str = typer.Option("VI1934", "--version", help="Bible version code."),
    download_url: str = typer.Option("", "--download-url", help="Optional distribution URL for manifest."),
) -> None:
    """Export clean bible_knowledge.db, .db.gz, and manifest.json."""
    if not staging_db.exists():
        raise typer.BadParameter(f"Staging DB not found: {staging_db}")
    manifest = pack_knowledge_db(
        staging_db=staging_db,
        output_db=output_db,
        bible_version=version,
        download_url=download_url,
    )
    typer.echo(
        f"Packed {output_db} (verses={manifest['verse_count']}, "
        f"passages={manifest['passage_count']}, entities={manifest['entity_count']}, "
        f"gz_bytes={manifest['gz_size_bytes']})."
    )


@app.command("build")
def build_cmd(
    books: Optional[str] = typer.Option(None, "--books", help="Comma-separated book slugs (e.g. 'sa,gi')."),
    all_books: bool = typer.Option(False, "--all", help="Build all books."),
    version: str = typer.Option("VI1934", "--version", help="Bible version code."),
    delay: float = typer.Option(5.0, "--delay", help="Seconds to wait between HTTP requests."),
    concurrency: int = typer.Option(1, "--concurrency", help="Max concurrent HTTP requests."),
    rpm: int = typer.Option(15, "--rpm", help="Gemini requests per minute limit."),
    work_dir: Path = typer.Option(_DEFAULT_WORK_DIR, "--work-dir", help="Working output directory."),
) -> None:
    """Run all 5 pipeline stages end-to-end: crawl -> extract-kg -> merge-kg -> embed -> pack."""
    book_filter = _resolve_book_selection(books, all_books)
    client = _get_genai_client()

    cache_dir = work_dir / "cache"
    staging_db = work_dir / "staging.db"
    output_db = work_dir / "bible_knowledge.db"

    crawl_stats = asyncio.run(
        _run_crawl_async(
            staging_db=staging_db,
            cache_dir=cache_dir,
            version=version,
            book_filter=book_filter,
            delay=delay,
            concurrency=concurrency,
        )
    )

    conn = sqlite3.connect(staging_db)
    try:
        extract_stats = run_extract_stage(
            conn=conn,
            client=client,
            rpm=rpm,
            book_filter=book_filter,
        )
        if extract_stats["failed"] > 0:
            typer.echo(
                f"KG extraction incomplete: processed={extract_stats['processed']}, "
                f"skipped={extract_stats['skipped']}, failed={extract_stats['failed']}. "
                "Re-run `bible-kg build` to resume.",
                err=True,
            )
            raise typer.Exit(code=1)
        merge_stats = merge_knowledge_graph(conn)
        embed_stats = run_embed_stage(conn=conn, client=client)
    finally:
        conn.close()

    manifest = pack_knowledge_db(
        staging_db=staging_db,
        output_db=output_db,
        bible_version=version,
    )
    typer.echo(
        f"Build complete: crawled={crawl_stats['crawled']}, "
        f"extracted={extract_stats['processed']}, entities={merge_stats['entities']}, "
        f"embedded_passages={embed_stats['passages_embedded']}, "
        f"output={output_db} ({manifest['gz_size_bytes']} gz bytes)."
    )


@app.command("smoke-test")
def smoke_test_cmd(
    db: Path = typer.Option(_DEFAULT_WORK_DIR / "bible_knowledge.db", "--db", help="Knowledge SQLite path."),
    query: str = typer.Option(..., "--query", help="Search query (accented or unaccented Vietnamese)."),
) -> None:
    """Run an offline FTS5 + KG smoke test query against bible_knowledge.db."""
    if not db.exists():
        raise typer.BadParameter(f"Knowledge DB not found: {db}")
    hits = smoke_test_db(db_path=db, query=query)
    if not hits:
        typer.echo("Không tìm thấy kết quả phù hợp.")
        return

    for hit in hits:
        header = f"{hit['book_name']} {hit['chapter']}:{hit['start_verse']}-{hit['end_verse']}"
        if hit["title"]:
            header += f" — {hit['title']}"
        typer.echo(header)
        if hit["summary"]:
            typer.echo(f"  Tóm tắt: {hit['summary']}")
        for verse in hit["verses"]:
            typer.echo(f"  [{verse['verse']}] {verse['text']}")
        if hit["entities"]:
            names = ", ".join(f"{e['name']} ({e['type']})" for e in hit["entities"])
            typer.echo(f"  Thực thể: {names}")
        if hit["cross_references"]:
            refs = ", ".join(
                f"{cr['to_book_slug']} {cr['to_chapter']}:{cr['to_verse_start']}-{cr['to_verse_end']}"
                for cr in hit["cross_references"]
            )
            typer.echo(f"  Tham chiếu chéo: {refs}")
