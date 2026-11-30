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
		},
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
