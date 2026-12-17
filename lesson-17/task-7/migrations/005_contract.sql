-- Contract: usuniecie starej kolumny i zamiana nazw
SET lock_timeout = '3s';
DROP TRIGGER IF EXISTS trg_sync_amount ON orders;
DROP FUNCTION IF EXISTS sync_amount_new();
ALTER TABLE orders DROP COLUMN amount;
ALTER TABLE orders RENAME COLUMN amount_new TO amount;
