"""Haber ve Fiyat Verisi Adaptörleri ile Backend Aktarım Testleri.

Kapsam:
  - Web_scaper/news_adapter.py (KAP, Bloomberg HT, Mynet, AA, Investing -> News v1.0)
  - Web_scaper/price_scraper.py & graphics_analyzer/quote_adapter.py (Fiyat eşleme -> Quote v1.0)
  - Web_scaper/data_validator.py (Eksik/hatalı veri kontrolleri ve karantina)
  - Web_scaper/backend_client.py (POST /api/v1/internal/news & POST /api/v1/internal/quotes)
  - contracts/finance-v1.schema.json sözleşme doğrulaması
  - ai/ornekler/ örnek veri setlerinin bütünlük kontrolü
"""

import io
import json
import os
import tempfile
import unittest
import urllib.error
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path
from unittest.mock import patch, MagicMock

from jsonschema import Draft202012Validator, FormatChecker

ROOT = Path(__file__).resolve().parents[1]
import sys
sys.path.insert(0, str(ROOT / "Web_scaper"))
sys.path.insert(0, str(ROOT / "graphics_analyzer"))
sys.path.insert(0, str(ROOT / "ai"))

from news_adapter import (
    adapt_bloomberg_news,
    adapt_kap_disclosure,
    adapt_mynet_news,
    adapt_aa_news,
    adapt_investing_news,
    normalize_kap_title,
    normalize_url,
    extract_symbols,
    extract_keywords,
    clean_html,
    tr_lower,
    parse_rfc3339_or_none,
)
from kap_scraper import parse_kap_detail_html
from quote_adapter import (
    clean_symbol,
    format_money,
    create_quote,
    quotes_from_dataframe,
)
from analyzer import TechnicalAnalyzer
import price_scraper
from backend_client import BackendClient
import data_validator
from data_validator import DataValidator

SCHEMA = json.loads((ROOT / "contracts" / "finance-v1.schema.json").read_text(encoding="utf-8"))
FORMAT_CHECKER = FormatChecker()
NEWS_VALIDATOR = Draft202012Validator(
    {"$schema": SCHEMA["$schema"], "$defs": SCHEMA["$defs"], "$ref": "#/$defs/News"},
    format_checker=FORMAT_CHECKER
)
QUOTE_VALIDATOR = Draft202012Validator(
    {"$schema": SCHEMA["$schema"], "$defs": SCHEMA["$defs"], "$ref": "#/$defs/Quote"},
    format_checker=FORMAT_CHECKER
)


class TestNewsAdapter(unittest.TestCase):
    def test_url_normalization(self):
        url = "  HTTPS://WWW.BloombergHT.COM:443/haber-detay?id=1#yorumlar  "
        norm = normalize_url(url)
        self.assertEqual(norm, "https://www.bloomberght.com/haber-detay?id=1")

    def test_symbol_extraction_from_text(self):
        text = "Türk Hava Yolları yeni uçak alımı açıkladı, Aselsan ve Garanti BBVA hisseleri de yükseldi."
        symbols = extract_symbols(text)
        self.assertIn("THYAO", symbols)
        self.assertIn("ASELS", symbols)
        self.assertIn("GARAN", symbols)

    def test_symbol_extraction_from_kap_title(self):
        title = "ÖZEL DURUM AÇIKLAMASI / CEMAS"
        symbols = extract_symbols(title)
        self.assertEqual(symbols, ["CEMAS"])

    def test_extended_symbol_extraction(self):
        text = "Koç Holding ve Sabancı Holding enerji yatırımlarını artırırken, Tüpraş ve Emlak Konut bilançolarını açıkladı."
        symbols = extract_symbols(text)
        self.assertIn("KCHOL", symbols)
        self.assertIn("SAHOL", symbols)
        self.assertIn("TUPRS", symbols)
        self.assertIn("EKGYO", symbols)

    def test_tagged_symbol_extraction(self):
        text = "BIST: THYAO hisseleri hareketli, (GARAN) ve #ASELS yatırımcının odağında."
        symbols = extract_symbols(text)
        self.assertIn("THYAO", symbols)
        self.assertIn("GARAN", symbols)
        self.assertIn("ASELS", symbols)

    def test_ambiguous_symbol_filtering(self):
        # 'can', 'gen', 'ben' gibi Türkçe kelimeler parantez veya etiket olmadan hisse sanılmamalı
        text = "Gençler ve can dostlarımız için ben de yeni projeler geliştirdim."
        symbols = extract_symbols(text)
        self.assertNotIn("CAN", symbols)
        self.assertNotIn("GEN", symbols)
        self.assertNotIn("BEN", symbols)

    def test_turkish_date_parsing(self):
        # Türkçe metin tarih
        res1 = parse_rfc3339_or_none("30 Kasım 2026 17:46")
        self.assertIsNotNone(res1)
        self.assertTrue(res1.endswith("+00:00") or res1.endswith("Z"))

        # Standart tarih
        res2 = parse_rfc3339_or_none("2026-11-30 14:02:28")
        self.assertIsNotNone(res2)

    def test_bloomberg_adaptation_valid(self):
        raw = {
            "title": "SPK, iki şirketin sermaye artırımını onayladı",
            "summary": "Mercan Kimya ve Şekerbank sermaye artırımı yapacak.",
            "link": "https://www.bloomberght.com/spk-onayladi-1234",
            "published": "Fri, 16 Oct 2026 21:04:41 GMT",
            "fetched_at": "2026-10-19 09:53:19",
            "matched_keywords": ["sermaye artırımı"],
        }
        adapted = adapt_bloomberg_news(raw)
        self.assertEqual(adapted["schema_version"], "1.0")
        self.assertTrue(adapted["news_id"].startswith("bloomberg_ht:"))
        self.assertEqual(adapted["source"], "BLOOMBERG_HT")
        self.assertIsNone(adapted["source_id"])
        self.assertEqual(adapted["symbols"], ["SKBNK", "MERCN"])
        self.assertIn("sermaye artırımı", adapted["matched_keywords"])
        self.assertIsNone(adapted["disclosure_type"])
        NEWS_VALIDATOR.validate(adapted)

    def test_kap_adaptation_valid(self):
        raw = {
            "source": "KAP",
            "disclosure_id": "1683417",
            "stock_code": "CEMAS",
            "title": "IŞIKLAR ENERJİ VE YAPI HOLDİNG A.Ş.Özel Durum Açıklaması / CEMAS",
            "disclosure_type": "Özel Durum Açıklaması (Genel)",
            "summary": "İştirakimiz in Çemaş Pay Alışı",
            "detail_url": "https://www.kap.org.tr/tr/Bildirim/1683417"
        }
        adapted = adapt_kap_disclosure(raw)
        self.assertEqual(adapted["schema_version"], "1.0")
        self.assertEqual(adapted["news_id"], "kap:1683417")
        self.assertEqual(adapted["source"], "KAP")
        self.assertEqual(adapted["source_id"], "1683417")
        self.assertIn("CEMAS", adapted["symbols"])
        self.assertEqual(adapted["disclosure_type"], "Özel Durum Açıklaması (Genel)")
        NEWS_VALIDATOR.validate(adapted)

    def test_mynet_adaptation_valid(self):
        raw = {
            "title": "Borsa İstanbul'da Türk Hava Yolları ve Aselsan rekor kırdı",
            "summary": "BIST 100 endeksi yükselişini sürdürürken işlem hacmi arttı.",
            "link": "https://finans.mynet.com/haber/detay/ekonomi/thyao-aselsan-rekor/12345/",
            "published": "2026-11-30 15:30:00",
            "fetched_at": "2026-11-30 15:35:00",
            "matched_keywords": ["BIST 100", "işlem hacmi"],
        }
        adapted = adapt_mynet_news(raw)
        self.assertEqual(adapted["schema_version"], "1.0")
        self.assertTrue(adapted["news_id"].startswith("mynet:"))
        self.assertEqual(adapted["source"], "MYNET")
        self.assertIn("THYAO", adapted["symbols"])
        self.assertIn("ASELS", adapted["symbols"])
        NEWS_VALIDATOR.validate(adapted)

    def test_aa_adaptation_valid(self):
        raw = {
            "title": "Merkez Bankası faiz kararı açıklandı, piyasalarda hareketlilik",
            "summary": "TCMB Para Politikası Kurulu toplantısı sonrası bankacılık hisseleri hareketlendi.",
            "link": "https://www.aa.com.tr/tr/ekonomi/tcmb-faiz-karari/998877",
            "published": "Mon, 30 Nov 2026 14:00:00 +0300",
            "fetched_at": "2026-11-30T11:05:00Z",
            "matched_keywords": ["faiz kararı", "para politikası"],
        }
        adapted = adapt_aa_news(raw)
        self.assertEqual(adapted["schema_version"], "1.0")
        self.assertTrue(adapted["news_id"].startswith("aa:"))
        self.assertEqual(adapted["source"], "AA")
        NEWS_VALIDATOR.validate(adapted)

    def test_investing_adaptation_valid(self):
        raw = {
            "title": "BIST 100 haftaya güçlü başladı: Garanti BBVA ve Tüpraş öne çıkıyor",
            "summary": "Borsa İstanbul'da sanayi ve bankacılık hisselerine güçlü alımlar geldi.",
            "link": "https://tr.investing.com/news/stock-market-news/bist-100-haftaya-guclu-basladi-4175515",
            "published": "2026-11-30 10:00:00",
            "fetched_at": "2026-11-30T07:05:00Z",
            "matched_keywords": ["BIST 100", "alım"],
        }
        adapted = adapt_investing_news(raw)
        self.assertEqual(adapted["schema_version"], "1.0")
        self.assertTrue(adapted["news_id"].startswith("investing:"))
        self.assertEqual(adapted["source"], "INVESTING")
        self.assertIn("GARAN", adapted["symbols"])
        self.assertIn("TUPRS", adapted["symbols"])
        NEWS_VALIDATOR.validate(adapted)

    def test_invalid_url_raises(self):
        with self.assertRaises(ValueError):
            adapt_bloomberg_news({"title": "Test", "link": "http://insecure.com"})

    def test_empty_title_raises(self):
        with self.assertRaises(ValueError):
            adapt_bloomberg_news({"title": "   ", "link": "https://valid.com"})

    def test_kap_title_spacing_and_detail_text(self):
        self.assertEqual(
            normalize_kap_title("ÇAĞDAŞ CAM SANAYİ VE TİCARET A.Ş.Payların Geri Alınmasına İlişkin Bildirim"),
            "ÇAĞDAŞ CAM SANAYİ VE TİCARET A.Ş. Payların Geri Alınmasına İlişkin Bildirim",
        )
        self.assertEqual(
            normalize_kap_title("KAMUYU AYDINLATMA PLATFORMUPay Alım Satım Bildirimi/ ENTRA"),
            "KAMUYU AYDINLATMA PLATFORMU Pay Alım Satım Bildirimi / ENTRA",
        )
        raw = {
            "source": "KAP",
            "disclosure_id": "1683395",
            "stock_code": "-",
            "title": "ÇAĞDAŞ CAM SANAYİ VE TİCARET A.Ş.Pay Alım Satım Bildirimi",
            "disclosure_type": "Pay Alım Satım Bildirimi",
            "summary": "Pay Alımı Hk.",
            "detail_text": "Sayın Raşit Pirinç'in pay alım satım işlemlerine ilişkin açıklaması ekte paylaşılmaktadır.",
            "published_at": "2026.10.19 08:48:14",
            "detail_url": "https://www.kap.org.tr/tr/Bildirim/1683395",
        }
        adapted = adapt_kap_disclosure(raw)
        self.assertIn("A.Ş. Pay Alım", adapted["title"])
        self.assertIn("Raşit Pirinç", adapted["summary"])
        self.assertIsNotNone(adapted["published_at"])
        self.assertEqual(adapted["symbols"], ["CGCAM"])
        NEWS_VALIDATOR.validate(adapted)

    def test_eight_previously_unmatched_companies(self):
        cases = [
            ("AKFEN İNŞAAT TURİZM VE TİCARET A.Ş. Özel Durum Açıklaması (Genel)", "AKFIS"),
            ("BİG MEDYA TEKNOLOJİ A.Ş. Özel Durum Açıklaması (Genel)", "BIGTK"),
            ("EKOS TEKNOLOJİ VE ELEKTRİK A.Ş. Payların Geri Alınmasına İlişkin Bildirim", "EKOS"),
            ("EUROPAP TEZOL KAĞIT SANAYİ VE TİCARET A.Ş. Payların Geri Alınmasına İlişkin Bildirim", "TEZOL"),
            ("GENTAŞ DEKORATİF YÜZEYLER SANAYİ VE TİCARET A.Ş. Payların Geri Alınmasına İlişkin Bildirim", "GENTS"),
            ("KARTONSAN KARTON SANAYİ VE TİCARET A.Ş. Payların Geri Alınmasına İlişkin Bildirim", "KARTN"),
            ("ODİNE SOLUTİONS TEKNOLOJİ TİCARET VE SANAYİ A.Ş. Özel Durum Açıklaması (Genel)", "ODINE"),
            ("ÇAĞDAŞ CAM SANAYİ VE TİCARET A.Ş. Pay Alım Satım Bildirimi", "CGCAM"),
        ]
        for title, expected_symbol in cases:
            syms = extract_symbols(title)
            self.assertEqual(syms, [expected_symbol], f"{title} -> {syms}")

    def test_non_stock_parentheticals_ignored(self):
        syms = extract_symbols("TCMB (TCMB) ve İngiltere Merkez Bankası (BoE) faiz kararını açıkladı (Genel).")
        self.assertEqual(syms, [])

    def test_uppercase_turkish_keywords_matched(self):
        from news_adapter import extract_keywords
        kws = extract_keywords("TÜFE verisi ve GSYH büyümesi sonrası BIST 100 ile PPK kararı gündemde.")
        self.assertIn("TÜFE", kws)
        self.assertIn("GSYH", kws)
        self.assertIn("BIST 100", kws)
        self.assertIn("PPK", kws)

    def test_kap_disclosure_type_truncated_to_100(self):
        raw = {
            "disclosure_id": "1234567",
            "title": "THYAO Bildirimi",
            "disclosure_type": "A" * 150,
            "summary": "Özet metin",
            "detail_url": "https://www.kap.org.tr/tr/Bildirim/1234567",
            "published_at": "2026-12-01T10:00:00Z",
        }
        adapted = adapt_kap_disclosure(raw)
        self.assertLessEqual(len(adapted["disclosure_type"]), 100)
        NEWS_VALIDATOR.validate(adapted)

    def test_kap_detail_html_parser(self):
        sample_html = """
        <html><body>
          <script>{"publishDate":"2026.10.19 08:48:14","stockCode":"CGCAM"}</script>
          <div class="text-block-value">Şirket Ortağı Sayın Raşit Pirinç'in pay alım açıklaması.</div>
          <div class="content-en"><div class="text-block-value">English translation text here.</div></div>
        </body></html>
        """
        parsed = parse_kap_detail_html(sample_html)
        self.assertEqual(parsed["stock_code"], "CGCAM")
        self.assertEqual(parsed["published_at"], "2026-10-19T05:48:14+00:00")
        self.assertIn("Raşit Pirinç", parsed["detail_text"])
        self.assertNotIn("English translation", parsed["detail_text"])


class TestDataValidatorAndQuarantine(unittest.TestCase):
    def setUp(self):
        self._tmp_dir = tempfile.TemporaryDirectory()
        self._qfile = Path(self._tmp_dir.name) / "quarantine_records.json"
        self._patcher = patch.object(data_validator, "QUARANTINE_FILE", self._qfile)
        self._patcher.start()

    def tearDown(self):
        self._patcher.stop()
        self._tmp_dir.cleanup()

    def test_valid_news_passes(self):
        item = {
            "schema_version": "1.0",
            "news_id": "mynet:abcdef123456",
            "source": "MYNET",
            "source_id": None,
            "title": "Hisse Senedi Piyasalarında Son Durum",
            "summary": "Özet metni",
            "url": "https://finans.mynet.com/haber/123",
            "published_at": "2026-11-30T10:00:00Z",
            "fetched_at": "2026-11-30T10:05:00Z",
            "symbols": ["THYAO"],
            "matched_keywords": ["piyasa"],
            "disclosure_type": None
        }
        is_valid, err = DataValidator.validate_news_item(item, quarantine_on_failure=False)
        self.assertTrue(is_valid)
        self.assertIsNone(err)

    def test_corrupt_news_quarantined(self):
        # HTTP URL ve boş başlık (geçici karantina dosyasına yazılır, repo kirlenmez)
        item = {
            "schema_version": "1.0",
            "news_id": "aa:bad01",
            "source": "AA",
            "source_id": None,
            "title": "  ",
            "summary": "",
            "url": "http://insecure.url",
            "published_at": None,
            "fetched_at": "2026-11-30T10:00:00Z",
            "symbols": [],
            "matched_keywords": [],
            "disclosure_type": None
        }
        is_valid, err = DataValidator.validate_news_item(item, quarantine_on_failure=True)
        self.assertFalse(is_valid)
        self.assertIsNotNone(err)
        self.assertTrue(self._qfile.exists())

    def test_corrupt_quote_rejected(self):
        # Negatif fiyat
        bad_quote = {
            "schema_version": "1.0",
            "symbol": "THYAO",
            "price": "-50.00",
            "currency": "TRY",
            "as_of": "2026-11-30T10:00:00Z",
            "provider": "MYNET",
            "is_delayed": True
        }
        is_valid, err = DataValidator.validate_quote_item(bad_quote, quarantine_on_failure=True)
        self.assertFalse(is_valid)
        self.assertTrue(self._qfile.exists())


class TestQuoteAdapter(unittest.TestCase):
    def test_clean_symbol(self):
        self.assertEqual(clean_symbol("THYAO.IS"), "THYAO")
        self.assertEqual(clean_symbol("garan.is"), "GARAN")
        self.assertEqual(clean_symbol("ASELS"), "ASELS")

    def test_format_money(self):
        self.assertEqual(format_money(330.5), "330.50")
        self.assertEqual(format_money(Decimal("100.25")), "100.25")
        self.assertEqual(format_money("125"), "125.00")
        self.assertEqual(format_money("125,75"), "125.75")
        self.assertEqual(price_scraper.format_money("1.098,50"), "1098.50")

    def test_quote_creation_and_validation(self):
        quote = create_quote(
            symbol="THYAO.IS",
            price=328.75,
            as_of=datetime(2026, 11, 23, 14, 0, 0, tzinfo=timezone.utc),
            provider="yfinance"
        )
        self.assertEqual(quote["schema_version"], "1.0")
        self.assertEqual(quote["symbol"], "THYAO")
        self.assertEqual(quote["price"], "328.75")
        self.assertEqual(quote["currency"], "TRY")
        # provider standart büyük harfe normalize edilir (price_scraper ile 409 çakışmasını önler)
        self.assertEqual(quote["provider"], "YFINANCE")
        self.assertTrue(quote["is_delayed"])
        QUOTE_VALIDATOR.validate(quote)

    def test_invalid_symbol_raises(self):
        with self.assertRaises(ValueError):
            create_quote(symbol="1234INVALID#", price=100.0)

    def test_quotes_from_dataframe_produces_history(self):
        class _FakeDF:
            def __init__(self, rows):
                self._rows = rows

            def __len__(self):
                return len(self._rows)

            def tail(self, n):
                return _FakeDF(self._rows[-n:])

            def iterrows(self):
                return iter(self._rows)

        base = datetime(2026, 11, 1, 15, 0, tzinfo=timezone.utc)
        rows = [(base + timedelta(days=i), {"Close": 300.0 + i}) for i in range(10)]
        df = _FakeDF(rows)
        quotes = quotes_from_dataframe("THYAO.IS", df, provider="yfinance", limit=10)
        self.assertEqual(len(quotes), 10)
        self.assertEqual(quotes[0]["price"], "300.00")
        self.assertEqual(quotes[-1]["price"], "309.00")
        for q in quotes:
            QUOTE_VALIDATOR.validate(q)

    def test_bist_stock_quotes_has_multi_point_history(self):
        quotes_file = ROOT / "Web_scaper" / "bist_stock_quotes.json"
        self.assertTrue(quotes_file.exists())
        records = json.loads(quotes_file.read_text(encoding="utf-8"))
        by_symbol: dict[str, int] = {}
        for r in records:
            QUOTE_VALIDATOR.validate(r)
            by_symbol[r["symbol"]] = by_symbol.get(r["symbol"], 0) + 1
        self.assertGreater(len(by_symbol), 0)
        for sym, count in by_symbol.items():
            self.assertGreaterEqual(count, 5, f"{sym} için grafik çizmeye yetecek fiyat geçmişi yok: {count}")


class TestTechnicalAnalyzerCompliance(unittest.TestCase):
    def test_no_prediction_language_in_template(self):
        import grafik_yorum

        class _FakeCol:
            def __init__(self, val):
                self.iloc = [val]

        test_cases = [
            {"Close": 321.0, "SMA_50": 288.93, "RSI": 87.58},
            {"Close": 100.0, "SMA_50": 120.0, "RSI": 22.10},
            {"Close": 150.0, "SMA_50": 150.0, "RSI": 50.0},
        ]
        for row in test_cases:
            df = {k: _FakeCol(v) for k, v in row.items()}
            text = TechnicalAnalyzer(df).analyze()
            self.assertNotIn("AŞIRI ALIM", text)
            self.assertNotIn("AŞIRI SATIŞ", text)
            self.assertNotIn("gelebilir", text.lower())
            self.assertIsNone(grafik_yorum.yasak_bul(text), f"Yasak ifade bulundu: {text}")


class TestBackendClient(unittest.TestCase):
    def setUp(self):
        self.client = BackendClient(base_url="http://testbackend:8000", api_key="secret-key")

    @patch("urllib.request.urlopen")
    def test_send_news_created_201(self, mock_urlopen):
        mock_resp = MagicMock()
        mock_resp.status = 201
        mock_resp.read.return_value = json.dumps({"news_id": "kap:1001"}).encode("utf-8")
        mock_urlopen.return_value.__enter__.return_value = mock_resp

        code, msg = self.client.send_news({"news_id": "kap:1001"})
        self.assertEqual(code, 201)
        self.assertIn("Yeni haber", msg)

    @patch("urllib.request.urlopen")
    def test_send_news_duplicate_200(self, mock_urlopen):
        mock_resp = MagicMock()
        mock_resp.status = 200
        mock_resp.read.return_value = json.dumps({"news_id": "kap:1001"}).encode("utf-8")
        mock_urlopen.return_value.__enter__.return_value = mock_resp

        code, msg = self.client.send_news({"news_id": "kap:1001"})
        self.assertEqual(code, 200)
        self.assertIn("tekrar", msg)

    @patch("urllib.request.urlopen")
    def test_send_quote_created_201(self, mock_urlopen):
        mock_resp = MagicMock()
        mock_resp.status = 201
        mock_resp.read.return_value = json.dumps({"symbol": "THYAO", "price": "330.00"}).encode("utf-8")
        mock_urlopen.return_value.__enter__.return_value = mock_resp

        code, msg = self.client.send_quote({"symbol": "THYAO", "price": "330.00"})
        self.assertEqual(code, 201)
        self.assertIn("Fiyat kaydedildi", msg)

    @patch("urllib.request.urlopen")
    def test_batch_news_transfer(self, mock_urlopen):
        resp1 = MagicMock(status=201, read=lambda: b'{}')
        resp2 = MagicMock(status=200, read=lambda: b'{}')
        mock_urlopen.return_value.__enter__.side_effect = [resp1, resp2]

        items = [{"news_id": "item1"}, {"news_id": "item2"}]
        stats = self.client.send_news_batch(items)
        self.assertEqual(stats["total"], 2)
        self.assertEqual(stats["created"], 1)
        self.assertEqual(stats["duplicate"], 1)
        self.assertEqual(stats["failed"], 0)

    @patch("urllib.request.urlopen")
    def test_send_news_drops_unknown_symbol_on_422_and_retries(self, mock_urlopen):
        err_422 = urllib.error.HTTPError(
            url="http://testbackend:8000/api/v1/internal/news",
            code=422,
            msg="Unprocessable Entity",
            hdrs={},
            fp=io.BytesIO(json.dumps({"detail": "Kayitli veya aktif olmayan hisse: UNKNOWN1"}).encode("utf-8")),
        )
        ok_resp = MagicMock()
        ok_resp.status = 201
        ok_resp.read.return_value = json.dumps({"news_id": "kap:9999"}).encode("utf-8")
        ok_ctx = MagicMock()
        ok_ctx.__enter__.return_value = ok_resp
        mock_urlopen.side_effect = [err_422, ok_ctx]

        item = {"news_id": "kap:9999", "symbols": ["THYAO", "UNKNOWN1"]}
        stats = self.client.send_news_batch([item])
        self.assertEqual(stats["created"], 1)
        self.assertEqual(stats["failed"], 0)
        self.assertEqual(stats["dropped_symbols_count"], 1)
        self.assertEqual(stats["details"][0]["dropped_symbols"], ["UNKNOWN1"])
        # Orijinal sözlük bozulmamalı
        self.assertEqual(item["symbols"], ["THYAO", "UNKNOWN1"])

    def test_default_url_uses_host_backend_port(self):
        with patch.dict(os.environ, {"HOST_BACKEND_PORT": "8001"}, clear=False):
            env_backup = os.environ.pop("BACKEND_URL", None)
            try:
                client = BackendClient()
                self.assertEqual(client.base_url, "http://127.0.0.1:8001")
            finally:
                if env_backup is not None:
                    os.environ["BACKEND_URL"] = env_backup

    @patch("urllib.request.urlopen")
    def test_send_news_filters_with_active_symbols(self, mock_urlopen):
        ok_resp = MagicMock(status=201, read=lambda: b'{}')
        mock_urlopen.return_value.__enter__.return_value = ok_resp

        item = {"news_id": "kap:8888", "symbols": ["THYAO", "ENTRA", "KLRHO"]}
        stats = self.client.send_news_batch([item], active_symbols={"THYAO", "GARAN"})
        self.assertEqual(stats["created"], 1)
        self.assertEqual(stats["dropped_symbols_count"], 2)
        self.assertEqual(stats["details"][0]["dropped_symbols"], ["ENTRA", "KLRHO"])


class TestKutaySamples(unittest.TestCase):
    def test_gercek_haberler_samples(self):
        haber_file = ROOT / "ai" / "ornekler" / "gercek_haberler.json"
        self.assertTrue(haber_file.exists(), "gercek_haberler.json mevcut olmalı")
        items = json.loads(haber_file.read_text(encoding="utf-8"))
        self.assertGreaterEqual(len(items), 20)

        for item in items:
            NEWS_VALIDATOR.validate(item)

        with_syms = [i for i in items if i["symbols"]]
        self.assertGreater(len(with_syms), 5)

    def test_gercek_indikatorler_samples(self):
        ind_file = ROOT / "ai" / "ornekler" / "gercek_indikatorler.json"
        self.assertTrue(ind_file.exists(), "gercek_indikatorler.json mevcut olmalı")
        data = json.loads(ind_file.read_text(encoding="utf-8"))
        self.assertIn("semboller", data)
        symbols = data["semboller"]

        expected = ["THYAO.IS", "GARAN.IS", "ASELS.IS", "USDTRY=X", "EURTRY=X", "GC=F", "BTC-USD", "ETH-USD"]
        for sym in expected:
            self.assertIn(sym, symbols)
            entry = symbols[sym]
            self.assertIn("son_kapanis", entry)
            self.assertIn("guncel_gostergeler", entry)
            self.assertIn("piyasa_baglami", entry)
            self.assertIn("son_25_gun_serisi", entry)
            self.assertEqual(len(entry["son_25_gun_serisi"]), 25)


if __name__ == "__main__":
    unittest.main()
