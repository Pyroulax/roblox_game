# Spécification V1.1 — modèles Blender, animations, première personne

Demande de l'utilisateur : refaire une bonne trancheuse dans Blender ; un maximum d'animations (couper à la trancheuse, peser, prendre un produit, etc.) ; un modèle pour chaque marchandise ; un modèle pour le TPE et la balance ; le jeu se joue **en première personne**.

Ce document complète `docs/specs/V1_GAMEPLAY.md` (toujours valable). Il est le contrat entre les agents.

## 1. Fichiers et propriétaires

| Fichier / ressource | Propriétaire |
|---|---|
| `src/shared/**`, `docs/specs/**`, import des modèles dans Studio, `ReplicatedStorage.Assets`, remplacement des modèles de la map | coordinateur |
| Blender + `assets/models/**` | `roblox-modeles-3d` |
| `src/server/**` (sauf `DataService.luau`, inchangé) | `roblox-gameplay` |
| `src/client/Animation/**` (nouveau dossier, ModuleScripts) | `roblox-personnages-animations` |
| `src/client/init.client.luau`, `src/client/UI/**` | `roblox-ui-ux` |

Règles communes de `V1_GAMEPLAY.md` §1 inchangées (pas de playtest, pas de modification de la place, pas de save/commit/push). Le coordinateur importe les modèles, intègre et teste.

## 2. Modèles (Blender → Studio)

Le coordinateur importe les GLB et les range ainsi. **Le code doit fonctionner même si un modèle manque** (repli sur des Parts simples).

### Marchandises : `ReplicatedStorage.Assets.Products.<productId>`
- Un `Model` par produit de `Products.luau` (14 ids), `PrimaryPart` = la plus grande pièce, **pivot au centre du bas**, taille « vitrine » (environ 1,2 à 2,5 studs de large).
- Attribut `HeldScale` (number, ex. 0.5) : facteur d'échelle quand le produit est tenu en main.
- Pièces non ancrées, `CanCollide = false`, `Massless = true` dans le gabarit ; le code clone, ancre ou soude selon l'usage.

### Accessoires : `ReplicatedStorage.Assets.Props`
- `Tranche` : `MeshPart`/`Part` disque fin (~0,9 stud de diamètre). Le code le colore avec `product.color`.
- `PapierBoucher` : `Model`, feuille de papier pliée (paquet emballé), pour la charcuterie et le fromage pesés.
- `SacKraft` : `Model`, sac en papier remis au client à l'encaissement.
- `CarteBancaire` : `Model` ou `Part`, carte insérée dans le TPE.

### Équipements de la map (remplacés par le coordinateur, mêmes emplacements qu'en V1)
- `Workspace.Map.LEpiSeRit.Boutique.Trancheuse` (`Model`) :
  - pièce `Lame` (tourne autour de l'axe donné par l'attribut `BladeAxis`, Vector3 monde unitaire) ;
  - pièces dont le nom commence par `Chariot` : se déplacent ensemble le long de l'attribut `CarriageAxis` (Vector3 monde unitaire) sur `CarriageTravel` studs (aller-retour) ;
  - `Attachment` `SortieTranches` : point où tombent les tranches ; `Attachment` `PoigneeChariot` : point de prise de la main.
- `Workspace.Map.LEpiSeRit.Boutique.Balance` (`Model`) :
  - pièce `Plateau` + `Attachment` `Pose` (où l'on pose le produit) ;
  - pièce `Ecran` avec `SurfaceGui` `Affichage` contenant un `TextLabel` `Texte` (poids affiché, ex. « 0,350 kg »).
- `Workspace.Map.LEpiSeRit.Boutique.Tonneau_Entree.TPE` (`Model`) :
  - pièce `Ecran` avec `SurfaceGui` `Affichage` / `TextLabel` `Texte` ;
  - `Attachment` `Fente` (où entre la carte).
- Les ancres de prompts du serveur (`Workspace.Runtime.Stations`) restent calculées à partir de ces modèles (`GetBoundingBox`).

## 3. Événement `ActionPlayed` (S→C, au propriétaire)

Envoyé **après validation serveur** d'une action, en plus des événements existants. Charge utile (table simple) :
```lua
{
  action = "orderTaken" | "slice" | "weigh" | "take" | "pay" | "customerLeft",
  productId = string?,      -- slice / weigh / take
  qty = number?,            -- quantité réelle (grammes pour kg, pièces sinon)
  accuracy = number?,       -- slice : 0..1
  success = boolean,        -- false si rupture / résultat refusé
  station = string?,        -- "Trancheuse" | "Balance" | "Etalage_Droit" | "Etageres_Murales" | "TPE"
  customer = string?,       -- Name du Model du client dans Workspace.Runtime.Customers
  total = number?,          -- pay : montant encaissé
  happy = boolean?,         -- pay / customerLeft : client content ou fâché
}
```
Ordre typique d'une ligne « jambon » : `MiniGameStart{kind="slice"}` → (mini-jeu) → `ActionPlayed{action="slice"}` → `MiniGameStart{kind="weigh"}` → `ActionPlayed{action="weigh"}`. Une ligne « tapenade » : `ActionPlayed{action="take"}`. Encaissement : `MiniGameStart{kind="pay"}` → `ActionPlayed{action="pay", customer, total}`.

Le serveur fait aussi, visible de tous : à l'encaissement, le client reçoit un `SacKraft` (cloné depuis `Assets.Props`, soudé à sa main droite) avant de repartir ; un client content fait un petit signe (rotation du bras / saut léger), un client fâché secoue la tête. Les produits en vitrine utilisent `Assets.Products.<id>` (repli Parts V1).

## 4. Première personne et animations (client)

- **Caméra** : `player.CameraMode = Enum.CameraMode.LockFirstPerson`. Les fenêtres (tablette, mini-jeux, bilans) libèrent la souris pendant qu'elles sont ouvertes (bouton `Modal = true` ou `UserInputService.MouseBehavior`), puis la reverrouillent. Un petit viseur (point) au centre de l'écran quand aucune fenêtre n'est ouverte.
- **Bras visibles** : en première personne Roblox cache le corps ; on garde les bras/mains visibles (`LocalTransparencyModifier = 0` sur les bras R15) et on les pose en vue par des poses procédurales (modification des `C0` des `Motor6D` d'épaule/coude, interpolées, client uniquement), sans assets d'animation à uploader.
- **Animations à réaliser** (client, déclenchées par `MiniGameStart`, `MiniGameResult` envoyé, `ActionPlayed`, `OrderUpdated`) :
  - *Trancher* : pendant le mini-jeu, la lame tourne, le chariot fait des allers-retours, le bras droit suit la poignée du chariot ; à la fin (`ActionPlayed slice`) des tranches tombent une à une sur une feuille à `SortieTranches` (nombre selon la quantité), puis la feuille est pliée en paquet et vient dans la main.
  - *Peser* : le paquet (ou le produit) est posé sur le plateau (`Pose`), le plateau s'enfonce légèrement, l'écran défile jusqu'au poids validé (`ActionPlayed weigh`), puis le paquet revient en main.
  - *Prendre* : la main se tend vers la vitrine/étagère, une copie du produit (`Assets.Products`, `HeldScale`) vole jusqu'à la main.
  - *Tenir* : les articles terminés de la commande en cours restent visibles en bas de l'écran (empilés dans les mains/sur un plateau).
  - *Encaisser* : la carte entre dans le TPE (`Fente`), l'écran affiche le montant puis « Paiement accepté », les articles partent vers le client (tween vers le client `customer`), les mains redescendent.
  - *Prendre la commande* : petit geste de la main (salut).
  - Retours visuels légers : léger balancement de caméra/mains à la marche (désactivable), petit « pop » d'échelle sur les produits en vitrine quand on les prend.
- Tout s'arrête et se nettoie proprement si la commande est annulée (`OrderUpdated(nil)`), si le personnage meurt/réapparaît, ou si le joueur change de phase.
- Performances : tweens et `RenderStepped` déconnectés à la fin de chaque animation ; pas plus de ~30 tranches simultanées ; aucune physique.
