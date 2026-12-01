"""Finance Expert - Tüm Haber Kaynakları (KAP, Bloomberg, Mynet, AA, Investing) ve Fiyat Verisi Aktarımı Doğrulama Aracı.

Bu araç:
  1. 5 farklı haber kaynağından (KAP, Bloomberg HT, Mynet Finans, AA, Investing.com) gelen verilerin
     Finance Expert News v1.0 sözleşmesine uygunluğunu ve backend aktarımını doğrular.
  2. BIST hisse fiyat verilerinin (Quote v1.0) formatını ve backend aktarımını doğrular.
  3. Tekilleştirme (idempotency: 201 Created -> 200 Duplicate) mekanizmasını test eder.
  4. Hatalı ve eksik veri karantina mekanizmasını doğrular.
  5. Kutay'a sağlanan örnek veri setlerinin bütünlüğünü denetler.

Kullanım:
  python tools/verify_backend_transfer.py
"""

import json
import os
import sys
import threading
import time
from http.server import HTTPServer, BaseHTTPRequestHandler
from pathlib import Path
from urllib.parse import urlparse

from jsonschema import Draft202012Validator, FormatChecker

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Web_scaper"))
sys.path.insert(0, str(ROOT / "graphics_analyzer"))

from news_adapter import (
    adapt_bloomberg_news,
    adapt_kap_disclosure,
    adapt_mynet_news,
    adapt_aa_news,
    adapt_investing_news,
)
from quote_adapter import create_quote
import price_scraper
from backend_client import BackendClient
from data_validator import DataValidator

TEST_API_KEY = "test-internal-key-12345"


class MockBackendHandler(BaseHTTPRequestHandler):
    """Doğrulama testi için sözleşmeye uygun mock backend sunucusu."""
    stored_news = {}
    stored_quotes = {}

    def log_message(self, format, *args):
        pass  # Test çıktısını temiz tutmak için logları sessize al

    def do_POST(self):
        auth_header = self.headers.get("X-API-Key")
        if auth_header != TEST_API_KEY:
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps({"detail": "Gecersiz servis API anahtari"}).encode("utf-8"))
            return

        parsed = urlparse(self.path)
        length = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(length).decode("utf-8")) if length > 0 else {}

        if parsed.path == "/api/v1/internal/news":
            news_id = body.get("news_id")
            if not news_id:
                self.send_response(422)
                self.end_headers()
                self.wfile.write(b'{"detail":"Eksik news_id"}')
                return

            if news_id in self.stored_news:
                # İdempotent: zaten var
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(self.stored_news[news_id]).encode("utf-8"))
            else:
                self.stored_news[news_id] = body
                self.send_response(201)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(body).encode("utf-8"))

        elif parsed.path == "/api/v1/internal/quotes":
            sym = body.get("symbol")
            as_of = body.get("as_of")
            key = f"{sym}:{as_of}"
            if key in self.stored_quotes:
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(self.stored_quotes[key]).encode("utf-8"))
            else:
                self.stored_quotes[key] = body
                self.send_response(201)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(body).encode("utf-8"))
        else:
            self.send_response(404)
            self.end_headers()


def run_verification():
    print("================================================================================")
    print("   FINANCE EXPERT - HABER VE FİYAT VERİSİ AKTARIMI DOĞRULAMA RAPORU")
    print("================================================================================")

    # 1. Sözleşme Şemalarını Yükle
    schema_file = ROOT / "contracts" / "finance-v1.schema.json"
    schema = json.loads(schema_file.read_text(encoding="utf-8"))
    format_checker = FormatChecker()
    news_validator = Draft202012Validator(
        {"$schema": schema["$schema"], "$defs": schema["$defs"], "$ref": "#/$defs/News"},
        format_checker=format_checker
    )
    quote_validator = Draft202012Validator(
        {"$schema": schema["$schema"], "$defs": schema["$defs"], "$ref": "#/$defs/Quote"},
        format_checker=format_checker
    )
    print("✅ [1/6] JSON Schema sözleşmeleri başarıyla yüklendi (contracts/finance-v1.schema.json).")

    # 2. Mock Test Backend Sunucusunu Başlat
    port = 8999
    server = HTTPServer(("127.0.0.1", port), MockBackendHandler)
    server_thread = threading.Thread(target=server.serve_forever, daemon=True)
    server_thread.start()
    client = BackendClient(base_url=f"http://127.0.0.1:{port}", api_key=TEST_API_KEY)
    print(f"✅ [2/6] Doğrulama için test backend servisi hazırlandı (http://127.0.0.1:{port}).")

    # 3. 5 Farklı Kaynaktan Haber Aktarımı ve Doğrulaması
    samples = {
        "BLOOMBERG_HT": adapt_bloomberg_news({
            "title": "SPK iki şirketin sermaye artırımını onayladı",
            "summary": "Mercan Kimya ve Şekerbank sermaye artırımı yapacak.",
            "link": "https://www.bloomberght.com/spk-onayladi-9988",
            "published": "Mon, 30 Nov 2026 10:00:00 GMT",
            "fetched_at": "2026-11-30T10:05:00Z",
            "matched_keywords": ["sermaye artırımı"],
        }),
        "KAP": adapt_kap_disclosure({
            "source": "KAP",
            "disclosure_id": "1683499",
            "stock_code": "THYAO",
            "title": "TÜRK HAVA YOLLARI A.O. Özel Durum Açıklaması / THYAO",
            "disclosure_type": "Özel Durum Açıklaması",
            "summary": "Yeni uçak filosu finansmanı hakkında bilgilendirme",
            "detail_url": "https://www.kap.org.tr/tr/Bildirim/1683499"
        }),
        "MYNET": adapt_mynet_news({
            "title": "Borsa İstanbul'da Aselsan ve Garanti BBVA rekor tazeledi",
            "summary": "Günün en çok işlem gören hisselerinde yabancı ilgisi dikkat çekti.",
            "link": "https://finans.mynet.com/haber/detay/ekonomi/asels-garan-rekor/585599/",
            "published": "2026-11-30 14:00:00",
            "fetched_at": "2026-11-30T11:05:00Z",
            "matched_keywords": ["Borsa İstanbul", "yabancı ilgisi"],
        }),
        "AA": adapt_aa_news({
            "title": "TCMB faiz kararı sonrasında bankacılık endeksinde yükseliş",
            "summary": "Akbank ve İş Bankası hisseleri değer kazandı.",
            "link": "https://www.aa.com.tr/tr/ekonomi/tcmb-faiz-bankacilik/345678",
            "published": "Mon, 30 Nov 2026 14:30:00 +0300",
            "fetched_at": "2026-11-30T11:35:00Z",
            "matched_keywords": ["faiz kararı", "bankacılık"],
        }),
        "INVESTING": adapt_investing_news({
            "title": "BIST 100 kapanışa doğru güçleniyor: Koç Holding ve Tüpraş öncülüğünde primli",
            "summary": "Sanayi endeksi pozitif seyrederken holding hisseleri günü artıda tamamlıyor.",
            "link": "https://tr.investing.com/news/stock-market-news/bist-100-kapanisa-dogru-gucleniyor-4175999",
            "published": "2026-11-30 16:00:00",
            "fetched_at": "2026-11-30T13:05:00Z",
            "matched_keywords": ["BIST 100", "holding"],
        })
    }

    print("✅ [3/6] 5 Kaynak Haber Aktarımı ve Sözleşme Doğrulaması:")
    for src_name, news_item in samples.items():
        # JSON Schema denetimi
        news_validator.validate(news_item)
        # Yeni gönderim (201 OK)
        code_new, _ = client.send_news(news_item)
        assert code_new == 201, f"{src_name} ilk aktarımı başarısız: HTTP {code_new}"
        # Tekrar gönderim (200 Deduplicated OK)
        code_dup, _ = client.send_news(news_item)
        assert code_dup == 200, f"{src_name} tekilleştirme başarısız: HTTP {code_dup}"
        print(f"       - {src_name:12} : 201 Created -> 200 Duplicate OK | Semboller: {news_item['symbols']} | news_id: {news_item['news_id'][:35]}...")

    # 4. Fiyat Verisi (Quote) Aktarımı ve Eşleştirmesi
    quotes_to_verify = [
        create_quote("THYAO", 316.25, provider="MYNET", is_delayed=True),
        create_quote("GARAN", 140.00, provider="MYNET", is_delayed=True),
        create_quote("ASELS", 331.50, provider="MYNET", is_delayed=True),
        create_quote("TUPRS", 331.75, provider="YFINANCE", is_delayed=False)
    ]

    print("✅ [4/6] Hisse Kodu ve Fiyat Eşleştirmesi (Quote v1.0) Doğrulandı:")
    for q in quotes_to_verify:
        quote_validator.validate(q)
        c_q, _ = client.send_quote(q)
        assert c_q == 201, f"Quote gönderimi başarısız: {c_q}"
        c_dup, _ = client.send_quote(q)
        assert c_dup == 200, f"Quote tekilleştirme başarısız: {c_dup}"
        print(f"       - {q['symbol']:6} : {q['price']} {q['currency']} ({q['provider']}) -> 201 OK, Tekrar 200 OK")

    # 5. Eksik ve Hatalı Veri Kontrolleri ve Karantina Doğrulaması
    import tempfile
    import data_validator as _dv

    corrupt_news = {
        "schema_version": "1.0",
        "news_id": "test:corrupt_url",
        "source": "MYNET",
        "source_id": None,
        "title": "Hatalı URL Başlığı",
        "summary": "Özet",
        "url": "http://insecure-http-url.com",  # HTTP reddedilmeli
        "published_at": None,
        "fetched_at": "2026-11-30T10:00:00Z",
        "symbols": [],
        "matched_keywords": [],
        "disclosure_type": None
    }
    original_qfile = _dv.QUARANTINE_FILE
    with tempfile.TemporaryDirectory() as tmp_dir:
        _dv.QUARANTINE_FILE = Path(tmp_dir) / "quarantine_records.json"
        try:
            is_valid, err = DataValidator.validate_news_item(corrupt_news, quarantine_on_failure=True)
            assert _dv.QUARANTINE_FILE.exists(), "Karantina dosyası oluşturulmalıydı"
        finally:
            _dv.QUARANTINE_FILE = original_qfile
    assert not is_valid, "Hatalı URL doğrulamadan geçmemeliydi"
    assert "HTTPS" in err, f"Beklenen HTTPS hatası alınamadı: {err}"
    print(f"✅ [5/6] Hatalı Veri Karantinası Doğrulandı: Güvenli olmayan HTTP URL engellendi ve geçici karantinaya alındı ({err})")

    # 6. Kutay'a Verilen Örneklerin Kontrolü
    haber_ornek = ROOT / "ai" / "ornekler" / "gercek_haberler.json"
    ind_ornek = ROOT / "ai" / "ornekler" / "gercek_indikatorler.json"
    rehber = ROOT / "ai" / "ornekler" / "KUTAY_ORNEKLER_REHBERI.md"

    assert haber_ornek.exists(), "gercek_haberler.json eksik"
    assert ind_ornek.exists(), "gercek_indikatorler.json eksik"
    assert rehber.exists(), "KUTAY_ORNEKLER_REHBERI.md eksik"

    haber_data = json.loads(haber_ornek.read_text(encoding="utf-8"))
    ind_data = json.loads(ind_ornek.read_text(encoding="utf-8"))

    print(f"✅ [6/6] Kutay Örnek Veri Setleri Doğrulandı:")
    print(f"       - Gerçek Haberler ({len(haber_data)} adet News v1.0 kaydı hazır)")
    print(f"       - Gerçek İndikatörler ({len(ind_data['semboller'])} sembol için tam teknik analiz serisi hazır)")
    print(f"       - Kutay Örnekler Rehberi (ai/ornekler/KUTAY_ORNEKLER_REHBERI.md)")

    server.shutdown()

    print("\n================================================================================")
    print("   SONUÇ: TÜM GÖREVLER, YENİ KAYNAKLAR VE SÖZLEŞMELER BAŞARIYLA DOĞRULANDI (PASS)")
    print("================================================================================")


if __name__ == "__main__":
    run_verification()
