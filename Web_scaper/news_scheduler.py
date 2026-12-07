"""Finance Expert - Tüm Haber ve Fiyat Botları Zamanlanmış Akış Orkestratörü (Unified News & Price Scheduler).

Bu servis; KAP, Bloomberg HT, Mynet, AA ve Investing haber botlarını ile BIST hisse
fiyatı çekicisini merkezi ve zamanlanmış bir akışta koordine eder.
Her bir botun bağımsız çalışma kabiliyetini ve zamanlanmış aralıklarını korur.
Bir kaynakta oluşabilecek ağ/erişim hataları diğer kaynakların akışını etkilemez.
"""

import argparse
import logging
import os
import sys
import time
from datetime import datetime
from pathlib import Path

# Scraper modüllerini import et
import blmbrght
import mynet_scraper
import aa_scraper
import investing_scraper
import price_scraper

logger = logging.getLogger("news_scheduler")
if not logger.handlers:
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("[%(asctime)s] [%(levelname)s] %(message)s"))
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)

# Varsayılan döngü aralığı: 1 dakika (60 saniye)
DEFAULT_INTERVAL_SECONDS = int(os.getenv("SCRAPER_INTERVAL_SECONDS", "60"))


def run_all_scrapers_once(
    sync_backend: bool = True,
    run_kap: bool = False,
    include_prices: bool = True,
    include_price_history: bool = False,
) -> dict:
    """Tüm haber ve fiyat botlarını tek seferlik sırayla çalıştırır ve sonuçları toplar."""
    start_time = datetime.now()
    cycle_time_str = start_time.strftime("%Y-%m-%d %H:%M:%S")
    logger.info(f"================================================================================")
    logger.info(f"🚀 CANLI AKIŞ DÖNGÜSÜ BAŞLADI: {cycle_time_str}")
    logger.info(f"================================================================================")

    results = {
        "cycle_time": cycle_time_str,
        "sources": {},
        "quotes": {"count": 0, "status": "skipped"},
        "duration_seconds": 0
    }

    # 0. Hisse Fiyat Eşleştirmesi ve Toplama (Öncelikli: konteyner açılır açılmaz tüm 65 hisse güncellensin)
    if include_prices:
        try:
            logger.info("📈 [FİYAT] BIST Hisse Fiyat Eşleme ve Toplayıcı çalıştırılıyor...")
            quotes = price_scraper.fetch_and_append_quotes(
                sync_backend=sync_backend,
                include_history=include_price_history,
            )
            results["quotes"] = {"count": len(quotes), "status": "success"}
        except Exception as e:
            logger.error(f"❌ Fiyat toplayıcı hatası: {e}")
            results["quotes"] = {"count": 0, "status": "error", "error": str(e)}

    # 1. Bloomberg HT Botu
    try:
        logger.info("📡 [1/5] Bloomberg HT botu çalıştırılıyor...")
        bb_news = blmbrght.fetch_and_append_news(sync_backend=sync_backend)
        results["sources"]["BLOOMBERG_HT"] = {"count": len(bb_news), "status": "success"}
    except Exception as e:
        logger.error(f"❌ Bloomberg HT botu hatası: {e}")
        results["sources"]["BLOOMBERG_HT"] = {"count": 0, "status": "error", "error": str(e)}

    # 2. Mynet Finans Botu
    try:
        logger.info("📡 [2/5] Mynet Finans botu çalıştırılıyor...")
        mynet_news = mynet_scraper.fetch_and_append_news(sync_backend=sync_backend)
        results["sources"]["MYNET"] = {"count": len(mynet_news), "status": "success"}
    except Exception as e:
        logger.error(f"❌ Mynet Finans botu hatası: {e}")
        results["sources"]["MYNET"] = {"count": 0, "status": "error", "error": str(e)}

    # 3. Anadolu Ajansı (AA) Botu
    try:
        logger.info("📡 [3/5] Anadolu Ajansı (AA) Ekonomi botu çalıştırılıyor...")
        aa_news = aa_scraper.fetch_and_append_news(sync_backend=sync_backend)
        results["sources"]["AA"] = {"count": len(aa_news), "status": "success"}
    except Exception as e:
        logger.error(f"❌ AA botu hatası: {e}")
        results["sources"]["AA"] = {"count": 0, "status": "error", "error": str(e)}

    # 4. Investing.com Botu
    try:
        logger.info("📡 [4/5] Investing.com Borsa botu çalıştırılıyor...")
        inv_news = investing_scraper.fetch_and_append_news(sync_backend=sync_backend)
        results["sources"]["INVESTING"] = {"count": len(inv_news), "status": "success"}
    except Exception as e:
        logger.error(f"❌ Investing botu hatası: {e}")
        results["sources"]["INVESTING"] = {"count": 0, "status": "error", "error": str(e)}

    # 5. KAP Botu (İsteğe bağlı veya browser tabanlı)
    if run_kap:
        try:
            logger.info("📡 [5/5] KAP Bildirim botu çalıştırılıyor...")
            import kap_scraper
            kap_news = kap_scraper.scrape_kap_today(sync_backend=sync_backend)
            results["sources"]["KAP"] = {"count": len(kap_news), "status": "success"}
        except Exception as e:
            logger.error(f"❌ KAP botu hatası: {e}")
            results["sources"]["KAP"] = {"count": 0, "status": "error", "error": str(e)}
    else:
        results["sources"]["KAP"] = {"count": 0, "status": "skipped", "note": "KAP bağımsız cron ile çalıştırılır"}

    duration = (datetime.now() - start_time).total_seconds()
    results["duration_seconds"] = round(duration, 2)

    total_news = sum(s.get("count", 0) for s in results["sources"].values())
    logger.info(f"--------------------------------------------------------------------------------")
    logger.info(f"✅ Döngü tamamlandı ({results['duration_seconds']}s). Toplam {total_news} haber, {results['quotes'].get('count', 0)} fiyat işlendi.")
    logger.info(f"================================================================================\n")

    return results


def start_orchestrated_loop(
    interval_seconds: int = DEFAULT_INTERVAL_SECONDS,
    sync_backend: bool = True,
    run_kap: bool = False,
    include_prices: bool = True
):
    """Tüm botları belirlenen zaman aralığında sürekli koşturan ana döngü."""
    logger.info("================================================================================")
    logger.info("🚀 FINANCE EXPERT MERKEZİ HABER VE FİYAT ZAMANLAYICISI BAŞLATILDI")
    logger.info(f"⏱️ Kontrol Döngüsü: {interval_seconds} saniye")
    logger.info(f"📡 Backend Aktarımı: {'AÇIK' if sync_backend else 'KAPALI (Sadece JSON)'}")
    logger.info(f"📈 Fiyat Eşleştirici: {'AÇIK' if include_prices else 'KAPALI'}")
    logger.info(f"🏛️ KAP Scraper: {'AÇIK' if run_kap else 'AYRI TETİKLENİYOR'}")
    logger.info("================================================================================\n")

    first_cycle = True
    while True:
        try:
            run_all_scrapers_once(
                sync_backend=sync_backend,
                run_kap=run_kap,
                include_prices=include_prices,
                include_price_history=first_cycle,
            )
            first_cycle = False
        except Exception as e:
            logger.error(f"❌ Beklenmeyen orkestratör döngü hatası: {e}")

        logger.info(f"⏳ Bir sonraki zamanlanmış akış için {interval_seconds} saniye bekleniyor...")
        time.sleep(interval_seconds)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Finance Expert Merkezi Haber & Fiyat Akış Orkestratörü")
    parser.add_argument("--once", "--bir-kez", action="store_true", help="Tek bir döngü çalıştırıp çık")
    parser.add_argument("--no-backend", action="store_true", help="Backend aktarımını devre dışı bırak, sadece JSON'a yaz")
    parser.add_argument("--with-kap", action="store_true", help="Playwright KAP tarayıcısını da bu döngüye dahil et")
    parser.add_argument("--no-prices", action="store_true", help="Fiyat eşleştirme ve toplamayı atla")
    parser.add_argument("--interval", type=int, default=DEFAULT_INTERVAL_SECONDS, help="Saniye cinsinden döngü aralığı (varsayılan: 60)")
    args = parser.parse_args()

    if args.once:
        run_all_scrapers_once(
            sync_backend=not args.no_backend,
            run_kap=args.with_kap,
            include_prices=not args.no_prices,
            include_price_history=True,
        )
    else:
        start_orchestrated_loop(
            interval_seconds=args.interval,
            sync_backend=not args.no_backend,
            run_kap=args.with_kap,
            include_prices=not args.no_prices
        )
