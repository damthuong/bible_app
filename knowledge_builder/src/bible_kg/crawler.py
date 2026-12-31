"""Rate-limited, disk-cached async HTML crawler for kinhthanh.httlvn.org."""

from __future__ import annotations

import asyncio
import os
import tempfile
from pathlib import Path

import httpx

BASE_URL = "https://kinhthanh.httlvn.org"


def _atomic_write_text(path: Path, content: str) -> None:
    """Write UTF-8 text atomically via a temporary file in the same directory."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=path.parent, suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(content)
        os.replace(tmp_name, path)
    except Exception:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)
        raise


class BibleCrawler:
    """Polite async crawler with disk caching and semaphore-bounded rate limiting."""

    def __init__(
        self,
        cache_dir: Path | str,
        concurrency: int = 1,
        delay_sec: float = 5.0,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        if concurrency < 1:
            raise ValueError("concurrency must be >= 1")
        if delay_sec < 0:
            raise ValueError("delay_sec must be >= 0")
        self.cache_dir = Path(cache_dir)
        self.concurrency = concurrency
        self.delay_sec = delay_sec
        self._client = client
        self._semaphore = asyncio.Semaphore(concurrency)

    async def fetch_home(self, version: str = "VI1934") -> str:
        """Fetch and cache the homepage HTML for a Bible translation version."""
        url = f"{BASE_URL}/?v={version}"
        cache_path = self.cache_dir / version / "home.html"
        return await self._fetch_cached(url, cache_path)

    async def fetch_chapter(
        self, book_slug: str, chapter: int, version: str = "VI1934"
    ) -> str:
        """Fetch and cache a single chapter's HTML for a Bible translation version."""
        url = f"{BASE_URL}/doc-kinh-thanh/{book_slug}/{chapter}?v={version}"
        cache_path = self.cache_dir / version / book_slug / f"{chapter}.html"
        return await self._fetch_cached(url, cache_path)

    async def _http_get(self, url: str) -> str:
        if self._client is not None:
            response = await self._client.get(url)
            response.raise_for_status()
            return response.text

        async with httpx.AsyncClient(timeout=30.0, follow_redirects=True) as client:
            response = await client.get(url)
            response.raise_for_status()
            return response.text

    async def _fetch_cached(self, url: str, cache_path: Path) -> str:
        if cache_path.exists():
            return cache_path.read_text(encoding="utf-8")

        async with self._semaphore:
            if cache_path.exists():
                return cache_path.read_text(encoding="utf-8")

            html = await self._http_get(url)
            if self.delay_sec > 0:
                await asyncio.sleep(self.delay_sec)
            _atomic_write_text(cache_path, html)
            return html
