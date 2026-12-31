"""Upload GraphRAG knowledge pack (bible_knowledge.db.gz + manifest.json) to Cloudflare R2."""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

AI_PROXY_DIR = Path(__file__).resolve().parent
if str(AI_PROXY_DIR) not in sys.path:
    sys.path.insert(0, str(AI_PROXY_DIR))

from deploy import ENV_PATH, R2_BUCKET_NAME, ROOT, cf_request, load_env  # noqa: E402


def build_uploaded_manifest(manifest_path: Path, proxy_url: str) -> bytes:
    """Return manifest JSON bytes with gz_url and download_url set to the Worker R2 route."""
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    pack_gz_url = f"{proxy_url.rstrip('/')}/pack/bible_knowledge.db.gz"
    manifest["gz_url"] = pack_gz_url
    manifest["download_url"] = pack_gz_url
    return json.dumps(manifest, ensure_ascii=False, indent=2).encode("utf-8")


def upload_r2_object(
    token: str,
    account_id: str,
    bucket_name: str,
    key: str,
    data: bytes,
    content_type: str,
) -> dict:
    """Upload a single object to Cloudflare R2 via the Cloudflare v4 API."""
    return cf_request(
        token,
        "PUT",
        f"/accounts/{account_id}/r2/buckets/{bucket_name}/objects/{key}",
        body=data,
        content_type=content_type,
        timeout=120,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Upload GraphRAG knowledge pack to Cloudflare R2.")
    parser.add_argument(
        "--pack-dir",
        type=Path,
        default=ROOT / "knowledge_builder" / "output",
        help="Directory containing bible_knowledge.db.gz and manifest.json",
    )
    parser.add_argument(
        "--bucket",
        default=R2_BUCKET_NAME,
        help="Target Cloudflare R2 bucket name",
    )
    args = parser.parse_args()

    env = load_env(ENV_PATH)
    cf_token = env.get("CLOUDFLARE_API_TOKEN") or os.environ.get("CLOUDFLARE_API_TOKEN", "")
    account_id = env.get("CLOUDFLARE_ACCOUNT_ID") or os.environ.get("CLOUDFLARE_ACCOUNT_ID", "")
    proxy_url = env.get("AI_PROXY_URL") or os.environ.get("AI_PROXY_URL", "")

    if not all([cf_token, account_id, proxy_url]):
        print(
            "Missing required variables (CLOUDFLARE_API_TOKEN, CLOUDFLARE_ACCOUNT_ID, AI_PROXY_URL) in .env",
            file=sys.stderr,
        )
        return 1

    gz_path = args.pack_dir / "bible_knowledge.db.gz"
    manifest_path = args.pack_dir / "manifest.json"
    if not gz_path.is_file() or not manifest_path.is_file():
        print(
            f"Missing pack files in {args.pack_dir} (expected bible_knowledge.db.gz and manifest.json)",
            file=sys.stderr,
        )
        return 1

    gz_bytes = gz_path.read_bytes()
    manifest_bytes = build_uploaded_manifest(manifest_path, proxy_url)

    upload_r2_object(
        cf_token,
        account_id,
        args.bucket,
        "bible_knowledge.db.gz",
        gz_bytes,
        "application/gzip",
    )
    print(f"UPLOADED bible_knowledge.db.gz ({len(gz_bytes)} bytes) -> r2://{args.bucket}/bible_knowledge.db.gz")

    upload_r2_object(
        cf_token,
        account_id,
        args.bucket,
        "manifest.json",
        manifest_bytes,
        "application/json; charset=utf-8",
    )
    print(f"UPLOADED manifest.json ({len(manifest_bytes)} bytes) -> r2://{args.bucket}/manifest.json")
    print(f"PACK_MANIFEST_URL={proxy_url.rstrip('/')}/pack/manifest.json")
    print(f"PACK_GZ_URL={proxy_url.rstrip('/')}/pack/bible_knowledge.db.gz")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
