#!/usr/bin/env bash
set -euo pipefail

# Tworzy partycje na biezacy i nastepny miesiac oraz usuwa starsza niz 6 miesiecy
export PGPASSFILE="/var/lib/postgresql/.pgpass_shop"

for offset in 0 1; do
    YM=$(date -d "$(date +%Y-%m-01) +${offset} month" +%Y_%m)
    START_D=$(date -d "$(date +%Y-%m-01) +${offset} month" +%Y-%m-01)
    END_D=$(date -d "$(date +%Y-%m-01) +$((offset + 1)) month" +%Y-%m-01)
    PART="events_${YM}"

    EXISTS=$(psql -h 127.0.0.1 -p 5000 -U postgres -d shop -tAc \
        "SELECT 1 FROM pg_class WHERE relname = '${PART}';")
    if [[ "$EXISTS" != "1" ]]; then
        psql -h 127.0.0.1 -p 5000 -U postgres -d shop -c \
            "CREATE TABLE ${PART} PARTITION OF events FOR VALUES FROM ('${START_D}') TO ('${END_D}');"
    fi
done

OLD_YM=$(date -d "$(date +%Y-%m-01) -6 months" +%Y_%m)
psql -h 127.0.0.1 -p 5000 -U postgres -d shop -c "DROP TABLE IF EXISTS events_${OLD_YM};"
