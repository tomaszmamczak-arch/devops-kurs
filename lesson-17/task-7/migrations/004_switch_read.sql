-- Bezpieczne NOT NULL bez dlugiej blokady
SET lock_timeout = '3s';
ALTER TABLE orders ADD CONSTRAINT chk_amount_new CHECK (amount_new IS NOT NULL) NOT VALID;
ALTER TABLE orders VALIDATE CONSTRAINT chk_amount_new;
ALTER TABLE orders ALTER COLUMN amount_new SET NOT NULL;
ALTER TABLE orders DROP CONSTRAINT chk_amount_new;
