# Méthode de travail des agents

## 1. Rôles
- **Utilisateur** : seul auteur de l'idée du jeu, du brief, des textes, des choix créatifs. Valide la monétisation, la publication, les envois sur GitHub et toute action sur son compte.
- **Coordinateur** (session principale de Claude) : découpe le travail, choisit les agents, attribue les fichiers, intègre les résultats, fait le lien avec l'utilisateur.
- **Agents spécialisés** (`.claude/agents/`) : exécutent une tâche précise dans leur domaine et rendent un compte rendu structuré. Ils ne lancent pas d'autres agents.

## 2. Règle n°1 : le brief
- La source de vérité est `docs/PROJECT_BRIEF.md`, copie remplie par l'utilisateur de [PROJECT_BRIEF_TEMPLATE.md](PROJECT_BRIEF_TEMPLATE.md).
- **Tant que ce fichier n'existe pas ou que la section concernée est vide, aucun agent ne conçoit ni ne construit le jeu.**
- Personne n'invente de concept, titre, univers, personnage, histoire ou mécanique de base. Quand un choix manque, l'agent le signale dans « Questions ouvertes » ; quand une traduction technique demande une option, il la marque « à valider par l'utilisateur ».
- Toute modification du brief est faite ou validée par l'utilisateur.

## 3. Cycle d'une tâche
1. **Cadrage** : le coordinateur relit le brief et identifie la fonctionnalité à produire.
2. **Découpage** : il décompose en tâches par domaine et note les dépendances (voir §5).
3. **Attribution** : chaque tâche donne à un agent :
   - l'objectif et les critères d'acceptation ;
   - la **liste explicite des fichiers/instances qu'il peut modifier** ;
   - les entrées dont il dispose (spécifications d'autres agents, extraits du brief).
4. **Exécution** : l'agent travaille uniquement sur ses fichiers assignés et rend son compte rendu au format défini dans sa fiche.
5. **Revue** : `roblox-code-architecture` relit le code ; `roblox-direction-artistique` relit le visuel ; `roblox-qa-tests` teste.
6. **Intégration** : le coordinateur intègre, vérifie la console Studio et le build Rojo, puis présente le résultat à l'utilisateur.
7. **Validation utilisateur** puis, sur sa demande seulement, commit Git (et push avec son accord explicite).

## 4. Éviter les conflits de fichiers
- **Un fichier = un propriétaire par tâche.** Deux agents ne modifient jamais le même fichier ou la même instance Studio en parallèle.
- Les **fichiers partagés** (`default.project.json`, `rokit.toml`, modules communs, contrats réseau) appartiennent à `roblox-code-architecture`. Le schéma de données appartient à `roblox-donnees-sauvegardes`. Les autres agents leur **demandent** les changements via le coordinateur.
- Travail en parallèle autorisé seulement si les listes de fichiers ne se recouvrent pas. Sinon : exécution séquentielle.
- Un agent qui a besoin de modifier un fichier hors de sa liste s'arrête et le signale.
- **Roblox Studio est une ressource unique** : une seule tâche à la fois modifie la place ouverte ou lance un test en play. Le coordinateur sérialise ces tâches.
- **Blender** : une seule tâche à la fois sur la scène ouverte.
- L'arborescence du jeu (dossiers sous `src/`, dossiers d'assets) sera définie par `roblox-code-architecture` **après** réception du brief. Aucune arborescence spécifique au jeu n'est imposée avant.

## 5. Dépendances habituelles
```
Brief utilisateur
 ├─ roblox-direction-artistique (charte) ──► modèles 3D, personnages, VFX, UI, lobby
 ├─ roblox-gameplay (spécifications) ──► économie, progression, multijoueur, UI, audio, cinématiques
 └─ roblox-code-architecture (structure, contrats réseau) ──► tous les agents qui codent
roblox-donnees-sauvegardes ◄── économie, progression, multijoueur (champs demandés)
roblox-lobby-mondes (blockout) ──► roblox-modeles-3d (assets) ──► roblox-vfx (éclairage)
Tous ──► roblox-qa-tests ──► roblox-publication
```

## 6. Ce qui exige l'accord explicite de l'utilisateur
- Toute monétisation (création de produit, prix en Robux).
- Publication, changement de paramètres de l'expérience, `save_place` sur une place en ligne.
- `git push` vers GitHub.
- Insertion d'un asset appartenant à un autre propriétaire ; upload d'un asset (audio, image, modèle) vers Roblox.
- Génération ElevenLabs en série (crédits limités) ; tout contenu vocal.
- Modification destructive d'un contenu existant (suppression, remplacement).

## 7. Outils et leur usage prévu
| Outil | Usage | Agents principaux |
|---|---|---|
| Roblox Studio (MCP) | Code Luau, instances, tests en play, captures, génération Roblox, Open Cloud | Tous ; une tâche à la fois |
| Rojo | Synchronisation `src/` ↔ Studio | `roblox-code-architecture` et agents qui codent |
| Blender (MCP) | Modélisation, rigs, export FBX/glTF | `roblox-modeles-3d`, `roblox-personnages-animations` |
| ElevenLabs (MCP) | Bruitages, musique, voix originales | `roblox-audio` |
| Git / GitHub | Historique local ; push seulement avec accord | Coordinateur, `roblox-code-architecture` |
| Skills Roblox (`list_roblox_skills`) | Documentation et procédures à jour | Tous, avant d'écrire du code |

## 8. Format commun des comptes rendus
Chaque fiche d'agent précise son format. Sections toujours présentes : **Résumé**, **Livrables**, **Questions ouvertes**, **Vérifications effectuées**. Un agent ne déclare jamais « terminé » ce qu'il n'a pas vérifié.
