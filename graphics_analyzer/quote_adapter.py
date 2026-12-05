"""Quote adaptörü: graphics_analyzer fiyat verilerini Finance Expert Quote v1.0 sözleşmesine çevirir.

Sözleşme kuralları:
  - contracts/finance-v1.schema.json (#/$defs/Quote)
  - docs/veri-sozlesmeleri.md ("Quote, Wallet, TradeRequest, Trade")
"""

import re
from datetime import datetime, timezone
from decimal import Decimal
from typing import Any

SYMBOL_REGEX = re.compile(r"^[A-Z][A-Z0-9]{1,9}$")
MONEY_REGEX = re.compile(r"^(0|[1-9][0-9]*)\.[0-9]{2,6}$")


def clean_symbol(symbol: str) -> str:
    """Sağlayıcı uzantılarını temizleyip standart BIST sembolü döndürür (ör. 'THYAO.IS' -> 'THYAO')."""
    if not symbol:
        return ""
    sym = symbol.strip().upper()
    if sym.endswith(".IS"):
        sym = sym[:-3]
    return sym


def format_money(price: float | Decimal | int | str) -> str:
    """Fiyatı 2-6 ondalık basamaklı geçerli para formatına çevirir."""
    if isinstance(price, (int, float)):
        val = f"{price:.2f}"
    elif isinstance(price, Decimal):
        val = f"{price:.2f}"
    elif isinstance(price, str):
        val = price.strip().replace(",", ".")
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


def create_quote(
    symbol: str,
    price: float | Decimal | int | str,
    as_of: datetime | str | None = None,
    currency: str = "TRY",
    provider: str = "YFINANCE",
    is_delayed: bool = True,
) -> dict[str, Any]:
    """Sözleşmeye uygun Quote nesnesi üretir."""
    norm_symbol = clean_symbol(symbol)
    if not SYMBOL_REGEX.match(norm_symbol):
        raise ValueError(f"Sözleşmeye uymayan hisse sembolü: {symbol} -> {norm_symbol}")

    formatted_price = format_money(price)
    norm_provider = (provider or "YFINANCE").strip().upper()

    # Zaman damgası
    if as_of is None:
        as_of_str = datetime.now(timezone.utc).isoformat()
    elif isinstance(as_of, datetime):
        if as_of.tzinfo is None:
            as_of = as_of.replace(tzinfo=timezone.utc)
        as_of_str = as_of.isoformat()
    elif isinstance(as_of, str):
        as_of_str = as_of.strip()
    else:
        as_of_str = datetime.now(timezone.utc).isoformat()

    return {
        "schema_version": "1.0",
        "symbol": norm_symbol,
        "price": formatted_price,
        "currency": currency,
        "as_of": as_of_str,
        "provider": norm_provider,
        "is_delayed": is_delayed,
    }


def _timestamp_to_rfc3339(index_tarih) -> str:
    """DataFrame indeks tarihini UTC RFC 3339 metnine çevirir."""
    try:
        if hasattr(index_tarih, "to_pydatetime"):
            dt = index_tarih.to_pydatetime()
        else:
            dt = datetime.fromisoformat(str(index_tarih))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        else:
            dt = dt.astimezone(timezone.utc)
        return dt.isoformat()
    except Exception:
        return datetime.now(timezone.utc).isoformat()


def quote_from_dataframe(
    symbol: str,
    df,
    provider: str = "YFINANCE",
    is_delayed: bool = True,
) -> dict[str, Any]:
    """DataLoader çıktısı DataFrame'den son kapanış fiyatını alarak Quote üretir."""
    if df is None or len(df) == 0:
        raise ValueError(f"{symbol} için DataFrame boş")

    son_satir = df.iloc[-1]
    son_fiyat = float(son_satir["Close"])
    as_of_str = _timestamp_to_rfc3339(df.index[-1])

    return create_quote(
        symbol=symbol,
        price=son_fiyat,
        as_of=as_of_str,
        currency="TRY",
        provider=provider,
        is_delayed=is_delayed,
    )


def quotes_from_dataframe(
    symbol: str,
    df,
    provider: str = "YFINANCE",
    is_delayed: bool = True,
    limit: int | None = 30,
) -> list[dict[str, Any]]:
    """DataFrame satırlarından çok günlük fiyat geçmişi (Quote v1.0 listesi) üretir.

    Grafik çizimi için eski tarihten yeni tarihe doğru en fazla `limit` kayıt döner.
    """
    if df is None or len(df) == 0:
        raise ValueError(f"{symbol} için DataFrame boş")

    subset = df.tail(limit) if limit and limit > 0 else df
    quotes: list[dict[str, Any]] = []
    seen_timestamps: set[str] = set()

    for idx_ts, row in subset.iterrows():
        try:
            close_val = float(row["Close"])
            if close_val <= 0 or close_val != close_val:  # NaN veya <= 0
                continue
            as_of_str = _timestamp_to_rfc3339(idx_ts)
            if as_of_str in seen_timestamps:
                continue
            seen_timestamps.add(as_of_str)
            quotes.append(
                create_quote(
                    symbol=symbol,
                    price=close_val,
                    as_of=as_of_str,
                    currency="TRY",
                    provider=provider,
                    is_delayed=is_delayed,
                )
            )
        except Exception:
            continue

    return quotes
