# Task 4: Backup Strategy (RPO = 5 min)

- **Goal**: `RPO <= 5 min` (nightly `pg_dump` can lose up to 24h, so we use physical backup + WAL archiving).
- **Full backup**: Daily at 02:00 with `pg_basebackup`.
- **WAL archiving**: Enabled (`archive_mode = on`, `archive_timeout = '300s'`).
- **Retention**: 14 days for full backups and WAL files (protects against human mistakes like `DELETE` without `WHERE`).
- **Backup location**: Local disk + off-site server over SSH (`chmod 600`).
- **Consistency check**: Check `pg_basebackup` exit code `0` and verify new WAL files in the archive folder.
- **Restore test**: Restore a random backup once a quarter on a separate cluster, measure time vs RTO, and test PITR separately.
