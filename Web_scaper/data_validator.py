"""Eksik ve Hatalı Veri Kontrolleri ve Karantina Yöneticisi.

Bu modül; KAP, Bloomberg HT, Mynet, AA ve Investing kaynaklarından gelen haber ve
fiyat (quote) verilerini Finance Expert sözleşmelerine göre sıkı biçimde doğrular.
Hatalı veya eksik verileri tespit ederek ana akışın çökmesini engeller ve
şüpheli kayıtları karantinaya (quarantine_records.json) kaydeder.
"""

import json
import logging
import os
import re
from datetime import datetime, timezone, timedelta
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

logger = logging.getLogger("data_validator")
if not logger.handlers:
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("[%(asctime)s] [%(levelname)s] %(message)s"))
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)

SCRIPT_DIR = Path(__file__).resolve().parent
QUARANTINE_FILE = SCRIPT_DIR / "quarantine_records.json"

SYMBOL_REGEX = re.compile(r"^[A-Z][A-Z0-9]{1,9}$")
MONEY_REGEX = re.compile(r"^(0|[1-9][0-9]*)\.[0-9]{2,6}$")
ALLOWED_SOURCES = {"KAP", "BLOOMBERG_HT", "MYNET", "AA", "INVESTING"}


class DataValidationError(ValueError):
    """Veri doğrulama hatası."""
    def __init__(self, message: str, field: str | None = None, record_id: str | None = None):
        super().__init__(message)
        self.field = field
        self.record_id = record_id


class DataValidator:
    """Finance Expert veri doğrulama ve karantina yönetim sınıfı."""

    @staticmethod
    def validate_news_item(item: dict[str, Any], quarantine_on_failure: bool = True) -> tuple[bool, str | None]:
        """News v1.0 sözleşmesine göre haber kaydını doğrular.

        Döndürür: (is_valid: bool, error_message: str | None)
        """
        news_id = item.get("news_id")

        try:
            # 1. Zorunlu alanların varlığı
            required_fields = [
                "schema_version", "news_id", "source", "source_id", "title",
                "summary", "url", "published_at", "fetched_at", "symbols",
                "matched_keywords", "disclosure_type"
            ]
            for field in required_fields:
                if field not in item:
                    raise DataValidationError(f"Zorunlu alan eksik: '{field}'", field=field, record_id=news_id)

            # 2. Schema version kontrolü
            if item["schema_version"] != "1.0":
                raise DataValidationError(f"Geçersiz schema_version: {item['schema_version']}", field="schema_version", record_id=news_id)

            # 3. Source kontrolü
            source = item.get("source")
            if source not in ALLOWED_SOURCES:
                raise DataValidationError(f"Geçersiz kaynak '{source}'. İzin verilenler: {ALLOWED_SOURCES}", field="source", record_id=news_id)

            # 4. News ID kontrolü
            if not isinstance(news_id, str) or not (1 <= len(news_id) <= 200):
                raise DataValidationError(f"Geçersiz news_id uzunluğu: '{news_id}'", field="news_id", record_id=news_id)

            # 5. Başlık kontrolü (boşluk, aşırı kısa veya anlamsız metin)
            title = item.get("title")
            if not isinstance(title, str) or len(title.strip()) < 3:
                raise DataValidationError("Haber başlığı boş veya 3 karakterden kısa olamaz", field="title", record_id=news_id)

            # HTML etiket kontrolü (başlık ve özette ham HTML kalmamalı)
            if "<" in title and ">" in title:
                raise DataValidationError("Başlıkta temizlenmemiş HTML etiketi tespit edildi", field="title", record_id=news_id)

            # 6. URL kontrolü (HTTPS zorunlu, geçerli hostname)
            url = item.get("url")
            if not isinstance(url, str):
                raise DataValidationError("URL bir metin olmalıdır", field="url", record_id=news_id)

            parsed_url = urlparse(url)
            if parsed_url.scheme != "https":
                raise DataValidationError(f"URL HTTPS protokolü ile başlamalıdır: '{url}'", field="url", record_id=news_id)
            if not parsed_url.netloc:
                raise DataValidationError(f"URL geçerli bir alan adı (hostname) içermelidir: '{url}'", field="url", record_id=news_id)

            # 7. fetched_at tarihi kontrolü (RFC 3339 / ISO 8601 saat dilimli)
            fetched_at = item.get("fetched_at")
            if not fetched_at or not isinstance(fetched_at, str):
                raise DataValidationError("fetched_at boş olamaz", field="fetched_at", record_id=news_id)
            try:
                dt_fetched = datetime.fromisoformat(fetched_at)
                if dt_fetched.tzinfo is None:
                    raise DataValidationError("fetched_at saat dilimi (timezone) içermelidir", field="fetched_at", record_id=news_id)
            except Exception as e:
                raise DataValidationError(f"fetched_at geçersiz RFC 3339 formatında: {e}", field="fetched_at", record_id=news_id)

            # 8. published_at tarihi kontrolü (varsa saat dilimli olmalı ve mantıklı aralıkta olmalı)
            published_at = item.get("published_at")
            if published_at is not None:
                if not isinstance(published_at, str):
                    raise DataValidationError("published_at string veya null olmalıdır", field="published_at", record_id=news_id)
                try:
                    dt_pub = datetime.fromisoformat(published_at)
                    if dt_pub.tzinfo is None:
                        raise DataValidationError("published_at saat dilimi içermelidir", field="published_at", record_id=news_id)
                    now_utc = datetime.now(timezone.utc)
                    # 1 günden fazla gelecekte olamaz
                    if dt_pub > now_utc + timedelta(days=1):
                        raise DataValidationError(f"published_at gelecekte bir tarih olamaz: {published_at}", field="published_at", record_id=news_id)
                    # 2000 yılından eski olamaz
                    if dt_pub.year < 2000:
                        raise DataValidationError(f"published_at 2000 yılından eski olamaz: {published_at}", field="published_at", record_id=news_id)
                except Exception as e:
                    raise DataValidationError(f"published_at geçersiz formatta: {e}", field="published_at", record_id=news_id)

            # 9. Symbols kontrolü (liste, benzersiz, her biri BIST sembol kurallarına uygun)
            symbols = item.get("symbols")
            if not isinstance(symbols, list):
                raise DataValidationError("symbols bir liste olmalıdır", field="symbols", record_id=news_id)
            if len(symbols) != len(set(symbols)):
                raise DataValidationError("symbols listesinde yinelenen semboller bulunamaz", field="symbols", record_id=news_id)
            for sym in symbols:
                if not isinstance(sym, str) or not SYMBOL_REGEX.match(sym):
                    raise DataValidationError(f"Geçersiz hisse sembolü formatı: '{sym}'", field="symbols", record_id=news_id)

            # 10. Matched keywords kontrolü
            keywords = item.get("matched_keywords")
            if not isinstance(keywords, list):
                raise DataValidationError("matched_keywords bir liste olmalıdır", field="matched_keywords", record_id=news_id)
            if len(keywords) != len(set(keywords)):
                raise DataValidationError("matched_keywords listesinde yinelenen anahtar kelime bulunamaz", field="matched_keywords", record_id=news_id)

            return True, None

        except DataValidationError as e:
            err_msg = str(e)
            logger.warning(f"⚠️ Veri doğrulama başarısız [{news_id}]: {err_msg}")
            if quarantine_on_failure:
                DataValidator.quarantine_record(
                    item=item,
                    record_type="news",
                    error_message=err_msg,
                    field=e.field
                )
            return False, err_msg
        except Exception as e:
            err_msg = f"Beklenmeyen doğrulama hatası: {str(e)}"
            logger.error(f"❌ Beklenmeyen hata [{news_id}]: {err_msg}")
            if quarantine_on_failure:
                DataValidator.quarantine_record(
                    item=item,
                    record_type="news",
                    error_message=err_msg
                )
            return False, err_msg

    @staticmethod
    def validate_quote_item(item: dict[str, Any], quarantine_on_failure: bool = True) -> tuple[bool, str | None]:
        """Quote v1.0 sözleşmesine göre fiyat kaydını doğrular.

        Döndürür: (is_valid: bool, error_message: str | None)
        """
        symbol = item.get("symbol")

        try:
            required_fields = ["schema_version", "symbol", "price", "currency", "as_of", "provider", "is_delayed"]
            for field in required_fields:
                if field not in item:
                    raise DataValidationError(f"Quote zorunlu alan eksik: '{field}'", field=field, record_id=symbol)

            if item["schema_version"] != "1.0":
                raise DataValidationError(f"Geçersiz quote schema_version: {item['schema_version']}", field="schema_version", record_id=symbol)

            # Sembol formatı
            if not isinstance(symbol, str) or not SYMBOL_REGEX.match(symbol):
                raise DataValidationError(f"Geçersiz quote sembolü: '{symbol}'", field="symbol", record_id=symbol)

            # Fiyat para formatı
            price = item.get("price")
            if not isinstance(price, str) or not MONEY_REGEX.match(price):
                raise DataValidationError(f"Geçersiz quote fiyat formatı: '{price}' (Örn: '125.50')", field="price", record_id=symbol)

            price_val = float(price)
            if price_val <= 0:
                raise DataValidationError(f"Quote fiyatı sıfır veya negatif olamaz: {price_val}", field="price", record_id=symbol)

            # Para birimi
            if item.get("currency") != "TRY":
                raise DataValidationError(f"Quote para birimi TRY olmalıdır: {item.get('currency')}", field="currency", record_id=symbol)

            # as_of saat dilimi
            as_of = item.get("as_of")
            if not isinstance(as_of, str):
                raise DataValidationError("as_of string olmalıdır", field="as_of", record_id=symbol)
            try:
                dt_as_of = datetime.fromisoformat(as_of)
                if dt_as_of.tzinfo is None:
                    raise DataValidationError("as_of saat dilimi içermelidir", field="as_of", record_id=symbol)
            except Exception as e:
                raise DataValidationError(f"as_of geçersiz formatta: {e}", field="as_of", record_id=symbol)

            # Provider
            provider = item.get("provider")
            if not isinstance(provider, str) or not provider.strip():
                raise DataValidationError("provider boş olamaz", field="provider", record_id=symbol)

            # is_delayed
            if not isinstance(item.get("is_delayed"), bool):
                raise DataValidationError("is_delayed boolean olmalıdır", field="is_delayed", record_id=symbol)

            return True, None

        except DataValidationError as e:
            err_msg = str(e)
            logger.warning(f"⚠️ Quote doğrulama başarısız [{symbol}]: {err_msg}")
            if quarantine_on_failure:
                DataValidator.quarantine_record(
                    item=item,
                    record_type="quote",
                    error_message=err_msg,
                    field=e.field
                )
            return False, err_msg
        except Exception as e:
            err_msg = f"Beklenmeyen quote hatası: {str(e)}"
            logger.error(f"❌ Beklenmeyen quote hatası [{symbol}]: {err_msg}")
            if quarantine_on_failure:
                DataValidator.quarantine_record(
                    item=item,
                    record_type="quote",
                    error_message=err_msg
                )
            return False, err_msg

    @staticmethod
    def quarantine_record(
        item: dict[str, Any],
        record_type: str,
        error_message: str,
        field: str | None = None
    ) -> None:
        """Hatalı veya sözleşmeye uymayan kaydı karantina dosyasına yazar."""
        quarantine_entry = {
            "record_type": record_type,
            "error": error_message,
            "field": field,
            "quarantined_at": datetime.now(timezone.utc).isoformat(),
            "raw_payload": item
        }

        records = []
        if QUARANTINE_FILE.exists():
            try:
                with open(QUARANTINE_FILE, "r", encoding="utf-8") as f:
                    records = json.load(f)
            except Exception:
                records = []

        records.append(quarantine_entry)

        try:
            with open(QUARANTINE_FILE, "w", encoding="utf-8") as f:
                json.dump(records, f, ensure_ascii=False, indent=2)
            logger.info(f"🛡️ Hatalı kayıt karantinaya alındı ({QUARANTINE_FILE.name})")
        except Exception as e:
            logger.error(f"❌ Karantina dosyasına yazılamadı: {e}")
