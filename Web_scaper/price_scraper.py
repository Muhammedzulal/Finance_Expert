"""Hisse Kodu ve Fiyat Eşleştirme Motoru (BIST Price Scraper & Matcher).

Bu modül:
  1. BIST hisse sembolleri için Mynet Finans ve yfinance üzerinden güncel piyasa fiyatlarını çeker.
  2. Fiyatları Finance Expert Quote v1.0 sözleşmesine göre normalize eder.
  3. Haberlerde tespit edilen hisse kodlarıyla fiyatları anlık olarak eşleştirir.
  4. Fiyatları yerel 'bist_stock_quotes.json' dosyasına kaydeder ve backend /api/v1/internal/quotes
     uç noktasına otomatik aktarır.
  5. Zamanlanmış periyodik akış ve tekil çalıştırma modlarını destekler.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import logging
import os
import re
import threading
import time
import urllib.request
from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path
from typing import Any

from backend_client import BackendClient
from data_validator import DataValidator

logger = logging.getLogger("price_scraper")
if not logger.handlers:
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("[%(asctime)s] [%(levelname)s] %(message)s"))
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)

SCRIPT_DIR = Path(__file__).resolve().parent
QUOTES_FILE = SCRIPT_DIR / "bist_stock_quotes.json"

# Çekim aralığı (1 dakika = 60 saniye)
FETCH_INTERVAL_SECONDS = 60

# Varsayılan BIST Gösterge ve Likit Hisse Listesi (65 hisse — 02_seed_stocks.sql ile uyumlu)
DEFAULT_TRACKED_SYMBOLS = [
    "THYAO", "PGSUS", "TAVHL",
    "GARAN", "AKBNK", "ISCTR", "YKBNK", "SKBNK", "HALKB", "VAKBN",
    "ASELS", "TCELL", "TTKOM", "KONTR", "ASTOR",
    "KCHOL", "SAHOL", "TUPRS", "SISE", "EREGL", "KRDMD", "PETKM",
    "FROTO", "TOASO", "CEMAS", "MERCN", "ENJSA", "ALARK", "SASA", "HEKTS", "KLRHO",
    "BIMAS", "MGROS", "SOKM", "ULKER", "VESTL", "MAVI", "OTKAR", "EKGYO",
    "ARCLK", "KOZAL", "KOZAA", "IPEKE", "DOAS", "TTRAK", "GUBRF",
    "OYAKC", "CIMSA", "AKCNS", "MIATK", "GESAN", "SMRTG", "EUPWR",
    "ODAS", "ZOREN", "AKSEN", "ENKAI", "DOHOL", "AEFES", "CCOLA",
    "BRSAN", "KCAER", "YEOTK", "REEDR", "ULUSE",
]

MONEY_REGEX = re.compile(r"^(0|[1-9][0-9]*)\.[0-9]{2,6}$")
HEADERS = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
}


def format_money(price: float | Decimal | int | str) -> str:
    """Fiyatı 2-6 ondalık basamaklı standart para formatına çevirir."""
    if isinstance(price, (int, float)):
        val = f"{price:.2f}"
    elif isinstance(price, Decimal):
        val = f"{price:.2f}"
    elif isinstance(price, str):
        val = price.strip().replace(",", ".")
        # Binlik ayracı olan noktaları temizle (örn: 1.098,50 -> 1098.50)
        if val.count(".") > 1:
            parts = val.split(".")
            val = "".join(parts[:-1]) + "." + parts[-1]
        if "." not in val:
            val += ".00"
        else:
            tam, ondalik = val.split(".", 1)
            if len(ondalik) < 2:
                val = f"{tam}.{ondalik.ljust(2, '0')}"
            elif len(ondalik) > 6:
                val = f"{tam}.{ondalik[:6]}"
    else:
        val = f"{float(price):.2f}"

    if not MONEY_REGEX.match(val):
        raise ValueError(f"Geçersiz para formatı: {val}")
    return val


class StockPriceMatcher:
    """BIST hisse fiyatı çekici ve haber-fiyat eşleştiricisi."""

    def __init__(self):
        self._symbol_slug_cache: dict[str, str] = {}
        self._slug_lock = threading.Lock()
        self._slugs_warmed = False
        self._init_slug_cache()

    def _init_slug_cache(self):
        """Mynet hisse slug haritasını başlangıçta önbelleğe alır veya temel hisseleri hazırlar."""
        # En yaygın hisseler için hızlı önbellek
        common_slugs = {
            "THYAO": "thyao-turk-hava-yollari",
            "GARAN": "garan-garanti-bankasi",
            "ASELS": "asels-aselsan",
            "KCHOL": "kchol-koc-holding",
            "SAHOL": "sahol-sabanci-holding",
            "TUPRS": "tupras-turkiye-petrol-rafinerileri",
            "EREGL": "eregl-eregli-demir-celik",
            "BIMAS": "bimas-bim-magazalar",
            "AKBNK": "akbnk-akbank",
            "ISCTR": "isctr-is-bankasi-c",
            "YKBNK": "ykbnk-yapi-ve-kredi-bank.",
            "SISE": "sise-sise-cam",
            "PGSUS": "pgsus-pegasus",
            "TCELL": "tcell-turkcell",
            "TTKOM": "ttkom-turk-telekom",
            "FROTO": "froto-ford-otosan",
            "TOASO": "toaso-tofas-oto.-fab.",
            "PETKM": "petkm-petkim",
            "ASTOR": "astor-astor-enerji",
            "KONTR": "kontr-kontrolmatik-teknoloji",
            "EKGYO": "ekgyo-emlak-konut-g-y-o",
            "SKBNK": "skbnk-sekerbank",
            "CEMAS": "cemas-cemas-dokum",
            "MERCN": "mercn-mercan-kimya",
            "SASA": "sasa-sasa-polyester",
            "HEKTS": "hekts-hektas",
        }
        self._symbol_slug_cache.update(common_slugs)

    def warm_mynet_slugs(self) -> None:
        """Mynet hisseler dizinini tek istekte okuyup tüm sembol slug'larını önbelleğe alır."""
        with self._slug_lock:
            if self._slugs_warmed:
                return
            self._slugs_warmed = True

        try:
            from bs4 import BeautifulSoup
            url = "https://finans.mynet.com/borsa/hisseler/"
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=10) as r:
                soup = BeautifulSoup(r.read(), "html.parser")
                discovered: dict[str, str] = {}
                for a in soup.find_all("a", href=True):
                    href = a["href"]
                    if "/borsa/hisseler/" in href:
                        slug = href.split("/borsa/hisseler/")[-1].strip("/")
                        if slug:
                            s = slug.split("-")[0].upper()
                            discovered[s] = slug
                if discovered:
                    with self._slug_lock:
                        self._symbol_slug_cache.update(discovered)
        except Exception as e:
            logger.warning(f"⚠️ Mynet slug dizini alınamadı: {e}")

    def _discover_mynet_slug(self, symbol: str) -> str | None:
        """Mynet hisseler sayfasından sembole ait slug'ı bulur."""
        clean_sym = symbol.upper().strip()
        with self._slug_lock:
            cached = self._symbol_slug_cache.get(clean_sym)
        if cached:
            return cached

        self.warm_mynet_slugs()
        with self._slug_lock:
            return self._symbol_slug_cache.get(clean_sym)

    def fetch_price_from_mynet(self, symbol: str) -> tuple[str | None, str | None]:
        """Mynet Finans sayfasından anlık hisse fiyatını çeker.

        Döndürür: (fiyat_str, as_of_iso)
        """
        slug = self._discover_mynet_slug(symbol)
        if not slug:
            return None, None

        url = f"https://finans.mynet.com/borsa/hisseler/{slug}/"
        try:
            from bs4 import BeautifulSoup
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=8) as resp:
                soup = BeautifulSoup(resp.read(), "html.parser")
                el = soup.find(class_=lambda c: c and "unit-price" in c)
                if el:
                    txt = el.get_text(strip=True)
                    m = re.search(r"([0-9]+(?:\.[0-9]+)*(?:,[0-9]{2}))", txt)
                    if m:
                        raw_price = m.group(1).replace(".", "").replace(",", ".")
                        formatted = format_money(raw_price)
                        now_utc = datetime.now(timezone.utc).isoformat()
                        return formatted, now_utc
        except Exception as e:
            logger.warning(f"⚠️ Mynet fiyat çekim hatası [{symbol}]: {e}")

        return None, None

    def fetch_price_from_yfinance(self, symbol: str) -> tuple[str | None, str | None]:
        """yfinance kütüphanesinden son fiyatı çeker (Fallback)."""
        clean_sym = symbol.upper().strip()
        yf_symbol = clean_sym if clean_sym.endswith(".IS") else f"{clean_sym}.IS"

        try:
            import yfinance as yf
            ticker = yf.Ticker(yf_symbol)
            hist = ticker.history(period="5d")
            if not hist.empty:
                last_price = hist["Close"].iloc[-1]
                formatted = format_money(last_price)
                idx_ts = hist.index[-1]
                dt = idx_ts.to_pydatetime() if hasattr(idx_ts, "to_pydatetime") else datetime.now(timezone.utc)
                if dt.tzinfo is None:
                    dt = dt.replace(tzinfo=timezone.utc)
                else:
                    dt = dt.astimezone(timezone.utc)
                return formatted, dt.isoformat()
        except Exception as e:
            logger.warning(f"⚠️ yfinance fiyat çekim hatası [{yf_symbol}]: {e}")

        return None, None

    def fetch_prices_bulk_from_mynet(self, symbols: list[str]) -> dict[str, dict[str, Any]]:
        """Mynet hisseler tablo sayfasından tek HTTP isteğiyle tüm eşleşen hisselerin fiyatını çeker."""
        wanted = {s.upper().strip() for s in symbols}
        found: dict[str, dict[str, Any]] = {}
        try:
            from bs4 import BeautifulSoup

            url = "https://finans.mynet.com/borsa/hisseler/"
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=10) as resp:
                soup = BeautifulSoup(resp.read(), "html.parser")

            now_utc = datetime.now(timezone.utc).isoformat()
            discovered_slugs: dict[str, str] = {}

            for tr in soup.find_all("tr"):
                a = tr.find("a", href=True)
                if not a or "/borsa/hisseler/" not in a["href"]:
                    continue
                slug = a["href"].split("/borsa/hisseler/")[-1].strip("/")
                if not slug:
                    continue
                sym = slug.split("-")[0].upper()
                discovered_slugs[sym] = slug
                if sym not in wanted or sym in found:
                    continue

                # Satırdaki hücrelerde ilk geçerli fiyat değerini (örn: 294,50 veya 1.234,50) ara
                tds = tr.find_all("td")
                price_str = None
                for td in tds[1:5]:
                    txt = td.get_text(strip=True)
                    if "%" in txt:
                        continue
                    m = re.fullmatch(r"([0-9]{1,3}(?:\.[0-9]{3})*,[0-9]{2,4}|[0-9]+,[0-9]{2,4})", txt)
                    if m:
                        raw_price = m.group(1).replace(".", "").replace(",", ".")
                        try:
                            val = float(raw_price)
                            if val > 0:
                                price_str = format_money(raw_price)
                                break
                        except Exception:
                            continue
                if not price_str:
                    continue

                quote_item = {
                    "schema_version": "1.0",
                    "symbol": sym,
                    "price": price_str,
                    "currency": "TRY",
                    "as_of": now_utc,
                    "provider": "MYNET",
                    "is_delayed": True,
                }
                is_valid, _ = DataValidator.validate_quote_item(quote_item, quarantine_on_failure=False)
                if is_valid:
                    found[sym] = quote_item

            if discovered_slugs:
                with self._slug_lock:
                    self._symbol_slug_cache.update(discovered_slugs)
                    self._slugs_warmed = True
        except Exception as e:
            logger.warning(f"⚠️ Mynet toplu fiyat tablosu alınamadı: {e}")

        return found

    def fetch_prices_bulk_from_yfinance(self, symbols: list[str]) -> dict[str, dict[str, Any]]:
        """yfinance üzerinden tek toplu istekle (1dk gün içi, kapalıysa 5g) fiyatları çeker."""
        if not symbols:
            return {}
        clean_syms = [s.upper().strip().removesuffix(".IS") for s in symbols]
        yf_tickers = [f"{s}.IS" for s in clean_syms]
        found: dict[str, dict[str, Any]] = {}
        try:
            import yfinance as yf

            def _extract(df_all) -> None:
                if df_all is None or df_all.empty:
                    return
                multi = getattr(df_all.columns, "nlevels", 1) > 1
                for sym, yf_sym in zip(clean_syms, yf_tickers):
                    if sym in found:
                        continue
                    try:
                        if multi:
                            if yf_sym not in df_all.columns.get_level_values(0):
                                continue
                            sub = df_all[yf_sym]
                        else:
                            if len(clean_syms) != 1:
                                continue
                            sub = df_all
                        if "Close" not in sub.columns:
                            continue
                        closes = sub["Close"].dropna()
                        closes = closes[closes > 0]
                        if closes.empty:
                            continue
                        last_val = float(closes.iloc[-1])
                        idx_ts = closes.index[-1]
                        dt = idx_ts.to_pydatetime() if hasattr(idx_ts, "to_pydatetime") else datetime.now(timezone.utc)
                        if dt.tzinfo is None:
                            dt = dt.replace(tzinfo=timezone.utc)
                        else:
                            dt = dt.astimezone(timezone.utc)
                        quote_item = {
                            "schema_version": "1.0",
                            "symbol": sym,
                            "price": format_money(last_val),
                            "currency": "TRY",
                            "as_of": dt.isoformat(),
                            "provider": "YFINANCE",
                            "is_delayed": True,
                        }
                        is_valid, _ = DataValidator.validate_quote_item(quote_item, quarantine_on_failure=False)
                        if is_valid:
                            found[sym] = quote_item
                    except Exception:
                        continue

            # Önce 1 dakikalık gün içi veri dene (borsa açıkken en taze veri)
            df_1m = yf.download(
                tickers=yf_tickers,
                period="1d",
                interval="1m",
                group_by="ticker",
                progress=False,
                threads=True,
                auto_adjust=False,
            )
            _extract(df_1m)

            # Borsa kapalıysa veya eksik kalan semboller varsa 5 günlük kapanışla tamamla
            missing = [s for s in clean_syms if s not in found]
            if missing:
                df_5d = yf.download(
                    tickers=[f"{s}.IS" for s in missing],
                    period="5d",
                    interval="15m",
                    group_by="ticker",
                    progress=False,
                    threads=True,
                    auto_adjust=False,
                )
                _extract(df_5d)
        except Exception as e:
            logger.warning(f"⚠️ yfinance toplu fiyat çekim hatası: {e}")

        return found

    def fetch_price_history_from_yfinance(
        self,
        symbol: str,
        period: str = "3mo",
        limit: int = 30,
    ) -> list[dict[str, Any]]:
        """Grafik çizimi için yfinance üzerinden çok günlük kapanış fiyat geçmişini (Quote v1.0) çeker."""
        norm_symbol = symbol.upper().strip()
        if norm_symbol.endswith(".IS"):
            norm_symbol = norm_symbol[:-3]
        yf_symbol = f"{norm_symbol}.IS"

        quotes: list[dict[str, Any]] = []
        try:
            import yfinance as yf
            ticker = yf.Ticker(yf_symbol)
            hist = ticker.history(period=period)
            if hist.empty or "Close" not in hist.columns:
                return []

            hist = hist[hist["Close"].notna() & (hist["Close"] > 0)].tail(limit)
            seen_as_of: set[str] = set()
            for idx_ts, row in hist.iterrows():
                try:
                    formatted = format_money(float(row["Close"]))
                    dt = idx_ts.to_pydatetime() if hasattr(idx_ts, "to_pydatetime") else datetime.now(timezone.utc)
                    if dt.tzinfo is None:
                        dt = dt.replace(tzinfo=timezone.utc)
                    else:
                        dt = dt.astimezone(timezone.utc)
                    as_of_iso = dt.isoformat()
                    if as_of_iso in seen_as_of:
                        continue
                    seen_as_of.add(as_of_iso)
                    quote_item = {
                        "schema_version": "1.0",
                        "symbol": norm_symbol,
                        "price": formatted,
                        "currency": "TRY",
                        "as_of": as_of_iso,
                        "provider": "YFINANCE",
                        "is_delayed": True,
                    }
                    is_valid, _ = DataValidator.validate_quote_item(quote_item, quarantine_on_failure=False)
                    if is_valid:
                        quotes.append(quote_item)
                except Exception:
                    continue
        except Exception as e:
            logger.warning(f"⚠️ yfinance geçmiş fiyat çekim hatası [{yf_symbol}]: {e}")

        return quotes

    def get_stock_quote(self, symbol: str) -> dict[str, Any] | None:
        """Hisse kodu için doğrulanmış ve sözleşmeye uygun Quote nesnesi üretir."""
        norm_symbol = symbol.upper().strip()
        if norm_symbol.endswith(".IS"):
            norm_symbol = norm_symbol[:-3]

        provider = "MYNET"
        price, as_of = self.fetch_price_from_mynet(norm_symbol)

        if not price:
            # Fallback yfinance
            provider = "YFINANCE"
            price, as_of = self.fetch_price_from_yfinance(norm_symbol)

        if not price or not as_of:
            logger.warning(f"❌ {norm_symbol} için hiçbir kaynaktan fiyat alınamadı.")
            return None

        quote_item = {
            "schema_version": "1.0",
            "symbol": norm_symbol,
            "price": price,
            "currency": "TRY",
            "as_of": as_of,
            "provider": provider,
            "is_delayed": True,
        }

        # Veri doğrulama kontrolü
        is_valid, err = DataValidator.validate_quote_item(quote_item, quarantine_on_failure=True)
        if not is_valid:
            logger.error(f"❌ Üretilen Quote sözleşmeye uymadı [{norm_symbol}]: {err}")
            return None

        return quote_item

    def match_and_fetch_quotes_for_news(self, news_item: dict[str, Any], sync_backend: bool = True) -> list[dict[str, Any]]:
        """Haber nesnesinde geçen sembollerin fiyatlarını çeker ve backend'e aktarır."""
        symbols = news_item.get("symbols", [])
        if not symbols:
            return []

        logger.info(f"🔍 Haberde tespit edilen hisseler için fiyat sorgulanıyor: {symbols}")
        quotes = []
        for sym in symbols:
            q = self.get_stock_quote(sym)
            if q:
                quotes.append(q)

        if sync_backend and quotes:
            client = BackendClient()
            stats = client.send_quotes_batch(quotes)
            logger.info(f"📡 Haber hisse fiyatları backend'e aktarıldı: {stats['created']} yeni, {stats['duplicate']} tekrar.")

        return quotes


_QUOTES_FILE_LOCK = threading.Lock()


def load_existing_quotes() -> list[dict]:
    """Yerel kaydedilmiş quote geçmişini yükler."""
    with _QUOTES_FILE_LOCK:
        if QUOTES_FILE.exists():
            try:
                with open(QUOTES_FILE, "r", encoding="utf-8") as f:
                    return json.load(f)
            except Exception:
                pass
    return []


def save_quotes(quotes: list[dict]):
    """Quote listesini yerel dosyaya yazar."""
    with _QUOTES_FILE_LOCK:
        try:
            with open(QUOTES_FILE, "w", encoding="utf-8") as f:
                json.dump(quotes, f, ensure_ascii=False, indent=4)
        except Exception as e:
            logger.error(f"❌ Fiyatlar dosyaya yazılamadı: {e}")


def fetch_and_append_quotes(
    symbols: list[str] | None = None,
    sync_backend: bool = True,
    include_history: bool = True,
    history_days: int = 30,
) -> list[dict]:
    """Hedef hisse sembolleri için güncel fiyatları paralel çekip hemen backend'e aktarır,
    ardından istenirse geçmiş kapanış serisini ekler."""
    target_symbols = symbols or DEFAULT_TRACKED_SYMBOLS
    matcher = StockPriceMatcher()

    logger.info(
        f"🔄 [{datetime.now().strftime('%H:%M:%S')}] {len(target_symbols)} hisse için piyasa fiyatları paralel toplanıyor..."
    )
    existing_quotes = load_existing_quotes()
    existing_keys = {
        (q.get("symbol"), q.get("provider"), q.get("as_of"))
        for q in existing_quotes
        if isinstance(q, dict)
    }
    new_quotes: list[dict] = []

    client = BackendClient() if sync_backend else None
    active_symbols = client.get_active_stocks() if client else None
    if symbols is None and active_symbols:
        # Backend'deki tüm aktif hisseleri güncel tut (eksik kalanları dahil et)
        target_symbols = sorted(set(DEFAULT_TRACKED_SYMBOLS) | active_symbols)

    def _flush_to_backend(batch: list[dict], label: str) -> None:
        if not (client and batch):
            return
        logger.info(f"📡 {len(batch)} adet {label} kaydı backend'e aktarılıyor ({client.base_url})...")
        stats = client.send_quotes_batch(batch, active_symbols=active_symbols)
        logger.info(
            f"   Sonuç ({label}): {stats['created']} yeni, {stats['duplicate']} tekrar, "
            f"{stats.get('skipped_unknown', 0)} atlanan, {stats['failed']} hata."
        )
        for d in stats.get("details", []):
            if d.get("status") == "failed":
                logger.error(f"   ❌ Fiyat hatası [{d.get('symbol')}] HTTP {d.get('code')}: {d.get('error')}")

    # 1. Hızlı Toplu Çekim:
    #    a) Tek HTTP isteğiyle Mynet tablosundan tüm eşleşen hisseleri çek (~1 sn)
    #    b) Eksik kalanları tek toplu yfinance (1dk gün içi) çağrısıyla tamamla (~2-3 sn)
    #    c) Hâlâ eksik varsa tekil paralel fallback kullan
    t_start = time.monotonic()
    collected: dict[str, dict[str, Any]] = matcher.fetch_prices_bulk_from_mynet(target_symbols)
    missing_after_mynet = [s for s in target_symbols if s not in collected]
    if missing_after_mynet:
        yf_bulk = matcher.fetch_prices_bulk_from_yfinance(missing_after_mynet)
        collected.update(yf_bulk)

    still_missing = [s for s in target_symbols if s not in collected]
    if still_missing:
        matcher.warm_mynet_slugs()
        with ThreadPoolExecutor(max_workers=8) as pool:
            futures = {pool.submit(matcher.get_stock_quote, sym): sym for sym in still_missing}
            for fut in as_completed(futures):
                sym = futures[fut]
                try:
                    q = fut.result()
                except Exception as e:
                    logger.warning(f"⚠️ Güncel fiyat hatası [{sym}]: {e}")
                    continue
                if q:
                    collected[sym] = q

    live_batch: list[dict] = []
    for sym in target_symbols:
        q = collected.get(sym)
        if not q:
            continue
        key = (q["symbol"], q["provider"], q["as_of"])
        if key not in existing_keys:
            existing_keys.add(key)
            existing_quotes.append(q)
            new_quotes.append(q)
            live_batch.append(q)

    logger.info(
        f"⚡ {len(collected)}/{len(target_symbols)} hisse fiyatı {time.monotonic() - t_start:.1f} sn içinde toplandı "
        f"({len(live_batch)} yeni kayıt)."
    )

    # Güncel fiyatların tamamını geçmiş çekimini beklemeden ANINDA backend'e yaz!
    _flush_to_backend(live_batch, "güncel fiyat")

    # 2. Grafik için çok günlük kapanış geçmişi (yfinance) — paralel ve paket paket aktarılır
    if include_history and history_days > 1:
        hist_batch: list[dict] = []
        with ThreadPoolExecutor(max_workers=4) as pool:
            futures = {
                pool.submit(
                    matcher.fetch_price_history_from_yfinance,
                    sym,
                    "3mo",
                    history_days,
                ): sym
                for sym in target_symbols
            }
            for fut in as_completed(futures):
                sym = futures[fut]
                try:
                    hist_quotes = fut.result()
                except Exception as e:
                    logger.warning(f"⚠️ Geçmiş fiyat hatası [{sym}]: {e}")
                    continue
                added_hist = 0
                for hq in hist_quotes:
                    key = (hq["symbol"], hq["provider"], hq["as_of"])
                    if key not in existing_keys:
                        existing_keys.add(key)
                        existing_quotes.append(hq)
                        new_quotes.append(hq)
                        hist_batch.append(hq)
                        added_hist += 1
                if added_hist:
                    logger.info(
                        f"   📊 {sym}: {added_hist} günlük geçmiş fiyat eklendi (son: {hist_quotes[-1]['price']} TRY)"
                    )
                if len(hist_batch) >= 200:
                    _flush_to_backend(hist_batch, "geçmiş fiyat")
                    hist_batch = []
        if hist_batch:
            _flush_to_backend(hist_batch, "geçmiş fiyat")

    # Tarihe göre sırala (eskiden yeniye) ve son 3000 kaydı sakla
    existing_quotes.sort(key=lambda item: (item.get("symbol", ""), item.get("as_of", "")))
    existing_quotes = existing_quotes[-3000:]
    save_quotes(existing_quotes)

    return new_quotes


def start_loop(
    symbols: list[str] | None = None,
    sync_backend: bool = True,
    interval_seconds: int = FETCH_INTERVAL_SECONDS
):
    """Zamanlanmış periyodik fiyat takip döngüsü."""
    logger.info("🚀 BIST Hisse Fiyat Takip ve Eşleştirme Motoru Başlatıldı.")
    logger.info(f"⏱️ Kontrol Aralığı: {interval_seconds} saniye\n")

    first_cycle = True
    while True:
        try:
            fetch_and_append_quotes(
                symbols=symbols,
                sync_backend=sync_backend,
                include_history=first_cycle,
            )
            first_cycle = False
        except Exception as e:
            logger.error(f"❌ Fiyat akışında beklenmeyen hata: {e}")

        logger.info(f"⏳ Bir sonraki fiyat güncellemesi için {interval_seconds} saniye bekleniyor...")
        time.sleep(interval_seconds)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="BIST Hisse Fiyatı Çekici ve Eşleştirici")
    parser.add_argument("--symbols", type=str, help="Virgülle ayrılmış hisse kodları (Örn: THYAO,GARAN,ASELS)")
    parser.add_argument("--history-days", type=int, default=30, help="Grafik geçmişi için gün sayısı (varsayılan: 30)")
    parser.add_argument("--no-history", action="store_true", help="Sadece güncel tek fiyat çek, geçmişi atla")
    parser.add_argument("--bir-kez", "--once", action="store_true", help="Tek bir çekim ve aktarım yapıp sonlandır")
    parser.add_argument("--no-backend", action="store_true", help="Backend aktarımını atla, sadece JSON'a yaz")
    args = parser.parse_args()

    sym_list = [s.strip().upper() for s in args.symbols.split(",")] if args.symbols else None

    if args.bir_kez:
        fetch_and_append_quotes(
            symbols=sym_list,
            sync_backend=not args.no_backend,
            include_history=not args.no_history,
            history_days=args.history_days,
        )
    else:
        start_loop(symbols=sym_list, sync_backend=not args.no_backend)
