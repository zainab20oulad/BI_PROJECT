-- Olist / 02. Lancer avec psql 14+ dans une session dédiée après creation.sql.
-- Remplace les sources, les commandes préparées, les dimensions et les ventes.
-- Conserve l'historique des contrôles, des rejets et les éventuels scores IA.
-- Exemple : psql -X -d olist_bi -v data_dir=E:/s7/BI_PROJECT/data -f etl.sql
\set ON_ERROR_STOP on
\if :{?data_dir}
\else
\set data_dir 'E:/s7/BI_PROJECT/data'
\endif
\cd :data_dir
BEGIN;
SET LOCAL datestyle = 'ISO, YMD';
SET LOCAL search_path = pg_catalog, pg_temp;
SET LOCAL jit = off;
-- Un fichier par table, un seul flux COPY, et aucun autre écrivain.
-- Le numéro correspond alors au rang CSV, même pour les avis multilignes.
TRUNCATE src.customers, src.geolocation, src.order_items, src.payments, src.reviews,
         src.orders, src.products, src.sellers, src.category_translation RESTART IDENTITY;
\copy src.customers (customer_id, customer_unique_id, customer_zip_code_prefix, customer_city, customer_state) FROM 'olist_customers_dataset.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy src.geolocation (geolocation_zip_code_prefix, geolocation_lat, geolocation_lng, geolocation_city, geolocation_state) FROM 'olist_geolocation_dataset.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy src.order_items (order_id, order_item_id, product_id, seller_id, shipping_limit_date, price, freight_value) FROM 'olist_order_items_dataset.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy src.payments (order_id, payment_sequential, payment_type, payment_installments, payment_value) FROM 'olist_order_payments_dataset.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy src.reviews (review_id, order_id, review_score, review_comment_title, review_comment_message, review_creation_date, review_answer_timestamp) FROM 'olist_order_reviews_dataset.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy src.orders (order_id, customer_id, order_status, order_purchase_timestamp, order_approved_at, order_delivered_carrier_date, order_delivered_customer_date, order_estimated_delivery_date) FROM 'olist_orders_dataset.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy src.products (product_id, product_category_name, product_name_lenght, product_description_lenght, product_photos_qty, product_weight_g, product_length_cm, product_height_cm, product_width_cm) FROM 'olist_products_dataset.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy src.sellers (seller_id, seller_zip_code_prefix, seller_city, seller_state) FROM 'olist_sellers_dataset.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy src.category_translation (product_category_name, product_category_name_english) FROM 'product_category_name_translation.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

-- Chaque lot a son propre identifiant. Aucun ancien rejet n'est supprimé.
SELECT txid_current()::text AS batch_id \gset
DO $$
DECLARE nom text; present boolean;
BEGIN
  FOREACH nom IN ARRAY ARRAY['customers','geolocation','order_items','payments',
      'reviews','orders','products','sellers','category_translation']
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM src.%I)',nom) INTO present;
    IF NOT present THEN RAISE EXCEPTION 'Fichier vide : %', nom; END IF;
  END LOOP;
END $$;

-- Conversions sûres pour les formats du jeu de données.
CREATE OR REPLACE FUNCTION pg_temp.instant(v text) RETURNS timestamp
LANGUAGE plpgsql STRICT AS $$
BEGIN
    IF v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$' THEN RETURN NULL; END IF;
    RETURN v::timestamp;
EXCEPTION WHEN data_exception THEN RETURN NULL;
END $$;
CREATE OR REPLACE FUNCTION pg_temp.montant(v text) RETURNS numeric
LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT CASE WHEN v ~ '^[0-9]{1,12}([.][0-9]{1,2})?$' THEN v::numeric END
$$;
CREATE OR REPLACE FUNCTION pg_temp.entier(v text) RETURNS integer
LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT CASE WHEN v ~ '^[0-9]{1,9}$' THEN v::integer END
$$;

-- 1. Rechargement complet du modèle BI. Aucune suppression en cascade.
TRUNCATE staging.orders, dw.fact_sales, dw.dim_status, dw.dim_geography,
         dw.dim_date, dw.dim_customer, dw.dim_product, dw.dim_seller RESTART IDENTITY;

-- La ville du client ou du vendeur fait foi. Les coordonnées brutes, multiples
-- par préfixe postal, ne sont jamais jointes directement aux articles.
CREATE TEMP TABLE lieux ON COMMIT DROP AS
WITH acteurs AS (
    SELECT 'C' AS role_geo, customer_id AS id, customer_zip_code_prefix AS zip,
           customer_city AS ville, customer_state AS etat FROM src.customers
    UNION ALL
    SELECT 'V', seller_id, seller_zip_code_prefix, seller_city, seller_state FROM src.sellers
)
SELECT role_geo, id, CASE WHEN zip ~ '^[0-9]{1,5}$' THEN lpad(zip,5,'0') END AS zip_code_prefix,
       nullif(lower(btrim(ville)),'') AS city, upper(btrim(etat)) AS state
FROM acteurs;
ALTER TABLE lieux ADD PRIMARY KEY (role_geo,id);

INSERT INTO dw.dim_geography(zip_code_prefix,city,state,region)
SELECT DISTINCT zip_code_prefix, city, state,
       CASE WHEN state IN ('AC','AP','AM','PA','RO','RR','TO') THEN 'North'
            WHEN state IN ('AL','BA','CE','MA','PB','PE','PI','RN','SE') THEN 'Northeast'
            WHEN state IN ('DF','GO','MT','MS') THEN 'Central-West'
            WHEN state IN ('ES','MG','RJ','SP') THEN 'Southeast'
            WHEN state IN ('PR','RS','SC') THEN 'South' END
FROM lieux ORDER BY 1,2,3;
CREATE TEMP TABLE acteurs_geo ON COMMIT DROP AS
SELECT l.role_geo,l.id,g.geography_key
FROM lieux l JOIN dw.dim_geography g USING (zip_code_prefix,city,state);
ALTER TABLE acteurs_geo ADD PRIMARY KEY (role_geo,id);

INSERT INTO dw.dim_customer(customer_id,customer_unique_id)
SELECT customer_id,customer_unique_id FROM src.customers ORDER BY customer_id;
INSERT INTO dw.dim_seller(seller_id)
SELECT seller_id FROM src.sellers ORDER BY seller_id;
INSERT INTO dw.dim_product(product_id,category_pt,category_en,weight_g,length_cm,height_cm,width_cm,photos_qty)
SELECT p.product_id, coalesce(nullif(trim(p.product_category_name),''),'Unknown'),
       coalesce(nullif(trim(t.product_category_name_english),''),nullif(trim(p.product_category_name),''),'Unknown'),
       pg_temp.entier(product_weight_g), pg_temp.entier(product_length_cm),
       pg_temp.entier(product_height_cm), pg_temp.entier(product_width_cm), pg_temp.entier(product_photos_qty)
FROM src.products p LEFT JOIN src.category_translation t USING (product_category_name)
ORDER BY p.product_id;

INSERT INTO dw.dim_status(order_status)
VALUES ('created'),('approved'),('processing'),('invoiced'),('shipped'),
       ('delivered'),('canceled'),('unavailable');

-- 2. Une seule commande par identifiant. Ne jamais multiplier les paiements
-- par les avis. La date de réponse la plus récente détermine la note retenue.
CREATE TEMP TABLE commandes ON COMMIT DROP AS
SELECT o.source_row,o.order_id,o.customer_id,o.order_status,g.geography_key,
       pg_temp.instant(o.order_purchase_timestamp) AS achat,
       pg_temp.instant(o.order_approved_at) AS approbation,
       pg_temp.instant(o.order_delivered_carrier_date) AS remise,
       pg_temp.instant(o.order_delivered_customer_date) AS livraison,
       pg_temp.instant(o.order_estimated_delivery_date) AS estimation,
       k.status_key, row_number() OVER (PARTITION BY o.order_id ORDER BY o.source_row) AS rang
FROM src.orders o
LEFT JOIN acteurs_geo g ON g.role_geo='C' AND g.id=o.customer_id
LEFT JOIN dw.dim_status k USING(order_status);

INSERT INTO staging.rejected_records(batch_id,source_table,source_row,reason,raw_record)
SELECT :'batch_id','orders',o.source_row,
       CASE WHEN nullif(trim(c.order_id),'') IS NULL THEN 'Identifiant absent'
            WHEN c.rang>1 THEN 'Commande en double'
            WHEN c.status_key IS NULL THEN 'Statut inconnu'
            WHEN c.achat IS NULL THEN 'Date achat invalide'
            ELSE 'Client ou géographie introuvable' END, to_jsonb(o)
FROM commandes c JOIN src.orders o USING(source_row)
WHERE nullif(trim(c.order_id),'') IS NULL OR c.rang>1 OR c.status_key IS NULL
      OR c.achat IS NULL OR c.geography_key IS NULL;

INSERT INTO staging.rejected_records(batch_id,source_table,source_row,reason,raw_record)
SELECT :'batch_id','reviews',source_row,'Note hors échelle',to_jsonb(r)
FROM src.reviews r WHERE review_score IS NULL OR review_score !~ '^[1-5]$'
UNION ALL
SELECT :'batch_id','payments',source_row,'Montant invalide',to_jsonb(p)
FROM src.payments p WHERE pg_temp.montant(payment_value) IS NULL;

INSERT INTO staging.orders(order_id,customer_id,order_status,order_purchase_timestamp,
    order_approved_at,order_delivered_carrier_date,order_delivered_customer_date,
    order_estimated_delivery_date,review_score,has_comment,payment_total,customer_geo_key)
WITH avis AS (
    SELECT DISTINCT ON (order_id) order_id,review_score::smallint AS note,
           coalesce(review_comment_message ~ '[^[:space:]]',false) AS commentaire
    FROM src.reviews WHERE review_score ~ '^[1-5]$'
    ORDER BY order_id,pg_temp.instant(review_answer_timestamp) DESC NULLS LAST,review_id,source_row
), paiements AS (
    SELECT order_id, CASE WHEN count(montant)=count(*) THEN sum(montant) END AS total
    FROM (SELECT order_id,pg_temp.montant(payment_value) AS montant FROM src.payments) p GROUP BY order_id
)
SELECT c.order_id,c.customer_id,c.order_status,c.achat,c.approbation,c.remise,c.livraison,
       c.estimation,a.note,a.commentaire,p.total,c.geography_key
FROM commandes c LEFT JOIN avis a USING(order_id) LEFT JOIN paiements p USING(order_id)
WHERE NOT EXISTS (SELECT 1 FROM staging.rejected_records r
    WHERE r.batch_id=:'batch_id' AND r.source_table='orders' AND r.source_row=c.source_row);

-- Une date par jour du calendrier, y compris les jours sans vente.
INSERT INTO dw.dim_date(full_date,day,day_name,month,month_name,quarter,year,year_month,is_weekend)
WITH bornes AS (
    SELECT min(d::date) AS debut, max(d::date) AS fin
    FROM staging.orders o CROSS JOIN LATERAL unnest(ARRAY[order_purchase_timestamp,
        order_approved_at,order_delivered_carrier_date,order_delivered_customer_date,
        order_estimated_delivery_date]) AS t(d)
)
SELECT j::date,extract(day FROM j),
       (ARRAY['lundi','mardi','mercredi','jeudi','vendredi','samedi','dimanche'])[extract(isodow FROM j)::int],
       extract(month FROM j),
       (ARRAY['janvier','février','mars','avril','mai','juin','juillet','août','septembre','octobre',
              'novembre','décembre'])[extract(month FROM j)::int],
       extract(quarter FROM j),extract(year FROM j),to_char(j,'YYYY-MM'),extract(isodow FROM j)>=6
FROM bornes CROSS JOIN LATERAL generate_series(debut::timestamp,fin::timestamp,'1 day') AS cal(j)
ORDER BY j;
ANALYZE staging.orders;
ANALYZE acteurs_geo;
ANALYZE dw.dim_date;
ANALYZE dw.dim_customer;
ANALYZE dw.dim_product;
ANALYZE src.order_items;

-- 3. Résolution des clés et contrôle de chaque ligne de vente.
CREATE TEMP TABLE articles ON COMMIT DROP AS
WITH lignes AS (
    SELECT source_row,order_id,seller_id,product_id,pg_temp.entier(order_item_id) AS numero,
           pg_temp.montant(price) AS prix,pg_temp.montant(freight_value) AS port
    FROM src.order_items
)
SELECT l.*,m.customer_geo_key,g.geography_key AS seller_geo_key,c.customer_key,
       p.product_key,s.seller_key,k.status_key,
       d1.date_key AS achat,d2.date_key AS approbation,d3.date_key AS remise,
       d4.date_key AS livraison,d5.date_key AS estimation,
       m.approval_hours,m.preparation_days,m.transport_days,m.delivery_days,m.delay_days,m.review_score,
       CASE WHEN m.order_id IS NULL THEN 'Commande absente ou rejetée'
            WHEN numero IS NULL OR numero<1 THEN 'Numéro article invalide'
            WHEN prix IS NULL OR port IS NULL THEN 'Prix ou frais de port invalides'
            WHEN p.product_key IS NULL THEN 'Produit inconnu'
            WHEN s.seller_key IS NULL OR g.geography_key IS NULL THEN 'Vendeur ou géographie inconnu'
            WHEN row_number() OVER (PARTITION BY l.order_id,numero ORDER BY
                 (prix IS NOT NULL AND port IS NOT NULL AND p.product_key IS NOT NULL
                  AND g.geography_key IS NOT NULL) DESC,source_row)>1 THEN 'Article en double'
       END AS motif
FROM lignes l
LEFT JOIN staging.v_order_metrics m ON l.order_id=m.order_id
LEFT JOIN dw.dim_customer c ON c.customer_id=m.customer_id
LEFT JOIN dw.dim_status k ON k.order_status=m.order_status
LEFT JOIN dw.dim_product p ON p.product_id=l.product_id
LEFT JOIN dw.dim_seller s ON s.seller_id=l.seller_id
LEFT JOIN acteurs_geo g ON g.role_geo='V' AND g.id=l.seller_id
LEFT JOIN dw.dim_date d1 ON d1.full_date=m.order_purchase_timestamp::date
LEFT JOIN dw.dim_date d2 ON d2.full_date=m.order_approved_at::date
LEFT JOIN dw.dim_date d3 ON d3.full_date=m.order_delivered_carrier_date::date
LEFT JOIN dw.dim_date d4 ON d4.full_date=m.order_delivered_customer_date::date
LEFT JOIN dw.dim_date d5 ON d5.full_date=m.order_estimated_delivery_date::date;

INSERT INTO staging.rejected_records(batch_id,source_table,source_row,reason,raw_record)
SELECT :'batch_id','order_items',source_row,a.motif,to_jsonb(i)
FROM articles a JOIN src.order_items i USING(source_row) WHERE a.motif IS NOT NULL;

INSERT INTO dw.fact_sales(order_id,order_item_id,purchase_date_key,approval_date_key,carrier_date_key,
    delivery_date_key,estimated_date_key,customer_geo_key,seller_geo_key,customer_key,product_key,
    seller_key,status_key,price,freight_value,approval_hours,preparation_days,transport_days,
    delivery_days,delay_days,review_score)
SELECT order_id,numero,achat,approbation,remise,livraison,estimation,customer_geo_key,seller_geo_key,
       customer_key,product_key,seller_key,status_key,prix,port,approval_hours,preparation_days,
       transport_days,delivery_days,delay_days,review_score
FROM articles WHERE motif IS NULL ORDER BY source_row;
ANALYZE dw.fact_sales;

-- 4. Contrôles qualité et rapprochements. Un écart de paiement ne supprime pas la vente.
INSERT INTO staging.data_quality_log(batch_id,source_table,issue_type,affected_rows,treatment_rule)
SELECT :'batch_id',q.* FROM (VALUES
  ('orders','Livraison absente',(SELECT count(*) FROM src.orders WHERE order_delivered_customer_date IS NULL),
   'Conserver la commande et exclure les délais non calculables'),
  ('orders','Livrée sans date',(SELECT count(*) FROM staging.orders WHERE order_status='delivered'
      AND order_delivered_customer_date IS NULL),'Signaler et garder le statut source'),
  ('orders','Préparation négative',(SELECT count(*) FROM commandes WHERE remise<approbation),'Mettre la durée à NULL'),
  ('orders','Transport négatif',(SELECT count(*) FROM commandes WHERE livraison<remise),'Mettre la durée à NULL'),
  ('orders','Chronologie de livraison invalide',(SELECT count(*) FROM commandes
      WHERE livraison<achat OR estimation::date<achat::date),'Ne pas calculer le retard'),
  ('products','Catégorie absente',(SELECT count(*) FROM src.products WHERE nullif(trim(product_category_name),'') IS NULL),
   'Utiliser Unknown'),
  ('products','Traduction absente',(SELECT count(*) FROM src.products p LEFT JOIN src.category_translation t
      USING(product_category_name) WHERE p.product_category_name IS NOT NULL AND t.product_category_name_english IS NULL),
   'Conserver la catégorie portugaise'),
  ('reviews','Commandes avec plusieurs avis',(SELECT count(*) FROM
      (SELECT order_id FROM src.reviews GROUP BY order_id HAVING count(*)>1) x),'Dernière réponse valide, puis identifiant et rang CSV'),
  ('payments','Écart paiement et prix avec port',(SELECT count(*) FROM dw.v_orders
      WHERE payment_total <> merchandise_total + freight_total),'Signaler les différences au centime, sans rejet automatique'),
  ('payments','Comparaison impossible',(SELECT count(*) FROM dw.v_orders
      WHERE payment_total IS NULL OR merchandise_total IS NULL),'Ne pas assimiler une absence à zéro')
) q(src,defaut,n,regle);

CREATE TEMP TABLE bilan ON COMMIT DROP AS
SELECT 'orders' AS source_table,(SELECT count(*) FROM src.orders) AS lues,
       (SELECT count(*) FROM staging.orders) AS chargees,
       (SELECT count(*) FROM staging.rejected_records WHERE batch_id=:'batch_id' AND source_table='orders') AS rejetees
UNION ALL
SELECT 'order_items', (SELECT count(*) FROM src.order_items),(SELECT count(*) FROM dw.fact_sales),
       (SELECT count(*) FROM staging.rejected_records WHERE batch_id=:'batch_id' AND source_table='order_items');
SELECT *,lues=chargees+rejetees AS conforme FROM bilan;

CREATE TEMP TABLE revenus ON COMMIT DROP AS
SELECT sum(prix) AS ca_source_lisible, count(*) FILTER(WHERE prix IS NULL) AS prix_invalides,
       coalesce(sum(prix) FILTER(WHERE motif IS NOT NULL),0) AS ca_rejete,
       (SELECT sum(price) FROM dw.fact_sales) AS ca_entrepot
FROM articles;
SELECT *,prix_invalides=0 AND ca_source_lisible=ca_entrepot AS egalite_ca_integrale FROM revenus;

-- En cas de rejet, distinguer le montant rejeté du CA effectivement chargé.
-- Un prix illisible empêche de certifier le CA brut, même si les lignes se rapprochent.
DO $$
BEGIN
    IF EXISTS (SELECT FROM bilan WHERE lues<>chargees+rejetees OR chargees=0) THEN
        RAISE EXCEPTION 'Rapprochement des lignes impossible ou chargement vide';
    END IF;
    IF EXISTS (SELECT FROM revenus WHERE ca_source_lisible IS DISTINCT FROM ca_entrepot+ca_rejete) THEN
        RAISE EXCEPTION 'Écart de CA inexpliqué';
    END IF;
    IF EXISTS (SELECT FROM revenus WHERE prix_invalides>0 OR ca_rejete<>0) THEN
        RAISE WARNING 'CA brut non certifié : consulter les rejets du lot';
    END IF;
    IF EXISTS (SELECT FROM staging.orders o LEFT JOIN dw.dim_geography g
               ON o.customer_geo_key=g.geography_key WHERE g.geography_key IS NULL) THEN
        RAISE EXCEPTION 'Clé géographique client absente ou inconnue';
    END IF;
END $$;
SELECT batch_id,source_table,issue_type,affected_rows,treatment_rule
FROM staging.data_quality_log WHERE batch_id=:'batch_id' ORDER BY source_table,issue_type;
COMMIT;
