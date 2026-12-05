"""Hata yanitlari: her hata {"detail", "code"} bicimindedir.

Veritabani gerekmez; engine sahte (mock) nesnedir. CI'da calisir.
"""
import importlib.util
import sys
import types
from pathlib import Path
from unittest.mock import MagicMock
from uuid import uuid4

import pytest
from fastapi.responses import JSONResponse
from fastapi.testclient import TestClient
from sqlalchemy.exc import IntegrityError, OperationalError, SQLAlchemyError

ROOT = Path(__file__).resolve().parents[2]
database = types.ModuleType("database")
database.engine = MagicMock()
prior = sys.modules.get("database")
sys.modules["database"] = database
spec = importlib.util.spec_from_file_location("error_tested_backend", ROOT / "backend/main.py")
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
if prior is None:
    del sys.modules["database"]
else:
    sys.modules["database"] = prior


@pytest.fixture
def client(monkeypatch):
    engine = MagicMock()
    monkeypatch.setattr(api, "engine", engine)
    monkeypatch.setattr(api.time, "sleep", lambda _s: None)
    connection = engine.connect.return_value.__enter__.return_value
    api.app.dependency_overrides[api.current_user_id] = lambda: 7
    with TestClient(api.app, raise_server_exceptions=False) as c:
        yield c, connection
    api.app.dependency_overrides.clear()


def found(first=None):
    r = MagicMock()
    r.first.return_value = first
    r.mappings.return_value.first.return_value = first
    return r


def trade_body(**overrides):
    body = {
        "schema_version": "1.0",
        "symbol": "THYAO",
        "side": "buy",
        "quantity": 1,
        "idempotency_key": str(uuid4()),
    }
    body.update(overrides)
    return body


def assert_error(response, status, code):
    assert response.status_code == status, response.text
    body = response.json()
    assert set(body) == {"detail", "code"}, body
    assert body["code"] == code, body
    return body


# ---------------- Cuzdan kimligi ve sahiplik ----------------

@pytest.mark.parametrize("path", ["", "/trades", "/valuation"])
def test_invalid_wallet_id_get(client, path):
    c, _ = client
    body = assert_error(c.get("/api/v1/wallets/1abc" + path), 400, "INVALID_WALLET_ID")
    assert body["detail"] == "Gecersiz cuzdan kimligi. Ornek: wallet:1"


def test_invalid_wallet_id_trade(client):
    c, _ = client
    body = assert_error(c.post("/api/v1/wallets/wallet:0/trades", json=trade_body()), 400, "INVALID_WALLET_ID")
    assert body["detail"] == "Gecersiz cuzdan kimligi. Ornek: wallet:1", "Tum uclarda ayni mesaj"


@pytest.mark.parametrize("path", ["", "/trades", "/valuation"])
def test_wallet_not_found(client, path):
    c, connection = client
    connection.execute.return_value = found(None)
    body = assert_error(c.get("/api/v1/wallets/wallet:9" + path), 404, "WALLET_NOT_FOUND")
    assert body["detail"] == "Cuzdan bulunamadi"


@pytest.mark.parametrize("path", ["", "/trades", "/valuation"])
def test_unauthorized_has_code(path):
    with TestClient(api.app) as c:
        assert_error(c.get("/api/v1/wallets/wallet:1" + path), 401, "UNAUTHORIZED")


# ---------------- Fiyat gecmisi ----------------

def test_history_invalid_symbol(client):
    c, _ = client
    assert_error(c.get("/api/v1/stocks/thyao/history"), 422, "INVALID_SYMBOL")


def test_history_stock_not_found(client):
    c, connection = client
    connection.execute.return_value = found(None)
    assert_error(c.get("/api/v1/stocks/ZZZZ/history"), 404, "STOCK_NOT_FOUND")


def test_validation_error_keeps_fastapi_detail(client):
    c, _ = client
    body = assert_error(c.get("/api/v1/stocks/THYAO/history?limit=0"), 422, "VALIDATION_ERROR")
    assert isinstance(body["detail"], list) and body["detail"][0]["loc"] == ["query", "limit"]


# ---------------- Veritabani ve beklenmeyen hatalar ----------------

@pytest.mark.parametrize("path", [
    "/api/v1/stocks/THYAO/history",
    "/api/v1/wallets/wallet:1",
    "/api/v1/wallets/wallet:1/trades",
    "/api/v1/wallets/wallet:1/valuation",
])
def test_database_unavailable(client, path):
    c, connection = client
    connection.execute.side_effect = SQLAlchemyError("gizli sql ayrintisi")
    response = c.get(path)
    assert_error(response, 503, "DATABASE_UNAVAILABLE")
    assert "gizli" not in response.text


def test_unexpected_error_is_json_and_hides_details(client):
    c, connection = client
    connection.execute.side_effect = RuntimeError("gizli yigin izi")
    response = c.get("/api/v1/stocks/THYAO/history")
    body = assert_error(response, 500, "INTERNAL_ERROR")
    assert body["detail"] == "Beklenmeyen sunucu hatasi"
    assert "gizli" not in response.text


def test_unknown_route(client):
    c, _ = client
    assert_error(c.get("/api/v1/olmayan-yol"), 404, "NOT_FOUND")


# ---------------- Al/sat istegi ----------------

def test_trade_quantity_upper_bound(client):
    c, _ = client
    over = api.MAX_TRADE_QUANTITY + 1
    assert_error(c.post("/api/v1/wallets/wallet:1/trades", json=trade_body(quantity=over)), 422, "VALIDATION_ERROR")


def test_trade_extra_field_rejected(client):
    c, _ = client
    assert_error(c.post("/api/v1/wallets/wallet:1/trades", json=trade_body(price="1.00")), 422, "VALIDATION_ERROR")


@pytest.mark.parametrize("detail,code", [
    ("INSUFFICIENT_FUNDS", "INSUFFICIENT_FUNDS"),
    ("STALE_QUOTE: Fiyat bulunamadi", "STALE_QUOTE"),
    ("IDEMPOTENCY_CONFLICT", "IDEMPOTENCY_CONFLICT"),
])
def test_trade_business_errors_keep_detail(client, monkeypatch, detail, code):
    """Mobil 'detail' metnine bakiyor; metin degismemeli, kod eklenmeli."""
    c, _ = client

    def fail(*_args):
        raise api.HTTPException(status_code=409, detail=detail)

    monkeypatch.setattr(api, "run_trade_transaction", fail)
    body = assert_error(c.post("/api/v1/wallets/wallet:1/trades", json=trade_body()), 409, code)
    assert body["detail"] == detail


# ---------------- Kilitlenmede tekrar deneme ----------------

def mysql_error(cls, errno):
    return cls("INSERT ...", {}, Exception(errno, "mysql mesaji"))


@pytest.mark.parametrize("errno", [1213, 1205, 1062])
def test_trade_retries_transient_errors(client, monkeypatch, errno):
    c, _ = client
    calls = []
    cls = IntegrityError if errno == 1062 else OperationalError

    def flaky(*_args):
        calls.append(1)
        if len(calls) < 3:
            raise mysql_error(cls, errno)
        return JSONResponse(status_code=201, content={"ok": True})

    monkeypatch.setattr(api, "run_trade_transaction", flaky)
    response = c.post("/api/v1/wallets/wallet:1/trades", json=trade_body())
    assert response.status_code == 201 and len(calls) == 3


def test_trade_gives_up_after_three_attempts(client, monkeypatch):
    c, _ = client
    calls = []

    def always_deadlock(*_args):
        calls.append(1)
        raise mysql_error(OperationalError, 1213)

    monkeypatch.setattr(api, "run_trade_transaction", always_deadlock)
    assert_error(c.post("/api/v1/wallets/wallet:1/trades", json=trade_body()), 503, "DATABASE_UNAVAILABLE")
    assert len(calls) == api.TRADE_TRANSACTION_ATTEMPTS == 3


def test_trade_does_not_retry_permanent_integrity_error(client, monkeypatch):
    c, _ = client
    calls = []

    def fk_error(*_args):
        calls.append(1)
        raise mysql_error(IntegrityError, 1452)  # yabanci anahtar hatasi

    monkeypatch.setattr(api, "run_trade_transaction", fk_error)
    assert_error(c.post("/api/v1/wallets/wallet:1/trades", json=trade_body()), 409, "TRADE_CONFLICT")
    assert len(calls) == 1
