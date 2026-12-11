"""Son haberleri yeni AI prompt surumuyle (news-impact-v4-tr) yeniden analiz kuyruguna alir.

Kullanim:
  python tools/reanalyze_recent_news.py --limit 40
"""

import argparse
import json
import os
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


def _load_env() -> None:
    root = Path(__file__).resolve().parent.parent
    for env_file in (root / ".env", root / "ai" / ".env", root / "backend" / ".env"):
        if not env_file.exists():
            continue
        for line in env_file.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))


def main() -> None:
    _load_env()
    parser = argparse.ArgumentParser(description="Son haberleri yeni AI surumuyle yeniden analiz ettirir.")
    parser.add_argument("--url", default=os.getenv("BACKEND_URL", "http://127.0.0.1:8000"))
    parser.add_argument("--api-key", default=os.getenv("INTERNAL_API_KEY", ""))
    parser.add_argument("--limit", type=int, default=40)
    parser.add_argument("--prompt-version", default="news-impact-v4-tr")
    args = parser.parse_args()

    if not args.api_key:
        raise SystemExit("HATA: INTERNAL_API_KEY gerekli (--api-key veya .env).")

    qs = urllib.parse.urlencode({"limit": args.limit, "target_prompt_version": args.prompt_version})
    url = f"{args.url.rstrip('/')}/api/v1/internal/analysis-jobs/reanalyze?{qs}"
    req = urllib.request.Request(
        url,
        data=b"{}",
        headers={
            "Content-Type": "application/json",
            "Accept": "application/json",
            "X-API-Key": args.api_key,
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            print(f"OK: {data.get('queued', 0)} haber '{data.get('target_prompt_version')}' icin yeniden analiz sirasina alindi.")
    except urllib.error.HTTPError as e:
        raise SystemExit(f"HTTP {e.code}: {e.read().decode('utf-8', 'replace')}") from None


if __name__ == "__main__":
    main()
