"""Sanal cuzdanlarin veritabani tutarlilik denetimi (salt okunur).

Her cuzdanin islemleri (trades) kayit sirasiyla bastan yeniden oynatilir ve
backend'in kullandigi formullerle beklenen degerler hesaplanir:

  - nakit bakiye        = 100.000,00 - alislar + satislar
  - gerceklesen K/Z     = satislardaki (fiyat - ortalama maliyet) * adet toplami
  - pozisyonlar         = hisse basina adet ve agirlikli ortalama maliyet
  - islem satirlari     = tutar = fiyat * adet, alista K/Z = 0

Sonuc wallets, positions ve trades tablolarindaki degerlerle karsilastirilir.
Hicbir sey yazmaz; tutarli tek bir anlik goruntu (consistent snapshot) okur.

Kullanim:
  python tools/check_wallet_consistency.py                 # tum cuzdanlar
  python tools/check_wallet_consistency.py --wallet 3      # tek cuzdan

Baglanti bilgisi ortam degiskenlerinden okunur (backend/.env ile ayni adlar):
  DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD

Cikis kodu: 0 = tutarli, 1 = tutarsizlik bulundu, 2 = baglanti/okuma hatasi.
"""

import argparse
import os
import sys
from dataclasses import dataclass, field
from decimal import Decimal, ROUND_HALF_UP

INITIAL_CASH = Decimal("100000.00")
MONEY_STEP = Decimal("0.01")
COST_STEP = Decimal("0.000001")


def money_round(value: Decimal) -> Decimal:
    return value.quantize(MONEY_STEP, rounding=ROUND_HALF_UP)


def cost_round(value: Decimal) -> Decimal:
    return value.quantize(COST_STEP, rounding=ROUND_HALF_UP)


def _dec(value) -> Decimal:
    return Decimal(str(value))


@dataclass
class WalletReport:
    wallet_id: int
    trade_count: int = 0
    problems: list = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return not self.problems


def audit_wallet(wallet, trades, positions, initial_cash: Decimal = INITIAL_CASH) -> WalletReport:
    """Tek cuzdani denetler. Veritabanina dokunmaz; saf fonksiyondur.

    wallet:    {"wallet_id", "cash_balance", "realized_pnl"}
    trades:    trade_id sirasiyla {"trade_id", "symbol", "side", "quantity",
               "price", "total_amount", "realized_pnl"}
    positions: {"symbol", "quantity", "average_cost"}
    """
    report = WalletReport(wallet_id=int(wallet["wallet_id"]), trade_count=len(trades))
    add = report.problems.append

    cash = _dec(initial_cash)
    total_realized = Decimal("0.00")
    book = {}  # symbol -> [adet, ortalama maliyet]

    for t in trades:
        tid = t["trade_id"]
        side = str(t["side"]).upper()
        qty = int(t["quantity"])
        price = _dec(t["price"])
        gross = money_round(price * qty)
        stored_gross = _dec(t["total_amount"])
        stored_realized = _dec(t["realized_pnl"])

        if stored_gross != gross:
            add(f"trade:{tid} tutar {stored_gross} kayitli, {gross} olmali (fiyat x adet)")

        old_qty, old_avg = book.get(t["symbol"], (0, Decimal("0")))
        if side == "BUY":
            if stored_realized != 0:
                add(f"trade:{tid} alis isleminde gerceklesen K/Z {stored_realized}, 0 olmali")
            new_qty = old_qty + qty
            book[t["symbol"]] = (new_qty, cost_round((old_avg * old_qty + price * qty) / Decimal(new_qty)))
            cash = money_round(cash - gross)
        elif side == "SELL":
            if qty > old_qty:
                add(f"trade:{tid} {t['symbol']} icin {old_qty} adet varken {qty} adet satilmis")
            realized = money_round(Decimal(qty) * (price - old_avg))
            if stored_realized != realized:
                add(f"trade:{tid} gerceklesen K/Z {stored_realized} kayitli, {realized} olmali")
            remain = old_qty - qty
            if remain > 0:
                book[t["symbol"]] = (remain, old_avg)
            else:
                book.pop(t["symbol"], None)
            cash = money_round(cash + gross)
            total_realized = money_round(total_realized + realized)
        else:
            add(f"trade:{tid} bilinmeyen islem yonu: {t['side']}")

        if cash < 0:
            add(f"trade:{tid} sonrasinda nakit eksiye dusuyor ({cash})")

    if _dec(wallet["cash_balance"]) != cash:
        add(f"nakit bakiye {_dec(wallet['cash_balance'])} kayitli, islemlere gore {cash} olmali")
    if _dec(wallet["realized_pnl"]) != total_realized:
        add(f"gerceklesen K/Z {_dec(wallet['realized_pnl'])} kayitli, islemlere gore {total_realized} olmali")

    stored = {}
    for p in positions:
        if p["symbol"] in stored:
            add(f"{p['symbol']} icin birden fazla pozisyon satiri var")
        stored[p["symbol"]] = (int(p["quantity"]), _dec(p["average_cost"]))

    for symbol in sorted(set(stored) | set(book)):
        expected = book.get(symbol)
        actual = stored.get(symbol)
        if expected is None:
            add(f"{symbol} pozisyonu kayitli ({actual[0]} adet) ama islemlere gore olmamali")
        elif actual is None:
            add(f"{symbol} pozisyonu eksik: islemlere gore {expected[0]} adet olmali")
        else:
            if actual[0] != expected[0]:
                add(f"{symbol} adedi {actual[0]} kayitli, {expected[0]} olmali")
            if actual[1] != expected[1]:
                add(f"{symbol} ortalama maliyeti {actual[1]} kayitli, {expected[1]} olmali")

    return report


def load_and_audit(connection, wallet_id=None):
    """Tek bir tutarli anlik goruntu icinde okur ve denetler."""
    with connection.cursor() as cur:
        cur.execute("START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY")
        try:
            if wallet_id is None:
                cur.execute("SELECT wallet_id, cash_balance, realized_pnl FROM wallets ORDER BY wallet_id")
            else:
                cur.execute(
                    "SELECT wallet_id, cash_balance, realized_pnl FROM wallets WHERE wallet_id = %s",
                    (wallet_id,),
                )
            wallets = cur.fetchall()
            reports = []
            for w in wallets:
                cur.execute(
                    """SELECT trade_id, symbol, side, quantity, price, total_amount, realized_pnl
                       FROM trades WHERE wallet_id = %s ORDER BY trade_id""",
                    (w["wallet_id"],),
                )
                trades = cur.fetchall()
                cur.execute(
                    "SELECT symbol, quantity, average_cost FROM positions WHERE wallet_id = %s",
                    (w["wallet_id"],),
                )
                positions = cur.fetchall()
                reports.append(audit_wallet(w, trades, positions))
        finally:
            cur.execute("COMMIT")
    return reports


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Sanal cuzdan tutarlilik denetimi (salt okunur)")
    parser.add_argument("--wallet", type=int, help="Yalnizca bu cuzdani denetle (sayisal kimlik)")
    args = parser.parse_args(argv)

    try:
        import pymysql
        connection = pymysql.connect(
            host=os.getenv("DB_HOST", "127.0.0.1"),
            port=int(os.getenv("DB_PORT", "3306")),
            user=os.getenv("DB_USER", ""),
            password=os.getenv("DB_PASSWORD", ""),
            database=os.getenv("DB_NAME", "finance_expert"),
            cursorclass=pymysql.cursors.DictCursor,
        )
    except Exception as exc:  # baglanti ayrintisi ekrana sifre dokmez
        print(f"Veritabanina baglanilamadi: {type(exc).__name__}", file=sys.stderr)
        return 2

    try:
        reports = load_and_audit(connection, args.wallet)
    except Exception as exc:
        print(f"Veriler okunamadi: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 2
    finally:
        connection.close()

    bad = [r for r in reports if not r.ok]
    for r in bad:
        print(f"wallet:{r.wallet_id} ({r.trade_count} islem) TUTARSIZ")
        for problem in r.problems:
            print(f"  - {problem}")
    print(f"{len(reports)} cuzdan denetlendi, {len(bad)} tutarsiz.")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
