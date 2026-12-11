import os
import sys
import json
import logging
import time
import base64
import binascii
import re
import secrets

from datetime import datetime, timezone, timedelta
from decimal import Decimal, ROUND_HALF_UP
from urllib.parse import urlparse
from urllib.request import Request as UrlRequest, urlopen
from urllib.error import URLError
from typing import Literal
from pathlib import Path
from uuid import UUID

import jwt
from jwt import InvalidTokenError
from pwdlib import PasswordHash
from dotenv import load_dotenv

from fastapi import FastAPI, HTTPException, Header, Query, Depends, Request
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator, EmailStr

from sqlalchemy import text
from sqlalchemy.exc import SQLAlchemyError, IntegrityError, OperationalError

load_dotenv(Path(__file__).resolve().parent / ".env")
from database import engine


# ==================================================
# FINANCE EXPERT API
# ==================================================

app = FastAPI(
    title="Finance Expert API",
    description="Finance Expert mobil uygulamasinin REST API servisi",
    version="1.0.0"
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)


# ==================================================
# HATA YANITLARI
# Tum hata yanitlari ayni bicimdedir:
#   {"detail": <mesaj veya dogrulama listesi>, "code": "<SABIT_KOD>"}
# "detail" eskisiyle birebir aynidir (mobil ve botlar ona bakiyor);
# "code" istemcinin metne bakmadan karar verebilmesi icin eklenmistir.
# Kod listesi: docs/api-cuzdan-islem.md
# ==================================================

logger = logging.getLogger("finance_expert.api")

# "STALE_QUOTE: Fiyat bulunamadi" gibi mesajlarin basindaki kod.
ERROR_CODE_PREFIX = re.compile(r"^([A-Z][A-Z0-9_]+)(?::|$)")

DEFAULT_ERROR_CODES = {
    400: "BAD_REQUEST",
    401: "UNAUTHORIZED",
    403: "FORBIDDEN",
    404: "NOT_FOUND",
    405: "METHOD_NOT_ALLOWED",
    409: "CONFLICT",
    422: "VALIDATION_ERROR",
    500: "INTERNAL_ERROR",
    503: "SERVICE_UNAVAILABLE",
}


class ApiError(HTTPException):
    """Sabit hata kodu tasiyan HTTPException."""

    def __init__(self, status_code: int, code: str, detail: str, headers=None):
        super().__init__(status_code=status_code, detail=detail, headers=headers)
        self.code = code


def error_code_for(exc) -> str:
    code = getattr(exc, "code", None)
    if code:
        return code
    if isinstance(exc.detail, str):
        match = ERROR_CODE_PREFIX.match(exc.detail)
        if match:
            return match.group(1)
    return DEFAULT_ERROR_CODES.get(exc.status_code, "ERROR")


@app.exception_handler(StarletteHTTPException)
async def http_error_handler(request: Request, exc: StarletteHTTPException):
    return JSONResponse(
        status_code=exc.status_code,
        content={"detail": exc.detail, "code": error_code_for(exc)},
        headers=getattr(exc, "headers", None),
    )


@app.exception_handler(RequestValidationError)
async def validation_error_handler(request: Request, exc: RequestValidationError):
    # FastAPI'nin varsayilan 422 govdesi korunur, yalnizca kod eklenir.
    return JSONResponse(
        status_code=422,
        content={"detail": jsonable_encoder(exc.errors()), "code": "VALIDATION_ERROR"},
    )


@app.exception_handler(Exception)
async def unexpected_error_handler(request: Request, exc: Exception):
    # Ic hata ayrintisi (SQL, yigin izi) istemciye gitmez, sadece loga yazilir.
    logger.exception("Beklenmeyen hata: %s %s", request.method, request.url.path)
    return JSONResponse(
        status_code=500,
        content={"detail": "Beklenmeyen sunucu hatasi", "code": "INTERNAL_ERROR"},
    )


# ==================================================
# YARDIMCI FONKSIYONLAR
# ==================================================

# MySQL'den gelen UTC tarihlerini JSON formatina cevirir.
def format_datetime(value):
    if value is None:
        return None

    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    else:
        value = value.astimezone(timezone.utc)

    return value.isoformat(
        timespec="microseconds"
    ).replace("+00:00", "Z")


# Gelen tarihleri MySQL icin UTC'ye cevirir.
def to_mysql_datetime(value):
    if value is None:
        return None

    return value.astimezone(
        timezone.utc
    ).replace(tzinfo=None)


# Haber listeleme icin sayfalama bilgisi olusturur.
def create_cursor(fetched_at, news_id):
    data = {
        "fetched_at": fetched_at.isoformat(),
        "news_id": news_id
    }

    return base64.urlsafe_b64encode(
        json.dumps(data).encode("utf-8")
    ).decode("utf-8")


# Sayfalama bilgisini cozer.
def decode_cursor(cursor):
    try:
        data = json.loads(
            base64.urlsafe_b64decode(
                cursor.encode("utf-8")
            )
        )

        fetched_at = datetime.fromisoformat(
            data["fetched_at"]
        )

        news_id = data["news_id"]

        if fetched_at.tzinfo is not None:
            raise ValueError()

        if not isinstance(news_id, str) or not news_id:
            raise ValueError()

        return fetched_at, news_id

    except (
        ValueError,
        KeyError,
        TypeError,
        UnicodeDecodeError,
        binascii.Error
    ):
        raise HTTPException(
            status_code=400,
            detail="Gecersiz sayfalama bilgisi"
        )


# Servis API anahtarini kontrol eder.
def check_internal_api_key(api_key):
    expected_key = os.getenv("INTERNAL_API_KEY")

    if not expected_key:
        raise HTTPException(
            status_code=503,
            detail="Servis kimlik dogrulamasi yapilandirilmamis"
        )

    if not api_key or not secrets.compare_digest(
        api_key,
        expected_key
    ):
        raise HTTPException(
            status_code=401,
            detail="Gecersiz servis API anahtari"
        )


# Bir habere ait hisse kodlarini getirir.
def get_news_symbols(connection, news_id):
    result = connection.execute(
        text("""
            SELECT symbol
            FROM news_stocks
            WHERE news_id = :news_id
            ORDER BY symbol
        """),
        {
            "news_id": news_id
        }
    )

    return [row[0] for row in result]


# Veritabanindaki haberi ortak JSON formatina cevirir.
def serialize_news(row, symbols):
    keywords = row["matched_keywords"]

    if isinstance(keywords, str):
        keywords = json.loads(keywords)

    return {
        "schema_version": "1.0",
        "news_id": row["news_id"],
        "source": row["source"],
        "source_id": row["source_id"],
        "title": row["title"],
        "summary": row["summary"],
        "url": row["url"],
        "published_at": format_datetime(
            row["published_at"]
        ),
        "fetched_at": format_datetime(
            row["fetched_at"]
        ),
        "symbols": symbols,
        "matched_keywords": keywords,
        "disclosure_type": row["disclosure_type"]
    }


# Veritabanindaki analiz etkilerini JSON'a cevirir.
def get_analysis_impacts(connection, analysis_id):
    rows = connection.execute(
        text("""
            SELECT
                symbol,
                direction,
                confidence,
                reason
            FROM analysis_impacts
            WHERE analysis_id = :analysis_id
            ORDER BY symbol
        """),
        {
            "analysis_id": analysis_id
        }
    ).mappings().all()

    return [
        {
            "symbol": row["symbol"],
            "direction": row["direction"],
            "confidence": float(row["confidence"]),
            "reason": row["reason"]
        }
        for row in rows
    ]


# Analizi GitHub'daki Analysis v1.0 formatina cevirir.
def serialize_analysis(row, impacts):
    return {
        "schema_version": row["schema_version"],
        "analysis_id": row["analysis_id"],
        "news_id": row["news_id"],
        "model": row["model"],
        "prompt_version": row["prompt_version"],
        "created_at": format_datetime(
            row["created_at"]
        ),
        "summary": row["summary"],
        "impacts": impacts,
        **({"disclaimer": row["disclaimer"]} if row["schema_version"] == "1.1" else {})
    }


# ==================================================
# HABER VERI MODELI
# ==================================================

class NewsCreate(BaseModel):

    model_config = ConfigDict(extra="forbid")

    schema_version: Literal["1.0"]

    news_id: str = Field(
        min_length=1,
        max_length=191
    )

    source: Literal[
        "KAP",
        "BLOOMBERG_HT",
        "MYNET",
        "AA",
        "INVESTING"
    ]

    source_id: str | None

    title: str = Field(min_length=1)

    summary: str | None

    url: str

    published_at: datetime | None

    fetched_at: datetime

    symbols: list[str]

    matched_keywords: list[str]

    disclosure_type: str | None

    @field_validator("title")
    @classmethod
    def validate_title(cls, value):
        if not value.strip():
            raise ValueError("Haber basligi bos olamaz")

        return value

    @field_validator("url")
    @classmethod
    def validate_url(cls, value):
        parsed = urlparse(value)

        if parsed.scheme != "https" or not parsed.hostname:
            raise ValueError("Haber adresi HTTPS olmali")

        return value

    @field_validator("published_at", "fetched_at")
    @classmethod
    def validate_datetime(cls, value):
        if value is not None:
            if value.tzinfo is None or value.utcoffset() is None:
                raise ValueError("Tarih saat dilimi icermeli")

        return value

    @field_validator("symbols")
    @classmethod
    def validate_symbols(cls, symbols):

        if len(symbols) != len(set(symbols)):
            raise ValueError("Tekrarlanan hisse kodu var")

        for symbol in symbols:
            if not re.fullmatch(r"[A-Z0-9]{1,15}", symbol):
                raise ValueError("Gecersiz hisse kodu")

        return symbols


# ==================================================
# AI ANALIZ VERI MODELLERI
# ==================================================

# Kutay'in AI kodunun urettigi her hisse etkisi.
class AnalysisImpactCreate(BaseModel):

    model_config = ConfigDict(extra="forbid")

    symbol: str = Field(
        min_length=1,
        max_length=15
    )

    direction: Literal[
        "positive",
        "negative",
        "neutral",
        "uncertain"
    ]

    confidence: float = Field(
        ge=0,
        le=1
    )

    reason: str = Field(min_length=1)

    @field_validator("symbol")
    @classmethod
    def validate_symbol(cls, value):
        if not re.fullmatch(r"[A-Z0-9]{1,15}", value):
            raise ValueError("Gecersiz hisse kodu")

        return value

    @field_validator("reason")
    @classmethod
    def validate_reason(cls, value):
        if not value.strip():
            raise ValueError("Analiz gerekcesi bos olamaz")

        return value


# Kutay'in gonderecegi Analysis v1.0 modeli.
ANALYSIS_DISCLAIMER = 'Yatırım tavsiyesi değildir. Haberlerin olası etkilerine ilişkin bilgilendirme amaçlı otomatik analizdir; kişisel yatırım danışmanlığı sunmaz.'


class AnalysisCreate(BaseModel):

    model_config = ConfigDict(extra="forbid")

    schema_version: Literal["1.0", "1.1"]

    analysis_id: str = Field(
        min_length=1,
        max_length=255
    )

    news_id: str = Field(
        min_length=1,
        max_length=191
    )

    model: str = Field(min_length=1)

    prompt_version: str = Field(min_length=1)

    created_at: datetime

    summary: str = Field(min_length=1)

    disclaimer: Literal[ANALYSIS_DISCLAIMER] | None = None

    impacts: list[AnalysisImpactCreate]

    @model_validator(mode="after")
    def validate_versioned_disclaimer(self):
        if self.schema_version == "1.1" and self.disclaimer is None:
            raise ValueError("Analysis v1.1 icin yatirim uyarisi zorunlu")
        if self.schema_version == "1.0" and self.disclaimer is not None:
            raise ValueError("Uyari alani icin Analysis v1.1 kullanilmali")
        return self

    @field_validator("created_at")
    @classmethod
    def validate_created_at(cls, value):
        if value.tzinfo is None or value.utcoffset() is None:
            raise ValueError("Tarih saat dilimi icermeli")

        return value

    @field_validator("summary")
    @classmethod
    def validate_summary(cls, value):
        if not value.strip():
            raise ValueError("Analiz ozeti bos olamaz")

        return value

    @field_validator("impacts")
    @classmethod
    def validate_impacts(cls, impacts):
        symbols = [
            impact.symbol for impact in impacts
        ]

        if len(symbols) != len(set(symbols)):
            raise ValueError("Tekrarlanan hisse kodu var")

        return impacts


# ==================================================
# SISTEM KONTROL API'LERI
# ==================================================

@app.get("/")
def home():
    return {
        "message": "Finance Expert API calisiyor"
    }


@app.get("/health")
def health_check():
    return {
        "status": "ok"
    }


@app.get("/health/db")
def database_health_check():

    try:
        with engine.connect() as connection:
            connection.execute(text("SELECT 1"))

        return {
            "status": "ok",
            "database": "connected"
        }

    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Veritabani baglantisi kurulamadi"
        )


# ==================================================
# HISSE API'LERI
# ==================================================

@app.get("/api/v1/stocks")
def get_stocks():

    try:
        with engine.connect() as connection:

            result = connection.execute(
                text("""
                    SELECT
                        symbol,
                        company_name,
                        market,
                        is_active
                    FROM stocks
                    ORDER BY symbol
                """)
            )

            stocks = []

            for row in result.mappings():
                stocks.append({
                    "symbol": row["symbol"],
                    "company_name": row["company_name"],
                    "market": row["market"],
                    "is_active": bool(row["is_active"])
                })

        return {
            "stocks": stocks,
            "total": len(stocks)
        }

    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Hisse bilgileri alinamiyor"
        )


# ==================================================
# HABER LISTELEME API'SI
# ==================================================

@app.get("/api/v1/news")
def get_news(
    symbol: str | None = None,
    limit: int = Query(
        default=20,
        ge=1,
        le=100
    ),
    cursor: str | None = None
):

    params = {
        "limit": limit + 1,
        "symbol": symbol,
        "cursor_time": None,
        "cursor_id": None
    }

    if cursor:
        cursor_time, cursor_id = decode_cursor(cursor)
        params["cursor_time"] = cursor_time
        params["cursor_id"] = cursor_id

    query = text("""
        SELECT
            n.news_id,
            n.source,
            n.source_id,
            n.title,
            n.summary,
            n.url,
            n.published_at,
            n.fetched_at,
            n.disclosure_type,
            n.matched_keywords
        FROM news n
        WHERE (
            :symbol IS NULL
            OR EXISTS (
                SELECT 1
                FROM news_stocks ns
                WHERE ns.news_id = n.news_id
                AND ns.symbol = :symbol
            )
        )
        AND (
            :cursor_time IS NULL
            OR COALESCE(n.published_at, n.fetched_at) < :cursor_time
            OR (
                COALESCE(n.published_at, n.fetched_at) = :cursor_time
                AND n.news_id < :cursor_id
            )
        )
        ORDER BY
            COALESCE(n.published_at, n.fetched_at) DESC,
            n.fetched_at DESC,
            n.news_id DESC
        LIMIT :limit
    """)

    try:
        with engine.connect() as connection:

            rows = connection.execute(
                query,
                params
            ).mappings().all()

            has_more = len(rows) > limit
            selected_rows = rows[:limit]
            news_list = []

            for row in selected_rows:
                symbols = get_news_symbols(
                    connection,
                    row["news_id"]
                )

                news_list.append(
                    serialize_news(row, symbols)
                )

            next_cursor = None

            if has_more and selected_rows:
                last_row = selected_rows[-1]

                next_cursor = create_cursor(
                    last_row["published_at"] or last_row["fetched_at"],
                    last_row["news_id"]
                )

        return {
            "schema_version": "1.0",
            "items": news_list,
            "next_cursor": next_cursor
        }

    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Haberler su anda alinamiyor"
        )


# ==================================================
# HABER DETAY API'SI
# ==================================================

@app.get("/api/v1/news/{news_id}")
def get_news_detail(news_id: str):

    try:
        with engine.connect() as connection:

            news = connection.execute(
                text("""
                    SELECT
                        news_id,
                        source,
                        source_id,
                        title,
                        summary,
                        url,
                        published_at,
                        fetched_at,
                        disclosure_type,
                        matched_keywords
                    FROM news
                    WHERE news_id = :news_id
                """),
                {
                    "news_id": news_id
                }
            ).mappings().first()

            if news is None:
                raise HTTPException(
                    status_code=404,
                    detail="Haber bulunamadi"
                )

            symbols = get_news_symbols(
                connection,
                news_id
            )

            return serialize_news(news, symbols)

    except HTTPException:
        raise

    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Haber detaylari su anda alinamiyor"
        )


# ==================================================
# HABER EKLEME API'SI
# ==================================================

@app.post("/api/v1/internal/news")
def create_news(
    news: NewsCreate,
    x_api_key: str | None = Header(
        default=None,
        alias="X-API-Key"
    )
):

    check_internal_api_key(x_api_key)

    try:
        # Haber, hisse iliskileri ve analiz gorevi
        # tek transaction icinde kaydedilir.
        with engine.begin() as connection:

            existing_news = connection.execute(
                text("""
                    SELECT *
                    FROM news
                    WHERE news_id = :news_id
                """),
                {
                    "news_id": news.news_id
                }
            ).mappings().first()

            # Ayni haber ikinci kez kaydedilmez.
            if existing_news:
                symbols = get_news_symbols(
                    connection,
                    news.news_id
                )

                return JSONResponse(
                    status_code=200,
                    content=serialize_news(
                        existing_news,
                        symbols
                    )
                )

            # Hisse kodlarinin aktifligini kontrol et.
            for symbol in news.symbols:
                stock = connection.execute(
                    text("""
                        SELECT symbol
                        FROM stocks
                        WHERE symbol = :symbol
                        AND is_active = TRUE
                    """),
                    {
                        "symbol": symbol
                    }
                ).first()

                if stock is None:
                    raise HTTPException(
                        status_code=422,
                        detail=(
                            "Kayitli veya aktif olmayan "
                            f"hisse: {symbol}"
                        )
                    )

            # Haberi kaydet.
            connection.execute(
                text("""
                    INSERT INTO news (
                        news_id,
                        source,
                        source_id,
                        title,
                        summary,
                        url,
                        published_at,
                        fetched_at,
                        disclosure_type,
                        matched_keywords
                    )
                    VALUES (
                        :news_id,
                        :source,
                        :source_id,
                        :title,
                        :summary,
                        :url,
                        :published_at,
                        :fetched_at,
                        :disclosure_type,
                        :matched_keywords
                    )
                """),
                {
                    "news_id": news.news_id,
                    "source": news.source,
                    "source_id": news.source_id,
                    "title": news.title,
                    "summary": news.summary,
                    "url": news.url,
                    "published_at": to_mysql_datetime(
                        news.published_at
                    ),
                    "fetched_at": to_mysql_datetime(
                        news.fetched_at
                    ),
                    "disclosure_type": news.disclosure_type,
                    "matched_keywords": json.dumps(
                        news.matched_keywords,
                        ensure_ascii=False
                    )
                }
            )

            # Habere ait hisse kodlarini kaydet.
            for symbol in news.symbols:
                connection.execute(
                    text("""
                        INSERT INTO news_stocks (
                            news_id,
                            symbol
                        )
                        VALUES (
                            :news_id,
                            :symbol
                        )
                    """),
                    {
                        "news_id": news.news_id,
                        "symbol": symbol
                    }
                )

            # Otomatik analiz gorevi olustur.
            connection.execute(
                text("""
                    INSERT INTO analysis_jobs (
                        news_id,
                        status,
                        attempts
                    )
                    VALUES (
                        :news_id,
                        'pending',
                        0
                    )
                """),
                {
                    "news_id": news.news_id
                }
            )

        return JSONResponse(
            status_code=201,
            content=news.model_dump(mode="json")
        )

    except HTTPException:
        raise

    except IntegrityError:
        raise HTTPException(
            status_code=409,
            detail="Haber kaydi sirasinda kimlik cakismasi olustu"
        )

    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Haber kaydedilirken veritabani hatasi olustu"
        )


# ==================================================
# HABER ANALIZ DURUMU API'SI
# ==================================================

@app.get("/api/v1/news/{news_id}/analysis")
def get_news_analysis(news_id: str):

    try:
        with engine.connect() as connection:

            # Haber var mi?
            news_exists = connection.execute(
                text("""
                    SELECT 1
                    FROM news
                    WHERE news_id = :news_id
                """),
                {
                    "news_id": news_id
                }
            ).first()

            if news_exists is None:
                raise HTTPException(
                    status_code=404,
                    detail="Haber bulunamadi"
                )

            # Analiz gorevinin durumunu getir.
            job = connection.execute(
                text("""
                    SELECT status
                    FROM analysis_jobs
                    WHERE news_id = :news_id
                """),
                {
                    "news_id": news_id
                }
            ).mappings().first()

            if job is None:
                raise HTTPException(
                    status_code=503,
                    detail="Haberin analiz gorevi bulunamadi"
                )

            status = job["status"]

            # Analiz henuz tamamlanmadiysa.
            if status != "completed":
                return {
                    "schema_version": "1.0",
                    "news_id": news_id,
                    "status": status,
                    "analysis": None
                }

            # Tamamlanan analizi getir.
            analysis = connection.execute(
                text("""
                    SELECT
                        analysis_id,
                        news_id,
                        schema_version,
                        model,
                        prompt_version,
                        created_at,
                        summary,
                        disclaimer
                    FROM analyses
                    WHERE news_id = :news_id
                    ORDER BY
                        created_at DESC,
                        analysis_id DESC
                    LIMIT 1
                """),
                {
                    "news_id": news_id
                }
            ).mappings().first()

            if analysis is None:
                raise HTTPException(
                    status_code=503,
                    detail="Tamamlanan analiz kaydi bulunamadi"
                )

            impacts = get_analysis_impacts(
                connection,
                analysis["analysis_id"]
            )

            return {
                "schema_version": "1.0",
                "news_id": news_id,
                "status": "completed",
                "analysis": serialize_analysis(
                    analysis,
                    impacts
                )
            }

    except HTTPException:
        raise

    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Analiz bilgileri su anda alinamiyor"
        )


# ==================================================
# AI ANALIZ KAYDETME API'SI
# ==================================================

# Kutay'in AI modulu analiz sonucunu buraya gonderecek.
@app.post("/api/v1/internal/analyses")
def create_analysis(
    analysis: AnalysisCreate,
    x_api_key: str | None = Header(
        default=None,
        alias="X-API-Key"
    )
):

    # Servis API anahtarini kontrol et.
    check_internal_api_key(x_api_key)

    try:
        # Butun kayitlar ayni transaction icinde.
        with engine.begin() as connection:

            # Haberin analiz gorevini kilitle.
            job = connection.execute(
                text("""
                    SELECT news_id, status
                    FROM analysis_jobs
                    WHERE news_id = :news_id
                    FOR UPDATE
                """),
                {
                    "news_id": analysis.news_id
                }
            ).mappings().first()

            if job is None:
                raise HTTPException(
                    status_code=404,
                    detail="Haber veya analiz gorevi bulunamadi"
                )

            # Bu analiz daha once kaydedilmis mi?
            existing = connection.execute(
                text("""
                    SELECT
                        analysis_id,
                        news_id,
                        schema_version,
                        model,
                        prompt_version,
                        created_at,
                        summary,
                        disclaimer
                    FROM analyses
                    WHERE analysis_id = :analysis_id
                """),
                {
                    "analysis_id": analysis.analysis_id
                }
            ).mappings().first()

            if existing is not None:

                # Kayitli analizin hisse etkilerini al.
                saved_impacts = get_analysis_impacts(
                    connection,
                    analysis.analysis_id
                )

                # Gelen hisse etkilerini ayni siraya koy.
                incoming_impacts = sorted(
                    [
                        {
                            "symbol": impact.symbol,
                            "direction": impact.direction,
                            "confidence": float(
                                impact.confidence
                            ),
                            "reason": impact.reason
                        }
                        for impact in analysis.impacts
                    ],
                    key=lambda item: item["symbol"]
                )

                # Ayni kimlik ayni icerikle mi geldi?
                is_same = (
                    existing["news_id"] == analysis.news_id
                    and existing["schema_version"]
                    == analysis.schema_version
                    and existing["model"] == analysis.model
                    and existing["prompt_version"]
                    == analysis.prompt_version
                    and existing["created_at"]
                    == to_mysql_datetime(analysis.created_at)
                    and existing["summary"] == analysis.summary
                    and existing["disclaimer"] == analysis.disclaimer
                    and saved_impacts == incoming_impacts
                )

                if not is_same:
                    raise HTTPException(
                        status_code=409,
                        detail=(
                            "Ayni analiz kimligi "
                            "farkli veriyle kullanilmis"
                        )
                    )

                return JSONResponse(
                    status_code=200,
                    content=serialize_analysis(
                        existing,
                        saved_impacts
                    )
                )

            # AI yalnizca haberle eslesen hisseleri analiz edebilir.
            news_symbols = set(
                get_news_symbols(
                    connection,
                    analysis.news_id
                )
            )

            for impact in analysis.impacts:
                if impact.symbol not in news_symbols:
                    raise HTTPException(
                        status_code=422,
                        detail=(
                            "Analizde haberle eslesmeyen hisse var: "
                            f"{impact.symbol}"
                        )
                    )

            # Analizi kaydet.
            connection.execute(
                text("""
                    INSERT INTO analyses (
                        analysis_id,
                        news_id,
                        schema_version,
                        model,
                        prompt_version,
                        created_at,
                        summary,
                        disclaimer
                    )
                    VALUES (
                        :analysis_id,
                        :news_id,
                        :schema_version,
                        :model,
                        :prompt_version,
                        :created_at,
                        :summary,
                        :disclaimer
                    )
                """),
                {
                    "analysis_id": analysis.analysis_id,
                    "news_id": analysis.news_id,
                    "schema_version": analysis.schema_version,
                    "model": analysis.model,
                    "prompt_version": analysis.prompt_version,
                    "created_at": to_mysql_datetime(
                        analysis.created_at
                    ),
                    "summary": analysis.summary,
                    "disclaimer": analysis.disclaimer
                }
            )

            # Hisse etkilerini kaydet.
            for impact in analysis.impacts:
                connection.execute(
                    text("""
                        INSERT INTO analysis_impacts (
                            analysis_id,
                            symbol,
                            direction,
                            confidence,
                            reason
                        )
                        VALUES (
                            :analysis_id,
                            :symbol,
                            :direction,
                            :confidence,
                            :reason
                        )
                    """),
                    {
                        "analysis_id": analysis.analysis_id,
                        "symbol": impact.symbol,
                        "direction": impact.direction,
                        "confidence": impact.confidence,
                        "reason": impact.reason
                    }
                )

            # Analiz gorevini tamamlandi olarak isaretle.
            connection.execute(
                text("""
                    UPDATE analysis_jobs
                    SET
                        status = 'completed',
                        locked_until = NULL,
                        last_error = NULL
                    WHERE news_id = :news_id
                """),
                {
                    "news_id": analysis.news_id
                }
            )

        # Yeni analiz olusturuldu.
        return JSONResponse(
            status_code=201,
            content=analysis.model_dump(mode="json", exclude_none=True)
        )

    except HTTPException:
        raise

    except IntegrityError:
        raise HTTPException(
            status_code=409,
            detail="Analiz kaydinda kimlik cakismasi olustu"
        )

    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Analiz kaydedilirken veritabani hatasi olustu"
        )

# ==================================================
# ANALIZ GOREV KUYRUGU API'LERI
# ==================================================

# En fazla 3 kez denemeye izin veriyoruz.
MAX_ANALYSIS_ATTEMPTS = 3


class AnalysisJobFailRequest(BaseModel):
    # AI worker, islemin neden basarisiz oldugunu bildirir.
    model_config = ConfigDict(extra="forbid")
    error: str = Field(min_length=1, max_length=2000)

    @field_validator("error")
    @classmethod
    def validate_error(cls, value):
        if not value.strip():
            raise ValueError("Hata aciklamasi bos olamaz")
        return value


# Bekleyen analiz gorevini atomik sekilde worker'a ayirir.
# InnoDB / MySQL 8: SKIP LOCKED iki worker'in ayni
# gorevi ayni anda almasini engeller.
@app.post("/api/v1/internal/analysis-jobs/claim")
def claim_analysis_job(
    x_api_key: str | None = Header(default=None, alias="X-API-Key")
):
    check_internal_api_key(x_api_key)

    try:
        with engine.begin() as connection:
            # Son deneme suresi de asilan gorevleri basarisiz say.
            connection.execute(
                text("""
                    UPDATE analysis_jobs
                    SET status = 'failed',
                        locked_until = NULL,
                        last_error = 'Analiz gorevi zaman asimina ugradi'
                    WHERE status = 'processing'
                      AND locked_until < UTC_TIMESTAMP(6)
                      AND attempts >= :max_attempts
                """),
                {"max_attempts": MAX_ANALYSIS_ATTEMPTS}
            )

            # Bekleyen veya kilit suresi dolmus gorevleri sec.
            # En guncel yayin tarihli haberler once analiz edilir ki
            # kullanici ekranindaki ust haberler hizla AI yorumu alsin.
            job = connection.execute(
                text("""
                    SELECT aj.news_id, aj.status, aj.attempts
                    FROM analysis_jobs aj
                    INNER JOIN news n ON n.news_id = aj.news_id
                    WHERE aj.attempts < :max_attempts
                      AND (
                          aj.status = 'pending'
                          OR (
                              aj.status = 'processing'
                              AND aj.locked_until < UTC_TIMESTAMP(6)
                          )
                      )
                    ORDER BY COALESCE(n.published_at, n.fetched_at) DESC,
                             aj.created_at DESC,
                             aj.news_id DESC
                    LIMIT 1
                    FOR UPDATE OF aj SKIP LOCKED
                """),
                {"max_attempts": MAX_ANALYSIS_ATTEMPTS}
            ).mappings().first()

            if job is None:
                # Bekleyen is yok: bu durum hata degil.
                return {"job": None}

            # Gorevi worker'a 15 dakikaligina ayir.
            connection.execute(
                text("""
                    UPDATE analysis_jobs
                    SET status = 'processing',
                        attempts = attempts + 1,
                        locked_until = DATE_ADD(
                            UTC_TIMESTAMP(6), INTERVAL 15 MINUTE
                        ),
                        last_error = NULL
                    WHERE news_id = :news_id
                """),
                {"news_id": job["news_id"]}
            )

            claimed = connection.execute(
                text("""
                    SELECT news_id, status, attempts, locked_until
                    FROM analysis_jobs
                    WHERE news_id = :news_id
                """),
                {"news_id": job["news_id"]}
            ).mappings().one()

            # Daha once yazdigimiz News v1.0 formatinda
            # haber bilgisini de worker'a veriyoruz.
            news = connection.execute(
                text("""
                    SELECT * FROM news WHERE news_id = :news_id
                """),
                {"news_id": job["news_id"]}
            ).mappings().one()
            symbols = get_news_symbols(connection, job["news_id"])

            return {
                "job": {
                    "news_id": claimed["news_id"],
                    "status": claimed["status"],
                    "attempts": claimed["attempts"],
                    "locked_until": format_datetime(
                        claimed["locked_until"]
                    ),
                    "news": serialize_news(news, symbols)
                }
            }

    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Analiz gorevi alinamiyor"
        )


# Basarisiz AI gorevini yeniden siraya koyar
# veya deneme siniri dolduysa failed yapar.
@app.post("/api/v1/internal/analysis-jobs/{news_id}/fail")
def fail_analysis_job(
    news_id: str,
    payload: AnalysisJobFailRequest,
    x_api_key: str | None = Header(default=None, alias="X-API-Key")
):
    check_internal_api_key(x_api_key)

    try:
        with engine.begin() as connection:
            # Durumu degistirirken ayni satiri kilitle.
            job = connection.execute(
                text("""
                    SELECT news_id, status, attempts
                    FROM analysis_jobs
                    WHERE news_id = :news_id
                    FOR UPDATE
                """),
                {"news_id": news_id}
            ).mappings().first()

            if job is None:
                raise HTTPException(
                    status_code=404, detail="Analiz gorevi bulunamadi"
                )

            if job["status"] != "processing":
                raise HTTPException(
                    status_code=409,
                    detail="Sadece processing durumundaki gorev basarisiz bildirilebilir"
                )

            next_status = (
                "failed" if job["attempts"] >= MAX_ANALYSIS_ATTEMPTS
                else "pending"
            )

            connection.execute(
                text("""
                    UPDATE analysis_jobs
                    SET status = :status,
                        last_error = :last_error,
                        locked_until = NULL
                    WHERE news_id = :news_id
                """),
                {
                    "status": next_status,
                    "last_error": payload.error,
                    "news_id": news_id
                }
            )

            return {
                "news_id": news_id,
                "status": next_status,
                "attempts": job["attempts"],
                "max_attempts": MAX_ANALYSIS_ATTEMPTS
            }

    except HTTPException:
        raise
    except SQLAlchemyError:
        raise HTTPException(
            status_code=503,
            detail="Analiz gorevinin hata durumu kaydedilemedi"
        )


# ==================================================
# HISSE FIYATI (QUOTE) API'LERI
# ==================================================

# Fiyat kaynagi olan ekip arkadasimizin gonderecegi veri.
# DECIMAL(18,6) tablo yapisini korumak icin Decimal kullaniyoruz.
class QuoteCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    schema_version: Literal["1.0"] | None = "1.0"
    symbol: str = Field(min_length=1, max_length=15)
    price: Decimal = Field(gt=0, max_digits=18, decimal_places=6)
    currency: str = Field(default="TRY", min_length=3, max_length=3)
    as_of: datetime
    provider: str = Field(min_length=1, max_length=100)
    is_delayed: bool = False

    @field_validator("symbol")
    @classmethod
    def check_symbol(cls, value):
        if not re.fullmatch(r"[A-Z0-9]{1,15}", value):
            raise ValueError("Gecersiz hisse kodu")
        return value

    @field_validator("currency")
    @classmethod
    def check_currency(cls, value):
        if not re.fullmatch(r"[A-Z]{3}", value):
            raise ValueError("Para birimi uc buyuk harf olmali")
        return value

    @field_validator("provider")
    @classmethod
    def check_provider(cls, value):
        if not value.strip():
            raise ValueError("Fiyat saglayicisi bos olamaz")
        return value

    @field_validator("as_of")
    @classmethod
    def check_as_of(cls, value):
        if value.tzinfo is None or value.utcoffset() is None:
            raise ValueError("Fiyat tarihi saat dilimi icermeli")
        return value


def serialize_quote(row):
    # Price metin doner: ondalik hassasiyeti kaybolmaz.
    return {
        "schema_version": "1.0",
        "symbol": row["symbol"],
        "price": str(row["price"]),
        "currency": row["currency"],
        "as_of": format_datetime(row["as_of"]),
        "provider": row["provider"],
        "is_delayed": bool(row["is_delayed"])
    }


# KAP/Muhammed fiyat botundan gelen fiyat kaydini saklar.
@app.post("/api/v1/internal/quotes", status_code=201)
def create_quote(
    quote: QuoteCreate,
    x_api_key: str | None = Header(default=None, alias="X-API-Key")
):
    check_internal_api_key(x_api_key)

    try:
        with engine.begin() as connection:
            # Olmayan veya pasif hisselere fiyat kaydetme.
            stock = connection.execute(
                text("""
                    SELECT symbol FROM stocks
                    WHERE symbol = :symbol AND is_active = TRUE
                """),
                {"symbol": quote.symbol}
            ).first()
            if stock is None:
                raise HTTPException(
                    status_code=422,
                    detail="Hisse kayitli veya aktif degil"
                )

            quote_time = to_mysql_datetime(quote.as_of)

            # Ayni kaynak ve zaman damgasiyla gelen fiyatin tekrarini engelle.
            # Birden fazla worker icin DB unique constraint ayrica onerilir.
            existing = connection.execute(
                text("""
                    SELECT id, symbol, price, currency, as_of,
                           provider, is_delayed
                    FROM quotes
                    WHERE symbol = :symbol
                      AND provider = :provider
                      AND as_of = :as_of
                    ORDER BY id DESC LIMIT 1
                """),
                {
                    "symbol": quote.symbol,
                    "provider": quote.provider,
                    "as_of": quote_time
                }
            ).mappings().first()

            if existing is not None:
                is_same = (
                    Decimal(str(existing["price"])) == quote.price
                    and existing["currency"] == quote.currency
                    and bool(existing["is_delayed"]) == quote.is_delayed
                )
                if not is_same:
                    raise HTTPException(
                        status_code=409,
                        detail="Ayni kaynak ve tarihte farkli fiyat mevcut"
                    )
                return JSONResponse(
                    status_code=200,
                    content=serialize_quote(existing)
                )

            connection.execute(
                text("""
                    INSERT INTO quotes (
                        symbol, price, currency, as_of, provider, is_delayed
                    ) VALUES (
                        :symbol, :price, :currency, :as_of, :provider, :is_delayed
                    )
                """),
                {
                    "symbol": quote.symbol,
                    "price": quote.price,
                    "currency": quote.currency,
                    "as_of": quote_time,
                    "provider": quote.provider,
                    "is_delayed": quote.is_delayed
                }
            )
            try:
                _process_limit_orders_for_symbol(connection, quote.symbol, quote.price, quote_time)
            except Exception:
                logger.warning("Limit emir kontrolu atlandi (%s)", quote.symbol)
            try:
                _process_automations_for_symbol(connection, quote.symbol, quote.price, quote_time)
            except Exception:
                logger.warning("Otomasyon kontrolu atlandi (%s)", quote.symbol)

        return {
            "symbol": quote.symbol,
            "price": str(quote.price),
            "currency": quote.currency,
            "as_of": format_datetime(quote_time),
            "provider": quote.provider,
            "is_delayed": quote.is_delayed
        }

    except HTTPException:
        raise
    except IntegrityError:
        raise HTTPException(status_code=409, detail="Fiyat kaydi cakismasi")
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Fiyat kaydedilemedi")


def _attach_quote_change(base: dict, latest_price: Decimal, prev_price: Decimal | None) -> dict:
    payload = dict(base)
    if prev_price is None or prev_price <= 0:
        payload["previous_price"] = None
        payload["change"] = "0.00"
        payload["change_percent"] = "0.00"
        payload["direction"] = "neutral"
        return payload

    diff = latest_price - prev_price
    if diff > 0:
        direction = "up"
    elif diff < 0:
        direction = "down"
    else:
        direction = "neutral"

    pct = (diff / prev_price * Decimal("100")).quantize(
        Decimal("0.01"), rounding=ROUND_HALF_UP
    )
    payload["previous_price"] = str(prev_price)
    payload["change"] = format(diff.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP), ".2f")
    payload["change_percent"] = format(pct, ".2f")
    payload["direction"] = direction
    return payload


# Tum aktif hisselerin son fiyatini ve gunluk/onceki fiyata gore yonunu tek istekte doner.
@app.get("/api/v1/stocks/quotes", tags=["Stocks"])
def get_all_latest_quotes():
    try:
        with engine.connect() as connection:
            rows = connection.execute(
                text("""
                    SELECT
                        q.symbol,
                        q.price,
                        q.currency,
                        q.as_of,
                        q.provider,
                        q.is_delayed,
                        (
                            SELECT qp.price
                            FROM quotes qp
                            WHERE qp.symbol = q.symbol
                              AND DATE(qp.as_of) < DATE(q.as_of)
                            ORDER BY qp.as_of DESC, qp.id DESC
                            LIMIT 1
                        ) AS prev_day_price,
                        (
                            SELECT qf.price
                            FROM quotes qf
                            WHERE qf.symbol = q.symbol
                              AND (
                                  qf.as_of < q.as_of
                                  OR (qf.as_of = q.as_of AND qf.id < q.id)
                              )
                            ORDER BY qf.as_of ASC, qf.id ASC
                            LIMIT 1
                        ) AS first_price
                    FROM (
                        SELECT
                            id, symbol, price, currency, as_of, provider, is_delayed,
                            ROW_NUMBER() OVER (
                                PARTITION BY symbol
                                ORDER BY as_of DESC, id DESC
                            ) AS rn
                        FROM quotes
                    ) q
                    INNER JOIN stocks s ON s.symbol = q.symbol AND s.is_active = TRUE
                    WHERE q.rn = 1
                    ORDER BY q.symbol
                """)
            ).mappings().all()

        quotes_out = []
        for row in rows:
            latest_price = Decimal(str(row["price"]))
            ref_raw = row["prev_day_price"] if row["prev_day_price"] is not None else row["first_price"]
            prev_price = Decimal(str(ref_raw)) if ref_raw is not None else None
            quotes_out.append(
                _attach_quote_change(serialize_quote(row), latest_price, prev_price)
            )
        return {"quotes": quotes_out, "total": len(quotes_out)}
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Fiyat bilgileri alinamadi")


# Android uygulamasina en yeni kayitli fiyat bilgisini verir.
@app.get("/api/v1/stocks/{symbol}/quote")
def get_latest_quote(symbol: str):
    if not re.fullmatch(r"[A-Z0-9]{1,15}", symbol):
        raise HTTPException(status_code=422, detail="Gecersiz hisse kodu")

    try:
        with engine.connect() as connection:
            stock = connection.execute(
                text("SELECT symbol FROM stocks WHERE symbol = :symbol"),
                {"symbol": symbol}
            ).first()
            if stock is None:
                raise HTTPException(status_code=404, detail="Hisse bulunamadi")

            quote = connection.execute(
                text("""
                    SELECT id, symbol, price, currency, as_of,
                           provider, is_delayed
                    FROM quotes WHERE symbol = :symbol
                    ORDER BY as_of DESC, id DESC LIMIT 1
                """),
                {"symbol": symbol}
            ).mappings().first()

            if quote is None:
                raise HTTPException(status_code=404, detail="Fiyat bulunamadi")

            prev_row = connection.execute(
                text("""
                    SELECT price
                    FROM quotes
                    WHERE symbol = :symbol
                      AND DATE(as_of) < DATE(:as_of)
                    ORDER BY as_of DESC, id DESC
                    LIMIT 1
                """),
                {"symbol": symbol, "as_of": quote["as_of"]},
            ).mappings().first()
            if prev_row is None:
                prev_row = connection.execute(
                    text("""
                        SELECT price
                        FROM quotes
                        WHERE symbol = :symbol
                          AND (
                              as_of < :as_of
                              OR (as_of = :as_of AND id < :qid)
                          )
                        ORDER BY as_of ASC, id ASC
                        LIMIT 1
                    """),
                    {"symbol": symbol, "as_of": quote["as_of"], "qid": quote["id"]},
                ).mappings().first()

            latest_price = Decimal(str(quote["price"]))
            prev_price = (
                Decimal(str(prev_row["price"]))
                if prev_row is not None and prev_row["price"] is not None
                else None
            )
            return _attach_quote_change(serialize_quote(quote), latest_price, prev_price)

    except HTTPException:
        raise
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Fiyat bilgisi alinamadi")



# ==================================================
# HISSE FIYAT GECMISI API'SI
# ==================================================

_CANDLE_CACHE: dict[tuple[str, str], tuple[float, list[dict]]] = {}
_CANDLE_CACHE_TTL_SECONDS = 120

_RANGE_TO_YF = {
    "1d": ("1d", "15m"),
    "5d": ("5d", "1h"),
    "1mo": ("1mo", "1d"),
    "1y": ("1y", "1wk"),
}


def _fetch_yf_candles(symbol: str, range_key: str) -> list[dict]:
    now_ts = time.time()
    cache_key = (symbol, range_key)
    cached = _CANDLE_CACHE.get(cache_key)
    if cached and (now_ts - cached[0]) < _CANDLE_CACHE_TTL_SECONDS:
        return cached[1]
    try:
        import yfinance as yf  # type: ignore
    except ImportError:
        return []
    period, interval = _RANGE_TO_YF[range_key]
    try:
        df = yf.Ticker(f"{symbol}.IS").history(period=period, interval=interval)
    except Exception:
        return []
    if df is None or df.empty:
        return []
    candles = []
    for ts, row in df.iterrows():
        try:
            o = float(row["Open"])
            h = float(row["High"])
            l_val = float(row["Low"])
            c = float(row["Close"])
            if c <= 0:
                continue
            dt = ts.to_pydatetime()
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            else:
                dt = dt.astimezone(timezone.utc)
            candles.append({
                "schema_version": "1.0",
                "symbol": symbol,
                "price": f"{c:.2f}",
                "open": f"{o:.2f}",
                "high": f"{h:.2f}",
                "low": f"{l_val:.2f}",
                "close": f"{c:.2f}",
                "currency": "TRY",
                "as_of": format_datetime(dt),
                "provider": "YFINANCE",
                "is_delayed": True,
            })
        except Exception:
            continue
    if candles:
        _CANDLE_CACHE[cache_key] = (now_ts, candles)
    return candles


# Mobil uygulamanin fiyat grafigi icin eski fiyatlari listeler.
@app.get("/api/v1/stocks/{symbol}/history", tags=["Stocks"])
def get_stock_history(
    symbol: str,
    limit: int = Query(default=100, ge=1, le=500),
    range_key: Literal["1d", "5d", "1mo", "1y"] | None = Query(default=None, alias="range"),
):
    # Hisse kodu uygun formatta mi?
    if not re.fullmatch(r"[A-Z0-9]{1,15}", symbol):
        raise ApiError(422, "INVALID_SYMBOL", "Gecersiz hisse kodu")

    try:
        with engine.connect() as connection:
            # Istek yapilan hisse veritabaninda var mi?
            stock = connection.execute(
                text("SELECT symbol FROM stocks WHERE symbol = :symbol"),
                {"symbol": symbol}
            ).first()

            if stock is None:
                raise ApiError(404, "STOCK_NOT_FOUND", "Hisse bulunamadi")

            if range_key is not None:
                candles = _fetch_yf_candles(symbol, range_key)
                if candles:
                    return {
                        "symbol": symbol,
                        "range": range_key,
                        "count": len(candles),
                        "history": candles,
                    }

            # En yeni 'limit' kaydi aliyoruz.
            prices = connection.execute(
                text("""
                    SELECT symbol, price, currency, as_of, provider, is_delayed
                    FROM quotes
                    WHERE symbol = :symbol
                    ORDER BY as_of DESC, id DESC
                    LIMIT :limit
                """),
                {"symbol": symbol, "limit": limit}
            ).mappings().all()

        # Grafik soldan saga eski tarihten yeni tarihe ilerlesin.
        history = [serialize_quote(row) for row in reversed(prices)]

        return {
            "symbol": symbol,
            "count": len(history),
            "history": history
        }

    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(
            status_code=503,
            code="DATABASE_UNAVAILABLE",
            detail="Fiyat gecmisi alinamadi"
        )


# ==================================================
# KULLANICI KAYDI, GIRIS VE TOKEN YONETIMI
# ==================================================

password_hasher = PasswordHash.recommended()
bearer_security = HTTPBearer(auto_error=False)
JWT_ALGORITHM = "HS256"
# Varsayilan 30 gun (43200 dk) — oturumlarin kisa surede dusup bildirimleri kesmemesi icin.
# Iptal (cikis / tum cihazlardan cikis) user_sessions ve user_token_revocations ile aninda uygulanir.
JWT_EXPIRES_MINUTES = int(os.getenv("JWT_EXPIRES_MINUTES", str(60 * 24 * 30)))
JWT_REFRESH_DAYS = int(os.getenv("JWT_REFRESH_DAYS", "90"))


class UserRegister(BaseModel):
    model_config = ConfigDict(extra="forbid")
    full_name: str = Field(min_length=2, max_length=100)
    email: EmailStr
    password: str = Field(min_length=12, max_length=128)

    @field_validator("full_name")
    @classmethod
    def check_name(cls, value):
        value = value.strip()
        if len(value) < 2:
            raise ValueError("Ad soyad en az 2 karakter olmali")
        return value


class UserLogin(BaseModel):
    model_config = ConfigDict(extra="forbid")
    email: EmailStr
    password: str


class RefreshTokenRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    refresh_token: str | None = None


def get_jwt_secret():
    secret = os.getenv("JWT_SECRET_KEY")
    if not secret or len(secret) < 32:
        raise HTTPException(
            status_code=503,
            detail="JWT gizli anahtari eksik veya yetersiz"
        )
    return secret


def make_access_token(user_id: int, session_id: str | None = None):
    now = datetime.now(timezone.utc)
    payload = {
        "sub": str(user_id),
        "iat": now,
        "nbf": now,
        "exp": now + timedelta(minutes=JWT_EXPIRES_MINUTES),
        "type": "access"
    }
    if session_id:
        payload["sid"] = session_id
    return jwt.encode(payload, get_jwt_secret(), algorithm=JWT_ALGORITHM)


def make_refresh_token(user_id: int, session_id: str | None = None):
    now = datetime.now(timezone.utc)
    payload = {
        "sub": str(user_id),
        "iat": now,
        "nbf": now,
        "exp": now + timedelta(days=JWT_REFRESH_DAYS),
        "type": "refresh"
    }
    if session_id:
        payload["sid"] = session_id
    return jwt.encode(payload, get_jwt_secret(), algorithm=JWT_ALGORITHM)


def _decode_token_payload(
    raw_token: str,
    allowed_types: tuple[str, ...] = ("access",),
) -> tuple[int, str | None]:
    try:
        payload = jwt.decode(
            raw_token,
            get_jwt_secret(),
            algorithms=[JWT_ALGORITHM],
            options={"require": ["sub", "exp", "iat"]}
        )
        if payload.get("type") not in allowed_types:
            raise InvalidTokenError("Yanlis token turu")
        user_id_text = payload["sub"]
        if not isinstance(user_id_text, str) or not user_id_text.isdecimal():
            raise InvalidTokenError("Gecersiz kullanici")
        user_id = int(user_id_text)
        if user_id <= 0:
            raise InvalidTokenError("Gecersiz kullanici")
        sid = payload.get("sid")
        iat_raw = payload.get("iat")
        iat_dt = (
            datetime.fromtimestamp(float(iat_raw), tz=timezone.utc).replace(tzinfo=None)
            if isinstance(iat_raw, (int, float))
            else None
        )
        try:
            with engine.begin() as conn:
                if iat_dt is not None:
                    rev = conn.execute(
                        text("SELECT revoked_before FROM user_token_revocations WHERE user_id = :uid LIMIT 1"),
                        {"uid": user_id},
                    ).mappings().first()
                    if rev is not None and rev["revoked_before"] is not None:
                        if iat_dt <= rev["revoked_before"]:
                            raise InvalidTokenError("Tum oturumlar sonlandirildi")
                if sid and isinstance(sid, str):
                    row = conn.execute(
                        text("""
                            SELECT revoked_at FROM user_sessions
                            WHERE session_id = :sid AND user_id = :uid
                            LIMIT 1
                        """),
                        {"sid": sid, "uid": user_id},
                    ).mappings().first()
                    if row is not None and row["revoked_at"] is not None:
                        raise InvalidTokenError("Oturum sonlandirildi")
                    if row is not None:
                        conn.execute(
                            text("UPDATE user_sessions SET last_seen_at = :now WHERE session_id = :sid"),
                            {"now": datetime.now(timezone.utc).replace(tzinfo=None), "sid": sid},
                        )
        except InvalidTokenError:
            raise
        except SQLAlchemyError:
            pass
        return user_id, sid if isinstance(sid, str) else None
    except InvalidTokenError:
        raise HTTPException(status_code=401, detail="Gecersiz veya suresi dolmus token")


def _decode_access_payload(
    credentials: HTTPAuthorizationCredentials | None,
) -> tuple[int, str | None]:
    if credentials is None or credentials.scheme.lower() != "bearer":
        raise HTTPException(status_code=401, detail="Giris yapmalisiniz")
    return _decode_token_payload(credentials.credentials, allowed_types=("access",))


def current_user_id(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_security)
) -> int:
    user_id, _ = _decode_access_payload(credentials)
    return user_id


def current_session_info(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_security)
) -> tuple[int, str | None]:
    return _decode_access_payload(credentials)


@app.post("/api/v1/users/register", status_code=201, tags=["Users"])
def register_user(body: UserRegister):
    # Kayit ve ilk sanal cuzdan birlikte tamamlanir veya geri alinir.
    normalized_email = str(body.email).strip().lower()
    hashed = password_hasher.hash(body.password)
    try:
        with engine.begin() as connection:
            user_result = connection.execute(
                text("""
                    INSERT INTO users (full_name, email, password_hash)
                    VALUES (:name, :email, :password_hash)
                """),
                {
                    "name": body.full_name,
                    "email": normalized_email,
                    "password_hash": hashed
                }
            )
            user_id = int(user_result.lastrowid)
            wallet_result = connection.execute(
                text("""
                    INSERT INTO wallets (user_id, currency, cash_balance, realized_pnl)
                    VALUES (:user_id, 'TRY', 100000.00, 0.00)
                """),
                {"user_id": user_id}
            )
            wallet_id = int(wallet_result.lastrowid)
        return {
            "user_id": user_id,
            "full_name": body.full_name,
            "email": normalized_email,
            "wallet_id": wallet_id,
            "currency": "TRY",
            "initial_cash_balance": "100000.00"
        }
    except IntegrityError:
        raise HTTPException(status_code=409, detail="Bu e-posta zaten kayitli")
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Kullanici kaydi su anda tamamlanamiyor")


@app.post("/api/v1/users/login", tags=["Users"])
def login_user(
    body: UserLogin,
    request: Request,
    x_device_name: str | None = Header(default=None, alias="X-Device-Name"),
):
    email = str(body.email).strip().lower()
    try:
        with engine.connect() as connection:
            user = connection.execute(
                text("SELECT id, password_hash FROM users WHERE email = :email"),
                {"email": email}
            ).mappings().first()
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Giris servisi kullanilamiyor")

    # Kullanici yoksa da ayrintili hata bilgisi vermiyoruz.
    if user is None or not password_hasher.verify(body.password, user["password_hash"]):
        raise HTTPException(status_code=401, detail="E-posta veya sifre hatali")

    uid = int(user["id"])
    session_id = secrets.token_hex(16)
    device_name = (x_device_name or "").strip()[:120]
    if not device_name:
        ua = (request.headers.get("user-agent") or "").strip()
        if "Android" in ua:
            device_name = "Android Cihaz"
        elif "iPhone" in ua or "iOS" in ua:
            device_name = "iOS Cihaz"
        elif "Dart" in ua:
            device_name = "Mobil Uygulama"
        else:
            device_name = ua[:80] if ua else "Bilinmeyen Cihaz"
    ip_addr = (request.headers.get("x-forwarded-for") or "").split(",")[0].strip()
    if not ip_addr and request.client:
        ip_addr = request.client.host or ""

    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
            connection.execute(
                text("""
                    INSERT INTO user_sessions (session_id, user_id, device_name, ip_address, created_at, last_seen_at)
                    VALUES (:sid, :uid, :device, :ip, :now, :now)
                """),
                {
                    "sid": session_id,
                    "uid": uid,
                    "device": device_name,
                    "ip": ip_addr[:64],
                    "now": now_dt,
                },
            )
    except SQLAlchemyError:
        session_id = None

    return {
        "access_token": make_access_token(uid, session_id=session_id),
        "refresh_token": make_refresh_token(uid, session_id=session_id),
        "token_type": "bearer",
        "expires_in": JWT_EXPIRES_MINUTES * 60,
        "session_id": session_id,
    }


@app.post("/api/v1/users/refresh", tags=["Users"])
def refresh_user_token(
    body: RefreshTokenRequest | None = None,
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_security),
):
    raw_token = (body.refresh_token or "").strip() if body else ""
    if raw_token:
        uid, session_id = _decode_token_payload(
            raw_token,
            allowed_types=("refresh", "access"),
        )
    elif credentials is not None and credentials.scheme.lower() == "bearer":
        uid, session_id = _decode_token_payload(
            credentials.credentials,
            allowed_types=("access", "refresh"),
        )
    else:
        raise HTTPException(status_code=401, detail="Yenileme tokeni gerekli")

    try:
        with engine.connect() as connection:
            user = connection.execute(
                text("SELECT id FROM users WHERE id = :uid LIMIT 1"),
                {"uid": uid},
            ).first()
            if user is None:
                raise HTTPException(status_code=401, detail="Kullanici bulunamadi")
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Oturum yenileme servisi kullanilamiyor")

    return {
        "access_token": make_access_token(uid, session_id=session_id),
        "refresh_token": make_refresh_token(uid, session_id=session_id),
        "token_type": "bearer",
        "expires_in": JWT_EXPIRES_MINUTES * 60,
        "session_id": session_id,
    }


@app.get("/api/v1/users/me", tags=["Users"])
def get_my_profile(user_id: int = Depends(current_user_id)):
    try:
        with engine.connect() as connection:
            profile = connection.execute(
                text("""
                    SELECT u.id, u.full_name, u.email, w.wallet_id
                    FROM users u
                    LEFT JOIN wallets w ON w.user_id = u.id
                    WHERE u.id = :user_id
                """),
                {"user_id": user_id}
            ).mappings().first()
        if profile is None:
            raise HTTPException(status_code=401, detail="Kullanici bulunamadi")
        return dict(profile)
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Profil bilgileri alinamiyor")


# ==================================================
# WALLET V1 - KULLANICININ KENDI CUZDANINI GORMESI
# ==================================================

@app.get("/api/v1/wallets/{wallet_id}", tags=["Wallets"])
def get_wallet(wallet_id: str, user_id: int = Depends(current_user_id)):
    # API kimligi "wallet:1" seklinde metindir; MySQL'de wallet_id BIGINT.
    numeric_wallet_id = parse_wallet_id(wallet_id)

    try:
        with engine.connect() as connection:
            # Cuzdan sahipligini JWT ile dogrula; baskasinin cuzdani acilamaz.
            wallet = get_owned_wallet(connection, numeric_wallet_id, user_id)

            positions = connection.execute(
                text("""
                    SELECT symbol, quantity, average_cost
                    FROM positions
                    WHERE wallet_id = :wallet_id AND quantity > 0
                    ORDER BY symbol
                """),
                {"wallet_id": numeric_wallet_id}
            ).mappings().all()

        return {
            "schema_version": "1.0",
            "wallet_id": f"wallet:{numeric_wallet_id}",
            "currency": wallet["currency"],
            "cash_balance": format(Decimal(str(wallet["cash_balance"])), ".2f"),
            "realized_pnl": format(Decimal(str(wallet["realized_pnl"])), ".2f"),
            "positions": [
                {
                    "symbol": position["symbol"],
                    "quantity": int(position["quantity"]),
                    "average_cost": format(Decimal(str(position["average_cost"])), ".6f")
                }
                for position in positions
            ],
            "updated_at": format_datetime(wallet["updated_at"])
        }
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Cuzdan bilgileri alinamiyor")


# ==================================================
# SANAL ALIM-SATIM API'SI - TRADE V1 (MVP TASLAK)
# Hesap kurallari Sukru'nun nihai onayina tabidir.
# ==================================================

MONEY_STEP = Decimal("0.01")
COST_STEP = Decimal("0.000001")
MAX_QUOTE_AGE_SECONDS = 60
# Teknik ust sinir: tutar DECIMAL(18,2) alanina sigmali. Hesap kurali degil.
MAX_TRADE_QUANTITY = 10_000_000


def money_round(value: Decimal) -> Decimal:
    return value.quantize(MONEY_STEP, rounding=ROUND_HALF_UP)


def cost_round(value: Decimal) -> Decimal:
    return value.quantize(COST_STEP, rounding=ROUND_HALF_UP)


class TradeRequestCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")
    schema_version: Literal["1.0"]
    symbol: str = Field(min_length=1, max_length=15)
    side: Literal["buy", "sell"]
    quantity: int = Field(strict=True, gt=0, le=MAX_TRADE_QUANTITY)
    idempotency_key: UUID

    @field_validator("symbol")
    @classmethod
    def validate_trade_symbol(cls, value):
        if not re.fullmatch(r"[A-Z0-9]{1,15}", value):
            raise ValueError("Gecersiz hisse kodu")
        return value


def trade_to_contract(row):
    return {
        "schema_version": "1.0",
        "trade_id": f"trade:{row['trade_id']}",
        "wallet_id": f"wallet:{row['wallet_id']}",
        "symbol": row["symbol"],
        "side": row["side"].lower(),
        "quantity": int(row["quantity"]),
        "idempotency_key": row["idempotency_key"],
        "execution_price": format(Decimal(str(row["price"])), ".6f"),
        "gross_amount": format(Decimal(str(row["total_amount"])), ".2f"),
        "currency": row["currency"],
        "quote_as_of": format_datetime(row["quote_as_of"]),
        "executed_at": format_datetime(row["executed_at"]),
    }


# MySQL'in "tekrar dene" dedigi gecici hatalar:
#   1213 deadlock, 1205 kilit bekleme zaman asimi,
#   1062 ayni idempotency anahtariyla es zamanli kayit.
# Basarisiz deneme tamamen geri alinir (rollback); idempotency anahtari
# ayni islemin iki kez yazilmasini engelledigi icin tekrar denemek guvenlidir.
RETRYABLE_MYSQL_ERRORS = {1062, 1205, 1213}
TRADE_TRANSACTION_ATTEMPTS = 3


def mysql_error_number(exc) -> int | None:
    args = getattr(getattr(exc, "orig", None), "args", ())
    return args[0] if args and isinstance(args[0], int) else None


@app.post("/api/v1/wallets/{wallet_id}/trades", tags=["Wallets"], status_code=201)
def execute_virtual_trade(
    wallet_id: str,
    body: TradeRequestCreate,
    user_id: int = Depends(current_user_id),
):
    # Kimlik dogrulama token'dan; istemci fiyat/bakiye gonderemez.
    numeric_wallet_id = parse_wallet_id(wallet_id)

    for attempt in range(1, TRADE_TRANSACTION_ATTEMPTS + 1):
        try:
            return run_trade_transaction(numeric_wallet_id, user_id, body)
        except HTTPException:
            raise
        except (OperationalError, IntegrityError) as exc:
            errno = mysql_error_number(exc)
            if errno in RETRYABLE_MYSQL_ERRORS and attempt < TRADE_TRANSACTION_ATTEMPTS:
                logger.warning(
                    "Sanal islem tekrar deneniyor (MySQL %s, deneme %s)", errno, attempt
                )
                time.sleep(0.05 * attempt)
                continue
            if isinstance(exc, IntegrityError):
                raise ApiError(409, "TRADE_CONFLICT", "VALIDATION_ERROR: Islem kaydi cakismasi")
            raise ApiError(503, "DATABASE_UNAVAILABLE", "Sanal islem gerceklestirilemedi")
        except SQLAlchemyError:
            raise ApiError(503, "DATABASE_UNAVAILABLE", "Sanal islem gerceklestirilemedi")


def run_trade_transaction(numeric_wallet_id: int, user_id: int, body: TradeRequestCreate):
    request_key = str(body.idempotency_key)
    side_db = body.side.upper()

    # Cuzdan kilidi butun islemleri seri hale getirir: bakiye,
    # pozisyon, tekrar anahtari ve trade ayni transaction icindedir.
    with engine.begin() as connection:
        wallet = connection.execute(
            text("""
                SELECT wallet_id, user_id, currency, cash_balance, realized_pnl
                FROM wallets
                WHERE wallet_id = :wid AND user_id = :uid
                FOR UPDATE
            """),
            {"wid": numeric_wallet_id, "uid": user_id},
        ).mappings().first()
        if wallet is None:
            # Var olmayan ve baskasina ait cuzdan ayni yaniti alir.
            raise ApiError(404, "WALLET_NOT_FOUND", "Cuzdan bulunamadi")

        # Ayni anahtar / ayni istek tekrarinda onceki trade'i dondur.
        previous = connection.execute(
            text("""
                SELECT trade_id, wallet_id, symbol, side, quantity,
                       price, total_amount, currency, quote_as_of,
                       executed_at, idempotency_key
                FROM trades
                WHERE wallet_id = :wid AND idempotency_key = :key
                LIMIT 1
            """),
            {"wid": numeric_wallet_id, "key": request_key},
        ).mappings().first()
        if previous is not None:
            same_request = (
                previous["symbol"] == body.symbol
                and previous["side"] == side_db
                and int(previous["quantity"]) == body.quantity
            )
            if not same_request:
                raise HTTPException(status_code=409, detail="IDEMPOTENCY_CONFLICT")
            return JSONResponse(status_code=200, content=trade_to_contract(previous))

        if wallet["currency"] != "TRY":
            raise HTTPException(status_code=409, detail="VALIDATION_ERROR: Sadece TRY")

        stock = connection.execute(
            text("""
                SELECT symbol FROM stocks
                WHERE symbol = :symbol AND is_active = TRUE
            """),
            {"symbol": body.symbol},
        ).first()
        if stock is None:
            raise ApiError(400, "UNKNOWN_SYMBOL", "VALIDATION_ERROR: Gecersiz hisse")

        quote = connection.execute(
            text("""
                SELECT price, currency, as_of, provider, is_delayed
                FROM quotes
                WHERE symbol = :symbol
                ORDER BY as_of DESC, id DESC
                LIMIT 1
            """),
            {"symbol": body.symbol},
        ).mappings().first()
        if quote is None:
            raise HTTPException(status_code=409, detail="STALE_QUOTE: Fiyat bulunamadi")

        # Test/mock saglayici bilgileriyle gercek emir gerceklestirme.
        # Yalnizca yetkilendirilmis gercek saglayicilar kabul edilir.
        allowed_providers = {
            name.strip().upper()
            for name in os.getenv("TRADE_ALLOWED_QUOTE_PROVIDERS", "").split(",")
            if name.strip()
        }
        if not allowed_providers or str(quote["provider"]).upper() not in allowed_providers:
            raise HTTPException(status_code=409, detail="STALE_QUOTE: Onayli fiyat saglayicisi yok")

        db_utc_now = connection.execute(
            text("SELECT UTC_TIMESTAMP(6)")
        ).scalar_one().replace(tzinfo=timezone.utc)
        quote_time = quote["as_of"].replace(tzinfo=timezone.utc)
        age_seconds = (db_utc_now - quote_time).total_seconds()
        allow_delayed_demo = os.getenv("TRADE_DEMO_ALLOW_DELAYED", "").strip().lower() in ("1", "true", "yes")
        if not allow_delayed_demo and (bool(quote["is_delayed"]) or not (0 <= age_seconds <= MAX_QUOTE_AGE_SECONDS)):
            raise HTTPException(status_code=409, detail="STALE_QUOTE")
        if quote["currency"] != wallet["currency"]:
            raise HTTPException(status_code=409, detail="VALIDATION_ERROR: Para birimi uyusmuyor")

        price = Decimal(str(quote["price"]))
        if not price.is_finite() or price <= 0:
            raise HTTPException(status_code=409, detail="VALIDATION_ERROR: Gecersiz fiyat")
        gross = money_round(price * body.quantity)
        balance = Decimal(str(wallet["cash_balance"]))
        total_realized = Decimal(str(wallet["realized_pnl"]))

        # Birden fazla pozisyon anomalisini gizlemiyoruz.
        positions = connection.execute(
            text("""
                SELECT position_id, quantity, average_cost
                FROM positions
                WHERE wallet_id = :wid AND symbol = :symbol
                FOR UPDATE
            """),
            {"wid": numeric_wallet_id, "symbol": body.symbol},
        ).mappings().all()
        if len(positions) > 1:
            raise ApiError(503, "POSITION_INTEGRITY_ERROR", "Pozisyon butunlugu hatasi")
        position = positions[0] if positions else None
        old_qty = int(position["quantity"]) if position else 0
        old_avg = Decimal(str(position["average_cost"])) if position else Decimal("0")

        realized = Decimal("0.00")
        if body.side == "buy":
            if balance < gross:
                raise HTTPException(status_code=409, detail="INSUFFICIENT_FUNDS")
            new_qty = old_qty + body.quantity
            new_avg = cost_round(
                (old_avg * old_qty + price * body.quantity) / Decimal(new_qty)
            )
            if position:
                connection.execute(
                    text("""
                        UPDATE positions SET quantity = :qty,
                            average_cost = :avg
                        WHERE position_id = :pid
                    """),
                    {"qty": new_qty, "avg": new_avg, "pid": position["position_id"]},
                )
            else:
                connection.execute(
                    text("""
                        INSERT INTO positions (wallet_id, symbol, quantity, average_cost)
                        VALUES (:wid, :symbol, :qty, :avg)
                    """),
                    {"wid": numeric_wallet_id, "symbol": body.symbol,
                     "qty": new_qty, "avg": new_avg},
                )
            balance = money_round(balance - gross)
        else:
            if old_qty < body.quantity:
                raise HTTPException(status_code=409, detail="INSUFFICIENT_POSITION")
            realized = money_round(Decimal(body.quantity) * (price - old_avg))
            remain = old_qty - body.quantity
            if remain == 0:
                connection.execute(
                    text("DELETE FROM positions WHERE position_id = :pid"),
                    {"pid": position["position_id"]},
                )
            else:
                connection.execute(
                    text("UPDATE positions SET quantity = :qty WHERE position_id = :pid"),
                    {"qty": remain, "pid": position["position_id"]},
                )
            balance = money_round(balance + gross)
            total_realized = money_round(total_realized + realized)

        connection.execute(
            text("""
                UPDATE wallets
                SET cash_balance = :cash, realized_pnl = :pnl
                WHERE wallet_id = :wid
            """),
            {"cash": balance, "pnl": total_realized, "wid": numeric_wallet_id},
        )
        result = connection.execute(
            text("""
                INSERT INTO trades
                  (wallet_id, symbol, side, quantity, price, total_amount,
                   realized_pnl, idempotency_key, currency, quote_as_of)
                VALUES
                  (:wid, :symbol, :side, :qty, :price, :gross,
                   :realized, :key, :currency, :quote_at)
            """),
            {"wid": numeric_wallet_id, "symbol": body.symbol,
             "side": side_db, "qty": body.quantity, "price": price,
             "gross": gross, "realized": realized, "key": request_key,
             "currency": wallet["currency"],
             "quote_at": quote["as_of"]},
        )
        saved_trade = connection.execute(
            text("""
                SELECT trade_id, wallet_id, symbol, side, quantity,
                       price, total_amount, currency, quote_as_of,
                       executed_at, idempotency_key
                FROM trades WHERE trade_id = :id
            """),
            {"id": int(result.lastrowid)},
        ).mappings().one()
        return JSONResponse(status_code=201, content=trade_to_contract(saved_trade))


# ==================================================
# HAFTA 3 / GOREV 2 - ISLEM GECMISI VE PORTFOY DEGERI
# ==================================================

# Yeni API'lerde cuzdan kimligini ayni sekilde kontrol ediyoruz.
def parse_wallet_id(wallet_id: str) -> int:
    match = re.fullmatch(r"wallet:([1-9][0-9]*)", wallet_id)
    if match is None:
        raise ApiError(400, "INVALID_WALLET_ID", "Gecersiz cuzdan kimligi. Ornek: wallet:1")
    return int(match.group(1))


# Kullanici sadece kendi cuzdanina ait verileri gorebilir.
def get_owned_wallet(connection, numeric_wallet_id: int, user_id: int):
    wallet = connection.execute(
        text("""
            SELECT wallet_id, currency, cash_balance, realized_pnl, updated_at
            FROM wallets
            WHERE wallet_id = :wallet_id AND user_id = :user_id
        """),
        {"wallet_id": numeric_wallet_id, "user_id": user_id}
    ).mappings().first()

    if wallet is None:
        # Var olmayan ve baskasina ait cuzdan ayni yaniti alir.
        raise ApiError(404, "WALLET_NOT_FOUND", "Cuzdan bulunamadi")
    return wallet


# Yapilan alis ve satis islemlerini en yeniden eskiye listeler.
@app.get("/api/v1/wallets/{wallet_id}/trades", tags=["Wallets"])
def get_trade_history(
    wallet_id: str,
    limit: int = Query(default=20, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    user_id: int = Depends(current_user_id)
):
    numeric_wallet_id = parse_wallet_id(wallet_id)

    try:
        with engine.connect() as connection:
            # Listeye erismeden once cuzdan sahibini dogruluyoruz.
            get_owned_wallet(connection, numeric_wallet_id, user_id)

            total = connection.execute(
                text("SELECT COUNT(*) FROM trades WHERE wallet_id = :wallet_id"),
                {"wallet_id": numeric_wallet_id}
            ).scalar_one()

            rows = connection.execute(
                text("""
                    SELECT trade_id, wallet_id, symbol, side, quantity,
                           price, total_amount, realized_pnl, currency,
                           quote_as_of, executed_at, idempotency_key
                    FROM trades
                    WHERE wallet_id = :wallet_id
                    ORDER BY executed_at DESC, trade_id DESC
                    LIMIT :limit OFFSET :offset
                """),
                {
                    "wallet_id": numeric_wallet_id,
                    "limit": limit,
                    "offset": offset
                }
            ).mappings().all()

        items = []
        for row in rows:
            trade = trade_to_contract(row)
            # Her satisin kendi gerceklesen kar/zarari.
            trade["realized_pnl"] = format(
                Decimal(str(row["realized_pnl"])), ".2f"
            )
            items.append(trade)

        return {
            "schema_version": "1.0",
            "wallet_id": f"wallet:{numeric_wallet_id}",
            "total": int(total),
            "limit": limit,
            "offset": offset,
            "has_more": offset + len(items) < int(total),
            "items": items
        }

    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(
            status_code=503,
            code="DATABASE_UNAVAILABLE",
            detail="Islem gecmisi su anda alinamiyor"
        )


# Kayitli en son fiyatlarla cuzdanin degerini hesaplar.
# Fiyat eski veya test verisiyse bunu ayrica belirtiyoruz.
@app.get("/api/v1/wallets/{wallet_id}/valuation", tags=["Wallets"])
def get_wallet_valuation(
    wallet_id: str,
    user_id: int = Depends(current_user_id)
):
    numeric_wallet_id = parse_wallet_id(wallet_id)

    try:
        with engine.connect() as connection:
            wallet = get_owned_wallet(connection, numeric_wallet_id, user_id)

            # Her pozisyonu o hisseye ait son kayitli fiyatla eslestiriyoruz.
            rows = connection.execute(
                text("""
                    SELECT p.symbol, p.quantity, p.average_cost,
                           q.price AS last_price,
                           q.currency AS quote_currency,
                           q.as_of AS quote_as_of,
                           q.provider AS provider,
                           q.is_delayed AS is_delayed
                    FROM positions p
                    LEFT JOIN quotes q ON q.id = (
                        SELECT q2.id
                        FROM quotes q2
                        WHERE q2.symbol = p.symbol
                        ORDER BY q2.as_of DESC, q2.id DESC
                        LIMIT 1
                    )
                    WHERE p.wallet_id = :wallet_id AND p.quantity > 0
                    ORDER BY p.symbol
                """),
                {"wallet_id": numeric_wallet_id}
            ).mappings().all()

        now = datetime.now(timezone.utc)
        currency = wallet["currency"]
        cash = money_round(Decimal(str(wallet["cash_balance"])))
        realized = money_round(Decimal(str(wallet["realized_pnl"])))
        total_cost = Decimal("0.00")
        priced_value = Decimal("0.00")
        complete = True
        all_current = True
        position_items = []
        warnings = []

        for row in rows:
            quantity = int(row["quantity"])
            avg_cost = Decimal(str(row["average_cost"]))
            cost = money_round(avg_cost * quantity)
            total_cost += cost

            item = {
                "symbol": row["symbol"],
                "quantity": quantity,
                "average_cost": format(avg_cost, ".6f"),
                "cost_basis": format(cost, ".2f"),
                "last_price": None,
                "market_value": None,
                "unrealized_pnl": None,
                "unrealized_pnl_percent": None,
                "quote_as_of": None,
                "provider": None,
                "is_delayed": None,
                "price_is_stale": None,
                "price_is_test": None,
                "price_status": "missing"
            }

            # Olmayan ya da farkli para birimindeki fiyatla hesap yapmiyoruz.
            if row["last_price"] is None:
                complete = False
                all_current = False
                warnings.append(f"{row['symbol']}: kayitli fiyat bulunamadi")
                position_items.append(item)
                continue

            if row["quote_currency"] != currency:
                complete = False
                all_current = False
                item["price_status"] = "currency_mismatch"
                warnings.append(f"{row['symbol']}: fiyat para birimi uyusmuyor")
                position_items.append(item)
                continue

            price = Decimal(str(row["last_price"]))
            if not price.is_finite() or price <= 0:
                complete = False
                all_current = False
                item["price_status"] = "invalid"
                warnings.append(f"{row['symbol']}: gecersiz fiyat")
                position_items.append(item)
                continue

            quote_time = row["quote_as_of"]
            quote_time = (
                quote_time.replace(tzinfo=timezone.utc)
                if quote_time.tzinfo is None
                else quote_time.astimezone(timezone.utc)
            )
            age_seconds = (now - quote_time).total_seconds()
            is_delayed = bool(row["is_delayed"])
            is_test = str(row["provider"]).upper() == "TEST"
            is_stale = (
                age_seconds < 0
                or age_seconds > MAX_QUOTE_AGE_SECONDS
                or is_delayed
            )

            value = money_round(price * quantity)
            pnl = money_round((price - avg_cost) * quantity)
            pnl_percent = (
                (pnl / cost * Decimal("100")).quantize(
                    MONEY_STEP, rounding=ROUND_HALF_UP
                )
                if cost > 0 else None
            )
            priced_value += value

            item.update({
                "last_price": format(price, ".6f"),
                "market_value": format(value, ".2f"),
                "unrealized_pnl": format(pnl, ".2f"),
                "unrealized_pnl_percent": (
                    format(pnl_percent, ".2f")
                    if pnl_percent is not None else None
                ),
                "quote_as_of": format_datetime(quote_time),
                "provider": row["provider"],
                "is_delayed": is_delayed,
                "price_is_stale": is_stale,
                "price_is_test": is_test,
                "price_status": (
                    "test" if is_test else "stale" if is_stale else "current"
                )
            })
            if is_stale or is_test:
                all_current = False
                warnings.append(
                    f"{row['symbol']}: son fiyat eski/gecikmeli veya test verisi"
                )
            position_items.append(item)

        total_cost = money_round(total_cost)
        priced_value = money_round(priced_value)

        # Tek bir hissede bile fiyat eksikse toplam degeri tahmin etmiyoruz.
        portfolio_value = money_round(cash + priced_value) if complete else None
        unrealized = money_round(priced_value - total_cost) if complete else None
        unrealized_percent = (
            (unrealized / total_cost * Decimal("100")).quantize(
                MONEY_STEP, rounding=ROUND_HALF_UP
            )
            if complete and total_cost > 0 else None
        )

        return {
            "schema_version": "1.0",
            "wallet_id": f"wallet:{numeric_wallet_id}",
            "currency": currency,
            "cash_balance": format(cash, ".2f"),
            "realized_pnl": format(realized, ".2f"),
            "positions_cost": format(total_cost, ".2f"),
            "priced_positions_value": format(priced_value, ".2f"),
            "positions_value": (
                format(priced_value, ".2f") if complete else None
            ),
            "portfolio_value": (
                format(portfolio_value, ".2f")
                if portfolio_value is not None else None
            ),
            "unrealized_pnl": (
                format(unrealized, ".2f") if unrealized is not None else None
            ),
            "unrealized_pnl_percent": (
                format(unrealized_percent, ".2f")
                if unrealized_percent is not None else None
            ),
            "valuation_complete": complete,
            "valuation_is_current": complete and all_current and bool(rows),
            "valuation_basis": "latest_stored_quote",
            "calculated_at": format_datetime(now),
            "positions": position_items,
            "warnings": warnings
        }

    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(
            status_code=503,
            code="DATABASE_UNAVAILABLE",
            detail="Portfoy degeri su anda hesaplanamiyor"
        )


# ==================================================
# EK TABLOLAR: OTURUMLAR (COKLU CIHAZ) VE LIMIT EMIRLER
# ==================================================

_EXTRA_TABLES_READY = False


def _ensure_extra_tables(connection):
    global _EXTRA_TABLES_READY
    if _EXTRA_TABLES_READY:
        return
    connection.execute(text("""
        CREATE TABLE IF NOT EXISTS user_sessions (
            session_id VARCHAR(64) PRIMARY KEY,
            user_id BIGINT NOT NULL,
            device_name VARCHAR(120) NOT NULL,
            ip_address VARCHAR(64) DEFAULT '',
            created_at DATETIME NOT NULL,
            last_seen_at DATETIME NOT NULL,
            revoked_at DATETIME NULL,
            INDEX idx_user_sessions_user (user_id, revoked_at)
        )
    """))
    connection.execute(text("""
        CREATE TABLE IF NOT EXISTS limit_orders (
            order_id BIGINT AUTO_INCREMENT PRIMARY KEY,
            wallet_id BIGINT NOT NULL,
            user_id BIGINT NOT NULL,
            symbol VARCHAR(15) NOT NULL,
            side VARCHAR(10) NOT NULL,
            order_type VARCHAR(24) NOT NULL,
            quantity INT NOT NULL,
            trigger_price DECIMAL(18, 6) NOT NULL,
            status VARCHAR(20) NOT NULL DEFAULT 'PENDING',
            executed_price DECIMAL(18, 6) NULL,
            error_message VARCHAR(255) NULL,
            created_at DATETIME NOT NULL,
            executed_at DATETIME NULL,
            INDEX idx_limit_orders_symbol_status (symbol, status),
            INDEX idx_limit_orders_wallet (wallet_id, status)
        )
    """))
    connection.execute(text("""
        CREATE TABLE IF NOT EXISTS user_token_revocations (
            user_id BIGINT PRIMARY KEY,
            revoked_before DATETIME NOT NULL
        )
    """))
    connection.execute(text("""
        CREATE TABLE IF NOT EXISTS trade_automations (
            automation_id BIGINT AUTO_INCREMENT PRIMARY KEY,
            wallet_id BIGINT NOT NULL,
            user_id BIGINT NOT NULL,
            symbol VARCHAR(15) NOT NULL,
            quantity INT NOT NULL,
            buy_price DECIMAL(18, 6) NULL,
            sell_price DECIMAL(18, 6) NULL,
            stop_loss_price DECIMAL(18, 6) NULL,
            repeat_cycle BOOLEAN NOT NULL DEFAULT FALSE,
            status VARCHAR(24) NOT NULL DEFAULT 'WAITING_BUY',
            last_buy_price DECIMAL(18, 6) NULL,
            last_sell_price DECIMAL(18, 6) NULL,
            cycles_completed INT NOT NULL DEFAULT 0,
            error_message VARCHAR(255) NULL,
            created_at DATETIME NOT NULL,
            updated_at DATETIME NOT NULL,
            INDEX idx_trade_automations_symbol_status (symbol, status),
            INDEX idx_trade_automations_wallet (wallet_id, status)
        )
    """))
    _EXTRA_TABLES_READY = True


# ==================================================
# SIFRE DEGISTIRME VE COKLU CIHAZ OTURUM YONETIMI
# ==================================================

class ChangePasswordRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    current_password: str = Field(min_length=1, max_length=128)
    new_password: str = Field(min_length=8, max_length=128)


@app.post("/api/v1/users/change-password", tags=["Users"])
def change_password(
    body: ChangePasswordRequest,
    user_id: int = Depends(current_user_id),
):
    if body.current_password == body.new_password:
        raise ApiError(422, "SAME_PASSWORD", "Yeni sifre mevcut sifre ile ayni olamaz")
    try:
        with engine.begin() as connection:
            user = connection.execute(
                text("SELECT id, password_hash FROM users WHERE id = :uid"),
                {"uid": user_id},
            ).mappings().first()
            if user is None:
                raise ApiError(401, "UNAUTHORIZED", "Kullanici bulunamadi")
            if not password_hasher.verify(body.current_password, user["password_hash"]):
                raise ApiError(400, "INVALID_PASSWORD", "Mevcut sifre hatali")
            new_hash = password_hasher.hash(body.new_password)
            connection.execute(
                text("UPDATE users SET password_hash = :h WHERE id = :uid"),
                {"h": new_hash, "uid": user_id},
            )
        return {"status": "ok", "message": "Sifre basariyla guncellendi"}
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Sifre su anda degistirilemiyor")


class ChangeEmailRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    current_password: str = Field(min_length=1, max_length=128)
    new_email: EmailStr


@app.post("/api/v1/users/change-email", tags=["Users"])
def change_email(
    body: ChangeEmailRequest,
    user_id: int = Depends(current_user_id),
):
    new_email = str(body.new_email).strip().lower()
    try:
        with engine.begin() as connection:
            user = connection.execute(
                text("SELECT id, email, password_hash FROM users WHERE id = :uid"),
                {"uid": user_id},
            ).mappings().first()
            if user is None:
                raise ApiError(401, "UNAUTHORIZED", "Kullanici bulunamadi")
            if not password_hasher.verify(body.current_password, user["password_hash"]):
                raise ApiError(400, "INVALID_PASSWORD", "Mevcut sifre hatali")
            if str(user["email"]).strip().lower() == new_email:
                raise ApiError(422, "SAME_EMAIL", "Yeni e-posta mevcut e-posta ile ayni")
            exists = connection.execute(
                text("SELECT id FROM users WHERE email = :email AND id <> :uid LIMIT 1"),
                {"email": new_email, "uid": user_id},
            ).first()
            if exists is not None:
                raise ApiError(409, "EMAIL_EXISTS", "Bu e-posta adresi zaten kullaniliyor")
            connection.execute(
                text("UPDATE users SET email = :email WHERE id = :uid"),
                {"email": new_email, "uid": user_id},
            )
        return {"status": "ok", "email": new_email, "message": "E-posta basariyla guncellendi"}
    except HTTPException:
        raise
    except IntegrityError:
        raise ApiError(409, "EMAIL_EXISTS", "Bu e-posta adresi zaten kullaniliyor")
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "E-posta su anda degistirilemiyor")


@app.get("/api/v1/users/sessions", tags=["Users"])
def list_user_sessions(
    request: Request,
    x_device_name: str | None = Header(default=None, alias="X-Device-Name"),
    session_info: tuple[int, str | None] = Depends(current_session_info),
):
    user_id, current_sid = session_info
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            rows = connection.execute(
                text("""
                    SELECT session_id, device_name, ip_address, created_at, last_seen_at
                    FROM user_sessions
                    WHERE user_id = :uid AND revoked_at IS NULL
                    ORDER BY last_seen_at DESC
                """),
                {"uid": user_id},
            ).mappings().all()
            if not rows:
                now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
                fallback_sid = current_sid or f"legacy-{user_id}"
                device_name = (x_device_name or "Bu Cihaz").strip()[:120] or "Bu Cihaz"
                ip_addr = (request.headers.get("x-forwarded-for") or "").split(",")[0].strip()
                connection.execute(
                    text("""
                        INSERT IGNORE INTO user_sessions (session_id, user_id, device_name, ip_address, created_at, last_seen_at)
                        VALUES (:sid, :uid, :device, :ip, :now, :now)
                    """),
                    {
                        "sid": fallback_sid,
                        "uid": user_id,
                        "device": device_name,
                        "ip": ip_addr[:64],
                        "now": now_dt,
                    },
                )
                current_sid = fallback_sid
                rows = connection.execute(
                    text("""
                        SELECT session_id, device_name, ip_address, created_at, last_seen_at
                        FROM user_sessions
                        WHERE user_id = :uid AND revoked_at IS NULL
                        ORDER BY last_seen_at DESC
                    """),
                    {"uid": user_id},
                ).mappings().all()
        items = [
            {
                "session_id": r["session_id"],
                "device_name": r["device_name"],
                "ip_address": r["ip_address"] or "",
                "created_at": format_datetime(r["created_at"]),
                "last_seen_at": format_datetime(r["last_seen_at"]),
                "is_current": r["session_id"] == current_sid or len(rows) == 1,
            }
            for r in rows
        ]
        return {"sessions": items, "count": len(items)}
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Aktif cihazlar alinamadi")


@app.post("/api/v1/users/sessions/logout-all", tags=["Users"])
def logout_all_sessions(user_id: int = Depends(current_user_id)):
    now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            connection.execute(
                text("""
                    INSERT INTO user_token_revocations (user_id, revoked_before)
                    VALUES (:uid, :now)
                    ON DUPLICATE KEY UPDATE revoked_before = VALUES(revoked_before)
                """),
                {"uid": user_id, "now": now_dt},
            )
            res = connection.execute(
                text("""
                    UPDATE user_sessions
                    SET revoked_at = :now
                    WHERE user_id = :uid AND revoked_at IS NULL
                """),
                {"now": now_dt, "uid": user_id},
            )
        return {"status": "ok", "revoked_count": int(res.rowcount or 0)}
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Oturumlar kapatilamadi")


@app.delete("/api/v1/users/sessions/{session_id}", tags=["Users"])
def revoke_single_session(
    session_id: str,
    user_id: int = Depends(current_user_id),
):
    now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            res = connection.execute(
                text("""
                    UPDATE user_sessions
                    SET revoked_at = :now
                    WHERE session_id = :sid AND user_id = :uid AND revoked_at IS NULL
                """),
                {"now": now_dt, "sid": session_id, "uid": user_id},
            )
            if not res.rowcount:
                raise ApiError(404, "SESSION_NOT_FOUND", "Oturum bulunamadi")
        return {"status": "ok", "session_id": session_id}
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Oturum kapatilamadi")


# ==================================================
# PARA YATIRMA (SANAL BAKIYE EKLEME)
# ==================================================

class DepositRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    amount: Decimal = Field(gt=Decimal("0"), le=Decimal("10000000"))


@app.post("/api/v1/wallets/{wallet_id}/deposit", tags=["Wallets"])
def deposit_to_wallet(
    wallet_id: str,
    body: DepositRequest,
    user_id: int = Depends(current_user_id),
):
    numeric_wallet_id = parse_wallet_id(wallet_id)
    amount = money_round(body.amount)
    if amount <= Decimal("0"):
        raise ApiError(422, "INVALID_AMOUNT", "Tutar sifirdan buyuk olmali")
    try:
        with engine.begin() as connection:
            wallet = connection.execute(
                text("""
                    SELECT wallet_id, currency, cash_balance
                    FROM wallets
                    WHERE wallet_id = :wid AND user_id = :uid
                    FOR UPDATE
                """),
                {"wid": numeric_wallet_id, "uid": user_id},
            ).mappings().first()
            if wallet is None:
                raise ApiError(404, "WALLET_NOT_FOUND", "Cuzdan bulunamadi")
            new_balance = money_round(Decimal(str(wallet["cash_balance"])) + amount)
            connection.execute(
                text("UPDATE wallets SET cash_balance = :bal WHERE wallet_id = :wid"),
                {"bal": new_balance, "wid": numeric_wallet_id},
            )
        return {
            "wallet_id": f"wallet:{numeric_wallet_id}",
            "deposited_amount": format(amount, ".2f"),
            "cash_balance": format(new_balance, ".2f"),
            "currency": wallet["currency"],
        }
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Para ekleme islemi tamamlanamadi")


# ==================================================
# LIMIT EMIRLER (LIMIT ALIM / KAR AL / ZARAR DURDUR)
# ==================================================

class LimitOrderCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")
    symbol: str = Field(min_length=1, max_length=15)
    side: Literal["BUY", "SELL"]
    order_type: Literal["LIMIT_BUY", "TAKE_PROFIT_SELL", "STOP_LOSS_SELL"]
    quantity: int = Field(gt=0, le=1000000)
    trigger_price: Decimal = Field(gt=Decimal("0"), le=Decimal("10000000"))

    @field_validator("symbol")
    @classmethod
    def norm_symbol(cls, v: str) -> str:
        s = v.strip().upper()
        if not re.fullmatch(r"[A-Z0-9]{1,15}", s):
            raise ValueError("Gecersiz hisse kodu")
        return s

    @model_validator(mode="after")
    def check_consistency(self):
        if self.order_type == "LIMIT_BUY" and self.side != "BUY":
            raise ValueError("LIMIT_BUY icin side BUY olmali")
        if self.order_type in ("TAKE_PROFIT_SELL", "STOP_LOSS_SELL") and self.side != "SELL":
            raise ValueError("Satis emri icin side SELL olmali")
        return self


def _serialize_limit_order(row) -> dict:
    return {
        "order_id": int(row["order_id"]),
        "wallet_id": f"wallet:{row['wallet_id']}",
        "symbol": row["symbol"],
        "side": row["side"],
        "order_type": row["order_type"],
        "quantity": int(row["quantity"]),
        "trigger_price": format(Decimal(str(row["trigger_price"])), ".2f"),
        "status": row["status"],
        "executed_price": (
            format(Decimal(str(row["executed_price"])), ".2f")
            if row["executed_price"] is not None else None
        ),
        "error_message": row["error_message"],
        "created_at": format_datetime(row["created_at"]),
        "executed_at": format_datetime(row["executed_at"]),
    }


def _execute_single_limit_order(connection, order_row, price: Decimal, quote_time: datetime):
    wid = int(order_row["wallet_id"])
    uid = int(order_row["user_id"])
    symbol = order_row["symbol"]
    side = order_row["side"]
    qty = int(order_row["quantity"])
    now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
    total = money_round(price * Decimal(qty))

    wallet = connection.execute(
        text("""
            SELECT wallet_id, currency, cash_balance, realized_pnl
            FROM wallets WHERE wallet_id = :wid AND user_id = :uid FOR UPDATE
        """),
        {"wid": wid, "uid": uid},
    ).mappings().first()
    if wallet is None:
        connection.execute(
            text("UPDATE limit_orders SET status='FAILED', error_message='Cuzdan bulunamadi', executed_at=:now WHERE order_id=:oid"),
            {"now": now_dt, "oid": order_row["order_id"]},
        )
        return

    cash = Decimal(str(wallet["cash_balance"]))
    realized = Decimal(str(wallet["realized_pnl"]))

    pos = connection.execute(
        text("SELECT quantity, average_cost FROM positions WHERE wallet_id=:wid AND symbol=:sym FOR UPDATE"),
        {"wid": wid, "sym": symbol},
    ).mappings().first()
    cur_qty = int(pos["quantity"]) if pos else 0
    cur_avg = Decimal(str(pos["average_cost"])) if pos else Decimal("0")

    if side == "BUY":
        if cash < total:
            connection.execute(
                text("UPDATE limit_orders SET status='FAILED', error_message='Yetersiz bakiye', executed_at=:now WHERE order_id=:oid"),
                {"now": now_dt, "oid": order_row["order_id"]},
            )
            return
        new_cash = money_round(cash - total)
        new_qty = cur_qty + qty
        new_avg = ((Decimal(cur_qty) * cur_avg + total) / Decimal(new_qty)).quantize(Decimal("0.000001"), rounding=ROUND_HALF_UP)
        connection.execute(
            text("UPDATE wallets SET cash_balance=:bal WHERE wallet_id=:wid"),
            {"bal": new_cash, "wid": wid},
        )
        if pos is None:
            connection.execute(
                text("INSERT INTO positions (wallet_id, symbol, quantity, average_cost) VALUES (:wid, :sym, :qty, :avg)"),
                {"wid": wid, "sym": symbol, "qty": new_qty, "avg": new_avg},
            )
        else:
            connection.execute(
                text("UPDATE positions SET quantity=:qty, average_cost=:avg WHERE wallet_id=:wid AND symbol=:sym"),
                {"qty": new_qty, "avg": new_avg, "wid": wid, "sym": symbol},
            )
    else:
        if cur_qty < qty:
            connection.execute(
                text("UPDATE limit_orders SET status='FAILED', error_message='Yetersiz hisse adedi', executed_at=:now WHERE order_id=:oid"),
                {"now": now_dt, "oid": order_row["order_id"]},
            )
            return
        new_cash = money_round(cash + total)
        trade_pnl = money_round((price - cur_avg) * Decimal(qty))
        new_realized = money_round(realized + trade_pnl)
        new_qty = cur_qty - qty
        connection.execute(
            text("UPDATE wallets SET cash_balance=:bal, realized_pnl=:rpnl WHERE wallet_id=:wid"),
            {"bal": new_cash, "rpnl": new_realized, "wid": wid},
        )
        if new_qty == 0:
            connection.execute(
                text("DELETE FROM positions WHERE wallet_id=:wid AND symbol=:sym"),
                {"wid": wid, "sym": symbol},
            )
        else:
            connection.execute(
                text("UPDATE positions SET quantity=:qty WHERE wallet_id=:wid AND symbol=:sym"),
                {"qty": new_qty, "wid": wid, "sym": symbol},
            )

    connection.execute(
        text("""
            INSERT INTO trades (
                wallet_id, symbol, side, quantity, price, total_amount,
                currency, quote_as_of, executed_at, idempotency_key
            ) VALUES (
                :wid, :sym, :side, :qty, :price, :total,
                'TRY', :qasof, :now, :ikey
            )
        """),
        {
            "wid": wid,
            "sym": symbol,
            "side": side,
            "qty": qty,
            "price": price,
            "total": total,
            "qasof": quote_time,
            "now": now_dt,
            "ikey": f"limit-order-{order_row['order_id']}",
        },
    )
    connection.execute(
        text("""
            UPDATE limit_orders
            SET status='EXECUTED', executed_price=:price, executed_at=:now
            WHERE order_id=:oid
        """),
        {"price": price, "now": now_dt, "oid": order_row["order_id"]},
    )


def _process_limit_orders_for_symbol(connection, symbol: str, latest_price: Decimal, quote_time: datetime):
    _ensure_extra_tables(connection)
    pending = connection.execute(
        text("""
            SELECT order_id, wallet_id, user_id, symbol, side, order_type, quantity, trigger_price
            FROM limit_orders
            WHERE symbol = :sym AND status = 'PENDING'
            ORDER BY order_id ASC
        """),
        {"sym": symbol},
    ).mappings().all()
    for order in pending:
        trig = Decimal(str(order["trigger_price"]))
        otype = order["order_type"]
        triggered = (
            (otype == "LIMIT_BUY" and latest_price <= trig)
            or (otype == "TAKE_PROFIT_SELL" and latest_price >= trig)
            or (otype == "STOP_LOSS_SELL" and latest_price <= trig)
        )
        if triggered:
            _execute_single_limit_order(connection, order, latest_price, quote_time)


@app.post("/api/v1/wallets/{wallet_id}/limit-orders", tags=["Wallets"], status_code=201)
def create_limit_order(
    wallet_id: str,
    body: LimitOrderCreate,
    user_id: int = Depends(current_user_id),
):
    numeric_wallet_id = parse_wallet_id(wallet_id)
    now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            get_owned_wallet(connection, numeric_wallet_id, user_id)
            stock = connection.execute(
                text("SELECT symbol FROM stocks WHERE symbol=:sym AND is_active=TRUE"),
                {"sym": body.symbol},
            ).first()
            if stock is None:
                raise ApiError(404, "STOCK_NOT_FOUND", "Hisse bulunamadi")

            if body.side == "SELL":
                pos = connection.execute(
                    text("SELECT quantity FROM positions WHERE wallet_id=:wid AND symbol=:sym"),
                    {"wid": numeric_wallet_id, "sym": body.symbol},
                ).mappings().first()
                if pos is None or int(pos["quantity"]) < body.quantity:
                    raise ApiError(409, "INSUFFICIENT_POSITION", "Yetersiz hisse adedi")

            res = connection.execute(
                text("""
                    INSERT INTO limit_orders (
                        wallet_id, user_id, symbol, side, order_type, quantity,
                        trigger_price, status, created_at
                    ) VALUES (
                        :wid, :uid, :sym, :side, :otype, :qty,
                        :trig, 'PENDING', :now
                    )
                """),
                {
                    "wid": numeric_wallet_id,
                    "uid": user_id,
                    "sym": body.symbol,
                    "side": body.side,
                    "otype": body.order_type,
                    "qty": body.quantity,
                    "trig": body.trigger_price,
                    "now": now_dt,
                },
            )
            oid = int(res.lastrowid)

            # Guncel fiyat zaten tetikliyorsa hemen uygula.
            q = connection.execute(
                text("SELECT price, as_of FROM quotes WHERE symbol=:sym ORDER BY as_of DESC, id DESC LIMIT 1"),
                {"sym": body.symbol},
            ).mappings().first()
            if q is not None:
                _process_limit_orders_for_symbol(
                    connection, body.symbol, Decimal(str(q["price"])), q["as_of"]
                )

            row = connection.execute(
                text("SELECT * FROM limit_orders WHERE order_id=:oid"),
                {"oid": oid},
            ).mappings().first()
        return _serialize_limit_order(row)
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Limit emir olusturulamadi")


@app.get("/api/v1/wallets/{wallet_id}/limit-orders", tags=["Wallets"])
def list_limit_orders(
    wallet_id: str,
    user_id: int = Depends(current_user_id),
):
    numeric_wallet_id = parse_wallet_id(wallet_id)
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            get_owned_wallet(connection, numeric_wallet_id, user_id)
            rows = connection.execute(
                text("""
                    SELECT * FROM limit_orders
                    WHERE wallet_id = :wid AND user_id = :uid
                    ORDER BY created_at DESC, order_id DESC
                    LIMIT 100
                """),
                {"wid": numeric_wallet_id, "uid": user_id},
            ).mappings().all()
        return {"orders": [_serialize_limit_order(r) for r in rows]}
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Limit emirler alinamadi")


@app.delete("/api/v1/wallets/{wallet_id}/limit-orders/{order_id}", tags=["Wallets"])
def cancel_limit_order(
    wallet_id: str,
    order_id: int,
    user_id: int = Depends(current_user_id),
):
    numeric_wallet_id = parse_wallet_id(wallet_id)
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            get_owned_wallet(connection, numeric_wallet_id, user_id)
            res = connection.execute(
                text("""
                    UPDATE limit_orders
                    SET status = 'CANCELLED'
                    WHERE order_id = :oid AND wallet_id = :wid AND user_id = :uid AND status = 'PENDING'
                """),
                {"oid": order_id, "wid": numeric_wallet_id, "uid": user_id},
            )
            if not res.rowcount:
                raise ApiError(404, "ORDER_NOT_FOUND", "Bekleyen limit emir bulunamadi")
        return {"status": "ok", "order_id": order_id}
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Limit emir iptal edilemedi")


# ==================================================
# AL-SAT OTOMASYONLARI (SU FIYATTAN AL, SU FIYATTAN SAT)
# ==================================================

class TradeAutomationCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")
    symbol: str = Field(min_length=1, max_length=15)
    quantity: int = Field(gt=0, le=1000000)
    buy_price: Decimal | None = Field(default=None, gt=Decimal("0"), le=Decimal("10000000"))
    sell_price: Decimal | None = Field(default=None, gt=Decimal("0"), le=Decimal("10000000"))
    stop_loss_price: Decimal | None = Field(default=None, gt=Decimal("0"), le=Decimal("10000000"))
    repeat_cycle: bool = False

    @field_validator("symbol")
    @classmethod
    def norm_auto_symbol(cls, v: str) -> str:
        s = v.strip().upper()
        if not re.fullmatch(r"[A-Z0-9]{1,15}", s):
            raise ValueError("Gecersiz hisse kodu")
        return s

    @model_validator(mode="after")
    def check_prices(self):
        if self.buy_price is None and self.sell_price is None and self.stop_loss_price is None:
            raise ValueError("En az bir alim, satim veya zarar durdur fiyati girilmelidir")
        if self.buy_price is not None and self.sell_price is not None and self.sell_price <= self.buy_price:
            raise ValueError("Satim hedef fiyati alim fiyatindan yuksek olmalidir")
        if self.buy_price is not None and self.stop_loss_price is not None and self.stop_loss_price >= self.buy_price:
            raise ValueError("Zarar durdur fiyati alim fiyatindan dusuk olmalidir")
        if self.sell_price is not None and self.stop_loss_price is not None and self.stop_loss_price >= self.sell_price:
            raise ValueError("Zarar durdur fiyati satim hedef fiyatindan dusuk olmalidir")
        if self.repeat_cycle and (
            self.buy_price is None or (self.sell_price is None and self.stop_loss_price is None)
        ):
            raise ValueError("Dongusel otomasyon icin hem alim hem satim hedefi belirlenmelidir")
        return self


def _serialize_automation(row) -> dict:
    def _fmt(val):
        return format(Decimal(str(val)), ".2f") if val is not None else None

    return {
        "automation_id": int(row["automation_id"]),
        "wallet_id": f"wallet:{row['wallet_id']}",
        "symbol": row["symbol"],
        "quantity": int(row["quantity"]),
        "buy_price": _fmt(row["buy_price"]),
        "sell_price": _fmt(row["sell_price"]),
        "stop_loss_price": _fmt(row["stop_loss_price"]),
        "repeat_cycle": bool(row["repeat_cycle"]),
        "status": row["status"],
        "last_buy_price": _fmt(row["last_buy_price"]),
        "last_sell_price": _fmt(row["last_sell_price"]),
        "cycles_completed": int(row["cycles_completed"] or 0),
        "error_message": row["error_message"],
        "created_at": format_datetime(row["created_at"]),
        "updated_at": format_datetime(row["updated_at"]),
    }


def _execute_automation_leg(connection, auto_row, side: str, price: Decimal, quote_time: datetime):
    aid = int(auto_row["automation_id"])
    wid = int(auto_row["wallet_id"])
    uid = int(auto_row["user_id"])
    symbol = auto_row["symbol"]
    qty = int(auto_row["quantity"])
    cycles = int(auto_row["cycles_completed"] or 0)
    now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
    total = money_round(price * Decimal(qty))

    wallet = connection.execute(
        text("""
            SELECT wallet_id, currency, cash_balance, realized_pnl
            FROM wallets WHERE wallet_id = :wid AND user_id = :uid FOR UPDATE
        """),
        {"wid": wid, "uid": uid},
    ).mappings().first()
    if wallet is None:
        connection.execute(
            text("UPDATE trade_automations SET status='FAILED', error_message='Cuzdan bulunamadi', updated_at=:now WHERE automation_id=:aid"),
            {"now": now_dt, "aid": aid},
        )
        return

    cash = Decimal(str(wallet["cash_balance"]))
    realized = Decimal(str(wallet["realized_pnl"]))

    pos = connection.execute(
        text("SELECT quantity, average_cost FROM positions WHERE wallet_id=:wid AND symbol=:sym FOR UPDATE"),
        {"wid": wid, "sym": symbol},
    ).mappings().first()
    cur_qty = int(pos["quantity"]) if pos else 0
    cur_avg = Decimal(str(pos["average_cost"])) if pos else Decimal("0")

    if side == "BUY":
        if cash < total:
            connection.execute(
                text("UPDATE trade_automations SET status='FAILED', error_message='Yetersiz bakiye', updated_at=:now WHERE automation_id=:aid"),
                {"now": now_dt, "aid": aid},
            )
            return
        new_cash = money_round(cash - total)
        new_qty = cur_qty + qty
        new_avg = ((Decimal(cur_qty) * cur_avg + total) / Decimal(new_qty)).quantize(
            Decimal("0.000001"), rounding=ROUND_HALF_UP
        )
        connection.execute(
            text("UPDATE wallets SET cash_balance=:bal WHERE wallet_id=:wid"),
            {"bal": new_cash, "wid": wid},
        )
        if pos is None:
            connection.execute(
                text("INSERT INTO positions (wallet_id, symbol, quantity, average_cost) VALUES (:wid, :sym, :qty, :avg)"),
                {"wid": wid, "sym": symbol, "qty": new_qty, "avg": new_avg},
            )
        else:
            connection.execute(
                text("UPDATE positions SET quantity=:qty, average_cost=:avg WHERE wallet_id=:wid AND symbol=:sym"),
                {"qty": new_qty, "avg": new_avg, "wid": wid, "sym": symbol},
            )
        has_sell_leg = auto_row["sell_price"] is not None or auto_row["stop_loss_price"] is not None
        next_status = "WAITING_SELL" if has_sell_leg else "COMPLETED"
        next_cycles = cycles if has_sell_leg else cycles + 1
        ikey = f"auto-{aid}-buy-{cycles + 1}"
        connection.execute(
            text("""
                INSERT INTO trades (
                    wallet_id, symbol, side, quantity, price, total_amount,
                    currency, quote_as_of, executed_at, idempotency_key
                ) VALUES (
                    :wid, :sym, 'BUY', :qty, :price, :total,
                    'TRY', :qasof, :now, :ikey
                )
            """),
            {
                "wid": wid, "sym": symbol, "qty": qty, "price": price,
                "total": total, "qasof": quote_time, "now": now_dt, "ikey": ikey,
            },
        )
        connection.execute(
            text("""
                UPDATE trade_automations
                SET status=:st, last_buy_price=:price, cycles_completed=:cyc,
                    error_message=NULL, updated_at=:now
                WHERE automation_id=:aid
            """),
            {"st": next_status, "price": price, "cyc": next_cycles, "now": now_dt, "aid": aid},
        )
    else:
        if cur_qty < qty:
            connection.execute(
                text("UPDATE trade_automations SET status='FAILED', error_message='Yetersiz hisse adedi', updated_at=:now WHERE automation_id=:aid"),
                {"now": now_dt, "aid": aid},
            )
            return
        new_cash = money_round(cash + total)
        trade_pnl = money_round((price - cur_avg) * Decimal(qty))
        new_realized = money_round(realized + trade_pnl)
        new_qty = cur_qty - qty
        connection.execute(
            text("UPDATE wallets SET cash_balance=:bal, realized_pnl=:rpnl WHERE wallet_id=:wid"),
            {"bal": new_cash, "rpnl": new_realized, "wid": wid},
        )
        if new_qty == 0:
            connection.execute(
                text("DELETE FROM positions WHERE wallet_id=:wid AND symbol=:sym"),
                {"wid": wid, "sym": symbol},
            )
        else:
            connection.execute(
                text("UPDATE positions SET quantity=:qty WHERE wallet_id=:wid AND symbol=:sym"),
                {"qty": new_qty, "wid": wid, "sym": symbol},
            )
        next_cycles = cycles + 1
        repeat = bool(auto_row["repeat_cycle"]) and auto_row["buy_price"] is not None
        next_status = "WAITING_BUY" if repeat else "COMPLETED"
        ikey = f"auto-{aid}-sell-{next_cycles}"
        connection.execute(
            text("""
                INSERT INTO trades (
                    wallet_id, symbol, side, quantity, price, total_amount,
                    realized_pnl, currency, quote_as_of, executed_at, idempotency_key
                ) VALUES (
                    :wid, :sym, 'SELL', :qty, :price, :total,
                    :rpnl, 'TRY', :qasof, :now, :ikey
                )
            """),
            {
                "wid": wid, "sym": symbol, "qty": qty, "price": price,
                "total": total, "rpnl": trade_pnl, "qasof": quote_time,
                "now": now_dt, "ikey": ikey,
            },
        )
        connection.execute(
            text("""
                UPDATE trade_automations
                SET status=:st, last_sell_price=:price, cycles_completed=:cyc,
                    error_message=NULL, updated_at=:now
                WHERE automation_id=:aid
            """),
            {"st": next_status, "price": price, "cyc": next_cycles, "now": now_dt, "aid": aid},
        )


def _process_automations_for_symbol(connection, symbol: str, latest_price: Decimal, quote_time: datetime):
    _ensure_extra_tables(connection)
    active = connection.execute(
        text("""
            SELECT automation_id, wallet_id, user_id, symbol, quantity,
                   buy_price, sell_price, stop_loss_price, repeat_cycle,
                   status, cycles_completed
            FROM trade_automations
            WHERE symbol = :sym AND status IN ('WAITING_BUY', 'WAITING_SELL')
            ORDER BY automation_id ASC
        """),
        {"sym": symbol},
    ).mappings().all()
    for row in active:
        st = row["status"]
        if st == "WAITING_BUY" and row["buy_price"] is not None:
            if latest_price <= Decimal(str(row["buy_price"])):
                _execute_automation_leg(connection, row, "BUY", latest_price, quote_time)
        elif st == "WAITING_SELL":
            hit_tp = row["sell_price"] is not None and latest_price >= Decimal(str(row["sell_price"]))
            hit_sl = row["stop_loss_price"] is not None and latest_price <= Decimal(str(row["stop_loss_price"]))
            if hit_tp or hit_sl:
                _execute_automation_leg(connection, row, "SELL", latest_price, quote_time)


@app.post("/api/v1/wallets/{wallet_id}/automations", tags=["Wallets"], status_code=201)
def create_trade_automation(
    wallet_id: str,
    body: TradeAutomationCreate,
    user_id: int = Depends(current_user_id),
):
    numeric_wallet_id = parse_wallet_id(wallet_id)
    now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
    initial_status = "WAITING_BUY" if body.buy_price is not None else "WAITING_SELL"
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            get_owned_wallet(connection, numeric_wallet_id, user_id)
            stock = connection.execute(
                text("SELECT symbol FROM stocks WHERE symbol=:sym AND is_active=TRUE"),
                {"sym": body.symbol},
            ).first()
            if stock is None:
                raise ApiError(404, "STOCK_NOT_FOUND", "Hisse bulunamadi")

            if initial_status == "WAITING_SELL":
                pos = connection.execute(
                    text("SELECT quantity FROM positions WHERE wallet_id=:wid AND symbol=:sym"),
                    {"wid": numeric_wallet_id, "sym": body.symbol},
                ).mappings().first()
                if pos is None or int(pos["quantity"]) < body.quantity:
                    raise ApiError(409, "INSUFFICIENT_POSITION", "Yetersiz hisse adedi")

            res = connection.execute(
                text("""
                    INSERT INTO trade_automations (
                        wallet_id, user_id, symbol, quantity,
                        buy_price, sell_price, stop_loss_price,
                        repeat_cycle, status, cycles_completed,
                        created_at, updated_at
                    ) VALUES (
                        :wid, :uid, :sym, :qty,
                        :bp, :sp, :slp,
                        :rep, :st, 0,
                        :now, :now
                    )
                """),
                {
                    "wid": numeric_wallet_id,
                    "uid": user_id,
                    "sym": body.symbol,
                    "qty": body.quantity,
                    "bp": body.buy_price,
                    "sp": body.sell_price,
                    "slp": body.stop_loss_price,
                    "rep": body.repeat_cycle,
                    "st": initial_status,
                    "now": now_dt,
                },
            )
            aid = int(res.lastrowid)

            q = connection.execute(
                text("SELECT price, as_of FROM quotes WHERE symbol=:sym ORDER BY as_of DESC, id DESC LIMIT 1"),
                {"sym": body.symbol},
            ).mappings().first()
            if q is not None:
                _process_automations_for_symbol(
                    connection, body.symbol, Decimal(str(q["price"])), q["as_of"]
                )

            row = connection.execute(
                text("SELECT * FROM trade_automations WHERE automation_id=:aid"),
                {"aid": aid},
            ).mappings().first()
        return _serialize_automation(row)
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Otomasyon olusturulamadi")


@app.get("/api/v1/wallets/{wallet_id}/automations", tags=["Wallets"])
def list_trade_automations(
    wallet_id: str,
    user_id: int = Depends(current_user_id),
):
    numeric_wallet_id = parse_wallet_id(wallet_id)
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            get_owned_wallet(connection, numeric_wallet_id, user_id)
            rows = connection.execute(
                text("""
                    SELECT * FROM trade_automations
                    WHERE wallet_id = :wid AND user_id = :uid
                    ORDER BY created_at DESC, automation_id DESC
                    LIMIT 100
                """),
                {"wid": numeric_wallet_id, "uid": user_id},
            ).mappings().all()
        return {"automations": [_serialize_automation(r) for r in rows]}
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Otomasyonlar alinamadi")


@app.delete("/api/v1/wallets/{wallet_id}/automations/{automation_id}", tags=["Wallets"])
def cancel_trade_automation(
    wallet_id: str,
    automation_id: int,
    user_id: int = Depends(current_user_id),
):
    numeric_wallet_id = parse_wallet_id(wallet_id)
    now_dt = datetime.now(timezone.utc).replace(tzinfo=None)
    try:
        with engine.begin() as connection:
            _ensure_extra_tables(connection)
            get_owned_wallet(connection, numeric_wallet_id, user_id)
            res = connection.execute(
                text("""
                    UPDATE trade_automations
                    SET status = 'CANCELLED', updated_at = :now
                    WHERE automation_id = :aid
                      AND wallet_id = :wid
                      AND user_id = :uid
                      AND status IN ('WAITING_BUY', 'WAITING_SELL')
                """),
                {"now": now_dt, "aid": automation_id, "wid": numeric_wallet_id, "uid": user_id},
            )
            if not res.rowcount:
                raise ApiError(404, "AUTOMATION_NOT_FOUND", "Aktif otomasyon bulunamadi")
        return {"status": "ok", "automation_id": automation_id}
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise ApiError(503, "DATABASE_UNAVAILABLE", "Otomasyon iptal edilemedi")


# ==================================================
# MOBIL UYGULAMA OTOMATIK GUNCELLEME KONTROLU
# ==================================================

_APP_RELEASE_CACHE: tuple[float, dict] | None = None
_APP_RELEASE_CACHE_TTL_SECONDS = 120


def _parse_github_release_version(tag: str) -> tuple[str | None, int | None]:
    clean_tag = (tag or "").strip()
    if not clean_tag:
        return None, None
    version_part = re.sub(r"^[vV]", "", clean_tag)
    version = re.split(r"[-+]", version_part, maxsplit=1)[0].strip() or None
    build_match = re.search(r"(?:build\.|\+)(\d+)$", clean_tag, re.IGNORECASE)
    build_number = int(build_match.group(1)) if build_match else None
    return version, build_number


def _fetch_latest_github_release(repo: str) -> dict | None:
    global _APP_RELEASE_CACHE
    now_ts = time.time()
    if (
        _APP_RELEASE_CACHE is not None
        and (now_ts - _APP_RELEASE_CACHE[0]) < _APP_RELEASE_CACHE_TTL_SECONDS
    ):
        return _APP_RELEASE_CACHE[1]

    url = f"https://api.github.com/repos/{repo}/releases/latest"
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "FinanceExpert-Backend",
    }
    gh_token = os.getenv("GITHUB_TOKEN", "").strip()
    if gh_token:
        headers["Authorization"] = f"Bearer {gh_token}"

    try:
        req = UrlRequest(url, headers=headers)
        with urlopen(req, timeout=5) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        if not isinstance(data, dict):
            return None
        version, build_number = _parse_github_release_version(
            str(data.get("tag_name") or "")
        )
        apk_url = None
        for asset in data.get("assets") or []:
            if isinstance(asset, dict):
                name = str(asset.get("name") or "").lower()
                dl_url = str(asset.get("browser_download_url") or "").strip()
                if name.endswith(".apk") and dl_url:
                    apk_url = dl_url
                    break
        parsed = {
            "latest_version": version,
            "build_number": build_number,
            "apk_url": apk_url,
            "release_notes": str(data.get("body") or "").strip(),
        }
        _APP_RELEASE_CACHE = (now_ts, parsed)
        return parsed
    except (URLError, TimeoutError, ValueError, OSError):
        return None


@app.get("/api/v1/app/version", tags=["App"])
def get_app_version():
    repo = os.getenv("APP_GITHUB_REPO", "Muhammedzulal/Finance_Expert").strip()
    fallback_version = os.getenv("APP_LATEST_VERSION", "1.2.1")
    fallback_build = int(os.getenv("APP_LATEST_BUILD", "4"))
    fallback_apk = os.getenv(
        "APP_APK_URL",
        f"https://github.com/{repo}/releases/latest/download/app-release.apk",
    )
    fallback_notes = os.getenv(
        "APP_RELEASE_NOTES",
        "Otomatik güncelleme, koyu/açık tema kontrast düzeltmeleri ve kesintisiz oturum/bildirim desteği.",
    )
    force_update = os.getenv("APP_FORCE_UPDATE", "false").strip().lower() == "true"

    gh_release = _fetch_latest_github_release(repo)
    latest_version = fallback_version
    build_number = fallback_build
    apk_url = fallback_apk
    release_notes = fallback_notes

    if gh_release:
        gh_build = gh_release.get("build_number")
        gh_version = gh_release.get("latest_version")
        if isinstance(gh_build, int) and gh_build >= build_number:
            build_number = gh_build
            if gh_version:
                latest_version = gh_version
            if gh_release.get("apk_url"):
                apk_url = gh_release["apk_url"]
            if gh_release.get("release_notes"):
                release_notes = gh_release["release_notes"]

    return {
        "latest_version": latest_version,
        "build_number": build_number,
        "apk_url": apk_url,
        "release_notes": release_notes,
        "force_update": force_update,
    }


# ==================================================
# GRAFIK AI YORUMU (GET /api/v1/stocks/{symbol}/chart-commentary)
# ==================================================

_CHART_COMMENTARY_CACHE: dict[tuple[str, str], tuple[float, dict]] = {}
_CHART_COMMENTARY_TTL_SECONDS = 900  # 15 dk


def _compute_chart_indicators_from_closes(dated_closes: list[tuple[str, float]]) -> list[dict]:
    """Tarihli kapanis serisinden SMA_50, EMA_20, RSI(14), Bollinger ve Pct_Change hesaplar."""
    if len(dated_closes) < 2:
        return []

    closes = [p for _, p in dated_closes]
    n = len(closes)
    ema20: list[float] = []
    alpha = 2.0 / (20 + 1)
    for i, c in enumerate(closes):
        ema20.append(c if i == 0 else (c * alpha + ema20[-1] * (1.0 - alpha)))

    rows: list[dict] = []
    for i in range(n):
        c = closes[i]
        prev = closes[i - 1] if i > 0 else c
        pct = ((c - prev) / prev * 100.0) if prev > 0 else 0.0

        sma50_win = closes[max(0, i - 49): i + 1]
        sma50 = sum(sma50_win) / len(sma50_win)

        bb_win = closes[max(0, i - 19): i + 1]
        bb_mean = sum(bb_win) / len(bb_win)
        bb_var = sum((x - bb_mean) ** 2 for x in bb_win) / len(bb_win)
        bb_std = bb_var ** 0.5
        bb_upper = bb_mean + 2.0 * bb_std
        bb_lower = max(0.0, bb_mean - 2.0 * bb_std)

        # RSI(14)
        start_r = max(1, i - 13)
        gains = 0.0
        losses = 0.0
        count_r = 0
        for j in range(start_r, i + 1):
            diff = closes[j] - closes[j - 1]
            if diff > 0:
                gains += diff
            else:
                losses += -diff
            count_r += 1
        if count_r == 0:
            rsi_val = 50.0
        elif losses == 0:
            rsi_val = 100.0 if gains > 0 else 50.0
        else:
            rs = (gains / count_r) / (losses / count_r)
            rsi_val = 100.0 - (100.0 / (1.0 + rs))

        rows.append({
            "tarih": dated_closes[i][0],
            "Close": c,
            "SMA_50": sma50,
            "EMA_20": ema20[i],
            "RSI": rsi_val,
            "Bollinger_Upper": bb_upper,
            "Bollinger_Lower": bb_lower,
            "Pct_Change": pct,
        })
    return rows


@app.get("/api/v1/stocks/{symbol}/chart-commentary", tags=["Stocks"])
def get_stock_chart_commentary(symbol: str, force_refresh: bool = False):
    clean = symbol.strip().upper()
    if not re.fullmatch(r"[A-Z0-9]{1,15}", clean):
        raise HTTPException(status_code=422, detail="Gecersiz hisse kodu")

    try:
        with engine.connect() as connection:
            stock = connection.execute(
                text("SELECT symbol, company_name FROM stocks WHERE symbol = :symbol"),
                {"symbol": clean},
            ).mappings().first()
            if stock is None:
                raise HTTPException(status_code=404, detail="Hisse bulunamadi")

            quote_rows = connection.execute(
                text("""
                    SELECT price, as_of
                    FROM quotes
                    WHERE symbol = :symbol
                    ORDER BY as_of ASC, id ASC
                    LIMIT 400
                """),
                {"symbol": clean},
            ).mappings().all()
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Grafik verisi alinamadi")

    if len(quote_rows) < 2:
        raise HTTPException(
            status_code=404,
            detail="Grafik yorumu icin yeterli fiyat gecmisi yok",
        )

    # Ayni gundeki birden cok kayittan son fiyati al (gunluk seri)
    by_day: dict[str, float] = {}
    for r in quote_rows:
        as_of_val = r["as_of"]
        day_str = (
            as_of_val.strftime("%Y-%m-%d")
            if hasattr(as_of_val, "strftime")
            else str(as_of_val)[:10]
        )
        by_day[day_str] = float(r["price"])

    dated_closes = list(by_day.items())[-60:]
    if len(dated_closes) < 2:
        # Tek gunde coklu intraday nokta varsa ham seriyi kullan
        dated_closes = [
            (
                r["as_of"].strftime("%Y-%m-%d")
                if hasattr(r["as_of"], "strftime")
                else str(r["as_of"])[:10],
                float(r["price"]),
            )
            for r in quote_rows[-60:]
        ]

    latest_day = dated_closes[-1][0]
    cache_key = (clean, latest_day)
    now_ts = datetime.now(timezone.utc).timestamp()
    if not force_refresh and cache_key in _CHART_COMMENTARY_CACHE:
        cached_at, cached_payload = _CHART_COMMENTARY_CACHE[cache_key]
        if now_ts - cached_at < _CHART_COMMENTARY_TTL_SECONDS:
            return cached_payload

    indicator_rows = _compute_chart_indicators_from_closes(dated_closes)
    company_name = (stock["company_name"] or clean).strip()

    ai_dir = str(Path(__file__).resolve().parent.parent / "ai")
    if ai_dir not in sys.path:
        sys.path.insert(0, ai_dir)

    import grafik_yorum as gy

    g = gy.gostergeler(indicator_rows[-25:])
    gercekler = gy.gercekleri_cikar(g, "TL")

    yorum = None
    source = "sablon"
    used_model = None
    groq_key = os.environ.get("GROQ_API_KEY", "").strip()
    if groq_key and groq_key != "GROQ_API_KEY_BURAYA":
        for deneme in range(1, 3):
            try:
                aday_dict = gy.modele_yazdir(
                    company_name,
                    clean,
                    g["tarih"],
                    gercekler,
                    sicaklik=0 if deneme == 1 else 0.35,
                )
                aday = gy.metni_duzenle(str(aday_dict.get("yorum", "")).strip())
                hata = gy.denetle(aday, gercekler, g["tarih"])
                if hata is None:
                    yorum = aday
                    source = "model"
                    used_model = gy.MODEL
                    break
            except Exception:
                continue

    if yorum is None:
        yorum = gy.metni_duzenle(gy.sablon_yorum(company_name, gercekler))

    last_row = indicator_rows[-1]
    payload = {
        "symbol": clean,
        "company_name": company_name,
        "as_of": g["tarih"],
        "commentary": yorum,
        "facts": gercekler,
        "source": source,
        "model": used_model,
        "indicators": {
            "close": round(last_row["Close"], 4),
            "sma50": round(last_row["SMA_50"], 4),
            "ema20": round(last_row["EMA_20"], 4),
            "rsi14": round(last_row["RSI"], 2),
            "bollinger_upper": round(last_row["Bollinger_Upper"], 4),
            "bollinger_lower": round(last_row["Bollinger_Lower"], 4),
            "pct_change": round(last_row["Pct_Change"], 2),
        },
        "disclaimer": gy.UYARI,
    }
    _CHART_COMMENTARY_CACHE[cache_key] = (now_ts, payload)
    return payload


# ==================================================
# E-POSTA KOD DOGRULAMA (OTP)
# ==================================================

def _ensure_email_verification_table(connection) -> None:
    connection.execute(
        text("""
            CREATE TABLE IF NOT EXISTS email_verification_codes (
                id BIGINT AUTO_INCREMENT PRIMARY KEY,
                email VARCHAR(255) NOT NULL,
                code VARCHAR(10) NOT NULL,
                expires_at DATETIME(6) NOT NULL,
                used BOOLEAN NOT NULL DEFAULT FALSE,
                created_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
                INDEX idx_email_verif_email_created (email, created_at)
            )
        """)
    )


def _send_otp_email(to_email: str, code: str) -> bool:
    """SMTP ortam degiskenleri tanimliysa gercek dogrulama e-postasi gonderir."""
    host = os.getenv("SMTP_HOST", "").strip()
    user = os.getenv("SMTP_USER", "").strip()
    password = os.getenv("SMTP_PASSWORD", "").strip()
    if not (host and user and password):
        return False

    import smtplib
    from email.message import EmailMessage

    port = int(os.getenv("SMTP_PORT", "587"))
    from_addr = os.getenv("SMTP_FROM", user).strip() or user

    msg = EmailMessage()
    msg["Subject"] = f"Finance Expert Dogrulama Kodunuz: {code}"
    msg["From"] = f"Finance Expert <{from_addr}>"
    msg["To"] = to_email
    msg.set_content(
        f"Merhaba,\n\nFinance Expert hesap dogrulama kodunuz: {code}\n\n"
        "Bu kod 10 dakika boyunca gecerlidir. Bu islemi siz yapmadiysaniz e-postayi yok sayabilirsiniz.\n\n"
        "Finance Expert"
    )
    msg.add_alternative(
        f"""
        <div style="font-family:Arial,sans-serif;max-width:480px;margin:0 auto;padding:24px;background:#0B1221;color:#FFFFFF;border-radius:16px;">
          <h2 style="color:#10B981;margin:0 0 12px;">Finance Expert</h2>
          <p style="color:#CBD5E1;font-size:14px;line-height:1.5;">
            Hesabinizi dogrulamak icin asagidaki 6 haneli kodu uygulamaya girin:
          </p>
          <div style="margin:20px 0;padding:16px;background:#161F30;border:1px solid #26334D;border-radius:12px;text-align:center;font-size:28px;font-weight:bold;letter-spacing:8px;color:#10B981;">
            {code}
          </div>
          <p style="color:#94A3B8;font-size:12px;">Bu kod 10 dakika boyunca gecerlidir.</p>
        </div>
        """,
        subtype="html",
    )

    if port == 465:
        with smtplib.SMTP_SSL(host, port, timeout=10) as server:
            server.login(user, password)
            server.send_message(msg)
    else:
        with smtplib.SMTP(host, port, timeout=10) as server:
            server.ehlo()
            server.starttls()
            server.login(user, password)
            server.send_message(msg)
    return True


class SendVerificationCodeRequest(BaseModel):
    email: str


class VerifyEmailCodeRequest(BaseModel):
    email: str
    code: str


@app.post("/api/v1/users/send-verification-code", tags=["Users"])
def send_email_verification_code(body: SendVerificationCodeRequest):
    email = body.email.strip().lower()
    if not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", email):
        raise HTTPException(status_code=422, detail="Gecerli bir e-posta adresi girin")

    code = f"{secrets.randbelow(900000) + 100000}"
    expires_at = datetime.now(timezone.utc) + timedelta(minutes=10)

    try:
        with engine.begin() as connection:
            _ensure_email_verification_table(connection)
            existing = connection.execute(
                text("SELECT id FROM users WHERE email = :email"),
                {"email": email},
            ).first()
            if existing is not None:
                raise HTTPException(
                    status_code=409,
                    detail="Bu e-posta adresi ile kayitli bir hesap zaten var",
                )
            connection.execute(
                text("""
                    UPDATE email_verification_codes
                    SET used = TRUE
                    WHERE email = :email AND used = FALSE
                """),
                {"email": email},
            )
            connection.execute(
                text("""
                    INSERT INTO email_verification_codes (email, code, expires_at, used)
                    VALUES (:email, :code, :expires_at, FALSE)
                """),
                {
                    "email": email,
                    "code": code,
                    "expires_at": expires_at.replace(tzinfo=None),
                },
            )
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Dogrulama kodu olusturulamadi")

    sent_via_smtp = False
    try:
        sent_via_smtp = _send_otp_email(email, code)
    except Exception:
        sent_via_smtp = False

    if sent_via_smtp:
        return {
            "sent": True,
            "delivery_mode": "email",
            "expires_in_seconds": 600,
            "message": "6 haneli dogrulama kodu e-posta adresinize gonderildi.",
        }

    return {
        "sent": True,
        "delivery_mode": "in_app",
        "expires_in_seconds": 600,
        "dev_code": code,
        "message": "E-posta sunucusu yapilandirilmadigi icin dogrulama kodu uygulama icinde olusturuldu.",
    }


@app.post("/api/v1/users/verify-email-code", tags=["Users"])
def verify_email_code(body: VerifyEmailCodeRequest):
    email = body.email.strip().lower()
    code = body.code.strip()
    if not re.fullmatch(r"\d{6}", code):
        raise HTTPException(status_code=422, detail="6 haneli dogrulama kodunu girin")

    now_naive = datetime.now(timezone.utc).replace(tzinfo=None)
    try:
        with engine.begin() as connection:
            _ensure_email_verification_table(connection)
            row = connection.execute(
                text("""
                    SELECT id, code, expires_at
                    FROM email_verification_codes
                    WHERE email = :email AND used = FALSE
                    ORDER BY created_at DESC, id DESC
                    LIMIT 1
                """),
                {"email": email},
            ).mappings().first()

            if row is None:
                raise HTTPException(
                    status_code=400,
                    detail="Aktif dogrulama kodu bulunamadi. Yeni kod isteyin.",
                )
            if row["expires_at"] < now_naive:
                raise HTTPException(
                    status_code=400,
                    detail="Dogrulama kodunun suresi doldu. Yeni kod isteyin.",
                )
            if row["code"] != code:
                raise HTTPException(
                    status_code=400,
                    detail="Dogrulama kodu hatali. Lutfen kontrol edin.",
                )
            connection.execute(
                text("UPDATE email_verification_codes SET used = TRUE WHERE id = :id"),
                {"id": row["id"]},
            )
    except HTTPException:
        raise
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Dogrulama kontrolu yapilamadi")

    return {"verified": True, "email": email}


# ==================================================
# ESKI HABER ANALIZLERINI YENILEME (BACKFILL)
# ==================================================

@app.post("/api/v1/internal/analysis-jobs/reanalyze", tags=["Internal"])
def reanalyze_recent_news(
    limit: int = 40,
    target_prompt_version: str = "news-impact-v4-tr",
    x_api_key: str | None = Header(default=None, alias="X-API-Key"),
):
    check_internal_api_key(x_api_key)
    safe_limit = max(1, min(limit, 200))

    try:
        with engine.begin() as connection:
            rows = connection.execute(
                text("""
                    SELECT aj.news_id
                    FROM analysis_jobs aj
                    INNER JOIN news n ON n.news_id = aj.news_id
                    LEFT JOIN analyses a ON a.news_id = aj.news_id
                        AND a.prompt_version = :target_pv
                    WHERE a.analysis_id IS NULL
                    ORDER BY COALESCE(n.published_at, n.fetched_at) DESC
                    LIMIT :lim
                """),
                {"target_pv": target_prompt_version, "lim": safe_limit},
            ).fetchall()

            news_ids = [r[0] for r in rows]
            if news_ids:
                for nid in news_ids:
                    connection.execute(
                        text("""
                            UPDATE analysis_jobs
                            SET status = 'pending',
                                attempts = 0,
                                locked_until = NULL,
                                last_error = NULL
                            WHERE news_id = :nid
                        """),
                        {"nid": nid},
                    )
    except SQLAlchemyError:
        raise HTTPException(status_code=503, detail="Yeniden analiz kuyrugu guncellenemedi")

    return {
        "queued": len(news_ids),
        "target_prompt_version": target_prompt_version,
    }
