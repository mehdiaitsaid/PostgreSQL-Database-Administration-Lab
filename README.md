# PostgreSQL Database Administration Lab

A practical course for Ubuntu Server 24.04 LTS and PostgreSQL 16, from the first SQL statement to distributed database design. Each chapter contains a business situation, explanations, commands, expected observations, troubleshooting and exercises.

## 1. Course scenario: AtlasShop

AtlasShop is a fictional Moroccan online retailer operating in Casablanca and Nador. It starts with one database for products, customers and orders. As its business grows, it must automate order processing, restrict employee access, recover from failures, replicate data, scale reads and query regional databases. All data is synthetic; MAD amounts use `numeric`, not floating point.

## 2. Course contents

| Chapter | Topic | Practical outcome |
|---|---|---|
| [01](chapters/01-installation-and-first-database.md) | Installation and first database | Install PostgreSQL, connect with psql, create and query tables |
| [02](chapters/02-mysql-vs-postgresql-sql.md) | MySQL vs PostgreSQL | SQL Syntax and Differences |
| [03](chapters/03-plpgsql-programming.md) | PL/pgSQL | Build blocks, functions, procedures, cursors, triggers and transactions |
| [04](chapters/04-database-security.md) | Security and authorization | Configure roles, permissions, authentication, RLS and auditing |
| [05](chapters/05-backup-recovery-and-health.md) | Backup, recovery and health | Schedule backups, test restoration, inspect integrity and performance, practice PITR |
| [06](chapters/06-clusters-and-replication.md) | Clusters and replication | Manage PostgreSQL instances, physical and logical replicas, and practice failover |
| [07](chapters/07-distributed-databases-and-scaling.md) | Distributed systems and scaling | Scale vertically/horizontally, use FDW, partition data, route reads and cache with Redis |
| [08](chapters/08-final-homework.md) | Final Homework | SSH & PostgreSQL Cluster Telemetry Web App |

## 3. Lab environment

Use disposable VMs on an isolated private network. The addresses below are examples: configure your actual VM addresses first and substitute them consistently (including firewall and PostgreSQL access rules).

| VM | Example IP | Resources (lab starting point) | Purpose |
|---|---|---|---|
| db-primary | 192.168.56.10 | 2 vCPU, 4 GB RAM, 30 GB disk | Main database, port 5432; local practice cluster on 5433 |
| db-replica | 192.168.56.11 | 2 vCPU, 4 GB RAM, 30 GB disk | Physical standby, port 5432; separate logical subscriber on 5434 |
| db-region | 192.168.56.12 | 2 vCPU, 2–4 GB RAM, 25 GB disk | Regional database, port 5432; local Redis/app demo in chapter 6 |

One VM is sufficient for chapters 1–5. Chapters 6–7 assume three VMs (two for chapter 5); take VM snapshots before recovery and failover exercises. Install Ubuntu Server 24.04 LTS on each VM, use an account with sudo, and make sure the hosts can reach each other over the private network. Do not use these exercises on a real production database.

```mermaid
flowchart LR
    App[Application] --> P[Primary PostgreSQL]
    P -->|Physical WAL streaming| R[Read replica]
    P -->|Logical publication| L[Reporting subscriber]
    P -->|FDW regional query| S[Regional PostgreSQL]
    App --> C[Redis cache]
    P --> B[Backup storage]
```

## 4. Prerequisites

Before starting this course and its practical labs, it is recommended to complete the [Ubuntu Server Installation and Security](https://github.com/mehdiaitsaid/web-server-setup) Lab to ensure that your server is properly installed, configured, and secured before deploying PostgreSQL.

### Files supplied

- `scripts/01-schema.sql`, `01-seed.sql`: initial database model and fixtures.
- `scripts/02-plpgsql.sql`: reusable business logic from chapter 2.
- `scripts/backup-atlasshop.sh`: atomic logical backup and checksum, retention and locking.
- `scripts/health.sql`: operational health queries.
- `scripts/cache_demo.py`: cache-aside and invalidation example using psycopg and Redis.

## 5. Learning and assessment

For every chapter, capture command output (without secrets), explain observations, and answer the end-of-chapter challenges. A successful command is not sufficient evidence: demonstrate the expected outcome and at least one negative test. The final project is to submit a secure, recoverable AtlasShop deployment and a runbook documenting recovery time, read replica lag, scaling measurements and limitations.

## 6. Safety and version notes

The course uses Ubuntu's PostgreSQL 16 packages deliberately, not the latest upstream major release. Patch releases may differ. The examples use local peer authentication for administration and SCRAM for network clients. When prompted to choose passwords, generate unique random passwords; never commit them. Local self-signed TLS may encrypt traffic but is not a substitute for verifying server identity with a trusted certificate. Restricted private network demonstrations using `sslmode=require` are labeled; production requires certificate verification, secret management, off-host encrypted backups and monitored failover. Destructive steps are explicitly marked. Snapshots and replicas are not substitutes for independent tested backups.

## 7. References

- [Ubuntu Server – PostgreSQL installation](https://ubuntu.com/server/docs/install-and-configure-postgresql/)
- [PostgreSQL 16 official documentation](https://www.postgresql.org/docs/16/)
- [Ubuntu PostgreSQL packages](https://www.postgresql.org/download/linux/ubuntu/)
- [Redis documentation](https://redis.io/docs/latest/)

**Validation note:** The course is written for PostgreSQL 16 and checked against official documentation. The complete VM-based sequence has not been executed in the authoring environment; students should verify expected outcomes on their lab machines.
