# Index des agents

Les définitions se trouvent dans [`.claude/agents/`](../../.claude/agents/). La session principale de Claude est le **coordinateur** : elle choisit les agents, leur confie des tâches et intègre leurs résultats (voir [WORKFLOW.md](WORKFLOW.md)).

Aucun agent n'invente le concept du jeu : tous travaillent à partir de `docs/PROJECT_BRIEF.md`, rempli par l'utilisateur à partir de [PROJECT_BRIEF_TEMPLATE.md](PROJECT_BRIEF_TEMPLATE.md).

| # | Domaine | Nom de l'agent | Responsabilités principales | Propriétaire de |
|---|---|---|---|---|
| 1 | Modèles 3D et environnements | `roblox-modeles-3d` | Maillages, matériaux, collisions, optimisation, import Blender → Studio | Assets 3D qu'il produit et leurs fichiers source |
| 2 | Personnages et animations | `roblox-personnages-animations` | Personnages, PNJ, rigs, animations, intégration | Rigs et animations |
| 3 | Interface utilisateur (UI/UX) | `roblox-ui-ux` | HUD, menus, lisibilité, navigation, mobile | Scripts et instances UI |
| 4 | Cutscenes et cinématiques | `roblox-cinematiques` | Mise en scène, caméra, séquences | Système et données de séquences |
| 5 | Lobby et mondes | `roblox-lobby-mondes` | Agencement, circulation, spawns, zones, téléportation | Organisation des espaces dans Workspace |
| 6 | Audio | `roblox-audio` | Musique, bruitages, voix (ElevenLabs, contenu original), mixage | Sons et SoundGroups |
| 7 | Gameplay et mécaniques | `roblox-gameplay` | Traduit l'idée de l'utilisateur en mécaniques ; n'invente pas le concept | Modules de mécaniques et leur configuration |
| 8 | Code et architecture | `roblox-code-architecture` | Architecture Luau/Rojo, client/serveur, réseau, sécurité, revue de code | `default.project.json`, `rokit.toml`, modules partagés |
| 9 | Économie et monétisation | `roblox-economie-monetisation` | Monnaies, équilibre, Game Passes/Products — rien sans accord explicite | Configuration économique |
| 10 | Progression et XP | `roblox-progression-xp` | XP, niveaux, récompenses, déblocages | Configuration de progression |
| 11 | Multijoueur et social | `roblox-multijoueur-social` | Équipes, groupes, matchmaking, chat, classements, latence | Modules sociaux |
| 12 | Effets visuels (VFX) | `roblox-vfx` | Particules, éclairage, post-traitement, optimisation | Modules d'effets, réglages Lighting (sur accord) |
| 13 | Sauvegardes et données | `roblox-donnees-sauvegardes` | DataStores, schéma, validation, erreurs, migrations | Schéma de données et module de persistance |
| 14 | Tests et QA | `roblox-qa-tests` | Plans de test, tests en play/unitaires, bugs, performance | Plans de test et suivi des bugs |
| 15 | Publication et gestion | `roblox-publication` | Checklist de lancement, page du jeu — ne publie jamais sans accord | Checklist et notes de version |
| 16 | Identité visuelle | `roblox-direction-artistique` | Charte visuelle, palette, style, revue visuelle — n'invente pas l'univers | Charte visuelle |

## Réglages communs
- Tous les agents ont `disallowedTools: Agent` : ils ne peuvent pas lancer d'autres agents. Seul le coordinateur distribue le travail.
- Aucun `model` n'est fixé : chaque agent utilise le modèle de la session qui le lance.
- Aucun `tools` n'est fixé : chaque agent hérite des outils de la session (fichiers, Roblox Studio, Blender, ElevenLabs…). Les limites d'usage sont dans leurs consignes.

## Comment appeler un agent
Demande au coordinateur, par exemple : « Utilise l'agent `roblox-ui-ux` pour… ». Le coordinateur peut aussi les choisir seul selon la tâche.
