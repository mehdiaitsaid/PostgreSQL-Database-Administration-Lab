# Chapter 7 — Distributed databases, scaling, read replicas and caching

[Course home](../README.md) · [Previous](05-clusters-and-replication.md)

## Situation

AtlasShop grows from a single store to multiple branches. Most requests read catalog data; checkout requests must maintain correct inventory. The Nador branch stores its own shipment records. Management needs a combined shipment report without copying every regional record manually. We will tune a single instance, route reads to a replica, access remote tables via FDW, explore partitioning and sharding, and cache safe catalog data.

```mermaid
flowchart LR
    U[Clients] --> A[Application routing]
    A -->|Writes and fresh reads| P[Primary Casablanca]
    A -->|Stale-tolerant reads| R[Physical replica]
    A -->|Cache-aside| C[Redis on app host]
    P -->|WAL| R
    P -->|postgres_fdw| N[Nador regional DB]
    P -->|Logical catalog| L[Analytics subscriber]
```

Replication duplicates data; partitioning splits one table within an instance; sharding distributes disjoint subsets across instances; federation queries independent data sources. These are different techniques. PostgreSQL 16 core does not automatically shard, rebalance or provide a distributed transaction coordinator across independent servers. This lab uses explicit routing and FDW, not a claim of transparent distributed SQL.

### Key Terms and Concepts

| Term | Full Name / Meaning | Role in Scaling and Distributed Architecture | 
| ----- | ----- | ----- | 
| **Vertical Scaling (Scale Up)** | Adding CPU, RAM, or faster storage to one server | Increases single-node capacity but has hardware limits and keeps a single writer | 
| **Horizontal Scaling (Read Routing)** | Directing read queries to physical standbys or logical subscribers | Offloads read traffic from primary while respecting replication lag and freshness needs | 
| **FDW (`postgres_fdw`)** | Foreign Data Wrapper | Lets PostgreSQL query a table on another database/server as a local foreign table | 
| **Partitioning** | Splitting one large logical table into child partitions on one instance | Improves partition pruning and data lifecycle management, not multi-server CPU scale | 
| **Sharding** | Splitting disjoint data subsets (e.g., by region) across separate nodes | Scales writes/storage across nodes, requiring routing, shard keys, and cross-shard care | 
| **Federation** | Combining data across separate/regional databases at query time | Aggregates independent sources (such as Casablanca + Nador shipments) without copying all rows | 
| **Cache-Aside + TTL** | App checks cache first, fills on miss with expiration (`TTL`), and invalidates on change | Speeds repeated reads while keeping PostgreSQL authoritative for inventory and checkout | 

## 1. Measure before scaling

Before changing memory or routing traffic, establish a baseline on a disposable database and inspect query plans and scan statistics:

* **Disposable `pgbench` database**: Creates `benchmark_lab` and initializes synthetic benchmark tables (`-i -s 10`) so business tables in `atlasshop` are never touched.

* **Read-only vs. read-write load tests**: Runs select-only (`-S`) and mixed read/write `pgbench` tests across multiple runs to observe TPS (transactions per second), latency, and variance alongside OS metrics (`vmstat`, `free`, `df`, `top`, `iostat`).

* **Query plan & table scan stats**: Uses `EXPLAIN (ANALYZE, BUFFERS)` on `public.orders` and queries `pg_stat_user_tables` (`seq_scan`, `idx_scan`, `n_live_tup`) to spot missing indexes or full table scans.

| Command / Query | Purpose | Key Detail | 
| ----- | ----- | ----- | 
| `createdb -p 5432 benchmark_lab` + `pgbench -i -s 10` | Seed a disposable benchmark dataset at scale factor 10 | Never run `pgbench -i` against a live business database | 
| `pgbench -S -c 4 -j 2 -T 30 -P 10 benchmark_lab` | Run a 30-second select-only workload (4 clients, 2 threads) | Measures read throughput and latency without write load | 
| `pgbench -c 4 -j 2 -T 30 -P 10 benchmark_lab` | Run a 30-second mixed read/write workload on primary | Only run write benchmarks on the primary, never on a standby | 
| `EXPLAIN (ANALYZE, BUFFERS) SELECT ...` | Execute query and show real runtime + buffer/disk reads | Reveals actual row counts, index vs. seq scans, and buffer hits/reads | 
| `pg_stat_user_tables` | Inspect sequential vs. index scans and live tuple counts | Helps identify tables relying on `seq_scan` instead of `idx_scan` | 

On primary, as postgres, create a disposable benchmark database so business tables are unaffected. `pgbench -i` creates its own tables; never initialize an existing business database.

```
# Create a disposable benchmark_lab database on port 5432
sudo -u postgres createdb -p 5432 benchmark_lab

# Initialize pgbench tables in benchmark_lab with scale factor (-s) 10
sudo -u postgres pgbench -p 5432 -i -s 10 benchmark_lab

# Run a 30-second SELECT-only (-S) benchmark with 4 clients (-c) and 2 threads (-j)
sudo -u postgres pgbench -p 5432 -S -c 4 -j 2 -T 30 -P 10 benchmark_lab

# Run a 30-second mixed read/write benchmark on the primary
sudo -u postgres pgbench -p 5432 -c 4 -j 2 -T 30 -P 10 benchmark_lab


```

`-s` is dataset scale, `-S` select-only, `-c` concurrent clients, `-j` worker threads, `-T` duration in seconds, `-P` progress interval. Default workload includes writes. Run three times under comparable conditions, record TPS, latency and variance. Use `vmstat 1`, `free -h`, `df -h`, `top`, and optionally `sudo apt install sysstat; iostat -xz 1` in a separate terminal. Record disk I/O wait, CPU saturation, RAM and connection waits; don't interpret a microbenchmark as production capacity. Run write tests only on primary.

```
-- Measure actual execution time, rows, and buffer hits/reads for customer orders lookup
EXPLAIN (ANALYZE,BUFFERS) SELECT * FROM public.orders WHERE customer_id=1;

-- Inspect sequential scans, index scans, and live row counts across user tables
SELECT relname,seq_scan,idx_scan,n_live_tup FROM pg_stat_user_tables;


```

Start with slow query analysis, suitable indexes, statistics, reducing unnecessary round trips and connection pooling (e.g. PgBouncer). More hardware will not fix every poor query. A pool limits server connection overhead but transaction pooling has restrictions on session state and prepared statements depending on configuration/version.

## 2. Vertical scaling (scale up)

Vertical scaling adds CPU, RAM or faster storage to one VM. It simplifies architecture but has cost limits and does not remove the single-writer bottleneck.

Use a snapshot. On the 4 GB RAM lab primary, inspect current settings:

```
-- Check current memory and connection configuration values
SHOW shared_buffers;
SHOW work_mem;
SHOW effective_cache_size;
SHOW maintenance_work_mem;
SHOW max_connections;


```

Example **starting** settings for a mostly dedicated 4 GB lab machine, not universal defaults. If increasing the VM to 8 GB, test 1–2 GB shared_buffers and adjust the planner estimate after measuring; do not blindly apply these values when running multiple clusters on the same machine.

```
# Shared memory buffer pool allocated by PostgreSQL
shared_buffers = '1GB'

# Planner hint estimating total memory (shared_buffers + OS cache) available for caching
effective_cache_size = '3GB'

# Memory per sort/hash operation per query/worker (multiply carefully across concurrent queries)
work_mem = '4MB'

# Memory for maintenance operations like VACUUM, CREATE INDEX, and foreign-key builds
maintenance_work_mem = '128MB'

# Maximum concurrent client connections allowed to the cluster
max_connections = 100


```

Edit primary `/etc/postgresql/16/main/postgresql.conf`, restart with `sudo pg_ctlcluster 16 main restart`, verify SHOW values and repeat identical benchmarks. Save old settings and revert if worse. `shared_buffers` is actual shared memory; `effective_cache_size` is a planner estimate, not allocation. `work_mem` can be consumed per sort/hash operation and per parallel worker, so 100 sessions can use far more than 400 MB. Monitor OOM events and memory pressure. If changing max_connections or other standby-sensitive parameters, coordinate physical standby settings before increasing primary requirements. Stop unnecessary lab clusters during comparable tests.

## 3. Horizontal scaling: route read traffic

A physical replica increases potential read capacity and reduces primary read load. It does not increase primary write capacity. Application routing must distinguish freshness requirements, not simply send any SELECT to a standby.

| Operation | Route | Reason | 
| ----- | ----- | ----- | 
| Checkout, inventory mutation | Primary | Writes and current data | 
| Order confirmation immediately after commit | Primary | Read-your-writes | 
| Product browsing, stale-tolerant reports | Replica | Acceptable bounded delay | 
| SELECT FOR UPDATE or write-capable function | Primary | Requires write-capable transaction | 
| Analytics on selected products | Logical subscriber | Separate workload | 

On db-region install PostgreSQL client/server (server also needed for section 4):

```
# Refresh APT package metadata on db-region
sudo apt update

# Install PostgreSQL 16 server, client tools, and contrib utilities on db-region
sudo apt install -y postgresql-16 postgresql-client-16 postgresql-contrib

# Connect to primary (192.168.56.10) as analyst_login and verify pg_is_in_recovery is false
psql 'host=192.168.56.10 dbname=atlasshop user=analyst_login sslmode=require' -W -c 'SELECT pg_is_in_recovery(),count(*) FROM products;'

# Connect to standby (192.168.56.11) as analyst_login and verify pg_is_in_recovery is true
psql 'host=192.168.56.11 dbname=atlasshop user=analyst_login sslmode=require' -W -c 'SELECT pg_is_in_recovery(),count(*) FROM products;'


```

Primary false, standby true. The password is replicated physically from chapter 3. `sslmode=require` is a private lab simplification; production use verify-full. If connection is rejected, check replica listen_addresses, ssl and HBA, UFW and `pg_lsclusters`. For real routing use separate writer and reader endpoints, health checks and lag limits. A reader failure can fall back to primary only if it has capacity; never silently route writes to a standby.

### Read freshness experiment

On primary as postgres, update a product and record `SELECT pg_current_wal_lsn();` after commit. On replica query `SELECT pg_last_wal_replay_lsn();`; a replica LSN on the same timeline at least as advanced as the recorded commit boundary can support a fresh read. In an application, use bounded waiting or route back to primary. LSN comparisons must account for timeline changes after failover. A primary commit can appear immediately or after delay; do not invent a lag value. Capture it over multiple writes. For read benchmarking, the benchmark database created earlier should physically replicate; wait for it to appear, then run on replica locally `sudo -u postgres pgbench -p 5432 -S -c 4 -j 2 -T 30 benchmark_lab`. Do not use `-i` or a write workload on standby.

## 4. Federation: SELECT across separate PostgreSQL databases

PostgreSQL cannot directly use `other_database.schema.table` for ordinary cross-database SQL. `postgres_fdw` exposes a remote table as a local foreign table. We'll keep Casablanca shipments on primary and Nador shipments on db-region.

### 4.1 Create Nador database (db-region)

```
# Open an interactive psql session as postgres on db-region
sudo -u postgres psql -X

```

```
-- Create the Nador regional database
CREATE DATABASE atlas_nador;

-- Create a restricted login role for FDW reads from primary
CREATE ROLE fdw_nador LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;

-- Set password for fdw_nador interactively
\password fdw_nador

-- Switch into the atlas_nador database
\c atlas_nador

-- Revoke default PUBLIC connect and schema privileges on atlas_nador
REVOKE ALL ON DATABASE atlas_nador FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;

-- Create the Nador shipments table restricted to city = 'Nador'
CREATE TABLE public.shipments (
    shipment_id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    reference text NOT NULL UNIQUE,
    city text NOT NULL CHECK(city='Nador'),
    amount numeric(12,2) NOT NULL CHECK(amount>=0)
);

-- Seed sample Nador shipment rows
INSERT INTO public.shipments(reference,city,amount) VALUES ('N-001','Nador',120),('N-002','Nador',180);

-- Grant minimal database connect, schema usage, and table SELECT to fdw_nador
GRANT CONNECT ON DATABASE atlas_nador TO fdw_nador;
GRANT USAGE ON SCHEMA public TO fdw_nador;
GRANT SELECT ON public.shipments TO fdw_nador;


```

On db-region, edit `/etc/postgresql/16/main/postgresql.conf`: `listen_addresses = 'localhost,192.168.56.12'` and `ssl = on`. In its HBA add `hostssl atlas_nador fdw_nador 192.168.56.10/32 scram-sha-256` before broader matching rules. Apply chapter 3 SSH-safe UFW procedure on this VM, allow `sudo ufw allow from 192.168.56.10 to any port 5432 proto tcp`, and restart `sudo pg_ctlcluster 16 main restart`. Verify local admin still works.

### 4.2 Connect from primary

Before setting up the FDW connection on `db-primary`, review how the foreign server, user mapping, foreign table, and combined view fit together:

* **Foreign server & dedicated schema (`postgres_fdw`)**: Installs `postgres_fdw`, defines `nador_server` pointing to `db-region` (`192.168.56.12:5432/atlas_nador`), grants usage to `shop_owner`, and creates a `remote_nador` schema owned by `shop_owner`.

* **Interactive secret prompt & history/log hygiene**: Disables `psql` history (`\set HISTFILE /dev/null`), prompts interactively (`\prompt`) for `fdw_password`, and turns off statement logging in that session before creating the user mapping.

* **Imported foreign table + local table + `UNION ALL` view**: Imports `public.shipments` into `remote_nador.shipments`, creates local `public.shipments_casa` for `'Casablanca'`, and defines `public.all_shipments` combining both with `UNION ALL`.

| Step / Object | Role / Purpose | Key Detail | 
| ----- | ----- | ----- | 
| `CREATE EXTENSION postgres_fdw` + `CREATE SERVER nador_server` | Register remote PostgreSQL connection target | Points to `192.168.56.12:5432` database `atlas_nador` | 
| `\set HISTFILE /dev/null` + `\prompt` + `CREATE USER MAPPING` | Map `shop_owner` to `fdw_nador` without CLI/history leaks | Avoids typing passwords on command line or saving them in history | 
| `IMPORT FOREIGN SCHEMA public LIMIT TO (shipments) ... INTO remote_nador` | Expose remote `shipments` table locally | Keeps actual data stored on `db-region` in `atlas_nador` | 
| `public.shipments_casa` + `CREATE VIEW public.all_shipments` | Combine Casablanca and Nador shipments | Uses `UNION ALL` and regional reference prefixes (`C-...`, `N-...`) | 
| `EXPLAIN (VERBOSE, COSTS OFF) SELECT ... WHERE amount > 150` | Inspect how FDW plans and pushes down the query | Shows remote SQL sent to `nador_server` | 

On db-primary (psql as postgres, database atlasshop):

```
-- Enable the postgres_fdw extension in atlasshop
CREATE EXTENSION IF NOT EXISTS postgres_fdw;

-- Define foreign server nador_server pointing to db-region's atlas_nador database
CREATE SERVER nador_server FOREIGN DATA WRAPPER postgres_fdw
OPTIONS (host '192.168.56.12',port '5432',dbname 'atlas_nador',sslmode 'require');

-- Allow shop_owner to use the foreign server
GRANT USAGE ON FOREIGN SERVER nador_server TO shop_owner;

-- Create a dedicated schema for imported remote Nador tables owned by shop_owner
CREATE SCHEMA remote_nador AUTHORIZATION shop_owner;

-- Switch to shop_owner for creating user mapping, foreign table, local table, and view
SET ROLE shop_owner;


```

Create a user mapping in an interactive psql session, using a short-lived lab secret. Avoid including it in repo or shell commands. psql `\prompt` echoes input; use a private terminal and avoid transcripts. For this step disable psql history before opening psql (`PSQL_HISTORY=/dev/null sudo` may not preserve the variable; instead set `\set HISTFILE /dev/null` within psql). Chapter 3 slow-statement logging can record DDL containing secrets, so in the same session, as postgres before `SET ROLE shop_owner`, set `SET log_min_duration_statement=-1; SET log_statement='none';` (review other auditing/logging settings too). The mapping password is stored in PostgreSQL catalog options and may appear in backups; protect those and rotate credentials afterward. Do not use production secrets here.

```
-- Disable psql command history file for this interactive session
\set HISTFILE /dev/null

-- Prompt interactively for the temporary FDW password without storing it in a script
\prompt 'Temporary FDW password: ' fdw_password

-- Create user mapping authenticating shop_owner as fdw_nador on nador_server
CREATE USER MAPPING FOR shop_owner SERVER nador_server OPTIONS (user 'fdw_nador',password :'fdw_password');

-- Clear the psql variable from memory once the user mapping is created
\unset fdw_password

-- Import only the remote shipments table into the remote_nador schema
IMPORT FOREIGN SCHEMA public LIMIT TO (shipments) FROM SERVER nador_server INTO remote_nador;

-- Query the remote Nador shipments table through the foreign table
SELECT * FROM remote_nador.shipments;

-- Create the local Casablanca shipments table constrained to city = 'Casablanca'
CREATE TABLE public.shipments_casa (
    shipment_id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    reference text UNIQUE NOT NULL,
    city text NOT NULL CHECK(city='Casablanca'),
    amount numeric(12,2) NOT NULL CHECK(amount>=0)
);

-- Seed sample Casablanca shipment rows
INSERT INTO public.shipments_casa(reference,city,amount) VALUES ('C-001','Casablanca',300),('C-002','Casablanca',150);

-- Create a unified reporting view combining Casablanca and Nador shipments
CREATE VIEW public.all_shipments AS
SELECT reference,city,amount FROM public.shipments_casa
UNION ALL
SELECT reference,city,amount FROM remote_nador.shipments;

-- Aggregate shipment count and revenue (MAD) by city across both sources
SELECT city,count(*) AS shipments,sum(amount) AS revenue_mad FROM public.all_shipments GROUP BY city ORDER BY city;

-- Inspect the execution plan and remote SQL generated by postgres_fdw
EXPLAIN (VERBOSE,COSTS OFF) SELECT * FROM remote_nador.shipments WHERE amount>150;

-- Restore the session role back from shop_owner
RESET ROLE;


```

Expected: Casablanca 2, 450 MAD; Nador 2, 300 MAD. The remote data remains on db-region. EXPLAIN can show remote SQL/predicate pushdown. The view uses UNION ALL (no duplicate elimination); regional reference prefixes provide unique business identifiers even when local IDs collide. The remote role has read-only permissions. If the regional server is down, a federated report may fail rather than produce a complete result; design explicit partial-results semantics or materialized reporting. Do not automatically expose the view to all users. For production, use verify-full with trusted CA configuration, restrict mapping access, and avoid replicating credentials to unintended nodes. This FDW mapping is made on primary for reporting there; no direct remote access from standby is configured.

## 5. Partitioning on one instance and manual sharding

### 5.1 Range partitioning by month

On primary atlasshop, as postgres, create a separate exercise table (not a migration of existing orders):

```
-- Create a range-partitioned parent table keyed on occurred_on (primary key includes partition key)
CREATE TABLE public.events_lab (
    occurred_on date NOT NULL,
    event_id bigint GENERATED BY DEFAULT AS IDENTITY,
    event_type text NOT NULL,
    PRIMARY KEY(occurred_on,event_id)
) PARTITION BY RANGE(occurred_on);

-- Create monthly child partition for December 2026 (upper bound is exclusive)
CREATE TABLE public.events_lab_2026_12 PARTITION OF public.events_lab
FOR VALUES FROM ('2026-12-01') TO ('2027-01-01');

-- Create monthly child partition for January 2027 (upper bound is exclusive)
CREATE TABLE public.events_lab_2027_01 PARTITION OF public.events_lab
FOR VALUES FROM ('2027-01-01') TO ('2027-02-01');

-- Insert sample events for December 2026 and January 2027
INSERT INTO public.events_lab(occurred_on,event_type) VALUES ('2026-12-10','checkout'),('2027-01-02','browse');

-- Show which child partition each row actually resides in via tableoid::regclass
SELECT tableoid::regclass,occurred_on,event_type FROM public.events_lab;

-- Verify partition pruning so only events_lab_2026_12 is scanned for December dates
EXPLAIN (COSTS OFF) SELECT * FROM public.events_lab WHERE occurred_on >= '2026-12-01' AND occurred_on < '2027-01-01';


```

Expected: each row lands in the correct child; plan reads only December partition. Insert a February date to see an intentional error; create future partitions ahead of time or use an explicitly managed default partition. Unique/primary constraints on a partitioned table must include the partition key. Partitioning can improve pruning and lifecycle management but does not distribute CPU across servers.

### 5.2 Regional sharding simulation

The two shipment tables in section 4 are disjoint regional shards managed manually. A write router can map `Casablanca -> primary` and `Nador -> region`. The foreign table is deliberately read-only; a real write router would authenticate to each regional writer using distinct narrowly scoped roles and validate shard keys. Design pseudocode:

```
# Route each shipment write to the regional shard matching its verified city
route_write(shipment):
    shard = lookup_verified_region(shipment.city)
    connect(shard.writer_endpoint, shard.writer_credential)
    execute parameterized INSERT in local transaction
    return globally unique reference

```

Avoid broadcasting writes. For cross-shard workflows (e.g. transfer between warehouses), use idempotency keys, transactional outbox and compensating actions or a purpose-built distributed transaction system; FDW does not guarantee atomic commit across multiple remote servers in the face of failures. For scale-out compare Citus or distributed SQL platforms only after evaluating compatibility, operational needs, distribution-key skew, cross-shard joins and consistency. Installing those systems is outside this core PostgreSQL lab. Replicate each shard separately for availability; monitor and rebalance intentionally. Do not use a simple hash modulo changing shard count without a data migration strategy.

## 6. Redis caching (cache-aside)

AtlasShop's product names and prices are read frequently. A local Redis cache can reduce repeated queries; inventory and checkout decisions must always use authoritative primary data, not cached stock. The example caches public catalog fields, uses TTL 30 seconds and demonstrates explicit invalidation. Even price can be stale; always revalidate price at checkout.

```mermaid
sequenceDiagram
    participant App
    participant Redis
    participant DB as PostgreSQL primary
    App->>Redis: GET atlas:product:1
    alt cache hit
        Redis-->>App: cached product
    else cache miss
        App->>DB: SELECT product
        DB-->>App: product data
        App->>Redis: SETEX key 30 value
    end

```

On db-region (which also acts as the application host for the lab):

```
# Refresh APT package metadata on db-region
sudo apt update

# Install Redis server and Python client libraries for PostgreSQL and Redis
sudo apt install -y redis-server python3-psycopg2 python3-redis

# Enable and start the redis-server service
sudo systemctl enable --now redis-server

# Send a basic PING check to Redis
redis-cli PING

# Verify Redis is listening on loopback port 6379
sudo ss -ltnp | grep 6379


```

Keep Redis bound to loopback (`127.0.0.1` and optionally `::1`), `protected-mode yes`, no UFW port opening for 6379. On a fresh disposable Redis installation configure `/etc/redis/redis.conf` (avoid conflicting duplicate settings):

```
# Bind Redis strictly to loopback interface
bind 127.0.0.1

# Require authentication or loopback protection when not using local sockets
protected-mode yes

# Cap Redis memory usage at 128MB
maxmemory 128mb

# Evict least-recently-used keys across all keys when maxmemory is reached
maxmemory-policy allkeys-lru

# Load user ACL definitions from /etc/redis/users.acl
aclfile /etc/redis/users.acl


```

Create `/etc/redis/users.acl` with root/redis ownership, mode 0640. If an ACL file already exists, preserve other users and review the config rather than replacing it. Generate two independent random passwords (e.g. `openssl rand -hex 32`) privately and enter them via `sudoedit`, not as shell arguments. The `>` prefix configures a plaintext password in the ACL file (file must be protected; production prefer hashed ACL secrets/secret provisioning). Replace both placeholder strings:

```
# Disable the default passwordless user
user default off

# Admin cache user with full key/channel/command access
user cacheadmin on >REPLACE_ADMIN_SECRET ~* &* +@all

# Scoped application user restricted to atlas:product:* keys and basic cache commands
user atlas on >REPLACE_APP_SECRET ~atlas:product:* -@all +get +setex +del +ping


```

```
# Initialize an empty /etc/redis/users.acl file owned by root:redis with mode 0640
sudo install -o root -g redis -m 0640 /dev/null /etc/redis/users.acl

# Edit /etc/redis/users.acl to insert generated secrets
sudoedit /etc/redis/users.acl

# Restart redis-server to apply redis.conf and users.acl changes
sudo systemctl restart redis-server

# Test authenticated admin connection using --askpass
redis-cli --user cacheadmin --askpass PING

# Test scoped atlas user reading product key 1 (returns nil before caching)
redis-cli --user atlas --askpass GET atlas:product:1


```

The `install` command above initializes a new empty file; do it BEFORE editing and only for a new lab ACL file. Expected authenticated PONG and nil for a missing key. An unauthenticated `redis-cli PING` now fails. The atlas role cannot run FLUSHALL or read keys outside its pattern. Keep the cache dedicated; allkeys-lru can evict any key. Redis is not the system of record.

### 6.1 Run the application demo

On db-region, as your regular OS user, create `~/.pgpass` with mode 0600 (`touch ~/.pgpass; chmod 600 ~/.pgpass; nano ~/.pgpass`). Add `192.168.56.10:5432:atlasshop:analyst_login:REPLACE_PASSWORD` with actual analyst password. Use repository script [cache_demo.py](../scripts/cache_demo.py):

```
# Run cache_demo.py for product_id 1 (first run is typically a MISS, second is a HIT)
python3 scripts/cache_demo.py 1


```

Enter the Redis atlas password when prompted. Expected first read MISS (or HIT if already cached), second HIT. Output includes measured elapsed milliseconds and product fields. The program uses parameterized SQL and falls back to PostgreSQL if Redis is temporarily unavailable. TTL and eviction can cause a later MISS. It uses primary, not the replica, for cache fills to avoid amplifying replica lag. In production reuse pooled connections instead of opening a database connection for each miss; timeouts, circuit breakers and load shedding protect the database from cache failures.

### 6.2 Stale-data and invalidation exercise

On db-region, prime the cache as above. On primary, as postgres in psql:

```
-- Update product_id 1 price on the primary database to simulate a catalog price change
UPDATE public.products SET price=55.00,updated_at=now() WHERE product_id=1;


```

Before TTL expires, a cache read may show the old price. After the database commit, invalidate from the application host:

```
# Invalidate cached product_id 1 and fetch fresh data from PostgreSQL (MISS -> HIT)
python3 scripts/cache_demo.py 1 --invalidate


```

Expected: MISS with new price 55.00, then HIT. In a real application commit first, then invalidate affected keys; a database transaction and Redis deletion are not atomic together. Concurrent cache fills may reintroduce stale values; for strict freshness use versioned keys or reliable change/outbox events and TTL, and read primary for critical operations. Cache stampedes require request coalescing or jittered TTLs. Never cache sensitive user data without careful isolation and authorization.

Inspect with admin credentials:

```
# Inspect Redis hit/miss and command statistics
redis-cli --user cacheadmin --askpass INFO stats

# Inspect Redis memory usage and eviction counters
redis-cli --user cacheadmin --askpass INFO memory

# Check remaining TTL (in seconds) for atlas:product:1
redis-cli --user cacheadmin --askpass TTL atlas:product:1


```

Keyspace hits/misses are cumulative and include other activity; measure deltas over controlled requests. Test Redis unavailability by stopping only the disposable Redis service (`sudo systemctl stop redis-server`), rerun the demo with the normal password and expect BYPASS; restart afterward. Do not use `--invalidate` while Redis is down. No database data is lost by cache eviction.

## 7. Compare techniques and run the final project

| Technique | Helps | Trade-off | 
| ----- | ----- | ----- | 
| Query/index tuning | Latency, CPU and disk | Index maintenance/storage | 
| Vertical scaling | Single-node capacity | Finite capacity, downtime/cost | 
| Physical replica | Reads, recovery readiness | Lag, no write scale | 
| Logical replication | Selected datasets | DDL coordination, slots/conflicts | 
| Partitioning | Pruning, maintenance | Partition design/management | 
| Sharding | Regional write/data scale | Routing, cross-shard consistency | 
| FDW federation | Cross-source reporting | Remote latency and failures | 
| Redis cache | Repeated read latency | Staleness and invalidation | 

Final challenge: submit a diagram and runbook for AtlasShop, with (1) secure primary and a verified standby, (2) successful nightly backup and restore evidence, (3) benchmark before/after vertical tuning and a replica read measurement, (4) regional shipment report totaling 750 MAD, (5) Redis MISS/HIT/invalidation and denied unauthorized access, (6) an explanation of why checkout must not use stale replicas or cache, and (7) a recovery and monitoring plan. Record real measurements rather than copying example outcomes.

Cleanup: remove temporary test objects and databases only after preserving evidence. `sudo -u postgres dropdb benchmark_lab` is destructive and replicates to standby; don't run it if another user needs the benchmark. To remove federation, drop the view, remote schema foreign tables, user mapping and server in dependency order (as the owner/admin), revoke and drop the remote login after reviewing dependencies. Remove Redis lab credentials or revert the disposable VM. Drop the logical subscription before stopping its publisher to release slots. Stop unneeded clusters, preserve backups and restore snapshots if repeating the lab.

References: [postgres_fdw](https://www.postgresql.org/docs/16/postgres-fdw.html), [Partitioning](https://www.postgresql.org/docs/16/ddl-partitioning.html), [pgbench](https://www.postgresql.org/docs/16/pgbench.html), [Resource settings](https://www.postgresql.org/docs/16/runtime-config-resource.html), [Redis ACL](https://redis.io/docs/latest/operate/oss_and_stack/management/security/acl/), [Redis eviction](https://redis.io/docs/latest/develop/reference/eviction/).