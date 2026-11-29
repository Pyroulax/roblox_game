# Brief du jeu

> Rempli à partir des informations données par l'utilisateur. Les sections « à détailler plus tard » seront complétées par l'utilisateur.

## 1. Identité
- Nom du commerce : **L'Epi Se Rit**
- Type de commerce : épicerie italienne
- Principales marchandises : charcuterie, fromage, plats cuisinés, tapenade
- Idée du jeu : le joueur est le patron d'un commerce avec 2 employés. Le but est de maximiser les gains : attirer le plus de clients, vendre le plus vite possible ce dont les clients ont besoin, prendre de grosses commandes / faire traiteur. En tant que patron, il faut payer les employés à chaque fin de mois, acheter la marchandise, faire tous les papiers, etc.
- Références : photos du vrai commerce et de sa halle, données **à titre indicatif seulement** (« ce n'est pas du tout la même chose »).

## 2. Public et plateformes
- À détailler plus tard.

## 3. Gameplay (validé par l'utilisateur le 2026-11-29)
- **Découpage** : V1 = vente en magasin + journée + fin de mois + stock + sauvegarde ; V2 = employés (recrutement, salaires, compétences) + traiteur ; V3 = papiers / inspection sanitaire, améliorations, événements de la halle. Chaque version est montrée à l'utilisateur avant la suivante.
- **Joueurs** : solo ; le joueur est le patron ; les 2 employés sont des PNJ (multijoueur plus tard).
- **Clients** : PNJ qui arrivent par l'entrée de la halle, font la queue devant les vitrines, commande affichée dans une bulle avec jauge de patience ; s'ils attendent trop, ils repartent fâchés.
- **Service** : touche E près du client pour prendre la commande ; mini-jeux simples : trancheuse (arrêter une jauge sur la bonne épaisseur), balance (viser le poids), TPE (encaisser). Fromage et plats sans trancheuse ; tapenade prise sur l'étagère.
- **Produits** (€ fictifs, pas de Robux) : charcuterie (jambon de Parme, coppa, salami, mortadelle, speck), fromages (parmesan, pecorino, mozzarella, gorgonzola), plats cuisinés (lasagnes, raviolis, gnocchis), tapenade (noire, verte). Prix au kilo ou à l'unité, modifiables par le joueur.
- **Temps** : une journée 8h–19h = 8 minutes réelles ; un « mois » = 5 journées.
- **Argent** : départ 2 000 € + petit stock. Chaque fin de mois : salaires des 2 employés, loyer du stand, factures fournisseurs. Commandes fournisseurs sur une tablette, livrées le lendemain matin. Produits frais périssables en quelques jours. Argent < 0 après une fin de mois = faillite, la partie recommence.
- **Vitrines** : produits low-poly simples selon le stock en V1 ; modèles détaillés Blender plus tard.
- **Sauvegarde** automatique (argent, jour, stock, prix).
- **Monétisation** : aucune pour l'instant. **Interface** : français.
- **Première personne** (V1.1). Modèles précis faits dans Blender.
- **V1.3 (validé le 2026-11-29)** — détail dans `docs/specs/V1_3_SERVICE.md` :
  - le joueur est placé et figé au poste pendant trancher / peser / prendre ; gros plan sur la vitrine pour choisir l'article, mauvais article = perte de satisfaction et de réputation ;
  - une seule chose en main : poser l'article sur une planche de préparation avant d'en prendre un autre ; à la fin prendre un sac, y mettre les articles, le poser à côté du TPE ; le client vient au TPE et paie avec sa carte ;
  - horaires : mardi–samedi 9h–13h et 16h–19h30, dimanche 9h–13h, lundi fermé ; 1 h de jeu = 1 min réelle ; mois = 2 semaines ;
  - nouveaux produits : tapenades figue et basilic (vitrine charcuterie, côté droit vu du patron), olives provençales, tiramisu, vin et panettone (étagères, demandés rarement) ;
  - visuel : meubles gris, porte de la cuisine marron, éclairage des vitrines atténué.

## 4. Lieux — la map (premier objectif)
- Le commerce se trouve **dans une halle couverte (marché)**, **juste à droite de la poissonnerie** (stand bleu).
- Boutique avant : environ 6–7 m de large, 2,5 m de profondeur, 2,30 m de hauteur.
- Plan (schéma de l'utilisateur) :
  - **Façade (bas du plan)** côté halle : deux étalages (vitrines) avec plan de travail côté personnel, balance entre les deux, mini frigo à droite. Les clients restent devant les vitrines.
  - **Tonneau avec TPE** à gauche des étalages : c'est la « porte d'entrée » ; pour sortir il faut déplacer le tonneau. Pas d'autre porte d'entrée.
  - Rangée du milieu : meuble avec tiroir + trancheuse ; meuble + four. Mur du fond derrière eux : noir avec étagères vert anis (vins, épicerie).
  - **Arrière-boutique / cuisine** (haut gauche) : plan de travail, lavabo, égouttoire. Porte vers la boutique.
  - **Chambre froide** (haut droite) : étagères. Porte depuis la cuisine. Très peu de cartons.
- Façade : bandeau noir « L'Epi Se Rit » (texte et logo simplifiés), store rayé gris/blanc.
- Point d'apparition du patron derrière le comptoir ; repère invisible pour l'arrivée future des clients.

## 5. Direction artistique
- Style **stylisé / low-poly**, couleurs inspirées des photos : noir, vert anis, inox, bois des tonneaux, vitrines réfrigérées ; halle : charpente métallique sombre, murs blancs, sol béton gris avec lignes jaunes, toit en tuiles brunes, murs extérieurs en pierre claire.
- Étalages **vides** pour l'instant.

## 6. Progression et économie
- Salaires mensuels, achat de marchandise, paperasse, commandes traiteur : à détailler plus tard.

## 7–10.
- À détailler plus tard.
