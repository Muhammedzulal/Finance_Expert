"""Docker scraper konteyneri baslaticisi.

1) Acilista canli fiyat guncelleme is parcacigini bagimsiz olarak baslatir:
   her PRICE_INTERVAL_SECONDS (varsayilan 60 sn) icinde tum 65 hissenin guncel
   fiyatini haber botlarini veya 3 aylik gecmis cekimini beklemeden paralel gunceller.
2) Arka planda tek seferlik 3 aylik fiyat gecmisini (yfinance) senkronize eder.
3) Ana dongude haber botlarini (Bloomberg HT, Mynet, AA, Investing) periyodik calistirir.
"""

import os
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Web_scaper"))

import news_scheduler
import price_scraper
import sync_to_backend


def _live_price_loop(interval_seconds: int) -> None:
    """Canli hisse fiyatlarini haberlerden bagimsiz olarak tam dakikada bir (interval_seconds) yeniler."""
    while True:
        started = time.monotonic()
        try:
            price_scraper.fetch_and_append_quotes(
                sync_backend=True,
                include_history=False,
            )
        except Exception as exc:
            print(f"[price-loop] Canli fiyat dongusu hatasi: {exc}", flush=True)
        elapsed = time.monotonic() - started
        sleep_for = max(5.0, interval_seconds - elapsed)
        time.sleep(sleep_for)


def _initial_history_sync() -> None:
    """Grafikler icin 30 gunluk gecmis kapanislari canli fiyatlari bloklamadan yukler."""
    time.sleep(20)
    try:
        price_scraper.fetch_and_append_quotes(
            sync_backend=True,
            include_history=True,
            history_days=30,
        )
    except Exception as exc:
        print(f"[history-init] Gecmis fiyat senkronizasyonu uyarisi: {exc}", flush=True)


def main() -> None:
    news_interval = int(os.getenv("SCRAPER_INTERVAL_SECONDS", "60"))
    price_interval = int(os.getenv("PRICE_INTERVAL_SECONDS", "60"))

    # Canli fiyatlari haber botlarindan tamamen bagimsiz arka plan is parcaciginda baslat
    threading.Thread(
        target=_live_price_loop,
        args=(price_interval,),
        name="live-price-loop",
        daemon=True,
    ).start()

    # 30 gunluk gecmis veriyi canli fiyatlari engellemeden ayri is parcaciginda cek
    threading.Thread(
        target=_initial_history_sync,
        name="initial-history-sync",
        daemon=True,
    ).start()

    try:
        sync_to_backend.sync_all_news(validate_only=False, fetch_all=False)
    except Exception as exc:
        print(f"[scraper-init] Ilk arsiv senkronizasyonu uyarisi: {exc}", flush=True)

    # Haber botlari kendi dongusunde calisir; fiyatlar yukaridaki bagimsiz thread'de akar
    news_scheduler.start_orchestrated_loop(
        interval_seconds=news_interval,
        sync_backend=True,
        run_kap=False,
        include_prices=False,
    )


if __name__ == "__main__":
    main()
