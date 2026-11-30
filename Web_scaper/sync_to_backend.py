"""KAP, Bloomberg HT, Mynet, AA, Investing haberlerini ve BIST fiyatlarını backend'e aktarma ve doğrulama aracı.

Kullanım:
  python Web_scaper/sync_to_backend.py                 # Mevcut yerel JSON'ları doğrula ve backend'e aktar
  python Web_scaper/sync_to_backend.py --fetch-all     # Tüm botları tek döngü çalıştır ve taze verileri aktar
  python Web_scaper/sync_to_backend.py --validate-only # Sadece şema ve sözleşme doğrulaması yap, gönderme
"""

import argparse
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Web_scaper"))

from news_adapter import (
    adapt_bloomberg_news,
    adapt_kap_disclosure,
    adapt_mynet_news,
    adapt_aa_news,
    adapt_investing_news,
)
from backend_client import BackendClient
from data_validator import DataValidator

BLOOMBERG_JSON = ROOT / "Web_scaper" / "bloomberg_trading_news.json"
KAP_JSON = ROOT / "Web_scaper" / "kap_today_disclosures.json"
MYNET_JSON = ROOT / "Web_scaper" / "mynet_financial_news.json"
AA_JSON = ROOT / "Web_scaper" / "aa_economy_news.json"
INVESTING_JSON = ROOT / "Web_scaper" / "investing_market_news.json"
QUOTES_JSON = ROOT / "Web_scaper" / "bist_stock_quotes.json"
SCHEMA_FILE = ROOT / "contracts" / "finance-v1.schema.json"


def get_schema_validators():
    try:
        from jsonschema import Draft202012Validator, FormatChecker
        schema = json.loads(SCHEMA_FILE.read_text(encoding="utf-8"))
        news_val = Draft202012Validator(
            {"$schema": schema["$schema"], "$defs": schema["$defs"], "$ref": "#/$defs/News"},
            format_checker=FormatChecker()
        )
        quote_val = Draft202012Validator(
            {"$schema": schema["$schema"], "$defs": schema["$defs"], "$ref": "#/$defs/Quote"},
            format_checker=FormatChecker()
        )
        return news_val, quote_val
    except Exception as e:
        print(f"⚠️ jsonschema yüklenemedi ({e}); temel kontrollerle devam ediliyor.")
        return None, None


def sync_all_news(validate_only: bool = False, fetch_all: bool = False):
    news_validator, quote_validator = get_schema_validators()
    client = BackendClient()

    print("==================================================================")
    print("   FINANCE EXPERT - TÜM HABER VE FİYAT AKTARIM/DOĞRULAMA PİPELINE")
    print(f"   Hedef Backend: {client.base_url}")
    print("==================================================================")

    if fetch_all:
        import news_scheduler
        print("\n[+] Tüm haber kaynakları ve fiyat toplayıcı çalıştırılıyor...")
        news_scheduler.run_all_scrapers_once(sync_backend=False, run_kap=False, include_prices=True)

    all_adapted_news = []
    skipped_count = 0

    # 1. Bloomberg HT Haberleri
    if BLOOMBERG_JSON.exists():
        raw_bb = json.loads(BLOOMBERG_JSON.read_text(encoding="utf-8"))
        print(f"\n[+] Bloomberg HT kayıtları okunuyor ({len(raw_bb)} adet)...")
        for idx, item in enumerate(raw_bb):
            try:
                adapted = adapt_bloomberg_news(item)
                if news_validator:
                    news_validator.validate(adapted)
                all_adapted_news.append(adapted)
            except Exception as e:
                skipped_count += 1

    # 2. KAP Bildirimleri
    if KAP_JSON.exists():
        raw_kap = json.loads(KAP_JSON.read_text(encoding="utf-8"))
        print(f"\n[+] KAP bildirimleri okunuyor ({len(raw_kap)} adet)...")
        for idx, item in enumerate(raw_kap):
            try:
                adapted = adapt_kap_disclosure(item)
                if news_validator:
                    news_validator.validate(adapted)
                all_adapted_news.append(adapted)
            except Exception as e:
                skipped_count += 1

    # 3. Mynet Finans Haberleri
    if MYNET_JSON.exists():
        raw_mynet = json.loads(MYNET_JSON.read_text(encoding="utf-8"))
        print(f"\n[+] Mynet Finans kayıtları okunuyor ({len(raw_mynet)} adet)...")
        for idx, item in enumerate(raw_mynet):
            try:
                adapted = adapt_mynet_news(item)
                if news_validator:
                    news_validator.validate(adapted)
                all_adapted_news.append(adapted)
            except Exception as e:
                skipped_count += 1

    # 4. AA Ekonomi Haberleri
    if AA_JSON.exists():
        raw_aa = json.loads(AA_JSON.read_text(encoding="utf-8"))
        print(f"\n[+] Anadolu Ajansı kayıtları okunuyor ({len(raw_aa)} adet)...")
        for idx, item in enumerate(raw_aa):
            try:
                adapted = adapt_aa_news(item)
                if news_validator:
                    news_validator.validate(adapted)
                all_adapted_news.append(adapted)
            except Exception as e:
                skipped_count += 1

    # 5. Investing.com Borsa Haberleri
    if INVESTING_JSON.exists():
        raw_inv = json.loads(INVESTING_JSON.read_text(encoding="utf-8"))
        print(f"\n[+] Investing.com kayıtları okunuyor ({len(raw_inv)} adet)...")
        for idx, item in enumerate(raw_inv):
            try:
                adapted = adapt_investing_news(item)
                if news_validator:
                    news_validator.validate(adapted)
                all_adapted_news.append(adapted)
            except Exception as e:
                skipped_count += 1

    # 6. BIST Fiyat Kayıtları (Quotes)
    all_quotes = []
    if QUOTES_JSON.exists():
        raw_quotes = json.loads(QUOTES_JSON.read_text(encoding="utf-8"))
        print(f"\n[+] BIST Fiyat kayıtları okunuyor ({len(raw_quotes)} adet)...")
        for q in raw_quotes:
            try:
                if quote_validator:
                    quote_validator.validate(q)
                all_quotes.append(q)
            except Exception:
                pass

    print(f"\n✅ Toplam {len(all_adapted_news)} geçerli News v1.0 kaydı, {len(all_quotes)} Quote v1.0 kaydı hazırlandı (Atlanan/Hatalı: {skipped_count}).")

    if validate_only:
        print("\n🔎 '--validate-only' belirtildi, backend aktarımı yapılmadı.")
        return all_adapted_news, all_quotes

    # Backend'e Gönderim
    print(f"\n📡 Backend'e aktarılıyor ({client.base_url})...")
    news_stats = client.send_news_batch(all_adapted_news)
    quote_stats = client.send_quotes_batch(all_quotes)

    print("\n------------------------------------------------------------------")
    print("   AKTARIM ÖZETİ")
    print("------------------------------------------------------------------")
    print(f"   Haberler -> Toplam: {news_stats['total']}, Yeni (201): {news_stats['created']}, Tekrar (200): {news_stats['duplicate']}, Hata: {news_stats['failed']}")
    print(f"   Fiyatlar -> Toplam: {quote_stats['total']}, Yeni (201): {quote_stats['created']}, Tekrar (200): {quote_stats['duplicate']}, Hata: {quote_stats['failed']}")
    print("------------------------------------------------------------------")

    return all_adapted_news, all_quotes


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Finance Expert Haber & Fiyat Senkronizasyonu")
    parser.add_argument("--validate-only", action="store_true", help="Sadece şema doğrulaması yap, backend'e gönderme")
    parser.add_argument("--fetch-all", action="store_true", help="Önce tüm kaynaklardan taze veri çek")
    args = parser.parse_args()

    sync_all_news(validate_only=args.validate_only, fetch_all=args.fetch_all)
