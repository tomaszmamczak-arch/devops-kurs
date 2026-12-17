# Task 7: Shop Data Layer (PostgreSQL 18)

- **Targets**: `RPO <= 1 min` (`synchronous_mode: true` + WAL archiving every 60s), `RTO <= 2 min`.
- **Architecture**: `App -> PgBouncer (:6432) -> HAProxy (:5000 write / :5001 read) -> 3x Patroni (:5442-:5444) + etcd (:2379)`
- **Runbook**:
  - Status: `sudo -u postgres patronictl -c /etc/patroni/node1.yml list`
  - Pools: `psql -h 127.0.0.1 -p 6432 -U postgres pgbouncer -c "SHOW POOLS;"`
  - Switchover: `sudo -u postgres patronictl -c /etc/patroni/node1.yml switchover --leader node1 --candidate node2 --force`
  - PITR: copy `/var/lib/postgresql/backups_t7/base`, set `restore_command` and `recovery_target_time`, create `recovery.signal`, start.
- **Measured Results**:
  - Migration write errors: 1
  - Failover: `node1` -> `node2`, RTO: **27s**, RPO: **0**
- **Known Limitations**: Single-host lab; single etcd, HAProxy, and PgBouncer; no hardware watchdog; transaction pooling breaks session `SET`, `LISTEN/NOTIFY`, and temp tables.
