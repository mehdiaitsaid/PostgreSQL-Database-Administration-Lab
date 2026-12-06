\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.products (name,price,stock) VALUES
('USB-C Cable',49.90,100),('Keyboard',299.00,20),('Monitor',1499.00,10);
INSERT INTO public.customers(full_name,email,city) VALUES
('Sample Customer A','a@example.invalid','Casablanca'),
('Sample Customer B','b@example.invalid','Nador');
COMMIT;
