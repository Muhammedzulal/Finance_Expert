"""tools/check_wallet_consistency.py denetim mantiginin testleri (veritabani gerekmez)."""
import importlib.util
from decimal import Decimal
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("wallet_audit", ROOT / "tools/check_wallet_consistency.py")
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)

D = Decimal


def trades():
    # Uctan uca testteki senaryo: elle hesaplanmis degerler.
    return [
        dict(trade_id=1, symbol="THYAO", side="BUY", quantity=10, price=D("312.750000"),
             total_amount=D("3127.50"), realized_pnl=D("0.00")),
        dict(trade_id=2, symbol="THYAO", side="BUY", quantity=5, price=D("320.100000"),
             total_amount=D("1600.50"), realized_pnl=D("0.00")),
        dict(trade_id=3, symbol="THYAO", side="SELL", quantity=6, price=D("330.550000"),
             total_amount=D("1983.30"), realized_pnl=D("92.10")),
    ]


def wallet(cash="97255.30", pnl="92.10"):
    return dict(wallet_id=1, cash_balance=D(cash), realized_pnl=D(pnl))


def positions(qty=9, avg="315.200000"):
    return [dict(symbol="THYAO", quantity=qty, average_cost=D(avg))]


def test_consistent_wallet():
    report = audit.audit_wallet(wallet(), trades(), positions())
    assert report.ok, report.problems
    assert report.trade_count == 3


def test_new_wallet_without_trades():
    assert audit.audit_wallet(wallet("100000.00", "0.00"), [], []).ok


def test_fully_sold_position_must_be_deleted():
    t = trades() + [dict(trade_id=4, symbol="THYAO", side="SELL", quantity=9, price=D("310.000000"),
                         total_amount=D("2790.00"), realized_pnl=D("-46.80"))]
    assert audit.audit_wallet(wallet("100045.30", "45.30"), t, []).ok
    leftover = audit.audit_wallet(wallet("100045.30", "45.30"), t, positions(qty=0))
    assert any("olmamali" in p for p in leftover.problems)


@pytest.mark.parametrize("kwargs,expected", [
    (dict(w=wallet(cash="97255.31")), "nakit bakiye"),
    (dict(w=wallet(pnl="92.11")), "gerceklesen K/Z"),
    (dict(p=positions(qty=10)), "adedi"),
    (dict(p=positions(avg="315.210000")), "ortalama maliyeti"),
    (dict(p=[]), "pozisyonu eksik"),
    (dict(p=positions() + [dict(symbol="GARAN", quantity=1, average_cost=D("1"))]), "olmamali"),
])
def test_detects_tampering(kwargs, expected):
    report = audit.audit_wallet(kwargs.get("w", wallet()), trades(), kwargs.get("p", positions()))
    assert not report.ok
    assert any(expected in p for p in report.problems), report.problems


def test_detects_wrong_trade_rows():
    t = trades()
    t[0]["total_amount"] = D("3127.49")
    t[1]["realized_pnl"] = D("5.00")
    t[2]["realized_pnl"] = D("90.00")
    problems = " | ".join(audit.audit_wallet(wallet(), t, positions()).problems)
    assert "trade:1 tutar" in problems
    assert "trade:2 alis" in problems
    assert "trade:3 gerceklesen" in problems


def test_detects_oversell_and_negative_cash():
    t = [dict(trade_id=1, symbol="THYAO", side="SELL", quantity=1, price=D("10"),
              total_amount=D("10.00"), realized_pnl=D("10.00")),
         dict(trade_id=2, symbol="THYAO", side="BUY", quantity=1000, price=D("200"),
              total_amount=D("200000.00"), realized_pnl=D("0.00"))]
    problems = " | ".join(audit.audit_wallet(wallet(), t, positions()).problems)
    assert "0 adet varken 1 adet satilmis" in problems
    assert "nakit eksiye" in problems
