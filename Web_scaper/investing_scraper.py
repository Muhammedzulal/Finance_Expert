"""Investing.com Borsa ve Piyasa Haberleri Botu.

Investing.com Borsa ve Hisse Senedi RSS akışlarını tarar, finansal anahtar kelimeleri
ve BIST hisse kodlarını tespit eder, News v1.0 sözleşmesine göre doğrular ve aktarır.
KAP ve Bloomberg HT botlarının akış standartlarıyla tam uyumludur.
"""

import argparse
import json
import logging
import os
import time
from datetime import datetime
from pathlib import Path
import feedparser
import requests

from keywords import Keywords
from news_adapter import adapt_investing_news, extract_keywords
from backend_client import BackendClient
from data_validator import DataValidator

logger = logging.getLogger("investing_scraper")
if not logger.handlers:
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("[%(asctime)s] [%(levelname)s] %(message)s"))
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)

SCRIPT_DIR = Path(__file__).resolve().parent
FILE_PATH = SCRIPT_DIR / "investing_market_news.json"

# Çekim aralığı (5 dakika = 300 saniye)
FETCH_INTERVAL_SECONDS = 5 * 60

FINANCIAL_KEYWORDS = Keywords.FINANCIAL_KEYWORDS

INVESTING_RSS_URLS = [
    "https://tr.investing.com/rss/news_285.rss",  # Hisse Senetleri
    "https://tr.investing.com/rss/news_25.rss",   # Borsa Haberleri
    "https://tr.investing.com/rss/news_1.rss",    # Ekonomi Haberleri
]

HEADERS = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36",
    "Accept": "application/rss+xml, application/xml, text/xml, */*",
}


def load_existing_news() -> tuple[list, set]:
    """Mevcut JSON dosyasındaki haberleri ve linkleri yükler."""
    if FILE_PATH.exists():
        try:
            with open(FILE_PATH, "r", encoding="utf-8") as f:
                news_list = json.load(f)
                seen_links = {item.get("link") or item.get("url") for item in news_list if "link" in item or "url" in item}
                return news_list, seen_links
        except Exception as e:
            logger.warning(f"⚠️ Var olan JSON okunurken hata oluştu: {e}")
    return [], set()


def fetch_and_append_news(sync_backend: bool = True) -> list[dict]:
    """Investing RSS akışlarını çeker, doğrular ve backend'e aktarır."""
    now_str = datetime.now().strftime("%H:%M:%S")
    logger.info(f"🔄 [{now_str}] Investing.com haber akışı kontrol ediliyor...")

    existing_news, seen_links = load_existing_news()

    new_raw_items = []
    new_adapted_items = []

    for rss_url in INVESTING_RSS_URLS:
        try:
            resp = requests.get(rss_url, headers=HEADERS, timeout=15)
            if resp.status_code != 200:
                logger.error(f"❌ Investing RSS HTTP {resp.status_code} hatası ({rss_url})")
                continue
            feed = feedparser.parse(resp.content)
            if feed.bozo and not feed.entries:
                logger.error(f"❌ Investing RSS içeriği ayrıştırılamadı: {rss_url}")
                continue
        except Exception as e:
            logger.error(f"❌ Investing RSS çekilirken hata: {e}")
            continue

        for entry in feed.entries:
            link = entry.get("link", "").strip()
            if not link or link in seen_links:
                continue

            title = entry.get("title", "").strip()
            summary = entry.get("summary", "").strip()
            published = entry.get("published", "") or entry.get("pubDate", "")

            matched_keywords = extract_keywords(f"{title} {summary}")

            # Borsa veya ekonomi kategorisi olduğu için finansal haber kabul edilir
            if matched_keywords or len(title) > 20:
                raw_item = {
                    "source": "Investing.com",
                    "title": title,
                    "summary": summary,
                    "link": link,
                    "published": published,
                    "fetched_at": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                    "matched_keywords": matched_keywords,
                }

                try:
                    adapted = adapt_investing_news(raw_item)
                    is_valid, err = DataValidator.validate_news_item(adapted, quarantine_on_failure=True)
                    if is_valid:
                        existing_news.insert(0, raw_item)
                        seen_links.add(link)
                        new_raw_items.append(raw_item)
                        new_adapted_items.append(adapted)
                    else:
                        logger.warning(f"⚠️ Investing haberi doğrulama hatası nedeniyle atlandı: {err}")
                except Exception as e:
                    logger.warning(f"⚠️ Investing haberi normalize edilirken hata: {e}")

    # Yerel JSON dosyasını güncelle
    if new_raw_items:
        with open(FILE_PATH, "w", encoding="utf-8") as f:
            json.dump(existing_news, f, ensure_ascii=False, indent=4)
        logger.info(f"🎉 {len(new_raw_items)} adet YENİ Investing haberi kaydedildi!")

        # Backend'e otomatik aktarım
        if sync_backend and new_adapted_items:
            client = BackendClient()
            active_symbols = client.get_active_stocks()
            logger.info(f"📡 {len(new_adapted_items)} adet Investing haberi backend'e aktarılıyor ({client.base_url})...")
            stats = client.send_news_batch(new_adapted_items, active_symbols=active_symbols)
            logger.info(f"   Sonuç: {stats['created']} yeni, {stats['duplicate']} tekrar, {stats['failed']} hata.")
    else:
        logger.info("💤 Yeni Investing haberi bulunamadı.")

    return new_adapted_items


def start_loop(sync_backend: bool = True, interval_seconds: int = FETCH_INTERVAL_SECONDS):
    """Zamanlanmış periyodik akış döngüsü."""
    logger.info("🚀 Investing.com Canlı Haber Takip ve Aktarım Botu Başlatıldı.")
    logger.info(f"⏱️ Kontrol Aralığı: {interval_seconds // 60} dakika\n")

    while True:
        try:
            fetch_and_append_news(sync_backend=sync_backend)
        except Exception as e:
            logger.error(f"❌ Beklenmeyen hata: {e}")

        logger.info(f"⏳ Bir sonraki kontrol için {interval_seconds // 60} dakika bekleniyor...")
        time.sleep(interval_seconds)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Investing.com Haber Botu ve Backend Aktarıcısı")
    parser.add_argument("--bir-kez", "--once", action="store_true", help="Tek bir çekim ve aktarım yapıp sonlandır")
    parser.add_argument("--no-backend", action="store_true", help="Backend aktarımını atla, sadece JSON'a yaz")
    args = parser.parse_args()

    if args.bir_kez:
        fetch_and_append_news(sync_backend=not args.no_backend)
    else:
        start_loop(sync_backend=not args.no_backend)
