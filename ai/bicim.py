"""Türkçe metin biçimi ve tutarlılık kuralları (haber analizi + grafik yorumu ortak).

1. metni_duzenle: Modelin yazdığı metni tek biçime getirir. Anlamı değiştirmez.
   - fazla boşluklar, "% 3,2" -> "%3,2", "%-0,9 düşüş" -> "%0,9 düşüş"
   - "bandları" -> "bantları" (TDK yazımı), ".." -> "."
   - ilk harf büyük (Türkçe i/İ kuralıyla), sonda nokta
   - para birimi: "dolar" -> "USD", "lira" -> "TL" (sayıdan sonra geldiğinde)
2. yon_celiskisi: Gerekçe açıkça olumsuzken yön "positive" (ya da tersi) ise çelişkiyi döndürür.
   1 Aralık 2026 uçtan uca denemesinde Akbank haberinde gerekçe "kârlılığı baskılayacak,
   zorluk yaratıyor" derken yön "positive" çıkmıştı.
3. Uzunluk standardı: özet ve gerekçe için üst sınırlar.
"""

import re

OZET_EN_FAZLA = 400      # karakter
GEREKCE_EN_FAZLA = 300   # karakter


def tr_kucuk(metin):
    return metin.replace("İ", "i").replace("I", "ı").lower()


def _tr_buyuk_ilk(metin):
    if not metin:
        return metin
    ilk = metin[0]
    ilk = {"i": "İ", "ı": "I"}.get(ilk, ilk.upper())
    return ilk + metin[1:]


def metni_duzenle(metin):
    """Anlamı değiştirmeden biçimi standartlaştırır."""
    if not isinstance(metin, str):
        return metin
    s = re.sub(r"\s+", " ", metin).strip()
    s = re.sub(r"%\s+(?=\d)", "%", s)                       # "% 3,2" -> "%3,2"
    # "%-0,9 düşüş" / "%-0,9'luk düşüş": yön kelimesi zaten var, eksi işareti fazla
    s = re.sub(r"%-(\d+(?:[.,]\d+)?)((?:'\w+)?\s+(?:düşüş|geriley|azal|kayb|değer kayb))", r"%\1\2", s)
    s = re.sub(r"\bband(lar|ları|larının|larına|larında)\b", r"bant\1", s)
    s = re.sub(r"\bBand(lar|ları|larının|larına|larında)\b", r"Bant\1", s)
    s = re.sub(r"(\d)\s+dolar(?!\w)", r"\1 USD", s)
    s = re.sub(r"(\d)\s+(?:Türk\s+)?lira(?!\w)", r"\1 TL", s)
    s = re.sub(r"\s+([.,;:!?])", r"\1", s)                  # noktalama öncesi boşluk
    s = re.sub(r"\.{2,}", ".", s)
    s = _tr_buyuk_ilk(s)
    if s and s[-1] not in ".!?":
        s += "."
    return s


# Kök olarak aranır (kelime başında). Karışık gerekçede (ikisinden de var) çelişki sayılmaz.
OLUMSUZ_IPUCLARI = [
    "baskı", "zorluk", "zorlaş", "düşüş", "düşür", "gerile", "azal", "kayıp", "kayb", "zarar",
    "olumsuz", "risk", "endişe", "kötüleş", "daral", "yavaşla", "sorun", "ceza", "iptal",
    "zayıfla", "aşın", "temerrüt",
]
OLUMLU_IPUCLARI = [
    "artış", "artır", "arttı", "artacak", "büyü", "yüksel", "olumlu", "güçlen", "kazanç", "iyileş",
    "toparlan", "rekor", "kâr artış", "gelir artış", "destekle", "genişle",
]


def _ipucu_var(kucuk, ipuclari):
    return [i for i in ipuclari if re.search(rf"(?<!\w){re.escape(i)}", kucuk)]


def yon_celiskisi(yon, gerekce):
    """Çelişki varsa açıklamasını, yoksa None döndürür."""
    kucuk = tr_kucuk(gerekce or "")
    olumsuz = _ipucu_var(kucuk, OLUMSUZ_IPUCLARI)
    olumlu = _ipucu_var(kucuk, OLUMLU_IPUCLARI)
    if yon == "positive" and olumsuz and not olumlu:
        return f"yön olumlu ama gerekçe olumsuz ({', '.join(olumsuz[:3])})"
    if yon == "negative" and olumlu and not olumsuz:
        return f"yön olumsuz ama gerekçe olumlu ({', '.join(olumlu[:3])})"
    return None


def uzunluk_sorunu(ozet, gerekceler):
    if len(ozet or "") > OZET_EN_FAZLA:
        return f"özet çok uzun ({len(ozet)} > {OZET_EN_FAZLA} karakter)"
    for g in gerekceler:
        if len(g or "") > GEREKCE_EN_FAZLA:
            return f"gerekçe çok uzun ({len(g)} > {GEREKCE_EN_FAZLA} karakter)"
    return None
