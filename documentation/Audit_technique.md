# Olist • Audit technique du 21 décembre 2026

**Conclusion.** Les 26 contrôles SQL sont conformes sur une base neuve et après rechargement. Les 14 139 prédictions reproduites correspondent aux données du modèle Power BI. Une interaction de filtre a été corrigée sur la page Opérations. Les résultats permettent de préparer le rapport et la soutenance.

[Projet Power BI](../dashboard/Olist_ML/Olist_ML.pbip) · [Schéma](../modeling/Olist.drawio) · [Justification](../modeling/Justification_schema.md) · [Exploration](../01_data_exploration.ipynb) · [Modélisation prédictive](../notebooks/prediction.ipynb)

## 1. Ce qui a été vérifié

| Test réalisé | Résultat |
|---|---|
| Création d’une base PostgreSQL 19 UTF-8 isolée, chargement des neuf fichiers, analyses | 6 contrôles de structure et 20 contrôles de cohérence réussis |
| Deuxième chargement après publication des scores | 26 résultats identiques, 14 139 scores conservés |
| Exploration dans un noyau Python neuf | 21 cellules exécutées, 5 graphiques, aucune erreur |
| Prédiction dans un second noyau neuf, lecture PostgreSQL directe | 33 cellules exécutées, 12 graphiques, publication réussie dans la base de test |
| Comparaison du CSV produit avec le CSV du projet | Fichiers identiques octet par octet |
| Comparaison du CSV avec la table Power BI importée | 14 139 clés uniques, 13 champs comparés par commande, aucun écart après normalisation des types et des scores à 12 décimales |
| Rapport Power BI | 3 pages exportées et inspectées, indicateurs contrôlés en DAX, aucune prédiction orpheline et aucune date de livraison discordante |

La base de travail `olist_bi` et les scores du projet ont été conservés. La dernière sortie du notebook documente le calcul sur la base isolée. L’horodatage de cette exécution peut donc différer de celui de la publication initiale. Le contrôle Power BI porte sur les données importées, les indicateurs vérifiés et les vues exportées. Il ne couvre pas toutes les combinaisons possibles de filtres.

## 2. Rapprochement des indicateurs

| Indicateur | Valeur contrôlée | Périmètre |
|---|---:|---|
| Commandes | 99 441 | Toutes, dont 625 annulées |
| Commandes avec article | 98 666 | 775 sans article, dont 164 annulées |
| Articles | 112 650 | Aucun rejet d’article ni de commande |
| CA marchandises | 13 591 643,70 R$ | Somme des prix hors port, écart nul entre source, ventes, commandes et vendeurs |
| Panier moyen | 137,75 R$ | CA divisé par les commandes avec article |
| Taux de retard | 6,77 % | 6 534 sur 96 470 livraisons évaluables |
| Mécontentement | 14,69 % | 14 494 notes de 1 ou 2 sur 98 673 commandes évaluées |
| Vendeurs à surveiller | 7 sur 818 | Au moins 20 commandes et note moyenne inférieure à 3/5 |

### Lecture des trois pages

1. [Direction](../dashboard/captures/01_Direction.png) s’ouvre sur **juillet 2018**, selon le mois d’achat. Les 6 292 commandes comprennent 6 273 commandes avec article. Le CA atteint 895 507,22 R$ (+3,51 % sur un mois), le panier 142,76 R$, le retard 3,38 % et la note 4,26/5. Les cibles servent de repères internes au projet.
2. [Opérations](../dashboard/captures/02_Operations.png) couvre toute la période. Avant correction, le filtre masqué de l’État du vendeur, réglé sur São Paulo, limitait aussi le texte de synthèse. Le filtre ne s’applique plus à ce texte. Après réouverture et nouvel export, les effectifs correspondent au graphique et à la requête A06.
3. [Clients à risque](../dashboard/captures/03_Clients_a_risque.png) utilise le **mois de livraison** du test historique. La page affiche 1 144 alertes, dont 664 critiques. Parmi les commandes sans avis au moment de la livraison, 769 déclenchent une alerte, dont 302 critiques. Les 272 réclamations déjà connues ont leur propre file et ne doivent pas être ajoutées aux alertes de prévention pour calculer le total des prédictions positives.

| Texte de synthèse des opérations | Avant | Après, conforme à SQL |
|---|---:|---:|
| À temps ou en avance | 63 254 avis · 4,27/5 | 89 443 avis · 4,29/5 |
| En retard | 4 913 avis · 2,27/5 | 6 381 avis · 2,27/5 |

L’écart observé atteint **2,02 points**. Seules les commandes à la fois évaluables pour le retard et assorties d’un avis entrent dans cette comparaison. L’association ne démontre pas la cause de chaque mauvaise note.

## 3. Qualité des données

| Anomalie | Volume | Traitement |
|---|---:|---|
| Date de livraison absente | 2 965, dont 8 au statut livré | Conserver le statut et exclure les délais impossibles à calculer |
| Préparation ou transport de durée négative | 1 359 et 23 | Mettre uniquement la durée invalide à NULL |
| Catégorie manquante ou traduction indisponible | 610 et 13 | Utiliser Unknown ou garder le libellé portugais si seule la traduction manque |
| Plusieurs avis pour la même commande | 547 | Dernière réponse valide, départage déterministe |
| Paiement différent du prix avec port | 576 | Signaler l’écart au centime, sans rejet automatique |
| Comparaison du paiement impossible | 776 | Conserver la donnée absente, sans substitution par zéro |

Ces catégories peuvent se recouper. Les volumes ne s’additionnent pas pour obtenir un nombre de commandes défectueuses.

## 4. Ce que permet réellement le modèle

Une observation représente une commande livrée. La cible vaut 1 pour une note de 1 ou 2. Les 19 variables disponibles à la livraison incluent le retard. Les avis antérieurs sont conservés pour l’évaluation générale. Le score, le texte et la présence d’un avis ne sont pas des variables prédictives. Les 73 commandes sans note finale sur la période de test sont exclues des métriques.

Le découpage chronologique utilise 59 390 commandes pour l’apprentissage, 14 576 pour comparer les configurations, puis 6 054 pour fixer les seuils selon le F1. Le test compte 14 139 commandes livrées du 1er juillet au 17 octobre 2018, dont 1 403 avec une note basse.

| Modèle et population | Précision | Rappel | F1 | Vrais positifs | Fausses alertes |
|---|---:|---:|---:|---:|---:|
| Arbre, test complet | 34,88 % | 37,42 % | 36,11 % | 525 | 980 |
| Forêt, test complet | 42,05 % | 34,28 % | 37,77 % | 481 | 663 |
| Arbre, sans avis à la livraison | 23,04 % | 23,17 % | 23,10 % | 262 | 875 |
| Forêt, sans avis à la livraison | 27,96 % | 19,01 % | 22,63 % | 215 | 554 |

**Choix de la forêt.** Au seuil de 20,66 %, elle produit 317 fausses alertes de moins que l’arbre sur le test complet et repère 44 notes basses de moins. Son F1 global est supérieur. Son exactitude de 88,79 % reste inférieure aux 90,08 % obtenus en prédisant toujours la classe majoritaire, stratégie qui manquerait toutes les notes basses.

**Pour la soutenance, distinguer la prévention.** Sur les 13 746 commandes sans avis à la livraison, la forêt trouve 215 des 1 131 futures notes basses. Elle est plus précise que l’arbre, mais l’arbre a un meilleur rappel et un F1 légèrement supérieur dans ce sous-groupe. Sur les livraisons tardives, le rappel de la forêt passe de 93,99 % à 67,39 % lorsqu’on retire les avis déjà connus. Un avis antérieur inchangé ne garantit pas que le client est encore mécontent.

**À capacité égale**, en classant les dossiers sans avis et en prenant jusqu’à 25 contacts par jour sans imposer le seuil, les deux modèles proposent 1 322 contacts. La forêt retrouve 277 futures notes basses, contre 266 pour l’arbre. Ce scénario historique justifie l’usage de la forêt pour prioriser les dossiers. Il ne mesure pas l’efficacité d’une prise de contact. Le score sert au classement et sa calibration reste à confirmer.

## 5. Rejouer les contrôles

Depuis la racine du projet, préparer une base UTF-8 vide et dédiée. Le script ETL remplace les tables sources et les données chargées. Dans une session PowerShell dédiée, ajuster les paramètres de connexion à cette base. Les commandes ci-dessous supposent que la base de test existe sur le serveur local.

```powershell
$psql = 'C:/Program Files/PostgreSQL/19/bin/psql.exe'
$env:PGHOST = 'localhost'
$env:PGPORT = '5434'
$env:PGUSER = 'postgres'
$env:PGDATABASE = 'olist_audit'
$donnees = (Resolve-Path './data').Path.Replace('\','/')
foreach ($nom in 'creation.sql','etl.sql','analyse.sql','validation.sql') {
    & $psql -X -v ON_ERROR_STOP=1 -v "data_dir=$donnees" -f "./sql/$nom"
    if ($LASTEXITCODE -ne 0) { throw "Échec de $nom" }
}
```

Exécuter les notebooks dans une copie de travail avec des noyaux héritant de ces paramètres. Le notebook prédictif écrit le CSV et publie les scores par défaut. La variable `OLIST_PUBLISH=0` désactive la publication SQL. Pour charger le CSV existant indépendamment, [score_mecontentement.sql](../sql/score_mecontentement.sql) utilise le chemin serveur fixe `E:/s7/BI_PROJECT/data/fact_predictions.csv`. La publication intégrée au notebook transmet directement les données. Après publication dans la base visée par Power BI, actualiser le rapport. Le projet enregistré pointe vers `localhost:5434/olist_bi`.

## 6. Préparer la remise

- Joindre [le schéma et sa justification](../modeling/Justification_schema.md), les scripts SQL et le notebook exécuté. Les analyses A01 à A09 répondent aux quatre thèmes du sujet. A10 à A14 les complètent.
- Conserver tout le dossier `dashboard/Olist_ML` avec les répertoires du rapport et du modèle sémantique. Le fichier PBIP seul ne contient pas le rapport. Les trois captures sont disponibles dans `dashboard/captures`.
- Rédiger le rapport de synthèse de **8 pages maximum**. Les rapports techniques antérieurs sont des documents de travail. La version antérieure du rapport de modélisation précède l’intégration des scores.
- Préparer une soutenance de **10 minutes** avec [trois recommandations chiffrées](Recommandations_Olist.docx). Montrer le périmètre des filtres, le lien observé entre retards et notes, puis la file de prévention et ses limites.
