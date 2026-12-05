"""Docker scraper konteyneri baslaticisi.

1) Acilista mevcut baslangic verilerini (haberler + 30 gunluk fiyat gecmisi) bir kez senkronize eder.
2) Ardindan her SCRAPER_INTERVAL_SECONDS (varsayilan 60 sn) icinde canli haber ve fiyat ceken
   news_scheduler dongusunu surdurur.
"""

import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Web_scaper"))

import news_scheduler
import sync_to_backend


def main() -> None:
    interval = int(os.getenv("SCRAPER_INTERVAL_SECONDS", "60"))
    try:
        sync_to_backend.sync_all_news(validate_only=False, fetch_all=False)
    except Exception as exc:
        print(f"[scraper-init] Ilk arsiv senkronizasyonu uyarisi: {exc}", flush=True)

    news_scheduler.start_orchestrated_loop(
        interval_seconds=interval,
        sync_backend=True,
        run_kap=False,
        include_prices=True,
    )


if __name__ == "__main__":
    main()
