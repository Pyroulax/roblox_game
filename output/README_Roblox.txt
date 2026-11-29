COFFRE AU TRÉSOR LOW-POLY — GUIDE D'IMPORT ROBLOX
====================================================

Généré avec Blender 5.3 par ../build_chest.py (relançable :
  blender --background --factory-startup --python build_chest.py)

IMPORTANT — ce qui a été vérifié et ce qui ne l'a pas été
---------------------------------------------------------
Vérifié dans Blender :
  - les 3 FBX ont été réimportés dans Blender : noms des objets, os, groupes de sommets,
    UV, matériau, pivot du couvercle et animation sont présents ; aucune caméra ni lumière ;
  - à chaque image des animations d'ouverture et de fermeture, aucun sommet du couvercle
    ne pénètre dans le corps ; l'avant du couvercle monte et part vers l'arrière.
PAS testé : l'import dans Roblox Studio (je n'y ai pas accès). L'échelle, l'orientation
et l'import d'animation ci-dessous suivent les réglages habituels pour Roblox, mais sont
à confirmer de votre côté.


1. CONTENU
----------
Chest_LowPoly.blend         Scène source (collections Chest_Static et Chest_Rigged,
                            actions Chest_Open et Chest_Close, objets de prévisualisation à part)
Chest_Static.fbx            2 MeshParts : Chest_Base (1056 tris) + Chest_Lid (684 tris)
                            Pivot de Chest_Lid = axe de la charnière
Chest_Animated.fbx          Armature Chest_Rig (os Root -> Lid_Hinge) + 2 maillages skinnés
                            (Chest_Base_Skin : 100 % Root ; Chest_Lid_Skin : 100 % Lid_Hinge)
                            Animation d'ouverture bakée, images 1-54 à 30 i/s (1,8 s)
Chest_Animated_Close.fbx    Même rig, animation de fermeture, images 1-36 (1,2 s)
                            (un FBX = une animation : plus fiable pour l'import Roblox)
Chest_Color.png             Couleur (sRGB), 1024 x 1024
Chest_Metalness.png         Métalité : or = 1 (blanc), bois / serrure = 0 (noir)
Chest_Roughness.png         Rugosité : bois 0,75-0,95 ; or 0,25-0,35
Chest_Normal.png            Normales tangentes, convention OpenGL (+Y vert vers le haut)
OpenChest.server.lua        Script d'ouverture de secours (sans animation FBX)
Preview_Closed.png / Preview_Open.png   Rendus Cycles

Total : 1740 triangles. Un seul matériau (atlas de textures) partagé par les deux pièces.


2. ÉCHELLE ET ORIENTATION
-------------------------
- 1 unité Blender = 1 stud visé. La scène Blender a une échelle d'unité de 0,01
  (longueur en centimètres) et le FBX est écrit en centimètres : 1 cm du FBX = 1 unité.
  C'est le réglage généralement recommandé pour Roblox.
- Taille attendue dans Studio : environ 5,2 x 3,1 x 3,4 studs (largeur x hauteur x profondeur,
  ferrures comprises). Si la taille est 100 fois trop grande ou trop petite, changez l'unité
  de fichier dans les options du 3D Importer (ou redimensionnez le Model uniformément).
- Axes exportés : Y vers le haut, avant -Z (réglage FBX standard Blender -> Roblox).
  L'avant du coffre (serrure) devrait se retrouver du côté +Z du modèle, c'est-à-dire
  probablement à l'opposé du LookVector : tournez le Model de 180° si nécessaire.
  Le script Luau ne dépend pas de cette orientation.


3. IMPORT DU COFFRE STATIQUE (recommandé pour le gameplay)
------------------------------------------------------------
1. Studio > onglet Accueil (ou Avatar) > Import 3D > choisir Chest_Static.fbx.
2. Dans la fenêtre d'aperçu, vérifiez la taille (section 2), puis Import.
   Vous obtenez un Model contenant deux MeshParts : Chest_Base et Chest_Lid.
3. Ancrez les deux pièces (le script le fait aussi).
4. Collisions : pour un objet de décor, CollisionFidelity = Box ou Hull suffit et coûte moins
   cher que Default/PreciseConvexDecomposition.


4. TEXTURES PBR (SurfaceAppearance)
-----------------------------------
1. Importez les 4 PNG (Gestionnaire de ressources > Importer / Bulk Import).
   Ne les compressez pas et gardez-les en 1024 x 1024.
2. Ajoutez un SurfaceAppearance sous Chest_Base, puis renseignez :
     ColorMap      = Chest_Color.png
     MetalnessMap  = Chest_Metalness.png
     RoughnessMap  = Chest_Roughness.png
     NormalMap     = Chest_Normal.png
   AlphaMode = Overlay (aucune transparence n'est utilisée).
3. Copiez/collez ce SurfaceAppearance sous Chest_Lid (les mêmes textures servent aux deux
   pièces grâce à l'atlas). Faites de même sous les MeshParts de la version animée.
4. Mettez la propriété Material des MeshParts sur Plastic (ou SmoothPlastic) : le
   SurfaceAppearance remplace le rendu. Sans SurfaceAppearance, la ColorMap seule n'est pas
   appliquée automatiquement : utilisez TextureID = Chest_Color.png.
Conseil : la métalité de l'or vaut 1 et sa rugosité 0,3 environ ; dans un lieu sans
reflets (Lighting.EnvironmentSpecularScale = 0 ou ciel uniforme), l'or paraît sombre.
Gardez EnvironmentSpecularScale autour de 1 pour un or brillant.


5. VERSION ANIMÉE (rig + animation FBX)
---------------------------------------
1. Import 3D > Chest_Animated.fbx. Studio doit créer un Model contenant les MeshParts
   skinnées et les os (Root, Lid_Hinge) sous forme d'objets Bone.
   S'il ne contient pas d'AnimationController, ajoutez-en un au Model, avec un Animator
   à l'intérieur.
2. Ouvrez l'Animation Editor, sélectionnez ce Model (le rig), puis
   menu "..." > Import > From FBX Animation > Chest_Animated.fbx.
   L'éditeur doit afficher la piste Lid_Hinge (1,8 s à 30 i/s).
3. Publiez l'animation (Publish to Roblox) et notez l'AnimationId.
   Répétez avec Chest_Animated_Close.fbx pour la fermeture.
4. Lecture (Script serveur dans le Model) :

     local animator = script.Parent:WaitForChild("AnimationController"):WaitForChild("Animator")
     local anim = Instance.new("Animation")
     anim.AnimationId = "rbxassetid://VOTRE_ID_OUVERTURE"
     local track = animator:LoadAnimation(anim)
     track.Looped = false
     track:Play()
     task.wait(math.max(track.Length - 0.05, 0))
     track:AdjustSpeed(0)   -- fige le couvercle ouvert sur la dernière image

Remarques sur cette version :
- Les poids sont à 100 % par os, sans déformation intermédiaire : le couvercle bouge rigide.
- Quand une piste non bouclée se termine, le rig revient à sa pose de repos (fermé) :
  d'où le AdjustSpeed(0) ci-dessus. Pour fermer, arrêtez cette piste et jouez la fermeture.
  Si vous préférez un état « ouvert » permanent sans gérer de pistes, utilisez le script
  de secours (section 6) avec Chest_Static.fbx.
- Si l'import d'animation échoue dans votre version de Studio, utilisez la section 6.


6. SCRIPT DE SECOURS : OpenChest.server.lua
-------------------------------------------
Fonctionne avec le Model issu de Chest_Static.fbx.
1. Placez OpenChest.server.lua comme Script (serveur) directement dans le Model qui
   contient Chest_Base et Chest_Lid.
2. Charnière : le script fait tourner Chest_Lid autour d'une Attachment nommée "Hinge"
   située dans Chest_Lid.
   - Si elle n'existe pas, le script la calcule (bord arrière du couvercle, 0,06 stud sous
     le haut des fûts de charnière dorés) et la crée : lancez une fois le jeu, regardez où
     elle se trouve (Attachment visible quand elle est sélectionnée).
   - Pour un réglage fin : avant de lancer, ajoutez vous-même une Attachment "Hinge" dans
     Chest_Lid et placez-la au centre des fûts de charnière, à l'arrière, à la jonction
     couvercle/corps (dans Blender : X = 0, Y = +1,58, Z = 1,90 depuis le bas du coffre).
     Seule sa position compte ; l'axe de rotation est la largeur du coffre.
   - Si l'arrière est mal détecté (le couvercle s'ouvrirait vers l'avant), ajoutez
     l'attribut numérique HingeBackSign = 1 ou -1 sur le Model.
3. Le sens de rotation est choisi automatiquement pour que l'avant du couvercle monte.
4. Un ProximityPrompt "Ouvrir"/"Fermer" est créé sur Chest_Base. Les courbes reprennent
   l'animation Blender : anticipation, ouverture à 112°, rebond, stabilisation à 105°.
5. Depuis un autre script : Model:SetAttribute("RequestOpen", true) ou false.
   L'attribut "IsOpen" indique l'état.
Alternative physique : un HingeConstraint (Attachment0 dans Chest_Base, Attachment1 dans
Chest_Lid, toutes deux sur l'axe de charnière avec l'axe X orienté selon la largeur),
ActuatorType = Servo, TargetAngle = 105 ou -105 selon le sens, couvercle non ancré.
C'est moins prévisible que le script, mais ça fonctionne avec la physique.


7. LIMITES CONNUES
------------------
- Le FBX ne référence pas les textures de manière exploitable par Roblox : passez par
  SurfaceAppearance (section 4).
- Une seule animation par fichier FBX (ouverture et fermeture séparées).
- La carte de normales est en convention OpenGL, celle qu'attend Roblox d'après sa doc ;
  si les rainures du bois paraissent « en relief » au lieu d'être creusées, inversez le
  canal vert.
- Les textures sont générées dans l'espace UV par projection cubique par face :
  plusieurs faces opposées partagent la même zone de l'atlas (aucun impact visible, mais
  les textures ne se prêtent pas à de la peinture unique par face).
