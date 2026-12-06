# Chapter 2 — SQL in MySQL vs PostgreSQL

**PostgreSQL Database Administration Lab · AtlasShop**  
**Level:** Beginner to intermediate · **Target:** PostgreSQL 16 (Ubuntu Server 24.04 LTS) and MySQL 8.0.31+/8.4 LTS (InnoDB)

## 0.1. Introduction

A developer who knows MySQL already knows a large part of PostgreSQL. Both systems implement SQL, so `SELECT`, `INSERT`, `UPDATE`, `DELETE`, joins, constraints, aggregates and transactions are familiar. However, SQL is a standard with different implementations (dialects). A query can work in both databases but produce different results, or it can fail because a function, data type or command is specific to one system.

Imagine that **AtlasShop**, an online retailer operating in Casablanca and Nador, originally used MySQL. Its technical team decides to migrate to PostgreSQL. Before migrating the application, the team must identify which SQL queries can be reused and which must be rewritten. It must also understand differences that affect prices, inventory, reporting, customer searches and data integrity.

This chapter is a practical reference for that transition. It covers the major differences in everyday SQL, not every feature or configuration of either database. Stored functions, procedures, cursors and triggers are introduced briefly at the end; Chapter 02 covers PL/pgSQL in detail. Server installation, users, backups and replication are covered in later chapters.

### Learning objectives

By the end of this chapter, you should be able to:

- Translate common MySQL statements into PostgreSQL statements.
- Create equivalent schemas, tables, constraints and indexes in both systems.
- Understand differences in data types, automatic identifiers, quoting and type conversion.
- Write portable CRUD queries, joins, subqueries, aggregations and window functions.
- Convert MySQL string, date, numeric, conditional and JSON functions.
- Recognize differences that change the results of a query even if the syntax is valid.
- Understand transaction behavior and safely migrate an existing schema and its SQL queries.

### Table of contents

| Section | Topic |
|---|---|
| 0.2–0.3 | Environment, databases, schemas, clients and practice data |
| 0.4–0.6 | SQL syntax, identifiers, data types and constraints |
| 0.7–0.9 | DDL, CRUD, filtering, sorting and pagination |
| 0.10–0.12 | Joins, aggregates, subqueries, CTEs and window functions |
| 0.13–0.16 | String, numeric, date, conditional and JSON functions |
| 0.17–0.20 | Indexes, views, transactions and stored-program overview |
| 0.21–0.24 | Migration, quick reference, exercises and references |

---

## 0.2. Database architecture and client commands

### 0.2.1. What is a schema?

In MySQL, a database and a schema are essentially synonyms. In PostgreSQL, a database contains one or more schemas, each of which can contain tables, views, functions and other objects.

```mermaid
flowchart TB
    subgraph M[MySQL server]
      MD[atlasshop_sql_lab database / schema] --> MT[products, customers, orders]
    end
    subgraph P[PostgreSQL cluster]
      PD[atlasshop_sql_lab database] --> PS[public schema]
      PD --> PR[reporting schema]
      PS --> PT[products, customers, orders]
      PR --> PV[reporting views]
    end
```

A PostgreSQL connection normally accesses only one database. Within that database it can access multiple schemas, subject to privileges. MySQL can reference different databases on the same server in a single query using `database.table`. PostgreSQL uses `schema.table` within the current database; cross-database queries need a mechanism such as `postgres_fdw` or `dblink` (see Chapter 06).

### 0.2.2. Create and select a database

**MySQL — in the `mysql` client:**

```sql
CREATE DATABASE atlasshop_sql_lab CHARACTER SET utf8mb4;
USE atlasshop_sql_lab;
SELECT DATABASE();
```

**PostgreSQL — in `psql`, initially connected to a maintenance database such as `postgres`:**

```sql
CREATE DATABASE atlasshop_sql_lab;
```

```text
\c atlasshop_sql_lab
```

```sql
SELECT current_database(), current_schema();
CREATE SCHEMA reporting;
```

`\c` is a `psql` command, not SQL. In a GUI or application, open a new connection to the desired database instead. PostgreSQL has no SQL `USE database` statement. `SET search_path TO reporting, public;` changes schema lookup within the same database, not the connection's database. For these labs retain the normal `public` schema lookup.

### 0.2.3. Inspect database objects

| Task | MySQL client / SQL | PostgreSQL `psql` |
|---|---|---|
| List databases | `SHOW DATABASES;` | `\l` |
| Select database | `USE atlasshop_sql_lab;` | `\c atlasshop_sql_lab` |
| List tables | `SHOW TABLES;` | `\dt` |
| Describe table | `DESCRIBE products;` | `\d public.products` |
| List schemas | `SHOW SCHEMAS;` (databases) | `\dn` |
| List indexes | `SHOW INDEX FROM products;` | `\di` |
| Show version | `SELECT VERSION();` | `SELECT version();` |
| Current user | `SELECT CURRENT_USER();` | `SELECT current_user;` |
| Exit client | `quit` | `\q` |

MySQL `SHOW` and PostgreSQL backslash commands are not interchangeable. For applications, prefer catalog queries when possible.

**MySQL:**

```sql
SELECT table_name FROM information_schema.tables
WHERE table_schema = DATABASE() AND table_type = 'BASE TABLE';
```

**PostgreSQL:**

```sql
SELECT table_name FROM information_schema.tables
WHERE table_schema = 'public' AND table_type = 'BASE TABLE';
```

### 0.2.4. How to use this chapter

This chapter can be read before installation. To execute the examples, use an existing MySQL 8.0.31+ or 8.4 instance and a PostgreSQL 16 instance (Chapter 01 explains the installation). Use an authorized lab account that can create databases and tables. Do not expose either server to the public Internet.

All experiments use the disposable database `atlasshop_sql_lab`, not the `atlasshop` database of Chapter 01. The table and column names follow the same business model as the main repository. Run only the code for your engine. Read-only examples can be run in any order after loading the sample data. Modification examples are independent demonstrations: roll back where shown, or restore the seed data in a fresh lab database before comparing exact outputs. Do not run intentional error examples in an active transaction without a recovery plan.

Check the session configuration before comparing results:

```sql
-- MySQL
SELECT VERSION(), @@sql_mode, @@session.time_zone, @@collation_connection;
SET time_zone = '+00:00';
```

```sql
-- PostgreSQL
SELECT version();
SHOW TimeZone;
SHOW DateStyle;
SHOW server_encoding;
SET TIME ZONE 'UTC';
```

Use MySQL's normal strict SQL mode and InnoDB. Collations, SQL modes, time zones and version differences can change behavior; do not assume every installation uses identical settings.

---

## 0.3. Create the equivalent practice database

### Business model

- A customer lives in Casablanca or Nador.
- A product has a unique name, price in MAD and stock quantity.
- A customer can place several orders.
- An order has one or more items, and a product may appear in many orders.

```mermaid
erDiagram
    CUSTOMERS ||--o{ ORDERS : places
    ORDERS ||--o{ ORDER_ITEMS : contains
    PRODUCTS ||--o{ ORDER_ITEMS : referenced_by
```

### 0.3.1. MySQL schema

```sql
CREATE TABLE products (
    product_id BIGINT AUTO_INCREMENT PRIMARY KEY,
    name VARCHAR(200) NOT NULL UNIQUE,
    price DECIMAL(12,2) NOT NULL CHECK (price >= 0),
    stock INT NOT NULL DEFAULT 0 CHECK (stock >= 0),
    updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE customers (
    customer_id BIGINT AUTO_INCREMENT PRIMARY KEY,
    full_name VARCHAR(200) NOT NULL,
    email VARCHAR(255) NOT NULL UNIQUE,
    city VARCHAR(50) NOT NULL CHECK (city IN ('Casablanca','Nador'))
) ENGINE=InnoDB;

CREATE TABLE orders (
    order_id BIGINT AUTO_INCREMENT PRIMARY KEY,
    customer_id BIGINT NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending','paid','cancelled')),
    created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT orders_customer_fk FOREIGN KEY (customer_id)
        REFERENCES customers(customer_id)
) ENGINE=InnoDB;

CREATE TABLE order_items (
    order_id BIGINT NOT NULL,
    product_id BIGINT NOT NULL,
    quantity INT NOT NULL CHECK (quantity > 0),
    unit_price DECIMAL(12,2) NOT NULL CHECK (unit_price >= 0),
    PRIMARY KEY (order_id, product_id),
    FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE CASCADE,
    FOREIGN KEY (product_id) REFERENCES products(product_id)
) ENGINE=InnoDB;
```

### 0.3.2. PostgreSQL schema

```sql
CREATE TABLE products (
    product_id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    name VARCHAR(200) NOT NULL UNIQUE,
    price NUMERIC(12,2) NOT NULL CHECK (price >= 0),
    stock INTEGER NOT NULL DEFAULT 0 CHECK (stock >= 0),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE customers (
    customer_id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    full_name VARCHAR(200) NOT NULL,
    email VARCHAR(255) NOT NULL UNIQUE,
    city VARCHAR(50) NOT NULL CHECK (city IN ('Casablanca','Nador'))
);

CREATE TABLE orders (
    order_id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    customer_id BIGINT NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending','paid','cancelled')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT orders_customer_fk FOREIGN KEY (customer_id)
        REFERENCES customers(customer_id)
);

CREATE TABLE order_items (
    order_id BIGINT REFERENCES orders(order_id) ON DELETE CASCADE,
    product_id BIGINT REFERENCES products(product_id),
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    unit_price NUMERIC(12,2) NOT NULL CHECK (unit_price >= 0),
    PRIMARY KEY (order_id, product_id)
);

CREATE INDEX orders_customer_idx ON orders(customer_id);
CREATE INDEX order_items_product_idx ON order_items(product_id);
```

The composite primary key makes both `order_id` and `product_id` non-null. PostgreSQL does not require an `ENGINE` declaration. Unlike InnoDB, it does not automatically create indexes on referencing foreign-key columns. The two explicit indexes help joins and checks when referenced rows are modified or deleted. The primary-key index of `order_items` already begins with `order_id`.

### 0.3.3. Insert sample data — same SQL on both systems

Execute once against fresh tables with default identity settings. These IDs are generated starting from 1 in this fresh lab; never assume this in a production database.

```sql
INSERT INTO products (name, price, stock) VALUES
('USB-C Cable', 49.90, 100),
('Keyboard', 299.00, 20),
('Monitor', 1499.00, 10);

INSERT INTO customers (full_name, email, city) VALUES
('Sample Customer A', 'a@example.invalid', 'Casablanca'),
('Sample Customer B', 'b@example.invalid', 'Nador'),
('Sample Customer C', 'c@example.invalid', 'Nador');

INSERT INTO orders (customer_id, status, created_at) VALUES
(1, 'paid', '2026-01-10 10:00:00'),
(2, 'pending', '2026-01-11 11:30:00'),
(1, 'paid', '2026-02-01 09:00:00');

INSERT INTO order_items (order_id, product_id, quantity, unit_price) VALUES
(1, 1, 2, 49.90),
(1, 2, 1, 299.00),
(2, 3, 1, 1499.00),
(3, 1, 3, 49.90);
```

```sql
SELECT product_id, name, price, stock FROM products ORDER BY product_id;
```

Expected initial result:

| product_id | name | price | stock |
|---:|---|---:|---:|
| 1 | USB-C Cable | 49.90 | 100 |
| 2 | Keyboard | 299.00 | 20 |
| 3 | Monitor | 1499.00 | 10 |

The orders are historical fixtures; inserting them does not reduce stock automatically. That business rule is implemented later in Chapter 02.

---

## 0.4. Basic syntax, names and quoting

| Concept | MySQL | PostgreSQL |
|---|---|---|
| String literal | `'Keyboard'` | `'Keyboard'` |
| Quoted identifier | `` `Order` `` | `"Order"` |
| End statement | `;` | `;` |
| Line comment | `-- comment` (space after `--`) or `# comment` | `-- comment` |
| Block comment | `/* comment */` | `/* comment */` |
| Concatenation | `CONCAT(a,b)` | `CONCAT(a,b)` or `a \|\| b` |
| Case of unquoted identifiers | Depends on object and server settings | Folded to lowercase |

### Identifiers and reserved words

**MySQL:**

```sql
SELECT `name` FROM `products`;
```

**PostgreSQL:**

```sql
SELECT "name" FROM "products";
```

Prefer lowercase `snake_case` names and avoid reserved words, so quoting is unnecessary in both engines. PostgreSQL `CREATE TABLE Customer (...)` creates a table named `customer`; `CREATE TABLE "Customer" (...)` creates a case-sensitive name that must be quoted when referenced. MySQL's table-name case behavior depends on `lower_case_table_names` and platform. MySQL double quotes usually delimit strings unless `ANSI_QUOTES` is enabled. PostgreSQL double quotes delimit identifiers, not strings.

Escape an apostrophe portably by doubling it:

```sql
SELECT 'Customer''s order' AS message;
```

Use parameters in application queries rather than escaping untrusted input manually. PostgreSQL drivers commonly use `$1` or their own placeholders; MySQL prepared statements use `?`. Check the driver API rather than constructing SQL with string concatenation.

---

## 0.5. Data types and automatic IDs

| MySQL type | PostgreSQL equivalent / alternative | Important difference |
|---|---|---|
| `TINYINT` | `SMALLINT` + `CHECK` if range matters | PostgreSQL has no tiny integer type |
| `SMALLINT`, `INT`, `BIGINT` | `SMALLINT`, `INTEGER`, `BIGINT` | Signed integer types available in both |
| `INT UNSIGNED` | `BIGINT CHECK (value BETWEEN 0 AND 4294967295)` | PostgreSQL has no unsigned integer types |
| `BIGINT UNSIGNED` | `NUMERIC(20,0)` + range check | Signed bigint cannot store all unsigned values |
| `DECIMAL(p,s)` | `NUMERIC(p,s)` or `DECIMAL(p,s)` | Exact decimal, suitable for money |
| `FLOAT`, `DOUBLE` | `REAL`, `DOUBLE PRECISION` | Approximate; avoid for money |
| `CHAR(n)`, `VARCHAR(n)` | `CHAR(n)`, `VARCHAR(n)` | Collations and length limits differ |
| `TEXT`, `MEDIUMTEXT`, `LONGTEXT` | `TEXT` | Different storage and maximum lengths |
| `BOOLEAN`, `BOOL` | `BOOLEAN` | MySQL aliases for `TINYINT(1)`; PG has native boolean |
| `DATE` | `DATE` | Zero dates not accepted by PG |
| `DATETIME` | `TIMESTAMP WITHOUT TIME ZONE` | Wall-clock date/time, no automatic zone conversion |
| `TIMESTAMP` | Often `TIMESTAMP WITH TIME ZONE` (`TIMESTAMPTZ`) | Similar instant semantics, but different ranges and defaults |
| `TIME` | `TIME` or `INTERVAL` | MySQL TIME can store durations; PG TIME is time of day |
| `YEAR` | `SMALLINT` + `CHECK` | No PostgreSQL YEAR type |
| `BLOB`, `VARBINARY` | `BYTEA` | Binary data |
| `JSON` | `JSON` or `JSONB` | Different storage and operators |
| `ENUM(...)` | `CREATE TYPE ... AS ENUM` or `TEXT` + `CHECK` | PG enum is a separate schema object |
| `SET(...)` | Array or junction table | No direct MySQL SET equivalent |
| UUID stored as `CHAR(36)`/`BINARY(16)` | `UUID` | Native PostgreSQL type |

### 0.5.1. AUTO_INCREMENT vs identity

**MySQL:**

```sql
CREATE TABLE suppliers (
    supplier_id BIGINT AUTO_INCREMENT PRIMARY KEY,
    name VARCHAR(150) NOT NULL
);
```

**PostgreSQL (recommended for new schemas):**

```sql
CREATE TABLE suppliers (
    supplier_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name VARCHAR(150) NOT NULL
);
```

PostgreSQL also supports `GENERATED BY DEFAULT AS IDENTITY`, which permits explicitly provided IDs, and older `SERIAL`/`BIGSERIAL` pseudo-types. Identity syntax is preferred for new PostgreSQL designs; a primary key or unique constraint is still necessary to enforce uniqueness. Neither engine guarantees a gap-free ID sequence. Do not use auto-generated IDs to count rows or implement legally gapless invoice numbering.

```sql
-- PostgreSQL: obtain a UUID without a separate extension in version 16
SELECT gen_random_uuid();
-- MySQL: obtain a UUID string
SELECT UUID();
```

The generation algorithms and storage types differ; preserve IDs when migrating.

### 0.5.2. Boolean values

```sql
-- MySQL: TRUE and FALSE are numeric aliases
SELECT TRUE, FALSE, 2 IS TRUE;
-- Expected: 1, 0, 1
```

```sql
-- PostgreSQL: native booleans
SELECT TRUE, FALSE, TRUE IS TRUE;
-- psql commonly displays t, f, t
-- SELECT 2 IS TRUE;  -- ERROR: integer is not boolean
```

For a MySQL `BOOLEAN` column, add a check constraint restricting values to 0 and 1 when necessary. In PostgreSQL write `WHERE active = TRUE` or simply `WHERE active`; do not compare a native boolean column to the integer `1`.

### 0.5.3. ENUM and money

```sql
-- MySQL
CREATE TABLE shipment_demo (
    status ENUM('pending','sent','delivered') NOT NULL,
    fee DECIMAL(12,2) NOT NULL CHECK (fee >= 0)
);
```

```sql
-- PostgreSQL
CREATE TYPE shipment_status AS ENUM ('pending','sent','delivered');
CREATE TABLE shipment_demo (
    status shipment_status NOT NULL,
    fee NUMERIC(12,2) NOT NULL CHECK (fee >= 0)
);
```

A `VARCHAR` or `TEXT` column with a `CHECK (status IN (...))` is often easier to migrate and change. For AtlasShop prices, choose exact decimals instead of approximate floating point and store the currency separately if supporting multiple currencies.

---

## 0.6. Constraints, defaults and foreign keys

`PRIMARY KEY`, `FOREIGN KEY`, `UNIQUE`, `NOT NULL`, `DEFAULT` and `CHECK` are common to both engines. Modern MySQL enforces `CHECK` constraints (since 8.0.16); older MySQL versions may have parsed but ignored them.

```sql
-- Both: intentional error, run separately
INSERT INTO products (name, price, stock) VALUES ('Invalid product', -10, 5);
```

Both lab engines should reject this row. A `CHECK` alone normally accepts `NULL` if its expression is unknown, so combine it with `NOT NULL` when required.

### Unique values and NULL

Both engines allow multiple NULLs under a normal unique constraint. PostgreSQL 15+ additionally supports `UNIQUE NULLS NOT DISTINCT` to treat NULLs as equal for uniqueness:

```sql
-- PostgreSQL only: at most one missing external reference
CREATE TABLE unique_demo (
    external_reference TEXT UNIQUE NULLS NOT DISTINCT
);
```

MySQL has no directly equivalent constraint syntax. Model the business rule with a non-null value or a suitable generated-column unique index designed for the allowed domain.

### Deferrable constraints

PostgreSQL can defer certain constraints, including foreign keys and unique constraints, until transaction commit. MySQL InnoDB foreign keys are checked immediately.

```sql
-- PostgreSQL only: demonstrate importing child and parent out of order
CREATE TABLE import_parent (id INTEGER PRIMARY KEY);
CREATE TABLE import_child (
    id INTEGER PRIMARY KEY,
    parent_id INTEGER REFERENCES import_parent(id)
        DEFERRABLE INITIALLY DEFERRED
);
BEGIN;
INSERT INTO import_child VALUES (1, 42);
INSERT INTO import_parent VALUES (42);
COMMIT;
```

In MySQL, insert parents first. Do not routinely disable foreign-key checks to bypass integrity rules: re-enabling MySQL foreign-key checks does not retroactively validate all imported rows.

### Automatically updated timestamps

```sql
-- MySQL
CREATE TABLE timestamp_demo (
    id INT PRIMARY KEY,
    value_text VARCHAR(100),
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP
);
```

```sql
-- PostgreSQL: no column-level ON UPDATE CURRENT_TIMESTAMP syntax
CREATE TABLE timestamp_demo (
    id INT PRIMARY KEY,
    value_text VARCHAR(100),
    updated_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP
);
UPDATE timestamp_demo SET value_text = 'changed', updated_at = CURRENT_TIMESTAMP
WHERE id = 1;
```

For automatic updating in PostgreSQL, define a `BEFORE UPDATE` trigger (Chapter 02). A default applies on insertion, not automatically on later updates.

---

## 0.7. DDL — create, alter, truncate and drop

DDL (Data Definition Language) changes the structure of a database.

| Operation | MySQL | PostgreSQL |
|---|---|---|
| Add column | `ALTER TABLE t ADD COLUMN x INT;` | Same |
| Drop column | `ALTER TABLE t DROP COLUMN x;` | Same |
| Rename column | `ALTER TABLE t RENAME COLUMN x TO y;` | Same on target versions |
| Rename table | `RENAME TABLE t TO t2;` | `ALTER TABLE t RENAME TO t2;` |
| Change column type | `ALTER TABLE t MODIFY COLUMN x BIGINT;` | `ALTER TABLE t ALTER COLUMN x TYPE BIGINT;` |
| Set default | `ALTER TABLE t ALTER COLUMN x SET DEFAULT 0;` | Same |
| Drop default | `ALTER TABLE t ALTER COLUMN x DROP DEFAULT;` | Same |
| Delete table | `DROP TABLE IF EXISTS t;` | Same |
| Empty table | `TRUNCATE TABLE t;` | Same, different transaction/identity behavior |

Use a disposable table for the following examples:

```sql
-- Both
CREATE TABLE ddl_demo (id INT PRIMARY KEY, label VARCHAR(100));
ALTER TABLE ddl_demo ADD COLUMN quantity INT DEFAULT 0;
```

```sql
-- MySQL: repeat desired attributes when using MODIFY
ALTER TABLE ddl_demo MODIFY COLUMN quantity BIGINT NOT NULL DEFAULT 0;
```

```sql
-- PostgreSQL: type and constraint are distinct operations
ALTER TABLE ddl_demo ALTER COLUMN quantity TYPE BIGINT;
ALTER TABLE ddl_demo ALTER COLUMN quantity SET NOT NULL;
```

PostgreSQL `USING` explicitly controls conversion when changing an incompatible type:

```sql
-- PostgreSQL only
ALTER TABLE ddl_demo ADD COLUMN legacy_code TEXT;
ALTER TABLE ddl_demo ALTER COLUMN legacy_code TYPE INTEGER
    USING legacy_code::INTEGER;
```

This fails if non-null values are not valid integers. Inspect and clean them first. MySQL `MODIFY COLUMN` conversion behavior depends on type and SQL mode; never rely on silent conversion.

### Copy a table structure

```sql
-- MySQL
CREATE TABLE products_copy LIKE products;
```

```sql
-- PostgreSQL
CREATE TABLE products_copy (LIKE products INCLUDING ALL);
```

Both create an empty table, not a full backup; not every dependency, trigger, permission or foreign key is cloned. PostgreSQL `INCLUDING IDENTITY` (included by `INCLUDING ALL`) creates a new sequence for copied identity columns.

### TRUNCATE and identity reset

```sql
-- MySQL: on a disposable, unreferenced copy
TRUNCATE TABLE products_copy;
```

```sql
-- PostgreSQL
TRUNCATE TABLE products_copy;                  -- keeps identity by default
TRUNCATE TABLE products_copy RESTART IDENTITY; -- resets owned sequences
```

MySQL `TRUNCATE` normally resets AUTO_INCREMENT and implicitly commits; PostgreSQL can roll back `TRUNCATE` and optionally reset identity sequences. Referenced tables have additional foreign-key restrictions; do not use `CASCADE` without inspecting its impact.

---

## 0.8. DML — insert, update, delete and upsert

### 0.8.1. Basic CRUD: mostly identical

```sql
-- Both engines: run as a single lab transaction, then roll back
START TRANSACTION;
INSERT INTO products (name, price, stock) VALUES ('Mouse', 99.90, 40);
SELECT name, price FROM products WHERE name = 'Mouse';
UPDATE products SET stock = stock + 5 WHERE name = 'Mouse';
DELETE FROM products WHERE name = 'Mouse';
ROLLBACK;
```

The rows are restored, but generated IDs may have been consumed. Always use a `WHERE` clause for targeted updates/deletes and preview the target rows with `SELECT` first.

### 0.8.2. Return the generated ID or affected rows

```sql
-- MySQL: same session/connection, single inserted row
START TRANSACTION;
INSERT INTO products (name, price, stock) VALUES ('Mouse', 99.90, 40);
SELECT LAST_INSERT_ID() AS new_id;
ROLLBACK;
```

```sql
-- PostgreSQL
BEGIN;
INSERT INTO products (name, price, stock) VALUES ('Mouse', 99.90, 40)
RETURNING product_id, name, stock;
UPDATE products SET stock = stock + 5 WHERE name = 'Mouse'
RETURNING product_id, stock;
DELETE FROM products WHERE name = 'Mouse' RETURNING product_id, name;
ROLLBACK;
```

PostgreSQL `RETURNING` works with multi-row INSERT, UPDATE and DELETE. MySQL 8.0/8.4 does not have a general equivalent; use the driver's generated-key API, `LAST_INSERT_ID()` for a generated identifier (first generated ID for a multi-row insert), or suitable SELECT queries in the same transaction. Do not use `SELECT MAX(id)` to identify your inserted row in concurrent applications.

### 0.8.3. Upsert: insert or update on a duplicate key

**Situation:** A supplier sends an updated keyboard price and stock quantity. Insert it if absent; otherwise update the existing product.

```sql
-- MySQL 8.0.19+ / 8.4: row alias (instead of deprecated VALUES(column))
START TRANSACTION;
INSERT INTO products (name, price, stock) VALUES ('Keyboard', 279.00, 35) AS incoming
ON DUPLICATE KEY UPDATE price = incoming.price, stock = incoming.stock;
SELECT name, price, stock FROM products WHERE name = 'Keyboard';
ROLLBACK;
```

```sql
-- PostgreSQL
BEGIN;
INSERT INTO products (name, price, stock) VALUES ('Keyboard', 279.00, 35)
ON CONFLICT (name) DO UPDATE
SET price = EXCLUDED.price, stock = EXCLUDED.stock
RETURNING name, price, stock;
ROLLBACK;
```

Expected: one keyboard row with price `279.00` and stock `35` before rollback. MySQL reacts to a primary-key or unique-key conflict; PostgreSQL's update form specifies the conflict target (here the unique `name`). In both engines, avoid ambiguous multiple unique-key conflicts. Neither syntax is a universal way to ignore all errors.

```sql
-- MySQL: INSERT IGNORE can also downgrade some other errors to warnings
INSERT IGNORE INTO products(name, price, stock) VALUES ('Keyboard', 299, 20);
SHOW WARNINGS;
```

```sql
-- PostgreSQL: ignore specifically a duplicate product name
INSERT INTO products(name, price, stock) VALUES ('Keyboard', 299, 20)
ON CONFLICT (name) DO NOTHING;
```

MySQL `REPLACE INTO` is not a normal update: on duplicate key it can delete existing rows and insert a replacement, affecting foreign keys, triggers and identifiers. Prefer a proper upsert if the intended behavior is to update the same logical row.

### 0.8.4. Update using another table

**Situation:** Cancel the pending orders of customers in Nador.

```sql
-- MySQL
START TRANSACTION;
UPDATE orders o JOIN customers c ON c.customer_id = o.customer_id
SET o.status = 'cancelled'
WHERE c.city = 'Nador' AND o.status = 'pending';
ROLLBACK;
```

```sql
-- PostgreSQL
BEGIN;
UPDATE orders AS o SET status = 'cancelled'
FROM customers AS c
WHERE c.customer_id = o.customer_id
  AND c.city = 'Nador' AND o.status = 'pending';
ROLLBACK;
```

PostgreSQL does not allow qualifying the target column with `o.` on the left of `SET`. Ensure each target row matches at most one source row, otherwise the source values used can be unpredictable. Here the customer's primary key guarantees one match.

### 0.8.5. Delete using another table

```sql
-- MySQL
START TRANSACTION;
DELETE o FROM orders AS o JOIN customers AS c ON c.customer_id = o.customer_id
WHERE c.city = 'Nador' AND o.status = 'pending';
ROLLBACK;
```

```sql
-- PostgreSQL
BEGIN;
DELETE FROM orders AS o USING customers AS c
WHERE c.customer_id = o.customer_id
  AND c.city = 'Nador' AND o.status = 'pending';
ROLLBACK;
```

The child order items are also deleted inside the transaction because their foreign key has `ON DELETE CASCADE`. Rollback restores both. A portable alternative is `DELETE FROM orders WHERE customer_id IN (SELECT customer_id FROM customers WHERE city = 'Nador') AND status = 'pending';`.

### 0.8.6. UPDATE / DELETE with LIMIT

MySQL allows `ORDER BY ... LIMIT` on single-table UPDATE and DELETE; PostgreSQL 16 does not. Select target IDs in a subquery or CTE instead.

```sql
-- MySQL
START TRANSACTION;
UPDATE products SET price = price * 0.90 ORDER BY product_id LIMIT 1;
ROLLBACK;
```

```sql
-- PostgreSQL
BEGIN;
WITH targets AS (SELECT product_id FROM products ORDER BY product_id LIMIT 1)
UPDATE products SET price = price * 0.90
WHERE product_id IN (SELECT product_id FROM targets);
ROLLBACK;
```

For concurrent worker queues, design row locking explicitly rather than relying on this simple selection pattern.

---

## 0.9. SELECT, filters, sorting and pagination

### 0.9.1. Same syntax: everyday filtering

```sql
-- Both
SELECT name, price, stock
FROM products
WHERE price BETWEEN 40 AND 500 AND stock > 0
ORDER BY price ASC;
```

Expected: USB-C Cable and Keyboard. `IN`, `BETWEEN`, `AND`, `OR`, `NOT`, `IS NULL`, `IS NOT NULL`, `DISTINCT` and `CASE` are shared.

### 0.9.2. Case-insensitive search

```sql
-- MySQL: often case-insensitive with the default _ci collation
SELECT name FROM products WHERE name LIKE '%keyboard%';
```

```sql
-- PostgreSQL: ILIKE is the case-insensitive pattern operator
SELECT name FROM products WHERE name ILIKE '%keyboard%';
```

A common portable alternative is `WHERE LOWER(name) LIKE LOWER('%keyboard%')`. Exact case/accent behavior depends on collation and locale; an expression index or search-specific index may be required for performance. PostgreSQL ordinary `LIKE` under typical deterministic collations is case-sensitive. MySQL case-sensitive collations behave differently from default `_ci` collations.

This matters for unique email/name constraints too. If a business requires case-insensitive email uniqueness, normalize addresses according to its explicit policy and enforce that policy with an appropriate unique index; do not assume the same behavior after migration.

### 0.9.3. Regular expressions

```sql
-- MySQL
SELECT name FROM products WHERE REGEXP_LIKE(name, '^USB', 'c');
-- PostgreSQL
SELECT name FROM products WHERE name ~ '^USB';
```

Expected: USB-C Cable. PostgreSQL `~*` is case-insensitive and `!~` negates a match; MySQL `REGEXP_LIKE` supports match flags. Regex engines differ, so test complex patterns rather than blindly converting them.

### 0.9.4. Pagination

```sql
-- MySQL shorthand: offset 1, count 2
SELECT name FROM products ORDER BY product_id LIMIT 1, 2;
```

```sql
-- Both engines: preferred portable form
SELECT name FROM products ORDER BY product_id LIMIT 2 OFFSET 1;
```

Expected: Keyboard and Monitor. PostgreSQL also supports `OFFSET ... FETCH FIRST ... ROWS ONLY`. Always define a stable ordering with a unique tie-breaker. For large tables, keyset pagination is often more efficient:

```sql
-- Both
SELECT product_id, name FROM products
WHERE product_id > 1 ORDER BY product_id LIMIT 2;
```

### 0.9.5. NULL ordering and NULL comparison

By default, MySQL sorts NULLs first for ascending order and last for descending order. PostgreSQL does the opposite. Make the desired behavior explicit:

```sql
-- PostgreSQL
SELECT product_id, name FROM products ORDER BY price ASC NULLS LAST, product_id;
-- MySQL (also works in PostgreSQL)
SELECT product_id, name FROM products ORDER BY (price IS NULL), price ASC, product_id;
```

The sample price is non-null; with nullable fields, the difference becomes visible. Test comparison of NULL values:

```sql
-- Both: result is NULL (unknown), not TRUE
SELECT NULL = NULL;
-- MySQL: null-safe equality
SELECT NULL <=> NULL; -- 1
-- PostgreSQL: null-safe equality
SELECT NULL IS NOT DISTINCT FROM NULL; -- true
```

Use `IS NULL` instead of `= NULL`. Be careful with `NOT IN` when a subquery can return NULL: `NOT EXISTS` is often a safer choice for anti-joins.

---
## 0.10. Joins and set operations

### 0.10.1. INNER, LEFT, RIGHT and CROSS JOIN

These joins use the same syntax in both databases. For example, AtlasShop needs all customers, including customers who have never ordered:

```sql
-- Both engines
SELECT c.full_name, o.order_id, o.status
FROM customers AS c
LEFT JOIN orders AS o ON c.customer_id = o.customer_id
ORDER BY c.customer_id, o.order_id;
```

| full_name | order_id | status |
|---|---:|---|
| Sample Customer A | 1 | paid |
| Sample Customer A | 3 | paid |
| Sample Customer B | 2 | pending |
| Sample Customer C | NULL | NULL |

- `INNER JOIN`: only matching rows from both tables.
- `LEFT JOIN`: every left-side row, with NULLs for missing right-side matches.
- `RIGHT JOIN`: every right-side row, with NULLs for missing left-side matches.
- `CROSS JOIN`: all combinations; with 3 customers and 3 products, 9 rows.

### 0.10.2. FULL OUTER JOIN

**Situation:** Match expected supplier inventory with actual warehouse inventory, keeping unmatched items from either side.

```sql
-- Both: setup once
CREATE TABLE expected_stock (sku VARCHAR(20) PRIMARY KEY, quantity INT);
CREATE TABLE actual_stock (sku VARCHAR(20) PRIMARY KEY, quantity INT);
INSERT INTO expected_stock VALUES ('A', 10), ('B', 20);
INSERT INTO actual_stock VALUES ('B', 18), ('C', 5);
```

```sql
-- PostgreSQL: native FULL OUTER JOIN
SELECT COALESCE(e.sku, a.sku) AS sku,
       e.quantity AS expected_qty, a.quantity AS actual_qty
FROM expected_stock e FULL OUTER JOIN actual_stock a ON e.sku = a.sku
ORDER BY sku;
```

```sql
-- MySQL: emulate using LEFT JOIN + unmatched rows from the other side
SELECT e.sku AS sku, e.quantity AS expected_qty, a.quantity AS actual_qty
FROM expected_stock e LEFT JOIN actual_stock a ON e.sku = a.sku
UNION ALL
SELECT a.sku, e.quantity, a.quantity
FROM actual_stock a LEFT JOIN expected_stock e ON e.sku = a.sku
WHERE e.sku IS NULL
ORDER BY sku;
```

| sku | expected_qty | actual_qty |
|---|---:|---:|
| A | 10 | NULL |
| B | 20 | 18 |
| C | NULL | 5 |

The anti-match condition uses a non-null primary key. `UNION ALL` preserves duplicates that might legitimately arise in other full-join examples; plain `UNION` can accidentally remove them.

### 0.10.3. UNION, INTERSECT and EXCEPT

All three are supported by PostgreSQL 16 and MySQL 8.0.31+/8.4. Older MySQL versions lack native INTERSECT and EXCEPT. `UNION` removes duplicates; `UNION ALL` preserves them. The queries must have the same number of columns and compatible types.

```sql
-- Both: SKUs found in both sources (B)
SELECT sku FROM expected_stock INTERSECT SELECT sku FROM actual_stock;
-- Both: expected SKUs not found in the warehouse (A)
SELECT sku FROM expected_stock EXCEPT SELECT sku FROM actual_stock;
```

### 0.10.4. LATERAL subqueries

Both target engines support lateral derived tables. A lateral subquery can refer to a preceding table in the FROM list. Example: latest order per customer, even when a customer has no orders.

```sql
-- Both engines
SELECT c.full_name, latest.order_id, latest.status
FROM customers c
LEFT JOIN LATERAL (
    SELECT o.order_id, o.status
    FROM orders o WHERE o.customer_id = c.customer_id
    ORDER BY o.created_at DESC, o.order_id DESC LIMIT 1
) AS latest ON TRUE
ORDER BY c.customer_id;
```

Expected order IDs: 3, 2, NULL. MySQL supports explicit LATERAL derived tables from 8.0.14, with restrictions; PostgreSQL has additional lateral use cases with table functions.

---

## 0.11. GROUP BY, aggregation and reporting

### 0.11.1. Standard aggregate functions

```sql
-- Both: revenue represented by paid order items
SELECT COUNT(DISTINCT o.order_id) AS paid_orders,
       SUM(i.quantity * i.unit_price) AS revenue_mad
FROM orders o JOIN order_items i ON i.order_id = o.order_id
WHERE o.status = 'paid';
```

Expected: `2` orders and `548.50 MAD` (398.80 + 149.70). `COUNT`, `SUM`, `AVG`, `MIN`, `MAX` and `HAVING` are shared. `COUNT(*)` counts rows; `COUNT(column)` counts non-null values. Most aggregates return NULL for an empty input, except COUNT, which returns zero.

### 0.11.2. GROUP BY rules

```sql
-- Both: reliable query
SELECT city, COUNT(*) AS customer_count
FROM customers GROUP BY city ORDER BY city;
```

Expected: Casablanca 1; Nador 2.

```sql
-- Intentional error in PostgreSQL and default MySQL ONLY_FULL_GROUP_BY mode
SELECT city, full_name, COUNT(*) FROM customers GROUP BY city;
```

A city can contain multiple names, so the result has no single justified `full_name`. With permissive MySQL settings this query might return an arbitrary value. Both modern engines allow certain ungrouped columns that are functionally dependent on grouping columns; the detection rules differ. To write portable queries, explicitly group every non-aggregated selected expression when practical.

### 0.11.3. HAVING and aliases

```sql
-- MySQL: permits the aggregate alias in HAVING
SELECT city, COUNT(*) AS n FROM customers GROUP BY city HAVING n > 1;
```

```sql
-- PostgreSQL and MySQL: portable
SELECT city, COUNT(*) AS n FROM customers GROUP BY city HAVING COUNT(*) > 1;
```

Expected: Nador, 2. PostgreSQL allows output aliases in ORDER BY and GROUP BY in certain contexts, but not in WHERE or HAVING. Avoid relying on ambiguous alias names.

### 0.11.4. GROUP_CONCAT vs STRING_AGG

**Situation:** List product names for each order.

```sql
-- MySQL
SELECT i.order_id, GROUP_CONCAT(p.name ORDER BY p.name SEPARATOR ', ') AS items
FROM order_items i JOIN products p ON p.product_id = i.product_id
GROUP BY i.order_id ORDER BY i.order_id;
```

```sql
-- PostgreSQL
SELECT i.order_id, STRING_AGG(p.name, ', ' ORDER BY p.name) AS items
FROM order_items i JOIN products p ON p.product_id = i.product_id
GROUP BY i.order_id ORDER BY i.order_id;
```

Expected order 1: `Keyboard, USB-C Cable`; order 2: `Monitor`; order 3: `USB-C Cable`. MySQL GROUP_CONCAT has a configurable maximum length (`group_concat_max_len`); PostgreSQL STRING_AGG has different resource and result-size limits. Specify ordering inside the aggregate if the result order matters.

### 0.11.5. Conditional aggregates

```sql
-- MySQL and PostgreSQL: portable CASE
SELECT SUM(CASE WHEN status = 'paid' THEN 1 ELSE 0 END) AS paid_count,
       SUM(CASE WHEN status = 'pending' THEN 1 ELSE 0 END) AS pending_count
FROM orders;
```

```sql
-- PostgreSQL: aggregate FILTER syntax
SELECT COUNT(*) FILTER (WHERE status = 'paid') AS paid_count,
       COUNT(*) FILTER (WHERE status = 'pending') AS pending_count
FROM orders;
```

Expected: 2 paid, 1 pending. MySQL lacks FILTER on aggregates; use CASE. The portable SUM expression returns NULL if the table is empty, so use `COALESCE` if you require zero, or use `COUNT(CASE WHEN ... THEN 1 END)`.

### 0.11.6. ROLLUP and grouping sets

```sql
-- MySQL
SELECT city, COUNT(*) AS n FROM customers GROUP BY city WITH ROLLUP;
```

```sql
-- PostgreSQL
SELECT city, COUNT(*) AS n FROM customers GROUP BY ROLLUP(city);
```

Both produce one row per city and a grand total of 3 with a NULL grouping value. PostgreSQL also supports `CUBE` and `GROUPING SETS` for more flexible subtotal reports. `GROUPING(city)` helps distinguish a generated subtotal NULL from an actual NULL in both target engines.

---

## 0.12. Subqueries, CTEs and window functions

### 0.12.1. Subqueries and EXISTS (same syntax)

```sql
-- Both: customers who have never placed an order
SELECT c.full_name FROM customers c
WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.customer_id = c.customer_id);
```

Expected: Sample Customer C.

### 0.12.2. Common table expressions (CTEs)

Both engines support `WITH` and `WITH RECURSIVE` on the target versions.

```sql
-- Both: name customers who have spent more than 300 MAD
WITH spending AS (
    SELECT o.customer_id, SUM(i.quantity * i.unit_price) AS total
    FROM orders o JOIN order_items i ON i.order_id = o.order_id
    WHERE o.status = 'paid' GROUP BY o.customer_id
)
SELECT c.full_name, s.total
FROM spending s JOIN customers c ON c.customer_id = s.customer_id
WHERE s.total > 300;
```

Expected: Sample Customer A, 548.50.

```sql
-- Both: recursive counter, 1 through 5
WITH RECURSIVE numbers(n) AS (
    SELECT 1
    UNION ALL
    SELECT n + 1 FROM numbers WHERE n < 5
)
SELECT n FROM numbers ORDER BY n;
```

PostgreSQL additionally supports data-modifying statements inside a CTE (for example an INSERT with RETURNING as a CTE body), unlike MySQL, which supports CTEs with certain outer DML statements but not DML inside the CTE body. PostgreSQL also offers `MATERIALIZED` and `NOT MATERIALIZED` controls; optimizer behavior differs.

### 0.12.3. Window functions (same syntax)

```sql
-- Both: rank products by price, without collapsing rows
SELECT name, price, ROW_NUMBER() OVER (ORDER BY price DESC, product_id) AS position
FROM products ORDER BY position;
```

Expected: Monitor 1, Keyboard 2, USB-C Cable 3. Both support `ROW_NUMBER`, `RANK`, `DENSE_RANK`, `LAG`, `LEAD` and aggregate window functions. When computing running totals, specify the window frame explicitly to avoid surprises from peer rows.

```sql
-- Both: running quantity per order, sorted chronologically
WITH totals AS (
    SELECT o.order_id, o.created_at, SUM(i.quantity) AS quantity
    FROM orders o JOIN order_items i ON i.order_id = o.order_id
    GROUP BY o.order_id, o.created_at
)
SELECT order_id, quantity,
       SUM(quantity) OVER (ORDER BY created_at, order_id
           ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_quantity
FROM totals ORDER BY created_at, order_id;
```

Expected running quantities: 3, 4, 7.

### 0.12.4. Latest record per group: DISTINCT ON

```sql
-- PostgreSQL-specific shorthand
SELECT DISTINCT ON (customer_id) customer_id, order_id, status
FROM orders ORDER BY customer_id, created_at DESC, order_id DESC;
```

```sql
-- MySQL and PostgreSQL: portable equivalent
WITH ranked AS (
    SELECT customer_id, order_id, status,
           ROW_NUMBER() OVER (PARTITION BY customer_id
                              ORDER BY created_at DESC, order_id DESC) AS rn
    FROM orders
)
SELECT customer_id, order_id, status FROM ranked WHERE rn = 1 ORDER BY customer_id;
```

Expected: customer 1 → order 3; customer 2 → order 2. The PostgreSQL DISTINCT ON expressions must match the leftmost ORDER BY expressions. Use an explicit tie-breaker. Ordinary DISTINCT is shared and removes duplicate result rows, not just rows sharing a specific key.

---

## 0.13. String functions

| Task | MySQL | PostgreSQL |
|---|---|---|
| Concatenate | `CONCAT('A','B')` | Same, or `'A' \|\| 'B'` |
| Concatenate with separator | `CONCAT_WS('-', 'A','B')` | Same |
| Character count | `CHAR_LENGTH('é')` | Same, or `LENGTH('é')` |
| Byte count | `LENGTH('é')` | `OCTET_LENGTH('é')` |
| Upper/lowercase | `UPPER(s)`, `LOWER(s)` | Same |
| Substring | `SUBSTRING(s, 1, 3)` | Same, or `SUBSTRING(s FROM 1 FOR 3)` |
| Remove outer spaces | `TRIM(s)` | Same |
| Find position | `LOCATE('b', 'abc')` | `POSITION('b' IN 'abc')` |
| Replace | `REPLACE(s, 'a', 'b')` | Same |
| Left/right part | `LEFT(s,n)`, `RIGHT(s,n)` | Same for positive n |
| Pad text | `LPAD(s, 8, '0')` | Same |
| Split simple text | `SUBSTRING_INDEX(s, '@', -1)` | `SPLIT_PART(s, '@', -1)` |
| Repeat text | `REPEAT(s,n)` | Same |
| Regex replace | `REGEXP_REPLACE(s, pattern, replacement)` | `REGEXP_REPLACE(s, pattern, replacement, 'g')` for all matches |

### 0.13.1. NULL concatenation and operator behavior

```sql
-- MySQL
SELECT CONCAT('Atlas', NULL, 'Shop'); -- NULL
SELECT CONCAT_WS('', 'Atlas', NULL, 'Shop'); -- AtlasShop
```

```sql
-- PostgreSQL
SELECT CONCAT('Atlas', NULL, 'Shop'); -- AtlasShop
SELECT 'Atlas' || NULL || 'Shop';     -- NULL
SELECT CONCAT_WS('', 'Atlas', NULL, 'Shop'); -- AtlasShop
```

Under default MySQL SQL modes, `||` is logical OR, not string concatenation. For portable concatenation that treats missing text as empty, explicitly use `COALESCE` or `CONCAT_WS` with an appropriate separator.

### 0.13.2. Character length vs byte length

```sql
-- MySQL, UTF-8 (utf8mb4) connection
SELECT LENGTH('é'), CHAR_LENGTH('é'); -- 2, 1
-- PostgreSQL, UTF-8 database
SELECT LENGTH('é'), OCTET_LENGTH('é'); -- 1, 2
```

This difference affects validation of customer names and multilingual content.

### 0.13.3. Extract email domains and format product labels

```sql
-- MySQL
SELECT email, SUBSTRING_INDEX(email, '@', -1) AS domain FROM customers;
-- PostgreSQL
SELECT email, SPLIT_PART(email, '@', -1) AS domain FROM customers;
```

Expected domain: `example.invalid` for all sample addresses. This is a reporting example, not a full email validator.

```sql
-- Both: human-readable product label
SELECT CONCAT(name, ' — ', price, ' MAD') AS label FROM products;
```

---

## 0.14. Numeric functions, casting and conditional expressions

### 0.14.1. Integer division and rounding

```sql
-- MySQL
SELECT 5 / 2 AS normal_division, 5 DIV 2 AS integer_division, MOD(5,2) AS remainder;
-- Expected: 2.5000 (scale may vary), 2, 1
```

```sql
-- PostgreSQL
SELECT 5 / 2 AS integer_division, 5.0 / 2 AS decimal_division, MOD(5,2) AS remainder;
-- Expected: 2, 2.5 (display scale may vary), 1
```

**Situation:** AtlasShop needs its paid-order conversion rate. Do not divide two integers directly in PostgreSQL when you want a fractional result.

```sql
-- Both: 66.67 percent for the initial sample
SELECT ROUND(100.0 * SUM(CASE WHEN status = 'paid' THEN 1 ELSE 0 END)
             / NULLIF(COUNT(*), 0), 2) AS paid_percentage
FROM orders;
```

`NULLIF` avoids dividing by zero. `ROUND`, `ABS`, `FLOOR`, `CEIL`, `POWER`, `SQRT` and `MOD` exist in both. Overloads and return types differ: PostgreSQL `ROUND(double precision, integer)` is not available, so convert to `NUMERIC` for decimal-place rounding when required. MySQL division by zero can yield NULL with warnings or errors depending on mode and statement; PostgreSQL raises an error.

### 0.14.2. Explicit casting and implicit conversion

```sql
-- MySQL
SELECT CAST('42' AS SIGNED), CAST(42 AS CHAR), CAST('12.50' AS DECIMAL(10,2));
```

```sql
-- PostgreSQL
SELECT CAST('42' AS BIGINT), CAST(42 AS TEXT), CAST('12.50' AS NUMERIC(10,2));
-- PostgreSQL shorthand
SELECT '42'::INTEGER, 42::TEXT, '12.50'::NUMERIC(10,2);
```

MySQL is often more permissive in mixed string/numeric comparisons. PostgreSQL normally rejects incompatible typed operands unless a suitable implicit cast exists. An untyped literal is a special case and may be inferred as the needed type.

```sql
-- MySQL: may coerce the string and return true with a warning
SELECT '42abc' = 42;
-- PostgreSQL: intentional error; invalid integer input
SELECT CAST('42abc' AS INTEGER);
```

Always validate input and bind parameters with the correct types. Test legacy data before changing column types.

### 0.14.3. IF, IFNULL and CASE

| Task | MySQL | PostgreSQL |
|---|---|---|
| Replace NULL | `IFNULL(x, 0)` | `COALESCE(x, 0)` |
| First non-null | `COALESCE(a,b,c)` | Same |
| If/else expression | `IF(stock > 0, 'available', 'out')` | `CASE WHEN stock > 0 THEN 'available' ELSE 'out' END` |
| Return NULL when equal | `NULLIF(a,b)` | Same |
| Random number | `RAND()` | `RANDOM()` |

```sql
-- Both: portable stock classification
SELECT name, CASE
    WHEN stock = 0 THEN 'out of stock'
    WHEN stock <= 10 THEN 'low stock'
    ELSE 'available'
END AS availability
FROM products ORDER BY product_id;
```

Expected: Cable and Keyboard available; Monitor low stock. PostgreSQL does not have the MySQL scalar `IF()` or `IFNULL()` built in. Procedural IF syntax is a separate topic.

---

## 0.15. Date and time functions

Dates are especially important for e-commerce order history, payment events, delivery and monthly accounting.

| Task | MySQL | PostgreSQL |
|---|---|---|
| Current date | `CURDATE()` | `CURRENT_DATE` |
| Current time | `CURTIME()` | `CURRENT_TIME` (or `LOCALTIME` without zone) |
| Current timestamp | `NOW()` | `NOW()` or `CURRENT_TIMESTAMP` |
| Add 7 days | `DATE_ADD(d, INTERVAL 7 DAY)` | `d + INTERVAL '7 days'` |
| Subtract 7 days | `DATE_SUB(d, INTERVAL 7 DAY)` | `d - INTERVAL '7 days'` |
| Days between dates | `DATEDIFF(d2,d1)` | `d2::date - d1::date` |
| Extract year/month | `YEAR(d)`, `MONTH(d)` | `EXTRACT(YEAR FROM d)`, `EXTRACT(MONTH FROM d)` |
| Format date | `DATE_FORMAT(d,'%Y-%m-%d')` | `TO_CHAR(d,'YYYY-MM-DD')` |
| Parse formatted text | `STR_TO_DATE(s,'%d/%m/%Y')` | `TO_DATE(s,'DD/MM/YYYY')` |
| Unix epoch seconds | `UNIX_TIMESTAMP(d)` | `EXTRACT(EPOCH FROM d)` for a zoned timestamp |
| Last day of month | `LAST_DAY(d)` | `(DATE_TRUNC('month',d) + INTERVAL '1 month - 1 day')::date` |

### 0.15.1. Delivery date calculation

```sql
-- MySQL
SELECT DATE_ADD('2026-01-10', INTERVAL 7 DAY) AS due_date;
-- PostgreSQL
SELECT DATE '2026-01-10' + 7 AS due_date;
```

Expected: 2026-01-17. PostgreSQL adds integer days directly to dates; adding an INTERVAL to a date returns a timestamp instead. Be explicit about the intended result type.

### 0.15.2. Monthly revenue report

```sql
-- MySQL, UTC session
SELECT DATE_FORMAT(o.created_at, '%Y-%m') AS month,
       SUM(i.quantity * i.unit_price) AS revenue_mad
FROM orders o JOIN order_items i ON o.order_id = i.order_id
WHERE o.status = 'paid'
GROUP BY DATE_FORMAT(o.created_at, '%Y-%m') ORDER BY month;
```

```sql
-- PostgreSQL, UTC session
SELECT TO_CHAR(DATE_TRUNC('month', o.created_at), 'YYYY-MM') AS month,
       SUM(i.quantity * i.unit_price) AS revenue_mad
FROM orders o JOIN order_items i ON o.order_id = i.order_id
WHERE o.status = 'paid'
GROUP BY DATE_TRUNC('month', o.created_at) ORDER BY month;
```

| month | revenue_mad |
|---|---:|
| 2026-01 | 398.80 |
| 2026-02 | 149.70 |

In production, choose the accounting time zone explicitly rather than assuming UTC is always the correct reporting zone.

### 0.15.3. Date range filters and indexes

Avoid wrapping the indexed timestamp column in a function when a range expresses the same intent:

```sql
-- Both, assuming UTC session and desired UTC reporting period
SELECT order_id, status FROM orders
WHERE created_at >= '2026-01-01 00:00:00'
  AND created_at <  '2026-02-01 00:00:00'
ORDER BY order_id;
```

Expected: orders 1 and 2. This half-open interval includes all January timestamps regardless of fractional-second precision.

### 0.15.4. Time zone and NOW semantics

MySQL `DATETIME` stores a wall-clock value without automatic session time-zone conversion. MySQL `TIMESTAMP` converts between the session time zone and UTC storage, but has a narrower range than PostgreSQL TIMESTAMPTZ. PostgreSQL `TIMESTAMPTZ` represents an instant, displayed in the session zone; it does not preserve the original named zone or offset. PostgreSQL `TIMESTAMP WITHOUT TIME ZONE` stores a wall-clock value.

```sql
-- PostgreSQL: convert a UTC instant into Casablanca wall-clock time
SELECT TIMESTAMPTZ '2026-01-10 10:00:00+00' AT TIME ZONE 'Africa/Casablanca';
```

```sql
-- MySQL: named time zones must be loaded on the server
SELECT CONVERT_TZ('2026-01-10 10:00:00', '+00:00', 'Africa/Casablanca');
```

MySQL returns NULL if the named time-zone data is unavailable. Do not hard-code Morocco's offset throughout the year.

PostgreSQL `NOW()` and `CURRENT_TIMESTAMP` return the start of the current transaction; MySQL `NOW()` is fixed at the start of each statement. In PostgreSQL, `statement_timestamp()` returns the statement start and `clock_timestamp()` returns the actual clock time. This difference matters in long-running jobs and audit timestamps.

---

## 0.16. JSON, arrays and other PostgreSQL-specific features

These types go beyond classic relational SQL but appear frequently in applications migrating from MySQL.

### 0.16.1. Store product specifications

```sql
-- MySQL
CREATE TABLE product_specs (product_id BIGINT PRIMARY KEY, specs JSON NOT NULL);
```

```sql
-- PostgreSQL
CREATE TABLE product_specs (product_id BIGINT PRIMARY KEY, specs JSONB NOT NULL);
```

```sql
-- Both
INSERT INTO product_specs VALUES
(1, '{"color":"black","tags":["usb","accessory"],"warranty_months":12}');
```

PostgreSQL JSON stores the original JSON text; JSONB stores a processed representation that supports indexing and containment. MySQL's JSON type also uses an internal binary representation, but its functions and indexing approach differ. Do not assume byte-for-byte preservation, key order or identical duplicate-key semantics across engines.

### 0.16.2. Extract, filter and update JSON

```sql
-- MySQL
SELECT specs->>'$.color' AS color FROM product_specs;
SELECT product_id FROM product_specs
WHERE JSON_CONTAINS(specs, '"usb"', '$.tags');
```

```sql
-- PostgreSQL
SELECT specs->>'color' AS color FROM product_specs;
SELECT product_id FROM product_specs WHERE specs @> '{"tags":["usb"]}'::jsonb;
```

Expected: black; product ID 1. In MySQL the arrow uses a JSON path; PostgreSQL's arrow accepts a key or array index. `->` returns JSON, and `->>` extracts a textual representation (with different handling of JSON null in the engines).

```sql
-- MySQL
START TRANSACTION;
UPDATE product_specs SET specs = JSON_SET(specs, '$.color', 'white') WHERE product_id = 1;
ROLLBACK;
```

```sql
-- PostgreSQL
BEGIN;
UPDATE product_specs SET specs = jsonb_set(specs, '{color}', '"white"'::jsonb)
WHERE product_id = 1;
ROLLBACK;
```

In PostgreSQL `JSONB` containment queries can use a GIN index. MySQL typically indexes extracted scalar values using generated/functional indexes, and supports multi-valued indexes for certain JSON array expressions. Validate your target query plan.

### 0.16.3. Native arrays and generate_series

```sql
-- PostgreSQL only
SELECT ARRAY['usb', 'accessory'] AS tags;
SELECT unnest(ARRAY['usb', 'accessory']) AS tag;
SELECT generate_series(1, 5) AS n;
```

MySQL has no equivalent general SQL array column type or built-in `generate_series` function. Use a normalized child table for relational tags, JSON arrays if appropriate, and a recursive CTE or number table for generating sequences. The normalized design is portable and is often preferable when tags have relationships, constraints or frequent joins.

---

## 0.17. Indexes and query plans

### 0.17.1. Standard indexes

```sql
-- Both
CREATE INDEX products_price_idx ON products(price);
EXPLAIN SELECT name FROM products WHERE price >= 1000;
```

With only three rows, either optimizer may prefer a table scan; this is not proof that the index is broken. Test with representative data and update statistics. Indexes improve some reads but consume storage and add maintenance cost to writes.

```sql
-- MySQL
DROP INDEX products_price_idx ON products;
-- PostgreSQL
DROP INDEX products_price_idx;
```

MySQL index names are scoped to tables. PostgreSQL index names are schema objects, so schema qualification may be necessary. MySQL also supports index removal via ALTER TABLE.

### 0.17.2. Partial and expression indexes

```sql
-- PostgreSQL: only pending orders are indexed
CREATE INDEX orders_pending_idx ON orders(created_at) WHERE status = 'pending';
-- PostgreSQL: expression index
CREATE INDEX products_lower_name_idx ON products(LOWER(name));
```

```sql
-- MySQL: no general partial index; use a composite index for this query
CREATE INDEX orders_status_created_idx ON orders(status, created_at);
-- MySQL 8.0.13+: functional key part needs extra parentheses
CREATE INDEX products_lower_name_idx ON products ((LOWER(name)));
```

The composite index is not equivalent in size or maintenance cost to the partial index. Query predicates, data distribution, collation and optimizer decisions determine whether either index is useful.

### 0.17.3. Index families and query analysis

| Feature | MySQL (InnoDB) | PostgreSQL |
|---|---|---|
| Ordinary index | B-tree | B-tree by default |
| Primary key organization | Clustered primary key (or chosen internal key) | Heap table with separate primary-key index |
| Full-text search | FULLTEXT, MATCH ... AGAINST | `tsvector`, `tsquery`, often GIN |
| Partial index | No general support | `CREATE INDEX ... WHERE ...` |
| Expression index | Functional key parts | Expression indexes |
| Other access methods | Engine dependent; spatial indexes, etc. | GIN, GiST, BRIN, SP-GiST, Hash and others |

```sql
-- MySQL 8.0.18+
EXPLAIN ANALYZE SELECT * FROM products WHERE price >= 1000;
-- PostgreSQL
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM products WHERE price >= 1000;
```

`ANALYZE` in these EXPLAIN statements executes the query. Be careful with expensive queries and with any supported data-changing statements; start with plain EXPLAIN. Compare estimated versus actual rows, scan types, loops and execution times rather than comparing raw cost units between engines.

---

## 0.18. Views, materialized views and temporary tables

### 0.18.1. Ordinary views

```sql
-- Both
CREATE VIEW paid_orders AS
SELECT order_id, customer_id, created_at FROM orders WHERE status = 'paid';
SELECT * FROM paid_orders ORDER BY order_id;
```

Expected: orders 1 and 3. A view is a saved query, not generally a saved copy of its result. Both engines support `CREATE OR REPLACE VIEW`, but replacement restrictions, updatability and security behavior differ.

### 0.18.2. Materialized views

```sql
-- PostgreSQL: store the result for faster reporting
CREATE MATERIALIZED VIEW sales_summary AS
SELECT o.customer_id, SUM(i.quantity * i.unit_price) AS revenue_mad
FROM orders o JOIN order_items i ON i.order_id = o.order_id
WHERE o.status = 'paid' GROUP BY o.customer_id;
SELECT * FROM sales_summary;
REFRESH MATERIALIZED VIEW sales_summary;
```

MySQL has no native general-purpose materialized view command. A summary table created with `CREATE TABLE ... AS SELECT ...` and refreshed by an application, scheduled event or job can serve a similar purpose. Design refresh atomicity and consistency carefully. PostgreSQL's stored results are also stale until refreshed; concurrent refresh has additional requirements (including an appropriate unique index).

### 0.18.3. Temporary tables

```sql
-- Both: session-local working data
CREATE TEMPORARY TABLE low_stock_demo AS
SELECT product_id, name FROM products WHERE stock <= 10;
SELECT * FROM low_stock_demo;
```

```sql
-- PostgreSQL additional transaction-scoped option
BEGIN;
CREATE TEMP TABLE tx_demo (id INT) ON COMMIT DROP;
INSERT INTO tx_demo VALUES (1);
COMMIT;
-- tx_demo has been dropped
```

MySQL temporary tables normally persist until the session ends or they are explicitly dropped. PostgreSQL additionally supports ON COMMIT DELETE ROWS and ON COMMIT DROP. Be careful with connection pools because sessions may be reused.

---

## 0.19. Transactions, locking and error handling

### 0.19.1. A safe stock update

```sql
-- Both, on InnoDB / PostgreSQL
START TRANSACTION;
UPDATE products SET stock = stock - 2
WHERE product_id = 1 AND stock >= 2;
-- Check affected rows in your client before deciding whether checkout succeeds.
SELECT stock FROM products WHERE product_id = 1;
ROLLBACK;
```

Expected stock inside the transaction: 98; after rollback: 100. An atomic guarded UPDATE is safer than reading the stock and later writing a new absolute value without coordination. PostgreSQL can add `RETURNING stock` to retrieve the new stock directly. The application must handle the case where no row was updated.

### 0.19.2. Transactional DDL

```sql
-- PostgreSQL: disposable demo
BEGIN;
CREATE TABLE transaction_ddl_demo (id INT);
ROLLBACK;
-- The table does not exist.
```

```sql
-- MySQL: disposable demo
START TRANSACTION;
CREATE TABLE transaction_ddl_demo (id INT);
ROLLBACK;
-- The table still exists; CREATE TABLE caused implicit commit.
DROP TABLE transaction_ddl_demo;
```

Most PostgreSQL DDL is transactional; exceptions exist, including CREATE DATABASE and CREATE INDEX CONCURRENTLY, which cannot run inside a transaction block. Many MySQL DDL statements implicitly commit; atomic DDL does not mean user-rollbackable DDL. MySQL temporary-table DDL has separate rules.

### 0.19.3. Default isolation and concurrent updates

| Concept | MySQL InnoDB (default) | PostgreSQL (default) |
|---|---|---|
| Isolation level | REPEATABLE READ | READ COMMITTED |
| Autocommit | Usually on | psql normally runs each statement as a transaction outside BEGIN |
| Row locking | `SELECT ... FOR UPDATE` | Same |
| Skip locked rows | `FOR UPDATE SKIP LOCKED` | Same |
| Transaction error | Many statement errors roll back only the statement; some abort the transaction | Most SQL errors inside a transaction leave it failed until rollback or savepoint recovery |

Run the following with two separate sessions after restoring sample stock. Keep both sessions open; the second UPDATE may wait for the first session's row lock.

```sql
-- Session A (both engines)
START TRANSACTION;
SELECT stock FROM products WHERE product_id = 1 FOR UPDATE;
UPDATE products SET stock = stock - 1 WHERE product_id = 1;
-- Leave open temporarily, then run COMMIT or ROLLBACK.
```

```sql
-- Session B (both engines)
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE product_id = 1 AND stock >= 1;
-- Waits while A holds its row lock; after A completes, inspect the result.
ROLLBACK;
```

Use short transactions. Handle deadlocks, serialization failures and lock timeouts with appropriate retry logic. Locking details and isolation semantics are not identical even for levels with the same name.

### 0.19.4. Recovering from a statement error with a savepoint

```sql
-- Both engines; use an interactive client and execute each statement separately
START TRANSACTION;
SAVEPOINT before_change;
-- Intentional failure: duplicate name
INSERT INTO products(name, price, stock) VALUES ('Keyboard', 10, 10);
-- Execute after the error:
ROLLBACK TO SAVEPOINT before_change;
SELECT COUNT(*) FROM products;
ROLLBACK;
```

Expected: the duplicate insert fails and the count remains 3 after recovery. In PostgreSQL, attempting the SELECT before rolling back to the savepoint would normally fail because the transaction is aborted. In MySQL, a duplicate-key error normally rolls back just that statement for InnoDB. Do not assume every MySQL error behaves that way.

---

## 0.20. Brief preview: procedural SQL and permissions

The focus of Chapter 00 is ordinary SQL. Chapter 02 covers procedural programming and Chapter 03 covers administration and security. The following examples explain why stored code and privileges need separate migration work.

### 0.20.1. Stored functions

```sql
-- MySQL: one-statement function body; no delimiter change required here
CREATE FUNCTION price_with_tax(p DECIMAL(12,2))
RETURNS DECIMAL(12,2)
DETERMINISTIC NO SQL
RETURN p * 1.20;
```

```sql
-- PostgreSQL: simple SQL-language function
CREATE FUNCTION price_with_tax(p NUMERIC)
RETURNS NUMERIC
LANGUAGE SQL IMMUTABLE
AS $$ SELECT ROUND(p * 1.20, 2) $$;
```

```sql
-- Both (illustrative fixed multiplier, not a tax-law statement)
SELECT price_with_tax(100.00); -- 120.00
```

MySQL function creation may require additional privileges under binary logging settings. PostgreSQL supports several procedural languages; PL/pgSQL uses `DECLARE`, `BEGIN ... END`, and dollar-quoted bodies. MySQL compound routine bodies use the mysql client's `DELIMITER` command to avoid premature statement splitting. `DELIMITER` is not SQL and does not exist in psql.

| Topic | MySQL | PostgreSQL |
|---|---|---|
| Procedure invocation | `CALL procedure_name(...)` | Same |
| Function invocation | `SELECT function_name(...)` | Same |
| Local variable | `DECLARE v INT DEFAULT 0;` inside routine block | `DECLARE v INTEGER := 0;` before PL/pgSQL BEGIN |
| Exception handling | `DECLARE ... HANDLER` | `EXCEPTION WHEN ... THEN` |
| Trigger body | Defined within `CREATE TRIGGER` | Separate trigger function + CREATE TRIGGER |
| Anonymous procedural block | No general equivalent to PostgreSQL DO | `DO $$ BEGIN ... END; $$;` |
| Cursor | DECLARE/OPEN/FETCH/CLOSE in stored programs | PL/pgSQL cursors and SQL cursor commands |

These are conceptual mappings, not complete routine conversions. Follow Chapter 02 for full examples.

### 0.20.2. User and privilege model

MySQL users are typically identified by `'user'@'host'`. PostgreSQL uses roles with or without LOGIN; client host access is governed separately by server settings and `pg_hba.conf`. Both use GRANT/REVOKE, but database, schema, table and sequence privileges differ. PostgreSQL grants on existing tables do not automatically grant access to future tables or sequences. Do not blindly translate `GRANT ALL ON database.*` into broad PostgreSQL privileges. See Chapter 03 for a least-privilege configuration.

---

## 0.21. Practical migration checklist

AtlasShop must migrate its database and SQL without changing customer balances, inventory or historical orders. Use an isolated target environment first.

1. **Inventory the source:** record versions, character sets, collations, SQL modes, table definitions, constraints, views, functions and queries.
2. **Map types:** identify unsigned columns, zero dates, booleans stored as numbers, ENUMs, JSON, binary values and timezone semantics. Decide how invalid legacy values will be handled, with business approval.
3. **Create the target schema:** replace AUTO_INCREMENT with identity columns, use consistent names, create foreign-key indexes explicitly, and preserve required uniqueness and checks.
4. **Transfer data:** export/import with an appropriate migration tool or controlled CSV workflow. MySQL SQL dumps are not generally executable directly in PostgreSQL. Load parents before children, preserve IDs, and verify encoding and NULL representation.
5. **Synchronize sequences:** explicitly inserted IDs do not automatically advance a PostgreSQL identity sequence.
6. **Rewrite queries:** review all vendor-specific syntax, implicit conversions, date functions, upserts, aggregations, case matching, NULL sorting and transaction behavior.
7. **Rebuild security:** grant minimal required privileges, configure authentication, and validate every application role.
8. **Validate and benchmark:** compare row counts, paid-order totals, foreign-key integrity, representative result sets, transaction behavior and query performance. Verify backups and rollback plans before any cutover.

### 0.21.1. Reset a PostgreSQL identity sequence after importing IDs

```sql
-- PostgreSQL: run as the appropriate owner in the isolated target
-- Assumes standard identity sequence starts at 1 with increment 1.
-- Stop concurrent inserts during this maintenance operation.
SELECT setval(
    pg_get_serial_sequence('public.products', 'product_id'),
    COALESCE(MAX(product_id), 1),
    MAX(product_id) IS NOT NULL
) FROM public.products;
```

For the fresh lab the maximum ID is 3, so the next generated product ID becomes 4. For an empty table the next ID becomes 1. `setval` changes sequence state immediately and is not undone by transaction rollback. Adapt the calculation for nonstandard sequences and repeat for each imported identity column. Never reset a live sequence backwards while concurrent writes are possible.

### 0.21.2. CSV import/export concepts

```sql
-- MySQL: client-side file import where LOCAL is allowed by server and client
-- Example CSV header: name,price,stock (UTF-8, LF lines)
LOAD DATA LOCAL INFILE '/tmp/products.csv'
INTO TABLE products CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\n' IGNORE 1 LINES
(name, price, stock);
```

```text
-- PostgreSQL psql: client-side file import, command on one line
\copy products(name,price,stock) FROM '/tmp/products.csv' WITH (FORMAT csv, HEADER true)
```

These are templates, not commands to execute against the populated lab. Use an empty staging table or nonconflicting input first. CSV escaping, NULL representation, newline handling, invalid rows, security settings and file permissions differ. Do not enable MySQL LOCAL loading broadly or load untrusted files. PostgreSQL SQL `COPY` with a server filename is different from psql `\copy`, which uses a client-side file.

### 0.21.3. Validate both databases

Run on both fresh practice schemas:

```sql
SELECT COUNT(*) AS products_count FROM products;
SELECT COUNT(*) AS customers_count FROM customers;
SELECT COUNT(*) AS orders_count FROM orders;
SELECT COUNT(*) AS items_count FROM order_items;
SELECT SUM(i.quantity * i.unit_price) AS paid_total_mad
FROM orders o JOIN order_items i ON i.order_id = o.order_id
WHERE o.status = 'paid';
SELECT COUNT(*) AS orphan_items
FROM order_items i LEFT JOIN products p ON p.product_id = i.product_id
WHERE p.product_id IS NULL;
```

| Check | Expected value |
|---|---:|
| Products | 3 |
| Customers | 3 |
| Orders | 3 |
| Order items | 4 |
| Paid total | 548.50 MAD |
| Orphan items | 0 |

Counts and totals are useful checks, but not sufficient proof of identical data. Compare values by primary key, NULLs, decimal precision, text and timestamps, and test all critical application workflows.

---

## 0.22. Quick SQL conversion reference

| MySQL | PostgreSQL 16 |
|---|---|
| `USE db` | Connect to db (`\c db` in psql) |
| `SHOW TABLES` | `\dt` (psql) or information_schema |
| `DESCRIBE t` | `\d t` (psql) or information_schema |
| `` `column` `` | `"column"` or preferably lowercase unquoted name |
| `AUTO_INCREMENT` | `GENERATED ... AS IDENTITY` |
| `LAST_INSERT_ID()` | `INSERT ... RETURNING id` (preferred) |
| `INT UNSIGNED` | Wider signed type and CHECK |
| `TINYINT(1)` used as boolean | `BOOLEAN` after validating 0/1 values |
| `DATETIME` | `TIMESTAMP WITHOUT TIME ZONE` |
| `TIMESTAMP` for instants | `TIMESTAMPTZ` (review zone and range) |
| `ALTER TABLE ... MODIFY COLUMN` | `ALTER TABLE ... ALTER COLUMN ... TYPE` |
| `RENAME TABLE t TO u` | `ALTER TABLE t RENAME TO u` |
| `INSERT ... ON DUPLICATE KEY UPDATE` | `INSERT ... ON CONFLICT (...) DO UPDATE` |
| `INSERT IGNORE` for duplicate keys | `ON CONFLICT (...) DO NOTHING` (not all errors) |
| `UPDATE t JOIN s ... SET ...` | `UPDATE t SET ... FROM s WHERE ...` |
| `DELETE t FROM t JOIN s ...` | `DELETE FROM t USING s WHERE ...` |
| `LIMIT offset,count` | `LIMIT count OFFSET offset` |
| `LIKE` with _ci collation | `ILIKE` or explicitly normalized comparison |
| `REGEXP_LIKE(s,pattern)` | `s ~ pattern` or `s ~* pattern` |
| `a <=> b` | `a IS NOT DISTINCT FROM b` |
| `GROUP_CONCAT` | `STRING_AGG` |
| `GROUP BY ... WITH ROLLUP` | `GROUP BY ROLLUP(...)` |
| `IFNULL` | `COALESCE` |
| `IF(cond,a,b)` | `CASE WHEN cond THEN a ELSE b END` |
| `LENGTH` (bytes) | `OCTET_LENGTH` |
| `LOCATE` | `POSITION` |
| `RAND()` | `RANDOM()` |
| `CAST(x AS SIGNED)` | `CAST(x AS BIGINT)` (INTEGER if range permits) |
| `CURDATE()` | `CURRENT_DATE` |
| `DATE_ADD` / `DATE_SUB` | `+ INTERVAL` / `- INTERVAL` |
| `DATEDIFF` | Date subtraction |
| `YEAR` / `MONTH` | `EXTRACT` |
| `DATE_FORMAT` | `TO_CHAR` with converted format tokens |
| `STR_TO_DATE` | `TO_DATE` or `TO_TIMESTAMP`, depending on result |
| `JSON_SET` | `jsonb_set` |
| `DROP INDEX ix ON t` | `DROP INDEX ix` |
| `EXPLAIN ANALYZE SELECT ...` | `EXPLAIN (ANALYZE, BUFFERS) SELECT ...` |
| `ON UPDATE CURRENT_TIMESTAMP` | Explicit UPDATE or trigger |
| MySQL `DELIMITER` | Dollar-quoted routine bodies (not a delimiter command) |

---

## 0.23. Student exercises and solutions

Use the original seed data. Try each task without consulting the solution, then run both versions and compare the results. Intentional errors should be run separately.

### Exercise 1 — Find products irrespective of capitalization

Convert a MySQL query that searches for `monitor` using a case-insensitive collation into PostgreSQL. Expected: Monitor.

<details>
<summary>Solution</summary>

```sql
-- MySQL
SELECT name FROM products WHERE LOWER(name) LIKE '%monitor%';
-- PostgreSQL
SELECT name FROM products WHERE name ILIKE '%monitor%';
```
</details>

### Exercise 2 — Generate customer identifiers

Create a `lab_contacts` table with an automatically generated BIGINT key and a required email. Insert one row and retrieve its ID.

<details>
<summary>Solution</summary>

```sql
-- MySQL
CREATE TABLE lab_contacts (id BIGINT AUTO_INCREMENT PRIMARY KEY, email VARCHAR(255) NOT NULL);
INSERT INTO lab_contacts(email) VALUES ('lab@example.invalid');
SELECT LAST_INSERT_ID();
```

```sql
-- PostgreSQL
CREATE TABLE lab_contacts (id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY, email VARCHAR(255) NOT NULL);
INSERT INTO lab_contacts(email) VALUES ('lab@example.invalid') RETURNING id;
```
</details>

### Exercise 3 — Calculate total revenue per customer

Return every customer including those who have no paid orders. Expected: A 548.50, B 0, C 0.

<details>
<summary>Solution (both engines)</summary>

```sql
SELECT c.full_name, COALESCE(SUM(i.quantity * i.unit_price),0) AS paid_revenue
FROM customers c
LEFT JOIN orders o ON o.customer_id = c.customer_id AND o.status = 'paid'
LEFT JOIN order_items i ON i.order_id = o.order_id
GROUP BY c.customer_id, c.full_name ORDER BY c.customer_id;
```

Filtering paid orders in the JOIN condition preserves customers without paid orders. Putting `o.status = 'paid'` in WHERE would remove them.
</details>

### Exercise 4 — Update stock on a duplicate name

Set the Keyboard's stock to 45 and keep its existing price. Use the engine-specific upsert syntax and roll back.

<details>
<summary>Solution</summary>

```sql
-- MySQL
START TRANSACTION;
INSERT INTO products(name,price,stock) VALUES ('Keyboard',299,45) AS incoming
ON DUPLICATE KEY UPDATE stock = incoming.stock;
SELECT stock FROM products WHERE name = 'Keyboard';
ROLLBACK;
```

```sql
-- PostgreSQL
BEGIN;
INSERT INTO products(name,price,stock) VALUES ('Keyboard',299,45)
ON CONFLICT(name) DO UPDATE SET stock = EXCLUDED.stock RETURNING stock;
ROLLBACK;
```
</details>

### Exercise 5 — Monthly reporting and string aggregation

Produce the number of orders per month and a comma-separated list of order statuses in ascending order ID. Expected January: 2, `paid, pending`; February: 1, `paid`.

<details>
<summary>Solution</summary>

```sql
-- MySQL
SELECT DATE_FORMAT(created_at,'%Y-%m') AS month, COUNT(*) AS n,
       GROUP_CONCAT(status ORDER BY order_id SEPARATOR ', ') AS statuses
FROM orders GROUP BY DATE_FORMAT(created_at,'%Y-%m') ORDER BY month;
```

```sql
-- PostgreSQL
SELECT TO_CHAR(created_at,'YYYY-MM') AS month, COUNT(*) AS n,
       STRING_AGG(status, ', ' ORDER BY order_id) AS statuses
FROM orders GROUP BY TO_CHAR(created_at,'YYYY-MM') ORDER BY month;
```
</details>

### Exercise 6 — Diagnose unexpected results

Explain the difference for the following statements, then write a portable alternative:

- `SELECT 3 / 2;`
- `SELECT CONCAT('A', NULL, 'B');`
- `SELECT NULL = NULL;`
- `SELECT LENGTH('é');` in UTF-8.

<details>
<summary>Solution</summary>

- Division: MySQL returns a decimal, PostgreSQL integer division returns 1. Use `3.0 / 2` for a fractional result.
- Concatenation: MySQL returns NULL, PostgreSQL returns AB. Use `CONCAT('A', COALESCE(NULL,''), 'B')` for AB in both.
- NULL comparison: both return unknown (NULL); use `IS NULL` for NULL testing, or an engine-specific null-safe equality operator for comparing nullable values.
- Length: MySQL returns 2 bytes, PostgreSQL returns 1 character. Use `CHAR_LENGTH` for characters or `OCTET_LENGTH` for bytes in both engines.
</details>

### Exercise 7 — Transaction recovery

Create a temporary test row, intentionally attempt a duplicate key, recover with a savepoint, and verify that the original row remains unchanged after rollback. Explain why PostgreSQL rejects subsequent queries until transaction recovery, while MySQL typically rolls back only the offending statement. Use the example in Section 0.19.4 as a guide.

### Final challenge — Review a legacy application query

Convert the following MySQL report to PostgreSQL. Explain the changes in functions, alias handling and result types:

```sql
SELECT DATE_FORMAT(o.created_at,'%Y-%m') AS month,
       IFNULL(SUM(i.quantity * i.unit_price),0) AS revenue,
       GROUP_CONCAT(DISTINCT c.city ORDER BY c.city SEPARATOR ', ') AS cities
FROM orders o
JOIN customers c ON c.customer_id = o.customer_id
JOIN order_items i ON i.order_id = o.order_id
WHERE o.status = 'paid'
GROUP BY month HAVING revenue > 100
ORDER BY month LIMIT 0, 10;
```

<details>
<summary>Solution</summary>

```sql
SELECT TO_CHAR(o.created_at,'YYYY-MM') AS month,
       COALESCE(SUM(i.quantity * i.unit_price),0) AS revenue,
       STRING_AGG(DISTINCT c.city, ', ' ORDER BY c.city) AS cities
FROM orders o
JOIN customers c ON c.customer_id = o.customer_id
JOIN order_items i ON i.order_id = o.order_id
WHERE o.status = 'paid'
GROUP BY TO_CHAR(o.created_at,'YYYY-MM')
HAVING COALESCE(SUM(i.quantity * i.unit_price),0) > 100
ORDER BY month LIMIT 10 OFFSET 0;
```

Expected: January 398.80, Casablanca; February 149.70, Casablanca. The date formats and string aggregation functions change, COALESCE replaces IFNULL, HAVING uses the expression instead of the alias, and pagination uses LIMIT/OFFSET.
</details>

---

## 0.24. Official documentation and next steps

The examples target PostgreSQL 16 and modern MySQL 8.0.31+/8.4. MariaDB is a separate product and is not covered by this comparison. References for deeper study:

### PostgreSQL 16

- [The SQL Language](https://www.postgresql.org/docs/16/sql.html)
- [Data types](https://www.postgresql.org/docs/16/datatype.html)
- [CREATE TABLE](https://www.postgresql.org/docs/16/sql-createtable.html)
- [INSERT / ON CONFLICT / RETURNING](https://www.postgresql.org/docs/16/sql-insert.html)
- [SELECT](https://www.postgresql.org/docs/16/sql-select.html)
- [Functions and operators](https://www.postgresql.org/docs/16/functions.html)
- [Date/time functions](https://www.postgresql.org/docs/16/functions-datetime.html)
- [Indexes](https://www.postgresql.org/docs/16/indexes.html)
- [Transaction isolation](https://www.postgresql.org/docs/16/transaction-iso.html)
- [psql command reference](https://www.postgresql.org/docs/16/app-psql.html)

### MySQL 8.4

- [Reference manual](https://dev.mysql.com/doc/refman/8.4/en/)
- [Differences from standard SQL](https://dev.mysql.com/doc/refman/8.4/en/differences-from-ansi.html)
- [SQL modes](https://dev.mysql.com/doc/refman/8.4/en/sql-mode.html)
- [Data types](https://dev.mysql.com/doc/refman/8.4/en/data-types.html)
- [Functions and operators](https://dev.mysql.com/doc/refman/8.4/en/functions.html)
- [GROUP BY handling](https://dev.mysql.com/doc/refman/8.4/en/group-by-handling.html)
- [INSERT ON DUPLICATE KEY UPDATE](https://dev.mysql.com/doc/refman/8.4/en/insert-on-duplicate.html)
- [Statements causing implicit commits](https://dev.mysql.com/doc/refman/8.4/en/implicit-commit.html)

### End of Chapter 00

The key lesson is that most classic SQL concepts transfer directly, but a correct migration must preserve **behavior**, not just syntax. You are now ready to continue with Chapter 01 — Installation and First Database, where you will build the actual PostgreSQL administration lab on Ubuntu Server 24.04 LTS. Keep this chapter as a reference whenever you encounter unfamiliar PostgreSQL syntax.

**Repository integration:** Save this file in `chapters/00-mysql-vs-postgresql-sql.md` and add it before Chapter 01 in the main README. The separate `atlasshop_sql_lab` practice database does not interfere with the Chapter 01 `atlasshop` database.

**Validation note:** The examples were reviewed against the target SQL dialects and the expected outputs are calculated from the supplied fixtures. They have not been executed end to end on live MySQL and PostgreSQL servers.
