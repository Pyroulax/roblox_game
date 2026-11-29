--!strict
-- DataService : persistance des données du commerce (schéma v1, docs/specs/V1_GAMEPLAY.md §7).
-- Propriétaire : roblox-donnees-sauvegardes. Les autres agents demandent l'ajout de champs.
--
-- Stockage : DataStore "LEpiSeRit_Shop_v1", clé "shop_<UserId>".
-- Valeur stockée (enveloppe) :
--   { data = <Data v1>, session = { id = string, time = number } | nil }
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
}

export type Totals = {
	revenue: number,
	customersServed: number,
	customersLost: number,
	daysPlayed: number,
	bankruptcies: number,
}

export type Data = {
	version: number,
	money: number,
	reputation: number,
	day: number,
	stockLots: { [string]: { Lot } },
	prices: { [string]: number },
	pendingDeliveries: { [string]: number },
	supplierBill: number,
	month: MonthStats,
	totals: Totals,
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
local CURRENT_VERSION = 1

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

-- Valeurs par défaut ----------------------------------------------------------------

local function newMonth(): MonthStats
	return { revenue = 0, supplierCosts = 0, tips = 0, customersServed = 0, customersLost = 0, waste = 0 }
end

local function newTotals(): Totals
	return { revenue = 0, customersServed = 0, customersLost = 0, daysPlayed = 0, bankruptcies = 0 }
end

function DataService.NewDefault(): Data
	local stockLots: { [string]: { Lot } } = {}
	local prices: { [string]: number } = {}
	local pending: { [string]: number } = {}
	for _, p in Products.List do
		stockLots[p.id] = if p.startStock > 0 then { { qty = p.startStock, expiresDay = 1 + p.shelfLife - 1 } } else {}
		prices[p.id] = p.sellPrice
		pending[p.id] = 0
	end
	return {
		version = CURRENT_VERSION,
		money = GameConfig.Economy.StartMoney,
		reputation = GameConfig.Economy.StartReputation,
		day = 1,
		stockLots = stockLots,
		prices = prices,
		pendingDeliveries = pending,
		supplierBill = 0,
		month = newMonth(),
		totals = newTotals(),
	}
end

-- Validation / assainissement --------------------------------------------------------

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

-- Construit une table propre à partir de données brutes (v1) : types, bornes, produits connus.
-- Ne modifie pas `raw`. Les champs inconnus sont ignorés.
local function sanitize(raw: any): Data
	local src = if type(raw) == "table" then raw else {}
	local economy = GameConfig.Economy

	local rawLots = if type(src.stockLots) == "table" then src.stockLots else {}
	local rawPrices = if type(src.prices) == "table" then src.prices else {}
	local rawPending = if type(src.pendingDeliveries) == "table" then src.pendingDeliveries else {}

	local stockLots: { [string]: { Lot } } = {}
	local prices: { [string]: number } = {}
	local pending: { [string]: number } = {}

	-- Seuls les produits du catalogue sont conservés ; les manquants reçoivent leurs valeurs par défaut
	-- (stock vide, prix par défaut, aucune livraison en attente).
	for _, p in Products.List do
		local lots: { Lot } = {}
		local list = rawLots[p.id]
		if type(list) == "table" then
			for _, lot in list do
				if #lots >= MAX_LOTS_PER_PRODUCT then
					break
				end
				if type(lot) == "table" and isFiniteNumber(lot.qty) and lot.qty > 0 and isFiniteNumber(lot.expiresDay) then
					table.insert(lots, {
						qty = math.min(lot.qty, QTY_LIMIT),
						expiresDay = math.clamp(math.floor(lot.expiresDay), 1, DAY_LIMIT + 1000),
					})
				end
			end
		end
		-- FIFO : les lots qui périment le plus tôt d'abord.
		table.sort(lots, function(a, b)
			return a.expiresDay < b.expiresDay
		end)
		stockLots[p.id] = lots

		prices[p.id] = num(rawPrices[p.id], p.sellPrice, economy.MinPrice, p.sellPrice * economy.MaxPriceFactor)
		pending[p.id] = int(rawPending[p.id], 0, 0, QTY_LIMIT)
	end

	return {
		version = CURRENT_VERSION,
		money = num(src.money, economy.StartMoney, -MONEY_LIMIT, MONEY_LIMIT),
		reputation = num(src.reputation, economy.StartReputation, 0, 100),
		day = int(src.day, 1, 1, DAY_LIMIT),
		stockLots = stockLots,
		prices = prices,
		pendingDeliveries = pending,
		supplierBill = num(src.supplierBill, 0, 0, MONEY_LIMIT),
		month = sanitizeCounters(src.month, newMonth() :: any, MONTH_INT) :: any,
		totals = sanitizeCounters(src.totals, newTotals() :: any, TOTALS_INT) :: any,
	}
end

-- Migrations ---------------------------------------------------------------------
-- MIGRATIONS[n] transforme des données version n en version n + 1 (sur une copie).
-- Pour passer en v2 : ajouter MIGRATIONS[1], monter CURRENT_VERSION, adapter `sanitize`
-- et tester sur des données v1 d'exemple. Ne jamais supprimer une migration existante.
local MIGRATIONS: { [number]: (any) -> any } = {}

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
