-- Olist | 01 - Structure PostgreSQL 14+
-- Exécuter dans une base UTF-8 déjà créée (ex. olist_bi), avant etl.sql.
-- Compatible avec la version initiale du projet. Aucun DROP ni TRUNCATE.
-- Les nouvelles contraintes vérifient aussi les anciennes lignes. En cas
-- d'incompatibilité, la transaction entière est annulée, sans correction implicite.
BEGIN;
SET LOCAL search_path = pg_catalog;
CREATE SCHEMA IF NOT EXISTS src;
CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS dw;

-- 1. Sources brutes : ordre et orthographe des en-têtes CSV conservés.
-- Le texte permet de contrôler les valeurs avant conversion, y compris les codes postaux.
-- olist_customers_dataset.csv
CREATE TABLE IF NOT EXISTS src.customers (
    customer_id text,
    customer_unique_id text,
    customer_zip_code_prefix text,
    customer_city text,
    customer_state text
);

-- olist_geolocation_dataset.csv
CREATE TABLE IF NOT EXISTS src.geolocation (
    geolocation_zip_code_prefix text,
    geolocation_lat text,
    geolocation_lng text,
    geolocation_city text,
    geolocation_state text
);

-- olist_order_items_dataset.csv
CREATE TABLE IF NOT EXISTS src.order_items (
    order_id text,
    order_item_id text,
    product_id text,
    seller_id text,
    shipping_limit_date text,
    price text,
    freight_value text
);

-- olist_order_payments_dataset.csv
CREATE TABLE IF NOT EXISTS src.payments (
    order_id text,
    payment_sequential text,
    payment_type text,
    payment_installments text,
    payment_value text
);

-- olist_order_reviews_dataset.csv
CREATE TABLE IF NOT EXISTS src.reviews (
    review_id text,
    order_id text,
    review_score text,
    review_comment_title text,
    review_comment_message text,
    review_creation_date text,
    review_answer_timestamp text
);

-- olist_orders_dataset.csv
CREATE TABLE IF NOT EXISTS src.orders (
    order_id text,
    customer_id text,
    order_status text,
    order_purchase_timestamp text,
    order_approved_at text,
    order_delivered_carrier_date text,
    order_delivered_customer_date text,
    order_estimated_delivery_date text
);

-- olist_products_dataset.csv
CREATE TABLE IF NOT EXISTS src.products (
    product_id text,
    product_category_name text,
    product_name_lenght text,
    product_description_lenght text,
    product_photos_qty text,
    product_weight_g text,
    product_length_cm text,
    product_height_cm text,
    product_width_cm text
);

-- olist_sellers_dataset.csv
CREATE TABLE IF NOT EXISTS src.sellers (
    seller_id text,
    seller_zip_code_prefix text,
    seller_city text,
    seller_state text
);

-- product_category_name_translation.csv
CREATE TABLE IF NOT EXISTS src.category_translation (
    product_category_name text,
    product_category_name_english text
);

-- Le premier enregistrement de chaque fichier porte le numéro 1 (hors en-tête).
-- Avec une ancienne base, les numéros attribués aux lignes préexistantes ne
-- prouvent pas leur ordre CSV. Recharger les fichiers par etl.sql avant audit.
DO $sources$
DECLARE
    nom text;
BEGIN
    FOREACH nom IN ARRAY ARRAY['customers','geolocation','order_items','payments',
        'reviews','orders','products','sellers','category_translation']
    LOOP
        EXECUTE format('ALTER TABLE src.%I ADD COLUMN IF NOT EXISTS
                        source_row bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY', nom);
    END LOOP;
END
$sources$;

-- 2. Préparation et traçabilité.
-- Une ligne par enregistrement rejeté, même si plusieurs règles échouent.
-- source_row = rang de l'enregistrement CSV hors en-tête, pas numéro de
-- ligne physique (les commentaires peuvent contenir des retours à la ligne).
CREATE TABLE IF NOT EXISTS staging.rejected_records (
    reject_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id text NOT NULL,
    source_table text NOT NULL,
    source_row bigint NOT NULL CHECK (source_row > 0),
    reason text NOT NULL,
    raw_record jsonb NOT NULL,
    rejected_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (batch_id, source_table, source_row)
);

-- Une anomalie n'implique pas forcément un rejet. Les contrôles se recoupent :
-- ne pas sommer affected_rows pour calculer le nombre de lignes rejetées.
CREATE TABLE IF NOT EXISTS staging.data_quality_log (
    quality_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id text NOT NULL,
    source_table text NOT NULL,
    issue_type text NOT NULL,
    affected_rows bigint NOT NULL CHECK (affected_rows >= 0),
    treatment_rule text NOT NULL,
    checked_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (batch_id, source_table, issue_type)
);

-- Instantané validé et conservé : une ligne par commande, même sans article.
-- Remplacer les données dans la même transaction que les faits. Ne pas vider
-- cette table en fin de traitement : dw.v_orders la lit pour couvrir toutes les commandes
-- valides, y compris celles sans article associé.
-- Retenir un seul avis et agréger les paiements séparément avant la jointure.
CREATE TABLE IF NOT EXISTS staging.orders (
    order_id text PRIMARY KEY,
    customer_id text NOT NULL,
    order_status text NOT NULL,
    order_purchase_timestamp timestamp NOT NULL,
    order_approved_at timestamp,
    order_delivered_carrier_date timestamp,
    order_delivered_customer_date timestamp,
    order_estimated_delivery_date timestamp,
    review_score smallint CHECK (review_score BETWEEN 1 AND 5),
    has_comment boolean,
    payment_total numeric(16,2)
);

-- Résoudre la géographie du client pendant le chargement, y compris sans article.
-- Colonne ajoutée séparément pour les bases initialisées par la version précédente.
ALTER TABLE staging.orders ADD COLUMN IF NOT EXISTS customer_geo_key integer;

-- 3. Dimensions. Les clés techniques sont générées par PostgreSQL.
CREATE TABLE IF NOT EXISTS dw.dim_date (
    date_key integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_date date NOT NULL UNIQUE,
    day smallint NOT NULL CHECK (day BETWEEN 1 AND 31),
    day_name text NOT NULL,
    month smallint NOT NULL CHECK (month BETWEEN 1 AND 12),
    month_name text NOT NULL,
    quarter smallint NOT NULL CHECK (quarter BETWEEN 1 AND 4),
    year smallint NOT NULL,
    year_month varchar(7) NOT NULL, -- AAAA-MM
    is_weekend boolean NOT NULL
);

CREATE TABLE IF NOT EXISTS dw.dim_customer (
    customer_key integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id text NOT NULL UNIQUE,
    customer_unique_id text NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_customer_unique ON dw.dim_customer (customer_unique_id);

CREATE TABLE IF NOT EXISTS dw.dim_seller (
    seller_key integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    seller_id text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS dw.dim_product (
    product_key integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id text NOT NULL UNIQUE,
    category_pt text NOT NULL DEFAULT 'Unknown',
    category_en text NOT NULL DEFAULT 'Unknown',
    weight_g integer CHECK (weight_g >= 0),
    length_cm integer CHECK (length_cm >= 0),
    height_cm integer CHECK (height_cm >= 0),
    width_cm integer CHECK (width_cm >= 0),
    photos_qty integer CHECK (photos_qty >= 0)
);

-- Un préfixe postal peut correspondre à plusieurs villes.
CREATE TABLE IF NOT EXISTS dw.dim_geography (
    geography_key integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    zip_code_prefix varchar(5) NOT NULL,
    city text NOT NULL,
    state varchar(2) NOT NULL,
    region text NOT NULL,
    UNIQUE (zip_code_prefix, city, state)
);

CREATE TABLE IF NOT EXISTS dw.dim_status (
    status_key integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_status text NOT NULL UNIQUE
);

-- Les huit statuts observés dans cette édition historique d'Olist.
-- Ajouter explicitement tout nouveau statut avant d'intégrer une autre édition.
DO $status$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint
                   WHERE conrelid = 'dw.dim_status'::regclass AND conname = 'ck_olist_status') THEN
        ALTER TABLE dw.dim_status ADD CONSTRAINT ck_olist_status
            CHECK (order_status IN ('created', 'approved', 'processing', 'invoiced',
                                    'shipped', 'delivered', 'canceled', 'unavailable'));
    END IF;
END
$status$;

-- 4. Grain : un article dans une commande. Ne jamais rendre order_id seul unique.
CREATE TABLE IF NOT EXISTS dw.fact_sales (
    sales_key bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id text NOT NULL,
    order_item_id integer NOT NULL CHECK (order_item_id > 0),
    purchase_date_key integer NOT NULL REFERENCES dw.dim_date,
    approval_date_key integer REFERENCES dw.dim_date,
    carrier_date_key integer REFERENCES dw.dim_date,
    delivery_date_key integer REFERENCES dw.dim_date,
    estimated_date_key integer REFERENCES dw.dim_date,
    customer_geo_key integer NOT NULL REFERENCES dw.dim_geography,
    seller_geo_key integer NOT NULL REFERENCES dw.dim_geography,
    customer_key integer NOT NULL REFERENCES dw.dim_customer,
    product_key integer NOT NULL REFERENCES dw.dim_product,
    seller_key integer NOT NULL REFERENCES dw.dim_seller,
    status_key integer NOT NULL REFERENCES dw.dim_status,
    price numeric(14,2) NOT NULL CHECK (price >= 0),
    freight_value numeric(14,2) NOT NULL CHECK (freight_value >= 0),
    -- Mesures de commande répétées : dédupliquer par commande avant agrégation.
    approval_hours numeric(12,4),
    preparation_days numeric(12,4),
    transport_days numeric(12,4),
    delivery_days integer,
    delay_days integer, -- négatif si livraison en avance
    is_late boolean GENERATED ALWAYS AS (delay_days > 0) STORED,
    review_score smallint CHECK (review_score BETWEEN 1 AND 5),
    UNIQUE (order_id, order_item_id),
    CHECK (delivery_date_key IS NOT NULL OR delivery_days IS NULL),
    CHECK (delay_days IS NULL OR (delivery_date_key IS NOT NULL AND estimated_date_key IS NOT NULL))
);

-- Les dates sont nécessaires mais ne suffisent pas : une chronologie incohérente
-- donne NULL pour l'intervalle concerné. delay_days reste signé (avance possible).
-- Ces contrôles s'appliquent aussi si la table existait avant cette version.
DO $durations$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint
                   WHERE conrelid = 'dw.fact_sales'::regclass AND conname = 'ck_sales_durations') THEN
        ALTER TABLE dw.fact_sales ADD CONSTRAINT ck_sales_durations CHECK (
            (approval_hours IS NULL OR
                (approval_date_key IS NOT NULL AND approval_hours >= 0 AND approval_hours <> 'NaN'))
            AND (preparation_days IS NULL OR
                (approval_date_key IS NOT NULL AND carrier_date_key IS NOT NULL
                 AND preparation_days >= 0 AND preparation_days <> 'NaN'))
            AND (transport_days IS NULL OR
                (carrier_date_key IS NOT NULL AND delivery_date_key IS NOT NULL
                 AND transport_days >= 0 AND transport_days <> 'NaN'))
            AND (delivery_days IS NULL OR delivery_days >= 0)
        );
    END IF;
END
$durations$;

CREATE INDEX IF NOT EXISTS ix_sales_purchase ON dw.fact_sales (purchase_date_key);
CREATE INDEX IF NOT EXISTS ix_sales_product ON dw.fact_sales (product_key);
CREATE INDEX IF NOT EXISTS ix_sales_seller ON dw.fact_sales (seller_key, order_id);
CREATE INDEX IF NOT EXISTS ix_sales_geo ON dw.fact_sales (customer_geo_key);

-- 5. Une définition commune des durées pour l'ETL des faits et les vues.
-- Les trois premiers intervalles sont calculés à la seconde, puis arrondis.
-- Pour la livraison et la promesse, comparer les jours calendaires locaux.
-- Les dates originales restent disponibles pour journaliser les anomalies.
CREATE OR REPLACE VIEW staging.v_order_metrics AS
SELECT o.order_id, o.customer_id, o.customer_geo_key, o.order_status,
       o.order_purchase_timestamp, o.order_approved_at, o.order_delivered_carrier_date,
       o.order_delivered_customer_date, o.order_estimated_delivery_date,
       o.review_score, o.has_comment, o.payment_total,
       CASE WHEN order_approved_at >= order_purchase_timestamp THEN
           round(extract(epoch FROM order_approved_at - order_purchase_timestamp) / 3600, 4)
       END AS approval_hours,
       CASE WHEN order_delivered_carrier_date >= order_approved_at THEN
           round(extract(epoch FROM order_delivered_carrier_date - order_approved_at) / 86400, 4)
       END AS preparation_days,
       CASE WHEN order_delivered_customer_date >= order_delivered_carrier_date THEN
           round(extract(epoch FROM order_delivered_customer_date - order_delivered_carrier_date) / 86400, 4)
       END AS transport_days,
       CASE WHEN order_delivered_customer_date >= order_purchase_timestamp THEN
           order_delivered_customer_date::date - order_purchase_timestamp::date
       END AS delivery_days,
       -- L'estimation est une promesse calendaire, parfois datée de minuit.
       CASE WHEN order_delivered_customer_date >= order_purchase_timestamp
                 AND order_estimated_delivery_date::date >= order_purchase_timestamp::date THEN
           order_delivered_customer_date::date - order_estimated_delivery_date::date
       END AS delay_days
FROM staging.orders AS o;

-- Compter les commandes et calculer les notes ici, jamais sur les articles répétés.
-- Une commande sans article a un volume nul et un montant inconnu. Pour le panier
-- moyen des ventes, filtrer item_count > 0. Pour L09, garder toutes les commandes.
CREATE OR REPLACE VIEW dw.v_orders AS
WITH items AS (
    SELECT order_id, count(*) AS item_count, count(DISTINCT seller_key) AS seller_count,
           sum(price) AS merchandise_total, sum(freight_value) AS freight_total
    FROM dw.fact_sales
    GROUP BY order_id
)
SELECT m.*, c.customer_key, c.customer_unique_id, g.state AS customer_state,
       g.city AS customer_city, g.region AS customer_region,
       coalesce(i.item_count, 0) AS item_count, coalesce(i.seller_count, 0) AS seller_count,
       i.merchandise_total, i.freight_total,
       m.delay_days > 0 AS is_late,
       (m.order_status = 'delivered' AND m.delay_days IS NOT NULL) AS eligible_for_punctuality,
       (m.order_status = 'delivered' AND m.delivery_days IS NOT NULL) AS eligible_for_delivery_duration,
       -- Clés communes aux deux grains, même pour les commandes sans article.
       d.date_key AS purchase_date_key, s.status_key
FROM staging.v_order_metrics AS m
LEFT JOIN items AS i USING (order_id)
LEFT JOIN dw.dim_customer AS c ON c.customer_id = m.customer_id
LEFT JOIN dw.dim_geography AS g ON g.geography_key = m.customer_geo_key
LEFT JOIN dw.dim_date AS d ON d.full_date = m.order_purchase_timestamp::date
LEFT JOIN dw.dim_status AS s ON s.order_status = m.order_status;

-- Un vendeur ne reçoit que le CA de ses articles. L'avis et le retard sont
-- associés à la commande entière, une fois par vendeur, sans attribution causale.
CREATE OR REPLACE VIEW dw.v_order_sellers AS
WITH pairs AS (
    SELECT order_id, seller_key, sum(price) AS seller_revenue, count(*) AS item_count,
           CASE WHEN min(seller_geo_key) = max(seller_geo_key)
                THEN min(seller_geo_key) END AS seller_geo_key
    FROM dw.fact_sales
    GROUP BY order_id, seller_key
)
SELECT p.*, s.seller_id, g.state AS seller_state,
       m.order_status, m.order_purchase_timestamp, m.review_score,
       m.delay_days, m.delay_days > 0 AS is_late,
       (m.order_status = 'delivered' AND m.delay_days IS NOT NULL) AS eligible_for_punctuality
FROM pairs AS p
JOIN staging.v_order_metrics AS m USING (order_id)
JOIN dw.dim_seller AS s ON s.seller_key = p.seller_key
LEFT JOIN dw.dim_geography AS g ON g.geography_key = p.seller_geo_key;

COMMIT;
