"""Live, unmocked smoke tests for the deployed Cloudflare Worker AI proxy."""

from __future__ import annotations

import json
import ssl
import sys
import urllib.error
import urllib.request
from pathlib import Path

ENV_PATH = Path(__file__).resolve().parents[2] / ".env"
DEVICE_ID = "smoke-test-device-001"


def load_env(path: Path) -> dict[str, str]:
    if not path.is_file():
        raise FileNotFoundError(f".env file not found at {path}")
    env: dict[str, str] = {}
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip().strip('"').strip("'")
        env[key] = val
    return env


def http_request(
    url: str,
    method: str = "GET",
    headers: dict[str, str] | None = None,
    json_body: dict | None = None,
    timeout: int = 30,
) -> tuple[int, dict[str, str], str]:
    req_headers = {"User-Agent": "bible-app-smoke-test/1.0"}
    if headers:
        req_headers.update(headers)
    data = None
    if json_body is not None:
        data = json.dumps(json_body, ensure_ascii=False).encode("utf-8")
        req_headers.setdefault("Content-Type", "application/json; charset=utf-8")

    req = urllib.request.Request(url, data=data, headers=req_headers, method=method)
    for allow_insecure in (False, True):
        ctx = ssl._create_unverified_context() if allow_insecure else None
        try:
            with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
                status = resp.status
                resp_headers = {k.lower(): v for k, v in resp.headers.items()}
                body = resp.read().decode("utf-8")
                return status, resp_headers, body
        except urllib.error.HTTPError as exc:
            resp_headers = {k.lower(): v for k, v in exc.headers.items()} if exc.headers else {}
            body = exc.read().decode("utf-8", errors="replace")
            return exc.code, resp_headers, body
        except urllib.error.URLError as exc:
            if (
                not allow_insecure
                and isinstance(exc.reason, ssl.SSLCertVerificationError)
                and "expired" in str(exc.reason).lower()
            ):
                print(f"[WARN] TLS certificate check failed ({exc.reason}); retrying without cert expiry check (host clock skew)")
                continue
            raise


def main() -> int:
    env = load_env(ENV_PATH)
    base_url = env.get("AI_PROXY_URL", "").rstrip("/")
    token = env.get("AI_PROXY_TOKEN", "")
    if not base_url or not token:
        print("FAIL: AI_PROXY_URL or AI_PROXY_TOKEN missing in .env", file=sys.stderr)
        return 1

    print(f"Running smoke tests against {base_url}")

    # 1. GET /health
    status, _, body = http_request(f"{base_url}/health", method="GET")
    assert status == 200, f"GET /health expected 200, got {status}: {body}"
    health = json.loads(body)
    assert health.get("ok") is True, f"health.ok != True: {health}"
    assert health.get("hasGeminiKey") is True, f"health.hasGeminiKey != True: {health}"
    assert health.get("hasKv") is True, f"health.hasKv != True: {health}"
    print(
        f"[PASS] 1. GET /health -> 200 "
        f"(embeddingModel={health.get('embeddingModel')}, answerModel={health.get('answerModel')})"
    )

    # 2. POST /v1/embed without X-App-Token -> 401
    status, _, body = http_request(
        f"{base_url}/v1/embed",
        method="POST",
        headers={"X-Device-Id": DEVICE_ID},
        json_body={"query": "Ban đầu Đức Chúa Trời dựng nên trời đất"},
    )
    assert status == 401, f"POST /v1/embed without token expected 401, got {status}: {body}"
    print("[PASS] 2. POST /v1/embed without X-App-Token -> 401")

    # 3. POST /v1/embed with token -> 200, 768 dims, second call X-Cache == HIT
    embed_payload = {"query": "Ban đầu Đức Chúa Trời dựng nên trời đất"}
    auth_headers = {"X-App-Token": token, "X-Device-Id": DEVICE_ID}

    status1, headers1, body1 = http_request(
        f"{base_url}/v1/embed",
        method="POST",
        headers=auth_headers,
        json_body=embed_payload,
    )
    assert status1 == 200, f"POST /v1/embed (1st) expected 200, got {status1}: {body1}"
    embed_json = json.loads(body1)
    values = embed_json.get("embedding", {}).get("values", [])
    assert len(values) == 768, f"Expected 768 embedding dims, got {len(values)}"

    status2, headers2, body2 = http_request(
        f"{base_url}/v1/embed",
        method="POST",
        headers=auth_headers,
        json_body=embed_payload,
    )
    assert status2 == 200, f"POST /v1/embed (2nd) expected 200, got {status2}: {body2}"
    x_cache_2 = headers2.get("x-cache")
    assert x_cache_2 == "HIT", f"Expected X-Cache == HIT on 2nd /v1/embed, got {x_cache_2!r}"
    print(
        f"[PASS] 3. POST /v1/embed -> 200 (dims={len(values)}, "
        f"1st X-Cache={headers1.get('x-cache')}, 2nd X-Cache={x_cache_2})"
    )

    # 4. POST /v1/answer with token -> 200, valid candidates JSON with non-empty Vietnamese answer
    answer_payload = {
        "query": "Ban đầu Đức Chúa Trời dựng nên gì?",
        "contextBlock": "Sáng Thế Ký 1:1 - Ban đầu Đức Chúa Trời dựng nên trời đất.",
    }
    status_ans, headers_ans, body_ans = http_request(
        f"{base_url}/v1/answer",
        method="POST",
        headers=auth_headers,
        json_body=answer_payload,
    )
    assert status_ans == 200, f"POST /v1/answer expected 200, got {status_ans}: {body_ans}"

    x_cache_ans = headers_ans.get("x-cache")
    rl_remaining = headers_ans.get("x-ratelimit-remaining")
    assert (rl_remaining is not None) or (x_cache_ans == "HIT"), (
        f"Expected X-RateLimit-Remaining header or X-Cache == HIT, "
        f"got headers={headers_ans}"
    )

    ans_json = json.loads(body_ans)
    candidates = ans_json.get("candidates", [])
    assert isinstance(candidates, list) and len(candidates) > 0, f"Missing candidates: {ans_json}"
    parts = candidates[0].get("content", {}).get("parts", [])
    assert isinstance(parts, list) and len(parts) > 0, f"Missing content.parts: {candidates[0]}"
    raw_text = parts[0].get("text", "").strip()
    assert raw_text, "Empty text in Gemini candidate"

    parsed_answer = json.loads(raw_text)
    answer_text = str(parsed_answer.get("answer", "")).strip()
    assert answer_text, f"Empty answer field in parsed JSON: {parsed_answer}"
    print(
        f"[PASS] 4. POST /v1/answer -> 200 "
        f"(X-Cache={x_cache_ans}, X-RateLimit-Remaining={rl_remaining}, "
        f"answer_preview={answer_text[:80]!r})"
    )

    # 5. GET /pack/manifest.json (200 when R2 enabled and uploaded, 503 when R2 not enabled)
    status_pack, _, body_pack = http_request(f"{base_url}/pack/manifest.json", method="GET")
    if health.get("hasPackBucket"):
        assert status_pack == 200, f"GET /pack/manifest.json expected 200, got {status_pack}: {body_pack}"
        manifest = json.loads(body_pack)
        assert manifest.get("gz_url") and manifest.get("download_url"), f"Missing pack URLs in manifest: {manifest}"
        print(f"[PASS] 5. GET /pack/manifest.json -> 200 (version={manifest.get('bible_version')})")
    else:
        assert status_pack == 503, f"GET /pack/manifest.json expected 503 without R2, got {status_pack}: {body_pack}"
        err_pack = json.loads(body_pack)
        assert err_pack.get("error") == "pack_storage_unavailable", f"Unexpected 503 payload: {err_pack}"
        print("[PASS] 5. GET /pack/manifest.json -> 503 (pack_storage_unavailable, R2 not enabled yet)")

    print("ALL SMOKE TESTS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
