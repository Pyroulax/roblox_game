# Spécification V1.3 — service réaliste, semaine et horaires, nouveaux produits

Demande de l'utilisateur (validée le 2026-11-29, toutes les propositions par défaut acceptées). Complète `V1_GAMEPLAY.md` et `V1_1_ANIMATIONS.md` ; **ce document l'emporte en cas de conflit**.

## 1. Propriétaires

| Partie | Propriétaire |
|---|---|
| `src/shared/**` (Products, GameConfig, Net, Format), ce document, import des modèles, objets de la map | coordinateur |
| Blender, `assets/models/**` | `roblox-modeles-3d` |
| `src/server/**` (sauf `DataService.luau`) | `roblox-gameplay` |
| `src/client/Animation/**` | `roblox-personnages-animations` |
| `src/client/init.client.luau`, `src/client/UI/**` | `roblox-ui-ux` |

`Products.luau` et `GameConfig.luau` ont été mis à jour par le coordinateur (lire les commentaires en tête). Les ids `tapenade_noire`/`tapenade_verte` sont remplacés par `tapenade_figue`/`tapenade_basilic` ; nouveaux : `olives_provencales`, `tiramisu`, `vin`, `panettone`. Champ `takeStation` supprimé ; nouveaux champs `orderWeight` et `Products.DisplaySlots`.

## 2. Préparer une commande (une seule chose en main)

État serveur par joueur : `holding` = rien, une ligne de commande, ou le sac.

Pour chaque ligne :
1. **Choisir (pick)** — prompt « Choisir » sur la vitrine du produit (`Etalage_Gauche`, `Etalage_Droit`, `Etageres_Murales`), seulement si le joueur a les mains vides. → `MiniGameStart{kind="pick", token, station, productId (attendu), productName, options = {productId…}}` (les produits en stock de cette vitrine). Le client montre un gros plan de la vitrine et le joueur clique sur un article (souris libérée). `MiniGameResult(token, chosenProductId)`.
   - Bon article : `holding = ligne`, `ActionPlayed{action="pick", productId, success=true}`.
   - Mauvais article : `ActionPlayed{action="pick", productId=choisi, success=false}`, la ligne perd `Service.WrongPickPenalty` de satisfaction (minimum 0), réputation −`Reputation.WrongPickLoss`, `Notify` (« Ce n'est pas le bon article ! »), mains vides, on peut recommencer.
   - Rupture de stock du produit attendu : la ligne passe `failed` (comme avant).
2. **Étapes `steps`** (`slice` puis/ou `weigh`) — seulement si `holding` est cette ligne. Mini-jeux et validation comme en V1. Le stock est consommé à la fin de la dernière étape (ou au pick pour un article sans étape).
3. **Poser (deposit)** — prompt « Poser » sur la planche de préparation (`Preparation`) quand la ligne tenue a fini ses étapes : la ligne est `deposited`, mains vides. `ActionPlayed{action="deposit", productId}`.

Quand toutes les lignes sont `deposited` ou `failed` :
4. **Prendre un sac** — prompt « Prendre un sac » sur la pile (`PileSacs`), mains vides. `holding = "bag"`. `ActionPlayed{action="takeBag"}`.
5. **Remplir** — prompt « Mettre dans le sac » sur `Preparation` (sac en main) : met **un** article déposé dans le sac à chaque appui. `ActionPlayed{action="fillBag", productId}`. Quand tout est dans le sac : `ActionPlayed{action="bagFull"}`.
6. **Poser le sac à côté du TPE** — prompt « Poser le sac » au `TPE`. Mains vides. `ActionPlayed{action="placeBag", customer}`.
7. **Le client vient payer** — le client quitte sa place dans la file, marche jusqu'au tonneau côté allée (≈ (12.6, 0.2, -17.6), face au TPE), sort **sa** carte bleue (clone de `Assets.Props.CarteBancaire` soudé à sa main, visible de tous) et l'insère dans `Fente` (animation serveur). `ActionPlayed{action="customerAtTpe", customer}`. Statut `ReadyToPay`.
8. **Encaisser** — prompt « Encaisser » au TPE → `MiniGameStart{kind="pay", total}` → `true` → encaissement comme en V1 ; le client prend le sac (le serveur lui soude un `SacKraft`), la carte revient dans sa main puis disparaît, il repart. `ActionPlayed{action="pay", customer, total, happy}`.

Le `OrderUpdated` gagne des champs : `stage` = `"Lines" | "Bag" | "Fill" | "PlaceBag" | "WaitCustomer" | "ReadyToPay"`, `holding` = `productId` | `"bag"` | `nil`, et par ligne `picked`, `deposited`, `inBag` (booléens), `stepIndex` comme avant (étapes `steps` seulement). `hint` décrit toujours la prochaine action (« Vitrine gauche : choisis le Salami », « Pose l'article sur la planche », « Prends un sac »…).

Les prompts n'apparaissent que lorsqu'ils sont utiles (étape courante), pour garder une seule touche E claire.

## 3. Placement et immobilisation aux postes

Chaque poste a un point `GameConfig.Stations[nom].stand` (pieds) et `look` (point regardé). Quand une action démarre à un poste (pick, slice, weigh, pay, et les gestes deposit/takeBag/fillBag/placeBag) :
- le client **place le joueur** au `stand`, tourné vers `look` (court glissement de 0,15–0,25 s, pas de saut visible), **le fige** (WalkSpeed 0, JumpPower/JumpHeight 0, ou HRP ancré localement) et oriente la caméra vers `look` ;
- **gros plan** pour `pick` : caméra Scriptable cadrant la vitrine depuis le côté personnel, souris libérée, survol des articles en surbrillance (`Highlight`), clic = choix ;
- le joueur est libéré à la fin de l'action (résultat validé, annulation, commande annulée, mort).

Le serveur reste autoritaire : il vérifie la distance au poste (≤ `MiniGames.StationMaxDistance`).

## 4. Semaine et horaires

- Jour 1 = mardi (`Time.FirstWeekday`). `weekday = ((FirstWeekday - 1 + day - 1) % 7) + 1`.
- `Time.Schedule[weekday]` = plages d'ouverture (minutes). Mardi–samedi 9h–13h et 16h–19h30 ; dimanche 9h–13h ; lundi fermé.
- 1 heure de jeu = `Time.RealSecondsPerGameHour` secondes réelles.
- Phases : `Preparation` (avant 9h) → `Ouvert` (plage 1) → à 13h, s'il reste une plage : **`Pause`** (plus de nouveaux clients ; les clients restants peuvent être servis, ceux qui attendent repartent sans pénalité après `ClosingTimeoutSeconds`) → le joueur relance avec la pancarte / `StartDay` (« Rouvrir à 16h ») → `Ouvert` (plage 2) → `Fermeture` (19h30) → `Bilan`. Le dimanche, 13h mène directement à `Fermeture`.
- Plus de nouveaux clients `LastCustomerMarginMinutes` avant la fin d'une plage.
- `NextDay` depuis le samedi/dimanche saute le **lundi** automatiquement (`Notify` « Lundi : boutique fermée »), le jour compte quand même dans le calendrier (péremption, mois).
- Mois = `Time.DaysPerMonth` = 14 jours calendaires. Fin de mois quand le jour qui se termine (ou le lundi sauté) atteint la fin du mois : salaires, loyer, factures (montants dans `Economy`).
- Snapshot : ajouter `weekday` (1–7), `weekdayName`, `session` (1 ou 2 ; 0 hors ouverture), `nextOpenMinute` (heure de la prochaine ouverture, pour la pause), `openRanges` (plages du jour).

## 5. Map et objets (coordinateur)

- Meubles (caissons) en gris, porte de la cuisine en marron, néons des vitrines atténués.
- `Workspace.Map.LEpiSeRit.Boutique.Planche_Preparation` : planche en bois sur le plan de travail côté personnel de la vitrine droite, ≈ (31.6, 3.2, -23.4).
- `Workspace.Map.LEpiSeRit.Boutique.PileSacs` : pile de sacs kraft ≈ (17.0, 3.2, -23.4).
- Les nouveaux modèles de produits arrivent dans `ReplicatedStorage.Assets.Products.<id>` (mêmes règles qu'en V1.1).
- Tant qu'un modèle manque, chacun utilise son repli (Parts simples).

## 6. Rareté des produits
Tirage des lignes pondéré par `orderWeight` (vin et panettone 0.1 ≈ un client sur dix), en plus de la sensibilité au prix existante.
