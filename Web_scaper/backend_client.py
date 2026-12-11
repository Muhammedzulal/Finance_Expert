"""Backend istemcisi: News ve Quote verilerini backend internal API uçlarına aktarır.

Uçlar:
  - GET  /api/v1/stocks          (Aktif BIST sembol listesi)
  - POST /api/v1/internal/news   (Haber aktarımı)
  - POST /api/v1/internal/quotes (Fiyat/Quote aktarımı)
"""

from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import logging
import os
import re
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

logger = logging.getLogger("backend_client")
if not logger.handlers:
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("[%(asctime)s] [%(levelname)s] %(message)s"))
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)

PROJE_KOKU = Path(__file__).resolve().parents[1]

UNKNOWN_SYMBOL_PATTERNS = (
    re.compile(r"Kay[ıi]tl[ıi]\s+veya\s+aktif\s+olmayan\s+hisse\s*:\s*([A-Z0-9]+)", re.IGNORECASE),
    re.compile(r"unknown\s+symbol\s*:\s*([A-Z0-9]+)", re.IGNORECASE),
)


def _extract_unknown_symbol(error_message: str | None) -> str | None:
    """Backend 422 hata mesajından kayıtlı/aktif olmayan hisse sembolünü çıkarır."""
    if not error_message:
        return None
    for pat in UNKNOWN_SYMBOL_PATTERNS:
        m = pat.search(str(error_message))
        if m:
            return m.group(1).strip().upper()
    return None


def _ortam_yukle():
    """backend/.env, ai/.env veya .env.compose dosyalarından ayarları yükler."""
    olasi_dosyalar = [
        PROJE_KOKU / "backend" / ".env",
        PROJE_KOKU / "ai" / ".env",
        PROJE_KOKU / ".env.compose",
        PROJE_KOKU / ".env",
    ]
    for dosya in olasi_dosyalar:
        if dosya.exists():
            try:
                for line in dosya.read_text(encoding="utf-8").splitlines():
                    line = line.strip()
                    if line and not line.startswith("#") and "=" in line:
                        k, v = line.split("=", 1)
                        k = k.strip()
                        v = v.strip().strip('"').strip("'")
                        os.environ.setdefault(k, v)
            except Exception:
                pass


_ortam_yukle()


def _default_backend_url() -> str:
    """BACKEND_URL yoksa .env.compose içindeki HOST_BACKEND_PORT'u kullanır."""
    explicit = os.getenv("BACKEND_URL")
    if explicit and explicit.strip():
        return explicit.strip()
    host_port = os.getenv("HOST_BACKEND_PORT")
    if host_port and host_port.strip().isdigit():
        return f"http://127.0.0.1:{host_port.strip()}"
    return "http://127.0.0.1:8000"


class BackendClient:
    def __init__(
        self,
        base_url: str | None = None,
        api_key: str | None = None,
        timeout: int = 15,
    ):
        self.base_url = (base_url or _default_backend_url()).rstrip("/")
        self.api_key = api_key or os.getenv("INTERNAL_API_KEY") or ""
        self.timeout = timeout

    def _get(self, path: str) -> tuple[int, dict[str, Any] | None, str | None]:
        url = self.base_url + path
        headers = {"Accept": "application/json"}
        req = urllib.request.Request(url, headers=headers, method="GET")
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                status_code = resp.status
                body = resp.read().decode("utf-8")
                res_json = json.loads(body) if body else None
                return status_code, res_json, None
        except urllib.error.HTTPError as e:
            status_code = e.code
            err_body = e.read().decode("utf-8", "replace")
            return status_code, None, f"HTTP {status_code}: {err_body}"
        except urllib.error.URLError as e:
            return 0, None, f"Bağlantı hatası: {e.reason}"
        except Exception as e:
            return 0, None, f"Beklenmeyen hata: {str(e)}"

    def _post(self, path: str, payload: dict[str, Any]) -> tuple[int, dict[str, Any] | None, str | None]:
        url = self.base_url + path
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json",
            "X-API-Key": self.api_key,
        }

        req = urllib.request.Request(url, data=data, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                status_code = resp.status
                body = resp.read().decode("utf-8")
                res_json = json.loads(body) if body else None
                return status_code, res_json, None
        except urllib.error.HTTPError as e:
            status_code = e.code
            err_body = e.read().decode("utf-8", "replace")
            err_msg = err_body
            try:
                parsed = json.loads(err_body)
                detail = parsed.get("detail", err_body)
                err_msg = json.dumps(detail, ensure_ascii=False) if isinstance(detail, (list, dict)) else str(detail)
            except Exception:
                pass
            return status_code, None, f"HTTP {status_code}: {err_msg}"
        except urllib.error.URLError as e:
            return 0, None, f"Bağlantı hatası: {e.reason}"
        except Exception as e:
            return 0, None, f"Beklenmeyen hata: {str(e)}"

    def get_active_stocks(self) -> set[str] | None:
        """Backend'de kayıtlı ve aktif hisse sembollerinin kümesini döner; erişilemezse None."""
        code, resp, err = self._get("/api/v1/stocks")
        if code != 200 or not isinstance(resp, dict):
            logger.warning(f"⚠️ Aktif hisse listesi alınamadı ({err}); gönderim sırasında 422 fallback kullanılacak.")
            return None
        stocks = resp.get("stocks")
        if not isinstance(stocks, list):
            return None
        active = {
            str(s.get("symbol", "")).strip().upper()
            for s in stocks
            if isinstance(s, dict) and s.get("symbol") and s.get("is_active", True)
        }
        return active

    def _send_news_with_meta(
        self,
        news_item: dict[str, Any],
        active_symbols: set[str] | None = None,
        drop_unknown_symbols: bool = True,
    ) -> tuple[int, str, list[str]]:
        """Haberi gönderir; backend'de olmayan sembolleri ayıklayarak 422 durumunda tekrar dener."""
        payload = dict(news_item)
        original_symbols = list(payload.get("symbols") or [])
        dropped_symbols: list[str] = []
        news_id = payload.get("news_id")

        if active_symbols is not None and drop_unknown_symbols and original_symbols:
            kept = []
            for sym in original_symbols:
                if sym in active_symbols:
                    kept.append(sym)
                else:
                    dropped_symbols.append(sym)
            if dropped_symbols:
                payload["symbols"] = kept
                logger.warning(
                    f"⚠️ [{news_id}] Backend'de kayıtlı olmayan semboller atıldı: "
                    f"{', '.join(dropped_symbols)} (kalan: {kept})"
                )

        max_attempts = len(payload.get("symbols") or []) + 1
        last_code = 0
        last_err: str | None = None

        for _ in range(max_attempts):
            code, resp, err = self._post("/api/v1/internal/news", payload)
            last_code, last_err = code, err

            if code == 201:
                suffix = f" (atılan bilinmeyen semboller: {', '.join(dropped_symbols)})" if dropped_symbols else ""
                return 201, f"Yeni haber kaydedildi: {news_id}{suffix}", dropped_symbols
            if code == 200:
                suffix = f" (atılan bilinmeyen semboller: {', '.join(dropped_symbols)})" if dropped_symbols else ""
                return 200, f"Haber zaten kayıtlı (tekrar): {news_id}{suffix}", dropped_symbols

            if code == 422 and drop_unknown_symbols and payload.get("symbols"):
                unknown_sym = _extract_unknown_symbol(err)
                current_syms = list(payload.get("symbols") or [])
                if unknown_sym and unknown_sym in current_syms:
                    current_syms.remove(unknown_sym)
                    payload["symbols"] = current_syms
                    dropped_symbols.append(unknown_sym)
                    logger.warning(
                        f"⚠️ [{news_id}] {err} -> '{unknown_sym}' sembolü atılarak tekrar gönderiliyor."
                    )
                    continue

            logger.error(f"❌ Haber gönderim hatası [{news_id}]: {err or f'HTTP {code}'}")
            return code, err or f"HTTP {code}", dropped_symbols

        logger.error(f"❌ Haber gönderim hatası [{news_id}]: {last_err or f'HTTP {last_code}'}")
        return last_code, last_err or f"HTTP {last_code}", dropped_symbols

    def send_news(
        self,
        news_item: dict[str, Any],
        active_symbols: set[str] | None = None,
        drop_unknown_symbols: bool = True,
    ) -> tuple[int, str]:
        """Haber kaydını POST /api/v1/internal/news ile aktarır.

        Döndürür: (status_code, mesaj)
          - 201: Yeni haber başarıyla oluşturuldu.
          - 200: Haber zaten mevcut (tekrarlı gönderim önlendi).
          - Diğer: Hata kodu ve hata mesajı.
        """
        code, msg, _ = self._send_news_with_meta(
            news_item,
            active_symbols=active_symbols,
            drop_unknown_symbols=drop_unknown_symbols,
        )
        return code, msg

    def send_quote(self, quote_item: dict[str, Any]) -> tuple[int, str]:
        """Fiyat/Quote kaydını POST /api/v1/internal/quotes ile aktarır.

        Döndürür: (status_code, mesaj)
          - 201: Yeni fiyat kaydı başarıyla eklendi.
          - 200: Fiyat zaten mevcut (aynı tarih ve kaynak).
          - Diğer: Hata kodu ve hata mesajı.
        """
        code, resp, err = self._post("/api/v1/internal/quotes", quote_item)
        sym = quote_item.get("symbol")
        pr = quote_item.get("price")
        if code == 201:
            return 201, f"Fiyat kaydedildi ({sym}: {pr} TRY)"
        elif code == 200:
            return 200, f"Fiyat zaten mevcut ({sym}: {pr} TRY)"
        else:
            logger.error(f"❌ Fiyat gönderim hatası [{sym}]: {err or f'HTTP {code}'}")
            return code, err or f"HTTP {code}"

    def send_news_batch(
        self,
        news_items: list[dict[str, Any]],
        active_symbols: set[str] | None = None,
        drop_unknown_symbols: bool = True,
    ) -> dict[str, Any]:
        """Haber listesini topluca aktarır ve istatistik döner."""
        stats: dict[str, Any] = {
            "total": len(news_items),
            "created": 0,
            "duplicate": 0,
            "failed": 0,
            "dropped_symbols_count": 0,
            "details": [],
        }
        for item in news_items:
            code, msg, dropped = self._send_news_with_meta(
                item,
                active_symbols=active_symbols,
                drop_unknown_symbols=drop_unknown_symbols,
            )
            news_id = item.get("news_id")
            if dropped:
                stats["dropped_symbols_count"] += len(dropped)
            detail_entry: dict[str, Any] = {"news_id": news_id, "code": code}
            if dropped:
                detail_entry["dropped_symbols"] = dropped
            if code == 201:
                stats["created"] += 1
                detail_entry["status"] = "created"
            elif code == 200:
                stats["duplicate"] += 1
                detail_entry["status"] = "duplicate"
            else:
                stats["failed"] += 1
                detail_entry["status"] = "failed"
                detail_entry["error"] = msg
            stats["details"].append(detail_entry)
        return stats

    def send_quotes_batch(
        self,
        quote_items: list[dict[str, Any]],
        active_symbols: set[str] | None = None,
        max_workers: int = 8,
    ) -> dict[str, Any]:
        """Fiyat listesini paralel olarak topluca aktarır ve istatistik döner."""
        stats: dict[str, Any] = {
            "total": len(quote_items),
            "created": 0,
            "duplicate": 0,
            "failed": 0,
            "skipped_unknown": 0,
            "details": [],
        }
        to_send: list[dict[str, Any]] = []
        for item in quote_items:
            sym = item.get("symbol")
            if active_symbols is not None and sym not in active_symbols:
                stats["skipped_unknown"] += 1
                stats["details"].append({
                    "symbol": sym,
                    "status": "skipped_unknown",
                    "code": 0,
                    "error": f"Backend'de kayıtlı veya aktif olmayan hisse: {sym}",
                })
                continue
            to_send.append(item)

        if not to_send:
            return stats

        workers = max(1, min(max_workers, len(to_send)))
        with ThreadPoolExecutor(max_workers=workers) as pool:
            futures = {pool.submit(self.send_quote, item): item for item in to_send}
            for fut in as_completed(futures):
                item = futures[fut]
                sym = item.get("symbol")
                try:
                    code, msg = fut.result()
                except Exception as exc:
                    code, msg = 0, str(exc)
                if code == 201:
                    stats["created"] += 1
                    stats["details"].append({"symbol": sym, "status": "created", "code": code})
                elif code == 200:
                    stats["duplicate"] += 1
                    stats["details"].append({"symbol": sym, "status": "duplicate", "code": code})
                else:
                    stats["failed"] += 1
                    stats["details"].append({"symbol": sym, "status": "failed", "code": code, "error": msg})
        return stats
