#!/usr/bin/env bash
set -euo pipefail

ARCHIVE_DIR="/var/lib/postgresql/wal_archive_t4"
BACKUP_DIR="/var/lib/postgresql/backup_t4"
PROOF_FILE="$(cd "$(dirname "$0")" && pwd)/pitr-proof.txt"

# 1. Wlaczenie archiwizacji WAL na glownym klastrze (port 5432)
sudo install -d -o postgres -g postgres -m 700 "$ARCHIVE_DIR" "$BACKUP_DIR"
sudo -u postgres psql -p 5432 <<EOF
ALTER SYSTEM SET wal_level = 'replica';
ALTER SYSTEM SET wal_keep_size = '1GB';
ALTER SYSTEM SET max_slot_wal_keep_size = '4GB';
ALTER SYSTEM SET wal_log_hints = on;
ALTER SYSTEM SET archive_mode = on;
ALTER SYSTEM SET archive_timeout = '300s';
ALTER SYSTEM SET archive_command = 'test ! -f ${ARCHIVE_DIR}/%f && cp %p ${ARCHIVE_DIR}/%f';
EOF
sudo systemctl restart postgresql@18-main

# 2. Baza i dane startowe
sudo -u postgres psql -p 5432 -c "DROP DATABASE IF EXISTS finance;"
sudo -u postgres psql -p 5432 -c "CREATE DATABASE finance;"
sudo -u postgres psql -p 5432 -d finance <<'EOF'
CREATE TABLE payments (id serial PRIMARY KEY, customer text NOT NULL, amount numeric(10,2) NOT NULL);
INSERT INTO payments (customer, amount) VALUES ('Jan', 100.00), ('Anna', 200.00);
EOF

# 3. Pelna kopia bazowa
sudo rm -rf "${BACKUP_DIR}/base"
sudo -u postgres pg_basebackup -p 5432 -D "${BACKUP_DIR}/base" --wal-method=stream --checkpoint=fast

# 4. Nowe dane po kopii pelnej i zapis czasu przed DELETE
sudo -u postgres psql -p 5432 -d finance -c "INSERT INTO payments (customer, amount) VALUES ('VIP', 9999.00);"
sleep 1
TARGET_TIME=$(sudo -u postgres psql -p 5432 -d finance -tAc "SELECT now();")
sleep 1

# 5. Celowy DELETE i wymuszenie zapisu WAL do archiwum
sudo -u postgres psql -p 5432 -d finance -c "DELETE FROM payments WHERE customer = 'VIP';"
sudo -u postgres psql -p 5432 -c "SELECT pg_switch_wal();" >/dev/null
sleep 2

# 6. Odtworzenie PITR na osobnym klastrze (port 5435)
sudo pg_dropcluster --stop 18 pitr 2>/dev/null || true
sudo pg_createcluster 18 pitr --port 5435
PITR_DIR="/var/lib/postgresql/18/pitr"

# Przeniesienie pustego katalogu zamiast rm -rf
sudo -u postgres mv "$PITR_DIR" "${PITR_DIR}.empty"
sudo -u postgres cp -a "${BACKUP_DIR}/base" "$PITR_DIR"
sudo -u postgres chmod 700 "$PITR_DIR"

sudo -u postgres tee -a "${PITR_DIR}/postgresql.auto.conf" >/dev/null <<EOF
archive_mode = off
restore_command = 'cp ${ARCHIVE_DIR}/%f %p'
recovery_target_time = '${TARGET_TIME}'
recovery_target_action = 'promote'
EOF

sudo -u postgres touch "${PITR_DIR}/recovery.signal"
sudo pg_ctlcluster 18 pitr start
sleep 3

# 7. Zapis dowodu odtworzenia
{
  echo "Target timestamp: ${TARGET_TIME}"
  echo "Source: SELECT now() before DELETE (in prod: logs / pg_waldump)"
  echo "--- Primary (5432) after DELETE ---"
  sudo -u postgres psql -p 5432 -d finance -c "SELECT * FROM payments ORDER BY id;"
  echo "--- Restored (5435) after PITR ---"
  sudo -u postgres psql -p 5435 -d finance -c "SELECT * FROM payments ORDER BY id;"
} > "$PROOF_FILE"

cat "$PROOF_FILE"

# Sprzatanie tymczasowego klastra
sudo pg_dropcluster --stop 18 pitr
sudo rm -rf "${PITR_DIR}.empty"
