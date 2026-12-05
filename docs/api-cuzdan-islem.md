# Cüzdan, Al/Sat, Portföy ve Fiyat Geçmişi API'si

Bu doküman sanal cüzdan tarafındaki beş uç noktayı anlatır. Örnek yanıtlar çalışan backend'den alındı.
Etkileşimli Swagger sayfası backend çalışırken `http://127.0.0.1:8001/docs` adresindedir.

| Yöntem | Yol | Giriş gerekir mi | Ne yapar |
|---|---|---|---|
| GET | `/api/v1/stocks/{symbol}/history` | Hayır | Hissenin fiyat geçmişi (grafik için) |
| GET | `/api/v1/wallets/{wallet_id}` | Evet | Nakit bakiye ve pozisyonlar |
| POST | `/api/v1/wallets/{wallet_id}/trades` | Evet | Sanal alış veya satış |
| GET | `/api/v1/wallets/{wallet_id}/trades` | Evet | İşlem geçmişi (sayfalı) |
| GET | `/api/v1/wallets/{wallet_id}/valuation` | Evet | Portföy değeri ve kâr/zarar |

## 1. Genel kurallar

**Giriş.** `POST /api/v1/users/login` ile alınan token her istekte başlıkta gönderilir:
`Authorization: Bearer <access_token>`. Token 60 dakika geçerlidir; süresi dolunca `401` döner.

**Kimlikler.** Cüzdan ve işlem kimlikleri metindir: `wallet:12`, `trade:85`.
Kullanıcının cüzdan numarası `GET /api/v1/users/me` yanıtındaki `wallet_id` alanındadır (sayı);
istekte `wallet:` önekiyle kullanılır.

**Para ve fiyat.** Yuvarlama kaybı olmaması için sayılar **metin** olarak gelir:
tutarlar 2 ondalık (`"3127.50"`), fiyat ve ortalama maliyet 6 ondalık (`"312.750000"`).
Yuvarlama "yarım yukarı" (ROUND_HALF_UP) yapılır. Para birimi şimdilik yalnızca `TRY`.

**Zaman.** Bütün zamanlar UTC ve ISO 8601 biçimindedir: `"2026-12-02T06:26:39.976238Z"`.

**Sahiplik.** Kullanıcı yalnızca kendi cüzdanını görebilir. Başkasının cüzdanı ile var olmayan
cüzdan aynı yanıtı alır (`404 WALLET_NOT_FOUND`), böylece başka cüzdanların varlığı anlaşılamaz.

## 2. Hata yanıtları

Bütün hatalar aynı biçimdedir:

```json
{"detail": "INSUFFICIENT_FUNDS", "code": "INSUFFICIENT_FUNDS"}
```

- `code`: sabit, büyük harfli kod. **İstemci kararını buna göre vermelidir.**
- `detail`: açıklama. Eski sürümle birebir aynı bırakıldı; mevcut mobil kod ve botlar bozulmasın diye.
  Doğrulama hatalarında (`422 VALIDATION_ERROR`) `detail`, FastAPI'nin alan listesidir:

```json
{
  "detail": [{"type": "greater_than_equal", "loc": ["query", "limit"],
              "msg": "Input should be greater than or equal to 1", "input": "0", "ctx": {"ge": 1}}],
  "code": "VALIDATION_ERROR"
}
```

- Sunucu iç ayrıntıları (SQL, yığın izi) yanıta hiçbir zaman yazılmaz; yalnızca sunucu loguna düşer.

### Hata kodları

| HTTP | `code` | Nerede | Anlamı | Mobilde önerilen davranış |
|---|---|---|---|---|
| 400 | `INVALID_WALLET_ID` | cüzdan uçları | Kimlik `wallet:<sayı>` biçiminde değil | Uygulama hatası; kullanıcıya genel hata |
| 400 | `UNKNOWN_SYMBOL` | al/sat | Hisse kayıtlı değil veya pasif | "Bu hisse işlem görmüyor" |
| 401 | `UNAUTHORIZED` | giriş gereken uçlar | Token yok, bozuk veya süresi dolmuş | Giriş ekranına yönlendir |
| 404 | `WALLET_NOT_FOUND` | cüzdan uçları | Cüzdan yok veya başkasına ait | Oturumu yenile |
| 404 | `STOCK_NOT_FOUND` | fiyat geçmişi | Hisse kayıtlı değil | "Hisse bulunamadı" |
| 404 | `NOT_FOUND` | hepsi | Yol yok | Uygulama hatası |
| 409 | `INSUFFICIENT_FUNDS` | al/sat | Nakit yetmiyor | "Yetersiz bakiye" |
| 409 | `INSUFFICIENT_POSITION` | al/sat | Satılmak istenen adet portföyde yok | "Yetersiz hisse" |
| 409 | `STALE_QUOTE` | al/sat | Güncel ve onaylı fiyat yok (bkz. 4.3) | "Şu an fiyat güncel değil, işlem yapılamıyor" |
| 409 | `IDEMPOTENCY_CONFLICT` | al/sat | Aynı anahtar farklı bir istekle kullanılmış | Yeni anahtarla yeni işlem başlat |
| 409 | `VALIDATION_ERROR` | al/sat | Para birimi uyuşmuyor veya fiyat geçersiz | Genel hata |
| 409 | `TRADE_CONFLICT` | al/sat | Veritabanı kaydı çakıştı | Aynı anahtarla tekrar dene |
| 422 | `VALIDATION_ERROR` | hepsi | İstek alanları hatalı (`detail` listesine bak) | Formdaki alanı işaretle |
| 422 | `INVALID_SYMBOL` | fiyat geçmişi | Hisse kodu biçimi hatalı (büyük harf/rakam, en çok 15) | Uygulama hatası |
| 500 | `INTERNAL_ERROR` | hepsi | Beklenmeyen sunucu hatası | "Bir sorun oluştu, tekrar deneyin" |
| 503 | `DATABASE_UNAVAILABLE` | hepsi | Veritabanına ulaşılamıyor | Önbellekteki veriyi göster, sonra tekrar dene |
| 503 | `POSITION_INTEGRITY_ERROR` | al/sat | Aynı hisse için birden fazla pozisyon satırı (olmamalı) | Genel hata; backend ekibine bildir |

## 3. Uç noktalar

### 3.1 Fiyat geçmişi: `GET /api/v1/stocks/{symbol}/history`

Grafik için en yeni `limit` kaydı **eskiden yeniye** sıralı döndürür. Giriş gerekmez.

| Parametre | Yer | Kural | Varsayılan |
|---|---|---|---|
| `symbol` | yol | `A-Z` ve `0-9`, 1–15 karakter (ör. `THYAO`) | — |
| `limit` | sorgu | 1–500 | 100 |

```json
{
  "symbol": "THYAO",
  "count": 2,
  "history": [
    {"schema_version": "1.0", "symbol": "THYAO", "price": "330.550000", "currency": "TRY",
     "as_of": "2026-12-02T06:26:39.992842Z", "provider": "TEST", "is_delayed": false},
    {"schema_version": "1.0", "symbol": "THYAO", "price": "333.000000", "currency": "TRY",
     "as_of": "2026-12-02T06:26:40.012802Z", "provider": "TEST", "is_delayed": false}
  ]
}
```

Fiyatı hiç olmayan hisse için `200` ve boş `history` döner. Hatalar: `422 INVALID_SYMBOL`,
`422 VALIDATION_ERROR` (limit), `404 STOCK_NOT_FOUND`, `503 DATABASE_UNAVAILABLE`.

### 3.2 Cüzdan: `GET /api/v1/wallets/{wallet_id}`

Nakit, gerçekleşen kâr/zarar ve pozisyonlar (fiyat olmadan). Değer hesabı için 3.5'e bakın.

```json
{
  "schema_version": "1.0",
  "wallet_id": "wallet:61",
  "currency": "TRY",
  "cash_balance": "98194.70",
  "realized_pnl": "71.20",
  "positions": [{"symbol": "THYAO", "quantity": 6, "average_cost": "312.750000"}],
  "updated_at": "2026-12-02T06:26:40.000000Z"
}
```

Hatalar: `400 INVALID_WALLET_ID`, `401 UNAUTHORIZED`, `404 WALLET_NOT_FOUND`, `503 DATABASE_UNAVAILABLE`.

### 3.3 Al/sat: `POST /api/v1/wallets/{wallet_id}/trades`

```json
{
  "schema_version": "1.0",
  "symbol": "THYAO",
  "side": "buy",
  "quantity": 10,
  "idempotency_key": "cc6bc3ee-8c39-4af4-adc8-9a26fb2b5795"
}
```

| Alan | Kural |
|---|---|
| `schema_version` | Yalnızca `"1.0"` |
| `symbol` | Kayıtlı ve aktif hisse |
| `side` | `"buy"` veya `"sell"` |
| `quantity` | Tam sayı, 1 ile 10.000.000 arası |
| `idempotency_key` | UUID; her **yeni** işlem için yeni üretilir |

Başka alan gönderilirse (ör. `price`) istek `422` ile reddedilir. **Fiyat istemciden alınmaz**;
sunucu, hissenin veritabanındaki en son fiyatını kullanır.

**Yanıt (201: yeni işlem yapıldı):**

```json
{
  "schema_version": "1.0",
  "trade_id": "trade:185",
  "wallet_id": "wallet:61",
  "symbol": "THYAO",
  "side": "buy",
  "quantity": 10,
  "idempotency_key": "cc6bc3ee-8c39-4af4-adc8-9a26fb2b5795",
  "execution_price": "312.750000",
  "gross_amount": "3127.50",
  "currency": "TRY",
  "quote_as_of": "2026-12-02T06:26:39.976238Z",
  "executed_at": "2026-12-02T06:26:39.986781Z"
}
```

Bu yanıtta satışın gerçekleşen kâr/zararı (`realized_pnl`) **yoktur**; sözleşme şeması
(`contracts/read-endpoints.schema.json`, `Trade`) ek alana izin vermiyor. Kârı hemen göstermek
isteyen ekran `GET .../trades` listesini veya `GET .../valuation` yanıtını yeniden çekmelidir.

#### 3.3.1 Tekrar gönderim (idempotency): mobil için önemli

| Durum | Sonuç |
|---|---|
| Yeni anahtar | İşlem yapılır, `201` |
| Aynı anahtar + aynı hisse, yön ve adet | İşlem **tekrar yapılmaz**; ilk işlem `200` ile aynen döner |
| Aynı anahtar + farklı içerik | `409 IDEMPOTENCY_CONFLICT` |

Ağ hatası veya zaman aşımında istemci sunucunun işlemi yapıp yapmadığını bilemez. Bu yüzden
**tekrar denerken aynı anahtar kullanılmalıdır**. Anahtar kullanıcı "Al"a bastığında bir kez üretilir,
işlem `201`/`200` ile sonuçlanana veya kullanıcı formu değiştirene kadar aynı kalır.
Her denemede yeni anahtar üretmek, zaman aşımından sonra **çift işleme** yol açabilir.

#### 3.3.2 Hesap kuralları

- Alış tutarı = `fiyat × adet` (2 haneye yuvarlanır). Nakit yetmezse `INSUFFICIENT_FUNDS`.
- Yeni ortalama maliyet = `(eski maliyet × eski adet + fiyat × yeni adet) / toplam adet` (6 hane).
- Satışta gerçekleşen K/Z = `adet × (fiyat − ortalama maliyet)`; satış ortalama maliyeti değiştirmez.
- Pozisyonun tamamı satılınca pozisyon satırı silinir.

#### 3.3.3 Fiyat kuralı (`STALE_QUOTE`)

İşlem yalnızca şu koşulların hepsi sağlanınca yapılır:

1. Hissenin kayıtlı en az bir fiyatı var.
2. Fiyatı gönderen sağlayıcı `TRADE_ALLOWED_QUOTE_PROVIDERS` ortam değişkeninde listelenmiş.
3. Fiyat **en fazla 60 saniyelik** ve gecikmeli (`is_delayed`) değil.

Günlük kapanış fiyatları 3. koşula takılır. Yerel test ve demoda `TRADE_ALLOWED_QUOTE_PROVIDERS=TEST`
ile `TEST` sağlayıcılı taze bir fiyat gönderilir (bkz. `tests/test_portfoy_api_e2e.py`).
Bu kurallar Şükrü'nün onayına tabidir.

### 3.4 İşlem geçmişi: `GET /api/v1/wallets/{wallet_id}/trades`

En yeniden eskiye, sayfalı. Her satırda o işlemin gerçekleşen K/Z'si (`realized_pnl`) vardır
(alışta her zaman `"0.00"`).

| Parametre | Kural | Varsayılan |
|---|---|---|
| `limit` | 1–100 | 20 |
| `offset` | 0 veya büyük | 0 |

```json
{
  "schema_version": "1.0",
  "wallet_id": "wallet:61",
  "total": 2,
  "limit": 2,
  "offset": 0,
  "has_more": false,
  "items": [
    {"schema_version": "1.0", "trade_id": "trade:186", "wallet_id": "wallet:61", "symbol": "THYAO",
     "side": "sell", "quantity": 4, "idempotency_key": "e383aaba-73d6-469b-92b2-902cc35ef5cf",
     "execution_price": "330.550000", "gross_amount": "1322.20", "currency": "TRY",
     "quote_as_of": "2026-12-02T06:26:39.992842Z", "executed_at": "2026-12-02T06:26:40.001400Z",
     "realized_pnl": "71.20"},
    {"schema_version": "1.0", "trade_id": "trade:185", "...": "...", "realized_pnl": "0.00"}
  ]
}
```

Sonraki sayfa için `offset = offset + limit`; `has_more` `false` olunca durulur.

### 3.5 Portföy değeri: `GET /api/v1/wallets/{wallet_id}/valuation`

Her pozisyon, o hissenin **kayıtlı en son fiyatıyla** değerlenir.

```json
{
  "schema_version": "1.0",
  "wallet_id": "wallet:61",
  "currency": "TRY",
  "cash_balance": "98194.70",
  "realized_pnl": "71.20",
  "positions_cost": "1876.50",
  "priced_positions_value": "1998.00",
  "positions_value": "1998.00",
  "portfolio_value": "100192.70",
  "unrealized_pnl": "121.50",
  "unrealized_pnl_percent": "6.47",
  "valuation_complete": true,
  "valuation_is_current": false,
  "valuation_basis": "latest_stored_quote",
  "calculated_at": "2026-12-02T06:26:40.020723Z",
  "positions": [
    {"symbol": "THYAO", "quantity": 6, "average_cost": "312.750000", "cost_basis": "1876.50",
     "last_price": "333.000000", "market_value": "1998.00", "unrealized_pnl": "121.50",
     "unrealized_pnl_percent": "6.47", "quote_as_of": "2026-12-02T06:26:40.012802Z",
     "provider": "TEST", "is_delayed": false, "price_is_stale": false, "price_is_test": true,
     "price_status": "test"}
  ],
  "warnings": ["THYAO: son fiyat eski/gecikmeli veya test verisi"]
}
```

| Alan | Anlamı |
|---|---|
| `positions_cost` | Pozisyonların toplam maliyeti (adet × ortalama maliyet) |
| `priced_positions_value` | Fiyatı bulunan pozisyonların piyasa değeri |
| `positions_value`, `portfolio_value`, `unrealized_pnl`, `unrealized_pnl_percent` | Tek bir pozisyonun bile fiyatı yoksa **`null`**; toplam tahmin edilmez |
| `valuation_complete` | Bütün pozisyonların fiyatı var mı |
| `valuation_is_current` | Bütün fiyatlar güncel (≤ 60 sn), gecikmesiz ve test dışı mı |
| `warnings` | Kullanıcıya gösterilebilecek uyarılar |

`price_status` değerleri: `current` (güncel), `stale` (eski/gecikmeli), `test` (test verisi),
`missing` (fiyat yok), `currency_mismatch`, `invalid`.

Kontrol bağıntısı: `portfolio_value = 100.000,00 + realized_pnl + unrealized_pnl`.

**Not:** Hiç pozisyonu olmayan (yalnızca nakit) cüzdanda `valuation_is_current` her zaman `false`
döner. Mobil bu durumda "fiyat güncel değil" uyarısı göstermemelidir; pozisyon listesi boşsa uyarıya gerek yoktur.

## 4. Veritabanı tutarlılığı

### 4.1 Tek transaction ve kilit

Bir al/sat isteğindeki bütün adımlar tek bir transaction içindedir: cüzdan satırının kilitlenmesi
(`SELECT ... FOR UPDATE`), tekrar anahtarının kontrolü, pozisyonun ve bakiyenin güncellenmesi,
işlem satırının yazılması. Herhangi bir adım başarısız olursa hiçbiri kaydedilmez.
Aynı cüzdana aynı anda gelen istekler sıraya girer; iki alış birlikte bakiyeyi aşamaz.

### 4.2 Geçici veritabanı hatalarında tekrar deneme

MySQL kilitlenme (1213), kilit zaman aşımı (1205) veya aynı anahtarla eşzamanlı kayıt (1062)
bildirirse transaction geri alınır ve sunucu işlemi **en fazla 3 kez** dener. Tekrar anahtarı
sayesinde bu güvenlidir. Üç denemede de olmazsa `503 DATABASE_UNAVAILABLE` döner.

### 4.3 Şema kuralları

Kod hatası olsa bile veritabanı şu durumlara izin vermez:

| Kural | Kısıt |
|---|---|
| Nakit eksiye düşemez | `chk_wallet_balance` |
| Pozisyon adedi ve ortalama maliyeti 0'dan büyük | `chk_position_quantity`, `chk_position_cost` |
| Cüzdan başına hisse başına tek pozisyon | `uq_wallet_stock` |
| İşlem adedi, fiyatı ve tutarı 0'dan büyük | `chk_trade_quantity`, `chk_trade_price`, `chk_trade_total` |
| Alışta gerçekleşen K/Z yalnızca 0 | `chk_trade_buy_pnl` |
| Her işlemin tekrar anahtarı var ve cüzdan içinde benzersiz | `idempotency_key NOT NULL`, `uq_wallet_idempotency` |

Yeni kurulumlar bunları `database/finance_expert_schema.sql`'den alır. **Mevcut veritabanları**
için bir kez çalıştırılır:

```sh
docker exec -i finance-expert-week3-mysql-1 sh -c \
  'mysql -u"$MYSQL_USER" -p"$MYSQL_PASSWORD" "$MYSQL_DATABASE"' \
  < database/migrations/2026_12_cuzdan_tutarlilik.sql
```

### 4.4 Tutarlılık denetimi

`tools/check_wallet_consistency.py`, her cüzdanın işlemlerini baştan yeniden oynatır ve nakit,
gerçekleşen K/Z ve pozisyonların kayıtlı değerlerle birebir aynı olduğunu kontrol eder.
Salt okunurdur, hiçbir şey yazmaz.

```sh
DB_HOST=127.0.0.1 DB_PORT=3308 DB_USER=... DB_PASSWORD=... \
  python tools/check_wallet_consistency.py            # tüm cüzdanlar
python tools/check_wallet_consistency.py --wallet 12  # tek cüzdan
```

Çıkış kodu: `0` tutarlı, `1` tutarsızlık var (ayrıntılar ekrana yazılır), `2` bağlantı hatası.

## 5. Testler

| Dosya | Ne test eder | Nerede çalışır |
|---|---|---|
| `backend/tests/test_error_responses.py` | Hata biçimi ve kodları, tekrar deneme | CI (veritabanı gerekmez) |
| `backend/tests/test_wallet_consistency.py` | Denetim aracının hesapları ve yakaladığı bozulmalar | CI |
| `tests/test_portfoy_api_e2e.py` | Gerçek MySQL ile uçtan uca akış, hata kodları, şema kısıtları, eşzamanlı işlemler | Yerel (bkz. `docs/test-portfoy-api.md`) |
