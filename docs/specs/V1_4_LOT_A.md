# Spécification V1.4 — Lot A : employés à missions, cuisine maison, vitrine et réserve, livraison à ranger

Validé par l'utilisateur le 2026-11-30 (« OK très bien »). Complète V1.3 ; **ce document l'emporte en cas de conflit**. Lots suivants : B (traiteur, clients variés et avis, améliorations, propreté/inspection/papiers), C (sons, avatar, lumière, mobile/manette, sauvegarde).

## 1. Propriétaires
| Partie | Propriétaire |
|---|---|
| `src/shared/**`, ce document | coordinateur (déjà mis à jour : `Products.Recipes`, `Products.Ingredients`, `Products.IsHomemade`, `GameConfig.Display`, `GameConfig.Employees`, remotes `AssignMission` / `CancelMission`) |
| `src/server/Services/DataService.luau` | `roblox-donnees-sauvegardes` |
| `src/server/**` (sauf DataService) | `roblox-gameplay` |
| `src/client/init.client.luau`, `src/client/UI/**` | `roblox-ui-ux` |

Règles habituelles : pas de playtest, pas de modification de la place, pas de save/git. Le coordinateur intègre et teste.

## 2. Vitrine et réserve
- La **réserve** = `stockLots` actuel (chambre froide). La **vitrine** = nouvelle quantité exposée par produit (`display[id]`, kg ou pièces, plafonnée par `GameConfig.Display.CapacityKg` / `CapacityPieces`).
- Les clients ne commandent **que des produits présents en vitrine** (quantité > 0). Au moment où la dernière étape d'une ligne est validée (ou au pick pour un article sans étape), la quantité est retirée **de la vitrine** (plus de la réserve).
- Le pick vérifie la vitrine (rupture en vitrine = ligne en rupture, comme avant).
- Péremption : la vitrine se périme comme la réserve (on garde l'échéance du lot d'origine : un remplissage transfère des lots FIFO de la réserve vers des lots de vitrine).
- Début de partie neuve : la vitrine est remplie à `StartFillFraction` de sa capacité depuis le stock de départ.
- `DisplayService` montre le nombre d'exemplaires selon la **quantité en vitrine** (0 = vitrine vide pour ce produit).

## 3. Livraison à ranger
- Les livraisons du matin n'entrent plus directement en réserve : elles vont dans `toStore` (lots en attente, posés en cartons devant la chambre froide). Ils ne sont **ni vendables ni utilisables** tant qu'ils ne sont pas rangés (mission `store`). Ils périment normalement.
- Visuel serveur : une pile de cartons (Parts kraft) devant la porte de la chambre froide (≈ (30, 0.3, -33)) tant que `toStore` n'est pas vide.

## 4. Ingrédients et plats faits maison
- `lasagnes` et `tiramisu` sont **faits maison** (`Products.IsHomemade`). La commande fournisseur de ces deux produits est refusée ; on commande à la place les **kits** `Products.Ingredients` (`kit_lasagnes`, `kit_tiramisu`), livrés comme le reste (dans `toStore`, puis rangés en réserve d'ingrédients).
- Mission `cook` (recette `lasagnes` ou `tiramisu`) : consomme 1 kit (FIFO), préparation `prepSeconds` au plan de travail de la cuisine (`Workspace.Map.LEpiSeRit.Cuisine.PlanDeTravail`), puis cuisson `cookSeconds` au four (`Boutique.Four`) pour les lasagnes ; à la fin, `portions` portions entrent **en réserve** avec `shelfLife` du produit. Sans kit en réserve : mission refusée.

## 5. Employés
- 2 employés (`GameConfig.Employees.Roster`), PNJ R15 générés comme les clients (prénom fixe, tablier/haut de couleur `shirt`), dans le groupe de collision « Clients » (ne bloquent pas le joueur ni les clients), présents dans la boutique pendant les phases Preparation/Ouvert/Pause/Fermeture, à un point de repos dans la cuisine.
- Ils **ne servent jamais** les clients. Ils exécutent des **missions** données par le joueur, une à la fois, avec une file d'attente (`QueueMax`).
- Missions :
  - `refill` {productId} : marche jusqu'à la réserve (porte de la chambre froide), puis jusqu'à la vitrine du produit ; transfère de la réserve vers la vitrine jusqu'à la capacité (ou ce qui reste). Durée `Missions.refill`.
  - `store` {} : marche jusqu'aux cartons, range toute la livraison en réserve (produits) / réserve d'ingrédients. Durée `Missions.store`.
  - `cook` {recipe} : voir §4.
- Vitesse = `BaseSpeed + (level-1) × SpeedPerLevel` ; chaque mission réussie donne `XpPerMission` ; niveau +1 tous les `XpPerLevel` jusqu'à `MaxLevel`.
- Animation serveur simple pendant le travail (bras qui bougent, petit balancement), bulle `BillboardGui` au-dessus de la tête : prénom, niveau, mission en cours, barre de progression.
- Les missions en cours sont interrompues proprement en `Bilan`/changement de jour (la mission repart à zéro le lendemain, sans perte de stock) ; la file est vidée au `NextDay`.
- Salaires inchangés (fin de mois).

## 6. Contrat réseau
- `AssignMission(employeeId, mission)` : `mission = { type = "refill", productId } | { type = "store" } | { type = "cook", recipe }` → `ok, message` (validation : propriétaire, phase ≠ Bilan/Faillite, employé existant, file non pleine, produit/recette valide, ressources disponibles au moment du **démarrage** — une mission qui ne peut plus démarrer est annulée avec `Notify`).
- `CancelMission(employeeId, queueIndex)` : retire une mission en attente (`queueIndex` ≥ 1 ; 0 = interrompre la mission en cours).
- Snapshot (ajouts) :
```lua
display = { [productId] = number },          -- quantité en vitrine
displayCapacity = { [productId] = number },
toStore = { [productId] = number },          -- produits ET ingrédients en cartons à ranger
ingredients = { [ingredientId] = number },   -- kits en réserve
employees = { {
  id = string, name = string, level = number, xp = number, xpNext = number, speed = number,
  status = "idle" | "walking" | "working",
  mission = { type = string, productId = string?, recipe = string?, label = string }?,
  progress = number,                         -- 0..1
  queue = { { type = string, productId = string?, recipe = string?, label = string } },
} },
```
  `stock` reste la réserve. `PlaceSupplierOrder` accepte aussi les ids d'ingrédients et refuse les produits faits maison.
- `Notify` à la fin de chaque mission (« Marco a rempli la vitrine : Coppa », « Giulia a sorti 6 lasagnes du four »).

## 7. Sauvegarde (schéma v2)
Ajouts : `displayLots = { [productId] = { {qty, expiresDay} } }`, `toStoreLots = { [id] = { {qty, expiresDay} } }` (ids produits ou ingrédients), `ingredientLots = { [ingredientId] = { {qty, expiresDay} } }`, `employees = { [employeeId] = { level, xp } }`. Migration v1 → v2 : `displayLots` rempli à `StartFillFraction` depuis `stockLots` (FIFO), autres tables vides, employés niveau 1.

## 8. Interface
- Tablette, nouvel onglet **« Équipe »** : une carte par employé (prénom, niveau, barre d'XP, statut, mission en cours + progression, file avec bouton ✕), et des boutons pour donner une mission : « Remplir la vitrine » (liste des produits, avec quantité vitrine/capacité et réserve), « Ranger la livraison » (actif s'il y a des cartons), « Cuisiner » (Lasagnes / Tiramisu, avec kits disponibles).
- Onglet **Stock** : colonnes Vitrine (x/capacité), Réserve, À ranger ; produits faits maison sans bouton fournisseur ; section **Ingrédients** (stock, commande).
- HUD : petit indicateur des missions en cours (ex. « Marco : vitrine Coppa 60 % »).
