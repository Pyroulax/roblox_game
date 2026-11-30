--!strict
-- DataService : persistance des données du commerce.
-- Schéma v3 : docs/specs/V1_GAMEPLAY.md §7 + V1_4_LOT_A.md §7 + V1_5_LOT_B.md §9
-- (migrations v1 -> v2 -> v3 incluses).
-- Propriétaire : roblox-donnees-sauvegardes. Les autres agents demandent l'ajout de champs.
--
-- Stockage : DataStore "LEpiSeRit_Shop_v1", clé "shop_<UserId>".
-- Valeur stockée (enveloppe) :
--   { data = <Data>, session = { id = string, time = number } | nil }
-- `session` est un verrou léger : il indique quel serveur utilise la sauvegarde.
-- Il expire après LOCK_EXPIRY secondes sans rafraîchissement (l'autosave le rafraîchit).
--
-- Seule donnée personnelle : le UserId (dans la clé et dans les userIds associés à la clé,
-- ce qui permet de retrouver et supprimer la clé lors d'une demande d'effacement).

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = Shared:WaitForChild("Config")
local GameConfig = require(Config:WaitForChild("GameConfig") :: ModuleScript)
local Products = require(Config:WaitForChild("Products") :: ModuleScript)

-- Types -----------------------------------------------------------------------

export type Lot = { qty: number, expiresDay: number }

export type MonthStats = {
	revenue: number,
	supplierCosts: number,
	tips: number,
	customersServed: number,
	customersLost: number,
	waste: number,
	inspectionFines: number, -- v3 : amendes d'inspection du mois (bilan mensuel)
}

export type Totals = {
	revenue: number,
	customersServed: number,
	customersLost: number,
	daysPlayed: number,
	bankruptcies: number,
}

export type EmployeeData = { level: number, xp: number }

-- v3 : avis clients. recent = étoiles (1..5) dans l'ordre chronologique, le plus récent EN DERNIER,
-- au plus Reviews.RecentCount ; total = somme de toutes les étoiles depuis le début ; count = nombre d'avis.
export type Reviews = { recent: { number }, total: number, count: number }

-- v3 : commande traiteur. id = entier >= 1 (unique, attribué depuis catering.nextId).
export type CateringOrder = {
	id: number,
	name: string,
	items: { [string]: number }, -- productId -> quantité (kg ou pièces), > 0
	price: number,
	deadlineDay: number,
	deadlineMinute: number, -- minutes depuis minuit (0..1439)
	status: string?, -- active uniquement : "todo" | "preparing" | "ready"
}

export type Catering = { offers: { CateringOrder }, active: { CateringOrder }, nextId: number }

export type Data = {
	version: number,
	money: number,
	reputation: number,
	day: number,
	stockLots: { [string]: { Lot } }, -- réserve (chambre froide), par produit
	displayLots: { [string]: { Lot } }, -- v2 : vitrine, par produit
	toStoreLots: { [string]: { Lot } }, -- v2 : cartons à ranger, par produit OU ingrédient
	ingredientLots: { [string]: { Lot } }, -- v2 : réserve d'ingrédients (kits)
	prices: { [string]: number },
	pendingDeliveries: { [string]: number }, -- produits ET ingrédients (v2)
	supplierBill: number,
	month: MonthStats,
	totals: Totals,
	employees: { [string]: EmployeeData }, -- v2 : par id de GameConfig.Employees.Roster
	cleanliness: number, -- v3 : 0..100
	upgrades: { [string]: boolean }, -- v3 : { [upgradeId] = true }, ids de GameConfig.Upgrades
	reviews: Reviews, -- v3
	catering: Catering, -- v3
	paperwork: { monthDone: number }, -- v3 : numéro du dernier mois dont les papiers sont faits (0 = aucun)
	inspection: { lastMonth: number }, -- v3 : numéro du dernier mois inspecté (0 = aucun)
}

type Session = {
	player: Player,
	userId: number,
	key: string,
	canSave: boolean, -- false : on ne doit jamais écrire (chargement échoué, verrou perdu...)
	saving: boolean,
	lastWrite: number, -- os.clock() de la dernière écriture
	released: boolean,
}

-- Réglages ---------------------------------------------------------------------

local STORE_NAME = "LEpiSeRit_Shop_v1"
local KEY_PREFIX = "shop_"
local CURRENT_VERSION = 3

local LOCK_EXPIRY = 300 -- s : un verrou plus vieux est considéré comme abandonné
local LOCK_RETRIES = 3 -- tentatives si la sauvegarde est verrouillée par un autre serveur
local LOCK_RETRY_DELAY = 6 -- s entre deux tentatives de prise de verrou

local MAX_ATTEMPTS = 4 -- tentatives par requête DataStore (erreurs passagères)
local BACKOFF_BASE = 1 -- s ; délai = BACKOFF_BASE * 2^(n-1) + aléa
local MIN_WRITE_INTERVAL = 6 -- s entre deux écritures sur la même clé
local BUDGET_WAIT_MAX = 10 -- s d'attente max du budget de requêtes (hors arrêt)

local AUTOSAVE_INTERVAL = 60 -- s
local SHUTDOWN_TIMEOUT = 25 -- s (BindToClose laisse 30 s au total)

-- Bornes d'assainissement
local MONEY_LIMIT = 1e12
local COUNTER_LIMIT = 1e12
local DAY_LIMIT = 1e6
local QTY_LIMIT = 1e6
local MAX_LOTS_PER_PRODUCT = 200

-- État du module ----------------------------------------------------------------

local DataService = {}

local serverId: string = if game.JobId ~= "" then game.JobId else "studio-" .. HttpService:GenerateGUID(false)

local store: DataStore? = nil
local unavailable = false -- persistance indisponible pour tout le serveur
local unavailableWarned = false
local initialized = false
local shuttingDown = false

local sessions: { [number]: Session } = {}
local autosaveSource: ((Player) -> Data?)? = nil
local activeReleases = 0

local function warnf(fmt: string, ...: any)
	warn(string.format("[DataService] " .. fmt, ...))
end

-- Erreurs indiquant que la persistance ne peut pas fonctionner sur ce serveur
-- (Studio sans « Enable Studio Access to API Services », place non publiée...).
local FATAL_PATTERNS = {
	"403",
	"StudioAccessToApisNotAllowed",
	"API access",
	"publish this place",
	"must publish",
	"not allowed to access",
	"509",
}

local function isFatalError(err: string): boolean
	for _, pattern in FATAL_PATTERNS do
		if string.find(err, pattern, 1, true) then
			return true
		end
	end
	return false
end

local function markUnavailable(reason: string)
	unavailable = true
	if not unavailableWarned then
		unavailableWarned = true
		warnf(
			"Sauvegarde indisponible (%s). La partie continue sans sauvegarde. "
				.. "En Studio : Game Settings > Security > Enable Studio Access to API Services (place publiée requise).",
			reason
		)
	end
end

local function getStore(): DataStore?
	if unavailable then
		return nil
	end
	if store then
		return store
	end
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if ok then
		store = result
		return result
	end
	markUnavailable(tostring(result))
	return nil
end

-- Attend que le budget de requêtes lecture + écriture soit positif (UpdateAsync consomme les deux).
local function waitForBudget()
	local deadline = os.clock() + (if shuttingDown then 2 else BUDGET_WAIT_MAX)
	while os.clock() < deadline do
		local ok, enough = pcall(function()
			return DataStoreService:GetRequestBudgetForRequestType(Enum.DataStoreRequestType.StandardRead) > 0
				and DataStoreService:GetRequestBudgetForRequestType(Enum.DataStoreRequestType.StandardWrite) > 0
		end)
		if not ok or enough then
			return
		end
		task.wait(0.5)
	end
end

-- Exécute UpdateAsync avec nouvelles tentatives et délai exponentiel.
-- Renvoie (ok, résultat | message d'erreur, fatal).
local function updateWithRetry(key: string, transform: (any, any) -> (any, any)): (boolean, any, boolean)
	local ds = getStore()
	if not ds then
		return false, "unavailable", true
	end
	local lastErr = "?"
	local attempts = if shuttingDown then 2 else MAX_ATTEMPTS
	for attempt = 1, attempts do
		waitForBudget()
		local ok, result = pcall(function()
			return ds:UpdateAsync(key, transform)
		end)
		if ok then
			return true, result, false
		end
		lastErr = tostring(result)
		if isFatalError(lastErr) then
			markUnavailable(lastErr)
			return false, lastErr, true
		end
		if attempt < attempts then
			task.wait(BACKOFF_BASE * 2 ^ (attempt - 1) + math.random() * 0.5)
		end
	end
	return false, lastErr, false
end

-- Utilitaires numériques --------------------------------------------------------------

local function isFiniteNumber(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function num(v: any, default: number, minV: number, maxV: number): number
	if not isFiniteNumber(v) then
		return default
	end
	return math.clamp(v, minV, maxV)
end

local function int(v: any, default: number, minV: number, maxV: number): number
	return math.floor(num(v, default, minV, maxV))
end

-- Arrondi au millionième (évite 1.2000000000000002 kg après des soustractions).
local function round6(x: number): number
	return math.floor(x * 1e6 + 0.5) / 1e6
end

local EPS = 1e-6

-- Lots (utilitaires purs, exposés au gameplay) -----------------------------------------

local function sortLots(lots: { Lot })
	table.sort(lots, function(a, b)
		return a.expiresDay < b.expiresDay
	end)
end

-- Somme des quantités d'une liste de lots.
function DataService.LotsTotal(lots: { Lot }?): number
	local total = 0
	if lots then
		for _, lot in lots do
			total += lot.qty
		end
	end
	return round6(total)
end

-- Ajoute une quantité à une liste de lots (fusion avec un lot de même échéance), garde l'ordre FIFO.
function DataService.AddLot(lots: { Lot }, qty: number, expiresDay: number)
	qty = round6(qty)
	if qty <= EPS then
		return
	end
	for _, lot in lots do
		if lot.expiresDay == expiresDay then
			lot.qty = round6(lot.qty + qty)
			return
		end
	end
	table.insert(lots, { qty = qty, expiresDay = expiresDay })
	sortLots(lots)
end

-- Retire jusqu'à `qty` des lots les plus anciens (FIFO), en place.
-- Renvoie (lots retirés avec leur échéance, quantité réellement retirée).
function DataService.TakeFIFO(lots: { Lot }, qty: number): ({ Lot }, number)
	local taken: { Lot } = {}
	local remaining = round6(qty)
	local total = 0
	while remaining > EPS and #lots > 0 do
		local lot = lots[1]
		local part = math.min(lot.qty, remaining)
		lot.qty = round6(lot.qty - part)
		remaining = round6(remaining - part)
		total += part
		table.insert(taken, { qty = round6(part), expiresDay = lot.expiresDay })
		if lot.qty <= EPS then
			table.remove(lots, 1)
		end
	end
	return taken, round6(total)
end

-- Capacité de la vitrine pour un produit (kg ou pièces) ; 0 si produit inconnu.
-- `upgrades` (optionnel, data.upgrades) : applique UpgradeEffects.vitrine_agrandie.displayCapacity (V1.5 §7).
-- Produits à l'unité : capacité entière (arrondie à l'inférieur).
function DataService.DisplayCapacity(productId: string, upgrades: { [string]: boolean }?): number
	local p = Products.Get(productId)
	if not p then
		return 0
	end
	local base = if p.unit == "kg" then GameConfig.Display.CapacityKg else GameConfig.Display.CapacityPieces
	if upgrades and upgrades.vitrine_agrandie == true then
		local effects = (GameConfig :: any).UpgradeEffects
		local factor = effects and effects.vitrine_agrandie and effects.vitrine_agrandie.displayCapacity
		if isFiniteNumber(factor) and factor > 0 then
			base *= factor
		end
	end
	if p.unit == "piece" then
		base = math.floor(base + EPS)
	end
	return round6(base)
end

-- Transfère des lots de la réserve (stockLots) vers la vitrine (displayLots), FIFO, en conservant
-- l'échéance des lots. Remplit jusqu'à `targetQty` (par défaut : la capacité), jamais au-delà de la capacité.
-- Produits à l'unité : quantités entières. Renvoie la quantité transférée.
-- `data` doit avoir des tables `stockLots` et `displayLots` ; `data.upgrades` (v3) est pris en compte.
function DataService.FillDisplay(data: any, productId: string, targetQty: number?): number
	local p = Products.Get(productId)
	if not p then
		return 0
	end
	local capacity = DataService.DisplayCapacity(productId, if type(data.upgrades) == "table" then data.upgrades else nil)
	local target = math.min(if targetQty ~= nil then targetQty else capacity, capacity)
	if p.unit == "piece" then
		target = math.floor(target + EPS)
	end
	data.stockLots[productId] = data.stockLots[productId] or {}
	data.displayLots[productId] = data.displayLots[productId] or {}
	local stock: { Lot } = data.stockLots[productId]
	local display: { Lot } = data.displayLots[productId]

	local amount = math.min(target - DataService.LotsTotal(display), DataService.LotsTotal(stock))
	if p.unit == "piece" then
		amount = math.floor(amount + EPS)
	end
	amount = round6(amount)
	if amount <= EPS then
		return 0
	end
	local taken, moved = DataService.TakeFIFO(stock, amount)
	for _, lot in taken do
		DataService.AddLot(display, lot.qty, lot.expiresDay)
	end
	return moved
end

-- Remplissage de départ de toutes les vitrines (StartFillFraction × capacité).
local function fillAllDisplaysAtStart(data: any)
	for _, p in Products.List do
		DataService.FillDisplay(data, p.id, GameConfig.Display.StartFillFraction * DataService.DisplayCapacity(p.id))
	end
end

-- Valeurs par défaut ----------------------------------------------------------------

-- Ingrédients offerts en début de partie (spec V1.4 §7).
local START_INGREDIENTS: { [string]: number } = { kit_lasagnes = 1, kit_tiramisu = 1 }

local function newMonth(): MonthStats
	return {
		revenue = 0,
		supplierCosts = 0,
		tips = 0,
		customersServed = 0,
		customersLost = 0,
		waste = 0,
		inspectionFines = 0,
	}
end

local function newReviews(): Reviews
	return { recent = {}, total = 0, count = 0 }
end

local function newCatering(): Catering
	return { offers = {}, active = {}, nextId = 1 }
end

local function startCleanliness(): number
	local c = (GameConfig :: any).Cleanliness
	return if c and isFiniteNumber(c.Start) then math.clamp(c.Start, 0, 100) else 100
end

local function newTotals(): Totals
	return { revenue = 0, customersServed = 0, customersLost = 0, daysPlayed = 0, bankruptcies = 0 }
end

local function newEmployees(): { [string]: EmployeeData }
	local out: { [string]: EmployeeData } = {}
	for _, e in GameConfig.Employees.Roster do
		out[e.id] = { level = 1, xp = 0 }
	end
	return out
end

-- Tous les ids qui peuvent être en cartons à ranger / commandés : produits et ingrédients.
local function forEachSupplyId(fn: (string) -> ())
	for _, p in Products.List do
		fn(p.id)
	end
	for _, ing in Products.Ingredients do
		fn(ing.id)
	end
end

function DataService.NewDefault(): Data
	local stockLots: { [string]: { Lot } } = {}
	local displayLots: { [string]: { Lot } } = {}
	local toStoreLots: { [string]: { Lot } } = {}
	local ingredientLots: { [string]: { Lot } } = {}
	local prices: { [string]: number } = {}
	local pending: { [string]: number } = {}
	for _, p in Products.List do
		stockLots[p.id] = if p.startStock > 0 then { { qty = p.startStock, expiresDay = 1 + p.shelfLife - 1 } } else {}
		displayLots[p.id] = {}
		prices[p.id] = p.sellPrice
	end
	forEachSupplyId(function(id)
		toStoreLots[id] = {}
		pending[id] = 0
	end)
	for _, ing in Products.Ingredients do
		local startQty = START_INGREDIENTS[ing.id] or 0
		ingredientLots[ing.id] = if startQty > 0 then { { qty = startQty, expiresDay = 1 + ing.shelfLife - 1 } } else {}
	end
	local data: Data = {
		version = CURRENT_VERSION,
		money = GameConfig.Economy.StartMoney,
		reputation = GameConfig.Economy.StartReputation,
		day = 1,
		stockLots = stockLots,
		displayLots = displayLots,
		toStoreLots = toStoreLots,
		ingredientLots = ingredientLots,
		prices = prices,
		pendingDeliveries = pending,
		supplierBill = 0,
		month = newMonth(),
		totals = newTotals(),
		employees = newEmployees(),
		cleanliness = startCleanliness(),
		upgrades = {},
		reviews = newReviews(),
		catering = newCatering(),
		paperwork = { monthDone = 0 },
		inspection = { lastMonth = 0 },
	}
	fillAllDisplaysAtStart(data)
	return data
end

-- Validation / assainissement --------------------------------------------------------

local function sanitizeCounters(raw: any, template: { [string]: number }, integerKeys: { [string]: boolean })
	local src = if type(raw) == "table" then raw else {}
	local out = {}
	for k, _ in template do
		if integerKeys[k] then
			out[k] = int(src[k], 0, 0, COUNTER_LIMIT)
		else
			out[k] = num(src[k], 0, 0, COUNTER_LIMIT)
		end
	end
	return out
end

local MONTH_INT = { customersServed = true, customersLost = true }
local TOTALS_INT = { customersServed = true, customersLost = true, daysPlayed = true, bankruptcies = true }

-- Liste de lots valides (qty > 0 finie, échéance entière >= 1), fusionnés par échéance, triés FIFO.
local function sanitizeLotList(list: any): { Lot }
	local lots: { Lot } = {}
	if type(list) ~= "table" then
		return lots
	end
	local count = 0
	for _, lot in list do
		if count >= MAX_LOTS_PER_PRODUCT then
			break
		end
		count += 1
		if type(lot) == "table" and isFiniteNumber(lot.qty) and lot.qty > EPS and isFiniteNumber(lot.expiresDay) then
			DataService.AddLot(
				lots,
				math.min(lot.qty, QTY_LIMIT),
				math.clamp(math.floor(lot.expiresDay), 1, DAY_LIMIT + 1000)
			)
		end
	end
	return lots
end

-- Table { [id] = lots } limitée aux ids fournis (les ids inconnus sont ignorés, les manquants vides).
local function sanitizeLotMap(raw: any, ids: { string }): { [string]: { Lot } }
	local src = if type(raw) == "table" then raw else {}
	local out: { [string]: { Lot } } = {}
	for _, id in ids do
		out[id] = sanitizeLotList(src[id])
	end
	return out
end

local PRODUCT_IDS: { string } = {}
for _, p in Products.List do
	table.insert(PRODUCT_IDS, p.id)
end
local INGREDIENT_IDS: { string } = {}
for _, ing in Products.Ingredients do
	table.insert(INGREDIENT_IDS, ing.id)
end
local SUPPLY_IDS: { string } = {}
forEachSupplyId(function(id)
	table.insert(SUPPLY_IDS, id)
end)

-- v3 ----------------------------------------------------------------------------------

local MAX_NAME_LENGTH = 100
local MAX_CATERING_LIST = 20 -- anti-gonflement (bien au-dessus de MaxOffers / MaxActive)
local CATERING_STATUS = { todo = true, preparing = true, ready = true }

local UPGRADE_IDS: { [string]: boolean } = {}
for _, u in ((GameConfig :: any).Upgrades or {}) :: { any } do
	if type(u) == "table" and type(u.id) == "string" then
		UPGRADE_IDS[u.id] = true
	end
end

local function sanitizeUpgrades(raw: any): { [string]: boolean }
	local out: { [string]: boolean } = {}
	if type(raw) == "table" then
		for id in UPGRADE_IDS do
			if raw[id] == true then
				out[id] = true
			end
		end
	end
	return out
end

local function sanitizeReviews(raw: any): Reviews
	local src = if type(raw) == "table" then raw else {}
	local reviewsCfg = (GameConfig :: any).Reviews
	local maxRecent = if reviewsCfg and isFiniteNumber(reviewsCfg.RecentCount)
		then math.max(0, math.floor(reviewsCfg.RecentCount))
		else 20
	local valid: { number } = {}
	if type(src.recent) == "table" then
		for _, s in src.recent do
			if isFiniteNumber(s) then
				table.insert(valid, math.clamp(math.floor(s + 0.5), 1, 5))
			end
		end
	end
	-- On garde les plus récents (fin de liste).
	local recent: { number } = {}
	for i = math.max(1, #valid - maxRecent + 1), #valid do
		table.insert(recent, valid[i])
	end
	local count = int(src.count, 0, 0, COUNTER_LIMIT)
	count = math.max(count, #recent)
	local total = int(src.total, 0, 0, 5 * COUNTER_LIMIT)
	-- Cohérence : chaque avis vaut entre 1 et 5 étoiles.
	total = math.clamp(total, count, 5 * count)
	return { recent = recent, total = total, count = count }
end

-- Renvoie une commande propre, ou nil si inutilisable (aucun article connu, champs manquants).
local function sanitizeCateringOrder(raw: any, withStatus: boolean): CateringOrder?
	if type(raw) ~= "table" then
		return nil
	end
	if not isFiniteNumber(raw.id) or raw.id < 1 or raw.id ~= math.floor(raw.id) then
		return nil
	end
	if type(raw.name) ~= "string" or #raw.name == 0 then
		return nil
	end
	if type(raw.items) ~= "table" then
		return nil
	end
	local items: { [string]: number } = {}
	local any = false
	for _, p in Products.List do
		local q = raw.items[p.id]
		if isFiniteNumber(q) and q > EPS then
			items[p.id] = round6(math.min(q, QTY_LIMIT))
			any = true
		end
	end
	if not any then
		return nil
	end
	local order: CateringOrder = {
		id = math.min(raw.id, DAY_LIMIT * 100),
		name = string.sub(raw.name, 1, MAX_NAME_LENGTH),
		items = items,
		price = num(raw.price, 0, 0, MONEY_LIMIT),
		deadlineDay = int(raw.deadlineDay, 1, 1, DAY_LIMIT + 1000),
		deadlineMinute = int(raw.deadlineMinute, 0, 0, 24 * 60 - 1),
	}
	if withStatus then
		local status = if type(raw.status) == "string" and CATERING_STATUS[raw.status] then raw.status else "todo"
		-- Une préparation interrompue (serveur arrêté) repart de zéro.
		order.status = if status == "preparing" then "todo" else status
	end
	return order
end

local function sanitizeCatering(raw: any): Catering
	local src = if type(raw) == "table" then raw else {}
	local seen: { [number]: boolean } = {}
	local maxId = 0
	local function list(rawList: any, withStatus: boolean): { CateringOrder }
		local out: { CateringOrder } = {}
		if type(rawList) ~= "table" then
			return out
		end
		for _, r in rawList do
			if #out >= MAX_CATERING_LIST then
				break
			end
			local order = sanitizeCateringOrder(r, withStatus)
			if order and not seen[order.id] then
				seen[order.id] = true
				maxId = math.max(maxId, order.id)
				table.insert(out, order)
			end
		end
		return out
	end
	-- Les commandes acceptées passent d'abord : en cas d'id en double, elles l'emportent sur une offre.
	local active = list(src.active, true)
	local offers = list(src.offers, false)
	local nextId = int(src.nextId, 1, 1, DAY_LIMIT * 100 + 1)
	return { offers = offers, active = active, nextId = math.max(nextId, maxId + 1) }
end

-- Construit une table propre à partir de données brutes (v3) : types, bornes, ids connus.
-- Ne modifie pas `raw`. Les champs inconnus sont ignorés.
local function sanitize(raw: any): Data
	local src = if type(raw) == "table" then raw else {}
	local economy = GameConfig.Economy
	local upgrades = sanitizeUpgrades(src.upgrades)

	local rawPrices = if type(src.prices) == "table" then src.prices else {}
	local rawPending = if type(src.pendingDeliveries) == "table" then src.pendingDeliveries else {}
	local rawEmployees = if type(src.employees) == "table" then src.employees else {}

	local stockLots = sanitizeLotMap(src.stockLots, PRODUCT_IDS)
	local displayLots = sanitizeLotMap(src.displayLots, PRODUCT_IDS)
	local toStoreLots = sanitizeLotMap(src.toStoreLots, SUPPLY_IDS)
	local ingredientLots = sanitizeLotMap(src.ingredientLots, INGREDIENT_IDS)

	local prices: { [string]: number } = {}
	local pending: { [string]: number } = {}

	for _, p in Products.List do
		-- Vitrine au-delà de la capacité (capacité réduite dans la config...) : l'excédent,
		-- pris sur les lots les plus récents, retourne en réserve (aucune perte).
		local display = displayLots[p.id]
		local excess = round6(DataService.LotsTotal(display) - DataService.DisplayCapacity(p.id, upgrades))
		while excess > EPS and #display > 0 do
			local lot = display[#display]
			local part = math.min(lot.qty, excess)
			lot.qty = round6(lot.qty - part)
			excess = round6(excess - part)
			DataService.AddLot(stockLots[p.id], part, lot.expiresDay)
			if lot.qty <= EPS then
				table.remove(display, #display)
			end
		end

		prices[p.id] = num(rawPrices[p.id], p.sellPrice, economy.MinPrice, p.sellPrice * economy.MaxPriceFactor)
	end
	for _, id in SUPPLY_IDS do
		pending[id] = int(rawPending[id], 0, 0, QTY_LIMIT)
	end

	local employees: { [string]: EmployeeData } = {}
	for _, e in GameConfig.Employees.Roster do
		local r = rawEmployees[e.id]
		local srcE = if type(r) == "table" then r else {}
		employees[e.id] = {
			level = int(srcE.level, 1, 1, GameConfig.Employees.MaxLevel),
			xp = num(srcE.xp, 0, 0, COUNTER_LIMIT),
		}
	end

	return {
		version = CURRENT_VERSION,
		money = num(src.money, economy.StartMoney, -MONEY_LIMIT, MONEY_LIMIT),
		reputation = num(src.reputation, economy.StartReputation, 0, 100),
		day = int(src.day, 1, 1, DAY_LIMIT),
		stockLots = stockLots,
		displayLots = displayLots,
		toStoreLots = toStoreLots,
		ingredientLots = ingredientLots,
		prices = prices,
		pendingDeliveries = pending,
		supplierBill = num(src.supplierBill, 0, 0, MONEY_LIMIT),
		month = sanitizeCounters(src.month, newMonth() :: any, MONTH_INT) :: any,
		totals = sanitizeCounters(src.totals, newTotals() :: any, TOTALS_INT) :: any,
		employees = employees,
		cleanliness = num(src.cleanliness, startCleanliness(), 0, 100),
		upgrades = upgrades,
		reviews = sanitizeReviews(src.reviews),
		catering = sanitizeCatering(src.catering),
		paperwork = {
			monthDone = int(if type(src.paperwork) == "table" then src.paperwork.monthDone else nil, 0, 0, DAY_LIMIT),
		},
		inspection = {
			lastMonth = int(if type(src.inspection) == "table" then src.inspection.lastMonth else nil, 0, 0, DAY_LIMIT),
		},
	}
end

-- Migrations ---------------------------------------------------------------------
-- MIGRATIONS[n] transforme des données version n en version n + 1 sur une COPIE (jamais `raw`).
-- Pour une nouvelle version : ajouter MIGRATIONS[n], monter CURRENT_VERSION, adapter `sanitize`
-- et tester sur des données d'exemple de la version précédente. Ne jamais supprimer une migration.
local MIGRATIONS: { [number]: (any) -> any } = {}

-- v1 -> v2 (spec V1.4 §7) : vitrine remplie à StartFillFraction depuis la réserve (FIFO),
-- cartons à ranger et ingrédients vides, employés niveau 1.
MIGRATIONS[1] = function(raw: any): any
	local out = table.clone(raw)
	out.stockLots = sanitizeLotMap(raw.stockLots, PRODUCT_IDS)
	out.displayLots = sanitizeLotMap(nil, PRODUCT_IDS)
	out.toStoreLots = sanitizeLotMap(nil, SUPPLY_IDS)
	out.ingredientLots = sanitizeLotMap(nil, INGREDIENT_IDS)
	out.employees = newEmployees()
	fillAllDisplaysAtStart(out)
	return out
end

-- v2 -> v3 (spec V1.5 §9) : nouvelles tables aux valeurs par défaut. Les compteurs du mois pour les
-- papiers réutilisent month.revenue / month.customersServed / month.supplierCosts (déjà en v1) ;
-- month.inspectionFines (nouveau) vaut 0 s'il est absent (rempli par sanitize).
MIGRATIONS[2] = function(raw: any): any
	local out = table.clone(raw)
	out.cleanliness = startCleanliness()
	out.upgrades = {}
	out.reviews = newReviews()
	out.catering = newCatering()
	out.paperwork = { monthDone = 0 }
	out.inspection = { lastMonth = 0 }
	return out
end

-- Renvoie (données brutes migrées, ok). ok = false si la version est plus récente que ce code
-- (un serveur plus ancien ne doit pas réécrire des données d'une version future).
local function migrate(raw: any): (any, boolean)
	local version = if isFiniteNumber(raw.version) then math.floor(raw.version) else 1
	if version > CURRENT_VERSION then
		return raw, false
	end
	if version < 1 then
		version = 1
	end
	local current = raw
	while version < CURRENT_VERSION do
		local step = MIGRATIONS[version]
		if not step then
			break
		end
		current = step(current)
		version += 1
		current.version = version
	end
	return current, true
end

-- Sessions / verrou -----------------------------------------------------------------

local function lockHeldElsewhere(record: any, now: number): boolean
	if type(record) ~= "table" or type(record.session) ~= "table" then
		return false
	end
	local s = record.session
	if s.id == serverId then
		return false
	end
	return isFiniteNumber(s.time) and now - s.time < LOCK_EXPIRY
end

local function newSession(player: Player, canSave: boolean): Session
	return {
		player = player,
		userId = player.UserId,
		key = KEY_PREFIX .. tostring(player.UserId),
		canSave = canSave,
		saving = false,
		lastWrite = os.clock(),
		released = false,
	}
end

-- Écrit `data` (déjà assaini) en conservant/rafraîchissant (ou libérant) notre verrou.
local function writeSession(session: Session, data: Data, release: boolean): boolean
	while session.saving do
		task.wait(0.1)
	end
	if not session.canSave or unavailable then
		return false
	end
	session.saving = true

	local wait = MIN_WRITE_INTERVAL - (os.clock() - session.lastWrite)
	if wait > 0 then
		task.wait(if shuttingDown then math.min(wait, 1) else wait)
	end

	local stolen = false
	local ok, result = updateWithRetry(session.key, function(current: any)
		stolen = false
		if lockHeldElsewhere(current, os.time()) then
			stolen = true
			return nil -- annule l'écriture : un autre serveur a repris la sauvegarde
		end
		local record = {
			data = data,
			session = if release then nil else { id = serverId, time = os.time() },
		}
		return record, { session.userId }
	end)

	session.lastWrite = os.clock()
	session.saving = false

	if not ok then
		warnf("Échec de sauvegarde pour %d : %s", session.userId, tostring(result))
		return false
	end
	if stolen then
		session.canSave = false
		warnf("Sauvegarde de %d reprise par un autre serveur : écriture annulée sur ce serveur.", session.userId)
		return false
	end
	return true
end

-- API -------------------------------------------------------------------------------

-- Charge, migre et valide les données du joueur, et prend le verrou de session.
-- Renvoie (données, persistance disponible). Ne lève jamais d'erreur.
function DataService.LoadAsync(player: Player): (Data, boolean)
	local userId = player.UserId
	local existing = sessions[userId]
	if existing and not existing.released then
		-- Déjà chargé sur ce serveur : on ne reprend pas le verrou.
		warnf("LoadAsync appelé deux fois pour %d.", userId)
	end

	if unavailable or getStore() == nil then
		sessions[userId] = newSession(player, false)
		return DataService.NewDefault(), false
	end

	local key = KEY_PREFIX .. tostring(userId)
	local loadedRaw: any = nil
	local corrupt = false
	local forced = false

	for attempt = 1, LOCK_RETRIES + 1 do
		local force = attempt > LOCK_RETRIES
		local locked = false
		corrupt = false
		local ok, result = updateWithRetry(key, function(current: any)
			locked = false
			corrupt = false
			loadedRaw = nil
			if current ~= nil and type(current) ~= "table" then
				corrupt = true
				return nil -- ne pas écraser une valeur illisible
			end
			if not force and lockHeldElsewhere(current, os.time()) then
				locked = true
				return nil
			end
			local record = if current then table.clone(current) else {}
			-- Enveloppe absente (ancienne écriture directe des données) : la valeur entière = données.
			if record.data == nil and record.version ~= nil then
				record = { data = record }
			end
			loadedRaw = record.data
			record.session = { id = serverId, time = os.time() }
			return record, { userId }
		end)

		if not ok then
			if not unavailable then
				warnf("Chargement impossible pour %d (%s) : partie sans sauvegarde.", userId, tostring(result))
			end
			sessions[userId] = newSession(player, false)
			return DataService.NewDefault(), false
		end
		if corrupt then
			break
		end
		if not locked then
			forced = force
			break
		end
		if attempt <= LOCK_RETRIES then
			task.wait(LOCK_RETRY_DELAY)
		end
	end

	if corrupt then
		warnf("Sauvegarde illisible pour %d : valeur conservée telle quelle, partie sans sauvegarde.", userId)
		sessions[userId] = newSession(player, false)
		return DataService.NewDefault(), false
	end
	if forced then
		warnf("Sauvegarde de %d verrouillée par un autre serveur : chargement forcé.", userId)
	end

	local session = newSession(player, true)
	session.lastWrite = os.clock() -- l'UpdateAsync de chargement a écrit le verrou
	sessions[userId] = session

	local data: Data
	if type(loadedRaw) == "table" then
		local migrated, compatible = migrate(loadedRaw)
		if not compatible then
			warnf("Sauvegarde de %d en version plus récente que ce serveur : lecture seule.", userId)
			session.canSave = false
		end
		local okSan, clean = pcall(sanitize, migrated)
		if okSan then
			data = clean
		else
			warnf("Données invalides pour %d : valeurs par défaut (ancienne sauvegarde conservée).", userId)
			session.canSave = false
			data = DataService.NewDefault()
		end
	else
		if loadedRaw ~= nil then
			warnf("Champ data invalide pour %d : valeurs par défaut.", userId)
		end
		data = DataService.NewDefault()
	end

	-- Le joueur est parti pendant le chargement : on libère le verrou sans toucher aux données.
	if player.Parent ~= Players then
		session.canSave = false
		session.released = true
		sessions[userId] = nil
		task.spawn(updateWithRetry, key, function(current: any)
			if type(current) ~= "table" or type(current.session) ~= "table" or current.session.id ~= serverId then
				return nil
			end
			local record = table.clone(current)
			record.session = nil
			return record, { userId }
		end)
		return data, false
	end

	return data, session.canSave
end

-- Sauvegarde les données (copie assainie) et rafraîchit le verrou. Renvoie true si écrit.
function DataService.SaveAsync(player: Player, data: Data): boolean
	local session = sessions[player.UserId]
	if not session or session.released or not session.canSave or unavailable then
		return false
	end
	local ok, clean = pcall(sanitize, data)
	if not ok then
		warnf("Données non sauvegardables pour %d : %s", player.UserId, tostring(clean))
		return false
	end
	return writeSession(session, clean, false)
end

-- Sauvegarde finale puis libération du verrou. `data` nil : utilise la source d'autosave.
function DataService.Release(player: Player, data: Data?)
	local session = sessions[player.UserId]
	if not session or session.released then
		return
	end
	session.released = true
	activeReleases += 1

	local finalData = data
	if finalData == nil and autosaveSource then
		local okSrc, result = pcall(autosaveSource :: any, player)
		if okSrc then
			finalData = result
		end
	end
	if finalData ~= nil and session.canSave and not unavailable then
		local ok, clean = pcall(sanitize, finalData)
		if ok then
			writeSession(session, clean, true)
		end
	end

	if sessions[player.UserId] == session then
		sessions[player.UserId] = nil
	end
	activeReleases -= 1
end

function DataService.SetAutosaveSource(fn: (Player) -> Data?)
	autosaveSource = fn
end

local function autosaveAll()
	local source = autosaveSource
	if not source or unavailable then
		return
	end
	for _, session in sessions do
		if session.canSave and not session.released and session.player.Parent == Players then
			task.spawn(function()
				local ok, data = pcall(source, session.player)
				if ok and data ~= nil and not session.released then
					DataService.SaveAsync(session.player, data)
				end
			end)
		end
	end
end

local function onClose()
	shuttingDown = true
	local deadline = os.clock() + SHUTDOWN_TIMEOUT
	for _, session in sessions do
		if not session.released then
			task.spawn(DataService.Release, session.player, nil)
		end
	end
	-- Attend la fin de toutes les sauvegardes finales (y compris celles lancées par PlayerRemoving).
	while activeReleases > 0 and os.clock() < deadline do
		task.wait(0.1)
	end
end

function DataService.Init()
	if initialized then
		return
	end
	initialized = true
	getStore()
	game:BindToClose(onClose)
	task.spawn(function()
		while not shuttingDown do
			task.wait(AUTOSAVE_INTERVAL)
			if not shuttingDown then
				autosaveAll()
			end
		end
	end)
end

-- Exposé pour les tests (validation sur des données d'exemple).
DataService._sanitize = sanitize
DataService._migrate = migrate
DataService.CURRENT_VERSION = CURRENT_VERSION

-- Tests uniquement : remplace le DataStore par un faux objet ({ UpdateAsync = function(self, key, fn) }).
function DataService._setStoreForTests(fake: any)
	store = fake
	unavailable = false
	unavailableWarned = false
end

return DataService
