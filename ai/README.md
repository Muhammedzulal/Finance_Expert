# AI modülü (Kutay)

Haberleri Groq API ile analiz edip `contracts/` altındaki **Analysis** sözleşmesine
uygun sonuç üretir. Uygulama al/sat/tut önerisi üretmez; haberin olası etkisini açıklar.

## Dosyalar

| Dosya | Görevi |
| --- | --- |
| `worker.py` | Backend'den iş alır (`claim`), analiz eder, sonucu kaydeder ya da `fail` bildirir |
| `ilgi_filtresi.py` | Haberi modele göndermeden ayırır: rutin, içeriksiz, pay dışı araç, toplu duyuru, ilgisiz ve hisse kodu eşleşmemiş haberler kuralla geçilir |
| `analiz.py` | Analiz çekirdeği: prompt, model çağrısı, Türkçe cevabın sözleşmeye çevrilmesi, içerik denetimi |
| `bicim.py` | Türkçe metin biçimi (yüzde, birim, noktalama, büyük harf) ile yön–gerekçe çelişkisi ve uzunluk denetimi |
| `piyasa.py` | Modele verilen fiyat bağlamı (son kapanış, 1/5/20 günlük değişim, RSI, 50 günlük ortalama) |
| `grafik_yorum.py` | Muhammed'in indikatörlerinden (SMA 50, EMA 20, RSI, Bollinger, % değişim) al/sat demeden Türkçe grafik yorumu |
| `tutarlilik.py` | Model aynı habere aynı yorumu yapıyor mu? (gerçek modelle elle çalıştırılır) |
| `test_worker.py` | Groq API, MySQL ve internet gerektirmeyen testler (CI'da çalışır) |
| `sozlesme_taslagi/chart-commentary.schema.json` | Grafik yorumu çıktısının şema taslağı (testlerde doğrulanır) |

## Kurulum

```sh
pip install groq -r requirements-contracts.txt
pip install yfinance        # isteğe bağlı: fiyat bağlamı için
```

`ai/.env.example` dosyasını `ai/.env` olarak kopyalayıp `INTERNAL_API_KEY` ve `GROQ_API_KEY` değerlerini yazın.
`ai/.env` git'e eklenmez.

## Komutlar

```sh
python ai/test_worker.py              # testler
python ai/ilgi_filtresi.py            # 47 gerçek haberin hangi kategoriye düştüğünü gösterir (model gerekmez)
python ai/worker.py                   # backend'e bağlı sürekli çalışma
python ai/worker.py --bir-kez         # bekleyen işleri bitirip çık
python ai/tutarlilik.py               # tutarlılık ölçümü, varsayılan veri ai/ornekler/gercek_haberler.json (GROQ_API_KEY gerekir)
python ai/grafik_yorum.py             # 8 sembol için grafik yorumu (GROQ_API_KEY + yfinance gerekir)
python ai/grafik_yorum.py --dosya ai/ornekler/gercek_indikatorler.json   # internetsiz grafik yorumu
```

## Kurallar

- Model hisse kodu belirlemez; yalnız haberle gelen semboller değerlendirilir.
- Eksik, şemaya uymayan ya da al/sat, hedef fiyat, kesin kazanç içeren çıktı kaydedilmez;
  en fazla 3 deneme yapılır, sonra iş `fail` olarak bildirilir.
- Hisse eşleşmeyen piyasa haberlerinde yalnız özet üretilir, `impacts: []` kaydedilir.
- İlgi filtresinin elediği haberler modele gitmez; `model: "kural-filtresi"` ile açıklayıcı bir
  özet kaydedilir. İçeriği boş hisseli KAP bildirimlerinde her hisse `uncertain` (0.3) işaretlenir.
  Hisse kodu bulunamayan KAP bildirimleri "ilgisiz" sayılmaz, ayrıca listelenir.
- Fiyat verisi yalnız bağlamdır; etki yönünü haberin içeriği belirler. Fiyat verisi
  alınamazsa analiz bağlamsız yapılır.
- Sözleşme sürümü ve varsa zorunlu uyarı metni şemadan okunur.
- Model adı `AI_MODEL` ortam değişkeninden okunur (varsayılan `llama-3.3-70b-versatile`).

## Analiz JSON şablonu ve Türkçe biçim

Her analiz (model ya da kural filtresi) aynı `Analysis` sözleşmesine uyar ve kaydedilmeden önce
şemayla doğrulanır. Model, etki başına önce `gerekce`, sonra `etki` yazar; böylece yön gerekçeye
dayanır. Kaydedilmeden önce:

- Özet ve gerekçeler `bicim.metni_duzenle` ile standartlaştırılır: `% 3` → `%3`,
  `%-0,9 düşüş` → `%0,9 düşüş`, `dolar` → `USD`, `lira` → `TL`, `bandları` → `bantları`,
  noktalama boşlukları, Türkçe büyük harfle başlama (`i` → `İ`) ve cümle sonu noktası.
- Gerekçe yalnız olumsuz ipuçları içerirken yön `positive` (ya da tersi) ise çıktı reddedilir
  ve yeniden denenir. Hem olumlu hem olumsuz ipucu varsa geçer (model `uncertain` seçebilir).
- Özet en fazla 400, gerekçe en fazla 300 karakter olabilir.
- Grafik yorumlarına da aynı biçim düzeltmesi uygulanır.

## Grafik yorumu nasıl çalışır?

1. Kod, indikatörlerden kesin "gerçek" cümleleri çıkarır (ör. "Fiyat 50 günlük ortalamanın %4,2 üzerinde").
2. Model bu gerçekleri 2-4 cümlelik sade bir paragrafa çevirir.
3. Tahmin ("yükselebilir", "bekleniyor"), sinyal ("alım sinyali", "aşırı alım", "destek"),
   ortalamaların "kesiştiği/geçtiği" iddiası, yazıyla sayı ("yüzde bir", "iki ay") ya da
   gerçeklerde olmayan bir sayı içeren yorum reddedilir. Doğru sayı yanlış göstergeye
   yazılmışsa (ör. 50 günlük ortalama farkı "son gün değişimi" diye) o da reddedilir.
4. Model 3 denemede başaramazsa gerçek cümlelerinden oluşan şablon metin kullanılır (`source: "sablon"`).

Çıktı biçimi (`ChartCommentary`, `schema_version: "0.1-taslak"`) henüz `contracts/` içinde yok;
taslağı `ai/sozlesme_taslagi/chart-commentary.schema.json` dosyasındadır ve testlerde gerçek
indikatör verisiyle doğrulanır. Berke onaylayınca sözleşmeye taşınacak, Ensar backend ucunu açacak.
Şimdilik `ai/cikti/grafik_yorumlari.json`'a yazılır.
