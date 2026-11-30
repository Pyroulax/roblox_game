# Spécification V1.5 — Lot B : traiteur, clients variés et avis, améliorations, propreté, inspection, papiers

Choix validés par l'utilisateur le 2026-11-30 (« OK tres bien », puis « Oui, lance le Lot B »). Complète V1.4 ; **ce document l'emporte en cas de conflit**. Toutes les valeurs sont dans `GameConfig` (sections `CustomerTypes`, `Regulars`, `Reviews`, `Cleanliness`, `Inspection`, `Paperwork`, `Catering`, `Upgrades`, `UpgradeEffects`, `Employees.Missions.clean/catering`). Les prénoms d'habitués, les modèles de plateaux et les effets chiffrés des améliorations sont **provisoires, à valider par l'utilisateur**.

## 1. Propriétaires
| Partie | Propriétaire |
|---|---|
| `src/shared/**`, ce document | coordinateur (déjà fait : config + remotes `RespondCatering`, `BuyUpgrade`, `GetPaperwork`, `SubmitPaperwork`, events `CustomerReview`, `InspectionReport`) |
| `src/server/Services/DataService.luau` | `roblox-donnees-sauvegardes` |
| `src/server/**` (sauf DataService) | `roblox-gameplay` |
| `src/client/**` | `roblox-ui-ux` |

Règles : pas de playtest, pas de modification de la place, pas de save/git. Ne pas casser V1.3/V1.4 (étape wrap, vitrine/réserve, employés, MainMenu, Picker).

## 2. Clients variés et avis
- À la création d'un client : habitué avec `Regulars.Chance` (un habitué ne revient pas deux fois le même jour), sinon type tiré selon `CustomerTypes[*].weight`.
- `patience` et `tip` multipliés par le type (et `Regulars.TipBonus` pour un habitué). Un habitué commande toujours une ligne de son produit `favorite` s'il est en vitrine.
- Le nom (habitué) ou l'étiquette du type (« Pressé », « Bavard ») s'affiche au-dessus du client (BillboardGui existant ou nouveau) et dans le panneau de commande (`order.customerName`, `order.customerType`).
- À la fin d'un client servi : `stars` (1..5) depuis la satisfaction via `Reviews.StarThresholds`, −1 étoile si propreté < `VeryDirtyThreshold` (min 1). La réputation varie de `ReputationPerStar[stars]` (remplace HappyGain/NeutralGain/BadServiceLoss ; AngryLoss inchangé pour un client parti). Event `CustomerReview { stars, name, comment }` (commentaire court choisi dans une petite liste par nombre d'étoiles).
- Snapshot : `rating = { average, count }` (moyenne des `RecentCount` derniers avis).

## 3. Propreté et mission « nettoyer »
- `cleanliness` 0..100 (sauvegardée). Baisse de `PerCustomer` par client servi et `PerSlice` par découpe. +`NightReset` à chaque NextDay (max 100).
- Mission employé `clean` {} : marche au centre de la boutique, durée `Missions.clean`, +`CleanAmount`.
- < `DirtyThreshold` : taches visibles au sol (Decals/Parts plates sombres, serveur, dossier `Runtime.Dirt`, nombre selon la saleté) et gains de réputation divisés par 2.
- Snapshot : `cleanliness`.

## 4. Inspection sanitaire
- À chaque ouverture de journée (StartDay depuis Preparation), si aucune inspection ce mois : tirage `ChancePerOpenDay` ; si le dernier jour ouvert du mois arrive sans inspection, elle a lieu ce jour-là (au plus 1 par mois). Elle se déclenche à une heure aléatoire de la plage 1 (Notify « Un inspecteur sanitaire est arrivé ! »), un PNJ inspecteur (costume sombre) entre, reste ~10 s, repart.
- Fautes : propreté < `MinCleanliness` ; cartons non rangés (`toStore` non vide : chaîne du froid) ; produit en vitrine qui périme ce soir.
- Résultat : aucune faute → +`BonusReputation` ; sinon amende `FinePerFault` × fautes (retirée de l'argent immédiatement) et −`FaultReputation` × fautes. Event `InspectionReport { faults, fine, reputation }`. Compté dans le bilan du mois (`inspectionFines`).

## 5. Papiers mensuels
- À partir du jour `AvailableFromDayInMonth` du mois, des papiers sont à faire (snapshot `paperwork = { available, done }`).
- `GetPaperwork()` → `true, { questions = { { text, choices = {string×3} } } }` : `Questions` questions générées depuis les vrais chiffres du mois en cours (ex. « Chiffre d'affaires du mois jusqu'à hier ? », « Nombre de clients servis ? », « Montant des achats fournisseur ? ») avec la bonne réponse et 2 leurres (±15–40 %), ordre mélangé. Le serveur garde les bonnes réponses.
- `SubmitPaperwork(answers)` : une seule fois par mois ; `ErrorFine` par erreur ; Notify du résultat. Pas faits à la fin du mois → `LateFine` dans le bilan mensuel.
- Disponible dans toutes les phases sauf Faillite.

## 6. Traiteur
- Chaque NextDay : chance `OfferChancePerDay` d'une nouvelle offre (si offres < `MaxOffers`) tirée dans `Templates`, échéance = jour + `DeadlineDays` (hors jour fermé : décaler au jour ouvert suivant), heure `DeadlineHours`. Prix = Σ(quantité × sellPrice par défaut) × `PriceFactor`, arrondi à l'euro.
- `RespondCatering(offerId, accept)` : accepter (si actives < `MaxActive`) ou refuser. Une offre non répondue expire à la fin de la journée.
- Mission employé `catering` {orderId} : vérifie au démarrage que la **réserve** contient tous les articles (sinon refus/annulation avec Notify « il manque … »), les retire, marche à la planche de préparation (`Boutique.Planche_Preparation`), durée `PrepSeconds`, puis la commande est « prête » (un carton/plateau visuel posé près de l'entrée).
- À l'heure limite du jour limite (ou à la fermeture de ce jour si l'heure est passée) : prête → argent + Notify « Commande traiteur livrée : +x € » ; sinon échec → −`FailReputation` et Notify.
- Snapshot : `catering = { offers = { {id, name, items={[productId]=qty}, price, deadlineDay, deadlineMinute} }, active = { {id, name, items, price, deadlineDay, deadlineMinute, status = "todo"|"preparing"|"ready"} } }`.

## 7. Améliorations
- `BuyUpgrade(id)` : propriétaire, pas en Faillite, pas déjà achetée, argent suffisant → débit immédiat, `upgrades[id] = true`, Notify.
- Effets (`UpgradeEffects`) :
  - `trancheuse_rapide` : zone parfaite du mini-jeu découpe × 1,5 ;
  - `balance_2` : tolérance de pesée × 2 et aiguille × 0,8 (le serveur envoie les paramètres effectifs dans `MiniGameStart` : `targetWidth`, `tolerance`, `speed` ; le client les utilise s'ils sont présents) ;
  - `vitrine_agrandie` : capacité vitrine × 1,5 (`DisplayCapacity`) ;
  - `decoration` : +5 réputation à l'achat, gains de réputation × 1,2 ; quelques plantes/guirlandes (Parts) dans la boutique ;
  - `machine_cafe` : patience × 1,3, pourboires × 1,2 ; petit modèle de machine (Parts) sur le comptoir.
- Snapshot : `upgrades = { [id] = true }`.

## 8. Missions employés (ajouts à V1.4)
`AssignMission` accepte aussi `{ type = "clean" }` et `{ type = "catering", orderId }`. Libellés : « Nettoyer la boutique », « Traiteur : <nom> ».

## 9. Sauvegarde (schéma v3)
Ajouts : `cleanliness` (number, défaut `Cleanliness.Start`), `upgrades` ({[id]=true}), `reviews` ({ recent = {stars…} ≤ RecentCount, total, count }), `catering` ({ offers, active, nextId }), `paperwork` ({ monthDone = number, ex. numéro du mois fait ; 0 par défaut }), `inspection` ({ lastMonth = number }), `monthStats` ajouts éventuels pour les papiers (`supplierSpent`, `customersServed`, `revenue` du mois — si déjà présents ailleurs, réutiliser). Migration v2 → v3 : valeurs par défaut. Assainir les ids inconnus.

## 10. Interface
- Tablette : nouveaux onglets **« Traiteur »** (offres : nom, articles, prix, échéance, Accepter/Refuser ; commandes acceptées : statut, bouton « Préparer » → choix de l'employé = AssignMission catering ; indique les articles manquants en réserve) et **« Boutique »** (cartes d'améliorations : nom, description, prix, Acheter/Acheté). Onglet **« Papiers »** ou bouton dans « Comptes » : quand disponible, formulaire 3 questions à choix → SubmitPaperwork.
- Onglet Équipe : boutons « Nettoyer » ajoutés.
- HUD : jauge de propreté (%) et note moyenne ★ ; badge « Papiers à faire » ; indicateur traiteur (« Traiteur : 1 commande pour demain 12h »).
- Avis : petite notification ★★★★☆ + commentaire au-dessus du client / toast à `CustomerReview`. Rapport d'inspection : fenêtre (fautes, amende, réputation) à `InspectionReport`.
- Panneau de commande : nom de l'habitué ou type du client.
- Mobile : onglets qui tiennent sur écran étroit (défilement horizontal ou icônes), boutons ≥ 44 px.
