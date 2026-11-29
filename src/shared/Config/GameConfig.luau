--!strict
-- Valeurs de réglage du gameplay V1 (centralisées ici, jamais en dur dans le code).

local GameConfig = {
	Time = {
		OpenMinute = 8 * 60, -- 8h00
		CloseMinute = 19 * 60, -- 19h00
		LastCustomerMinute = 18 * 60 + 30, -- plus de nouveaux clients après 18h30
		RealSecondsPerDay = 480, -- 8 minutes réelles pour 8h -> 19h
		DaysPerMonth = 5,
		ClosingTimeoutSeconds = 60, -- délai max pour que les derniers clients partent
	},

	Economy = {
		StartMoney = 2000,
		StartReputation = 50, -- 0..100
		Salaries = { 450, 450 }, -- 2 employés, par mois de jeu
		Rent = 500, -- loyer du stand, par mois de jeu
		MinPrice = 0.5,
		MaxPriceFactor = 3, -- prix de vente max = sellPrice par défaut × facteur
		PriceStep = 0.5,
		MaxTipFraction = 0.10, -- pourboire max (fraction du total) pour un client ravi
	},

	Customers = {
		MaxWaiting = 5, -- clients max dans la file
		BaseSpawnInterval = 24, -- secondes à réputation 0
		SpawnIntervalPerReputation = 0.12, -- secondes en moins par point de réputation
		MinSpawnInterval = 10,
		ItemsMin = 1,
		ItemsMax = 3,
		Patience = 75, -- secondes d'attente avant de partir (dans la file)
		PatienceWhileServed = 0.5, -- multiplicateur d'écoulement de la patience pendant la préparation
		PriceSensitivity = 1.0, -- au-delà du prix par défaut, probabilité réduite de commander un produit
		WalkSpeed = 10,
	},

	Reputation = {
		HappyGain = 1.5, -- client satisfait (>= 0.8)
		NeutralGain = 0.3,
		AngryLoss = 3, -- client parti fâché
		BadServiceLoss = 1, -- satisfaction < 0.4
	},

	MiniGames = {
		SliceCursorSpeed = 1.1, -- allers-retours de la jauge par seconde
		SliceTargetWidth = 0.16, -- largeur de la zone parfaite (fraction de la jauge)
		ScaleMaxFactor = 2, -- l'aiguille de la balance va de 0 à 2 × poids demandé
		ScaleSpeed = 0.55, -- allers-retours de l'aiguille par seconde
		ScaleTolerance = 0.10, -- écart toléré sans pénalité (10 %)
		StationMaxDistance = 16, -- studs : distance max joueur <-> poste pour valider un mini-jeu
	},
}

return GameConfig
