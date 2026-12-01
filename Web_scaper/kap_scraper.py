import argparse
import json
import os
import re
import urllib.request

from news_adapter import (
    adapt_kap_disclosure,
    clean_html,
    normalize_kap_title,
    parse_rfc3339_or_none,
)
from backend_client import BackendClient
from data_validator import DataValidator

HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"
    ),
    "Accept-Language": "tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7",
}

BOILERPLATE_MARKERS = (
    "Yukarıdaki açıklamalarımızın, Sermaye Piyasası Kurulu'nun",
    "Bildirimlerin MKK tarafından KAP'a aktarılarak kamuya duyurulmuş olması",
    "İşbu açıklamamızın İngilizce çevirisi",
)


def _trim_detail_text(text: str, max_len: int = 900) -> str:
    """Açıklama metninden yasal dipnotları ayıklar ve okunaklı uzunluğa kısaltır."""
    cleaned = re.sub(r"\s+", " ", text or "").strip()
    for marker in BOILERPLATE_MARKERS:
        idx = cleaned.find(marker)
        if idx > 20:
            cleaned = cleaned[:idx].strip()
    if len(cleaned) <= max_len:
        return cleaned
    cut = cleaned[:max_len]
    last_dot = cut.rfind(".")
    if last_dot > max_len // 2:
        return cut[: last_dot + 1].strip()
    return cut.rsplit(" ", 1)[0].strip() + "..."


def parse_kap_detail_html(html: str) -> dict[str, str]:
    """KAP bildirim detay sayfası HTML'inden tarih, hisse kodu ve Türkçe detay metnini çıkarır."""
    result: dict[str, str] = {}
    if not html:
        return result

    # 1. Yayın tarihi (JSON metadata -> publishDate, fallback DD.MM.YYYY HH:MM:SS)
    pub_matches = re.findall(r'\\?"publishDate\\?"\s*:\s*\\?"([^"\\]+)\\?"', html)
    if pub_matches:
        parsed_pub = parse_rfc3339_or_none(pub_matches[0])
        if parsed_pub:
            result["published_at"] = parsed_pub
    if "published_at" not in result:
        date_matches = re.findall(r"\d{2}\.\d{2}\.\d{4}\s+\d{2}:\d{2}(?::\d{2})?", html)
        for dm in date_matches:
            parsed_pub = parse_rfc3339_or_none(dm)
            if parsed_pub:
                result["published_at"] = parsed_pub
                break

    # 2. Hisse kodu (JSON metadata -> stockCode veya relatedStocks)
    sc_matches = re.findall(r'\\?"stockCode\\?"\s*:\s*\\?"([^"\\]+)\\?"', html)
    rs_matches = re.findall(r'\\?"relatedStocks\\?"\s*:\s*\\?"([^"\\]+)\\?"', html)
    codes = []
    for raw_code in sc_matches[:1] + rs_matches[:1]:
        for part in raw_code.replace(";", ",").split(","):
            c = part.strip().upper()
            if c and c not in ("-", "NULL", "NONE") and c not in codes:
                codes.append(c)
    if codes:
        result["stock_code"] = ", ".join(codes)

    # 3. Türkçe detay açıklama metni
    detail_parts = []
    try:
        from bs4 import BeautifulSoup

        soup = BeautifulSoup(html, "html.parser")
        for en in soup.select(".content-en"):
            en.decompose()

        for block in soup.select(".text-block-value"):
            txt = re.sub(r"\s+", " ", block.get_text(" ", strip=True)).strip()
            if len(txt) > 15 and not any(txt.startswith(m) for m in BOILERPLATE_MARKERS):
                if txt not in detail_parts:
                    detail_parts.append(txt)

        if detail_parts:
            result["detail_text"] = _trim_detail_text(" ".join(detail_parts))
        else:
            area = soup.select_one(".disclosureScrollableArea")
            if area:
                txt = re.sub(r"\s+", " ", area.get_text(" ", strip=True)).strip()
                match = re.search(r"(?:Ek\s+Açıklamalar|Açıklamalar)\s+(.*)", txt)
                if match:
                    extracted = _trim_detail_text(match.group(1))
                    if len(extracted) > 15:
                        result["detail_text"] = extracted
    except ImportError:
        # bs4 yüklü değilse yalın regex ile Türkçe text-block-value çıkarımı
        no_en = re.sub(
            r'<div[^>]*class="[^"]*content-en[^"]*"[^>]*>.*?</div>',
            " ",
            html,
            flags=re.DOTALL | re.IGNORECASE,
        )
        for m in re.findall(
            r'<div[^>]*class="[^"]*text-block-value[^"]*"[^>]*>(.*?)</div>',
            no_en,
            flags=re.DOTALL | re.IGNORECASE,
        ):
            txt = clean_html(m)
            if len(txt) > 15 and not any(txt.startswith(b) for b in BOILERPLATE_MARKERS):
                if txt not in detail_parts:
                    detail_parts.append(txt)
        if detail_parts:
            result["detail_text"] = _trim_detail_text(" ".join(detail_parts))

    return result


def fetch_kap_disclosure_detail(disclosure_id: str, timeout: int = 12) -> dict[str, str]:
    """Tek bir KAP bildiriminin detay sayfasını çekip tarih, hisse kodu ve açıklama metnini döndürür."""
    if not disclosure_id:
        return {}
    url = f"https://www.kap.org.tr/tr/Bildirim/{disclosure_id}"
    try:
        req = urllib.request.Request(url, headers=HEADERS)
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            html = resp.read().decode("utf-8", "replace")
        return parse_kap_detail_html(html)
    except Exception as e:
        print(f"⚠️ KAP detay çekilemedi ({disclosure_id}): {e}")
        return {}


def enrich_kap_disclosures(disclosures: list[dict], fetch_details: bool = True) -> list[dict]:
    """KAP bildirim listesini başlık boşluğu, tarih, hisse kodu ve detay metniyle zenginleştirir."""
    enriched = []
    for item in disclosures:
        updated = dict(item)
        updated["title"] = normalize_kap_title(updated.get("title") or "")
        disclosure_id = str(updated.get("disclosure_id") or "").strip()

        if fetch_details and disclosure_id:
            detail = fetch_kap_disclosure_detail(disclosure_id)
            if detail.get("published_at") and not updated.get("published_at"):
                updated["published_at"] = detail["published_at"]
            if detail.get("detail_text"):
                updated["detail_text"] = detail["detail_text"]
                # Kısa veya bildirim türünü tekrar eden özeti zenginleştir
                raw_summary = (updated.get("summary") or "").strip()
                raw_type = (updated.get("disclosure_type") or "").strip()
                if (
                    not raw_summary
                    or raw_summary.lower() == raw_type.lower()
                    or len(raw_summary) < 25
                ):
                    updated["summary"] = detail["detail_text"]
                elif detail["detail_text"] not in raw_summary:
                    updated["summary"] = f"{raw_summary} — {detail['detail_text']}"
            current_stock = (updated.get("stock_code") or "").strip()
            if (not current_stock or current_stock == "-") and detail.get("stock_code"):
                updated["stock_code"] = detail["stock_code"]

        enriched.append(updated)
    return enriched


def _extract_row_date(tds) -> str | None:
    """KAP sonuç tablosu satırındaki tarih/saat hücresini tespit eder."""
    for td in tds[:5]:
        txt = re.sub(r"\s+", " ", td.get_text(" ", strip=True)).strip()
        parsed = parse_rfc3339_or_none(txt)
        if parsed:
            return parsed
    return None


def scrape_kap_today(sync_backend: bool = True, fetch_details: bool = True):
    from bs4 import BeautifulSoup
    from playwright.sync_api import sync_playwright

    with sync_playwright() as p:
        # Otomasyon tespitini zorlaştıran argümanlar
        browser = p.chromium.launch(
            headless=True, args=["--disable-blink-features=AutomationControlled"]
        )

        # Gerçek tarayıcı süsü (User-Agent) ekliyoruz
        context = browser.new_context(
            viewport={"width": 1280, "height": 800},
            user_agent=HEADERS["User-Agent"],
        )
        page = context.new_page()

        print("🌍 KAP sorgu sayfasına gidiliyor...")
        page.goto("https://www.kap.org.tr/tr/bildirim-sorgu", wait_until="networkidle")

        print("🖱️ 'Ara' butonuna tıklanıyor...")
        try:
            ara_button = page.get_by_role(
                "button", name=re.compile("Ara", re.IGNORECASE)
            )
            if not ara_button.is_visible():
                ara_button = page.locator(
                    "button:has-text('Ara'), div:has-text('Ara')"
                ).last

            ara_button.click()
            print("✅ 'Ara' butonuna başarıyla tıklandı!")

        except Exception as e:
            print(f"⚠️ Buton standart yolla tıklanamadı, JavaScript tetikleniyor: {e}")
            page.evaluate("""
                () => {
                    const btns = Array.from(document.querySelectorAll('button, div, a'));
                    const target = btns.find(b => b.innerText.trim() === 'Ara');
                    if (target) target.click();
                }
            """)

        print("⏳ Sonuç tablosu bekleniyor...")
        try:
            page.wait_for_selector("tr[id^='notification']", timeout=20000)
            print("🎉 Bildirimler ekrana geldi!")

            html_content = page.content()
            soup = BeautifulSoup(html_content, "html.parser")
            rows = soup.find_all("tr", id=lambda x: x and x.startswith("notification"))

            disclosures = []
            for row in rows:
                checkbox_input = row.find("input", {"type": "checkbox"})
                disclosure_id = checkbox_input.get("id") if checkbox_input else None

                tds = row.find_all("td")
                if len(tds) > 7:
                    raw_title = tds[4].get_text(separator=" ", strip=True) if len(tds) > 4 else ""
                    title = normalize_kap_title(raw_title)
                    disclosure_type = (
                        tds[6].get_text(separator=" ", strip=True) if len(tds) > 6 else ""
                    )
                    summary = tds[7].get_text(separator=" ", strip=True) if len(tds) > 7 else ""
                    stock = tds[8].get_text(separator=" ", strip=True) if len(tds) > 8 else ""
                    published_at = _extract_row_date(tds)

                    item = {
                        "source": "KAP",
                        "disclosure_id": disclosure_id,
                        "stock_code": stock,
                        "title": title,
                        "disclosure_type": disclosure_type,
                        "summary": summary,
                        "published_at": published_at,
                        "detail_url": (
                            f"https://www.kap.org.tr/tr/Bildirim/{disclosure_id}"
                            if disclosure_id
                            else ""
                        ),
                    }
                    disclosures.append(item)

            if fetch_details and disclosures:
                print(f"🔎 {len(disclosures)} adet KAP bildiriminin detay metni ve tarihleri çekiliyor...")
                disclosures = enrich_kap_disclosures(disclosures, fetch_details=True)

            adapted_news = []
            for item in disclosures:
                try:
                    adapted = adapt_kap_disclosure(item)
                    is_valid, val_err = DataValidator.validate_news_item(
                        adapted, quarantine_on_failure=True
                    )
                    if is_valid:
                        adapted_news.append(adapted)
                    else:
                        print(f"⚠️ KAP bildirimi doğrulama hatası ({val_err})")
                except Exception as err:
                    print(f"⚠️ Bildirim normalize edilemedi ({item.get('disclosure_id')}): {err}")

            print(f"💾 Toplam {len(disclosures)} adet bildirim çekildi.")

            script_dir = os.path.dirname(os.path.abspath(__file__))
            file_path = os.path.join(script_dir, "kap_today_disclosures.json")

            with open(file_path, "w", encoding="utf-8") as f:
                json.dump(disclosures, f, ensure_ascii=False, indent=4)
            print("✅ Veriler 'kap_today_disclosures.json' dosyasına yazıldı.")

            # Backend'e otomatik aktarım
            if sync_backend and adapted_news:
                client = BackendClient()
                active_symbols = client.get_active_stocks()
                print(f"📡 {len(adapted_news)} adet KAP bildirimi backend'e aktarılıyor ({client.base_url})...")
                stats = client.send_news_batch(adapted_news, active_symbols=active_symbols)
                print(
                    f"   Sonuç: {stats['created']} yeni kaydedildi, "
                    f"{stats['duplicate']} tekrar, {stats['failed']} hata."
                )
                for detail in stats.get("details", []):
                    if detail.get("status") == "failed":
                        print(f"   ❌ Hata [{detail.get('news_id')}]: {detail.get('error')}")

            browser.close()
            return adapted_news

        except Exception as e:
            print(f"❌ Tablo yüklenirken hata oluştu: {e}")
            page.screenshot(path="debug_error2.png")
            browser.close()
            return []


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="KAP Bildirim Çekici ve Backend Aktarıcısı")
    parser.add_argument("--no-backend", action="store_true", help="Backend aktarımını atla, sadece JSON'a yaz")
    parser.add_argument("--no-details", action="store_true", help="Detay sayfalarını çekmeyi atla")
    parser.add_argument(
        "--enrich-existing",
        action="store_true",
        help="Mevcut kap_today_disclosures.json dosyasını detay metni ve tarihlerle zenginleştir",
    )
    args = parser.parse_args()

    if args.enrich_existing:
        script_dir = os.path.dirname(os.path.abspath(__file__))
        file_path = os.path.join(script_dir, "kap_today_disclosures.json")
        with open(file_path, "r", encoding="utf-8") as f:
            existing = json.load(f)
        enriched = enrich_kap_disclosures(existing, fetch_details=not args.no_details)
        with open(file_path, "w", encoding="utf-8") as f:
            json.dump(enriched, f, ensure_ascii=False, indent=4)
        print(f"✅ {len(enriched)} adet mevcut KAP bildirimi zenginleştirildi.")
    else:
        scrape_kap_today(sync_backend=not args.no_backend, fetch_details=not args.no_details)
