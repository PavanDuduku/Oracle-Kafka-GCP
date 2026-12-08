--- This script runs as the shop user and populates the tables with some random data. It is intended for development and testing purposes only.

BEGIN
  FOR i IN 1 .. 200 LOOP
    INSERT INTO shop.products (sku, name, unit_price, weight_kg, active)
    VALUES ('SKU-' || LPAD(i, 5, '0'), 'Product ' || i,
            ROUND(DBMS_RANDOM.VALUE(1, 500), 2),
            DBMS_RANDOM.VALUE(0.1, 25),           -- full precision, no scale
            CASE WHEN MOD(i, 10) = 0 THEN 0 ELSE 1 END);
  END LOOP;

  FOR i IN 1 .. 5000 LOOP
    INSERT INTO shop.customers (email, full_name, country, created_at, updated_at)
    VALUES ('customer' || i || '@example.com', 'Customer ' || i,
            CASE MOD(i, 4) WHEN 0 THEN 'GB' WHEN 1 THEN 'IE' WHEN 2 THEN 'FR' ELSE 'DE' END,
            SYSTIMESTAMP - NUMTODSINTERVAL(DBMS_RANDOM.VALUE(0, 730), 'DAY'),
            SYSTIMESTAMP);
  END LOOP;

  FOR i IN 1 .. 20000 LOOP
    INSERT INTO shop.orders (customer_id, product_id, quantity, amount, status, order_date)
    VALUES (TRUNC(DBMS_RANDOM.VALUE(1, 5001)), TRUNC(DBMS_RANDOM.VALUE(1, 201)),
            TRUNC(DBMS_RANDOM.VALUE(1, 6)), ROUND(DBMS_RANDOM.VALUE(5, 2500), 2),
            'COMPLETE', SYSDATE - DBMS_RANDOM.VALUE(0, 730));
  END LOOP;

  COMMIT;
END;
/

EXIT;
