import sqlite3
from types import SimpleNamespace

import numpy as np
import pytest

from bible_kg.embedder import (
    DEFAULT_EMBED_MODEL,
    EMBEDDING_DIM,
    quantize_l2_int8,
    run_embed_stage,
)
from bible_kg.schema import init_knowledge_db


def test_quantize_l2_int8_normalizes_and_clamps():
    vec = [3.0, 4.0] + [0.0] * (EMBEDDING_DIM - 2)
    raw = quantize_l2_int8(vec)

    assert isinstance(raw, bytes)
    assert len(raw) == EMBEDDING_DIM

    arr = np.frombuffer(raw, dtype=np.int8)
    assert arr[0] == 76
    assert arr[1] == 102
    assert np.all(arr[2:] == 0)
    assert np.all((arr >= -127) & (arr <= 127))


def test_quantize_l2_int8_handles_zero_vector_and_invalid_dim():
    zero_raw = quantize_l2_int8([0.0] * EMBEDDING_DIM)
    assert zero_raw == bytes(EMBEDDING_DIM)

    with pytest.raises(ValueError):
        quantize_l2_int8([1.0, 2.0, 3.0])

    with pytest.raises(ValueError):
        quantize_l2_int8([0.0] * (EMBEDDING_DIM + 1))


class _FakeRateLimitError(Exception):
    def __init__(self, message: str = "HTTP 429 Too Many Requests"):
        super().__init__(message)
        self.code = 429


class _FakeEmbedModels:
    def __init__(self, fail_first_n: int = 0):
        self.calls: list[dict] = []
        self._remaining_failures = fail_first_n

    def embed_content(self, *, model: str, contents: list[str], config: dict):
        self.calls.append({"model": model, "contents": list(contents), "config": dict(config)})
        if self._remaining_failures > 0:
            self._remaining_failures -= 1
            raise _FakeRateLimitError()

        embeddings = []
        for idx, _ in enumerate(contents):
            vec = [0.0] * EMBEDDING_DIM
            vec[0] = float(idx + 1)
            vec[1] = 2.0
            embeddings.append(SimpleNamespace(values=vec))
        return SimpleNamespace(embeddings=embeddings)


class _FakeClient:
    def __init__(self, fail_first_n: int = 0):
        self.models = _FakeEmbedModels(fail_first_n=fail_first_n)


def _seed_sample_db(conn: sqlite3.Connection) -> None:
    init_knowledge_db(conn)
    conn.executemany(
        "INSERT INTO passages(id, book_slug, chapter, start_verse, end_verse, title, summary) VALUES (?, ?, ?, ?, ?, ?, ?)",
        [
            (1, "sang-the-ky", 1, 1, 2, "Sáng tạo", "Đức Chúa Trời dựng nên trời đất."),
            (2, "sang-the-ky", 1, 3, 5, "Ánh sáng", "Đức Chúa Trời phán phải có sự sáng."),
            (3, "xuat-e-dip-to", 1, 1, 2, "Dân Y-sơ-ra-ên", "Con cái Y-sơ-ra-ên tại Ê-díp-tô."),
        ],
    )
    conn.executemany(
        "INSERT INTO verses(id, book_slug, chapter, verse, passage_id, text) VALUES (?, ?, ?, ?, ?, ?)",
        [
            (1, "sang-the-ky", 1, 1, 1, "Ban đầu Đức Chúa Trời dựng nên trời đất."),
            (2, "sang-the-ky", 1, 2, 1, "Vả, đất là vô hình và trống không."),
            (3, "sang-the-ky", 1, 3, 2, "Đức Chúa Trời phán rằng: Phải có sự sáng."),
            (4, "xuat-e-dip-to", 1, 1, 3, "Nầy là tên các con trai Y-sơ-ra-ên."),
        ],
    )
    conn.executemany(
        "INSERT INTO entities(id, name, canonical_name, type, description) VALUES (?, ?, ?, ?, ?)",
        [
            (10, "Đức Chúa Trời", "duc chua troi", "DEITY", "Đấng Tạo Hóa"),
            (11, "Y-sơ-ra-ên", "y-so-ra-en", "GROUP", "Tuyển dân"),
        ],
    )
    conn.commit()


def test_run_embed_stage_batches_retries_and_checkpoints():
    conn = sqlite3.connect(":memory:")
    _seed_sample_db(conn)

    client = _FakeClient(fail_first_n=1)
    sleeps: list[float] = []

    stats1 = run_embed_stage(
        conn,
        client,
        batch_size=2,
        sleep_fn=sleeps.append,
    )

    assert stats1 == {
        "passages_embedded": 3,
        "entities_embedded": 2,
        "passages_skipped": 0,
        "entities_skipped": 0,
    }
    assert sleeps == [2.0]

    # 1 failed attempt + 2 passage batches (2 + 1) + 1 entity batch (2) = 4 calls
    assert len(client.models.calls) == 4
    for call in client.models.calls:
        assert call["model"] == DEFAULT_EMBED_MODEL == "gemini-embedding-001"
        assert call["config"] == {
            "output_dimensionality": EMBEDDING_DIM,
            "task_type": "RETRIEVAL_DOCUMENT",
        }

    # Verify passage text includes title, summary, and verses
    first_passage_text = client.models.calls[0]["contents"][0]
    assert "Sáng tạo" in first_passage_text
    assert "Ban đầu Đức Chúa Trời dựng nên trời đất." in first_passage_text

    # Verify stored BLOBs are 768 bytes each
    p_rows = conn.execute("SELECT passage_id, vec FROM passage_embeddings ORDER BY passage_id").fetchall()
    e_rows = conn.execute("SELECT entity_id, vec FROM entity_embeddings ORDER BY entity_id").fetchall()
    assert [r[0] for r in p_rows] == [1, 2, 3]
    assert [r[0] for r in e_rows] == [10, 11]
    assert all(isinstance(r[1], bytes) and len(r[1]) == EMBEDDING_DIM for r in p_rows + e_rows)

    # Second run should skip all already-embedded IDs and make no API calls
    calls_before = len(client.models.calls)
    stats2 = run_embed_stage(conn, client, batch_size=2, sleep_fn=sleeps.append)
    assert stats2 == {
        "passages_embedded": 0,
        "entities_embedded": 0,
        "passages_skipped": 3,
        "entities_skipped": 2,
    }
    assert len(client.models.calls) == calls_before
    conn.close()
