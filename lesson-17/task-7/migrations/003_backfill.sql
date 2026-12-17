-- Backfill: przepisanie partii 1000 wierszy
UPDATE orders SET amount_new = amount
WHERE id IN (SELECT id FROM orders WHERE amount_new IS NULL LIMIT 1000);
