# Chapter 6 — PostgreSQL clusters and replication

[Course home](../README.md) · [Previous](04-backup-recovery-and-health.md) · [Next](06-distributed-databases-and-scaling.md)

## Situation and architecture

AtlasShop needs an isolated test database service, a standby for disaster recovery and read traffic, and a separate reporting database that receives only product information. A PostgreSQL cluster is a single server instance with its own data directory, configuration, roles and databases; a high-availability deployment consists of multiple instances coordinated by replication and failover procedures. Two databases inside one cluster do not provide independent availability.

```mermaid
flowchart LR
    P[db-primary :5432] -->|Physical WAL| R[db-replica :5432]
    P -->|Logical product changes| L[db-replica :5434]
    T[db-primary :5433 test] --- X[Independent data directory]
```

This chapter uses two Ubuntu VMs. Complete chapter 3 first; use actual private addresses in place of the examples. Retain chapter 4 backups and take VM snapshots before replacing any data directory. A physical replica on a separate VM reduces some failure risks, but two VMs on one physical host still share a failure domain.

### Key Terms and Concepts

| Term | Full Name / Meaning | Role in Clusters and Replication | 
| ----- | ----- | ----- | 
| **Cluster (Instance)** | Single running PostgreSQL server process + data directory + config | Isolates ports, configuration, and processes, though clusters on the same host share CPU, RAM, and disk | 
| **WAL** | Write-Ahead Log | Stream of log records describing every change; shipped/streamed from primary to physical standbys | 
| **LSN** | Log Sequence Number | Byte offset in the WAL stream used to track sent, written, flushed, and replayed replication progress | 
| **Physical Replication** | Byte/block-level WAL streaming (`pg_basebackup` + standby replay) | Copies the entire cluster (all databases, roles, tablespaces); standby stays read-only while in recovery | 
| **Logical Replication** | Row-level change decoding (`PUBLICATION` + `SUBSCRIPTION`) | Replicates selected tables from one database to a destination database; requires `wal_level = logical` | 
| **Async vs. Sync** | Asynchronous vs. Synchronous commit | Async commits on primary immediately and replicates shortly after; sync waits for standby confirmation before reporting commit | 
| **Split-Brain** | Two nodes both acting as active writers after a network or failover mistake | Causes diverging data and severe reconciliation problems; prevented by proper fencing and controlled promotion | 

## 1. Multiple clusters on one Ubuntu server

Before creating a second cluster on `db-primary`, review how Ubuntu's cluster tools manage separate instances:

* **`pg_createcluster` & `pg_lsclusters`**: Initializes a new cluster (`initdb` equivalent) with its own `/etc/postgresql/16/<name>` and `/var/lib/postgresql/16/<name>` directories, and lists all clusters and ports.

* **`pg_ctlcluster`**: Controls a single cluster (`start`, `stop`, `reload`, `status`) without touching other clusters on the machine.

* **`start-conf=manual`**: Keeps the training instance from starting automatically when the OS boots or when the umbrella PostgreSQL service runs.

| Command | Purpose | Key Detail | 
| ----- | ----- | ----- | 
| `pg_lsclusters` | List all PostgreSQL clusters on the host | Shows version, cluster name, port, online/down status, and paths | 
| `pg_createcluster 16 training --port 5433 --start-conf=manual --start` | Create and start an isolated test cluster on port `5433` | Gives `training` its own config and data directory separate from `main` (`5432`) | 
| `createdb -p 5433 training_db` | Create a test database inside the `5433` cluster | `training_db` exists only on port `5433`, not on `main` (`5432`) | 
| `inet_server_port()` / `SHOW port` | Inspect connection/server port | Unix socket connections return `NULL` for `inet_server_port()`; `SHOW port` shows configured port | 
| `pg_ctlcluster 16 training <action>` | `stop`, `start`, `reload`, or `status` for `training` | Operates strictly on the named cluster | 

On db-primary, create an independent test instance:

```
# List existing PostgreSQL clusters on db-primary
pg_lsclusters

# Create a new PostgreSQL 16 cluster named 'training' on port 5433 with manual startup and start it
sudo pg_createcluster 16 training --port 5433 --start-conf=manual --start

# Confirm both 'main' (5432) and 'training' (5433) appear in the cluster list
pg_lsclusters

# Create a training_db database inside the new port 5433 cluster
sudo -u postgres createdb -p 5433 training_db

# Check current database and server port on port 5433
sudo -u postgres psql -X -p 5433 -d training_db -c 'SELECT current_database(), inet_server_port();'

# Verify the configured port setting on the training cluster
sudo -u postgres psql -X -p 5433 -d training_db -c 'SHOW port;'

# Verify training_db is not present in the main cluster on port 5432
sudo -u postgres psql -X -p 5432 -d postgres -c 'SELECT datname FROM pg_database;'

# Stop the training cluster
sudo pg_ctlcluster 16 training stop

# Start the training cluster
sudo pg_ctlcluster 16 training start

# Reload configuration on the training cluster without restarting
sudo pg_ctlcluster 16 training reload

# Check the current status of the training cluster
sudo pg_ctlcluster 16 training status

```

A socket connection returns NULL for `inet_server_port()`; `SHOW port` identifies the configured port. `training_db` exists only on 5433. The new instance has its own `/etc/postgresql/16/training` and `/var/lib/postgresql/16/training`. `pg_createcluster` wraps instance initialization (initdb) and configuration. `pg_ctlcluster` manages one instance. `start-conf=manual` avoids starting it automatically via the umbrella service. Independent instances still compete for CPU, disk and memory.

Optional cleanup (destroys training cluster only): `sudo pg_dropcluster --stop 16 training`. Never run this for `main` as a routine action.

## 2. Physical streaming replication concepts

Every committed change is represented in write-ahead log (WAL). A physical standby starts from a base backup and replays WAL. The replica copies the entire cluster, including roles, all databases, schema and data; it cannot selectively replicate only one database. Hot standby permits read-only queries. Default streaming is asynchronous: a successful primary commit may not yet be visible on the replica. Synchronous commit can wait for a designated standby, improving durability but potentially increasing latency or blocking commits if the required standby disappears.

| Feature | Physical | Logical | 
| ----- | ----- | ----- | 
| Unit | Whole cluster | Published tables in one database | 
| Data representation | WAL replay | Row-level changes | 
| Typical use | HA, read scaling | Selective reporting, integration | 
| Writes at destination | Not while in recovery | Possible; avoid conflicting writes | 
| Schema changes | Replayed | DDL not automatically replicated | 

## 3. Prepare primary for streaming

Before starting the physical standby, `db-primary` needs a replication-capable role, WAL streaming parameters, and an HBA rule allowing replication from `db-replica`:

* **Dedicated replication role (`repl_stream`)**: Created with `LOGIN REPLICATION` and no superuser/DB/role creation privileges, with a password set via `\password`.

* **Streaming parameters in `postgresql.conf`**: Sets `wal_level = replica`, allows sender/slot connections (`max_wal_senders`, `max_replication_slots`), keeps a minimum WAL buffer (`wal_keep_size = '256MB'`), and enables read-only queries on standbys (`hot_standby = on`).

* **Replication HBA + firewall rule**: Allows `repl_stream` from `192.168.56.11/32` using `scram-sha-256` over TLS (`hostssl`) on the special `replication` database entry, and opens port `5432` in UFW for `db-replica`.

| Step / Setting | Purpose | Key Detail | 
| ----- | ----- | ----- | 
| `CREATE ROLE repl_stream LOGIN REPLICATION ...` | Create least-privilege replication role | `REPLICATION` privilege is required for streaming replication connections | 
| `wal_level = replica` & `hot_standby = on` | Enable WAL streaming and standby reads | Required baseline for physical standby streaming and read queries | 
| `max_wal_senders` & `wal_keep_size` | Support WAL senders and retain recent WAL | `wal_keep_size` is a minimum buffer, not an infinite retention guarantee | 
| `hostssl replication repl_stream 192.168.56.11/32 scram-sha-256` | Authorize standby replication connections | Uses keyword `replication` in the database column, not a normal DB name | 
| `pg_ctlcluster 16 main restart` & `ufw allow` | Apply WAL settings and allow replica IP | `wal_level` change requires a cluster restart | 

On db-primary as postgres:

```
-- Create a dedicated replication role with REPLICATION privilege and no admin powers
CREATE ROLE repl_stream LOGIN REPLICATION NOSUPERUSER NOCREATEDB NOCREATEROLE;

-- Set the password for repl_stream interactively
\password repl_stream

-- Inspect current WAL level, sender limit, and replication slot limit
SHOW wal_level;
SHOW max_wal_senders;
SHOW max_replication_slots;

```

Edit `/etc/postgresql/16/main/postgresql.conf`, keeping existing chapter 3 network and TLS settings:

```
# Enable WAL streaming level required for physical standbys
wal_level = replica

# Allow up to 10 concurrent WAL sender processes
max_wal_senders = 10

# Allow up to 10 replication slots if needed
max_replication_slots = 10

# Retain at least 256MB of WAL to help standbys catch up over short lags
wal_keep_size = '256MB'

# Allow read-only queries on physical standby instances
hot_standby = on

```

`wal_keep_size` retains a minimum amount of old WAL for streaming; it is not an unlimited guarantee. If a standby is offline too long, it may need a new base backup or archived WAL. Slots retain required WAL and can fill the primary disk; use bounded retention and monitoring if enabling them. This basic lab uses no physical slot.

Add to primary `pg_hba.conf` before broader matching rules:

```
# Allow TLS + SCRAM physical replication from db-replica (192.168.56.11) using repl_stream
hostssl replication repl_stream 192.168.56.11/32 scram-sha-256

```

The special database field `replication` matches physical replication connections, not ordinary database logins. Restart for WAL settings and allow only the replica VM in UFW:

```
# Restart primary cluster 16/main so wal_level and WAL parameters take effect
sudo pg_ctlcluster 16 main restart

# Allow PostgreSQL TCP port 5432 from db-replica (192.168.56.11)
sudo ufw allow from 192.168.56.11 to any port 5432 proto tcp

# Inspect numbered UFW firewall rules
sudo ufw status numbered

# Verify pg_hba.conf has no syntax or rule errors
sudo -u postgres psql -X -c "SELECT line_number,error FROM pg_hba_file_rules WHERE error IS NOT NULL;"

```

If UFW was not enabled, follow chapter 3 first. Keep the primary reachable only on the isolated network.

## 4. Build the standby from a base backup

On **db-replica**, you will install PostgreSQL 16, store replication credentials safely in a `0600` `.pgpass` file, seed the data directory from `db-primary` using `pg_basebackup -R`, and start the cluster in hot-standby recovery mode:

* **Verify host and stop local empty cluster**: Confirms `hostname` and IP addresses on `db-replica`, installs PostgreSQL 16 packages, checks `data_directory`, and stops the initial empty `main` cluster.

* **Move old data directory aside & create `.pgpass`**: Renames `/var/lib/postgresql/16/main` to `.before-replica` instead of deleting it, creates a fresh `0700` directory, and saves the replication password in `/var/lib/postgresql/.pgpass` with mode `0600`.

* **Run `pg_basebackup -R`**: Streams the base backup from `db-primary` (`192.168.56.10:5432`), creates `standby.signal`, and writes primary connection parameters into `postgresql.auto.conf`.

* **Configure replica network/HBA/UFW and start**: Binds `listen_addresses` to `192.168.56.11`, allows `analyst_login` from `db-region` (`192.168.56.12`), opens port `5432` in UFW, starts `16/main`, and verifies `pg_is_in_recovery()` returns `t`.

| Step | Command / File | Purpose | 
| ----- | ----- | ----- | 
| Host check & package install | `hostname`, `ip -br address`, `apt install postgresql-16 ...` | Confirm target VM and install PostgreSQL 16 server/client/contrib | 
| Stop & move empty cluster | `pg_ctlcluster 16 main stop`, `mv .../main .../main.before-replica` | Safely clear the empty cluster directory before restoring base backup | 
| Create `.pgpass` (`0600`) | `/var/lib/postgresql/.pgpass` | Supply `repl_stream` password securely without putting secrets on CLI | 
| `pg_basebackup ... -X stream -P -R` | Seed physical cluster and standby config | Copy physical data, stream WAL, create `standby.signal`, write `postgresql.auto.conf` | 
| Configure & start standby | `postgresql.conf`, `pg_hba.conf`, `ufw`, `pg_ctlcluster 16 main start` | Set standby IP/HBA/firewall rules and start streaming recovery | 

On **db-replica**, install packages and confirm it is the correct host:

```
# Confirm hostname and IP addresses so we are on db-replica, not db-primary
hostname; ip -br address

# Update APT package lists
sudo apt update

# Install PostgreSQL 16 server, client tools, and contrib utilities
sudo apt install -y postgresql-16 postgresql-client-16 postgresql-contrib

# List clusters on db-replica
pg_lsclusters

# Check the data directory path of the newly initialized local cluster
sudo -u postgres psql -X -c 'SHOW data_directory;'

# Stop the local cluster before replacing its data directory with the base backup
sudo pg_ctlcluster 16 main stop

# Confirm the local cluster is now down
pg_lsclusters

```

The next steps replace the new replica VM's empty cluster. Never run them on primary, and do not replace a cluster containing wanted data. Move its data directory aside rather than deleting it. Verify that the destination backup name does not already exist.

```
# Move the empty initialized data directory aside as a backup
sudo mv /var/lib/postgresql/16/main /var/lib/postgresql/16/main.before-replica

# Create a fresh private data directory owned by postgres (mode 0700)
sudo install -d -o postgres -g postgres -m 0700 /var/lib/postgresql/16/main

# Create the .pgpass file owned by postgres
sudo -u postgres touch /var/lib/postgresql/.pgpass

# Restrict .pgpass permissions to owner read/write only (0600), required by libpq
sudo -u postgres chmod 0600 /var/lib/postgresql/.pgpass

# Open .pgpass in nano to add the replication credential line
sudo -u postgres nano /var/lib/postgresql/.pgpass

```

Add one line, replacing `REPLACE_PASSWORD` with the actual replication password (escape colon/backslash with backslash in passfiles):

```
# hostname:port:database:username:password
192.168.56.10:5432:replication:repl_stream:REPLACE_PASSWORD

```

Use `sslmode=require` for this isolated exercise; production must use a verified certificate and `sslmode=verify-full`. Run on replica:

```
# Stream base backup from db-primary, create standby.signal (-R), and save connection info in postgresql.auto.conf
sudo -u postgres pg_basebackup -d 'host=192.168.56.10 port=5432 user=repl_stream sslmode=require passfile=/var/lib/postgresql/.pgpass application_name=atlas_standby' -D /var/lib/postgresql/16/main -Fp -X stream -P -R

# Verify standby.signal exists so PostgreSQL starts in standby recovery mode
sudo -u postgres test -f /var/lib/postgresql/16/main/standby.signal && echo 'Standby configured'

```

`-R` creates standby.signal and stores connection settings in postgresql.auto.conf; the passfile supplies the secret when the server reconnects. Do not paste secrets into connection strings. The new Ubuntu instance already has configuration under `/etc/postgresql/16/main`; the base backup restores physical data, not those external primary configuration files. Inspect auto.conf locally without sharing credentials and ensure no copied settings redirect ports, archiving or listening incorrectly.

On replica, edit `/etc/postgresql/16/main/postgresql.conf`:

```
# Listen on localhost and db-replica private IP
listen_addresses = 'localhost,192.168.56.11'

# Run replica cluster on port 5432
port = 5432

# Allow read-only queries during recovery
hot_standby = on

# Disable WAL archiving on the standby unless specifically configured
archive_mode = off

# Match or exceed primary sender/slot settings
max_wal_senders = 10
max_replication_slots = 10

```

Keep local peer administration. Add this replica HBA rule for the chapter 7 reader, before broader host rules:

```
# Allow TLS + SCRAM connections to atlasshop for analyst_login from db-region (192.168.56.12)
hostssl atlasshop analyst_login 192.168.56.12/32 scram-sha-256

```

Ensure ssl is enabled and local TLS files exist. Enable the replica UFW using the same SSH safety procedure as chapter 3; allow reader traffic only from db-region:

```
# Allow PostgreSQL port 5432 from db-region (192.168.56.12) on the replica host
sudo ufw allow from 192.168.56.12 to any port 5432 proto tcp

# Start the standby cluster 16/main
sudo pg_ctlcluster 16 main start

# Verify standby cluster status is online
pg_lsclusters

# Confirm the replica is running in recovery mode (expected: t)
sudo -u postgres psql -X -d atlasshop -c 'SELECT pg_is_in_recovery();'

# Verify replicated data from public.products is readable on the standby
sudo -u postgres psql -X -d atlasshop -c 'SELECT * FROM products;'

```

Expected: `pg_is_in_recovery = t`. If startup complains that standby settings are lower than primary, match required parameters (max_connections, max_prepared_transactions, max_locks_per_transaction, max_wal_senders, max_worker_processes). Inspect logs and `pg_stat_wal_receiver` rather than reinitializing immediately. Do not remove standby.signal to bypass problems.

## 5. Verify replication and read-only protection

To verify streaming health and read-only enforcement, compare replication progress on the primary and receiver/replay state on the standby:

* **Primary (`pg_stat_replication` & test insert)**: Shows `atlas_standby` streaming state, LSN positions (`sent_lsn`, `write_lsn`, `flush_lsn`, `replay_lsn`), and lag in bytes (`pg_wal_lsn_diff`), then inserts a `'Replica demo'` row.

* **Replica (`pg_stat_wal_receiver` & read-only check)**: Shows WAL receiver connection status and replayed LSNs/timestamps, confirms `'Replica demo'` arrives, and verifies that an `UPDATE` fails because the standby is read-only.

* **Synchronous replication experiment (optional)**: Temporarily sets `synchronous_standby_names = 'FIRST 1 (atlas_standby)'` to observe synchronous standby state, then resets it back to default.

| View / Query | Where Run | What It Shows | 
| ----- | ----- | ----- | 
| `pg_stat_replication` + `pg_wal_lsn_diff(...)` | Primary | Standby state (`streaming`), LSN positions, and byte lag behind current WAL | 
| `pg_stat_wal_receiver` | Replica | Active WAL receiver status, sender host, and last received LSN | 
| `pg_last_wal_receive_lsn()` / `pg_last_wal_replay_lsn()` | Replica | Latest WAL received vs. replayed into data pages | 
| `INSERT` / `UPDATE` on `products` | Primary vs. Replica | Primary accepts writes and replicates them; replica rejects writes while in recovery | 
| `ALTER SYSTEM SET synchronous_standby_names` | Primary (optional lab) | Switches standby to synchronous mode; reset with `ALTER SYSTEM RESET` afterward | 

Primary, in psql:

```
-- Inspect connected standbys, LSN progress, and byte replay lag on the primary
SELECT application_name,client_addr,state,sync_state,sent_lsn,write_lsn,flush_lsn,replay_lsn,
       pg_wal_lsn_diff(pg_current_wal_lsn(),replay_lsn) AS replay_bytes_behind
FROM pg_stat_replication;

-- Insert a test product on the primary to verify replication to the standby
INSERT INTO public.products(name,price,stock) VALUES ('Replica demo',75,8);

-- Check the primary's current WAL write position (LSN)
SELECT pg_current_wal_lsn();

```

Replica, in psql connected to atlasshop:

```
-- Check WAL receiver status and connection to the primary on the standby
SELECT status,sender_host,received_tli,latest_end_lsn FROM pg_stat_wal_receiver;

-- Check latest WAL received, latest WAL replayed, and last replayed transaction timestamp
SELECT pg_last_wal_receive_lsn(),pg_last_wal_replay_lsn(),pg_last_xact_replay_timestamp();

-- Confirm the 'Replica demo' row replicated to the standby
SELECT name,stock FROM products WHERE name='Replica demo';

-- Verify writes are rejected on the standby while in recovery (expected error)
UPDATE products SET stock=9 WHERE name='Replica demo'; -- expected read-only failure

```

Expected: state `streaming`, row eventually appears, UPDATE fails. A byte gap is not a time guarantee. `now()-pg_last_xact_replay_timestamp()` can increase during an idle primary even if caught up. Compare LSNs and recent heartbeat writes, and define application freshness needs. Long standby reads can conflict with WAL replay; hot_standby_feedback may reduce cancellations at the cost of primary bloat.

### Optional synchronous replication experiment

Only on an isolated lab and while the standby is connected, set on primary (as postgres):

```
-- Configure FIRST 1 matching standby (atlas_standby) as synchronous
ALTER SYSTEM SET synchronous_standby_names = 'FIRST 1 (atlas_standby)';

-- Reload primary configuration so synchronous_standby_names takes effect
SELECT pg_reload_conf();

-- Check current synchronous_commit setting
SHOW synchronous_commit;

-- Verify atlas_standby now reports sync_state as 'sync'
SELECT application_name,sync_state FROM pg_stat_replication;

```

With default `synchronous_commit=on`, commits wait for WAL flush at the synchronous standby, not necessarily replay. `remote_apply` waits for replay. If the standby is unavailable, commits can wait indefinitely; do not disconnect it as an unplanned test. Revert before further labs using an independent admin session:

```
-- Reset synchronous_standby_names back to default (asynchronous replication)
ALTER SYSTEM RESET synchronous_standby_names;

-- Reload primary configuration to apply the reset
SELECT pg_reload_conf();

```

## 6. Failover drill (optional and disruptive)

Do this at the end of the course or take coordinated snapshots of both VMs before the exercise and restore both afterward. Stop application writes. Verify the standby is caught up to a recorded primary LSN. Fence the old primary (stop and prevent accidental restart; isolate it from application clients). Then on replica:

```
# Promote the standby cluster (16/main) so it exits recovery and becomes a read-write primary
sudo pg_ctlcluster 16 main promote

# Verify recovery mode is now false (t = standby, f = primary)
sudo -u postgres psql -X -d atlasshop -c 'SELECT pg_is_in_recovery();'

# Test that writes now succeed on the newly promoted server
sudo -u postgres psql -X -d atlasshop -c "INSERT INTO products(name,price,stock) VALUES ('Failover test',100,1);"

```

Expected: recovery false and writes succeed. Record time until the new writer accepts requests; check lost data against the pre-failure LSN. Do not restart the old primary and allow both to accept writes. This creates split-brain. In real operation, rejoin using a carefully planned `pg_rewind` (prerequisites such as data checksums or wal_log_hints and required WAL must be satisfied) or a fresh base backup from the new primary. Manual promotion is not automatic HA; a production design needs fencing, quorum/consensus, health-aware routing and operational monitoring (e.g. Patroni with an appropriate consensus store). Restore both coordinated VM snapshots for the rest of this course.

## 7. Logical replication: reporting database

The marketing team only needs product rows. Create a separate subscriber cluster on db-replica, port 5434. Leave physical standby on 5432. Logical replication is a separate connection, not a chained dependency on the standby.

Before configuring logical replication, note what each side requires:

* **Primary setup (`wal_level = logical` + publication)**: Switches `wal_level` to `logical` (which supports both physical and logical replication), creates a `repl_catalog` role with `CONNECT`, `USAGE`, and `SELECT` on `public.products`, creates publication `catalog_pub` for `public.products`, and adds an HBA rule for database `atlasshop`.

* **Subscriber setup (port `5434` `reporting` cluster + subscription)**: Creates a separate cluster on port `5434` with database `analytics`, adds `repl_catalog`'s credentials to `.pgpass` (`0600`), creates a compatible `public.products` table (since logical replication does not auto-create tables), and creates `catalog_sub`.

* **Verification & cleanup**: Checks `pg_stat_subscription`, `pg_subscription_rel` (waiting for state `r` = ready), and `pg_replication_slots`, and notes how to drop the subscription and publication cleanly.

| Side | Component | Purpose | 
| ----- | ----- | ----- | 
| Primary (`5432`) | `wal_level = logical` | Emits logical row-change stream in addition to physical WAL | 
| Primary (`atlasshop`) | `repl_catalog` + `CREATE PUBLICATION catalog_pub FOR TABLE public.products` | Grants read access on `products` and publishes `products` row changes | 
| Primary `pg_hba.conf` | `hostssl atlasshop repl_catalog 192.168.56.11/32 scram-sha-256` | Allows logical replication connection to database `atlasshop` | 
| Replica (`5434` `reporting`) | `analytics` DB + `CREATE TABLE public.products` + `CREATE SUBSCRIPTION` | Receives and applies `products` changes into the reporting database | 
| Monitoring / Cleanup | `pg_stat_subscription`, `pg_replication_slots`, `DROP SUBSCRIPTION`/`PUBLICATION` | Tracks replication progress/slot WAL retention and cleans up lab objects | 

On primary, change `wal_level = logical` in main postgresql.conf and restart. Physical replication remains supported at this WAL level. In psql on primary atlasshop:

```
-- Create a dedicated role for logical replication
CREATE ROLE repl_catalog LOGIN REPLICATION NOSUPERUSER NOCREATEDB NOCREATEROLE;

-- Set password for repl_catalog interactively
\password repl_catalog

-- Grant database connect, schema usage, and SELECT on public.products
GRANT CONNECT ON DATABASE atlasshop TO repl_catalog;
GRANT USAGE ON SCHEMA public TO repl_catalog;
GRANT SELECT ON public.products TO repl_catalog;

-- Publish row changes from public.products under publication catalog_pub
CREATE PUBLICATION catalog_pub FOR TABLE public.products;

-- Confirm which tables are included in catalog_pub
SELECT * FROM pg_publication_tables WHERE pubname='catalog_pub';

```

Add `hostssl atlasshop repl_catalog 192.168.56.11/32 scram-sha-256` to primary HBA; reload with `sudo pg_ctlcluster 16 main reload`. Logical replication matches the database name, not the physical `replication` keyword. The primary key provides replica identity for UPDATE/DELETE. Logical replication privileges and publications should be limited to dedicated, trusted subscriber roles; publication membership is not itself an access-control boundary.

On db-replica:

```
# Create and start a separate PostgreSQL 16 cluster named 'reporting' on port 5434
sudo pg_createcluster 16 reporting --port 5434 --start

# Create the analytics database inside the reporting cluster (port 5434)
sudo -u postgres createdb -p 5434 analytics

# Edit .pgpass (keep mode 0600) to add the repl_catalog password entry
sudo -u postgres nano /var/lib/postgresql/.pgpass

```

Append `192.168.56.10:5432:atlasshop:repl_catalog:REPLACE_PASSWORD` with the actual different password. Keep mode 0600. Reporting listens locally only. Connect `sudo -u postgres psql -X -p 5434 -d analytics` and create a compatible destination table (logical replication doesn't create it):

```
-- Create a compatible destination products table in the analytics database
CREATE TABLE public.products (
    product_id bigint PRIMARY KEY,
    name text NOT NULL UNIQUE,
    price numeric(12,2) NOT NULL,
    stock integer NOT NULL,
    updated_at timestamptz NOT NULL
);

-- Create the logical subscription connecting to primary atlasshop and subscribing to catalog_pub
-- add to `/etc/postgresql/16/main/pg_hba.conf` in the primary vm `hostssl atlasshop repl_catalog 192.168.56.11/32 scram-sha-256`
-- Check the current value and set wal_level = logical in /etc/postgresql/16/main/postgresql.conf
CREATE SUBSCRIPTION catalog_sub
CONNECTION 'host=192.168.56.10 port=5432 dbname=atlasshop user=repl_catalog sslmode=require passfile=/var/lib/postgresql/.pgpass'
PUBLICATION catalog_pub;

-- Check logical subscription worker PID and received/applied LSNs
SELECT subname,pid,received_lsn,latest_end_lsn FROM pg_stat_subscription;

-- Check table synchronization state ('r' means ready/synchronized)
SELECT srrelid::regclass,srsubstate FROM pg_subscription_rel;

-- Query replicated product rows in the analytics database
SELECT * FROM products;

```

Wait until the table state is `r` (ready); then compare row counts. CREATE SUBSCRIPTION must run outside an explicit transaction when creating the remote slot. On primary:

```
-- Update a product row on primary to test logical replication propagation
UPDATE public.products SET stock=stock+1,updated_at=now() WHERE name='Replica demo';

-- Inspect replication slots, active status, LSNs, and retained WAL distance in bytes
SELECT slot_name,slot_type,active,restart_lsn,confirmed_flush_lsn,
       pg_wal_lsn_diff(pg_current_wal_lsn(),restart_lsn) AS retained_distance_bytes
FROM pg_replication_slots;

```

Check updated stock on reporting and the physical standby. DDL, sequence counters and large objects are not automatically replicated by built-in logical table replication; do not write to subscriber products because conflicting changes may halt replication. Monitor slots and disk; `max_slot_wal_keep_size` bounds retained WAL but can invalidate a lagged slot. To remove the reporting lab safely while publisher is reachable: `DROP SUBSCRIPTION catalog_sub;` on subscriber (drops its remote slot); `DROP PUBLICATION catalog_pub;` on primary. Revoke role grants before dropping repl_catalog. Keep it active if doing optional reporting comparisons in chapter 6.

## 8. Troubleshooting and exercises

| Problem | Check | 
| ----- | ----- | 
| Standby cannot connect | IP/firewall, HBA order, passfile owner/mode, certificate, role | 
| WAL segment removed | Archive availability or reseed from fresh base backup | 
| Replication lag | Network, replay conflicts, disk I/O, long queries, WAL generation | 
| Logical table missing | Create compatible schema before subscription | 
| Logical worker conflict | Inspect subscriber logs and reconcile rows; avoid blindly skipping transactions | 

1. Show two independent clusters on one VM and two replication modes across VMs.

2. Demonstrate a primary insert appearing on the physical replica and a denied standby write.

3. Show logical product changes; prove orders are not copied into analytics.

4. Explain what an asynchronous standby can lose and how failover avoids split-brain.

5. Record LSN gap, slot status, and time to visible data. Define an alert threshold based on business requirements.

References: [Warm standby](https://www.postgresql.org/docs/16/warm-standby.html), [pg_basebackup](https://www.postgresql.org/docs/16/app-pgbasebackup.html), [Logical replication](https://www.postgresql.org/docs/16/logical-replication.html), [Replication monitoring](https://www.postgresql.org/docs/16/monitoring-stats.html), [Ubuntu cluster tools](https://manpages.ubuntu.com/manpages/noble/en/man1/pg_createcluster.1.html).