# Chapter 3 — PL/pgSQL programming for DBAs

[Course home](../README.md) · [Previous](01-installation-and-first-database.md) · [Next](03-database-security.md)

## Situation

AtlasShop has multiple checkout requests at the same time. The database must prevent overselling, calculate order totals, automate stock updates and record changes in prices. SQL describes data operations; PL/pgSQL adds variables, control flow, error handling and reusable routines. Prefer a single set-based SQL statement where it solves the problem clearly.

On db-primary, open `sudo -u postgres psql -X -d atlasshop`. Chapters assume chapter 1 data exists. Run examples in order; the reusable routines are supplied in [02-plpgsql.sql](../scripts/02-plpgsql.sql).

## 1. First anonymous block

```sql
DO $$
BEGIN
    RAISE NOTICE 'Welcome to AtlasShop';
END;
$$;
```

Expected: a notice and `DO`. `DO` executes an anonymous block once. `$$` is dollar quoting, separating the body from the surrounding SQL. `BEGIN ... END` groups procedural statements; it does not begin or commit a SQL transaction. Statements end with semicolons. A named delimiter such as `$body$` works too.

General block structure:

```sql
DO $body$
DECLARE
    v_shop text := 'AtlasShop';
    v_count bigint;
    c_low_stock CONSTANT integer := 25;
BEGIN
    SELECT count(*) INTO v_count FROM products WHERE stock < c_low_stock;
    RAISE NOTICE '% has % low-stock products', v_shop, v_count;
END;
$body$;
```

`DECLARE` is optional, `BEGIN` and `END` are required. `:=` assigns a value; `SELECT ... INTO` assigns a result to variables; `%` in a notice is replaced by an argument. Here, two products start below 25. A notice is informational and is not an exception.

## 2. Variables and types

```sql
DO $$
DECLARE
    v_name products.name%TYPE;
    v_product products%ROWTYPE;
    v_record record;
BEGIN
    SELECT name INTO STRICT v_name FROM products WHERE name='Keyboard';
    SELECT * INTO STRICT v_product FROM products WHERE name=v_name;
    SELECT count(*) AS n, avg(price) AS avg_price INTO v_record FROM products;
    RAISE NOTICE 'Product % costs %; count %', v_product.name, v_product.price, v_record.n;
END;
$$;
```

| Type | Use |
|---|---|
| `integer`, `bigint` | Counts and IDs |
| `numeric` | Exact currency amounts |
| `text`, `boolean`, `timestamptz` | Names, flags, timestamps |
| `%TYPE` | Reuse the type of a column |
| `%ROWTYPE` | Complete row of a specific table |
| `record` | Row of dynamically determined shape |

`INTO STRICT` requires exactly one row. Without STRICT, a query with no rows sets targets to NULL, and a multirow query takes one row (not predictable without ordering). `FOUND` reflects the success of certain preceding statements; check it immediately.

## 3. IF, CASE and loops

```sql
DO $$
DECLARE v_stock integer; v_state text; i integer := 1; p record;
BEGIN
    SELECT stock INTO v_stock FROM products WHERE name='Monitor';
    IF v_stock = 0 THEN
        RAISE NOTICE 'Out of stock';
    ELSIF v_stock < 25 THEN
        RAISE NOTICE 'Reorder required';
    ELSE
        RAISE NOTICE 'Stock OK';
    END IF;
    v_state := CASE WHEN v_stock < 25 THEN 'LOW' ELSE 'OK' END;
    RAISE NOTICE 'State: %', v_state;
    FOR n IN 1..3 LOOP
        RAISE NOTICE 'FOR %', n;
    END LOOP;
    WHILE i <= 2 LOOP
        RAISE NOTICE 'WHILE %', i;
        i := i+1;
    END LOOP;
    LOOP
        EXIT WHEN i >= 5;
        i := i+1;
    END LOOP;
    FOR p IN SELECT name,stock FROM products ORDER BY product_id LOOP
        CONTINUE WHEN p.stock >= 25;
        RAISE NOTICE 'Reorder % (stock %)', p.name,p.stock;
    END LOOP;
END;
$$;
```

Use `IS NULL`, not `= NULL`, for missing values. Use set-based `UPDATE ... WHERE ...` rather than a loop issuing thousands of updates where possible.

## 4. Exceptions, diagnostics and dynamic SQL

```sql
DO $$
DECLARE v_message text; v_rows bigint;
BEGIN
    BEGIN
        INSERT INTO products(name,price,stock) VALUES ('Invalid',-1,1);
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        RAISE NOTICE 'Validation failed: %', v_message;
    END;
    PERFORM 1 FROM products WHERE name='Keyboard';
    IF FOUND THEN RAISE NOTICE 'Keyboard exists'; END IF;
    UPDATE products SET stock=stock WHERE name='Keyboard';
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'Rows updated: %', v_rows;
END;
$$;
```

A caught exception rolls back database changes made inside that nested block, not the outer block. Avoid silently catching `WHEN OTHERS`; it may hide serious failures. `PERFORM` discards a query's result.

```sql
DO $$
DECLARE v_count bigint; v_table text := 'products'; v_min numeric := 100;
BEGIN
    EXECUTE format('SELECT count(*) FROM public.%I WHERE price >= $1',v_table)
    INTO v_count USING v_min;
    RAISE NOTICE 'Products at least 100 MAD: %',v_count;
END;
$$;
```

`%I` safely quotes identifiers; `USING` binds data values. Whitelist allowed identifiers for user-facing routines. Never concatenate untrusted values into SQL text. Ordinary static SQL is preferred whenever the table name is fixed.

## 5. Stored functions, procedures and triggers

Read and load the supplied implementation once (exit psql first):

```bash
sudo -u postgres psql -X -d atlasshop -v ON_ERROR_STOP=1 -f - < scripts/02-plpgsql.sql
sudo -u postgres psql -X -d atlasshop
```

### 5.1 Functions

A function returns a value, row or set of rows and can be invoked in SQL. The script implements `order_total` and `place_order`. A simplified total calculation illustrates the signature:

```sql
CREATE OR REPLACE FUNCTION public.order_total(p_order_id bigint)
RETURNS numeric LANGUAGE plpgsql STABLE AS $$
DECLARE v_total numeric;
BEGIN
    SELECT COALESCE(sum(quantity*unit_price),0) INTO v_total
    FROM public.order_items WHERE order_id=p_order_id;
    RETURN v_total;
END;
$$;
```

`STABLE` is appropriate for a read-only lookup whose result can depend on database contents; a write function is `VOLATILE` (the default). `IMMUTABLE` is for functions that always return the same result for the same arguments, regardless of database state.

```sql
CREATE FUNCTION public.low_stock(p_threshold integer DEFAULT 25)
RETURNS TABLE(id bigint, product_name text, available integer)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    RETURN QUERY SELECT p.product_id,p.name,p.stock FROM public.products p
    WHERE p.stock < p_threshold;
END;
$$;
SELECT * FROM public.low_stock();
```

For a simple query, a `LANGUAGE sql` function may be clearer than PL/pgSQL.

### 5.2 Atomic checkout

```sql
SELECT public.place_order(1,1,2) AS new_order_id \gset
SELECT public.order_total(:new_order_id);
SELECT stock FROM products WHERE product_id=1;
SELECT * FROM order_items WHERE order_id=:new_order_id;
```

On a fresh seed, total = 99.80 and stock = 98. `place_order` validates quantity, executes an atomic conditional UPDATE to reserve stock, creates the order, then inserts the line with the captured price. PostgreSQL row locks serialize concurrent updates of the same product. If a later insertion fails, all changes from the failed statement are rolled back. This is safer than checking stock and updating it separately. The example covers one product per order; multi-item orders should lock products in a consistent order and handle retries/deadlocks.

```sql
SELECT public.place_order(1,1,100000); -- expected exception
SELECT stock FROM products WHERE product_id=1; -- unchanged
SELECT public.place_order(999999,1,1); -- foreign key failure; stock change rolls back
SELECT stock FROM products WHERE product_id=1; -- unchanged
```

### 5.3 Procedures

Procedures are invoked with `CALL`. `restock_product` validates a quantity and updates inventory without returning a scalar.

```sql
CALL public.restock_product(1,10);
SELECT stock FROM products WHERE product_id=1;
```

Expected stock 108 after the earlier successful checkout. Procedure transaction control is possible only in permitted CALL/DO contexts (e.g. a top-level CALL outside an explicit transaction block); functions cannot independently commit or roll back. This lab deliberately leaves transaction control to the caller.

### 5.4 Triggers and audit

The supplied `audit_price_change()` function returns `trigger`; `OLD` is the previous row and `NEW` the updated row. The trigger is AFTER UPDATE, runs per row and only when the price actually changes.

```sql
UPDATE products SET price=279.00 WHERE name='Keyboard';
SELECT product_id,old_price,new_price,changed_by,changed_at FROM price_audit;
UPDATE products SET price=279.00 WHERE name='Keyboard';
SELECT count(*) FROM price_audit;
```

Expected: one audit row (299.00 to 279.00), no duplicate for an unchanged value. A BEFORE row trigger can modify NEW or return NULL to skip the row; an AFTER trigger's return value is ignored. `TG_OP` identifies INSERT/UPDATE/DELETE. The audit is transactional: a rollback also removes its audit rows. It is not tamper-proof and does not capture failed attempts. Chapter 3 protects audit permissions.

## 6. Explicit cursors

A cursor allows incremental retrieval from a query result. It is useful for large result sets processed in chunks; often a set-based query or an implicit `FOR ... IN SELECT` is simpler.

```sql
DO $$
DECLARE
    c_products CURSOR (p_limit integer) FOR
        SELECT product_id,name,stock FROM products WHERE stock < p_limit ORDER BY product_id;
    v_row record;
BEGIN
    OPEN c_products(25);
    LOOP
        FETCH c_products INTO v_row;
        EXIT WHEN NOT FOUND;
        RAISE NOTICE 'Reorder %: %',v_row.name,v_row.stock;
    END LOOP;
    CLOSE c_products;
END;
$$;
```

A function can return a `refcursor` to a client in the same transaction:

```sql
CREATE FUNCTION public.open_stock_cursor(p_cursor refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $$
BEGIN
    OPEN p_cursor FOR SELECT name,stock FROM public.products ORDER BY name;
    RETURN p_cursor;
END;
$$;
BEGIN;
SELECT public.open_stock_cursor('stock_cur');
FETCH FORWARD 2 FROM stock_cur;
FETCH ALL FROM stock_cur;
CLOSE stock_cur;
COMMIT;
```

Ordinary cursors close at transaction end; opening in autocommit and fetching afterward fails. Do not leave transactions open during lengthy interactive work.

## 7. Concurrent checkout exercise

First create a fresh disposable product with stock 3 and note its ID (`RETURNING product_id`). In two sessions, use that ID instead of `<id>`:

```sql
INSERT INTO products(name,price,stock) VALUES ('Race test',10,3) RETURNING product_id;
```

Session A: `BEGIN; SELECT place_order(1,<id>,2);` (do not commit yet). Session B: `SELECT place_order(2,<id>,2);` waits for A's lock. Session A: `COMMIT;`. B then fails for insufficient stock. Verify stock 1 and only one successful order for this product. Leave the synthetic evidence in place or restore a snapshot. To inspect blocked sessions use chapter 4's activity queries.

## 8. Exercises

1. Write a function returning products whose price is between two inputs; reject inverted ranges.
2. Write a BEFORE INSERT trigger on a disposable table to normalize whitespace; test it with a rollback.
3. Extend checkout to multiple products on a separate copy, ensuring no partial order survives a failed item.
4. Compare a cursor-based report with `GROUP BY` and explain which is preferable for aggregation.

References: [PL/pgSQL](https://www.postgresql.org/docs/16/plpgsql.html), [Control structures](https://www.postgresql.org/docs/16/plpgsql-control-structures.html), [Cursors](https://www.postgresql.org/docs/16/plpgsql-cursors.html), [Triggers](https://www.postgresql.org/docs/16/plpgsql-trigger.html).
