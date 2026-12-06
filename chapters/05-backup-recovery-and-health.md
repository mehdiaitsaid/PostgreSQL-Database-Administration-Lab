# Chapter 5 — Backups, automated scheduling, recovery and database health

[Course home](../README.md) · [Previous](03-database-security.md) · [Next](05-clusters-and-replication.md)

## Situation

An employee accidentally deletes orders, a disk can fail and a database may become slow. AtlasShop requires daily logical backups, tested restores, and a way to recover to a known point before an accident. The DBA must monitor both technical and business integrity.

**RPO** (recovery point objective) is the maximum acceptable data loss measured in time. **RTO** (recovery time objective) is the target time to restore service. A nightly backup may lose almost 24 hours of data even when it succeeds; a 15-minute RPO requires a more frequent or continuous strategy. RTO is measured through restoration drills, not assumed from backup duration.

### Key Terms and Concepts

| Term | Full Name / Meaning | Role in PostgreSQL Operations |
|---|---|---|
| **RPO** | Recovery Point Objective | Maximum time window of data loss you can tolerate (e.g., 24 hours for nightly dumps vs. minutes with WAL archiving) |
| **RTO** | Recovery Time Objective | Maximum target time to restore database availability after an outage or incident |
| **Logical Backup** | SQL or custom-format export of database schemas/data (`pg_dump`, `pg_dumpall`) | Portable across PostgreSQL versions and selective restores, but slower for large databases and cannot do PITR |
| **Physical Backup** | File-level copy of data files + WAL (`pg_basebackup`) | Fast full-cluster copy and foundation for replication and PITR, tied to the same major PostgreSQL version |
| **WAL** | Write-Ahead Log | Append-only log of all data/schema changes written before data pages are flushed to disk; enables crash recovery, replication, and PITR |
| **PITR** | Point-in-Time Recovery | Restoring a base backup and replaying archived WAL up to a specific timestamp, transaction, or named restore point |
| **Dead Tuples** | Obsolete row versions left behind after `UPDATE` or `DELETE` | Reclaimed by `VACUUM` so table files do not bloat endlessly and space can be reused |
| **Optimizer Statistics** | Distribution metadata collected by `ANALYZE` | Helps PostgreSQL's planner choose accurate indexes and join plans |

## 1. Backup types

| Method | Includes | Restore method | Limitation |
|---|---|---|---|
| `pg_dump` | One database, logical objects and data | `psql` or `pg_restore` | No cluster roles or PITR |
| `pg_dumpall` | Cluster logical databases/roles, or globals only | `psql` | Not one consistent snapshot across all databases |
| `pg_basebackup` | Physical cluster data and required WAL | Start recovered instance | Same major version, external config may be separate |
| Base backup + WAL archive | Physical data plus subsequent changes | Point-in-time recovery | Requires intact WAL chain and monitored archive |

Replication can copy accidental deletes and corrupting application actions. Keep independent, encrypted, access-restricted, off-host backup copies; practice the 3-2-1 principle (three copies, two media types, one off-site). Ubuntu configuration files outside the data directory need separate backup.

## 2. Manual logical backup

On db-primary, Linux shell. Keep backup files inaccessible to ordinary OS users.

```bash
# Create a private backup directory owned only by postgres (mode 0700)
sudo install -d -m 0700 -o postgres -g postgres /var/backups/postgresql/manual

# Dump the atlasshop database in plain-text SQL format (-Fp)
sudo -u postgres pg_dump -p 5432 -d atlasshop -Fp -f /var/backups/postgresql/manual/atlasshop.sql

# Dump the atlasshop database in PostgreSQL custom compressed format (-Fc) for selective/parallel restore
sudo -u postgres pg_dump -p 5432 -d atlasshop -Fc -f /var/backups/postgresql/manual/atlasshop.dump

# Export cluster-wide globals (roles, tablespaces) without embedding password hashes
sudo -u postgres pg_dumpall -p 5432 --globals-only --no-role-passwords -f /var/backups/postgresql/manual/globals.sql

# Inspect the table of contents inside the custom archive without restoring it
sudo -u postgres pg_restore --list /var/backups/postgresql/manual/atlasshop.dump

# Verify generated backup file sizes and permissions
sudo ls -lh /var/backups/postgresql/manual
```

Plain SQL can be inspected and loaded with psql; custom format supports selective and parallel restore. `pg_dump` uses a consistent database snapshot while the database stays online, but it can contend with DDL locks and consume resources. `--globals-only` saves shared roles and tablespaces; passwords intentionally excluded and must be reset using a secure process for disaster recovery. Never print or commit backup data. For portability, account for tablespace paths and extension versions.

## 3. Restore into a new test database

Do not restore over the live database. Same cluster means roles already exist. Make sure `atlasshop_restore` does not exist first.

```bash
# Create an empty target database from template0 owned by shop_owner
sudo -u postgres createdb -p 5432 -T template0 -O shop_owner atlasshop_restore

# Restore the custom dump into atlasshop_restore, stopping on error inside a single transaction
sudo -u postgres pg_restore -p 5432 -d atlasshop_restore --exit-on-error --single-transaction /var/backups/postgresql/manual/atlasshop.dump

# Check restored row count in products on the test database
sudo -u postgres psql -X -d atlasshop_restore -c 'SELECT count(*) FROM products;'

# Check restored row count in orders on the test database
sudo -u postgres psql -X -d atlasshop_restore -c 'SELECT count(*) FROM orders;'

# Compare row count in orders on the live atlasshop database
sudo -u postgres psql -X -d atlasshop -c 'SELECT count(*) FROM orders;'
```

If writes occurred after the dump, counts can differ; quiesce lab writes to compare the same point in time. Test `order_total` and inspect grants and policies. Record elapsed restore time (`time` prefix) and compare business totals. On a new server, carefully review and restore global roles first (bootstrap `postgres` may already exist; resolve conflicts), then create the database and restore its dump. Database-level grants are not necessarily restored when using a pre-created database without `--create`; secure the test database separately:

```bash
# Remove default PUBLIC connect/temp privileges on the newly created test database
sudo -u postgres psql -X -d postgres -c 'REVOKE ALL ON DATABASE atlasshop_restore FROM PUBLIC;'
```

For the plain SQL alternative create another empty DB with owner `shop_owner` and use `psql -X -v ON_ERROR_STOP=1 -d <test_database> -f <plain_dump>`. Never load both formats into the same populated target. On larger custom archives, `pg_restore -j 4` can parallelize restore (incompatible with `--single-transaction`). Check disk space first.

### Accident simulation (test database only)

```bash
# Open an interactive psql session strictly on the disposable test database
sudo -u postgres psql -X -d atlasshop_restore
```

```sql
-- Confirm we are connected to atlasshop_restore and not the live database
SELECT current_database(); -- MUST be atlasshop_restore

-- Start an explicit transaction block so changes can be rolled back
BEGIN;

-- Simulate an accidental bulk deletion of all order rows
DELETE FROM public.orders;

-- Verify orders are gone inside the uncommitted transaction
SELECT count(*) FROM public.orders;

-- Undo the accidental deletion before committing
ROLLBACK;

-- Confirm all order rows are back after ROLLBACK
SELECT count(*) FROM public.orders;
```

A committed accidental deletion cannot be undone with ROLLBACK later. For a genuine disaster restore to a new server/database and reconcile data before switching users. Clean up after validation: `sudo -u postgres dropdb atlasshop_restore` (destructive; test database only).

## 4. Automate with cron

Read [backup-atlasshop.sh](../scripts/backup-atlasshop.sh). It uses a lock (`flock`), a private temporary directory, error handling, checksums and atomic directory rename; only a complete backup becomes visible under a UTC timestamp. Retention removes matching local backups older than 14 full days according to `find -mtime +14` (roughly 15 days). It does not copy off-host; retention must be coordinated with external storage policies.

```bash
# Create private directory (0700) for automated backup snapshots owned by postgres
sudo install -d -m 0700 -o postgres -g postgres /var/backups/postgresql/atlasshop

# Install the backup script into /usr/local/sbin with restricted group-readable permissions
sudo install -m 0750 -o root -g postgres scripts/backup-atlasshop.sh /usr/local/sbin/backup-atlasshop

# Create log directory for automated backup output owned by postgres
sudo install -d -m 0750 -o postgres -g postgres /var/log/atlasshop

# Run a manual test execution of the backup script as the postgres user
sudo -u postgres /usr/local/sbin/backup-atlasshop

# Open postgres's personal crontab for editing
sudo -u postgres crontab -e
```

Add this line to postgres's user crontab (not `/etc/crontab`, which additionally requires a user field):

```cron
# Run backup-atlasshop daily at 02:15 and append both stdout and stderr to backup.log
15 2 * * * /usr/local/sbin/backup-atlasshop >> /var/log/atlasshop/backup.log 2>&1
```

Fields: minute, hour, day of month, month, day of week. This runs daily at 02:15 in the server's cron timezone; timestamps in backup names are UTC. `*/5 * * * *` is every five minutes (temporary test only; avoid overlapping backups). `2>&1` sends stderr to the same log as stdout.

```bash
# Ensure the cron daemon is enabled and running
sudo systemctl enable --now cron

# Display postgres's active scheduled cron jobs
sudo -u postgres crontab -l

# View the last 30 lines of the backup script log
sudo tail -n 30 /var/log/atlasshop/backup.log

# Inspect cron daemon logs for today
sudo journalctl -u cron --since today --no-pager

# List created timestamped backup directories/files
sudo ls -l /var/backups/postgresql/atlasshop
```

The log may not exist before the first scheduled run. Verify a particular backup, substituting its actual timestamp directory:

```bash
# Change into the target backup directory and verify SHA-256 checksums for all archived files
sudo -u postgres bash -c 'cd /var/backups/postgresql/atlasshop/REPLACE_TIMESTAMP && sha256sum -c SHA256SUMS'
```

Expected: both files OK. Checksums detect accidental changes, not malicious replacement of both files and checksum. Archive list checks are not restores. Configure external alerting for missed or failed backups, log rotation, a minimum free disk threshold, and an independent off-host copy. Never store credentials in crontab. Local peer auth avoids a password here; for a remote backup use a restricted credential, TLS verification and a 0600 passfile. For a weekly restore drill, repeat section 3 with the latest successful artifact and record outcome.

## 5. Physical backup and integrity verification

On db-primary, the standard Ubuntu local replication rule permits `postgres` using peer authentication. Check `pg_hba.conf` for `local replication postgres peer` or equivalent. Create an empty private target:

```bash
# Create an empty private directory (0700) to hold the physical base backup
sudo install -d -m 0700 -o postgres -g postgres /var/backups/postgresql/base16

# Take a physical base backup (-Fp) over port 5432, streaming WAL (-X stream) with progress (-P)
sudo -u postgres pg_basebackup -p 5432 -D /var/backups/postgresql/base16 -Fp -X stream -P

# Verify physical backup manifest, file integrity, and WAL files using pg_verifybackup
sudo -u postgres /usr/lib/postgresql/16/bin/pg_verifybackup /var/backups/postgresql/base16
```

Do not use a nonempty target or a live data directory. The base backup contains physical data for the cluster; verify with the matching version of `pg_verifybackup`. It does not prove startup or application recovery. Save external Ubuntu configs securely (`/etc/postgresql/16/main`); do not copy the live data directory using ordinary `cp` as a backup. Physical backups include sensitive data and password hashes.

## 6. Point-in-time recovery (advanced lab)

Take a snapshot first. This exercises recovering to a named restore point, while the original primary remains online. In production use dedicated archive storage, monitoring, tested restore procedures and a separate recovery server. For this local lab all storage is on one disk, so it does not protect against disk loss. Ensure enough disk for two cluster copies and WAL.

### How WAL and PITR Work Together

- **Write-Ahead Log (WAL)**: Before PostgreSQL modifies data files on disk, it writes a log record describing the change to `pg_wal`. If a crash occurs, PostgreSQL replays WAL to reach a consistent state.
- **WAL Archiving (`archive_mode` + `archive_command`)**: Completed WAL segments (`16 MB` each by default) are copied into a safe archive directory (`wal_archive`) so they are kept beyond normal local `pg_wal` recycling.
- **Point-in-Time Recovery (PITR)**: Starts from a physical base backup taken earlier, then replays archived WAL segments up to a chosen target—such as a named restore point (`before_lab_delete`), timestamp, or transaction ID—allowing you to stop right before an accidental `DELETE` or `DROP`.

### 6.1 Enable WAL archiving on db-primary

```bash
# Create a private directory owned by postgres to store archived WAL segments
sudo install -d -m 0700 -o postgres -g postgres /var/backups/postgresql/wal_archive

# Edit postgresql.conf safely using sudoedit
sudoedit /etc/postgresql/16/main/postgresql.conf
```

Add or change these settings (one active definition each):

```conf
# Enable WAL archiving so completed WAL segments are sent to archive_command
archive_mode = on

# Copy each completed WAL segment (%p) to wal_archive (%f) only if it does not already exist
archive_command = 'test ! -f /var/backups/postgresql/wal_archive/%f && cp %p /var/backups/postgresql/wal_archive/%f'
```

This simple lab command refuses to overwrite existing archive files. Production archiving needs durable, atomic, verified storage and safe handling of duplicate identical segments. If archive failures persist, WAL accumulates; never remove live WAL manually.

```bash
# Restart PostgreSQL 16 main cluster so archive_mode and archive_command take effect
sudo pg_ctlcluster 16 main restart

# Create an empty private directory for the PITR base backup
sudo install -d -m 0700 -o postgres -g postgres /var/backups/postgresql/pitr_base

# Take a physical base backup for PITR while streaming required WAL
sudo -u postgres pg_basebackup -p 5432 -D /var/backups/postgresql/pitr_base -Fp -X stream -P

# Verify the integrity of the PITR base backup before running recovery tests
sudo -u postgres /usr/lib/postgresql/16/bin/pg_verifybackup /var/backups/postgresql/pitr_base
```

After the base backup completes, create a disposable table and restore point in `atlasshop` as postgres:

```sql
-- Create a disposable table to test recovery before an accidental delete
CREATE TABLE public.recovery_marker_lab(id integer PRIMARY KEY, note text);

-- Insert a row that must exist at our recovery target
INSERT INTO public.recovery_marker_lab VALUES (1,'Must survive recovery');

-- Create a named WAL restore point right after inserting row 1
SELECT pg_create_restore_point('before_lab_delete');

-- Simulate an accidental delete on the disposable table AFTER the restore point
DELETE FROM public.recovery_marker_lab; -- deliberate, disposable table ONLY

-- Force a WAL segment switch so the current WAL segment is eligible for archiving immediately
SELECT pg_switch_wal();

-- Check archiver counters and last archived or failed WAL segment names
SELECT archived_count,failed_count,last_archived_wal,last_failed_wal FROM pg_stat_archiver;
```

Wait for archiving to succeed (inspect `pg_stat_archiver` and archive directory; do not assume completion just from pg_switch_wal). The target is after the marker insert but before deletion.

### 6.2 Restore into a separate Ubuntu cluster

On db-primary (port 5435 must be free):

```bash
# Create a separate PostgreSQL 16 cluster named 'pitr' on port 5435 with manual start mode
sudo pg_createcluster 16 pitr --port 5435 --start-conf=manual

# List clusters to confirm the new 'pitr' cluster exists and is stopped
sudo pg_lsclusters

# Confirm pitr is DOWN, and that the directory below is ONLY the new empty pitr cluster.
# Move the empty initialized data directory aside so we can place our PITR base backup there
sudo mv /var/lib/postgresql/16/pitr /var/lib/postgresql/16/pitr.empty

# Copy the verified physical base backup into the pitr data directory as postgres
sudo -u postgres cp -a /var/backups/postgresql/pitr_base /var/lib/postgresql/16/pitr

# Edit the pitr cluster's postgresql.conf to set port, listen_addresses, and disable archiving
sudoedit /etc/postgresql/16/pitr/postgresql.conf
```

Ensure `port = 5435`, `listen_addresses = 'localhost'`, `archive_mode = off` and `data_directory = '/var/lib/postgresql/16/pitr'`. Check the restored `postgresql.auto.conf` for unexpected overrides (especially port, archive_mode, primary_conninfo, listen_addresses). For this lab, the primary used file-based archive settings, not ALTER SYSTEM. The new external Ubuntu config and default local peer HBA are separate from the restored database files.

```bash
# Append PITR recovery settings (WAL restore command, named target, and promotion action) to postgresql.auto.conf
sudo -u postgres tee -a /var/lib/postgresql/16/pitr/postgresql.auto.conf >/dev/null <<'CONF'
restore_command = 'cp /var/backups/postgresql/wal_archive/%f %p'
recovery_target_name = 'before_lab_delete'
recovery_target_action = 'promote'
CONF

# Create recovery.signal to instruct PostgreSQL to enter recovery mode at startup
sudo -u postgres touch /var/lib/postgresql/16/pitr/recovery.signal

# Start the pitr cluster so it replays WAL up to 'before_lab_delete' and promotes
sudo pg_ctlcluster 16 pitr start

# Query the recovered cluster (port 5435) — row 1 should be present
sudo -u postgres psql -X -p 5435 -d atlasshop -c 'SELECT * FROM public.recovery_marker_lab;'

# Check whether the recovered cluster has finished recovery/promotion (false = writable primary)
sudo -u postgres psql -X -p 5435 -d atlasshop -c 'SELECT pg_is_in_recovery();'

# Query the original primary cluster (port 5432) — row 1 was deleted there
sudo -u postgres psql -X -p 5432 -d atlasshop -c 'SELECT * FROM public.recovery_marker_lab;'
```

Expected: recovered instance has row 1; primary has zero rows; recovered server eventually reports `false` after reaching the target and promoting. If startup waits or fails, inspect `/var/log/postgresql/postgresql-16-pitr.log` and the archive for missing WAL. Do not force promotion before reaching the target. Keep applications disconnected from the recovery cluster until validated. When finished, stop and optionally drop ONLY `16/pitr` (`sudo pg_dropcluster --stop 16 pitr`); the `.empty` directory is a separate disposable directory that may be removed after inspection. Remove the marker table on primary if desired. Disable archive_mode via config and restart if ending this archive exercise, but retain backup/WAL sets together until no longer required. Never use blanket WAL archive deletion without a recovery-aware retention plan.

## 7. Health checks and routine maintenance

```bash
# Check whether PostgreSQL on port 5432 is accepting connections
pg_isready -p 5432

# Run the repository's SQL health and business-integrity checks script against atlasshop
sudo -u postgres psql -X -d atlasshop -f - < scripts/health.sql

# Check disk space (-h), inode usage (-i), and system memory (-h)
df -h; df -i; free -h

# Check disk usage of the active WAL directory (pg_wal)
sudo du -sh /var/lib/postgresql/16/main/pg_wal

# View the last 50 systemd journal entries for the PostgreSQL 16 main service
sudo journalctl -u postgresql@16-main -n 50 --no-pager
```

`health.sql` covers uptime, database size, dead tuples, activity, locks, cache hit ratio and business checks (negative stock, orphan orders and order items). The shared-buffer hit ratio excludes OS page cache effects and is workload-dependent; no universal threshold proves health. Stats are cumulative and can reset. A dead tuple count is an estimate; frequent changes leave old row versions until vacuum can reclaim them.

```sql
-- Check whether background autovacuum is enabled
SHOW autovacuum;

-- Reclaim dead tuple space and refresh planner statistics on public.products
VACUUM (ANALYZE) public.products;

-- Refresh planner statistics on public.orders without full table vacuum
ANALYZE public.orders;

-- Inspect active transactions by age and show any PIDs blocking each transaction
SELECT pid, now()-xact_start AS age, state, pg_blocking_pids(pid) AS blockers
FROM pg_stat_activity WHERE xact_start IS NOT NULL ORDER BY age DESC;

-- Check total disk size (table + indexes + TOAST) of public.orders
SELECT pg_size_pretty(pg_total_relation_size('public.orders'));
```

VACUUM enables internal reuse of dead tuple space; ANALYZE updates optimizer statistics. VACUUM FULL rewrites tables, requires extra space and exclusive locks; do not schedule routinely. Long-running transactions impede cleanup. Prefer `pg_cancel_backend(pid)` for an identified problematic query; `pg_terminate_backend(pid)` disconnects and rolls back its transaction. Never cancel arbitrary processes without investigating.

### Structural integrity

```bash
# Run pg_amcheck to verify heap and index structure integrity, installing amcheck if missing
sudo -u postgres /usr/lib/postgresql/16/bin/pg_amcheck --install-missing -p 5432 -d atlasshop --verbose
```

`--install-missing` installs the `amcheck` extension where needed; run with administrative permission. Expect no reported corruption. This checks supported heap/index structures, not all application data. Schedule during quieter periods. `SHOW data_checksums;` indicates whether page checksums are enabled; if off, enabling with `pg_checksums --enable` requires an offline cluster and a planned maintenance procedure (not performed here). If corruption is suspected, preserve evidence and backups; do not blindly reindex or delete files.

## 8. Exercises

1. Record actual backup size/time, restore time, checksum verification, and a restored order total.
2. Show a scheduled cron run and devise alerting if the latest successful backup is older than 26 hours.
3. Demonstrate the named restore point with row 1 present only on the recovered instance.
4. Open a transaction in session A, update a product; block an update in session B; identify the blocker using a third session. Roll back both transactions.
5. Propose a 15-minute RPO and 60-minute RTO design, with separate failure-domain storage and periodic recovery tests.

References: [Backup and restore](https://www.postgresql.org/docs/16/backup.html), [pg_dump](https://www.postgresql.org/docs/16/app-pgdump.html), [PITR](https://www.postgresql.org/docs/16/continuous-archiving.html), [pg_verifybackup](https://www.postgresql.org/docs/16/app-pgverifybackup.html), [pg_amcheck](https://www.postgresql.org/docs/16/app-pgamcheck.html), [Routine vacuuming](https://www.postgresql.org/docs/16/routine-vacuuming.html).