"""Mynet Finans Haber Takip ve Aktarım Botu.

Mynet Finans borsa ve ekonomi haberlerini tarar, finansal anahtar kelimeleri ve
BIST hisse kodlarını tespit eder, sözleşmeye uygun biçimde backend'e aktarır.
KAP ve Bloomberg HT botlarının akış standartlarıyla tam uyumludur.
"""

import argparse
import json
import logging
import os
import time
import urllib.request
from datetime import datetime
from pathlib import Path
from bs4 import BeautifulSoup

from keywords import Keywords
from news_adapter import adapt_mynet_news, extract_keywords
from backend_client import BackendClient
from data_validator import DataValidator

logger = logging.getLogger("mynet_scraper")
if not logger.handlers:
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("[%(asctime)s] [%(levelname)s] %(message)s"))
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)

SCRIPT_DIR = Path(__file__).resolve().parent
FILE_PATH = SCRIPT_DIR / "mynet_financial_news.json"

# Çekim aralığı (5 dakika = 300 saniye)
FETCH_INTERVAL_SECONDS = 5 * 60

FINANCIAL_KEYWORDS = Keywords.FINANCIAL_KEYWORDS

MYNET_URLS = [
    "https://finans.mynet.com/borsa/",
    "https://finans.mynet.com/",
    "https://finans.mynet.com/haber/kategori/ekonomi/",
]

HEADERS = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    "Accept-Language": "tr-TR,tr;q=0.9,en-US;q=0.8",
}


def load_existing_news() -> tuple[list, set]:
    """Mevcut JSON dosyasındaki haberleri ve URL setini yükler."""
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
    """Mynet haberlerini çeker, filtreler, normalize eder ve backend'e iletir."""
    now_str = datetime.now().strftime("%H:%M:%S")
    logger.info(f"🔄 [{now_str}] Mynet Finans haber akışı kontrol ediliyor...")

    existing_news, seen_links = load_existing_news()

    new_raw_items = []
    new_adapted_items = []

    for target_url in MYNET_URLS:
        try:
            req = urllib.request.Request(target_url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=12) as response:
                html_data = response.read()
                soup = BeautifulSoup(html_data, "html.parser")
        except Exception as e:
            logger.error(f"❌ Mynet sayfası çekilemedi ({target_url}): {e}")
            continue

        for a_tag in soup.find_all("a", href=True):
            href = a_tag["href"]
            if not href.startswith("http"):
                if href.startswith("/"):
                    href = "https://finans.mynet.com" + href
                else:
                    continue

            if "/haber/" not in href:
                continue

            # Yinelenen URL kontrolü
            if href in seen_links:
                continue

            title = (a_tag.get("title") or a_tag.get_text(strip=True)).strip()
            if not title or len(title) < 15:
                continue

            # Özet veya üst kapsayıcı metni
            summary = ""
            parent = a_tag.find_parent(["div", "article", "li"])
            if parent:
                p_tag = parent.find("p")
                if p_tag:
                    summary = p_tag.get_text(strip=True)

            matched_keywords = extract_keywords(f"{title} {summary}")

            # En az bir finansal anahtar kelime eşleşmeli veya borsa sayfasından gelmiş olmalı
            is_borsa_source = "borsa" in target_url
            if matched_keywords or is_borsa_source:
                raw_item = {
                    "source": "Mynet Finans",
                    "title": title,
                    "summary": summary,
                    "link": href,
                    "published": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                    "fetched_at": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                    "matched_keywords": matched_keywords,
                }

                try:
                    adapted = adapt_mynet_news(raw_item)
                    is_valid, err = DataValidator.validate_news_item(adapted, quarantine_on_failure=True)
                    if is_valid:
                        existing_news.insert(0, raw_item)
                        seen_links.add(href)
                        new_raw_items.append(raw_item)
                        new_adapted_items.append(adapted)
                    else:
                        logger.warning(f"⚠️ Mynet haberi doğrulama hatası nedeniyle atlandı: {err}")
                except Exception as e:
                    logger.warning(f"⚠️ Mynet haberi normalize edilirken hata: {e}")

    # Yerel JSON dosyasını güncelle
    if new_raw_items:
        with open(FILE_PATH, "w", encoding="utf-8") as f:
            json.dump(existing_news, f, ensure_ascii=False, indent=4)
        logger.info(f"🎉 {len(new_raw_items)} adet YENİ Mynet haberi kaydedildi!")

        # Backend'e otomatik aktarım
        if sync_backend and new_adapted_items:
            client = BackendClient()
            active_symbols = client.get_active_stocks()
            logger.info(f"📡 {len(new_adapted_items)} adet Mynet haberi backend'e aktarılıyor ({client.base_url})...")
            stats = client.send_news_batch(new_adapted_items, active_symbols=active_symbols)
            logger.info(f"   Sonuç: {stats['created']} yeni, {stats['duplicate']} tekrar, {stats['failed']} hata.")
    else:
        logger.info("💤 Yeni Mynet finans haberi bulunamadı.")

    return new_adapted_items


def start_loop(sync_backend: bool = True, interval_seconds: int = FETCH_INTERVAL_SECONDS):
    """Zamanlanmış periyodik akış döngüsü."""
    logger.info("🚀 Mynet Finans Canlı Haber Takip ve Aktarım Botu Başlatıldı.")
    logger.info(f"⏱️ Kontrol Aralığı: {interval_seconds // 60} dakika\n")

    while True:
        try:
            fetch_and_append_news(sync_backend=sync_backend)
        except Exception as e:
            logger.error(f"❌ Beklenmeyen hata: {e}")

        logger.info(f"⏳ Bir sonraki kontrol için {interval_seconds // 60} dakika bekleniyor...")
        time.sleep(interval_seconds)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Mynet Finans Haber Botu ve Backend Aktarıcısı")
    parser.add_argument("--bir-kez", "--once", action="store_true", help="Tek bir çekim ve aktarım yapıp sonlandır")
    parser.add_argument("--no-backend", action="store_true", help="Backend aktarımını atla, sadece JSON'a yaz")
    args = parser.parse_args()

    if args.bir_kez:
        fetch_and_append_news(sync_backend=not args.no_backend)
    else:
        start_loop(sync_backend=not args.no_backend)
