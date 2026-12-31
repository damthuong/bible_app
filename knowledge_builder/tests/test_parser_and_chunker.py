from __future__ import annotations

import asyncio
from pathlib import Path

import httpx
import pytest
import respx

from bible_kg.chunker import chunk_chapter_into_passages
from bible_kg.crawler import BibleCrawler
from bible_kg.models import Book, CrossRef, Passage, Verse
from bible_kg.parser import parse_books_from_home, parse_chapter_html


def test_parse_books_from_home_extracts_order_counts_and_testaments():
    ot_links = "\n".join(
        f'<a href="/doc-kinh-thanh/ot{i}/1?v=VI1934">Sách Cựu Ước {i}</a>'
        for i in range(2, 40)
    )
    html = f"""
    <html>
      <body>
        <nav><a href="/gioi-thieu">Giới thiệu</a></nav>
        <div class="books">
          <a href="/doc-kinh-thanh/sa/1?v=VI1934">Sáng-thế Ký</a>
          <a href="/doc-kinh-thanh/sa/2?v=VI1934">2</a>
          <a href="/doc-kinh-thanh/sa/50?v=VI1934">50</a>
          <a href="/doc-kinh-thanh/sa/99?v=NVB">99</a>
          {ot_links}
          <a href="/doc-kinh-thanh/mat/1?v=VI1934">Ma-thi-ơ</a>
          <a href="/doc-kinh-thanh/mat/28?v=VI1934">28</a>
          <a href="/doc-kinh-thanh/kh/1?v=VI1934">Khải-huyền</a>
          <a href="/doc-kinh-thanh/kh/22?v=VI1934">22</a>
        </div>
      </body>
    </html>
    """

    books = parse_books_from_home(html, version="VI1934")

    assert len(books) == 41
    assert books[0] == Book(slug="sa", name="Sáng-thế Ký", testament="OT", chapter_count=50)
    assert books[38] == Book(slug="ot39", name="Sách Cựu Ước 39", testament="OT", chapter_count=1)
    assert books[39] == Book(slug="mat", name="Ma-thi-ơ", testament="NT", chapter_count=28)
    assert books[40] == Book(slug="kh", name="Khải-huyền", testament="NT", chapter_count=22)


def test_parse_chapter_html_verses_headings_and_cross_refs():
    html = """
    <html>
      <body>
        <h3>Navbar Title</h3>
        <div class="col-md-12 bible-read">
          <div class="title">
            <h3>Sự sáng tạo trời đất</h3>
          </div>
          <span class="verse sa_1_1">&emsp;<sup>1</sup>&nbsp;Ban đầu Đức Chúa Trời dựng nên trời đất.<a data-toggle="tooltip" title="2Co 4:6">⚓</a></span>
          <span class="verse sa_1_2">&emsp;<sup>2</sup>&nbsp;Vả, đất là vô hình   và\ntrống không.<a data-toggle="tooltip" title="BADREF">⚓</a></span>
          <h3>Ngày thứ nhất</h3>
          <span class="verse sa_1_3">&emsp;<sup>3</sup>&nbsp;Đức Chúa Trời phán rằng: Phải có sự sáng.<a data-toggle="tooltip" title="2Co 4:6; Sa 1:1-2">⚓</a></span>
        </div>
      </body>
    </html>
    """

    verses, cross_refs, headings = parse_chapter_html(html, book_slug="sa", chapter=1)

    assert verses == [
        Verse(book_slug="sa", chapter=1, verse=1, text="Ban đầu Đức Chúa Trời dựng nên trời đất."),
        Verse(book_slug="sa", chapter=1, verse=2, text="Vả, đất là vô hình và trống không."),
        Verse(book_slug="sa", chapter=1, verse=3, text="Đức Chúa Trời phán rằng: Phải có sự sáng."),
    ]
    assert headings == {1: "Sự sáng tạo trời đất", 3: "Ngày thứ nhất"}
    assert cross_refs == [
        CrossRef(
            from_book_slug="sa",
            from_chapter=1,
            from_verse=1,
            to_book_slug="2co",
            to_chapter=4,
            to_verse_start=6,
            to_verse_end=6,
        ),
        CrossRef(
            from_book_slug="sa",
            from_chapter=1,
            from_verse=3,
            to_book_slug="2co",
            to_chapter=4,
            to_verse_start=6,
            to_verse_end=6,
        ),
        CrossRef(
            from_book_slug="sa",
            from_chapter=1,
            from_verse=3,
            to_book_slug="sa",
            to_chapter=1,
            to_verse_start=1,
            to_verse_end=2,
        ),
    ]


def test_chunk_chapter_into_passages_with_headings_and_long_section():
    verses = [Verse(book_slug="sa", chapter=1, verse=i, text=f"Verse {i}") for i in range(1, 16)]
    headings = {1: "Mở đầu", 4: "Phần dài"}

    passages = chunk_chapter_into_passages("sa", 1, verses, headings, max_verses=10)

    assert passages == [
        Passage(book_slug="sa", chapter=1, start_verse=1, end_verse=3, title="Mở đầu"),
        Passage(book_slug="sa", chapter=1, start_verse=4, end_verse=13, title="Phần dài"),
        Passage(book_slug="sa", chapter=1, start_verse=14, end_verse=15, title="Phần dài"),
    ]


def test_chunk_chapter_into_passages_empty_headings():
    verses = [Verse(book_slug="tv", chapter=119, verse=i, text=f"Verse {i}") for i in range(1, 16)]

    passages = chunk_chapter_into_passages("tv", 119, verses, headings={}, max_verses=10)

    assert passages == [
        Passage(book_slug="tv", chapter=119, start_verse=1, end_verse=10, title=None),
        Passage(book_slug="tv", chapter=119, start_verse=11, end_verse=15, title=None),
    ]
    assert chunk_chapter_into_passages("tv", 119, [], headings={}) == []


@respx.mock
async def test_crawler_fetches_caches_and_serves_from_disk(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    sleep_calls: list[float] = []

    async def fake_sleep(seconds: float) -> None:
        sleep_calls.append(seconds)

    monkeypatch.setattr(asyncio, "sleep", fake_sleep)

    chapter_route = respx.get("https://kinhthanh.httlvn.org/doc-kinh-thanh/sa/1?v=VI1934").mock(
        return_value=httpx.Response(200, text="<html>Chương 1</html>")
    )
    home_route = respx.get("https://kinhthanh.httlvn.org/?v=VI1934").mock(
        return_value=httpx.Response(200, text="<html>Trang chủ</html>")
    )

    crawler = BibleCrawler(cache_dir=tmp_path, concurrency=1, delay_sec=1.5)

    home_html_1 = await crawler.fetch_home("VI1934")
    chapter_html_1 = await crawler.fetch_chapter("sa", 1, "VI1934")

    assert home_html_1 == "<html>Trang chủ</html>"
    assert chapter_html_1 == "<html>Chương 1</html>"
    assert home_route.call_count == 1
    assert chapter_route.call_count == 1
    assert sleep_calls == [1.5, 1.5]
    assert (tmp_path / "VI1934" / "home.html").read_text(encoding="utf-8") == "<html>Trang chủ</html>"
    assert (tmp_path / "VI1934" / "sa" / "1.html").read_text(encoding="utf-8") == "<html>Chương 1</html>"

    # Second fetch must come purely from disk cache without network or sleep
    crawler_resumed = BibleCrawler(cache_dir=tmp_path, concurrency=1, delay_sec=1.5)
    assert await crawler_resumed.fetch_home("VI1934") == "<html>Trang chủ</html>"
    assert await crawler_resumed.fetch_chapter("sa", 1, "VI1934") == "<html>Chương 1</html>"
    assert home_route.call_count == 1
    assert chapter_route.call_count == 1
    assert sleep_calls == [1.5, 1.5]


@respx.mock
async def test_crawler_does_not_cache_http_errors(tmp_path: Path):
    respx.get("https://kinhthanh.httlvn.org/doc-kinh-thanh/sa/2?v=VI1934").mock(
        return_value=httpx.Response(503, text="Service Unavailable")
    )
    crawler = BibleCrawler(cache_dir=tmp_path, concurrency=1, delay_sec=0.0)

    with pytest.raises(httpx.HTTPStatusError):
        await crawler.fetch_chapter("sa", 2, "VI1934")

    assert not (tmp_path / "VI1934" / "sa" / "2.html").exists()
