-- OLIST   /   03   ANALYSE DÉCISIONNELLE   /   PostgreSQL 14+
-- Exécuter après creation.sql et etl.sql. Chaque requête est autonome et en lecture seule.
-- A01 à A09 : questions du sujet. A10 à A14 : compléments du dictionnaire des 50 indicateurs.
-- Les commentaires chiffrés décrivent les CSV Olist 2016–2018 livrés avec le projet.
-- Montants en réaux brésiliens (R$), hors port sauf mention explicite.
-- CA de contrôle = somme des prix de tous les articles, sans filtre de statut.
-- Taux en %, calculés avant arrondi. NULL = information absente ou ratio non défini.

-- =====================================================================
-- A01. Ventes mensuelles et variations par rapport au mois précédent
-- V01–V04, V06–V10. Axe temporel : mois d'achat.
-- V02 compte toutes les commandes. V03 et V07 utilisent les commandes avec articles.
-- Le calendrier conserve les mois sans vente. LAG porte sur le mois civil précédent.
-- Les variations brutes des mois limites sont à interpréter avec prudence.
-- En novembre 2017, le CA atteint 1 010 271,37 R$, en hausse de 52,10 % sur octobre.
-- Les commandes progressent de 62,90 % tandis que le panier moyen recule de 6,75 % : la hausse vient du volume.
WITH mois AS (
    SELECT date_trunc('month', order_purchase_timestamp)::date AS mois,
           count(*) AS commandes,
           count(*) FILTER (WHERE item_count > 0) AS commandes_avec_articles,
           sum(item_count) AS articles,
           sum(merchandise_total) AS ca
    FROM dw.v_orders
    GROUP BY 1
), calendrier AS (
    SELECT dt::date AS mois
    FROM generate_series((SELECT min(mois)::timestamp FROM mois),
                         (SELECT max(mois)::timestamp FROM mois), interval '1 month') AS g(dt)
), serie AS (
    SELECT c.mois, coalesce(m.commandes, 0) AS commandes,
           coalesce(m.commandes_avec_articles, 0) AS commandes_avec_articles,
           coalesce(m.articles, 0) AS articles, coalesce(m.ca, 0) AS ca,
           m.ca / NULLIF(m.commandes_avec_articles, 0) AS panier
    FROM calendrier c LEFT JOIN mois m USING (mois)
), comparaisons AS (
    SELECT *, lag(ca) OVER w AS ca_prec, lag(commandes) OVER w AS commandes_prec,
           lag(panier) OVER w AS panier_prec
    FROM serie WINDOW w AS (ORDER BY mois)
)
SELECT mois, ca, commandes, commandes_avec_articles, articles,
       round(panier, 2) AS panier_moyen,
       round(articles / NULLIF(commandes_avec_articles, 0), 2) AS articles_par_commande,
       round(ca / NULLIF(articles, 0), 2) AS prix_moyen_article,
       round(100 * (ca - ca_prec) / NULLIF(ca_prec, 0), 2) AS evolution_ca_pct,
       round(100.0 * (commandes - commandes_prec) / NULLIF(commandes_prec, 0), 2) AS evolution_commandes_pct,
       round(100 * (panier - panier_prec) / NULLIF(panier_prec, 0), 2) AS evolution_panier_pct
FROM comparaisons ORDER BY mois;

-- A02. Les dix premières catégories et leur contribution au CA total (V01, V05)
-- La fenêtre calcule le total de toutes les catégories avant LIMIT, y compris Unknown.
-- La catégorie health_beauty arrive en tête avec 9,26 % du CA, devant watches_gifts à 8,87 %.
-- Le panier de watches_gifts atteint 214,26 R$ contre 142,45 R$ pour health_beauty, ce qui compense en partie son volume plus faible.
WITH categories AS (
    SELECT p.category_en AS categorie, sum(f.price) AS ca,
           count(DISTINCT f.order_id) AS commandes
    FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
    GROUP BY p.category_en
)
SELECT categorie, ca, commandes,
       round(100 * ca / NULLIF(sum(ca) OVER (), 0), 2) AS part_ca_pct,
       round(ca / NULLIF(commandes, 0), 2) AS panier_categorie
FROM categories ORDER BY ca DESC, categorie LIMIT 10;

-- A03. CA par État du client et catégorie, sous-totaux par État et total général
-- V01–V03. Les commandes distinctes sont recomptées à chaque niveau du ROLLUP.
-- Une commande multicatégorie compte une seule fois dans le sous-total de son État.
-- Les clients de São Paulo (SP) génèrent 5 202 955,05 R$ sur les 13 591 643,70 R$ du marché.
-- Le panier de cet État est de 125,75 R$, inférieur aux 137,75 R$ observés au niveau national.
SELECT CASE GROUPING(g.state, p.category_en)
           WHEN 3 THEN 'Total général' WHEN 1 THEN 'Sous-total État' ELSE 'Détail'
       END AS niveau,
       g.state AS etat_client, p.category_en AS categorie,
       sum(f.price) AS ca, count(DISTINCT f.order_id) AS commandes_avec_articles,
       round(sum(f.price) / NULLIF(count(DISTINCT f.order_id), 0), 2) AS panier_moyen
FROM dw.fact_sales f
JOIN dw.dim_geography g ON g.geography_key = f.customer_geo_key
JOIN dw.dim_product p USING (product_key)
GROUP BY ROLLUP (g.state, p.category_en)
ORDER BY GROUPING(g.state), g.state, GROUPING(p.category_en), ca DESC, p.category_en;

-- =====================================================================
-- A04. Qualité de livraison par État du client (L01–L08)
-- Durée = livraison moins achat. Retard = livraison moins estimation, en jours calendaires.
-- Les deux dénominateurs diffèrent si la promesse est absente ou incohérente.
-- À São Paulo, 4,49 % des livraisons arrivent en retard, contre 12,11 % à Rio de Janeiro.
-- Malgré ce taux plus faible, São Paulo totalise 1 820 retards contre 1 495 à Rio, ce qui justifie de suivre aussi les volumes.
WITH etats AS (
    SELECT customer_state AS etat_client,
           count(delivery_days) FILTER (WHERE order_status = 'delivered') AS durees_valides,
           avg(delivery_days) FILTER (WHERE order_status = 'delivered') AS duree,
           count(*) FILTER (WHERE eligible_for_punctuality) AS livraisons_evaluables,
           count(*) FILTER (WHERE eligible_for_punctuality AND is_late) AS retards,
           avg(delay_days) FILTER (WHERE eligible_for_punctuality AND is_late) AS retard_moyen,
           count(*) FILTER (WHERE eligible_for_punctuality AND delay_days > 7) AS retards_severes
    FROM dw.v_orders GROUP BY customer_state
)
SELECT etat_client, durees_valides, round(duree, 2) AS delai_moyen_j,
       livraisons_evaluables, retards,
       round(100.0 * retards / NULLIF(livraisons_evaluables, 0), 2) AS taux_retard_pct,
       round(100.0 * (livraisons_evaluables - retards) / NULLIF(livraisons_evaluables, 0), 2) AS a_temps_pct,
       round(retard_moyen, 2) AS retard_moyen_si_retard_j,
       round(100.0 * retards_severes / NULLIF(livraisons_evaluables, 0), 2) AS retard_sup_7j_pct
FROM etats ORDER BY taux_retard_pct DESC NULLS LAST, etat_client;

-- A05. Cinq États les moins bien servis, classés par taux de retard non arrondi
-- À égalité, priorité au plus grand volume de retards, puis ordre alphabétique.
-- Alagoas affiche le taux le plus élevé, avec 85 retards sur 397 livraisons évaluables (21,41 %).
-- Parmi ces cinq États, le Ceará compte le plus de retards (176) et le Sergipe affiche le retard moyen le plus long (16,20 jours).
WITH etats AS (
    SELECT customer_state AS etat_client, count(*) AS livraisons_evaluables,
           count(*) FILTER (WHERE is_late) AS retards,
           avg(delay_days) FILTER (WHERE is_late) AS retard_moyen
    FROM dw.v_orders
    WHERE eligible_for_punctuality AND customer_state IS NOT NULL
    GROUP BY customer_state
)
SELECT etat_client, livraisons_evaluables, retards,
       round(100.0 * retards / livraisons_evaluables, 2) AS taux_retard_pct,
       round(retard_moyen, 2) AS retard_moyen_si_retard_j
FROM etats
ORDER BY 100.0 * retards / livraisons_evaluables DESC, retards DESC, etat_client
LIMIT 5;

-- =====================================================================
-- A06. Satisfaction selon la ponctualité (C03, C04, C05)
-- Deux groupes de commandes livrées, évaluables et notées. Une seule note par commande.
-- Les commandes à temps obtiennent 4,29 sur 5 en moyenne, contre 2,27 pour les commandes en retard.
-- L’écart de 2,02 points indique une association entre retard et satisfaction, sans isoler l’effet du vendeur ou du produit.
WITH notes AS (
    SELECT count(*) FILTER (WHERE NOT is_late) AS avis_a_temps,
           count(*) FILTER (WHERE is_late) AS avis_en_retard,
           avg(review_score) FILTER (WHERE NOT is_late) AS note_a_temps,
           avg(review_score) FILTER (WHERE is_late) AS note_en_retard
    FROM dw.v_orders
    WHERE eligible_for_punctuality AND review_score IS NOT NULL
)
SELECT avis_a_temps, round(note_a_temps, 3) AS note_a_temps,
       avis_en_retard, round(note_en_retard, 3) AS note_en_retard,
       round(note_a_temps - note_en_retard, 3) AS ecart_points
FROM notes;

-- A07. Notes par tranche de retard (C06, C02)
-- Une livraison en avance rejoint la classe zéro jour de retard.
-- Le mécontentement passe de 32,13 % pour un retard de 1 à 3 jours à 67,68 % pour un retard de 4 à 7 jours.
-- Au-delà de 7 jours, 79,29 % des avis sont négatifs, ce qui justifie de tester une intervention dès le quatrième jour.
WITH tranches AS (
    SELECT CASE WHEN delay_days <= 0 THEN 0 WHEN delay_days <= 3 THEN 1
                WHEN delay_days <= 7 THEN 2 ELSE 3 END AS classe, review_score
    FROM dw.v_orders WHERE eligible_for_punctuality AND review_score IS NOT NULL
)
SELECT CASE classe WHEN 0 THEN 'À temps ou en avance' WHEN 1 THEN '1 à 3 jours'
                   WHEN 2 THEN '4 à 7 jours' ELSE 'Plus de 7 jours' END AS tranche,
       count(*) AS avis, round(avg(review_score), 3) AS note_moyenne,
       round(100.0 * count(*) FILTER (WHERE review_score <= 2) / count(*), 2) AS mecontentement_pct
FROM tranches GROUP BY classe ORDER BY classe;

-- =====================================================================
-- A08. Classement des vendeurs par CA à l'intérieur de leur État (S01–S05, S07)
-- Une ligne par couple commande–vendeur dans la vue. La part porte sur le CA national.
-- Le premier vendeur de São Paulo réalise 229 472,63 R$ sur 1 132 commandes, contre 222 776,05 R$ sur 358 commandes pour le premier de Bahia.
-- Ces CA proches recouvrent des volumes très différents, avec un montant par commande sensiblement plus élevé à Bahia pour ces deux vendeurs.
WITH vendeurs AS (
    SELECT seller_state AS etat_vendeur, seller_id, sum(seller_revenue) AS ca,
           count(*) AS commandes, count(review_score) AS avis, avg(review_score) AS note,
           count(*) FILTER (WHERE eligible_for_punctuality) AS evaluables,
           count(*) FILTER (WHERE eligible_for_punctuality AND is_late) AS retards
    FROM dw.v_order_sellers GROUP BY seller_state, seller_id
)
SELECT etat_vendeur, rank() OVER (PARTITION BY etat_vendeur ORDER BY ca DESC) AS rang_etat,
       seller_id, ca, round(100 * ca / NULLIF(sum(ca) OVER (), 0), 3) AS part_ca_national_pct,
       commandes, avis, round(note, 3) AS note_moyenne,
       round(100.0 * retards / NULLIF(evaluables, 0), 2) AS taux_retard_pct
FROM vendeurs ORDER BY etat_vendeur, rang_etat, seller_id;

-- A09. Vendeurs à surveiller (S06). Seuil de 20 commandes et note brute < 3 sur 5.
-- Les commandes sans avis comptent dans le volume mais pas dans la moyenne.
-- Sept vendeurs sur les 818 ayant au moins 20 commandes affichent une note moyenne inférieure à 3, soit 0,86 %.
-- Le vendeur le moins bien noté obtient 1,263 sur 5 pour 19 avis, et les commandes partagées doivent être vérifiées avant de lui attribuer un incident.
SELECT seller_id, seller_state AS etat_vendeur, count(*) AS commandes,
       count(review_score) AS avis, round(avg(review_score), 3) AS note_moyenne,
       sum(seller_revenue) AS ca,
       round(100.0 * count(*) FILTER (WHERE eligible_for_punctuality AND is_late)
             / NULLIF(count(*) FILTER (WHERE eligible_for_punctuality), 0), 2) AS taux_retard_pct
FROM dw.v_order_sellers
GROUP BY seller_id, seller_state
HAVING count(*) >= 20 AND avg(review_score) < 3
ORDER BY avg(review_score), commandes DESC, seller_id;

-- =====================================================================
-- COMPLÉMENTS DU DICTIONNAIRE
-- A10. Annulations, absence de date et coût du transport (L09–L13)
-- Sur 99 441 commandes, 625 sont annulées et 2 965 n’ont pas de date de livraison.
-- Les frais de port représentent 16,57 % de la valeur des articles, soit 22,82 R$ par commande avec articles.
-- Les deux premiers taux portent sur toutes les commandes, même sans article.
SELECT count(*) AS commandes,
       count(*) FILTER (WHERE order_status = 'canceled') AS annulations,
       round(100.0 * count(*) FILTER (WHERE order_status = 'canceled')
             / NULLIF(count(*), 0), 2) AS annulation_pct,
       count(*) FILTER (WHERE order_delivered_customer_date IS NULL) AS sans_date_livraison,
       round(100.0 * count(*) FILTER (WHERE order_delivered_customer_date IS NULL)
             / NULLIF(count(*), 0), 2) AS sans_date_livraison_pct,
       sum(freight_total) AS port_total, round(avg(freight_total), 2) AS port_moyen_par_commande,
       round(100 * sum(freight_total) / NULLIF(sum(merchandise_total), 0), 2) AS port_sur_ca_pct
FROM dw.v_orders;

-- A11. Durée de chaque étape logistique (L14–L16)
-- La durée moyenne de transport atteint 9,33 jours, contre 2,86 jours pour la préparation.
-- Ces deux moyennes portent sur des effectifs différents et ne doivent pas être additionnées pour reconstituer le délai global.
-- Moyennes par intervalle valide. Les effectifs peuvent différer entre les étapes.
SELECT count(approval_hours) AS approbations, round(avg(approval_hours), 2) AS approbation_h,
       count(preparation_days) AS preparations, round(avg(preparation_days), 2) AS preparation_j,
       count(transport_days) AS transports, round(avg(transport_days), 2) AS transport_j
FROM dw.v_orders;

-- A12. Avis et mécontentement (C01, C02, C07–C10)
-- Les notes de 1 ou 2 représentent 14,69 % des avis retenus.
-- Cette proportion atteint 78,02 % parmi les commandes évaluées sans date de livraison, ce qui justifie leur maintien dans la satisfaction globale.
-- Les avis des commandes non livrées sont conservés. Seul C08 est limité au statut livré.
SELECT count(review_score) AS avis, round(avg(review_score), 3) AS note_moyenne,
       round(100.0 * count(*) FILTER (WHERE review_score <= 2)
             / NULLIF(count(review_score), 0), 2) AS mecontentement_pct,
       round(100.0 * count(*) FILTER (WHERE review_score >= 4)
             / NULLIF(count(review_score), 0), 2) AS avis_positifs_pct,
       round(100.0 * count(review_score) FILTER (WHERE order_status = 'delivered')
             / NULLIF(count(*) FILTER (WHERE order_status = 'delivered'), 0), 2) AS couverture_livrees_pct,
       round(100.0 * count(*) FILTER (WHERE order_delivered_customer_date IS NULL AND review_score <= 2)
             / NULLIF(count(review_score) FILTER (WHERE order_delivered_customer_date IS NULL), 0), 2)
             AS mecontentement_sans_date_pct,
       round(100.0 * count(review_score) FILTER (WHERE has_comment)
             / NULLIF(count(review_score), 0), 2) AS avis_avec_message_pct
FROM dw.v_orders;

-- A13. Nombre et proportion de vendeurs à surveiller (S06, S08)
-- Le seuil de 20 commandes retient 818 vendeurs pour l’évaluation.
-- Les sept vendeurs à surveiller peuvent faire l’objet d’une revue individuelle des commandes et des avis.
WITH qualifies AS (
    SELECT seller_id, avg(review_score) AS note
    FROM dw.v_order_sellers GROUP BY seller_id HAVING count(*) >= 20
)
SELECT count(*) AS vendeurs_avec_20_commandes,
       count(*) FILTER (WHERE note < 3) AS vendeurs_a_surveiller,
       round(100.0 * count(*) FILTER (WHERE note < 3) / NULLIF(count(*), 0), 2) AS part_pct
FROM qualifies;

-- A14. Réachat sur la période observée (U01–U06)
-- Sur 93 358 clients ayant reçu une commande, 2 801 ont reçu au moins deux commandes pendant la période étudiée.
-- Ces 3,00 % de clients représentent 5,51 % du CA livré, avec un temps d’observation plus court pour les clients récents.
-- Un client est récurrent dès deux commandes livrées. Sa contribution inclut le premier achat.
WITH clients AS (
    SELECT customer_unique_id, count(*) AS achats, sum(merchandise_total) AS ca
    FROM dw.v_orders
    WHERE order_status = 'delivered' AND customer_unique_id IS NOT NULL
    GROUP BY customer_unique_id
)
SELECT count(*) AS clients_uniques, count(*) FILTER (WHERE achats >= 2) AS clients_recurrents,
       round(100.0 * count(*) FILTER (WHERE achats >= 2) / NULLIF(count(*), 0), 2) AS taux_reachat_pct,
       round(avg(achats), 3) AS frequence_achat,
       round(sum(ca) / NULLIF(count(*), 0), 2) AS ca_par_client,
       round(100 * coalesce(sum(ca) FILTER (WHERE achats >= 2), 0)
             / NULLIF(sum(ca), 0), 2) AS part_ca_recurrents_pct
FROM clients;
