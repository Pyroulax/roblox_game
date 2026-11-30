--!strict
-- Valeurs de réglage du gameplay (centralisées ici, jamais en dur dans le code).
-- V1.3 : semaine, horaires avec pause de midi, mois de 2 semaines, postes à position fixe.

local GameConfig = {
	Time = {
		-- 1 heure de jeu = 60 s réelles (journée complète 9h–13h + 16h–19h30 ≈ 7 min 30).
		RealSecondsPerGameHour = 60,
		-- Le jour 1 de la partie est un mardi. Index : 1 = lundi … 7 = dimanche.
		FirstWeekday = 2,
		WeekdayNames = { "Lundi", "Mardi", "Mercredi", "Jeudi", "Vendredi", "Samedi", "Dimanche" },
		-- Plages d'ouverture par jour de la semaine, en minutes depuis minuit. Vide = fermé toute la journée.
		Schedule = {
			[1] = {}, -- lundi : fermé
			[2] = { { 9 * 60, 13 * 60 }, { 16 * 60, 19 * 60 + 30 } },
			[3] = { { 9 * 60, 13 * 60 }, { 16 * 60, 19 * 60 + 30 } },
			[4] = { { 9 * 60, 13 * 60 }, { 16 * 60, 19 * 60 + 30 } },
			[5] = { { 9 * 60, 13 * 60 }, { 16 * 60, 19 * 60 + 30 } },
			[6] = { { 9 * 60, 13 * 60 }, { 16 * 60, 19 * 60 + 30 } },
			[7] = { { 9 * 60, 13 * 60 } }, -- dimanche : matin seulement
		},
		LastCustomerMarginMinutes = 15, -- plus de nouveaux clients dans le dernier quart d'heure d'une plage
		DaysPerMonth = 14, -- jours calendaires (2 semaines = 12 journées ouvertes)
		ClosingTimeoutSeconds = 60, -- délai max pour que les derniers clients partent (pause ou fermeture)
	},

	Economy = {
		StartMoney = 2000,
		StartReputation = 50, -- 0..100
		Salaries = { 180, 180 }, -- 2 employés, par mois de jeu (2 semaines)
		Rent = 250, -- loyer du stand, par mois de jeu
		MinPrice = 0.5,
		MaxPriceFactor = 3, -- prix de vente max = sellPrice par défaut × facteur
		PriceStep = 0.5,
		MaxTipFraction = 0.10, -- pourboire max (fraction du total) pour un client ravi
	},

	Customers = {
		MaxWaiting = 5, -- clients max dans la file
		BaseSpawnInterval = 26, -- secondes à réputation 0
		SpawnIntervalPerReputation = 0.12, -- secondes en moins par point de réputation
		MinSpawnInterval = 12,
		ItemsMin = 1,
		ItemsMax = 3,
		Patience = 120, -- secondes d'attente avant de partir (dans la file)
		PatienceWhileServed = 0.35, -- multiplicateur d'écoulement de la patience pendant la préparation
		PriceSensitivity = 1.0, -- au-delà du prix par défaut, probabilité réduite de commander un produit
		WalkSpeed = 10,
	},

	Reputation = {
		HappyGain = 1.5, -- client satisfait (>= 0.8)
		NeutralGain = 0.3,
		AngryLoss = 3, -- client parti fâché
		BadServiceLoss = 1, -- satisfaction < 0.4
		WrongPickLoss = 0.5, -- mauvais article pris en vitrine
	},

	Service = {
		WrongPickPenalty = 0.2, -- satisfaction de la ligne retirée à chaque mauvais article pris
	},

	-- V1.4 : vitrine (stock exposé) séparée de la réserve. Les clients n'achètent que ce qui est en vitrine.
	Display = {
		CapacityKg = 3, -- quantité max exposée pour un produit au poids (kg)
		CapacityPieces = 8, -- quantité max exposée pour un produit à l'unité
		StartFillFraction = 0.6, -- remplissage de la vitrine en début de partie (fraction de la capacité)
	},

	-- V1.4 : employés à missions (ils ne servent jamais les clients).
	Employees = {
		Roster = {
			{ id = "marco", name = "Marco", shirt = Color3.fromRGB(165, 196, 58) },
			{ id = "giulia", name = "Giulia", shirt = Color3.fromRGB(196, 90, 70) },
		},
		WalkSpeed = 9,
		BaseSpeed = 1.0, -- multiplicateur de vitesse au niveau 1
		SpeedPerLevel = 0.12, -- +12 % de vitesse par niveau
		MaxLevel = 5,
		XpPerMission = 10,
		XpPerLevel = 40, -- XP nécessaire pour passer chaque niveau
		QueueMax = 3, -- missions en attente max par employé
		Missions = {
			-- durées de base en secondes réelles (divisées par la vitesse de l'employé)
			refill = 8, -- remplir la vitrine d'un produit depuis la réserve
			store = 14, -- ranger la livraison du matin en chambre froide
			cook = 0, -- la durée vient de la recette (prep + cuisson)
			clean = 12, -- V1.5 : nettoyer la boutique (+Cleanliness.CleanAmount)
			catering = 0, -- V1.5 : durée = Catering.PrepSeconds
		},
	},

	-- V1.5 (Lot B) : profils de clients. weight = probabilité relative ; patience et pourboire multipliés.
	CustomerTypes = {
		normal = { weight = 6, patience = 1.0, tip = 1.0, label = "" },
		presse = { weight = 2, patience = 0.6, tip = 0.8, label = "Pressé" },
		bavard = { weight = 2, patience = 1.5, tip = 1.5, label = "Bavard" },
	},
	-- Habitués : prénom fixe et produit préféré (toujours une ligne de ce produit s'il est en vitrine).
	-- Prénoms provisoires, à valider/modifier par l'utilisateur.
	Regulars = {
		Chance = 0.2, -- probabilité qu'un nouveau client soit un habitué (s'il n'est pas déjà venu aujourd'hui)
		List = {
			{ id = "regular_1", name = "Mme Rossi", favorite = "jambon_parme" },
			{ id = "regular_2", name = "M. Bernard", favorite = "parmesan" },
			{ id = "regular_3", name = "Lucie", favorite = "tiramisu" },
			{ id = "regular_4", name = "M. Moretti", favorite = "vin" },
			{ id = "regular_5", name = "Sophie", favorite = "lasagnes" },
		},
		TipBonus = 1.3,
	},
	-- Note sur 5 étoiles calculée à la fin de chaque client servi (satisfaction 0..1 -> 1..5 étoiles).
	Reviews = {
		StarThresholds = { 0.2, 0.4, 0.6, 0.8 }, -- au-dessus de chaque seuil : +1 étoile (1 à 5)
		ReputationPerStar = { [1] = -2, [2] = -1, [3] = 0, [4] = 0.8, [5] = 1.5 }, -- remplace HappyGain/NeutralGain/BadServiceLoss
		RecentCount = 20, -- moyenne affichée sur les N derniers avis
	},

	-- V1.5 : propreté de la boutique (0..100).
	Cleanliness = {
		Start = 100,
		PerCustomer = 2.5, -- perte par client servi
		PerSlice = 1, -- perte par découpe à la trancheuse
		CleanAmount = 45, -- gain d'une mission « nettoyer »
		NightReset = 10, -- gain automatique chaque nuit (ménage de fermeture rapide)
		DirtyThreshold = 50, -- en dessous : taches visibles, réputation gagnée réduite de moitié
		VeryDirtyThreshold = 25, -- en dessous : -1 étoile sur chaque avis
	},

	-- V1.5 : inspection sanitaire surprise (environ une fois par mois).
	Inspection = {
		ChancePerOpenDay = 0.12, -- tirée à l'ouverture de chaque journée, au plus une fois par mois
		MinCleanliness = 60,
		FinePerFault = 120,
		BonusReputation = 4, -- aucune faute
		FaultReputation = 3, -- par faute
		-- Fautes : propreté < MinCleanliness ; cartons non rangés (chaîne du froid) ; produit en vitrine périmant ce soir.
	},

	-- V1.5 : papiers mensuels (mini-jeu de déclaration sur la tablette).
	Paperwork = {
		AvailableFromDayInMonth = 8, -- disponible à partir du 8e jour du mois
		Questions = 3,
		LateFine = 150, -- pas faits à la fin du mois
		ErrorFine = 40, -- par mauvaise réponse
	},

	-- V1.5 : commandes traiteur (onglet « Traiteur » de la tablette).
	Catering = {
		OfferChancePerDay = 0.6, -- chance qu'une nouvelle offre arrive le matin
		MaxOffers = 2, -- offres en attente de réponse
		MaxActive = 2, -- commandes acceptées en cours
		PriceFactor = 1.6, -- prix = somme des prix de vente par défaut × facteur
		DeadlineDays = { 1, 2 }, -- livraison 1 ou 2 jours après l'offre
		DeadlineHours = { 12 * 60, 18 * 60 }, -- heure limite (minutes)
		PrepSeconds = 25, -- mission employé « traiteur » (divisée par la vitesse)
		FailReputation = 6,
		Templates = {
			{ name = "Plateau apéritif (10 pers.)", items = { salami = 0.4, coppa = 0.3, pecorino = 0.3, olives_provencales = 0.3 } },
			{ name = "Plateau charcuterie (20 pers.)", items = { jambon_parme = 0.6, coppa = 0.5, mortadelle = 0.5, speck = 0.4 } },
			{ name = "Buffet italien (15 pers.)", items = { lasagnes = 12, mozzarella = 8, parmesan = 0.4 } },
			{ name = "Desserts (12 pers.)", items = { tiramisu = 12, panettone = 2 } },
		},
	},

	-- V1.5 : améliorations achetées une fois (onglet « Boutique » de la tablette). Effets à valider par l'utilisateur.
	Upgrades = {
		{ id = "trancheuse_rapide", name = "Trancheuse rapide", price = 600, desc = "Découpe plus facile : zone parfaite +50 %." },
		{ id = "balance_2", name = "Balance de précision", price = 400, desc = "Pesée plus facile : tolérance doublée, aiguille plus lente." },
		{ id = "vitrine_agrandie", name = "Vitrine agrandie", price = 800, desc = "Capacité de la vitrine +50 %." },
		{ id = "decoration", name = "Décoration", price = 300, desc = "+5 réputation, et +20 % de réputation gagnée." },
		{ id = "machine_cafe", name = "Machine à café", price = 500, desc = "Les clients patientent 30 % plus longtemps et laissent +20 % de pourboire." },
	},
	UpgradeEffects = {
		trancheuse_rapide = { sliceTargetWidth = 1.5 },
		balance_2 = { scaleTolerance = 2, scaleSpeed = 0.8 },
		vitrine_agrandie = { displayCapacity = 1.5 },
		decoration = { reputationNow = 5, reputationGain = 1.2 },
		machine_cafe = { patience = 1.3, tip = 1.2 },
	},

	MiniGames = {
		SliceCursorSpeed = 1.1, -- allers-retours de la jauge par seconde
		SliceTargetWidth = 0.16, -- largeur de la zone parfaite (fraction de la jauge)
		ScaleMaxFactor = 2, -- l'aiguille de la balance va de 0 à 2 × poids demandé
		ScaleSpeed = 0.55, -- allers-retours de l'aiguille par seconde
		ScaleTolerance = 0.10, -- écart toléré sans pénalité (10 %)
		StationMaxDistance = 16, -- studs : distance max joueur <-> poste pour valider un mini-jeu
	},

	-- Postes : point où le joueur est placé (pieds) et point qu'il regarde pendant l'action.
	-- Le joueur est figé à cet endroit tant que l'action n'est pas terminée (spec V1.3 §3).
	Stations = {
		Trancheuse = { stand = Vector3.new(22.6, 3.3, -26.6), look = Vector3.new(22.6, 4.2, -29.5) },
		Balance = { stand = Vector3.new(28.15, 3.3, -22.9), look = Vector3.new(28.2, 3.8, -20.1) },
		Etalage_Gauche = { stand = Vector3.new(20.8, 3.3, -25.6), look = Vector3.new(20.8, 3.0, -20.6) },
		Etalage_Droit = { stand = Vector3.new(35.8, 3.3, -25.6), look = Vector3.new(35.8, 3.0, -20.6) },
		Etageres_Murales = { stand = Vector3.new(30.0, 3.3, -27.2), look = Vector3.new(30.0, 5.2, -30.2) },
		Preparation = { stand = Vector3.new(31.6, 3.3, -25.6), look = Vector3.new(31.6, 3.2, -23.4) },
		PileSacs = { stand = Vector3.new(17.0, 3.3, -25.6), look = Vector3.new(17.0, 3.2, -23.4) },
		TPE = { stand = Vector3.new(13.8, 3.3, -25.2), look = Vector3.new(12.6, 4.6, -21.6) },
	},
}

return GameConfig
