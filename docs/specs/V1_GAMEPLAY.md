# Spécification V1 — vente en magasin, journée, fin de mois, stock, sauvegarde

Source : `docs/PROJECT_BRIEF.md` §3 (validé par l'utilisateur). Ce document est le **contrat** entre les agents. Ne pas s'en écarter sans passer par le coordinateur.

## 1. Fichiers et propriétaires

| Fichier / dossier | Propriétaire | Statut |
|---|---|---|
| `src/shared/Config/Products.luau` | coordinateur | **fourni, lecture seule** |
| `src/shared/Config/GameConfig.luau` | coordinateur | **fourni, lecture seule** (demander les ajouts) |
| `src/shared/Net.luau` | coordinateur | **fourni, lecture seule** |
| `src/shared/Format.luau` | coordinateur | **fourni, lecture seule** |
| `src/server/Services/DataService.luau` | `roblox-donnees-sauvegardes` | à écrire |
| `src/server/init.server.luau` et `src/server/Services/*` (sauf DataService) | `roblox-gameplay` | à écrire |
| `src/client/**` | `roblox-ui-ux` | à écrire |

Rojo (`default.project.json`) : `src/shared` → `ReplicatedStorage.Shared`, `src/server` → `ServerScriptService.Server` (Script, enfants = ModuleScripts), `src/client` → `StarterPlayer.StarterPlayerScripts.Client` (LocalScript). Un sous-dossier devient un `Folder`. `Rojo serve` tourne et synchronise en direct avec Studio.

Règles communes :
- Luau, `--!strict` quand c'est raisonnable, noms en anglais pour le code, **textes affichés en français**.
- Serveur autoritaire : le client n'envoie que des demandes ; le serveur valide tout (phase, propriétaire, distance, bornes).
- **Ne pas modifier la map** (`Workspace.Map`) dans Studio. Les objets créés à l'exécution vont dans `Workspace.Runtime` (créé par le serveur).
- **Ne pas lancer de playtest** et ne pas modifier la place : le coordinateur fait l'intégration et les tests. La lecture de la place (`search_game_tree`, `inspect_instance`) est permise.
- Pas de `save_place`, pas de commit, pas de push.

## 2. Boucle de jeu

Un seul commerce par serveur. Le **propriétaire** est le premier joueur connecté ; ses données sont chargées. S'il part, on sauvegarde ; le joueur suivant devient propriétaire et charge ses propres données. (La taille du serveur sera mise à 1 à la publication.)

Phases (`phase`) :
1. **`Preparation`** — avant l'ouverture. Le joueur peut commander chez les fournisseurs et changer ses prix. Bouton « Ouvrir la boutique » → `StartDay`.
2. **`Ouvert`** — l'horloge avance de 8h00 à 19h00 en `GameConfig.Time.RealSecondsPerDay` secondes. Des clients arrivent jusqu'à `LastCustomerMinute`.
3. **`Fermeture`** — à 19h00 : plus de nouveaux clients. Les clients restants peuvent être servis ; ceux qui attendent encore dans la file partent (sans pénalité de réputation) après `ClosingTimeoutSeconds`, ou dès que la file est vide et qu'aucune commande n'est en cours → `Bilan`.
4. **`Bilan`** — envoi de `DayReport`. Bouton « Journée suivante » → `NextDay`.
5. **Passage au jour suivant** (`NextDay`) :
   - si le jour qui se termine est le dernier du mois (`dayInMonth == DaysPerMonth`) : **fin de mois** = payer salaires (`Economy.Salaries`), loyer (`Economy.Rent`) et `supplierBill`, envoyer `MonthReport`, remettre à zéro `month` et `supplierBill`. Si `money < 0` après paiement → phase **`Faillite`**, envoi de `GameOver` ; `Restart` remet des données neuves (`DataService.NewDefault()`, `totals.bankruptcies + 1` conservé).
   - `day += 1` ; les lots dont `expiresDay < day` sont jetés (la valeur d'achat perdue s'ajoute à `month.waste` et `today.waste`) ; les `pendingDeliveries` sont ajoutées au stock comme nouveaux lots (`expiresDay = day + shelfLife - 1`) ; phase `Preparation` ; sauvegarde.

Au chargement, la partie reprend toujours en `Preparation` du jour sauvegardé.

## 3. Clients (PNJ)

- Apparition à `Workspace.Map.Reperes.Repere_ArriveeClients` (≈ (66, 0.7, -5)). Intervalle = `max(MinSpawnInterval, BaseSpawnInterval - reputation × SpawnIntervalPerReputation)` (+ un peu d'aléatoire). Pas plus de `MaxWaiting` dans la file.
- Modèle : `Players:CreateHumanoidModelFromDescription` (R15) avec couleurs de peau/vêtements variées, `WalkSpeed = Customers.WalkSpeed`, prénom français aléatoire. Ancrage interdit (ils marchent), collisions entre clients désactivées (CollisionGroup) pour éviter les blocages.
- File devant la boutique (sol de la halle, y ≈ 0.2), places dans l'ordre : (28.2, -15.5), (24, -15.5), (32.5, -15.5), (20, -15.5), (37, -15.5). Le chemin depuis l'entrée est dégagé (allée X −70..70, Z −18..7). Quand un client part, les autres avancent.
- Commande générée à l'arrivée : `ItemsMin..ItemsMax` lignes distinctes parmi les produits **en stock** ; quantité aléatoire entre `orderMin` et `orderMax` par pas de `orderStep`. Un prix au-dessus du prix par défaut réduit la probabilité de choisir le produit (sensibilité `PriceSensitivity`). Si aucun produit n'est en stock, le client repart (compté perdu, petite perte de réputation).
- Bulle (`BillboardGui` créée par le serveur) : prénom, lignes de commande (« 200 g Jambon de Parme »), barre de patience (vert → rouge).
- Patience : `Customers.Patience` secondes ; s'écoule à vitesse ×`PatienceWhileServed` pendant que sa commande est préparée. À 0 : il part fâché (réputation −`AngryLoss`, `customersLost + 1`), la commande en cours est annulée.
- Départ : retour vers l'entrée puis `Destroy`.

## 4. Service d'une commande

Postes (prompts créés par le serveur sur des ancres invisibles dans `Workspace.Runtime.Stations`, `MaxActivationDistance = 8`, `RequiresLineOfSight = false`) :

| Station | Emplacement (map) | ActionText | Étape |
|---|---|---|---|
| `Trancheuse` | `Workspace.Map.LEpiSeRit.Boutique.Trancheuse` (Model, package importé ; utiliser `GetBoundingBox`) ≈ (22.6, 4.6, -29.4) | « Trancher » | `slice` |
| `Balance` | `…Boutique.Balance` ≈ (28.2, 3.6, -20) ; ancre côté personnel (Z ≈ -22.8) | « Peser » | `weigh` |
| `Etalage_Droit` | `…Boutique.Etalage_Droit` (X 29.7..42) ; ancre côté personnel (≈ (36, 3.5, -23.5)) | « Prendre » | `take` |
| `Etageres_Murales` | `…Boutique.Etageres_Murales` ≈ (30, 5, -29.5) | « Prendre » | `take` |
| `TPE` | `…Boutique.Tonneau_Entree.TPE` ≈ (12.6, 4.5, -21.6) | « Encaisser » | `pay` |
| `Tonneau` | `…Boutique.Tonneau_Entree` | « Déplacer le tonneau » | ouvre/ferme le passage |

Le patron apparaît à `Workspace.Map.Reperes.Spawn_Patron` (≈ (30.5, 0.4, -26.3)), dans le couloir derrière les vitrines.

Déroulé :
1. Prompt « Prendre la commande » sur le `HumanoidRootPart` de chaque client en attente (`MaxActivationDistance = 14`, `RequiresLineOfSight = false`), actif seulement si le joueur n'a pas de commande en cours et que la phase est `Ouvert` ou `Fermeture`. Le joueur ne prépare **qu'une commande à la fois**.
2. Chaque ligne suit `product.steps` dans l'ordre. Déclencher le prompt d'une station prend **la première ligne non terminée dont l'étape courante correspond à cette station** :
   - `slice` → `MiniGameStart{kind="slice"}` ; le client renvoie une précision 0..1 ;
   - `weigh` → `MiniGameStart{kind="weigh", targetQty}` ; le client renvoie un poids en grammes ; le serveur borne à `[0, ScaleMaxFactor × targetQty]` ; ce poids devient `actualQty` ;
   - `take` → aucune fenêtre : validé immédiatement (`Notify`), `actualQty = qty` ;
   - quand la dernière étape d'une ligne est validée : le stock est consommé (FIFO, lots les plus anciens d'abord). Stock insuffisant → ligne `failed` (« Rupture de stock »), satisfaction réduite.
3. Toutes les lignes terminées → statut `ReadyToPay` ; le TPE lance `MiniGameStart{kind="pay", total}` ; le client renvoie `true` → encaissement.
4. Encaissement : `total = Σ prix × actualQty` (en unités de stock), pourboire `= total × MaxTipFraction × max(0, (satisfaction − 0.6) / 0.4)`, `money += total + tip`. Le client part content.
5. Satisfaction (0..1) = moyenne des lignes : `slice` compte pour sa précision, `weigh` = 1 si écart ≤ `ScaleTolerance`, sinon décroît linéairement jusqu'à 0 à 50 % d'écart ; ligne `failed` = 0 ; puis × (0.5 + 0.5 × patience restante). Réputation : ≥ 0.8 → +`HappyGain`, < 0.4 → −`BadServiceLoss`, sinon +`NeutralGain` ; bornée 0..100.
6. Validation serveur de chaque `MiniGameResult` : jeton valide et non utilisé, même joueur, phase `Ouvert`/`Fermeture`, joueur à moins de `StationMaxDistance` de la station, valeur numérique bornée. Résultat `nil` (fenêtre fermée) = annule le jeton, l'étape reste à faire.

## 5. Stock, prix, fournisseurs
- Stock = lots `{qty, expiresDay}` par produit ; total affiché = somme des lots.
- `PlaceSupplierOrder({[id] = qty})` : quantités entières > 0 (kg ou pièces), seulement en `Preparation` ou `Bilan`. Coût = `buyPrice × qty`, ajouté à `supplierBill` (payé en fin de mois) et à `month.supplierCosts`. Livraison au prochain `NextDay`.
- `SetPrice(id, price)` : arrondi au pas `PriceStep`, borné à `[MinPrice, sellPrice × MaxPriceFactor]`, autorisé dans toutes les phases sauf `Faillite`.
- Affichage en vitrine (`Workspace.Runtime.Display`) : pour chaque produit en stock, un objet low-poly simple (Parts) de sa `color` à son `slot` dans sa vitrine (plateau des étalages à y ≈ 2.9, Z −22.2..−18.8 ; `Etalage_Gauche` X 15..26.6, `Etalage_Droit` X 29.7..42 ; `Etageres_Murales` : pots sur la tablette y ≈ 4.6, X 16.6..43.6, Z ≈ −30.2), avec une étiquette prix (`SurfaceGui` lisible depuis l'allée). Disparaît à stock 0. Mise à jour au changement de stock ou de prix.

## 6. Contrat réseau (`src/shared/Net.luau`)

Toutes les données envoyées sont des tables simples (pas d'Instances).

### Snapshot (`GetState()` et `StateChanged(snapshot)`)
```lua
{
  phase = "Preparation" | "Ouvert" | "Fermeture" | "Bilan" | "Faillite",
  day = number, dayInMonth = number, month = number, daysPerMonth = number,
  clock = number,            -- minutes depuis minuit (480..1140)
  money = number, reputation = number,
  stock = { [productId] = number },          -- total en kg ou pièces
  expiringSoon = { [productId] = number },   -- quantité qui périme ce soir
  prices = { [productId] = number },
  pendingDeliveries = { [productId] = number },
  supplierBill = number,
  monthlyCosts = { salaries = number, rent = number },
  today = { revenue = number, tips = number, customersServed = number, customersLost = number, waste = number },
  monthStats = { revenue = number, supplierCosts = number, tips = number, customersServed = number, customersLost = number, waste = number },
  -- (correction : `month` est le numéro du mois ; les cumuls du mois sont dans `monthStats`)
  waitingCustomers = number,
  persistence = boolean,     -- false si la sauvegarde est indisponible (afficher un avertissement)
}
```
`StateChanged` est envoyé au propriétaire à chaque changement (regroupé, au plus ~5 fois/s) et chaque seconde de jeu en phase `Ouvert` (horloge).

### `OrderUpdated(order | nil)`
```lua
{
  customerName = string,
  status = "Preparation" | "ReadyToPay",
  patience = number,         -- 0..1
  total = number,            -- montant des lignes terminées
  hint = string,             -- prochaine action, ex. "Trancheuse : Jambon de Parme"
  items = { {
    productId = string, name = string, unit = "kg" | "piece",
    qty = number,            -- grammes (kg) ou pièces
    steps = { string },      -- ex. {"slice","weigh"}
    stepIndex = number,      -- prochaine étape (> #steps = terminée)
    done = boolean, failed = boolean,
    actualQty = number?, linePrice = number?,
  } },
}
```
Envoyé à chaque changement, et périodiquement (≈ 1/s) pour la patience. `nil` = plus de commande.

### Mini-jeux
- `MiniGameStart(payload)` : `{ token = string, kind = "slice" | "weigh" | "pay", productId = string?, productName = string?, unit = string?, targetQty = number?, total = number? }`.
- `MiniGameResult(token, value)` : `slice` → nombre 0..1 ; `weigh` → nombre (grammes) ; `pay` → `true` ; `nil` = annulé.
- Réglages côté client : `GameConfig.MiniGames` (vitesses, largeur de zone, facteur de balance).

### Autres événements
- `Notify(text: string, kind: "info" | "success" | "warning" | "error")`.
- `DayReport{ day, revenue, tips, customersServed, customersLost, waste, money }`.
- `MonthReport{ month, salaries, rent, supplierBill, totalPaid, revenue, money }`.
- `GameOver{ month, money }`.

### Fonctions (retour `ok: boolean, message: string`, sauf `GetState`)
`GetState()`, `StartDay()`, `NextDay()`, `PlaceSupplierOrder(cart)`, `SetPrice(productId, price)`, `Restart()`. Toutes refusées si l'appelant n'est pas le propriétaire.

## 7. Sauvegarde (`DataService`)

API attendue par le gameplay :
```lua
DataService.Init()                                   -- BindToClose, etc.
DataService.NewDefault(): Data
DataService.LoadAsync(player): (Data, boolean)       -- données validées/migrées ; boolean = persistance disponible
DataService.SaveAsync(player, data): boolean
DataService.Release(player, data)                    -- sauvegarde finale + libération du verrou de session
DataService.SetAutosaveSource(fn: (Player) -> Data?) -- autosave périodique + BindToClose utilisent cette source
```
Schéma (version 1) :
```lua
{
  version = 1,
  money = number, reputation = number,
  day = number,                                         -- jour total, commence à 1
  stockLots = { [productId] = { { qty = number, expiresDay = number } } },
  prices = { [productId] = number },
  pendingDeliveries = { [productId] = number },
  supplierBill = number,
  month = { revenue = 0, supplierCosts = 0, tips = 0, customersServed = 0, customersLost = 0, waste = 0 },
  totals = { revenue = 0, customersServed = 0, customersLost = 0, daysPlayed = 0, bankruptcies = 0 },
}
```
`dayInMonth = (day - 1) % DaysPerMonth + 1`, `month = floor((day - 1) / DaysPerMonth) + 1`. Valeurs par défaut : `GameConfig.Economy.StartMoney`, `StartReputation`, `day = 1`, un lot par produit de `startStock` (`expiresDay = 1 + shelfLife - 1`), `prices = sellPrice`.

## 8. Interface (client)
ScreenGuis créés par code (`ResetOnSpawn = false`), adaptés mobile (Scale, contraintes, boutons ≥ 44 px), textes français, palette de la boutique (noir `#1E1F22`, vert anis `#A5C43A`, blanc cassé, inox).
- **HUD** : jour / mois (« Jour 3 · Mois 1 (3/5) »), horloge, argent, réputation, phase, nombre de clients en attente ; avertissement si `persistence == false`.
- **Boutons** : « Ouvrir la boutique » (`Preparation`), « Journée suivante » (dans le bilan), « Tablette » (toujours).
- **Panneau de commande** : client, lignes avec étapes et coches, total, `hint`, barre de patience.
- **Mini-jeux** :
  - `slice` : jauge horizontale, curseur en aller-retour, zone parfaite au centre (largeur `SliceTargetWidth`), appui (clic / espace / bouton tactile) pour arrêter ; précision = 1 au centre, 0 au bord ;
  - `weigh` : cadran/aiguille de balance de 0 à `ScaleMaxFactor × targetQty`, poids cible affiché, appui pour arrêter ; envoie les grammes ;
  - `pay` : écran de TPE avec le montant, bouton « Valider le paiement » ;
  - bouton « Annuler » partout (renvoie `nil`).
- **Tablette** (onglets) : *Stock & commandes* (stock, ce qui périme ce soir, panier ± par produit, total, bouton « Commander » — désactivé hors `Preparation`/`Bilan`), *Prix* (± par `PriceStep`, prix par défaut rappelé), *Comptes* (aujourd'hui, mois en cours, factures dues : salaires, loyer, fournisseurs).
- **Rapports** : bilan du jour, bilan du mois, écran de faillite avec « Recommencer ».
- **Notifications** : toasts pour `Notify`.
