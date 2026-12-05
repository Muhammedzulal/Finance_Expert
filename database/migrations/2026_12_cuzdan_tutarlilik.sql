-- Finance Expert - cuzdan tutarlilik kisitlari
--
-- database/finance_expert_schema.sql bu kurallarla guncellendi; yeni kurulan
-- veritabanlari bunlari zaten icerir. Bu dosya MEVCUT veritabanlari icindir.
--
-- Eklenen kurallar:
--   1. Pozisyon adedi ve ortalama maliyeti 0'dan buyuk olmali
--      (biten pozisyon silinir, 0 adetli satir kalmaz).
--   2. Islem satirinda idempotency_key bos olamaz; bos anahtarlar
--      UNIQUE kontrolunden kacarak tekrar korumasini delebiliyordu.
--   3. Alis isleminde gerceklesen kar/zarar yalnizca 0 olabilir.
--
-- YALNIZCA BIR KEZ calistirin. Ornek (Docker Compose):
--   docker exec -i finance-expert-week3-mysql-1 sh -c \
--     'mysql -u"$MYSQL_USER" -p"$MYSQL_PASSWORD" "$MYSQL_DATABASE"' \
--     < database/migrations/2026_12_cuzdan_tutarlilik.sql
--
-- Calistirmadan once ve sonra denetim araci:
--   python tools/check_wallet_consistency.py

-- 1) Kurallara uymayan eski satirlari duzelt (kural eklenmeden once).
--    Adedi 0 olan pozisyon zaten bos bir satirdir; silmek bakiyeyi degistirmez.
DELETE FROM positions WHERE quantity = 0;
--    Anahtarsiz eski islemlere benzersiz bir anahtar ver.
UPDATE trades SET idempotency_key = UUID() WHERE idempotency_key IS NULL;

-- 2) Pozisyon kurallarini sikilastir.
ALTER TABLE positions
  DROP CHECK chk_position_quantity,
  DROP CHECK chk_position_cost;
ALTER TABLE positions
  ADD CONSTRAINT chk_position_quantity CHECK (quantity > 0),
  ADD CONSTRAINT chk_position_cost CHECK (average_cost > 0);

-- 3) Islem kurallari.
ALTER TABLE trades MODIFY idempotency_key CHAR(36) NOT NULL;
ALTER TABLE trades
  ADD CONSTRAINT chk_trade_buy_pnl CHECK (side = 'SELL' OR realized_pnl = 0);
