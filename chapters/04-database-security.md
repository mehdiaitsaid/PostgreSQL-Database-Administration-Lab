# Chapter 4 — Secure database access, roles and privileges

[Course home](../README.md) · [Previous](02-plpgsql-programming.md) · [Next](04-backup-recovery-and-health.md)

## Situation

AtlasShop now employs a cashier, a reporting analyst and an application developer. An analyst must read sales and product catalog data but never modify inventory or view customer records directly. A cashier must use controlled checkout logic (`checkout_item`) rather than editing stock or order tables directly, and passwords must not be stored in a repository. A DBA needs administration without exposing the database superuser to the network.

## 1. Security model

Authentication proves identity; authorization decides what that identity can do. PostgreSQL roles can be `LOGIN` accounts (client sessions) or `NOLOGIN` groups (permission bundles). Superusers bypass almost all privilege checks (including `BYPASS RLS` unless `NOBYPASSRLS` is explicitly set); object owners can alter or drop their own objects. Schema `USAGE` allows lookup of objects inside the schema, not reading or writing its tables. Database `CONNECT` allows opening a session, not querying tables. `GRANT` privileges are additive across memberships; revoking a direct grant does not remove a grant inherited from another role.

| Role | Type | Intended access |
|---|---|---|
| `postgres` | local admin | Cluster maintenance only |
| `shop_owner` | NOLOGIN | Own database, schema and application objects |
| `shop_report` | NOLOGIN | Read selected non-sensitive tables and views |
| `shop_cashier` | NOLOGIN | Read products, execute controlled checkout (`checkout_item`) |
| `analyst_login` | LOGIN | Inherits `shop_report` |
| `cashier_login` | LOGIN | Inherits `shop_cashier` |
| `region_nador` | LOGIN | Row-restricted customer access (`city = 'Nador'`) |

## 2. Create roles and passwords

Before running the commands below, review what each part of the setup does:

- **Group roles (`NOLOGIN`)**: `shop_owner`, `shop_report`, and `shop_cashier` bundle permissions for a role or team and cannot open direct client logins.
- **Login roles (`LOGIN`)**: `analyst_login`, `cashier_login`, and `region_nador` are client connection accounts created with explicit non-superuser restrictions (`NOSUPERUSER NOCREATEDB NOCREATEROLE`).
- **Role inheritance (`GRANT ... TO ...`)**: Assigns group capabilities to login accounts so privileges combine cleanly.
- **SCRAM password setup (`\password`)**: Sets `scram-sha-256` and prompts interactively twice per user so secrets never appear in shell or SQL history.

| Step / Command | Purpose | Key Detail |
|---|---|---|
| `CREATE ROLE ... NOLOGIN` | Create non-login group/owner roles | Cannot be used to log in directly as a client session |
| `CREATE ROLE ... LOGIN NOSUPERUSER ...` | Create restricted login roles | Explicitly denies superuser, DB creation, and role creation |
| `GRANT <group> TO <login>` | Attach group permissions to login roles | Privileges are additive across granted roles |
| `SHOW password_encryption` / `SET password_encryption = 'scram-sha-256'` | Enforce modern SCRAM-SHA-256 password hashing | Stronger than `md5` for credential storage and auth |
| `\password <role>` | Set password interactively via `psql` prompt | Prompts twice; avoids leaving plaintext passwords in history |
| `\du` | Inspect created roles, attributes, and memberships | Confirms `LOGIN`/`NOLOGIN` flags and group assignments |

On `db-primary`: `sudo -u postgres psql -X -d atlasshop`.

```sql
-- Step 1: Create NOLOGIN roles for ownership and privilege grouping
CREATE ROLE shop_owner NOLOGIN;
CREATE ROLE shop_report NOLOGIN;
CREATE ROLE shop_cashier NOLOGIN;

-- Step 2: Create LOGIN accounts with least-privilege role attributes
CREATE ROLE analyst_login LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
CREATE ROLE cashier_login LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
CREATE ROLE region_nador  LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;

-- Step 3: Grant group memberships to login roles
GRANT shop_report  TO analyst_login;
GRANT shop_cashier TO cashier_login;
GRANT shop_cashier TO region_nador;

-- Step 4: Check and enforce SCRAM-SHA-256 password encryption
SHOW password_encryption;
SET password_encryption = 'scram-sha-256';

-- Step 5: Set passwords interactively (prompts twice for each role)
\password analyst_login
\password cashier_login
\password region_nador

-- Step 6: Verify roles and memberships
\du
```

Each `\password` prompts twice; use distinct passwords. Do not type `ALTER ROLE ... PASSWORD 'secret'` into shell or psql history. `CREATE USER` is effectively `CREATE ROLE ... LOGIN`. Using `NOLOGIN` roles lets you group permissions cleanly and assign them to multiple login accounts.

## 3. Ownership and least privilege

These steps assume the `public.products`, `public.customers`, `public.orders`, and `public.order_items` tables exist in `atlasshop`. Before running the script, note how ownership and revocations work together:

- **Transfer ownership to `shop_owner`**: Makes `shop_owner` the owner of the `atlasshop` database, `public` schema, and core application tables (`products`, `customers`, `orders`, `order_items`).
- **Revoke broad `PUBLIC` access**: Removes default access from `PUBLIC` (every database role) on the database, schema, existing tables, existing sequences, and existing routines.
- **Grant entry points (`CONNECT` and `USAGE`)**: Allows `shop_report`, `shop_cashier`, and `region_nador` to connect to `atlasshop` and traverse `public` without giving table access yet.
- **Grant targeted `SELECT` rights**: Gives `shop_report` read access to `products`, `orders`, and `order_items` (excluding `customers`), and gives `shop_cashier` read access to `products`.

| Command Group | Target Scope | Effect |
|---|---|---|
| `ALTER DATABASE` / `ALTER SCHEMA` / `ALTER TABLE ... OWNER TO shop_owner` | `atlasshop`, `public`, and 4 shop tables | Assigns object ownership to non-login `shop_owner` |
| `REVOKE ALL ON DATABASE` / `SCHEMA` | `atlasshop` and `public` from `PUBLIC` | Removes default connect/lookup/create rights from all roles |
| `REVOKE ALL ON ALL TABLES / SEQUENCES` / `REVOKE EXECUTE ON ALL ROUTINES` | Existing objects in `public` from `PUBLIC` | Enforces explicit per-role grants instead of open defaults |
| `GRANT CONNECT ON DATABASE` / `GRANT USAGE ON SCHEMA` | `shop_report`, `shop_cashier`, `region_nador` | Enables session connection and schema name lookup only |
| `GRANT SELECT ON ...` | `shop_report` and `shop_cashier` | Grants read-only access to approved tables |

Do not use `REASSIGN OWNED BY postgres` globally; it can change unrelated objects. In `psql` as `postgres`:

```sql
-- Step 1: Transfer database, schema, and table ownership to shop_owner
ALTER DATABASE atlasshop OWNER TO shop_owner;
ALTER SCHEMA public OWNER TO shop_owner;

ALTER TABLE public.products OWNER TO shop_owner;
ALTER TABLE public.customers OWNER TO shop_owner;
ALTER TABLE public.orders OWNER TO shop_owner;
ALTER TABLE public.order_items OWNER TO shop_owner;

-- Step 2: Revoke default PUBLIC privileges across database and schema objects
REVOKE ALL ON DATABASE atlasshop FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA public FROM PUBLIC;

-- Step 3: Grant database connection and schema lookup to functional roles
GRANT CONNECT ON DATABASE atlasshop TO shop_report, shop_cashier, region_nador;
GRANT USAGE ON SCHEMA public TO shop_report, shop_cashier, region_nador;

-- Step 4: Grant least-privilege table SELECT rights
GRANT SELECT ON public.products, public.orders, public.order_items TO shop_report;
GRANT SELECT ON public.products TO shop_cashier;
```

`PUBLIC` means every database role, not the `public` schema. PostgreSQL grants routine `EXECUTE` to `PUBLIC` by default, so it must be revoked explicitly. Identity columns (`GENERATED BY DEFAULT AS IDENTITY`) automatically create backing sequences (such as `public.orders_order_id_seq`); while ownership follows the table, direct sequence calls (`nextval` / `currval`) depend on sequence privileges (`USAGE`, `SELECT`, `UPDATE`). When a `SECURITY DEFINER` function owned by `shop_owner` inserts into `public.orders`, the function runs as `shop_owner` and uses the sequence through `shop_owner`'s ownership without needing to grant direct table write privileges to `shop_cashier`.

### Controlled checkout: SECURITY DEFINER

Ordinary functions run as the caller (`SECURITY INVOKER`), so `shop_cashier` would lack direct `UPDATE` rights on `public.products` and direct `INSERT` rights on `public.orders` and `public.order_items`. Review how `checkout_item` is defined and locked down:

- **Input and stock validation**: Rejects non-positive quantities and atomically decrements `public.products.stock` only when `stock >= p_quantity`, capturing `price` and remaining `stock` via `RETURNING`.
- **Order and line-item creation**: Inserts a `'paid'` row into `public.orders` (capturing `order_id` via `RETURNING`) and inserts the matching `public.order_items` row using the authoritative `products.price`.
- **Definer execution with safe `search_path`**: Runs as `shop_owner` (`SECURITY DEFINER`) with `SET search_path = pg_catalog, public, pg_temp` to block search-path hijacking.
- **Explicit `EXECUTE` and default routine privileges**: Revokes `EXECUTE` from `PUBLIC`, grants it only to `shop_cashier`, and sets default privileges so future routines owned by `shop_owner` do not grant `EXECUTE` to `PUBLIC`.

| Step | Action | Security / Functional Reason |
|---|---|---|
| `SET ROLE shop_owner` / `CREATE OR REPLACE FUNCTION public.checkout_item(...)` | Create checkout function as `shop_owner` | Ensures controlled checkout logic is owned by the object owner |
| Conditional `UPDATE ... WHERE stock >= p_quantity RETURNING ...` | Atomically check and deduct stock | Prevents overselling/race conditions and reads authoritative price & stock |
| `INSERT INTO public.orders ... RETURNING ...` & `public.order_items` | Record order and line item | Persists order with `'paid'` status and locked unit price |
| `SECURITY DEFINER` + `SET search_path = pg_catalog, public, pg_temp` | Run with owner privileges and pinned search path | Lets cashier execute checkout without direct table writes safely |
| `REVOKE ALL` / `GRANT EXECUTE TO shop_cashier` + `ALTER DEFAULT PRIVILEGES` | Restrict routine execution now and for future routines | Only `shop_cashier` can invoke `checkout_item`; new owner functions start private |

#### `SECURITY DEFINER`

By default, a PostgreSQL function is `SECURITY INVOKER`: it executes with the permissions of the role calling the function.

- **Without `SECURITY DEFINER` (`SECURITY INVOKER`):** When `cashier_login` (inheriting `shop_cashier`) calls `public.checkout_item(...)`, PostgreSQL checks if `shop_cashier` can `UPDATE public.products` and `INSERT` into `public.orders` and `public.order_items`. Since `shop_cashier` does not have direct table write rights, the call fails with `permission denied`.
- **With `SECURITY DEFINER`:** The function executes with the privileges of the function owner (`shop_owner`). Because `shop_owner` owns those tables and sequences, `checkout_item` can atomically decrement stock and insert the order/item rows—even though `cashier_login` itself cannot `UPDATE public.products` directly.

**Key Safety Rules for `SECURITY DEFINER`**

- **Own it with a non-superuser (`shop_owner`), never `postgres`:** A superuser-owned `SECURITY DEFINER` function runs with full superuser power if ever misused or compromised.
- **Keep the function narrow and validated:** Validate inputs (like `p_quantity > 0` and `stock >= p_quantity`) and only expose safe actions—never expose arbitrary SQL or broad data dumps.
- **Restrict `EXECUTE`:** Revoke `EXECUTE` from `PUBLIC` and grant it only to `shop_cashier`.

#### `search_path`

When SQL inside a function references an unqualified name—such as `now()`, `numeric`, or an unprefixed table/function—PostgreSQL checks schemas in the order listed in `search_path`.

- **Why it matters for `SECURITY DEFINER`:** If a function runs with elevated privileges (`shop_owner`) and uses a loose or mutable `search_path`, a user who can create objects in an earlier schema might place a malicious function or table there and intercept calls made by the `SECURITY DEFINER` function.
- **What `SET search_path = pg_catalog, public, pg_temp` does:**
  - `pg_catalog` first: Ensures built-in PostgreSQL functions, types, and operators (like `pg_catalog.now()`) cannot be shadowed by objects created elsewhere.
  - `public` next: Resolves application objects in `public` (while your script also explicitly schema-qualifies `public.products`, `public.orders`, `public.order_items`).
  - `pg_temp` at the end (or omitted/locked): Prevents temporary objects from shadowing non-temporary ones ahead of `pg_catalog` or `public`.

A `SECURITY DEFINER` function owned by `shop_owner` atomically checks and decrements `stock` using a conditional `UPDATE ... WHERE stock >= p_quantity RETURNING price, stock`, inserts the `'paid'` order and `order_items` row using the authoritative `products.price`, and returns the result row:

```sql
-- Step 1: Switch to shop_owner to create the checkout routine
SET ROLE shop_owner;

CREATE OR REPLACE FUNCTION public.checkout_item(
    p_customer_id bigint,
    p_product_id  bigint,
    p_quantity    integer
)
RETURNS TABLE (
    order_id        bigint,
    product_id      bigint,
    quantity        integer,
    unit_price      numeric(12,2),
    remaining_stock integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
    v_order_id bigint;
    v_price    numeric(12,2);
    v_stock    integer;
BEGIN
    -- Step 2: Validate requested quantity is positive
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Quantity must be positive (got %)', p_quantity;
    END IF;

    -- Step 3: Atomically decrement stock if enough units are available
    UPDATE public.products
       SET stock = stock - p_quantity,
           updated_at = now()
     WHERE product_id = p_product_id
       AND stock >= p_quantity
     RETURNING price, stock INTO v_price, v_stock;

    -- Step 4: Fail loudly if product does not exist or stock is insufficient
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Insufficient stock or invalid product_id %', p_product_id;
    END IF;

    -- Step 5: Create the order and retrieve the generated order_id
    INSERT INTO public.orders (customer_id, status)
    VALUES (p_customer_id, 'paid')
    RETURNING public.orders.order_id INTO v_order_id;

    -- Step 6: Insert the order line item using the product's current price
    INSERT INTO public.order_items (order_id, product_id, quantity, unit_price)
    VALUES (v_order_id, p_product_id, p_quantity, v_price);

    -- Step 7: Return the order summary and remaining stock
    RETURN QUERY
    SELECT v_order_id, p_product_id, p_quantity, v_price, v_stock;
END;
$$;

-- Step 8: Return to the previous role before applying administrative grants
RESET ROLE;

-- Step 9: Explicitly enforce ownership, SECURITY DEFINER, search_path, and EXECUTE grants
BEGIN;
ALTER FUNCTION public.checkout_item(bigint, bigint, integer) OWNER TO shop_owner;
ALTER FUNCTION public.checkout_item(bigint, bigint, integer) SECURITY DEFINER;
ALTER FUNCTION public.checkout_item(bigint, bigint, integer) SET search_path = pg_catalog, public, pg_temp;
REVOKE ALL ON FUNCTION public.checkout_item(bigint, bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.checkout_item(bigint, bigint, integer) TO shop_cashier;
COMMIT;

-- Step 10: Prevent PUBLIC from automatically getting EXECUTE on future routines owned by shop_owner
ALTER DEFAULT PRIVILEGES FOR ROLE shop_owner REVOKE EXECUTE ON ROUTINES FROM PUBLIC;
```

Notice how `checkout_item` uses `RETURNING price, stock` and `RETURNING public.orders.order_id` so the caller gets the exact persisted order ID, locked unit price, and remaining stock in a single transaction without race-prone follow-up queries. The `public` schema must remain unwritable by untrusted roles, and `search_path` is pinned (`pg_catalog, public, pg_temp`) to prevent search-path hijacking. Keep in mind that `checkout_item` trusts the caller's `p_customer_id` parameter; a full application layer should also verify authenticated customer ownership and business rules. Never use superuser-owned definer functions for untrusted users.

### A view with limited information

Before creating `public.sales_summary`, check what the view exposes and how access is assigned:

- **Aggregated order totals**: Joins `public.orders` and `public.order_items` on `order_id` and computes `sum(i.quantity * i.unit_price) AS total` per order.
- **Role-scoped read grant**: Created under `shop_owner` and granted (`SELECT`) to `shop_report`.

| Component | Definition / Grant | Purpose |
|---|---|---|
| `SET ROLE shop_owner` ... `RESET ROLE` | Create view as `shop_owner` | Keeps reporting view owned by the application owner |
| `CREATE VIEW public.sales_summary` | Aggregates `orders` + `order_items` by order | Exposes order totals without individual line-item rows |
| `GRANT SELECT ON public.sales_summary TO shop_report` | Allow reporting role to read the view | Gives `shop_report` access to aggregated sales totals |

```sql
-- Step 1: Switch to shop_owner to create the reporting view
SET ROLE shop_owner;

-- Step 2: Define sales_summary aggregating order line items by order
CREATE VIEW public.sales_summary AS
SELECT o.order_id,
       o.status,
       o.created_at,
       sum(i.quantity * i.unit_price) AS total
FROM public.orders o
JOIN public.order_items i USING (order_id)
GROUP BY o.order_id, o.status, o.created_at;

-- Step 3: Grant read access on the view to shop_report
ALTER VIEW public.sales_summary OWNER TO shop_owner;
ALTER VIEW public.sales_summary SET (security_invoker = false);
GRANT SELECT ON public.sales_summary TO shop_report;

-- Step 4: Restore the session role
RESET ROLE;
```

A view provides a clean reporting interface without exposing individual line items or customer identifiers. In the grants above, `shop_report` also holds direct `SELECT` on `products`, `orders`, and `order_items`; if you want a strict view-only reporting role, revoke direct `SELECT` on those base tables and only grant `SELECT` on `public.sales_summary`. Views do not automatically enforce row-level security unless the underlying tables have RLS policies evaluated for the querying user (or `security_invoker = true` is used).

## 4. Test effective permissions

Seed a sample product and customer as `postgres` or `shop_owner` if not already present, then test authorization with `SET ROLE`. Here is what each test block verifies:

- **Seed fixture rows**: Inserts a sample `USB-C Cable` product and two sample customers (`Nador` and `Casablanca`) idempotently (`ON CONFLICT ... DO NOTHING`).
- **Analyst checks (`analyst_login`)**: Confirms reading `public.sales_summary` succeeds while modifying product prices or reading `public.customers` is denied.
- **Cashier checks (`cashier_login`)**: Confirms calling `public.checkout_item(1, 1, 2)` succeeds while direct `UPDATE` on `products`, direct `INSERT` on `orders`, or reading `public.customers` is denied.
- **Catalog inspection (`\dp`, `\df+`)**: Displays table/view ACL privileges and detailed function attributes/security settings.

| Test Group | Role Tested | Expected Outcome |
|---|---|---|
| Seed `products` & `customers` | `postgres` / `shop_owner` | Inserts sample rows safely without failing on duplicates |
| Analyst checks | `analyst_login` | `SELECT sales_summary` allowed; `UPDATE products` and `SELECT customers` denied |
| Cashier checks | `cashier_login` | `checkout_item` allowed; direct `UPDATE products`, `INSERT orders`, `SELECT customers` denied |
| `\dp` and `\df+ public.checkout_item` | Current session | Lists object ACLs and function definition/security metadata |

```sql
-- Step 1: Seed sample product and customer rows (run as postgres or shop_owner)
INSERT INTO public.products (name, price, stock)
VALUES ('USB-C Cable', 49.90, 100)
ON CONFLICT (name) DO NOTHING
RETURNING *;

INSERT INTO public.customers (full_name, email, city)
VALUES ('Amina Benali', 'amina@example.ma', 'Nador'),
       ('Youssef Tazi', 'youssef@example.ma', 'Casablanca')
ON CONFLICT (email) DO NOTHING;

-- Step 2: Test analyst_login effective privileges
SET ROLE analyst_login;
SELECT * FROM public.sales_summary;                  -- allowed: read sales summary view
UPDATE public.products SET price = 0 WHERE product_id = 1; -- denied: cannot modify product prices
SELECT * FROM public.customers;                       -- denied: no access to customer PII
RESET ROLE;

-- Step 3: Test cashier_login effective privileges (checkout_item vs. direct writes)
SET ROLE cashier_login;
SELECT * FROM public.checkout_item(1, 1, 2);          -- allowed: controlled checkout function
UPDATE public.products SET stock = 999 WHERE product_id = 1; -- denied: cannot directly alter stock
INSERT INTO public.orders (customer_id, status) VALUES (1, 'paid'); -- denied: cannot directly insert orders
SELECT * FROM public.customers;                       -- denied: no access to customers table
RESET ROLE;

-- Step 4: Inspect object privileges and function security metadata
\dp
\df+ public.checkout_item
```

These tests verify authorization (`GRANT` / `REVOKE` / `SECURITY DEFINER`), not network authentication. Run them interactively without `ON_ERROR_STOP` when testing intentionally denied statements.

## 5. Row-level security (RLS)

Because `public.customers.city` is constrained to `'Casablanca'` or `'Nador'`, we can use Row-Level Security so `region_nador` only sees customers in `'Nador'`. Review the steps before applying them:

- **Enable RLS on `public.customers`**: Activates row-level policy enforcement on the table.
- **Grant table `SELECT` to `region_nador`**: Grants the base table `SELECT` privilege required alongside a permissive RLS policy.
- **Create `SELECT` policy (`customers_nador_read`)**: Restricts `region_nador` rows to those where `city = 'Nador'`.
- **Verify row filtering with `SET ROLE region_nador`**: Confirms `'Nador'` rows are returned and `'Casablanca'` rows return zero rows.

| Step | Statement | Purpose |
|---|---|---|
| Enable RLS | `ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;` | Turns on row-level security enforcement for `customers` |
| Grant `SELECT` | `GRANT SELECT ON public.customers TO region_nador;` | Provides table-level read permission required by RLS |
| Create policy | `CREATE POLICY customers_nador_read ... USING (city = 'Nador');` | Filters visible rows for `region_nador` to `'Nador'` |
| Query as `region_nador` | `SELECT ... FROM public.customers ...` | Verifies only `'Nador'` rows are visible |

```sql
-- Step 1: Enable Row-Level Security on public.customers
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;

-- Step 2: Grant table-level SELECT to region_nador
GRANT SELECT ON public.customers TO region_nador;

-- Step 3: Restrict region_nador SELECT access to rows where city = 'Nador'
CREATE POLICY customers_nador_read
    ON public.customers
    FOR SELECT
    TO region_nador
    USING (city = 'Nador');

-- Step 4: Test row filtering as region_nador
SET ROLE region_nador;
SELECT customer_id, full_name, city FROM public.customers; -- only Nador rows
SELECT * FROM public.customers WHERE city = 'Casablanca'; -- zero rows
RESET ROLE;
```

Superusers, roles with `BYPASSRLS`, and (by default) table owners bypass RLS. `FORCE ROW LEVEL SECURITY` can make the table owner subject to RLS (though superusers still bypass it); avoid enabling it without explicit owner policies so administrative tasks and migrations do not break. `USING` filters existing rows for `SELECT`, `UPDATE`, and `DELETE`, while `WITH CHECK` validates rows being inserted or updated. Both table-level `GRANT`s and RLS policies must allow the operation. Views, foreign data wrappers (FDW), `SECURITY DEFINER` routines, and backups/dumps require separate RLS analysis.

## 6. Network access and authentication

Keep local administration on Unix sockets and use `scram-sha-256` over TLS (`hostssl`) for TCP connections. For chapters 5–6, `db-primary` must listen on its private IP. First verify configuration file paths using `SHOW`, then back up before editing. Here is how each configuration stage fits together:

- **Back up and edit `postgresql.conf`**: Creates timestamped `.lab-before-security` backups before setting `listen_addresses`, `password_encryption = 'scram-sha-256'`, and `ssl = on`.
- **Configure `pg_hba.conf`**: Keeps local Unix-socket `peer` rules and adds specific `hostssl` + `scram-sha-256` rules for `atlasshop` from allowed addresses (`127.0.0.1/32` and `192.168.56.12/32`).
- **Validate, restart, and verify listeners**: Checks `pg_hba_file_rules` for syntax/rule errors, restarts PostgreSQL 16 (`main`), and checks `pg_lsclusters` and `ss -ltnp`.
- **Configure UFW host firewall**: Sets default deny incoming / allow outgoing, opens SSH (`22/tcp`) from the management IP and PostgreSQL (`5432/tcp`) from the allowed client IP, and enables UFW.
- **Test real TCP + TLS + SCRAM login**: Connects via `psql` with `sslmode=require` and `-W` to verify authentication, session info, and authorization.

| Stage | Target / Command Area | Purpose |
|---|---|---|
| Backup & `postgresql.conf` | `listen_addresses`, `password_encryption`, `ssl` | Listen on loopback + private IP, enforce SCRAM, enable TLS |
| `pg_hba.conf` | `local ... peer` and `hostssl ... scram-sha-256` | Require TLS and SCRAM for allowed DB/user/IP combinations |
| Rule check & cluster restart | `pg_hba_file_rules`, `pg_ctlcluster`, `pg_lsclusters`, `ss` | Catch HBA errors, apply `listen_addresses`, verify port `5432` |
| UFW firewall | `ufw` rules on ports `22` and `5432` | Restrict network packets reaching the host at the OS level |
| Real client login test | `psql ... sslmode=require -W` | Verify end-to-end TLS, SCRAM auth, and role permissions |

```bash
# Step 1: Back up postgresql.conf and pg_hba.conf before making changes
sudo cp -a /etc/postgresql/16/main/postgresql.conf /etc/postgresql/16/main/postgresql.conf.lab-before-security
sudo cp -a /etc/postgresql/16/main/pg_hba.conf /etc/postgresql/16/main/pg_hba.conf.lab-before-security

# Step 2: Open postgresql.conf for editing
sudoedit /etc/postgresql/16/main/postgresql.conf
```

Set (adjust IP addresses to match your lab VMs and avoid duplicate active directives):

```conf
# Listen on localhost and db-primary private IP
listen_addresses = 'localhost,192.168.56.10'  
# Store and verify passwords using SCRAM-SHA-256
password_encryption = 'scram-sha-256'
# Enable TLS encryption for connections
ssl = on
```

Check `SHOW ssl_cert_file; SHOW ssl_key_file;`—Ubuntu typically configures a local snakeoil certificate by default. Confirm the certificate and key exist and have safe permissions before restarting. Next, edit `sudoedit /etc/postgresql/16/main/pg_hba.conf`, keeping local `peer` entries and placing specific rules before any broader network rules:

```conf
# TYPE  DATABASE  USER                                       ADDRESS         METHOD
# Local Unix socket connections use OS peer authentication
local   all       postgres                                                   peer
local   all       all                                                        peer
# Require SSL (hostssl) and SCRAM-SHA-256 for specific lab roles on atlasshop
hostssl atlasshop analyst_login,cashier_login,region_nador 127.0.0.1/32  scram-sha-256
hostssl atlasshop analyst_login,cashier_login,region_nador 192.168.56.12/32 scram-sha-256
```

Review any existing local replication or loopback rules to make sure no unintended access is permitted, and never add `host all all 0.0.0.0/0 trust`. HBA rules are evaluated top-to-bottom—first match wins, and unmatched connections are rejected. Changing `listen_addresses` requires a cluster restart, whereas HBA-only changes can be reloaded.

```bash
# Step 1: Validate pg_hba.conf rules before restarting
sudo -u postgres psql -X -d postgres -c "SELECT line_number, error FROM pg_hba_file_rules WHERE error IS NOT NULL;"

# Step 2: Restart cluster 16/main so listen_addresses and SSL settings take effect
sudo pg_ctlcluster 16 main restart

# Step 3: Verify cluster status and listening socket on port 5432
pg_lsclusters
sudo ss -ltnp | grep 5432
```

For host firewall protection, inspect `sudo ufw status verbose`. If enabling UFW over SSH, allow your SSH management source first and keep console access available. Example assuming management IP `192.168.56.1` and client IP `192.168.56.12`:

```bash
# Step 1: Set safe default policies (deny incoming, allow outgoing)
sudo ufw default deny incoming
sudo ufw default allow outgoing

# Step 2: Allow SSH from management IP and PostgreSQL TCP port 5432 from client IP
sudo ufw allow from 192.168.56.1 to any port 22 proto tcp
sudo ufw allow from 192.168.56.12 to any port 5432 proto tcp

# Step 3: Enable UFW and list numbered rules
sudo ufw enable
sudo ufw status numbered
```

Review existing firewall rules before enabling UFW on any shared or non-lab machine. Replication traffic is configured in Chapter 5 rather than here.

### Test real login

```bash
# Connect over TCP to atlasshop as analyst_login requiring SSL and prompting for password
psql 'host=127.0.0.1 port=5432 dbname=atlasshop user=analyst_login sslmode=require' -W
```

Run `\conninfo` and `SELECT current_user;`, then verify that an `UPDATE` on `public.products` is denied. Test a wrong password separately to confirm SCRAM authentication rejects invalid credentials. From `db-region`, install `postgresql-client-16` and connect to `192.168.56.10` with the same parameters. Note that `sslmode=require` encrypts traffic in transit without verifying the server's certificate identity—acceptable only for this isolated lab. In production, use a CA-signed certificate with a matching SAN and connect with `sslmode=verify-full sslrootcert=/path/to/ca.crt` and the server hostname. Never expose PostgreSQL or Redis directly to the public internet.

## 7. Logs, monitoring and role lifecycle

In `psql` as `postgres`, these commands cover connection/duration logging, live session/TLS inspection, log tailing, and suspending/restoring a login role:

- **Enable connection and slow-query logging**: Turns on `log_connections`, `log_disconnections`, and `log_min_duration_statement = '500ms'`, then reloads the configuration.
- **Inspect active sessions and TLS status**: Queries `pg_stat_activity` and joins `pg_stat_ssl` to see connected roles, client IPs, session states, and SSL versions.
- **Tail the PostgreSQL log file**: Reads the latest 50 log lines from `/var/log/postgresql/postgresql-16-main.log`.
- **Suspend and restore login access**: Sets `analyst_login` to `NOLOGIN` to block new logins, checks active sessions (with optional termination commented out), and restores `LOGIN` for later exercises.

| Action | Command / View | Purpose |
|---|---|---|
| Enable logging & reload | `ALTER SYSTEM SET ...` + `SELECT pg_reload_conf();` | Record connections, disconnections, and queries $\ge 500\text{ms}$ |
| Inspect active sessions | `pg_stat_activity` | View active `atlasshop` connections, client addresses, and states |
| Inspect SSL sessions | `pg_stat_activity` JOIN `pg_stat_ssl` | Verify whether connections use SSL and which TLS protocol version |
| View recent logs | `sudo tail -n 50 /var/log/postgresql/postgresql-16-main.log` | Check recent server log output from the OS |
| Suspend / restore login | `ALTER ROLE analyst_login NOLOGIN` / `LOGIN` | Block new logins without dropping the role or breaking later chapters |

In `psql` as `postgres`:

```sql
-- Step 1: Enable connection, disconnection, and >=500ms statement logging
ALTER SYSTEM SET log_connections = 'on';
ALTER SYSTEM SET log_disconnections = 'on';
ALTER SYSTEM SET log_min_duration_statement = '500ms';

-- Step 2: Reload configuration to apply ALTER SYSTEM settings
SELECT pg_reload_conf();

-- Step 3: Check active sessions connected to atlasshop
SELECT usename, client_addr, application_name, state
FROM pg_stat_activity
WHERE datname = 'atlasshop';

-- Step 4: Check SSL usage and protocol version per active session
SELECT a.usename, a.client_addr, s.ssl, s.version
FROM pg_stat_activity a
JOIN pg_stat_ssl s USING (pid);
```

```bash
# Step 1: Tail the last 50 lines of the PostgreSQL 16 main cluster log
sudo tail -n 50 /var/log/postgresql/postgresql-16-main.log
```

Avoid broad statement logging in production where queries may include sensitive values, and ensure log permissions and log rotation are configured properly. When a user leaves or access must be suspended, disable new logins and review active sessions before terminating any connections:

```sql
-- Step 1: Block new connections for analyst_login
ALTER ROLE analyst_login NOLOGIN;

-- Step 2: Check whether analyst_login still has active sessions
SELECT pid, usename FROM pg_stat_activity WHERE usename = 'analyst_login';

-- Step 3: Optional in this isolated lab — terminate active sessions for analyst_login
-- SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = 'analyst_login';

-- Step 4: Restore LOGIN so analyst_login remains available for following chapters
ALTER ROLE analyst_login LOGIN; -- restore for later exercises
```

Setting `NOLOGIN` blocks new connections but does not disconnect already-open sessions. `DROP ROLE` fails if the role still owns objects or has remaining dependencies, so transfer ownership and revoke grants deliberately. Rotate passwords regularly and avoid shared login accounts.

## 8. Exercises


Save the following schema definition into `scripts/atlasclinic.sql`:

1. Create a new database named `atlasclinic`.
2. Run `scripts/atlasclinic.sql` on `atlasclinic` to create the `patients`, `doctors`, `appointments`, and `invoices` tables and their columns.
3. Create the non-login group roles `clinic_owner`, `clinic_billing`, and `clinic_reception`.
4. Create the login roles `reception_login`, `billing_login`, and `tangier_lead` with least-privilege attributes and set strong passwords on each login role.
5. Assign role memberships so `reception_login` inherits `clinic_reception` and `billing_login` inherits `clinic_billing`.
6. Transfer ownership of the `atlasclinic` database, the `public` schema, and the `patients`, `doctors`, `appointments`, and `invoices` tables to `clinic_owner`.
7. Revoke default privileges from `PUBLIC` on the `atlasclinic` database, the `public` schema, and existing/future tables and sequences.
8. Grant database `CONNECT` and schema `USAGE` on `public` to `clinic_reception`, `clinic_billing`, and `tangier_lead`.
9. Grant table and column privileges so:
* `clinic_reception` can read `doctor_id`, `full_name`, `specialty`, `consultation_fee`, and `active` on `public.doctors`, and can `SELECT` and `INSERT` on `public.appointments`.
* `clinic_billing` can read `public.appointments` and `public.invoices`, can update only `paid` on `public.invoices`, and cannot read raw `public.patients` rows or modify `public.doctors`.


10. Enable Row-Level Security on `public.patients` and create a policy so `tangier_lead` can only `SELECT` rows where `branch = 'Tangier'`.
11. Configure `postgresql.conf`, `pg_hba.conf`, and UFW so `reception_login`, `billing_login`, and `tangier_lead` can connect over encrypted TCP using SCRAM authentication from allowed addresses.
12. Run positive and negative tests on tables and columns for `reception_login`, `billing_login`, and `tangier_lead`, inspect active sessions and SSL status, and temporarily disable and re-enable `reception_login` without dropping it.




References: [Roles](https://www.postgresql.org/docs/16/user-manag.html), [Privileges](https://www.postgresql.org/docs/16/ddl-priv.html), [RLS](https://www.postgresql.org/docs/16/ddl-rowsecurity.html), [HBA](https://www.postgresql.org/docs/16/auth-pg-hba-conf.html), [Function security](https://www.postgresql.org/docs/16/sql-createfunction.html).