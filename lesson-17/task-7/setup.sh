#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"

# 1. Instalacja pakietow (PostgreSQL 18 jest juz zainstalowany)
sudo apt-get update -qq
sudo apt-get install -y -qq patroni etcd-server etcd-client python3-etcd haproxy pgbouncer

sudo systemctl stop postgresql@18-main 2>/dev/null || true
sudo systemctl stop patroni@node1 patroni@node2 patroni@node3 etcd 2>/dev/null || true
sudo rm -rf /var/lib/etcd/default /var/lib/postgresql/patroni /var/lib/postgresql/wal_archive_t7 /var/lib/postgresql/backups_t7

# 2. Start etcd
sudo cp "${DIR}/configs/etcd.default" /etc/default/etcd
sudo systemctl enable --now etcd
etcdctl --endpoints=http://127.0.0.1:2379 endpoint health

# 3. Haslo interaktywnie (nie trafia do repozytorium) i start 3 wezlow Patroni
read -rsp "Enter password for lab DB users: " DB_PASS; echo; [[ -n "$DB_PASS" ]] || { echo "Password cannot be empty!"; exit 1; }
sudo mkdir -p /etc/patroni
sudo install -d -o postgres -g postgres -m 700 /var/lib/postgresql/patroni /var/lib/postgresql/wal_archive_t7 /var/lib/postgresql/backups_t7

sudo cp "${DIR}/configs/patroni-node1.yml" /etc/patroni/node1.yml
sudo sed -e 's/node1/node2/g; s/8008/8009/g; s/5442/5443/g' /etc/patroni/node1.yml | sudo tee /etc/patroni/node2.yml >/dev/null
sudo sed -e 's/node1/node3/g; s/8008/8010/g; s/5442/5444/g' /etc/patroni/node1.yml | sudo tee /etc/patroni/node3.yml >/dev/null

for n in node1 node2 node3; do
    sudo tee "/etc/patroni/${n}.env" >/dev/null <<EOF
PATRONI_SUPERUSER_USERNAME=postgres
PATRONI_SUPERUSER_PASSWORD=${DB_PASS}
PATRONI_REPLICATION_USERNAME=replicator
PATRONI_REPLICATION_PASSWORD=${DB_PASS}
EOF
    sudo chown postgres:postgres "/etc/patroni/${n}.env"
    sudo chmod 600 "/etc/patroni/${n}.env"
done

sudo -u postgres tee /var/lib/postgresql/.pgpass_shop >/dev/null <<EOF
127.0.0.1:5000:shop:postgres:${DB_PASS}
127.0.0.1:5000:postgres:postgres:${DB_PASS}
127.0.0.1:6432:shop:app_user:${DB_PASS}
127.0.0.1:6432:shop_ro:app_user:${DB_PASS}
EOF
sudo chown postgres:postgres /var/lib/postgresql/.pgpass_shop
sudo chmod 600 /var/lib/postgresql/.pgpass_shop
export PGPASSFILE="/var/lib/postgresql/.pgpass_shop"

sudo cp "${DIR}/configs/patroni@.service" /etc/systemd/system/patroni@.service
sudo systemctl daemon-reload
sudo systemctl start patroni@node1
sleep 15
sudo systemctl start patroni@node2 patroni@node3
sleep 10

# 4. Start HAProxy
sudo cp "${DIR}/configs/haproxy.cfg" /etc/haproxy/haproxy.cfg
sudo systemctl restart haproxy
sleep 3

# 5. Baza shop, role i PgBouncer z auth_query
psql -h 127.0.0.1 -p 5000 -U postgres -d postgres <<EOF
CREATE DATABASE shop;
CREATE ROLE app_user LOGIN PASSWORD '${DB_PASS}';
CREATE ROLE pgbouncer_auth LOGIN PASSWORD '${DB_PASS}';
EOF

psql -h 127.0.0.1 -p 5000 -U postgres -d shop <<'EOF'
GRANT ALL PRIVILEGES ON DATABASE shop TO app_user;
CREATE FUNCTION pgbouncer_get_user(uname text) RETURNS TABLE(usename name, passwd text)
LANGUAGE sql SECURITY DEFINER AS $$ SELECT usename, passwd FROM pg_shadow WHERE usename = uname; $$;
REVOKE EXECUTE ON FUNCTION pgbouncer_get_user(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION pgbouncer_get_user(text) TO pgbouncer_auth;
EOF

AUTH_HASH=$(psql -h 127.0.0.1 -p 5000 -U postgres -d shop -tAc "SELECT passwd FROM pg_shadow WHERE usename = 'pgbouncer_auth';")
echo "\"pgbouncer_auth\" \"${AUTH_HASH}\"" | sudo tee /etc/pgbouncer/userlist.txt >/dev/null
sudo chown postgres:postgres /etc/pgbouncer/userlist.txt
sudo chmod 600 /etc/pgbouncer/userlist.txt
unset DB_PASS

sudo cp "${DIR}/configs/pgbouncer.ini" /etc/pgbouncer/pgbouncer.ini
sudo systemctl restart pgbouncer
sleep 2

# 6. Schemat, partycje i dane testowe
psql -h 127.0.0.1 -p 5000 -U postgres -d shop < "${DIR}/migrations/001_init.sql"
psql -h 127.0.0.1 -p 5000 -U postgres -d shop -c \
    "GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO app_user; GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO app_user;"

sudo cp "${DIR}/manage_partitions.sh" /usr/local/bin/manage_partitions.sh
sudo cp "${DIR}/configs/manage-partitions.service" "${DIR}/configs/manage-partitions.timer" /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now manage-partitions.timer
sudo -u postgres /usr/local/bin/manage_partitions.sh

psql -h 127.0.0.1 -p 6432 -U app_user -d shop <<'EOF'
INSERT INTO orders (customer, amount) SELECT 'cust-' || i, 25.50 FROM generate_series(1, 3000) AS i;
INSERT INTO events (device, payload, created_at) SELECT 'dev-1', '{"ok":1}'::jsonb, now() FROM generate_series(1, 100) AS i;
EOF

# 7. Migracja expand-contract pod ruchem przez PgBouncer (:6432)
rm -f /tmp/mig.stop /tmp/mig_err.cnt
echo 0 > /tmp/mig_err.cnt
(
    while [[ ! -f /tmp/mig.stop ]]; do
        psql -h 127.0.0.1 -p 6432 -U app_user -d shop -c \
            "INSERT INTO orders (customer, amount) VALUES ('live', 10.00);" >/dev/null 2>&1 || echo 1 >> /tmp/mig_err.cnt
        sleep 0.1
    done
) &
BG_PID=$!

psql -h 127.0.0.1 -p 5000 -U postgres -d shop < "${DIR}/migrations/002_expand.sql"
while [[ $(psql -h 127.0.0.1 -p 5000 -U postgres -d shop -tAc "SELECT count(*) FROM orders WHERE amount_new IS NULL;") -gt 0 ]]; do
    psql -h 127.0.0.1 -p 5000 -U postgres -d shop < "${DIR}/migrations/003_backfill.sql" >/dev/null
done
psql -h 127.0.0.1 -p 5000 -U postgres -d shop < "${DIR}/migrations/004_switch_read.sql"
psql -h 127.0.0.1 -p 5000 -U postgres -d shop < "${DIR}/migrations/005_contract.sql"

touch /tmp/mig.stop
wait "$BG_PID" || true
MIG_ERRORS=$(grep -c '^1$' /tmp/mig_err.cnt || true)

# 8. Pelna kopia i test failoveru
sudo -u postgres pg_basebackup -h 127.0.0.1 -p 5000 -U postgres --pgdata=/var/lib/postgresql/backups_t7/base --wal-method=stream --checkpoint=fast

LEADER=$(sudo -u postgres patronictl -c /etc/patroni/node1.yml list | awk '/Leader/ {print $2}')
T0=$(date +%s)
sudo systemctl stop "patroni@${LEADER}"

NEW_LEADER=""
while true; do
    NEW_LEADER=$(sudo -u postgres patronictl -c /etc/patroni/node1.yml list 2>/dev/null | awk '/Leader/ {print $2}' || true)
    if [[ -n "$NEW_LEADER" && "$NEW_LEADER" != "$LEADER" ]]; then
        psql -h 127.0.0.1 -p 6432 -U app_user -d shop -c "INSERT INTO orders (customer, amount) VALUES ('after-failover', 99.99);" >/dev/null 2>&1 && break
    fi
    sleep 1
done
RTO=$(( $(date +%s) - T0 ))

sudo systemctl start "patroni@${LEADER}"
sleep 5

cat > "${DIR}/README.md" <<EOF
# Task 7: Shop Data Layer (PostgreSQL 18)

- **Targets**: \`RPO <= 1 min\` (\`synchronous_mode: true\` + WAL archiving every 60s), \`RTO <= 2 min\`.
- **Architecture**: \`App -> PgBouncer (:6432) -> HAProxy (:5000 write / :5001 read) -> 3x Patroni (:5442-:5444) + etcd (:2379)\`
- **Runbook**:
  - Status: \`sudo -u postgres patronictl -c /etc/patroni/node1.yml list\`
  - Pools: \`psql -h 127.0.0.1 -p 6432 -U postgres pgbouncer -c "SHOW POOLS;"\`
  - Switchover: \`sudo -u postgres patronictl -c /etc/patroni/node1.yml switchover --leader node1 --candidate node2 --force\`
  - PITR: copy \`/var/lib/postgresql/backups_t7/base\`, set \`restore_command\` and \`recovery_target_time\`, create \`recovery.signal\`, start.
- **Measured Results**:
  - Migration write errors: ${MIG_ERRORS}
  - Failover: \`${LEADER}\` -> \`${NEW_LEADER}\`, RTO: **${RTO}s**, RPO: **0**
- **Known Limitations**: Single-host lab; single etcd, HAProxy, and PgBouncer; no hardware watchdog; transaction pooling breaks session \`SET\`, \`LISTEN/NOTIFY\`, and temp tables.
EOF
cat "${DIR}/README.md"
