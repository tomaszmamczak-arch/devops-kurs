-- Expand: nowa kolumna i wyzwalacz do podwojnego zapisu
SET lock_timeout = '3s';
ALTER TABLE orders ADD COLUMN IF NOT EXISTS amount_new numeric(12,4);

CREATE OR REPLACE FUNCTION sync_amount_new() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.amount_new := NEW.amount;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_amount ON orders;
CREATE TRIGGER trg_sync_amount BEFORE INSERT OR UPDATE ON orders
FOR EACH ROW EXECUTE FUNCTION sync_amount_new();
