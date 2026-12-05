"""News adaptörü: KAP, Bloomberg HT, Mynet, AA ve Investing verilerini Finance Expert News v1.0 sözleşmesine çevirir.

Sözleşme kuralları:
  - contracts/finance-v1.schema.json (#/$defs/News)
  - docs/veri-sozlesmeleri.md ("Mevcut botlardan geçiş tablosu")
"""

import hashlib
import html
import re
from datetime import datetime, timezone, timedelta
from email.utils import parsedate_to_datetime
from urllib.parse import urlparse, urlunparse
from typing import Any

from keywords import Keywords

# BIST Şirket Adları ve Eşleşen Semboller
# Modelin ve backend'in tanıdığı standart BIST hisse sembolleri
COMPANY_SYMBOL_MAP = {
    # Havacılık & Ulaştırma & Lojistik
    "türk hava yolları": "THYAO",
    "turk hava yollari": "THYAO",
    "thy": "THYAO",
    "pegasus": "PGSUS",
    "tav havalimanları": "TAVHL",
    "tav havalimanlari": "TAVHL",
    "celebi": "CLEBI",
    "çelebi": "CLEBI",
    "reysaş lojistik": "RYSAS",
    "reysas lojistik": "RYSAS",

    # Bankacılık & Finansal Kurumlar
    "garanti bbva": "GARAN",
    "garanti bankası": "GARAN",
    "garanti bankasi": "GARAN",
    "akbank": "AKBNK",
    "iş bankası": "ISCTR",
    "is bankasi": "ISCTR",
    "yapı kredi": "YKBNK",
    "yapi kredi": "YKBNK",
    "şekerbank": "SKBNK",
    "sekerbank": "SKBNK",
    "halkbank": "HALKB",
    "vakıfbank": "VAKBN",
    "vakifbank": "VAKBN",
    "tskb": "TSKB",
    "türkiye sınai kalkınma bankası": "TSKB",
    "albaraka türk": "ALBRK",
    "albaraka turk": "ALBRK",

    # Savunma, Teknoloji, Yazılım & Telekomünikasyon
    "aselsan": "ASELS",
    "turkcell": "TCELL",
    "türk telekom": "TTKOM",
    "turk telekom": "TTKOM",
    "kontrolmatik": "KONTR",
    "astor enerji": "ASTOR",
    "astor": "ASTOR",
    "mia teknoloji": "MIATK",
    "reeder teknoloji": "REEDR",
    "reeder": "REEDR",
    "ard bilişim": "ARDYZ",
    "kafein yazılım": "KFEIN",
    "logo yazılım": "LOGO",
    "hitit bilgisayar": "HTTBT",

    # Holding & Sanayi & İmalat
    "koç holding": "KCHOL",
    "koc holding": "KCHOL",
    "sabancı holding": "SAHOL",
    "sabanci holding": "SAHOL",
    "anadolu grubu holding": "AGHOL",
    "doğan holding": "DOHOL",
    "dogan holding": "DOHOL",
    "alarko holding": "ALARK",
    "alarko": "ALARK",
    "tekfen holding": "TKFEN",
    "tekfen": "TKFEN",
    "şişecam": "SISE",
    "sisecam": "SISE",
    "türkiye şişe ve cam": "SISE",
    "çağdaş cam": "CGCAM",
    "cagdas cam": "CGCAM",
    "ereğli": "EREGL",
    "eregli": "EREGL",
    "erdemir": "EREGL",
    "kardemir": "KRDMD",
    "borusan": "BRSAN",
    "borusan boru": "BRSAN",
    "kordsa": "KORDS",
    "çemaş": "CEMAS",
    "cemas": "CEMAS",
    "ışıklar enerji": "CEMAS",
    "isiklar enerji": "CEMAS",
    "çimsa": "CIMSA",
    "cimsa": "CIMSA",
    "akçansa": "AKCNS",
    "akcansa": "AKCNS",
    "oyak çimento": "OYAKC",
    "oyak cimento": "OYAKC",
    "ege endüstri": "EGEEN",
    "ege endustri": "EGEEN",
    "enka inşaat": "ENKAI",
    "enka insaat": "ENKAI",
    "akfen inşaat": "AKFIS",
    "akfen insaat": "AKFIS",
    "akfen gayrimenkul": "AKFGY",
    "akfen gyo": "AKFGY",
    "akfen yenilenebilir": "AKFYE",
    "ekos teknoloji": "EKOS",
    "ekos elektrik": "EKOS",
    "europap tezol": "TEZOL",
    "tezol kağıt": "TEZOL",
    "tezol kagit": "TEZOL",
    "gentaş": "GENTS",
    "gentas": "GENTS",
    "kartonsan": "KARTN",
    "odine solutions": "ODINE",
    "odine teknoloji": "ODINE",
    "big medya": "BIGTK",
    "besler gıda": "BESLR",
    "besler gida": "BESLR",

    # Enerji, Petrol, Kimya & Madencilik
    "tüpraş": "TUPRS",
    "tupras": "TUPRS",
    "petkim": "PETKM",
    "mercan kimya": "MERCN",
    "enerjisa": "ENJSA",
    "sasa polyester": "SASA",
    "sasa": "SASA",
    "hektaş": "HEKTS",
    "hektas": "HEKTS",
    "gübretaş": "GUBRF",
    "gubretas": "GUBRF",
    "gesan": "GESAN",
    "girişim elektrik": "GESAN",
    "girisim elektrik": "GESAN",
    "europower enerji": "EUPWR",
    "cw enerji": "CWENE",
    "odaş": "ODAS",
    "odas": "ODAS",
    "koza altın": "KOZAL",
    "koza altin": "KOZAL",
    "koza madencilik": "KOZAA",
    "ipek doğal enerji": "IPEKE",
    "çan2 termik": "CANTE",
    "can2 termik": "CANTE",
    "aydem yenilenebilir": "AYDEM",
    "galata wind": "GWIND",

    # Otomotiv & Yan Sanayi
    "ford otosan": "FROTO",
    "tofaş": "TOASO",
    "tofas": "TOASO",
    "doğuş otomotiv": "DOAS",
    "dogus otomotiv": "DOAS",
    "otokar": "OTKAR",
    "türk traktör": "TTRAK",
    "turk traktor": "TTRAK",
    "brisa": "BRISA",
    "karsan": "KARSN",

    # Perakende, Tüketim, Gıda & İçecek
    "bim": "BIMAS",
    "bim birleşik mağazalar": "BIMAS",
    "migros": "MGROS",
    "şok marketler": "SOKM",
    "sok marketler": "SOKM",
    "ülker": "ULKER",
    "ulker": "ULKER",
    "coca-cola içecek": "CCOLA",
    "coca cola icecek": "CCOLA",
    "vestel": "VESTL",
    "vestel beyaz eşya": "VESBE",
    "arçelik": "ARCLK",
    "arcelik": "ARCLK",
    "mavi giyim": "MAVI",
    "mavi": "MAVI",
    "vakko": "VAKKO",
    "tab gıda": "TABGD",
    "tab gida": "TABGD",

    # Sağlık, İlaç & Diğer
    "gen ilaç": "GENIL",
    "gen ilac": "GENIL",
    "eczacıbaşı ilaç": "ECILC",
    "eczacibasi ilac": "ECILC",
    "selçuk ecza": "SELEC",
    "selcuk ecza": "SELEC",

    # Gayrimenkul Yatırım Ortaklığı (GYO)
    "emlak konut": "EKGYO",
    "emlak konut gyo": "EKGYO",
    "iş gyo": "ISGYO",
    "is gyo": "ISGYO",
    "torunlar gyo": "TRGYO",
}

# Metin içinde salt kelime olarak geçtiğinde yanlış pozitif üretebilecek semboller
# Bu semboller ancak parantez içi (örn: '(CAN)'), '#CAN', 'BIST: CAN' veya açık unvan eşleştiğinde kabul edilir.
AMBIGUOUS_SYMBOLS = {
    "AL", "AS", "BEN", "BIR", "CAN", "GEN", "INFO", "KART", "NET", "PARK",
    "YENI", "TEMPOL", "CEO", "SPK", "BIST", "KAP", "TRY", "USD", "EUR", "TL",
    "FED", "ECB", "TCMB", "AŞ"
}

# Parantez içi / etiketli desenlerde bile BIST hisse kodu olmayan kurum, para birimi ve genel kısaltmalar
NON_STOCK_ABBREVS = {
    "BIST", "KAP", "SPK", "BDDK", "TCMB", "MKK", "TSPB", "TMSF", "TUİK", "TUIK",
    "FED", "ECB", "BOE", "BOJ", "IMF", "OECD", "OPEC", "MSCI", "UBP", "NATO", "BM",
    "AB", "ABD", "TRY", "USD", "EUR", "GBP", "CHF", "JPY", "TL", "THY", "GSYH",
    "TUFE", "UFE", "PPK", "YKK", "GENEL", "FAIZSIZ", "ISIN", "CEO", "CFO", "AI",
}

SYMBOL_REGEX = re.compile(r"^[A-Z][A-Z0-9]{1,9}$")
FINANCIAL_KEYWORDS = Keywords.FINANCIAL_KEYWORDS

# Türkçe ay isimleri haritası
TR_MONTHS = {
    "ocak": 1, "şubat": 2, "subat": 2, "mart": 3, "nisan": 4, "mayıs": 5, "mayis": 5,
    "haziran": 6, "temmuz": 7, "ağustos": 8, "agustos": 8, "eylül": 9, "eylul": 9,
    "ekim": 10, "kasım": 11, "kasim": 11, "aralık": 12, "aralik": 12
}


def tr_lower(text: str) -> str:
    """Türkçe karakterleri gözeterek küçük harfe çevirir."""
    if not text:
        return ""
    return text.replace("İ", "i").replace("I", "ı").lower()


def clean_html(raw_html: str) -> str:
    """HTML etiketlerini ve özel HTML karakterlerini temizler."""
    if not raw_html:
        return ""
    # HTML entities çözümlenir (örn &amp; -> &)
    text = html.unescape(raw_html)
    # Script ve style etiketlerini içleriyle birlikte kaldır
    text = re.sub(r"<(script|style)[^>]*>.*?</\1>", " ", text, flags=re.DOTALL | re.IGNORECASE)
    # Diğer HTML etiketlerini kaldır
    text = re.sub(r"<[^>]+>", " ", text)
    # Birden fazla boşluğu teke indir
    text = re.sub(r"\s+", " ", text)
    return text.strip()


def normalize_kap_title(title: str) -> str:
    """KAP başlıklarında bitişik gelen unvan/bildirim türlerini ayırır (örn: 'A.Ş.Payların' -> 'A.Ş. Payların')."""
    if not title:
        return ""
    text = clean_html(title)
    # Şirket unvanı son ekleri ile takip eden kelime arasına boşluk ekle
    text = re.sub(
        r"(T\.A\.Ş\.|A\.Ş\.|A\.O\.|LTD\.ŞTİ\.|A\.S\.)(?=[A-ZÇĞİÖŞÜa-zçğıöşü0-9])",
        r"\1 ",
        text,
    )
    # "KAMUYU AYDINLATMA PLATFORMUPay..." gibi bitişik başlıkları ayır
    text = re.sub(
        r"(KAMUYU AYDINLATMA PLATFORMU)(?=[A-ZÇĞİÖŞÜa-zçğıöşü])",
        r"\1 ",
        text,
    )
    # "Bildirimi/ ENTRA" -> "Bildirimi / ENTRA"
    text = re.sub(r"(?<!\s)/\s*", " / ", text)
    text = re.sub(r"\s+", " ", text)
    return text.strip()


def normalize_url(url: str) -> str:
    """Sözleşmeye uygun URL normalizasyonu:
    - Baş/son boşluğu kaldır
    - Scheme ve hostname küçük harf
    - Fragment (#...) kaldır
    - Varsayılan HTTPS portunu (:443) kaldır
    - Path ve query'yi koru
    """
    if not url:
        return ""
    url = url.strip()
    parsed = urlparse(url)
    scheme = parsed.scheme.lower()
    netloc = parsed.netloc.lower()

    if netloc.endswith(":443"):
        netloc = netloc[:-4]

    # Fragment boşaltılır
    normalized = urlunparse((scheme, netloc, parsed.path, parsed.params, parsed.query, ""))
    return normalized


def extract_symbols(text: str, explicit_symbol: str | None = None) -> list[str]:
    """Metinden veya hazır hisse kodundan geçerli BIST hisse sembollerini çıkarır."""
    found_symbols: list[str] = []

    # 1. Hazır verilen sembol (KAP stock_code veya parametre)
    if explicit_symbol:
        for part in explicit_symbol.replace(";", ",").split(","):
            cand = part.strip().upper()
            if cand.endswith(".IS"):
                cand = cand[:-3]
            if SYMBOL_REGEX.match(cand) and cand not in ("-", "NULL", "NONE"):
                if cand not in found_symbols:
                    found_symbols.append(cand)

    # 2. KAP başlığındaki '/ CEMAS' veya '/ THYAO, GARAN' deseni
    if "/" in text:
        after_slash = text.rsplit("/", 1)[1]
        for part in after_slash.split(","):
            cand = part.strip().upper()
            if cand.endswith(".IS"):
                cand = cand[:-3]
            if SYMBOL_REGEX.match(cand) and cand not in found_symbols and cand not in ("-", "KAP"):
                found_symbols.append(cand)

    # 3. Belirteçli desenler: (BIST: THYAO), [THYAO], (THYAO), #THYAO, THYAO.IS
    # Parantez/köşeli/etiket desenleri yalnızca BÜYÜK HARF sembolleri yakalar; "(Genel)", "(BoE)" gibi
    # karışık harfli kelimelerin yanlışlıkla hisse kodu sanılmasını önler.
    ci_tagged_patterns = [
        r"BIST\s*:\s*([A-Z0-9]{3,7})",
        r"\b([A-Z0-9]{3,7})\.IS\b",
    ]
    cs_tagged_patterns = [
        r"\(([A-Z][A-Z0-9]{2,6})\)",
        r"\[([A-Z][A-Z0-9]{2,6})\]",
        r"#([A-Z][A-Z0-9]{2,6})\b",
    ]
    all_known_symbols = set(COMPANY_SYMBOL_MAP.values())
    for pat in ci_tagged_patterns:
        for m in re.findall(pat, text, flags=re.IGNORECASE):
            sym = m.strip().upper()
            if (sym in all_known_symbols or SYMBOL_REGEX.match(sym)) and sym not in NON_STOCK_ABBREVS:
                if sym not in found_symbols:
                    found_symbols.append(sym)
    for pat in cs_tagged_patterns:
        for m in re.findall(pat, text):
            sym = m.strip().upper()
            if (sym in all_known_symbols or SYMBOL_REGEX.match(sym)) and sym not in NON_STOCK_ABBREVS:
                if sym not in found_symbols:
                    found_symbols.append(sym)

    # 4. Şirket isimleri tablosu üzerinden arama
    lower_text = tr_lower(text)
    for company_name, sym in COMPANY_SYMBOL_MAP.items():
        if re.search(rf"(?<!\w){re.escape(company_name)}(?!\w)", lower_text):
            if sym not in found_symbols:
                found_symbols.append(sym)

    # 5. Metin içinde doğrudan büyük harfli sembol geçiyorsa (belirsiz/kelime çakışması olanlar hariç)
    for sym in all_known_symbols:
        if sym in AMBIGUOUS_SYMBOLS:
            continue
        if sym not in found_symbols:
            if re.search(rf"\b{sym}\b", text):
                found_symbols.append(sym)

    return found_symbols


def extract_keywords(text: str) -> list[str]:
    """Metin içindeki finansal anahtar kelimeleri tespit edip tekilleştirir."""
    if not text:
        return []
    lower_text = tr_lower(text)
    matched = [kw for kw in FINANCIAL_KEYWORDS if tr_lower(kw) in lower_text]
    # Tekilleştir ve sıralamayı koru
    seen = set()
    result = []
    for kw in matched:
        if kw not in seen:
            seen.add(kw)
            result.append(kw)
    return result


def parse_rfc3339_or_none(date_str: str | None) -> str | None:
    """Çeşitli tarih biçimlerini RFC 3339 / ISO 8601 (saat dilimli) biçimine çevirir."""
    if not date_str or not str(date_str).strip():
        return None

    date_str = str(date_str).strip()

    # 1. RSS / RFC 2822: "Fri, 16 Oct 2026 21:04:41 GMT"
    try:
        dt = parsedate_to_datetime(date_str)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.isoformat()
    except Exception:
        pass

    # 2. Standart ISO format denemesi: "2026-11-30T14:02:28Z" veya "2026-11-30 14:02:28"
    try:
        dt = datetime.fromisoformat(date_str)
        if dt.tzinfo is None:
            # Türkiye yerel saati (+03:00) varsayımı
            dt = dt.replace(tzinfo=timezone(timedelta(hours=3)))
        return dt.astimezone(timezone.utc).isoformat()
    except Exception:
        pass

    # 3. Yıl-Ay-Gün / Gün.Ay.Yıl / Yıl.Ay.Gün Saat:Dakika:Saniye
    for fmt in (
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%d %H:%M",
        "%Y.%m.%d %H:%M:%S",
        "%Y.%m.%d %H:%M",
        "%d.%m.%Y %H:%M:%S",
        "%d.%m.%Y %H:%M",
        "%d/%m/%Y %H:%M:%S",
        "%d/%m/%Y %H:%M",
    ):
        try:
            dt = datetime.strptime(date_str, fmt)
            dt = dt.replace(tzinfo=timezone(timedelta(hours=3)))
            return dt.astimezone(timezone.utc).isoformat()
        except ValueError:
            continue

    # 3b. Göreli Türkçe tarihler: "Bugün 14:22" / "Dün 17:46:10"
    rel_match = re.match(
        r"^(bugün|bugun|dün|dun)\s+(\d{1,2}):(\d{2})(?::(\d{2}))?$",
        tr_lower(date_str),
    )
    if rel_match:
        try:
            tz_tr = timezone(timedelta(hours=3))
            base_date = datetime.now(tz_tr).date()
            if rel_match.group(1) in ("dün", "dun"):
                base_date = base_date - timedelta(days=1)
            hour = int(rel_match.group(2))
            minute = int(rel_match.group(3))
            second = int(rel_match.group(4) or 0)
            dt = datetime(
                base_date.year, base_date.month, base_date.day,
                hour, minute, second, tzinfo=tz_tr,
            )
            return dt.astimezone(timezone.utc).isoformat()
        except Exception:
            pass

    # 4. Türkçe Metin Tarih: "30 Kasım 2026 17:46" veya "30 Kasım 2026"
    try:
        parts = date_str.lower().split()
        if len(parts) >= 3:
            day = int(parts[0])
            m_str = parts[1]
            year = int(parts[2])
            hour = 0
            minute = 0
            second = 0
            if len(parts) >= 4 and ":" in parts[3]:
                time_parts = parts[3].split(":")
                hour = int(time_parts[0])
                minute = int(time_parts[1])
                if len(time_parts) > 2:
                    second = int(time_parts[2])

            month = TR_MONTHS.get(m_str)
            if month:
                dt = datetime(year, month, day, hour, minute, second, tzinfo=timezone(timedelta(hours=3)))
                return dt.astimezone(timezone.utc).isoformat()
    except Exception:
        pass

    return None


def now_rfc3339() -> str:
    """Şu anki zamanı UTC bazında RFC 3339 olarak döndürür."""
    return datetime.now(timezone.utc).isoformat()


def adapt_bloomberg_news(raw_item: dict[str, Any]) -> dict[str, Any]:
    """Ham Bloomberg HT haberini News v1.0 formatına çevirir."""
    link = raw_item.get("link") or raw_item.get("url") or ""
    norm_url = normalize_url(link)
    if not norm_url.startswith("https://"):
        raise ValueError(f"Geçersiz HTTPS URL: {link}")

    news_id = "bloomberg_ht:" + hashlib.sha256(norm_url.encode("utf-8")).hexdigest()

    title = clean_html(raw_item.get("title") or "")
    if not title:
        raise ValueError("Haber başlığı boş olamaz")

    summary = clean_html(raw_item.get("summary") or "")

    # Tarihler
    published_raw = raw_item.get("published") or raw_item.get("published_at")
    published_at = parse_rfc3339_or_none(published_raw)

    fetched_raw = raw_item.get("fetched_at")
    fetched_at = parse_rfc3339_or_none(fetched_raw) or published_at or now_rfc3339()

    # Semboller ve anahtar kelimeler
    full_text = f"{title} {summary}"
    symbols = extract_symbols(full_text)
    matched_keywords = raw_item.get("matched_keywords") or extract_keywords(full_text)
    matched_keywords = list(dict.fromkeys(matched_keywords))

    return {
        "schema_version": "1.0",
        "news_id": news_id,
        "source": "BLOOMBERG_HT",
        "source_id": None,
        "title": title,
        "summary": summary,
        "url": norm_url,
        "published_at": published_at,
        "fetched_at": fetched_at,
        "symbols": symbols,
        "matched_keywords": matched_keywords,
        "disclosure_type": None,
    }


def adapt_kap_disclosure(raw_item: dict[str, Any]) -> dict[str, Any]:
    """Ham KAP bildirimini News v1.0 formatına çevirir."""
    disclosure_id = str(raw_item.get("disclosure_id") or "").strip()
    detail_url = raw_item.get("detail_url") or raw_item.get("url") or ""

    if not detail_url and disclosure_id:
        detail_url = f"https://www.kap.org.tr/tr/Bildirim/{disclosure_id}"

    norm_url = normalize_url(detail_url)
    if not norm_url.startswith("https://"):
        raise ValueError(f"Geçersiz HTTPS URL: {detail_url}")

    if disclosure_id:
        news_id = f"kap:{disclosure_id}"
        source_id = disclosure_id
    else:
        news_id = "kap:url:" + hashlib.sha256(norm_url.encode("utf-8")).hexdigest()
        source_id = None

    title = normalize_kap_title(raw_item.get("title") or "")
    if not title:
        raise ValueError("KAP bildirimi başlığı boş olamaz")

    disclosure_type = clean_html(raw_item.get("disclosure_type") or "") or None
    if disclosure_type and len(disclosure_type) > 100:
        disclosure_type = disclosure_type[:100].rstrip()
    summary = clean_html(raw_item.get("summary") or "")
    detail_text = clean_html(raw_item.get("detail_text") or "")

    if detail_text:
        if tr_lower(detail_text) in tr_lower(summary):
            pass
        elif not summary or tr_lower(summary) in tr_lower(detail_text) or (
            disclosure_type and tr_lower(summary) == tr_lower(disclosure_type)
        ):
            summary = detail_text
        else:
            summary = f"{summary} — {detail_text}"

    # Stock code
    stock_code = raw_item.get("stock_code") or ""
    full_text = f"{title} {summary}"
    symbols = extract_symbols(full_text, explicit_symbol=stock_code)

    published_raw = (
        raw_item.get("published_at")
        or raw_item.get("published")
        or raw_item.get("publish_date")
    )
    published_at = parse_rfc3339_or_none(published_raw)

    fetched_raw = raw_item.get("fetched_at")
    fetched_at = parse_rfc3339_or_none(fetched_raw) or published_at or now_rfc3339()

    matched_keywords = raw_item.get("matched_keywords") or extract_keywords(full_text)
    matched_keywords = list(dict.fromkeys(matched_keywords))

    return {
        "schema_version": "1.0",
        "news_id": news_id,
        "source": "KAP",
        "source_id": source_id,
        "title": title,
        "summary": summary,
        "url": norm_url,
        "published_at": published_at,
        "fetched_at": fetched_at,
        "symbols": symbols,
        "matched_keywords": matched_keywords,
        "disclosure_type": disclosure_type,
    }


def adapt_mynet_news(raw_item: dict[str, Any]) -> dict[str, Any]:
    """Ham Mynet Finans haberini News v1.0 formatına çevirir."""
    link = raw_item.get("link") or raw_item.get("url") or ""
    norm_url = normalize_url(link)
    if not norm_url.startswith("https://"):
        raise ValueError(f"Geçersiz HTTPS URL: {link}")

    news_id = "mynet:" + hashlib.sha256(norm_url.encode("utf-8")).hexdigest()

    title = clean_html(raw_item.get("title") or "")
    if not title:
        raise ValueError("Haber başlığı boş olamaz")

    summary = clean_html(raw_item.get("summary") or "")

    published_raw = raw_item.get("published") or raw_item.get("published_at")
    published_at = parse_rfc3339_or_none(published_raw)

    fetched_raw = raw_item.get("fetched_at")
    fetched_at = parse_rfc3339_or_none(fetched_raw) or published_at or now_rfc3339()

    full_text = f"{title} {summary}"
    symbols = extract_symbols(full_text)
    matched_keywords = raw_item.get("matched_keywords") or extract_keywords(full_text)
    matched_keywords = list(dict.fromkeys(matched_keywords))

    return {
        "schema_version": "1.0",
        "news_id": news_id,
        "source": "MYNET",
        "source_id": raw_item.get("source_id") or None,
        "title": title,
        "summary": summary,
        "url": norm_url,
        "published_at": published_at,
        "fetched_at": fetched_at,
        "symbols": symbols,
        "matched_keywords": matched_keywords,
        "disclosure_type": None,
    }


def adapt_aa_news(raw_item: dict[str, Any]) -> dict[str, Any]:
    """Ham AA (Anadolu Ajansı) haberini News v1.0 formatına çevirir."""
    link = raw_item.get("link") or raw_item.get("url") or ""
    norm_url = normalize_url(link)
    if not norm_url.startswith("https://"):
        raise ValueError(f"Geçersiz HTTPS URL: {link}")

    news_id = "aa:" + hashlib.sha256(norm_url.encode("utf-8")).hexdigest()

    title = clean_html(raw_item.get("title") or "")
    if not title:
        raise ValueError("Haber başlığı boş olamaz")

    summary = clean_html(raw_item.get("summary") or "")

    published_raw = raw_item.get("published") or raw_item.get("published_at")
    published_at = parse_rfc3339_or_none(published_raw)

    fetched_raw = raw_item.get("fetched_at")
    fetched_at = parse_rfc3339_or_none(fetched_raw) or published_at or now_rfc3339()

    full_text = f"{title} {summary}"
    symbols = extract_symbols(full_text)
    matched_keywords = raw_item.get("matched_keywords") or extract_keywords(full_text)
    matched_keywords = list(dict.fromkeys(matched_keywords))

    return {
        "schema_version": "1.0",
        "news_id": news_id,
        "source": "AA",
        "source_id": raw_item.get("source_id") or None,
        "title": title,
        "summary": summary,
        "url": norm_url,
        "published_at": published_at,
        "fetched_at": fetched_at,
        "symbols": symbols,
        "matched_keywords": matched_keywords,
        "disclosure_type": None,
    }


def adapt_investing_news(raw_item: dict[str, Any]) -> dict[str, Any]:
    """Ham Investing.com haberini News v1.0 formatına çevirir."""
    link = raw_item.get("link") or raw_item.get("url") or ""
    norm_url = normalize_url(link)
    if not norm_url.startswith("https://"):
        raise ValueError(f"Geçersiz HTTPS URL: {link}")

    news_id = "investing:" + hashlib.sha256(norm_url.encode("utf-8")).hexdigest()

    title = clean_html(raw_item.get("title") or "")
    if not title:
        raise ValueError("Haber başlığı boş olamaz")

    summary = clean_html(raw_item.get("summary") or "")

    published_raw = raw_item.get("published") or raw_item.get("published_at")
    published_at = parse_rfc3339_or_none(published_raw)

    fetched_raw = raw_item.get("fetched_at")
    fetched_at = parse_rfc3339_or_none(fetched_raw) or published_at or now_rfc3339()

    full_text = f"{title} {summary}"
    symbols = extract_symbols(full_text)
    matched_keywords = raw_item.get("matched_keywords") or extract_keywords(full_text)
    matched_keywords = list(dict.fromkeys(matched_keywords))

    return {
        "schema_version": "1.0",
        "news_id": news_id,
        "source": "INVESTING",
        "source_id": raw_item.get("source_id") or None,
        "title": title,
        "summary": summary,
        "url": norm_url,
        "published_at": published_at,
        "fetched_at": fetched_at,
        "symbols": symbols,
        "matched_keywords": matched_keywords,
        "disclosure_type": None,
    }
