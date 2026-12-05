"""KAP, Bloomberg HT, Mynet, AA, Investing haberlerini ve BIST fiyatlarını backend'e aktarma ve doğrulama aracı.

Kullanım:
  python Web_scaper/sync_to_backend.py                 # Mevcut yerel JSON'ları doğrula ve backend'e aktar
  python Web_scaper/sync_to_backend.py --fetch-all     # Tüm botları tek döngü çalıştır ve taze verileri aktar
  python Web_scaper/sync_to_backend.py --validate-only # Sadece şema ve sözleşme doğrulaması yap, gönderme
"""

import argparse
import json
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
            format_checker=FormatChecker(),
        )
        quote_val = Draft202012Validator(
            {"$schema": schema["$schema"], "$defs": schema["$defs"], "$ref": "#/$defs/Quote"},
            format_checker=FormatChecker(),
        )
        return news_val, quote_val
    except Exception as e:
        print(f"⚠️ jsonschema yüklenemedi ({e}); temel kontrollerle devam ediliyor.")
        return None, None


def _print_failure_details(label: str, stats: dict) -> None:
    """Başarısız gönderimlerin ve atılan sembollerin ayrıntılı nedenlerini ekrana yazar."""
    dropped_items = [d for d in stats.get("details", []) if d.get("dropped_symbols")]
    if dropped_items:
        print(f"\n   ℹ️ {label} - Bilinmeyen sembolleri atılarak gönderilenler ({len(dropped_items)} kayıt):")
        for d in dropped_items:
            rec_id = d.get("news_id") or d.get("symbol")
            syms = ", ".join(d["dropped_symbols"])
            print(f"      - [{rec_id}] ({d['status']}/{d['code']}): atılan semboller = {syms}")

    skipped_items = [d for d in stats.get("details", []) if d.get("status") == "skipped_unknown"]
    if skipped_items:
        unique_syms = sorted({d.get("symbol", "") for d in skipped_items if d.get("symbol")})
        print(
            f"\n   ℹ️ {label} - Backend'de kayıtlı olmadığı için atlanan {len(skipped_items)} kayıt "
            f"(semboller: {', '.join(unique_syms)})"
        )

    failed_items = [d for d in stats.get("details", []) if d.get("status") == "failed"]
    if failed_items:
        print(f"\n   ❌ {label} - Başarısız kayıtların hata nedenleri ({len(failed_items)} adet):")
        for d in failed_items:
            rec_id = d.get("news_id") or d.get("symbol")
            print(f"      - [{rec_id}] HTTP {d.get('code')}: {d.get('error')}")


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

    sources = [
        ("Bloomberg HT", BLOOMBERG_JSON, adapt_bloomberg_news),
        ("KAP", KAP_JSON, adapt_kap_disclosure),
        ("Mynet Finans", MYNET_JSON, adapt_mynet_news),
        ("Anadolu Ajansı", AA_JSON, adapt_aa_news),
        ("Investing.com", INVESTING_JSON, adapt_investing_news),
    ]

    for label, json_path, adapter_fn in sources:
        if json_path.exists():
            raw_items = json.loads(json_path.read_text(encoding="utf-8"))
            print(f"\n[+] {label} kayıtları okunuyor ({len(raw_items)} adet)...")
            for idx, item in enumerate(raw_items):
                try:
                    adapted = adapter_fn(item)
                    if news_validator:
                        news_validator.validate(adapted)
                    all_adapted_news.append(adapted)
                except Exception as e:
                    skipped_count += 1
                    print(f"   ⚠️ {label} #{idx} atlandı: {e}")

    # 6. BIST Fiyat Kayıtları (Quotes)
    all_quotes = []
    if QUOTES_JSON.exists():
        raw_quotes = json.loads(QUOTES_JSON.read_text(encoding="utf-8"))
        print(f"\n[+] BIST Fiyat kayıtları okunuyor ({len(raw_quotes)} adet)...")
        for idx, q in enumerate(raw_quotes):
            try:
                if quote_validator:
                    quote_validator.validate(q)
                all_quotes.append(q)
            except Exception as e:
                print(f"   ⚠️ Quote #{idx} ({q.get('symbol')}) atlandı: {e}")

    print(
        f"\n✅ Toplam {len(all_adapted_news)} geçerli News v1.0 kaydı, "
        f"{len(all_quotes)} Quote v1.0 kaydı hazırlandı (Atlanan/Hatalı: {skipped_count})."
    )

    if validate_only:
        print("\n🔎 '--validate-only' belirtildi, backend aktarımı yapılmadı.")
        return all_adapted_news, all_quotes

    # Backend'deki aktif hisse listesini çek (bilinmeyen semboller gönderimden önce ayıklanır)
    active_symbols = client.get_active_stocks()
    if active_symbols is not None:
        print(f"\n📋 Backend'de {len(active_symbols)} aktif hisse sembolü bulundu.")
    else:
        print("\n⚠️ Backend aktif hisse listesi alınamadı; 422 durumunda bilinmeyen semboller otomatik ayıklanacak.")

    # Backend'e Gönderim
    print(f"\n📡 Backend'e aktarılıyor ({client.base_url})...")
    news_stats = client.send_news_batch(
        all_adapted_news,
        active_symbols=active_symbols,
        drop_unknown_symbols=True,
    )
    quote_stats = client.send_quotes_batch(all_quotes, active_symbols=active_symbols)

    print("\n------------------------------------------------------------------")
    print("   AKTARIM ÖZETİ")
    print("------------------------------------------------------------------")
    print(
        f"   Haberler -> Toplam: {news_stats['total']}, Yeni (201): {news_stats['created']}, "
        f"Tekrar (200): {news_stats['duplicate']}, Hata: {news_stats['failed']}, "
        f"Atılan Bilinmeyen Sembol: {news_stats.get('dropped_symbols_count', 0)}"
    )
    print(
        f"   Fiyatlar -> Toplam: {quote_stats['total']}, Yeni (201): {quote_stats['created']}, "
        f"Tekrar (200): {quote_stats['duplicate']}, Atlanan (Kayıtsız): {quote_stats.get('skipped_unknown', 0)}, "
        f"Hata: {quote_stats['failed']}"
    )
    _print_failure_details("Haberler", news_stats)
    _print_failure_details("Fiyatlar", quote_stats)
    print("------------------------------------------------------------------")

    return all_adapted_news, all_quotes


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Finance Expert Haber & Fiyat Senkronizasyonu")
    parser.add_argument("--validate-only", action="store_true", help="Sadece şema doğrulaması yap, backend'e gönderme")
    parser.add_argument("--fetch-all", action="store_true", help="Önce tüm kaynaklardan taze veri çek")
    parser.add_argument("--loop", "--surekli", action="store_true", help="İlk aktarımdan sonra her 60 sn'de bir sürekli çekmeye devam et")
    parser.add_argument("--interval", type=int, default=60, help="Sürekli mod döngü süresi saniye (varsayılan: 60)")
    args = parser.parse_args()

    sync_all_news(validate_only=args.validate_only, fetch_all=args.fetch_all)
    if args.loop and not args.validate_only:
        import news_scheduler
        news_scheduler.start_orchestrated_loop(interval_seconds=args.interval, sync_backend=True)
