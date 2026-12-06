\set ON_ERROR_STOP on
CREATE OR REPLACE FUNCTION public.order_total(p_order_id bigint)
RETURNS numeric LANGUAGE plpgsql STABLE AS $$
DECLARE v_total numeric;
BEGIN
    SELECT COALESCE(sum(quantity * unit_price),0) INTO v_total
    FROM public.order_items WHERE order_id=p_order_id;
    RETURN v_total;
END;
$$;
CREATE OR REPLACE FUNCTION public.place_order(p_customer bigint, p_product bigint, p_qty integer)
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE v_price numeric; v_order bigint;
BEGIN
    IF p_qty IS NULL OR p_qty <= 0 THEN
        RAISE EXCEPTION 'Quantity must be positive' USING ERRCODE='22023';
    END IF;
    UPDATE public.products SET stock=stock-p_qty, updated_at=now()
    WHERE product_id=p_product AND stock>=p_qty RETURNING price INTO v_price;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product unavailable or insufficient stock' USING ERRCODE='P0001';
    END IF;
    INSERT INTO public.orders(customer_id) VALUES (p_customer) RETURNING order_id INTO v_order;
    INSERT INTO public.order_items(order_id,product_id,quantity,unit_price)
    VALUES (v_order,p_product,p_qty,v_price);
    RETURN v_order;
END;
$$;
CREATE OR REPLACE PROCEDURE public.restock_product(p_product bigint,p_qty integer)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_qty IS NULL OR p_qty<=0 THEN RAISE EXCEPTION 'Invalid restock quantity'; END IF;
    UPDATE public.products SET stock=stock+p_qty,updated_at=now() WHERE product_id=p_product;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product not found'; END IF;
END;
$$;
CREATE TABLE public.price_audit (
    audit_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id bigint NOT NULL,
    old_price numeric(12,2) NOT NULL,
    new_price numeric(12,2) NOT NULL,
    changed_by text NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE OR REPLACE FUNCTION public.audit_price_change()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public.price_audit(product_id,old_price,new_price,changed_by)
    VALUES (NEW.product_id,OLD.price,NEW.price,current_user);
    RETURN NEW;
END;
$$;
CREATE TRIGGER products_price_audit AFTER UPDATE OF price ON public.products
FOR EACH ROW WHEN (OLD.price IS DISTINCT FROM NEW.price)
EXECUTE FUNCTION public.audit_price_change();
