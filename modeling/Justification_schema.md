# Olist • Justification du schéma en étoile

[Schéma de l’entrepôt](Olist.drawio) · Processus étudié — la vente sur la place de marché, de l’achat à la livraison.

**Grain retenu.** Une ligne de `dw.fact_sales` représente un article dans une commande. Le couple `(order_id, order_item_id)` est unique. Une ligne par commande simplifierait le calcul des délais, mais une même commande peut réunir plusieurs produits et vendeurs. Le grain article permet donc d’attribuer le prix et le port au bon article et de calculer le chiffre d’affaires par catégorie et par vendeur.

**Deux niveaux d’analyse complémentaires.** Les 112 650 lignes de vente correspondent à 98 666 commandes avec article. La vue `dw.v_orders` conserve les 99 441 commandes, y compris 775 sans article dont 164 annulées. Elle sert à compter une seule fois chaque note et chaque délai. La vue `dw.v_order_sellers` compte une commande une fois par vendeur concerné. La note reste celle de la commande entière.

**Axes d’analyse.** Les six dimensions décrivent la date, le client, le produit, le vendeur, la géographie et le statut. Une seule dimension calendrier joue cinq rôles par clé étrangère. Dans Power BI, l’achat est actif par défaut pour les ventes. L’approbation, la remise au transporteur, la livraison et l’échéance sont disponibles selon la question. On distingue aussi le territoire du client de celui du vendeur. Pour compter les clients récurrents, on utilise `customer_unique_id`.

| Mesures | Comportement |
|---|---|
| Prix et port par article, nombre de lignes | Additifs sur des groupes d’articles disjoints. |
| Durées, jours de retard, note et indicateur de retard répétés par article | Non additifs au grain article. Revenir à la commande et vérifier son éligibilité. |
| Commandes et clients distincts, panier moyen, taux, parts et variations | Non additifs. Recalculer les effectifs ou le rapport des totaux dans chaque sélection. |

Aucune mesure de stock ou de solde à une date donnée ne nécessite ici une agrégation semi-additive.
