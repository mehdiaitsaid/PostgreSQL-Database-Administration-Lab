#!/usr/bin/env python3
"""Run on db-region. Read only public catalog fields from primary, cache locally.
Requires: python3-psycopg2, python3-redis (Ubuntu packages).
Secrets: libpq PGPASSFILE or ~/.pgpass, Redis ACL password via getpass.
"""
import argparse
import getpass
import json
import os
import time
import psycopg2
import redis

DSN = os.environ.get('ATLAS_DSN', 'host=192.168.56.10 port=5432 dbname=atlasshop user=analyst_login sslmode=require connect_timeout=3')
TTL = 30

def load_product(product_id):
    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute('SELECT product_id,name,price FROM public.products WHERE product_id=%s', (product_id,))
            row = cur.fetchone()
    conn.close()
    if row is None:
        return None
    return {'id': row[0], 'name': row[1], 'price_mad': str(row[2])}

def get_product(client, product_id):
    key = f'atlas:product:{product_id}'
    try:
        value = client.get(key)
        if value is not None:
            return 'HIT', json.loads(value)
    except (redis.RedisError, ValueError):
        return 'BYPASS', load_product(product_id)
    value = load_product(product_id)
    if value is not None:
        try:
            client.setex(key, TTL, json.dumps(value))
        except redis.RedisError:
            pass
    return 'MISS', value

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('product_id', type=int)
    parser.add_argument('--invalidate', action='store_true', help='Delete this cache key after an already committed primary update')
    args = parser.parse_args()
    if args.product_id <= 0:
        parser.error('product_id must be positive')
    password = getpass.getpass('Redis atlas ACL password: ')
    client = redis.Redis(host='127.0.0.1', port=6379, username='atlas', password=password,
                         decode_responses=True, socket_timeout=1, socket_connect_timeout=1)
    if args.invalidate:
        client.delete(f'atlas:product:{args.product_id}')
    for _ in range(2):
        start = time.perf_counter()
        source, data = get_product(client, args.product_id)
        print(source, f'{(time.perf_counter()-start)*1000:.2f} ms', data)

if __name__ == '__main__':
    main()
