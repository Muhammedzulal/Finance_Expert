"""BIST hisse fiyat geçmişini yfinance üzerinden çekip backend Quote API'sine aktaran modül.

Uç:
  POST /api/v1/internal/quotes

Kullanım:
  python graphics_analyzer/sync_quotes.py
  python graphics_analyzer/sync_quotes.py --sembol THYAO GARAN ASELS --gun 30
  python graphics_analyzer/sync_quotes.py --validate-only
"""

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "graphics_analyzer"))
sys.path.insert(0, str(ROOT / "Web_scaper"))

from data_loader import DataLoader
from quote_adapter import clean_symbol, quotes_from_dataframe
from backend_client import BackendClient

VARSAYILAN_HISSELER = [
    "THYAO.IS",
    "GARAN.IS",
    "ASELS.IS",
    "SISE.IS",
    "KCHOL.IS",
    "TUPRS.IS",
    "AKBNK.IS",
    "BIMAS.IS",
]

BIST_SYMBOL_RE = re.compile(r"^[A-Z][A-Z0-9]{1,9}$")


def sync_stock_quotes(
    symbols: list[str] | None = None,
    validate_only: bool = False,
    days: int = 30,
    period: str = "3mo",
):
    symbols = symbols or VARSAYILAN_HISSELER
    client = BackendClient()

    print("==================================================================")
    print("   FINANCE EXPERT - FİYAT GEÇMİŞİ (QUOTE) AKTARIM PİPELINE")
    print(f"   Hedef Backend: {client.base_url}")
    print(f"   İşlenecek Semboller: {', '.join(symbols)} (son {days} işlem günü)")
    print("==================================================================")

    quotes = []
    for sym in symbols:
        # Döviz/emtia/kripto sembollerini (USDTRY=X, BTC-USD, GC=F) atla; Quote yalnız BIST TRY içindir
        if any(ch in sym for ch in ("=", "-")):
            continue
        norm = clean_symbol(sym)
        if not BIST_SYMBOL_RE.match(norm):
            print(f"    [!] Geçersiz BIST sembolü atlandı: {sym}")
            continue

        raw_sym = f"{norm}.IS"
        print(f"\n[+] {raw_sym} için fiyat geçmişi indiriliyor (son {days} işlem günü)...")
        try:
            loader = DataLoader(symbol=raw_sym, period=period)
            df = loader.get_price_history(period=period)
            sym_quotes = quotes_from_dataframe(
                symbol=raw_sym,
                df=df,
                provider="yfinance",
                is_delayed=False,
                limit=days,
            )
            quotes.extend(sym_quotes)
            if sym_quotes:
                print(
                    f"    -> {len(sym_quotes)} kayıt hazırlandı: "
                    f"{sym_quotes[0]['as_of'][:10]} .. {sym_quotes[-1]['as_of'][:10]} "
                    f"(son: {sym_quotes[-1]['price']} TRY)"
                )
        except Exception as e:
            print(f"    [!] {raw_sym} fiyat geçmişi alınamadı: {e}")

    print(f"\n✅ Toplam {len(quotes)} geçerli Quote v1.0 kaydı üretildi.")

    if validate_only:
        print("\n🔎 '--validate-only' aktif; backend'e gönderim yapılmadı.")
        return quotes

    active_symbols = client.get_active_stocks()
    print(f"\n📡 Backend'e aktarılıyor ({client.base_url}/api/v1/internal/quotes)...")
    stats = client.send_quotes_batch(quotes, active_symbols=active_symbols)

    print("\n------------------------------------------------------------------")
    print("   FİYAT AKTARIM ÖZETİ")
    print("------------------------------------------------------------------")
    print(f"   İşlenen Fiyat Sayısı : {stats['total']}")
    print(f"   Yeni Eklenen (201)   : {stats['created']}")
    print(f"   Mevcut/Tekrar (200)  : {stats['duplicate']}")
    print(f"   Atlanan (Kayıtsız)   : {stats.get('skipped_unknown', 0)}")
    print(f"   Başarısız/Hata       : {stats['failed']}")
    for d in stats.get("details", []):
        if d.get("status") == "failed":
            print(f"   ❌ Hata [{d.get('symbol')}] HTTP {d.get('code')}: {d.get('error')}")
    print("------------------------------------------------------------------")

    return quotes


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Hisse fiyat geçmişini backend'e aktarma")
    parser.add_argument("--sembol", nargs="+", help="İşlenecek semboller (ör. THYAO.IS GARAN.IS)")
    parser.add_argument("--gun", type=int, default=30, help="Her hisse için aktarılacak işlem günü sayısı (varsayılan: 30)")
    parser.add_argument("--period", type=str, default="3mo", help="yfinance geçmiş periyodu (varsayılan: 3mo)")
    parser.add_argument("--validate-only", action="store_true", help="Yalnızca doğrula, aktarma")
    args = parser.parse_args()

    sync_stock_quotes(
        symbols=args.sembol,
        validate_only=args.validate_only,
        days=args.gun,
        period=args.period,
    )
