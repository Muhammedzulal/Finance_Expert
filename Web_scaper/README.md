# Finance Expert - Web Scraper & Piyasa Verisi Akış Sistemi

Bu modül; KAP, Bloomberg HT, Mynet Finans, Anadolu Ajansı (AA) ve Investing.com haber kaynakları ile BIST hisse senedi piyasa fiyatlarını periyodik olarak tarar, sözleşmelere göre doğrular ve backend REST API'ye iletir.

---

## Desteklenen Kaynaklar

| Kaynak | Modül | Protokol / Yöntem | Sözleşme Adı | Açıklama |
|---|---|---|---|---|
| **KAP** | `kap_scraper.py` | Playwright Browser Automation | `KAP` | Kamuyu Aydınlatma Platformu günlük bildirimleri |
| **Bloomberg HT** | `blmbrght.py` | RSS / XML Feed | `BLOOMBERG_HT` | Bloomberg HT finansal haber akışı (5 dk döngü) |
| **Mynet Finans** | `mynet_scraper.py` | HTTP / BeautifulSoup | `MYNET` | Borsa ve ekonomi haberleri, hisse analizleri |
| **Anadolu Ajansı** | `aa_scraper.py` | RSS / XML Feed | `AA` | AA Ekonomi kategorisi haber akışı |
| **Investing.com** | `investing_scraper.py` | RSS / XML Feed | `INVESTING` | Borsa ve hisse senedi piyasa haberleri |
| **BIST Fiyatları** | `price_scraper.py` | Mynet Borsa + yfinance fallback | `Quote v1.0` | BIST hisselerinin canlı/gecikmeli piyasa fiyatları |

---

## Kullanım Komutları

### 1. Tüm Kaynakları ve Fiyatları Merkezi Zamanlayıcıyla Çalıştırma
```bash
# Canlı periyodik döngü (varsayılan: 5 dakikada bir otomatik tarama ve backend aktarımı)
python Web_scaper/news_scheduler.py

# Tek bir seferlik döngü çalıştır ve çık
python Web_scaper/news_scheduler.py --once

# Backend'e göndermeden sadece yerel JSON'lara yazarak test et
python Web_scaper/news_scheduler.py --once --no-backend
```

### 2. Bağımsız Bot Çalıştırma
Her bir bot bağımsız olarak da çalıştırılabilir ve kendi zamanlanmış döngüsünü korur:
```bash
# Bloomberg HT (5 dakikalık canlı döngü)
python Web_scaper/blmbrght.py
python Web_scaper/blmbrght.py --once

# KAP Bildirimleri
python Web_scaper/kap_scraper.py

# Mynet Finans
python Web_scaper/mynet_scraper.py
python Web_scaper/mynet_scraper.py --once

# Anadolu Ajansı (AA)
python Web_scaper/aa_scraper.py
python Web_scaper/aa_scraper.py --once

# Investing.com
python Web_scaper/investing_scraper.py
python Web_scaper/investing_scraper.py --once

# BIST Fiyat Eşleştirici
python Web_scaper/price_scraper.py --symbols THYAO,GARAN,ASELS --once
```

### 3. Toplu Senkronizasyon ve Şema Doğrulama
```bash
# Yerel tüm JSON dosyalarını sözleşmeye göre doğrula (backend'e göndermeden)
python Web_scaper/sync_to_backend.py --validate-only

# Tüm kaynaklardan taze veri çek ve backend'e gönder
python Web_scaper/sync_to_backend.py --fetch-all
```

---

## Hisse Kodu ve Fiyat Eşleştirmesi

1. **Hisse Kodu Çıkarma (`news_adapter.extract_symbols`)**:
   - `COMPANY_SYMBOL_MAP`: BIST 100, BIST 30 ve popüler hisselerin unvan ve marka isimlerini sembolle eşleştirir.
   - Regex desenleri: `BIST: THYAO`, `(GARAN)`, `[ASELS]`, `#THYAO`, `THYAO.IS`.
   - Yanlış Pozitif Filtresi: "CAN", "GEN", "AL", "BEN", "NET" gibi Türkçe kelimeler metin içinde genel geçtiğinde yanlışlıkla sembol sanılmaz.
2. **Fiyat Çekme ve Eşleştirme (`price_scraper.py`)**:
   - Öncelikli olarak Mynet Finans borsa sayfalarından canlı veri çeker.
   - Bulunamayan hisseler için yfinance fallback'i devreye girer.
   - Fiyat verisi 2-6 basamaklı `Money` (`316.25 TRY`) formatına dönüştürülür ve `Quote v1.0` şemasına göre doğrulanır.
   - Haberde geçen semboller için anlık fiyat eşleştirmesi desteklenir (`match_and_fetch_quotes_for_news`).

---

## Eksik ve Hatalı Veri Kontrolleri (`data_validator.py`)

- **Başlık Kontrolü**: Boş, 3 karakterden kısa veya arındırılmamış ham HTML etiketleri içeren başlıklar reddedilir.
- **URL Güvenliği**: HTTPS zorunludur; geçersiz hostname veya düzensiz URL'ler karantinaya alınır.
- **Tarih Denetimi**: RFC 3339 / ISO 8601 saat dilimli format zorunludur. Geleceğe dönük veya 2000 öncesi anomali tarihleri reddedilir.
- **Fiyat Denetimi**: Negatif, sıfır veya biçim dışı fiyatlar elenir.
- **Karantina**: Doğrulanamayan kayıtlar `quarantine_records.json` dosyasına hata sebebi ve zaman damgasıyla izole edilir; ana akış asla kesintiye uğramaz.
