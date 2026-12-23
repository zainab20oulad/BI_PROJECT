-- Olist / Contrôles en lecture seule, PostgreSQL 14+
-- Bloc 1 après creation.sql. Bloc 2 après le chargement complet des neuf CSV
-- de cette édition (sans filtre de statut). Une base vide doit échouer au bloc 2.

-- 1. Structure attendue.
WITH controles(controle, attendu, observe) AS (
    VALUES
    ('Tables sources', 9, (SELECT count(*) FROM pg_tables WHERE schemaname = 'src')),
    ('Identifiants source automatiques', 9, (SELECT count(*) FROM information_schema.columns
        WHERE table_schema = 'src' AND column_name = 'source_row' AND identity_generation = 'ALWAYS')),
    ('Vues BI', 3, (SELECT count(*) FROM pg_views WHERE (schemaname, viewname) IN
        (('staging','v_order_metrics'), ('dw','v_orders'), ('dw','v_order_sellers')))),
    ('Dimensions', 6, (SELECT count(*) FROM pg_tables
                       WHERE schemaname = 'dw' AND left(tablename, 4) = 'dim_')),
    ('Clés étrangères de fact_sales', 11, (SELECT count(*) FROM pg_constraint
        WHERE conrelid = 'dw.fact_sales'::regclass AND contype = 'f')),
    ('Contrôles des statuts et des durées', 2, (SELECT count(*) FROM pg_constraint
        WHERE convalidated AND (conrelid, conname) IN (
          ('dw.dim_status'::regclass, 'ck_olist_status'),
          ('dw.fact_sales'::regclass, 'ck_sales_durations'))))
)
SELECT *, observe = attendu AS conforme FROM controles;

-- 2. Les valeurs de référence ci-dessous proviennent des fichiers Olist du projet.
-- Les montants et effectifs fixes sont des repères propres à cette édition.
WITH commandes AS MATERIALIZED (SELECT * FROM dw.v_orders),
vendeurs AS MATERIALIZED (SELECT * FROM dw.v_order_sellers),
controles(controle, attendu, observe) AS (
    VALUES
    ('Commandes distinctes', 99441, (SELECT count(DISTINCT order_id) FROM commandes)),
    ('Lignes de la vue commandes', 99441, (SELECT count(*) FROM commandes)),
    ('Commandes sans article', 775, (SELECT count(*) FROM commandes o
        WHERE NOT EXISTS (SELECT FROM dw.fact_sales f WHERE f.order_id=o.order_id))),
    ('Clés de commande non résolues', 0, (SELECT count(*) FROM commandes o
        WHERE o.purchase_date_key IS NULL OR o.status_key IS NULL OR o.customer_key IS NULL
           OR o.customer_geo_key IS NULL OR o.customer_unique_id IS NULL)),
    ('Articles dont les clés diffèrent de la commande', 0, (SELECT count(*) FROM dw.fact_sales f
        JOIN commandes o USING (order_id)
        WHERE (f.purchase_date_key,f.status_key,f.customer_geo_key,f.customer_key)
            IS DISTINCT FROM (o.purchase_date_key,o.status_key,o.customer_geo_key,o.customer_key))),
    ('Commandes annulées', 625, (SELECT count(*) FROM commandes WHERE order_status = 'canceled')),
    ('Annulations sans article', 164, (SELECT count(*) FROM commandes
        WHERE order_status = 'canceled' AND item_count = 0)),
    ('Commandes évaluées', 98673, (SELECT count(review_score) FROM commandes)),
    ('Commandes sans État client', 0, (SELECT count(*) FROM commandes WHERE customer_state IS NULL)),
    ('Articles', 112650, (SELECT count(*) FROM dw.fact_sales)),
    ('CA source (R$)', 13591643.70, (SELECT sum(price::numeric) FROM src.order_items)),
    ('CA articles (R$)', 13591643.70, (SELECT sum(price) FROM dw.fact_sales)),
    ('CA commandes (R$)', 13591643.70, (SELECT sum(merchandise_total) FROM commandes)),
    ('CA vendeurs (R$)', 13591643.70, (SELECT sum(seller_revenue) FROM vendeurs)),
    ('Couples commande–vendeur', 100010, (SELECT count(*) FROM vendeurs)),
    ('Articles sans commande préparée', 0, (SELECT count(*) FROM dw.fact_sales f
        WHERE NOT EXISTS (SELECT 1 FROM staging.orders o WHERE o.order_id = f.order_id))),
    ('Retards différents entre commande et article', 0, (SELECT count(*) FROM dw.fact_sales f
        JOIN commandes o USING (order_id) WHERE f.delay_days IS DISTINCT FROM o.delay_days)),
    ('Clés géographiques client non résolues', 0, (SELECT count(*) FROM staging.orders o
        LEFT JOIN dw.dim_geography g ON g.geography_key=o.customer_geo_key WHERE g.geography_key IS NULL)),
    ('Délais éligibles incohérents', 0, (SELECT count(*) FROM commandes WHERE
        eligible_for_punctuality AND NOT eligible_for_delivery_duration)),
    ('CA des articles moins CA source (R$)', 0, (
        SELECT (SELECT sum(price) FROM dw.fact_sales) - (SELECT sum(price::numeric) FROM src.order_items)))
)
SELECT *, observe IS NOT DISTINCT FROM attendu AS conforme FROM controles;
