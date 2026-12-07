"""Oturum yenileme (/api/v1/users/refresh) ve otomatik surum kontrolu (/api/v1/app/version) testleri.

Veritabani gerekmez; engine sahte (mock) nesnedir. CI'da calisir.
"""
import importlib.util
import sys
import types
from datetime import datetime, timezone, timedelta
from pathlib import Path
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parents[2]
database = types.ModuleType("database")
database.engine = MagicMock()
prior = sys.modules.get("database")
sys.modules["database"] = database
spec = importlib.util.spec_from_file_location("session_version_tested_backend", ROOT / "backend/main.py")
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
if prior is None:
    del sys.modules["database"]
else:
    sys.modules["database"] = prior


TEST_SECRET = "test-secret-key-at-least-32-characters-long"


@pytest.fixture
def client(monkeypatch):
    engine = MagicMock()
    monkeypatch.setattr(api, "engine", engine)
    monkeypatch.setenv("JWT_SECRET_KEY", TEST_SECRET)
    monkeypatch.setattr(api, "_APP_RELEASE_CACHE", None)
    connect_conn = engine.connect.return_value.__enter__.return_value
    begin_conn = engine.begin.return_value.__enter__.return_value
    with TestClient(api.app, raise_server_exceptions=False) as c:
        yield c, connect_conn, begin_conn


def _result(first=None):
    r = MagicMock()
    r.first.return_value = first
    r.mappings.return_value.first.return_value = first
    return r


def test_parse_github_release_version():
    assert api._parse_github_release_version("v1.2.1-build.4") == ("1.2.1", 4)
    assert api._parse_github_release_version("1.2.1+5") == ("1.2.1", 5)
    assert api._parse_github_release_version("1.2.0") == ("1.2.0", None)
    assert api._parse_github_release_version("") == (None, None)


def test_app_version_uses_newer_github_release(client, monkeypatch):
    c, _, _ = client
    monkeypatch.setattr(
        api,
        "_fetch_latest_github_release",
        lambda _repo: {
            "latest_version": "1.2.5",
            "build_number": 9,
            "apk_url": "https://example.com/app-release.apk",
            "release_notes": "Yeni surum notlari",
        },
    )
    res = c.get("/api/v1/app/version")
    assert res.status_code == 200
    body = res.json()
    assert body["latest_version"] == "1.2.5"
    assert body["build_number"] == 9
    assert body["apk_url"] == "https://example.com/app-release.apk"
    assert body["release_notes"] == "Yeni surum notlari"


def test_app_version_falls_back_when_github_unavailable(client, monkeypatch):
    c, _, _ = client
    monkeypatch.setattr(api, "_fetch_latest_github_release", lambda _repo: None)
    monkeypatch.setenv("APP_LATEST_VERSION", "1.2.1")
    monkeypatch.setenv("APP_LATEST_BUILD", "4")
    res = c.get("/api/v1/app/version")
    assert res.status_code == 200
    body = res.json()
    assert body["latest_version"] == "1.2.1"
    assert body["build_number"] == 4


def test_refresh_token_issues_fresh_tokens(client):
    c, connect_conn, begin_conn = client
    begin_conn.execute.side_effect = [
        _result(None),  # user_token_revocations
        _result({"revoked_at": None}),  # user_sessions check
        _result(None),  # last_seen_at update
    ]
    connect_conn.execute.return_value = _result((7,))  # user exists

    refresh = api.make_refresh_token(7, session_id="sid-123")
    res = c.post("/api/v1/users/refresh", json={"refresh_token": refresh})
    assert res.status_code == 200, res.text
    body = res.json()
    assert body["access_token"]
    assert body["refresh_token"]
    assert body["session_id"] == "sid-123"
    assert body["expires_in"] == api.JWT_EXPIRES_MINUTES * 60


def test_refresh_token_rejects_revoked_session(client):
    c, _, begin_conn = client
    revoked_time = datetime.now(timezone.utc).replace(tzinfo=None)
    begin_conn.execute.side_effect = [
        _result(None),  # user_token_revocations
        _result({"revoked_at": revoked_time}),  # revoked session
    ]
    refresh = api.make_refresh_token(7, session_id="sid-revoked")
    res = c.post("/api/v1/users/refresh", json={"refresh_token": refresh})
    assert res.status_code == 401


def test_refresh_token_rejects_logout_all_revocation(client):
    c, _, begin_conn = client
    future_rev = (datetime.now(timezone.utc) + timedelta(minutes=5)).replace(tzinfo=None)
    begin_conn.execute.return_value = _result({"revoked_before": future_rev})
    refresh = api.make_refresh_token(7, session_id="sid-old")
    res = c.post("/api/v1/users/refresh", json={"refresh_token": refresh})
    assert res.status_code == 401


def test_refresh_without_token_returns_401(client):
    c, _, _ = client
    res = c.post("/api/v1/users/refresh", json={})
    assert res.status_code == 401


def test_attach_quote_change_directions():
    from decimal import Decimal

    base = {"symbol": "THYAO", "price": "105.00"}
    up = api._attach_quote_change(base, Decimal("105.00"), Decimal("100.00"))
    assert up["direction"] == "up" and up["change_percent"] == "5.00"

    down = api._attach_quote_change(base, Decimal("95.00"), Decimal("100.00"))
    assert down["direction"] == "down" and down["change_percent"] == "-5.00"

    neutral = api._attach_quote_change(base, Decimal("100.00"), Decimal("100.00"))
    assert neutral["direction"] == "neutral" and neutral["change_percent"] == "0.00"

    no_prev = api._attach_quote_change(base, Decimal("100.00"), None)
    assert no_prev["direction"] == "neutral" and no_prev["previous_price"] is None


def test_trade_automation_validation():
    from decimal import Decimal
    from pydantic import ValidationError

    valid = api.TradeAutomationCreate(
        symbol="thyao",
        quantity=10,
        buy_price=Decimal("240.00"),
        sell_price=Decimal("265.00"),
        stop_loss_price=Decimal("225.00"),
        repeat_cycle=True,
    )
    assert valid.symbol == "THYAO"

    # En az bir fiyat zorunlu
    with pytest.raises(ValidationError):
        api.TradeAutomationCreate(symbol="THYAO", quantity=5)

    # Satim fiyati alim fiyatindan yuksek olmali
    with pytest.raises(ValidationError):
        api.TradeAutomationCreate(
            symbol="THYAO",
            quantity=5,
            buy_price=Decimal("250.00"),
            sell_price=Decimal("240.00"),
        )

    # Stop-loss alim fiyatindan dusuk olmali
    with pytest.raises(ValidationError):
        api.TradeAutomationCreate(
            symbol="THYAO",
            quantity=5,
            buy_price=Decimal("250.00"),
            stop_loss_price=Decimal("260.00"),
        )

    # Dongusel otomasyon icin hem alim hem satim gerekli
    with pytest.raises(ValidationError):
        api.TradeAutomationCreate(
            symbol="THYAO",
            quantity=5,
            buy_price=Decimal("240.00"),
            repeat_cycle=True,
        )
