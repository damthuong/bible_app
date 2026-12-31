"""Batch embedder (gemini-embedding-001) and L2-normalized int8 quantizer."""

from __future__ import annotations

from collections import defaultdict
import sqlite3
import time
from typing import Any, Callable

import numpy as np

DEFAULT_EMBED_MODEL = "gemini-embedding-001"
EMBEDDING_DIM = 768
_RETRYABLE_STATUS_CODES = {429, 500, 502, 503, 504}


def quantize_l2_int8(
    vec: list[float] | np.ndarray,
    expected_dim: int = EMBEDDING_DIM,
) -> bytes:
    """L2-normalize a vector and quantize it to signed int8 bytes in [-127, 127]."""
    arr = np.asarray(vec, dtype=np.float64)
    if arr.ndim != 1 or arr.shape[0] != expected_dim:
        raise ValueError(f"Expected 1D vector of length {expected_dim}, got shape {arr.shape}")

    norm = float(np.linalg.norm(arr))
    if norm == 0.0 or not np.isfinite(norm):
        return bytes(expected_dim)

    unit = arr / norm
    quantized = np.clip(np.round(unit * 127.0), -127, 127).astype(np.int8)
    return quantized.tobytes()


def _is_retryable_error(exc: Exception) -> bool:
    code = getattr(exc, "code", None) or getattr(exc, "status_code", None)
    if code in _RETRYABLE_STATUS_CODES:
        return True
    msg = str(exc).upper()
    return "RESOURCE_EXHAUSTED" in msg or any(str(c) in msg for c in _RETRYABLE_STATUS_CODES)


def _embed_batch_with_retry(
    client: Any,
    texts: list[str],
    model: str,
    max_retries: int,
    base_backoff: float,
    sleep_fn: Callable[[float], None],
) -> list[list[float]]:
    config = {
        "output_dimensionality": EMBEDDING_DIM,
        "task_type": "RETRIEVAL_DOCUMENT",
    }
    for attempt in range(max_retries + 1):
        try:
            response = client.models.embed_content(
                model=model,
                contents=texts,
                config=config,
            )
            return [list(emb.values) for emb in response.embeddings]
        except Exception as exc:
            if attempt >= max_retries or not _is_retryable_error(exc):
                raise
            sleep_fn(base_backoff * (2**attempt))
    raise RuntimeError("Unreachable retry loop exit")


def _embed_items(
    conn: sqlite3.Connection,
    client: Any,
    items: list[tuple[int, str]],
    insert_sql: str,
    batch_size: int,
    model: str,
    max_retries: int,
    base_backoff: float,
    sleep_fn: Callable[[float], None],
) -> int:
    embedded = 0
    for start in range(0, len(items), batch_size):
        batch = items[start : start + batch_size]
        ids = [item_id for item_id, _ in batch]
        texts = [text for _, text in batch]

        vectors = _embed_batch_with_retry(
            client=client,
            texts=texts,
            model=model,
            max_retries=max_retries,
            base_backoff=base_backoff,
            sleep_fn=sleep_fn,
        )
        rows = [(item_id, quantize_l2_int8(vec)) for item_id, vec in zip(ids, vectors)]
        conn.executemany(insert_sql, rows)
        conn.commit()
        embedded += len(rows)
    return embedded


def _fetch_unembedded_passages(conn: sqlite3.Connection) -> list[tuple[int, str]]:
    passage_rows = conn.execute(
        """
        SELECT p.id, p.title, p.summary
        FROM passages p
        LEFT JOIN passage_embeddings pe ON pe.passage_id = p.id
        WHERE pe.passage_id IS NULL
        ORDER BY p.id
        """
    ).fetchall()
    if not passage_rows:
        return []

    verses_by_passage: dict[int, list[str]] = defaultdict(list)
    verse_rows = conn.execute(
        """
        SELECT v.passage_id, v.text
        FROM verses v
        LEFT JOIN passage_embeddings pe ON pe.passage_id = v.passage_id
        WHERE v.passage_id IS NOT NULL AND pe.passage_id IS NULL
        ORDER BY v.passage_id, v.verse
        """
    ).fetchall()
    for passage_id, text in verse_rows:
        if text:
            verses_by_passage[passage_id].append(text)

    items: list[tuple[int, str]] = []
    for passage_id, title, summary in passage_rows:
        verse_block = " ".join(verses_by_passage.get(passage_id, ()))
        parts = [part for part in (title, summary, verse_block) if part]
        items.append((passage_id, "\n".join(parts)))
    return items


def _fetch_unembedded_entities(conn: sqlite3.Connection) -> list[tuple[int, str]]:
    entity_rows = conn.execute(
        """
        SELECT e.id, e.name, e.type, e.description
        FROM entities e
        LEFT JOIN entity_embeddings ee ON ee.entity_id = e.id
        WHERE ee.entity_id IS NULL
        ORDER BY e.id
        """
    ).fetchall()
    items: list[tuple[int, str]] = []
    for entity_id, name, entity_type, description in entity_rows:
        parts = [part for part in (name, entity_type, description) if part]
        items.append((entity_id, "\n".join(parts)))
    return items


def run_embed_stage(
    conn: sqlite3.Connection,
    client: Any,
    batch_size: int = 50,
    model: str = DEFAULT_EMBED_MODEL,
    max_retries: int = 5,
    base_backoff: float = 2.0,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> dict[str, int]:
    """Embed unembedded passages and entities in batches with int8 quantization."""
    passages_skipped = conn.execute(
        "SELECT COUNT(*) FROM passages p INNER JOIN passage_embeddings pe ON pe.passage_id = p.id"
    ).fetchone()[0]
    entities_skipped = conn.execute(
        "SELECT COUNT(*) FROM entities e INNER JOIN entity_embeddings ee ON ee.entity_id = e.id"
    ).fetchone()[0]

    passage_items = _fetch_unembedded_passages(conn)
    entity_items = _fetch_unembedded_entities(conn)

    passages_embedded = _embed_items(
        conn=conn,
        client=client,
        items=passage_items,
        insert_sql="INSERT OR REPLACE INTO passage_embeddings(passage_id, vec) VALUES (?, ?)",
        batch_size=batch_size,
        model=model,
        max_retries=max_retries,
        base_backoff=base_backoff,
        sleep_fn=sleep_fn,
    )
    entities_embedded = _embed_items(
        conn=conn,
        client=client,
        items=entity_items,
        insert_sql="INSERT OR REPLACE INTO entity_embeddings(entity_id, vec) VALUES (?, ?)",
        batch_size=batch_size,
        model=model,
        max_retries=max_retries,
        base_backoff=base_backoff,
        sleep_fn=sleep_fn,
    )

    return {
        "passages_embedded": passages_embedded,
        "entities_embedded": entities_embedded,
        "passages_skipped": passages_skipped,
        "entities_skipped": entities_skipped,
    }
