\pset pager off
SELECT now(), current_database(), pg_is_in_recovery(), pg_postmaster_start_time();
SELECT pg_size_pretty(pg_database_size(current_database())) AS database_size;
SELECT schemaname,relname,pg_size_pretty(pg_total_relation_size(relid)) AS total_size,
       n_live_tup,n_dead_tup,last_autovacuum,last_autoanalyze
FROM pg_stat_user_tables ORDER BY pg_total_relation_size(relid) DESC;
SELECT datname,numbackends,xact_commit,xact_rollback,blks_read,blks_hit,deadlocks,
       round(100.0*blks_hit/NULLIF(blks_hit+blks_read,0),2) AS shared_buffer_hit_pct
FROM pg_stat_database WHERE datname=current_database();
SELECT pid,usename,state,wait_event_type,wait_event,now()-xact_start AS transaction_age,
       pg_blocking_pids(pid) AS blockers
FROM pg_stat_activity WHERE datname=current_database() AND pid<>pg_backend_pid();
SELECT name,setting,unit FROM pg_settings WHERE name IN
('shared_buffers','work_mem','max_connections','autovacuum','data_checksums','wal_level');
SELECT count(*) AS negative_stock FROM public.products WHERE stock<0;
SELECT count(*) AS orphan_orders FROM public.orders o LEFT JOIN public.customers c USING(customer_id)
WHERE c.customer_id IS NULL;
SELECT count(*) AS orphan_items FROM public.order_items i LEFT JOIN public.orders o USING(order_id)
LEFT JOIN public.products p USING(product_id) WHERE o.order_id IS NULL OR p.product_id IS NULL;
