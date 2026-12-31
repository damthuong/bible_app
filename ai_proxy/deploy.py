"""Deploy bible-ai-proxy Worker, KV namespace, and Secrets via Cloudflare API."""

from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ENV_PATH = ROOT / ".env"
WORKER_JS = Path(__file__).resolve().parent / "src" / "worker.js"
SCRIPT_NAME = "bible-ai-proxy"
KV_TITLE = "bible-ai-proxy-kv"
R2_BUCKET_NAME = "bible-knowledge-pack"


def load_env(path: Path) -> dict[str, str]:
    env: dict[str, str] = {}
    if not path.exists():
        return env
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip().strip('"').strip("'")
    return env


def cf_request(
    token: str,
    method: str,
    path: str,
    body: bytes | dict | None = None,
    content_type: str | None = "application/json",
    timeout: int = 30,
) -> dict:
    url = f"https://api.cloudflare.com/client/v4{path}"
    headers = {"Authorization": f"Bearer {token}"}
    data: bytes | None = None
    if isinstance(body, dict):
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    elif isinstance(body, bytes):
        data = body
        if content_type:
            headers["Content-Type"] = content_type

    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"CF {method} {path} -> HTTP {exc.code}: {err_body}") from exc


def ensure_subdomain(token: str, account_id: str) -> str:
    try:
        res = cf_request(token, "GET", f"/accounts/{account_id}/workers/subdomain")
        sub = res.get("result", {}).get("subdomain")
        if sub:
            return sub
    except RuntimeError:
        pass

    for candidate in ("dvthuong-bible", f"bible-ai-{account_id[:6]}"):
        try:
            res = cf_request(
                token,
                "PUT",
                f"/accounts/{account_id}/workers/subdomain",
                {"subdomain": candidate},
            )
            sub = res.get("result", {}).get("subdomain")
            if sub:
                return sub
        except RuntimeError:
            continue
    raise RuntimeError("Could not register a workers.dev subdomain.")


def ensure_kv_namespace(token: str, account_id: str) -> str:
    res = cf_request(token, "GET", f"/accounts/{account_id}/storage/kv/namespaces?per_page=100")
    for ns in res.get("result", []):
        if ns.get("title") == KV_TITLE:
            return ns["id"]
    created = cf_request(
        token,
        "POST",
        f"/accounts/{account_id}/storage/kv/namespaces",
        {"title": KV_TITLE},
    )
    return created["result"]["id"]


def ensure_r2_bucket(
    token: str,
    account_id: str,
    bucket_name: str = R2_BUCKET_NAME,
) -> bool:
    """Ensure the R2 bucket exists; return False with a warning if R2 is not enabled."""
    try:
        res = cf_request(token, "GET", f"/accounts/{account_id}/r2/buckets")
        result = res.get("result", {})
        buckets = result.get("buckets", []) if isinstance(result, dict) else result
        if any(b.get("name") == bucket_name for b in buckets if isinstance(b, dict)):
            return True
        cf_request(
            token,
            "POST",
            f"/accounts/{account_id}/r2/buckets",
            {"name": bucket_name},
        )
        return True
    except RuntimeError as exc:
        print(f"R2_NOT_ENABLED: {exc}")
        return False


def upload_worker(
    token: str,
    account_id: str,
    kv_id: str,
    gemini_key: str,
    proxy_token: str,
    r2_bucket_name: str | None = None,
) -> None:
    worker_source = WORKER_JS.read_text(encoding="utf-8")
    bindings = [
        {"type": "kv_namespace", "name": "RATE_LIMIT_KV", "namespace_id": kv_id},
        {"type": "plain_text", "name": "GEMINI_EMBEDDING_MODEL", "text": "gemini-embedding-001"},
        {"type": "plain_text", "name": "GEMINI_ANSWER_MODEL", "text": "gemini-3.1-flash-lite"},
        {"type": "plain_text", "name": "DAILY_LIMIT", "text": "20"},
        {"type": "plain_text", "name": "MINUTE_LIMIT", "text": "10"},
        {"type": "secret_text", "name": "GEMINI_API_KEY", "text": gemini_key},
        {"type": "secret_text", "name": "AI_PROXY_TOKEN", "text": proxy_token},
    ]
    if r2_bucket_name:
        bindings.append({"type": "r2_bucket", "name": "PACK_BUCKET", "bucket_name": r2_bucket_name})

    metadata = {
        "main_module": "worker.js",
        "compatibility_date": "2026-01-01",
        "bindings": bindings,
    }

    boundary = "----BibleAiProxyBoundary7MA4YWxkTrZu0gW"
    parts = [
        (
            f"--{boundary}\r\n"
            'Content-Disposition: form-data; name="metadata"\r\n'
            "Content-Type: application/json\r\n\r\n"
            f"{json.dumps(metadata)}\r\n"
        ).encode("utf-8"),
        (
            f"--{boundary}\r\n"
            'Content-Disposition: form-data; name="worker.js"; filename="worker.js"\r\n'
            "Content-Type: application/javascript+module\r\n\r\n"
            f"{worker_source}\r\n"
        ).encode("utf-8"),
        f"--{boundary}--\r\n".encode("utf-8"),
    ]
    body = b"".join(parts)

    cf_request(
        token,
        "PUT",
        f"/accounts/{account_id}/workers/scripts/{SCRIPT_NAME}",
        body=body,
        content_type=f"multipart/form-data; boundary={boundary}",
    )

    # Enable workers.dev route for the script.
    cf_request(
        token,
        "POST",
        f"/accounts/{account_id}/workers/scripts/{SCRIPT_NAME}/subdomain",
        {"enabled": True},
    )


def main() -> int:
    env = load_env(ENV_PATH)
    cf_token = env.get("CLOUDFLARE_API_TOKEN") or os.environ.get("CLOUDFLARE_API_TOKEN", "")
    account_id = env.get("CLOUDFLARE_ACCOUNT_ID") or os.environ.get("CLOUDFLARE_ACCOUNT_ID", "")
    gemini_key = env.get("GEMINI_API_KEY") or os.environ.get("GEMINI_API_KEY", "")
    proxy_token = env.get("AI_PROXY_TOKEN") or os.environ.get("AI_PROXY_TOKEN", "")

    if not all([cf_token, account_id, gemini_key, proxy_token]):
        print("Missing required variables in .env", file=sys.stderr)
        return 1

    subdomain = ensure_subdomain(cf_token, account_id)
    kv_id = ensure_kv_namespace(cf_token, account_id)
    r2_enabled = ensure_r2_bucket(cf_token, account_id, R2_BUCKET_NAME)
    upload_worker(
        cf_token,
        account_id,
        kv_id,
        gemini_key,
        proxy_token,
        r2_bucket_name=R2_BUCKET_NAME if r2_enabled else None,
    )

    worker_url = f"https://{SCRIPT_NAME}.{subdomain}.workers.dev"
    print("DEPLOY_OK")
    print(f"WORKER_URL={worker_url}")
    print(f"KV_ID={kv_id}")
    print(f"R2_ENABLED={r2_enabled}")
    if r2_enabled:
        print(f"R2_BUCKET={R2_BUCKET_NAME}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
