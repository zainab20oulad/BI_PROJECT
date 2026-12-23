-- Olist | Publication du test historique dans PostgreSQL 14+
-- Après creation.sql, etl.sql et la section 13 du notebook.
-- pgAdmin : ouvrir dans olist_bi et exécuter en entier (F5). Le serveur local
-- doit pouvoir lire le CSV. Le notebook utilise aussi ce script via psql.
-- Aucune suppression. Un lot incomplet ou incohérent ne remplace pas le précédent.
BEGIN;
SET LOCAL search_path = pg_catalog, pg_temp;
SET LOCAL lock_timeout = '8s';
SET LOCAL datestyle = 'ISO, YMD';

-- Une ligne par commande. L'ETL recharge staging.orders par TRUNCATE.
-- On valide donc les références dans la transaction sans FK vers le staging.
CREATE TABLE IF NOT EXISTS dw.score_mecontentement (
    order_id text PRIMARY KEY CHECK (order_id ~ '^[0-9a-f]{32}$'),
    prediction_score numeric(13,12) NOT NULL CHECK (prediction_score BETWEEN 0 AND 1),
    delivery_date date NOT NULL,
    predicted_class smallint NOT NULL CHECK (predicted_class IN (0,1)),
    risk_level_order smallint NOT NULL CHECK (risk_level_order BETWEEN 1 AND 4),
    risk_level text NOT NULL,
    already_reviewed_at_delivery boolean NOT NULL,
    review_score_at_delivery smallint CHECK (review_score_at_delivery BETWEEN 1 AND 5),
    followup_queue text NOT NULL,
    recommended_action text NOT NULL CHECK (btrim(recommended_action) <> ''),
    daily_priority_rank integer CHECK (daily_priority_rank > 0),
    model_version text NOT NULL CHECK (btrim(model_version) <> ''),
    cohort text NOT NULL CHECK (btrim(cohort) <> ''),
    date_calcul timestamptz NOT NULL,
    origine_date_calcul text NOT NULL CHECK (origine_date_calcul IN ('modele','export_estime')),
    charge_le timestamptz NOT NULL DEFAULT transaction_timestamp(),
    CHECK (risk_level = (ARRAY['Faible','Modéré','Élevé','Critique'])[risk_level_order]),
    CHECK ((predicted_class = 1) = (risk_level_order >= 3)),
    CHECK (already_reviewed_at_delivery = (review_score_at_delivery IS NOT NULL)),
    CHECK (already_reviewed_at_delivery = (daily_priority_rank IS NULL)),
    CHECK (followup_queue = CASE WHEN review_score_at_delivery IS NULL THEN 'Prévention'
                                 WHEN review_score_at_delivery <= 2 THEN 'Réclamation'
                                 ELSE 'Avis déjà reçu' END)
);
COMMENT ON COLUMN dw.score_mecontentement.prediction_score IS
    'Score brut de la forêt pour une note de 1 ou 2, non calibré.';
COMMENT ON COLUMN dw.score_mecontentement.date_calcul IS
    'Calcul UTC. Si origine_date_calcul = export_estime, horodatage du fichier historique.';

-- Les contraintes et la clé sont vérifiées dès le chargement temporaire.
CREATE TEMP TABLE scores_import (LIKE dw.score_mecontentement INCLUDING ALL) ON COMMIT DROP;
-- Le notebook fournit le vrai instant du calcul. Pour le CSV historique,
-- la date de dernière écriture est la seule approximation disponible.
DO $lot$
DECLARE
    instant timestamptz := nullif(current_setting('olist.calculated_at',true),'')::timestamptz;
    origine text := 'modele';
BEGIN
    IF instant IS NULL THEN
        instant := (pg_stat_file('E:/s7/BI_PROJECT/data/fact_predictions.csv')).modification;
        origine := 'export_estime';
    END IF;
    EXECUTE format('ALTER TABLE pg_temp.scores_import ALTER COLUMN date_calcul SET DEFAULT %L::timestamptz, ALTER COLUMN origine_date_calcul SET DEFAULT %L',instant,origine);
END $lot$;

COPY pg_temp.scores_import (
    order_id, prediction_score, delivery_date, predicted_class, risk_level_order,
    risk_level, already_reviewed_at_delivery, review_score_at_delivery, followup_queue,
    recommended_action, daily_priority_rank, model_version, cohort
) FROM 'E:/s7/BI_PROJECT/data/fact_predictions.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8');

LOCK TABLE dw.score_mecontentement IN SHARE ROW EXCLUSIVE MODE;
DO $controle$
BEGIN
    IF (SELECT count(*) FROM pg_temp.scores_import) <> 14139 THEN
        RAISE EXCEPTION 'Le test historique exige 14 139 commandes uniques.';
    END IF;
    IF EXISTS (SELECT FROM pg_temp.scores_import
               WHERE cohort <> 'test_historique' OR model_version <> 'olist-19-v1'
                  OR (prediction_score >= 0.206623363603822) <> (predicted_class = 1)) THEN
        RAISE EXCEPTION 'Cohorte, version du modèle ou seuil incohérent.';
    END IF;
    IF EXISTS (SELECT FROM pg_temp.scores_import s LEFT JOIN dw.v_orders o USING (order_id)
               WHERE o.order_status IS DISTINCT FROM 'delivered'
                  OR o.order_delivered_customer_date::date IS DISTINCT FROM s.delivery_date) THEN
        RAISE EXCEPTION 'Commande absente, non livrée ou date incompatible avec dw.v_orders.';
    END IF;
    IF EXISTS (SELECT FROM (
        SELECT daily_priority_rank, row_number() OVER (
            PARTITION BY delivery_date ORDER BY prediction_score DESC, order_id
        ) AS attendu FROM pg_temp.scores_import WHERE NOT already_reviewed_at_delivery
    ) r WHERE r.daily_priority_rank <> r.attendu) THEN
        RAISE EXCEPTION 'Rang de prévention incorrect.';
    END IF;
    IF EXISTS (SELECT FROM dw.score_mecontentement d
               LEFT JOIN pg_temp.scores_import s USING (order_id)
               WHERE s.order_id IS NULL OR s.cohort <> d.cohort OR s.model_version <> d.model_version) THEN
        RAISE EXCEPTION 'Le périmètre existant diffère du lot. Examiner les données avant publication.';
    END IF;
END $controle$;

-- Un rejeu identique conserve les horodatages. Un calcul réel peut préciser
-- une estimation, sans qu'un rejeu du fichier dégrade un horodatage réel.
INSERT INTO dw.score_mecontentement AS d
SELECT * FROM pg_temp.scores_import
ON CONFLICT (order_id) DO UPDATE SET
    prediction_score = excluded.prediction_score, predicted_class = excluded.predicted_class,
    delivery_date = excluded.delivery_date, risk_level_order = excluded.risk_level_order,
    risk_level = excluded.risk_level, already_reviewed_at_delivery = excluded.already_reviewed_at_delivery,
    review_score_at_delivery = excluded.review_score_at_delivery, followup_queue = excluded.followup_queue,
    recommended_action = excluded.recommended_action, daily_priority_rank = excluded.daily_priority_rank,
    date_calcul = excluded.date_calcul, origine_date_calcul = excluded.origine_date_calcul,
    charge_le = excluded.charge_le
WHERE (excluded.origine_date_calcul = 'modele' AND d.origine_date_calcul = 'export_estime')
   OR (excluded.date_calcul > d.date_calcul AND excluded.origine_date_calcul = d.origine_date_calcul);

-- Toute tentative de publier des valeurs anciennes ou différentes est vérifiée.
DO $verification$
BEGIN
    IF EXISTS (
        SELECT FROM pg_temp.scores_import s LEFT JOIN dw.score_mecontentement d USING (order_id)
        WHERE ROW(s.order_id,s.prediction_score,s.delivery_date,s.predicted_class,s.risk_level_order,
                  s.risk_level,s.already_reviewed_at_delivery,s.review_score_at_delivery,s.followup_queue,
                  s.recommended_action,s.daily_priority_rank,s.model_version,s.cohort)
           IS DISTINCT FROM
              ROW(d.order_id,d.prediction_score,d.delivery_date,d.predicted_class,d.risk_level_order,
                  d.risk_level,d.already_reviewed_at_delivery,d.review_score_at_delivery,d.followup_queue,
                  d.recommended_action,d.daily_priority_rank,d.model_version,d.cohort)
    ) THEN RAISE EXCEPTION 'Le lot relu diffère du fichier. Publication annulée.'; END IF;
END $verification$;
COMMIT;

SELECT count(*) AS commandes, count(DISTINCT order_id) AS uniques,
       sum(predicted_class) AS alertes, count(*) FILTER (WHERE risk_level_order=4) AS critiques,
       sum(predicted_class) FILTER (WHERE NOT already_reviewed_at_delivery) AS prevention,
       count(*) FILTER (WHERE followup_queue='Réclamation') AS reclamations,
       min(date_calcul) AS date_calcul, min(origine_date_calcul) AS origine
FROM dw.score_mecontentement;
