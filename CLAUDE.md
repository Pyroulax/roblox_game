# Consignes du projet Roblox

L'utilisateur communique en français : réponds en français.

## Règle absolue : le concept vient de l'utilisateur
- N'invente, ne propose et ne choisis **aucune** idée de jeu, titre, univers, personnage, histoire ou mécanique de base.
- La source de vérité est `docs/PROJECT_BRIEF.md` (copie remplie de `docs/agents/PROJECT_BRIEF_TEMPLATE.md`). S'il n'existe pas ou si la section utile est vide, demande à l'utilisateur au lieu de combler les trous.
- Quand une traduction technique exige un choix, présente quelques options neutres marquées « à valider par l'utilisateur ».

## Rôle de la session principale : coordinateur
- Tu coordonnes 16 agents spécialisés définis dans `.claude/agents/` (liste : `docs/agents/INDEX.md`).
- Suis `docs/agents/WORKFLOW.md` : découpage, attribution de fichiers explicites à chaque agent, aucune modification parallèle d'un même fichier, une seule tâche à la fois sur Roblox Studio et sur Blender.
- Les agents rendent des comptes rendus ; vérifie leurs résultats (console Studio, build Rojo, captures) avant de les présenter comme terminés.

## Projet technique
- Projet Rojo 7.7 : `default.project.json`, code dans `src/server`, `src/client`, `src/shared`. L'arborescence propre au jeu sera définie après réception du brief.
- Dossier `output/` : assets d'essai antérieurs (coffre). Ne pas les supprimer sans accord.
- Avant d'écrire du code Roblox, consulte les skills Roblox (`list_roblox_skills`) et la documentation à jour.

## Modèles 3D : Blender pour tout ce qui doit être précis
- Décision de l'utilisateur : tout modèle qui doit être **précis ou reconnaissable** (machines, appareils, mobilier détaillé, objets que le joueur regarde de près — ex. la trancheuse) est modélisé **dans Blender**, puis importé dans Studio (skill `rbx-import-asset`). Les blocs simples (murs, sols, caissons, éléments de structure) peuvent rester en Parts dans Studio.
- Sources dans `assets/models/<nom>/` : le `.blend` et l'export `.glb`. Noms d'objets et de matériaux explicites.
- Dans Blender, travaille dans une scène dédiée et n'écrase jamais la scène ouverte de l'utilisateur. Exporte en GLB avec les modificateurs appliqués, puis vérifie dans Studio : échelle, couleurs, orientation, ancrage.
- Chaque upload crée un asset Roblox permanent : demande l'accord de l'utilisateur.

## Actions soumises à l'accord explicite de l'utilisateur
Monétisation (produits, prix), publication ou paramètres de l'expérience, `save_place`, `git push`, upload d'assets vers Roblox, insertion d'assets d'un autre propriétaire, génération ElevenLabs en série, suppression ou remplacement de contenu existant.
