"""İlgi filtresi: haberi modele göndermeden önce "analiz etmeye değer mi?" diye ayırır.

Kategoriler:
  hisse      -> Hisseyle eşleşmiş, içeriği olan haber. Modelle normal analiz.
  genel      -> Hissesi yok ama piyasayla ilgili (faiz, enflasyon, petrol...). Model sadece özet yazar.
  bilgisiz   -> Hisseli ama içeriği boş KAP bildirimi (ör. sadece "Pay Alım Satım Bildirimi").
                Model çağrılmaz; her hisse "uncertain" olarak işaretlenir.
  rutin      -> Bilgi taşımayan rutin bildirim (Finansal Takvim, Genel Bilgi Formu...).
  hisse_disi -> Pay dışı araç (varant, kira sertifikası, tahvil kuponu); hisseye etki değerlendirilmez.
  toplu      -> Çok sayıda şirketi kapsayan genel KAP duyurusu; hisse bazında değerlendirilmez.
  eslesmemis -> Şirkete özel KAP bildirimi ama hisse kodu bulunamamış. İlgisiz DEĞİLDİR;
                etki değerlendirilemez, eşleşmeyen şirket adları Muhammed'e bildirilmek üzere listelenir.
  ilgisiz    -> Piyasayla doğrudan ilgisi olmayan haber (ör. kamu personel alımı).

Model çağrılmayan kategorilerde sözleşmeye uygun bir analiz yine kaydedilir:
model "kural-filtresi", açıklayıcı bir özet ve (bilgisiz dışında) boş impacts.
Böylece backend'deki iş tamamlanır ve uygulamada neden etki gösterilmediği okunur.

Elle deneme (model gerekmez):
  python ai/ilgi_filtresi.py --dosya ai/ornekler/gercek_haberler.json
"""

import argparse
import json
import re
import sys
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

AI = Path(__file__).resolve().parent
sys.path.insert(0, str(AI))

from analiz import tr_kucuk  # noqa: E402
from bicim import metni_duzenle  # noqa: E402

KURAL_MODELI = "kural-filtresi"
KURAL_SURUMU = "ilgi-filtresi-v1"
TOPLU_SINIR = 3  # Bundan fazla hisse içeren duyuru hisse bazında analiz edilmez

RUTIN_TURLER = [
    "finansal takvim", "şirket genel bilgi formu", "kurumsal yönetim bilgi formu",
    "kamuyu aydınlatma platformu duyurusu", "sürdürülebilirlik", "faaliyet raporu",
]
HISSE_DISI_ISARETLERI = [
    "pay dışında sermaye piyasası aracı", "varant", "kira sertifika", "isin kodlu tahvil",
    "borçlanma aracı", "yatırım kuruluşu varant", "kupon oran",
]
# Piyasa ile ilgili sayılması için en az birinin geçmesi gereken kelimeler (kök olarak)
PIYASA_KELIMELERI = [
    "borsa", "bist", "hisse", "endeks", "piyasa", "faiz", "enflasyon", "merkez bankası", "fed",
    "dolar", "euro", "kur", "döviz", "altın", "petrol", "doğalgaz", "emtia", "tahvil", "bono",
    "bilanço", "kâr", "zarar", "temettü", "sermaye", "şirket", "yatırım", "kredi",
    "temerrüt", "ihracat", "ithalat", "büyüme", "daralma", "ekonomi", "resesyon", "volatilite",
    "fon", "banka", "spk", "halka arz", "satın alma", "birleşme",
    # 1 Aralık uçtan uca denemesinde yanlışlıkla "ilgisiz" sayılan haberlerden
    "işsizlik", "hazine", "borçlanma", "iç borç", "bütçe", "vergi", "cari açık", "dış ticaret",
    "bakır", "gümüş", "alüminyum", "çelik", "metal", "maden", "fiyat",
]
# Bildirim türünden başka bir şey söylemeyen kısa özetler
BOS_OZET_UZUNLUGU = 40


@dataclass
class Karar:
    kategori: str
    neden: str
    model_gerekli: bool
    ozet: str = ""
    etkiler: list = field(default_factory=list)


def _sirket_adi(baslik):
    """KAP başlığından şirket adı: 'IŞIKLAR ... A.Ş.Özel Durum' -> 'IŞIKLAR ... A.Ş.'"""
    if baslik.startswith("KAMUYU AYDINLATMA PLATFORMU") or "A.Ş." not in baslik:
        return None
    return baslik.split("A.Ş.", 1)[0].strip() + " A.Ş."


def _tur(haber):
    return (haber.get("disclosure_type") or "").strip()


def _icerik_bos_mu(haber):
    """Özet yoksa ya da sadece bildirim türünü tekrar ediyorsa içerik yok sayılır."""
    ozet = tr_kucuk((haber.get("summary") or "").strip())
    tur = tr_kucuk(_tur(haber))
    if len(ozet) < 5:
        return True
    if tur and (ozet in tur or tur in ozet) and len(ozet) < BOS_OZET_UZUNLUGU:
        return True
    return ozet in {"pay alım satım bildirimi", "pay alımı hk.", "pay satışı hk."}


def degerlendir(haber):
    """Haberin kategorisini ve model gerekip gerekmediğini döndürür."""
    semboller = haber.get("symbols") or []
    tur = _tur(haber)
    kucuk = tr_kucuk(" ".join([haber.get("title") or "", haber.get("summary") or "", tur]))
    kaynak_adi = _sirket_adi(haber.get("title") or "") or (semboller[0] if len(semboller) == 1 else None)
    on_ek = f"{kaynak_adi}: " if kaynak_adi else ""

    if len(semboller) > TOPLU_SINIR:
        return Karar("toplu", f"{len(semboller)} hisseli genel duyuru", False,
                     f"Birden çok şirketi ({len(semboller)} hisse) kapsayan genel KAP duyurusu; "
                     "hisse bazında etki değerlendirilmedi.")

    if any(i in kucuk for i in HISSE_DISI_ISARETLERI):
        return Karar("hisse_disi", "pay dışı sermaye piyasası aracı", False,
                     f"{on_ek}Pay dışı bir sermaye piyasası aracına (varant, kira sertifikası ya da "
                     "borçlanma aracı) ilişkin bildirim; hisseye etkisi değerlendirilmedi.")

    if any(r in tr_kucuk(tur) for r in RUTIN_TURLER):
        return Karar("rutin", f"rutin bildirim: {tur}", False,
                     f"{on_ek}Rutin bildirim ({tur}); fiyatı etkileyecek yeni bir bilgi içermiyor.")

    if semboller and haber.get("source") == "KAP" and _icerik_bos_mu(haber):
        neden = tur or "içerik yok"
        return Karar("bilgisiz", f"içeriksiz bildirim: {neden}", False,
                     f"{on_ek}{neden}; bildirimin ayrıntıları haber metninde yer almıyor.",
                     [{"symbol": s, "direction": "uncertain", "confidence": 0.3,
                       "reason": "Bildirimin ayrıntıları (miktar, fiyat, taraf) haber metninde yok; "
                                 "etki değerlendirilemedi."} for s in semboller])

    if semboller:
        return Karar("hisse", "hisseyle eşleşmiş haber", True)

    if haber.get("source") == "KAP":
        ek = "" if _icerik_bos_mu(haber) else f" ({(haber.get('summary') or '').strip().rstrip('.')})"
        return Karar("eslesmemis", "KAP bildirimi, hisse kodu eşleşmedi", False,
                     f"{on_ek}{tur or 'KAP bildirimi'}{ek}. Hisse kodu eşleştirilemediği için "
                     "etki değerlendirilmedi.")

    # Kelime başında eşleşme: "kur" kelimesi "kurul" ya da "kurumsal" içinde sayılmasın
    if not any(re.search(rf"(?<!\w){re.escape(k)}(?!\w)|(?<!\w){re.escape(k)}(?=[a-zçğıöşüâ]{{1,6}}(?!\w))",
                         kucuk) and not (k == "kur" and re.search(r"(?<!\w)kur(ul|um|ucu|tar|ma)", kucuk) and
                                         not re.search(r"(?<!\w)kur(?!\w)|(?<!\w)kurda|(?<!\w)kuru(?!l|m)", kucuk))
               for k in PIYASA_KELIMELERI):
        return Karar("ilgisiz", "piyasa kelimesi yok", False,
                     f"Piyasa ile doğrudan ilgili olmayan haber: {haber.get('title', '').strip()}")

    return Karar("genel", "hissesiz piyasa haberi", True)


def kural_analizi(haber, karar, surum, uyari):
    """Model çağrılmadan, sözleşmeye uygun Analysis nesnesi."""
    analiz = {
        "schema_version": surum,
        "analysis_id": f"analysis:{haber['news_id']}:{KURAL_SURUMU}",
        "news_id": haber["news_id"],
        "model": KURAL_MODELI,
        "prompt_version": KURAL_SURUMU,
        "created_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "summary": metni_duzenle(karar.ozet),
        "impacts": karar.etkiler,
    }
    if uyari:
        analiz["disclaimer"] = uyari
    return analiz


def main():
    p = argparse.ArgumentParser(description="Haberleri ilgi kategorilerine ayırır (model gerekmez).")
    p.add_argument("--dosya", default=str(AI / "ornekler" / "gercek_haberler.json"),
                   help="News listesi içeren JSON (varsayılan: ai/ornekler/gercek_haberler.json)")
    a = p.parse_args()

    haberler = json.loads(Path(a.dosya).read_text(encoding="utf-8"))
    sayac = Counter()
    for h in haberler:
        k = degerlendir(h)
        sayac[k.kategori] += 1
        isaret = "MODEL" if k.model_gerekli else "kural"
        print(f"{k.kategori:10} {isaret:5} | {','.join(h.get('symbols') or [])[:18]:18} | "
              f"{h['title'][:60]}  ({k.neden})")

    eslesmeyen = sorted({_sirket_adi(h["title"]) or h["title"][:40] for h in haberler
                         if degerlendir(h).kategori == "eslesmemis"})
    if eslesmeyen:
        print("\nHisse kodu eşleşmeyen şirketler (Muhammed'in eşleştirme tablosu için):")
        for ad in eslesmeyen:
            print(f"  - {ad}")

    model = sum(v for kat, v in sayac.items() if kat in ("hisse", "genel"))
    print(f"\n{len(haberler)} haber: " + ", ".join(f"{k} {v}" for k, v in sayac.most_common()))
    print(f"Modele gidecek: {model}, kuralla geçilecek: {len(haberler) - model}")


if __name__ == "__main__":
    main()
