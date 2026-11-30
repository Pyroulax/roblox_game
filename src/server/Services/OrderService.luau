--!strict
-- Service d'une commande (spec V1 §4, V1.1 §3, V1.3 §2) : postes et prompts, jetons de mini-jeu,
-- préparation « une seule chose en main » (choisir -> trancher/peser -> poser -> sac -> TPE),
-- validation serveur, paiement, satisfaction, réputation.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Products = require(Shared.Config.Products)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local StockService = require(script.Parent.StockService)
local EconomyService = require(script.Parent.EconomyService)
local CustomerService = require(script.Parent.CustomerService)
local RateLimit = require(script.Parent.RateLimit)
local CleanlinessService = require(script.Parent.CleanlinessService)

type Customer = CustomerService.Customer

local MG = GameConfig.MiniGames
local REP = GameConfig.Reputation
local SERVICE = GameConfig.Service

local STATION_PROMPT_DISTANCE = 10 -- première personne : on vise l'objet (V1 : 8)
local TRIGGER_DISTANCE_MARGIN = 4 -- tolérance serveur au déclenchement d'un prompt (latence)
local MIN_MINIGAME_SECONDS = 0.25 -- un résultat plus rapide est refusé (anti-triche simple)
local PENDING_STALE_SECONDS = 90 -- au-delà, un mini-jeu sans réponse est considéré comme perdu
local ORDER_REFRESH_INTERVAL = 1 -- s : envoi périodique de OrderUpdated (patience)
local MAX_ID_LENGTH = 64

type Line = {
	productId: string,
	name: string,
	unit: string,
	display: string,
	qty: number,
	steps: { string },
	stepIndex: number,
	picked: boolean, -- choisi en vitrine
	done: boolean, -- étapes terminées et stock consommé
	failed: boolean, -- rupture de stock
	deposited: boolean, -- posé sur la planche de préparation
	inBag: boolean,
	actualQty: number?,
	linePrice: number?,
	sliceScore: number?,
	weighScore: number?,
	penalty: number, -- satisfaction retirée par les mauvais choix en vitrine
}

export type Stage = "Lines" | "Bag" | "Fill" | "PlaceBag" | "WaitCustomer" | "ReadyToPay"

type Order = {
	player: Player,
	customer: Customer,
	lines: { Line },
	holdingLine: number?, -- index de la ligne tenue en main
	holdingBag: boolean,
	bagPlaced: boolean,
	customerAtTpe: boolean,
}

type Pending = {
	token: string,
	player: Player,
	kind: string,
	station: string,
	lineIndex: number?,
	targetQty: number?,
	options: { [string]: boolean }?,
	startedAt: number,
}

type Station = {
	name: string,
	objectText: string,
	getPosition: () -> Vector3?,
	anchor: Part?,
	prompt: ProximityPrompt?,
}

local OrderService = {}

local currentOrder: Order? = nil
local pending: Pending? = nil
local stations: { [string]: Station } = {}
local stationOrder = {
	"Etalage_Gauche", "Etalage_Droit", "Etageres_Murales", "Trancheuse", "Balance", "Preparation", "PileSacs", "TPE",
}

local STEP_STATION: { [string]: string } = { slice = "Trancheuse", weigh = "Balance" }
local STEP_VERB: { [string]: string } = { slice = "tranche", weigh = "pèse" }
local DISPLAY_STATIONS: { [string]: boolean } = { Etalage_Gauche = true, Etalage_Droit = true, Etageres_Murales = true }
local STATION_LABEL: { [string]: string } = {
	Etalage_Gauche = "Vitrine droite",
	Etalage_Droit = "Vitrine gauche",
	Etageres_Murales = "Étagère",
	Trancheuse = "Trancheuse",
	Balance = "Balance",
	Preparation = "Planche",
	PileSacs = "Pile de sacs",
	TPE = "TPE",
}

-- Positions des postes ---------------------------------------------------------------

local function boutique(): Instance?
	local map = workspace:FindFirstChild("Map")
	local shop = map and map:FindFirstChild("LEpiSeRit")
	return shop and shop:FindFirstChild("Boutique")
end

local function boundsOf(inst: Instance?): (CFrame?, Vector3?)
	if not inst then
		return nil, nil
	end
	if inst:IsA("Model") then
		return inst:GetBoundingBox()
	elseif inst:IsA("BasePart") then
		return inst.CFrame, inst.Size
	end
	return nil, nil
end

local function findPath(path: { string }): Instance?
	local inst: Instance? = boutique()
	for _, name in path do
		inst = inst and inst:FindFirstChild(name)
	end
	return inst
end

-- Repère optionnel fourni par le modèle (Attachment `Pose` de la Balance, `Fente` du TPE).
local function attachmentPosition(inst: Instance?, attachmentName: string?): Vector3?
	if not inst or not attachmentName then
		return nil
	end
	local a = inst:FindFirstChild(attachmentName, true)
	if a and a:IsA("Attachment") then
		return a.WorldPosition
	end
	return nil
end

-- Position du poste : l'Attachment nommé s'il existe (+ attachOffset), sinon le centre de la
-- boîte englobante du modèle (+ bboxOffset), sinon le point `look` de GameConfig.Stations.
-- Aucune dépendance aux noms des pièces internes.
local function relativeTo(name: string, path: { string }, bboxOffset: Vector3, attachmentName: string?, attachOffset: Vector3?): () -> Vector3?
	return function()
		local inst = findPath(path)
		local attachPos = attachmentPosition(inst, attachmentName)
		if attachPos then
			return attachPos + (attachOffset or Vector3.zero)
		end
		local ok, cf = pcall(boundsOf, inst) -- GetBoundingBox échoue sur un modèle sans pièce
		if ok and cf then
			return cf.Position + bboxOffset
		end
		local cfg = (GameConfig.Stations :: any)[name]
		return if cfg then cfg.look else nil
	end
end

local function defineStations()
	local function def(name: string, objectText: string, getPosition: () -> Vector3?)
		stations[name] = { name = name, objectText = objectText, getPosition = getPosition }
	end
	def("Trancheuse", "Trancheuse", relativeTo("Trancheuse", { "Trancheuse" }, Vector3.zero))
	-- bbox V1 ≈ (28.1, 2.3, -20) -> ancre côté personnel ≈ (28.2, 3.6, -22.8)
	def("Balance", "Balance", relativeTo("Balance", { "Balance" }, Vector3.new(0.1, 1.3, -2.8), "Pose", Vector3.new(0, 0.3, 0)))
	-- vitrines : ancre côté personnel (≈ 2 studs derrière le centre, au-dessus du plan de travail)
	def("Etalage_Gauche", "Vitrine droite", relativeTo("Etalage_Gauche", { "Etalage_Gauche" }, Vector3.new(0.2, 1.0, -2.0)))
	def("Etalage_Droit", "Vitrine gauche", relativeTo("Etalage_Droit", { "Etalage_Droit" }, Vector3.new(0.2, 1.0, -2.0)))
	-- bbox ≈ (30.1, 7, -30.2) -> ancre ≈ (30, 5, -29.5)
	def("Etageres_Murales", "Étagère", relativeTo("Etageres_Murales", { "Etageres_Murales" }, Vector3.new(-0.1, -2.0, 0.7)))
	def("Preparation", "Planche", relativeTo("Preparation", { "Planche_Preparation" }, Vector3.new(0, 0.3, 0)))
	def("PileSacs", "Sacs", relativeTo("PileSacs", { "PileSacs" }, Vector3.new(0, 0.3, 0)))
	def("TPE", "TPE", relativeTo("TPE", { "Tonneau_Entree", "TPE" }, Vector3.zero, "Fente", Vector3.zero))
end

-- Replace les ancres (appelé aussi quand le tonneau, qui porte le TPE, est déplacé).
function OrderService.RefreshStationAnchors()
	for _, st in stations do
		local anchor = st.anchor
		local pos = st.getPosition()
		if anchor and pos then
			anchor.CFrame = CFrame.new(pos)
		end
	end
end

function OrderService.StationPosition(name: string): Vector3?
	local st = stations[name]
	if st and st.anchor then
		return st.anchor.Position
	end
	return nil
end

local function characterRoot(player: Player): BasePart?
	local char = player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root
	end
	return nil
end

local function playerNear(player: Player, pos: Vector3?, maxDistance: number): boolean
	local root = characterRoot(player)
	if not root or not pos then
		return false
	end
	return (root.Position - pos).Magnitude <= maxDistance
end

-- Proche du poste : de son ancre OU de son point `stand` (le client y place le joueur, spec V1.3 §3).
local function playerNearStation(player: Player, name: string, maxDistance: number): boolean
	if playerNear(player, OrderService.StationPosition(name), maxDistance) then
		return true
	end
	local cfg = (GameConfig.Stations :: any)[name]
	return cfg ~= nil and playerNear(player, cfg.stand, maxDistance)
end

-- État de la commande -------------------------------------------------------------------

local function linesResolved(order: Order): boolean
	for _, line in order.lines do
		if not line.deposited and not line.failed then
			return false
		end
	end
	return true
end

local function bagCounts(order: Order): (number, number)
	local inBag, total = 0, 0
	for _, line in order.lines do
		if line.deposited and not line.failed then
			total += 1
			if line.inBag then
				inBag += 1
			end
		end
	end
	return inBag, total
end

local function stageOf(order: Order): Stage
	if order.customerAtTpe then
		return "ReadyToPay"
	elseif order.bagPlaced then
		return "WaitCustomer"
	elseif not linesResolved(order) then
		return "Lines"
	elseif not order.holdingBag then
		return "Bag"
	end
	local inBag, total = bagCounts(order)
	return if inBag < total then "Fill" else "PlaceBag"
end

local function lineTotal(order: Order): number
	local total = 0
	for _, line in order.lines do
		if line.done and not line.failed and line.linePrice then
			total += line.linePrice
		end
	end
	return ShopState.Round(total, 2)
end

local function heldLine(order: Order): Line?
	local index = order.holdingLine
	return if index then order.lines[index] else nil
end

-- Prochaine ligne à choisir en vitrine (mains vides).
local function nextLineToPick(order: Order, display: string?): (number?, Line?)
	for index, line in order.lines do
		if not line.picked and not line.failed and (display == nil or line.display == display) then
			return index, line
		end
	end
	return nil, nil
end

-- Les produits pesés (charcuterie, fromage, pâtes, olives) doivent être emballés par le joueur
-- (mini-jeu « wrap » à la planche) avant d'être posés. Les articles à l'unité sont posés tels quels.
local function needsWrap(line: any): boolean
	if line.wrapped then
		return false
	end
	local p = Products.Get(line.productId)
	return p ~= nil and table.find(p.steps, "weigh") ~= nil
end

local function hintFor(order: Order): string
	local stage = stageOf(order)
	if stage == "Lines" then
		local held = heldLine(order)
		if held then
			local step = held.steps[held.stepIndex]
			if step and not held.done then
				local st = STEP_STATION[step]
				return (STATION_LABEL[st] or "?") .. " : " .. (STEP_VERB[step] or step) .. " " .. held.name
			end
			return if needsWrap(held) then "Planche : emballe " .. held.name else "Planche : pose " .. held.name
		end
		local _, line = nextLineToPick(order, nil)
		if line then
			return (STATION_LABEL[line.display] or "?") .. " : choisis " .. line.name
		end
		return ""
	elseif stage == "Bag" then
		return "Pile de sacs : prends un sac"
	elseif stage == "Fill" then
		local inBag, total = bagCounts(order)
		return "Planche : mets les articles dans le sac (" .. inBag .. "/" .. total .. ")"
	elseif stage == "PlaceBag" then
		return "TPE : pose le sac"
	elseif stage == "WaitCustomer" then
		return order.customer.name .. " vient payer au TPE"
	end
	return "TPE : encaisser " .. Format.Money(lineTotal(order))
end

-- Charge utile OrderUpdated ----------------------------------------------------------

local function buildPayload(order: Order): { [string]: any }
	local items = {}
	for _, line in order.lines do
		table.insert(items, {
			productId = line.productId,
			name = line.name,
			unit = line.unit,
			qty = line.qty,
			steps = table.clone(line.steps),
			stepIndex = line.stepIndex,
			picked = line.picked,
			deposited = line.deposited,
			inBag = line.inBag,
			done = line.done,
			failed = line.failed,
			actualQty = line.actualQty,
			linePrice = line.linePrice,
		})
	end
	local stage = stageOf(order)
	local held = heldLine(order)
	return {
		customerName = order.customer.name,
		customerType = order.customer.customerType, -- V1.5 : "normal" | "presse" | "bavard" | "regular"
		customerLabel = order.customer.typeLabel, -- « Pressé », « Bavard », « Habitué » ou ""
		customer = order.customer.model.Name,
		status = if stage == "ReadyToPay" then "ReadyToPay" else "Preparation",
		stage = stage,
		holding = if order.holdingBag then "bag" elseif held then held.productId else nil,
		patience = CustomerService.PatienceFraction(order.customer),
		total = lineTotal(order),
		hint = hintFor(order),
		items = items,
	}
end

local function sendOrder()
	local order = currentOrder
	if order then
		if order.player.Parent == Players then
			ShopState.Event("OrderUpdated"):FireClient(order.player, buildPayload(order))
		end
	else
		local owner = ShopState.owner
		if owner then
			ShopState.Event("OrderUpdated"):FireClient(owner, nil)
		end
	end
end

-- Charge utile ActionPlayed (V1.1 §3, V1.3 §2), au seul propriétaire.
local function firePlayed(player: Player, payload: { [string]: any })
	if payload.success == nil then
		payload.success = true
	end
	if player.Parent == Players and ShopState.IsOwner(player) then
		ShopState.Event("ActionPlayed"):FireClient(player, payload)
	end
end

-- Prompts des postes -----------------------------------------------------------------
-- Seuls les postes utiles à l'étape courante sont actifs (une seule touche E claire).

local function neededStations(order: Order): { [string]: string }
	local needed: { [string]: string } = {}
	local stage = stageOf(order)
	if stage == "Lines" then
		local held = heldLine(order)
		if held then
			local step = held.steps[held.stepIndex]
			if step and not held.done then
				local st = STEP_STATION[step]
				needed[st] = if step == "slice" then "Trancher" else "Peser"
			else
				needed.Preparation = if needsWrap(held) then "Emballer" else "Poser"
			end
		else
			for _, line in order.lines do
				if not line.picked and not line.failed then
					needed[line.display] = "Choisir"
				end
			end
		end
	elseif stage == "Bag" then
		needed.PileSacs = "Prendre un sac"
	elseif stage == "Fill" then
		needed.Preparation = "Mettre dans le sac"
	elseif stage == "PlaceBag" then
		needed.TPE = "Poser le sac"
	elseif stage == "ReadyToPay" then
		needed.TPE = "Encaisser"
	end
	return needed
end

local function refreshPrompts()
	local order = currentOrder
	local needed: { [string]: string } = {}
	if order and ShopState.IsServicePhase() then
		needed = neededStations(order)
	end
	for name, st in stations do
		local prompt = st.prompt
		if prompt then
			local action = needed[name]
			if action then
				prompt.ActionText = action
			end
			prompt.Enabled = action ~= nil
		end
	end
	CustomerService.SetTakeOrderAllowed(order == nil)
end

local function endOrder()
	local order = currentOrder
	currentOrder = nil
	pending = nil
	if order then
		local owner = order.player
		if owner.Parent == Players then
			ShopState.Event("OrderUpdated"):FireClient(owner, nil)
		end
	end
	refreshPrompts()
end

function OrderService.HasActiveOrder(): boolean
	return currentOrder ~= nil
end

-- Annule tout (départ du propriétaire, Restart, fin de service).
function OrderService.Reset()
	local order = currentOrder
	if order and CustomerService.IsPresent(order.customer) then
		CustomerService.SetServed(order.customer, false) -- reprend sa place, carte rangée
	end
	endOrder()
end

-- Satisfaction -------------------------------------------------------------------------

-- V1.5 §7 : paramètres effectifs des mini-jeux (améliorations), envoyés dans MiniGameStart.
local function scaleTolerance(): number
	return math.min(0.45, MG.ScaleTolerance * ShopState.UpgradeFactor("scaleTolerance"))
end

local function weighScore(actual: number, target: number): number
	if target <= 0 then
		return 1
	end
	local tol = scaleTolerance()
	local dev = math.abs(actual - target) / target
	if dev <= tol then
		return 1
	end
	local span = 0.5 - tol
	if span <= 0 then
		return 0
	end
	return math.clamp(1 - (dev - tol) / span, 0, 1)
end

local function lineSatisfaction(line: Line): number
	if line.failed then
		return 0
	end
	local sum, n = 0, 0
	if line.sliceScore then
		sum += line.sliceScore
		n += 1
	end
	if line.weighScore then
		sum += line.weighScore
		n += 1
	end
	local base = if n == 0 then 1 else sum / n -- article à l'unité : 1
	return math.max(0, base - line.penalty)
end

local function orderSatisfaction(order: Order): number
	if #order.lines == 0 then
		return 0
	end
	local sum = 0
	for _, line in order.lines do
		sum += lineSatisfaction(line)
	end
	local avg = sum / #order.lines
	return math.clamp(avg * (0.5 + 0.5 * CustomerService.PatienceFraction(order.customer)), 0, 1)
end

-- Étapes -------------------------------------------------------------------------------

-- Après chaque changement : si toutes les lignes sont en rupture, le client repart sans payer ;
-- sinon prompts et OrderUpdated. Retourne false si la commande s'est terminée.
local function afterChange(order: Order): boolean
	if currentOrder ~= order then
		return false
	end
	if linesResolved(order) and select(2, bagCounts(order)) == 0 then
		local customer = order.customer
		EconomyService.RecordLost()
		EconomyService.AddReputation(-REP.BadServiceLoss)
		ShopState.Notify(order.player, customer.name .. " repart les mains vides.", "error")
		endOrder()
		CustomerService.Leave(customer, "disappointed")
		return false
	end
	refreshPrompts()
	sendOrder()
	return true
end

local function markFailed(order: Order, index: number)
	local line = order.lines[index]
	line.failed = true
	if order.holdingLine == index then
		order.holdingLine = nil -- mains vides
	end
	CustomerService.SetLineState(order.customer, index, "failed")
	ShopState.Notify(order.player, "Rupture de stock : " .. line.name, "error")
end

-- Consomme la ligne dans la VITRINE (FIFO, V1.4 §2). Retourne true si la ligne est terminée.
local function consumeLine(order: Order, index: number): boolean
	local line = order.lines[index]
	local p = Products.Get(line.productId) :: Products.Product
	local qty = line.actualQty or line.qty
	if StockService.ConsumeDisplay(p.id, Products.ToStockUnits(p, qty)) then
		line.done = true
		line.actualQty = qty
		line.linePrice = ShopState.Round(Products.LinePrice(p, qty, StockService.Price(p.id)), 2)
		CustomerService.SetLineState(order.customer, index, "done")
		return true
	end
	markFailed(order, index)
	return false
end

local function newToken(): string
	return HttpService:GenerateGUID(false)
end

local function startMiniGame(player: Player, station: string, kind: string, lineIndex: number?, payload: { [string]: any }, options: { [string]: boolean }?)
	local token = newToken()
	-- Un nouveau mini-jeu remplace l'éventuel jeton précédent (fenêtre perdue côté client).
	pending = {
		token = token,
		player = player,
		kind = kind,
		station = station,
		lineIndex = lineIndex,
		targetQty = payload.targetQty,
		options = options,
		startedAt = os.clock(),
	}
	payload.token = token
	payload.kind = kind
	payload.station = station
	ShopState.Event("MiniGameStart"):FireClient(player, payload)
end

-- Actions immédiates (sans mini-jeu) -----------------------------------------------------

local function startPick(player: Player, order: Order, stationName: string)
	local index, line = nextLineToPick(order, stationName)
	if not index or not line then
		ShopState.Notify(player, "Rien à choisir ici. " .. hintFor(order), "info")
		return
	end
	if ShopState.DisplayTotal(line.productId) <= 0 then
		markFailed(order, index)
		afterChange(order)
		return
	end
	local options: { string } = {}
	local optionSet: { [string]: boolean } = {}
	for _, p in Products.List do
		if p.display == stationName and ShopState.DisplayTotal(p.id) > 0 then
			table.insert(options, p.id)
			optionSet[p.id] = true
		end
	end
	startMiniGame(player, stationName, "pick", index, {
		productId = line.productId,
		productName = line.name,
		options = options,
	}, optionSet)
end

local function deposit(player: Player, order: Order)
	local index = order.holdingLine
	local line = index and order.lines[index]
	if not index or not line or not line.done or line.failed then
		return
	end
	line.deposited = true
	order.holdingLine = nil
	firePlayed(player, { action = "deposit", productId = line.productId })
	afterChange(order)
end

local function takeBag(player: Player, order: Order)
	order.holdingBag = true
	firePlayed(player, { action = "takeBag" })
	afterChange(order)
end

local function fillBag(player: Player, order: Order)
	for _, line in order.lines do
		if line.deposited and not line.failed and not line.inBag then
			line.inBag = true
			firePlayed(player, { action = "fillBag", productId = line.productId })
			local inBag, total = bagCounts(order)
			if inBag >= total then
				firePlayed(player, { action = "bagFull" })
			end
			afterChange(order)
			return
		end
	end
end

local function placeBag(player: Player, order: Order)
	order.holdingBag = false
	order.bagPlaced = true
	local customer = order.customer
	firePlayed(player, { action = "placeBag", customer = customer.model.Name })
	afterChange(order)
	CustomerService.GoToTpe(customer, function()
		if currentOrder ~= order or not order.bagPlaced or order.customerAtTpe then
			return
		end
		order.customerAtTpe = true
		firePlayed(order.player, { action = "customerAtTpe", customer = customer.model.Name })
		afterChange(order)
	end)
end

local function onStationTriggered(player: Player, stationName: string)
	if not RateLimit.Allow(player, "station", 4, 6) then
		return
	end
	if not ShopState.IsOwner(player) then
		ShopState.Notify(player, "Seul le patron peut utiliser les postes.", "warning")
		return
	end
	if not ShopState.IsServicePhase() then
		ShopState.Notify(player, "La boutique n'est pas ouverte.", "info")
		return
	end
	local order = currentOrder
	if not order or order.player ~= player then
		ShopState.Notify(player, "Prends d'abord la commande d'un client.", "info")
		return
	end
	if not playerNearStation(player, stationName, STATION_PROMPT_DISTANCE + TRIGGER_DISTANCE_MARGIN) then
		ShopState.Notify(player, "Rapproche-toi du poste.", "warning")
		return
	end
	-- Une action (mini-jeu) est déjà en cours : on ne démarre rien d'autre tant qu'elle n'est pas finie ou annulée.
	-- Garde-fou : un jeton très ancien (fenêtre perdue côté client) est abandonné.
	if pending and pending.player == player then
		if os.clock() - pending.startedAt < PENDING_STALE_SECONDS then
			ShopState.Notify(player, "Termine d'abord l'action en cours.", "info")
			return
		end
		pending = nil
	end

	local stage = stageOf(order)
	local held = heldLine(order)

	if DISPLAY_STATIONS[stationName] then
		if stage == "Lines" and not held then
			startPick(player, order, stationName)
		elseif held then
			ShopState.Notify(player, "Tu as déjà un article en main. " .. hintFor(order), "info")
		else
			ShopState.Notify(player, "Rien à choisir ici. " .. hintFor(order), "info")
		end
		return
	end

	if stationName == "Trancheuse" or stationName == "Balance" then
		local index = order.holdingLine
		local step = held and held.steps[held.stepIndex]
		if held and index and not held.done and step and STEP_STATION[step] == stationName then
			local p = Products.Get(held.productId) :: Products.Product
			if step == "slice" then
				startMiniGame(player, stationName, "slice", index, {
					productId = p.id, productName = p.name, unit = p.unit,
					targetWidth = math.min(0.9, MG.SliceTargetWidth * ShopState.UpgradeFactor("sliceTargetWidth")),
					speed = MG.SliceCursorSpeed,
				})
			else
				startMiniGame(player, stationName, "weigh", index, {
					productId = p.id, productName = p.name, unit = p.unit, targetQty = held.qty,
					tolerance = scaleTolerance(),
					speed = MG.ScaleSpeed * ShopState.UpgradeFactor("scaleSpeed"),
				})
			end
		else
			ShopState.Notify(player, "Rien à faire ici. " .. hintFor(order), "info")
		end
		return
	end

	if stationName == "Preparation" then
		if stage == "Lines" and held and held.done then
			if needsWrap(held) then
				local p = Products.Get(held.productId) :: Products.Product
				startMiniGame(player, "Preparation", "wrap", order.holdingLine, {
					productId = p.id, productName = p.name, unit = p.unit,
				})
			else
				deposit(player, order)
			end
		elseif stage == "Fill" then
			fillBag(player, order)
		else
			ShopState.Notify(player, "Rien à faire ici. " .. hintFor(order), "info")
		end
		return
	end

	if stationName == "PileSacs" then
		if stage == "Bag" then
			takeBag(player, order)
		else
			ShopState.Notify(player, "Pas besoin de sac maintenant. " .. hintFor(order), "info")
		end
		return
	end

	if stationName == "TPE" then
		if stage == "PlaceBag" then
			placeBag(player, order)
		elseif stage == "ReadyToPay" then
			startMiniGame(player, "TPE", "pay", nil, { total = lineTotal(order) })
		else
			ShopState.Notify(player, "La commande n'est pas prête. " .. hintFor(order), "info")
		end
		return
	end
end

-- Avis client (V1.5 §2) ------------------------------------------------------------------

local REVIEW_COMMENTS: { [number]: { string } } = {
	[1] = { "Très déçu.", "Plus jamais !", "Service catastrophique." },
	[2] = { "Pas terrible.", "Peut mieux faire.", "Bof, bof..." },
	[3] = { "Correct.", "Pas mal.", "Service honnête." },
	[4] = { "Très bien !", "Bons produits.", "Je reviendrai." },
	[5] = { "Parfait, merci !", "Excellent, comme en Italie !", "Un régal, bravo !" },
}
local reviewRng = Random.new()

local function starsFor(satisfaction: number): number
	local RV = (GameConfig :: any).Reviews
	local stars = 1
	for _, threshold in RV.StarThresholds do
		if satisfaction >= threshold then
			stars += 1
		end
	end
	if CleanlinessService.Get() < (GameConfig :: any).Cleanliness.VeryDirtyThreshold then
		stars -= 1
	end
	return math.clamp(stars, 1, 5)
end

local function postReview(order: Order, satisfaction: number)
	local RV = (GameConfig :: any).Reviews
	local stars = starsFor(satisfaction)
	local data = ShopState.data
	if data then
		local d = data :: any
		d.reviews = d.reviews or { recent = {}, total = 0, count = 0 }
		table.insert(d.reviews.recent, stars)
		while #d.reviews.recent > RV.RecentCount do
			table.remove(d.reviews.recent, 1)
		end
		d.reviews.total = (d.reviews.total or 0) + stars
		d.reviews.count = (d.reviews.count or 0) + 1
	end
	local delta = RV.ReputationPerStar[stars] or 0
	if delta ~= 0 then
		EconomyService.AddReputation(delta) -- gains × décoration, ÷ 2 si sale (EconomyService)
	end
	local list = REVIEW_COMMENTS[stars]
	local customer = order.customer
	ShopState.FireOwner("CustomerReview", {
		stars = stars,
		name = customer.name,
		comment = list[reviewRng:NextInteger(1, #list)],
		customer = customer.model.Name,
		customerType = customer.customerType,
	})
	ShopState.MarkDirty()
end

local function finishPayment(order: Order)
	local total = lineTotal(order)
	local satisfaction = orderSatisfaction(order)
	local customer0 = order.customer
	-- V1.5 : pourboire × type de client (habitué compris) × machine à café
	local tipFactor = (customer0.tipFactor or 1) * ShopState.UpgradeFactor("tip")
	local tip = ShopState.Round(total * GameConfig.Economy.MaxTipFraction * math.max(0, (satisfaction - 0.6) / 0.4) * tipFactor, 2)
	EconomyService.RecordSale(total, tip)
	postReview(order, satisfaction) -- V1.5 §2 : étoiles, réputation par étoile, CustomerReview
	CleanlinessService.OnCustomerServed() -- V1.5 §3
	local text = "Encaissé : " .. Format.Money(total)
	if tip > 0 then
		text ..= " (+ " .. Format.Money(tip) .. " de pourboire)"
	end
	ShopState.Notify(order.player, text, "success")
	local customer = order.customer
	local happy = satisfaction >= 0.4
	firePlayed(order.player, {
		action = "pay",
		success = true,
		station = "TPE",
		customer = customer.model.Name,
		total = total,
		happy = happy,
	})
	endOrder()
	-- Le client récupère sa carte, prend le sac et repart.
	CustomerService.CompletePayment(customer, if happy then "happy" else "disappointed")
end

local function isFiniteNumber(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- Résultat du choix en vitrine (V1.3 §2.1).
local function onPickResult(player: Player, order: Order, p: Pending, value: any)
	local options = p.options
	if type(value) ~= "string" or #value > MAX_ID_LENGTH or not options or not options[value] then
		return -- valeur absente des options proposées : ignorée
	end
	if order.holdingLine or order.holdingBag or stageOf(order) ~= "Lines" then
		return
	end
	local index = p.lineIndex
	local line = index and order.lines[index]
	if not index or not line or line.picked or line.failed then
		return
	end
	-- Un autre article commandé de la même vitrine est aussi un bon choix.
	if value ~= line.productId then
		for i, other in order.lines do
			if other.productId == value and other.display == p.station and not other.picked and not other.failed then
				index, line = i, other
				break
			end
		end
	end

	if value ~= line.productId then
		line.penalty += SERVICE.WrongPickPenalty
		EconomyService.AddReputation(-REP.WrongPickLoss)
		ShopState.Notify(player, "Ce n'est pas le bon article !", "warning")
		firePlayed(player, { action = "pick", productId = value, success = false })
		afterChange(order)
		return
	end

	if ShopState.DisplayTotal(line.productId) <= 0 then
		markFailed(order, index)
		firePlayed(player, { action = "pick", productId = value, success = false })
		afterChange(order)
		return
	end
	line.picked = true
	if #line.steps == 0 then
		-- Article à l'unité : stock consommé au choix.
		line.actualQty = line.qty
		if not consumeLine(order, index) then
			firePlayed(player, { action = "pick", productId = value, success = false })
			afterChange(order)
			return
		end
	end
	order.holdingLine = index
	firePlayed(player, { action = "pick", productId = value, success = true })
	afterChange(order)
end

local function onMiniGameResult(player: Player, token: any, value: any)
	if not RateLimit.Allow(player, "minigame", 5, 8) then
		return
	end
	local p = pending
	if type(token) ~= "string" or #token > MAX_ID_LENGTH or not p or p.token ~= token or p.player ~= player then
		return -- jeton inconnu, déjà utilisé ou d'un autre joueur : ignoré
	end
	pending = nil -- usage unique

	local order = currentOrder
	if not order or order.player ~= player or not ShopState.IsOwner(player) or not ShopState.IsServicePhase() then
		return
	end
	if value == nil then
		return -- fenêtre annulée : l'étape reste à faire
	end
	if not playerNearStation(player, p.station, MG.StationMaxDistance) then
		ShopState.Notify(player, "Trop loin du poste : action annulée.", "warning")
		return
	end
	if os.clock() - p.startedAt < MIN_MINIGAME_SECONDS then
		ShopState.Notify(player, "Action trop rapide : recommence.", "warning")
		return
	end

	if p.kind == "pay" then
		if value ~= true or stageOf(order) ~= "ReadyToPay" then
			return
		end
		finishPayment(order)
		return
	end

	if p.kind == "pick" then
		onPickResult(player, order, p, value)
		return
	end

	if p.kind == "wrap" then
		local wi = p.lineIndex
		local wl = wi and order.lines[wi]
		if not wi or not wl or order.holdingLine ~= wi or not wl.done or wl.failed or not isFiniteNumber(value) then
			return
		end
		local score = math.clamp(value, 0, 1);
		(wl :: any).wrapped = true;
		(wl :: any).wrapScore = score
		local pct = math.floor(score * 100 + 0.5)
		ShopState.Notify(player, "Emballé : " .. pct .. " %", if pct >= 70 then "success" else "info")
		firePlayed(player, { action = "wrap", productId = wl.productId, accuracy = score, station = "Preparation", success = true })
		deposit(player, order)
		return
	end

	-- slice / weigh : seulement sur la ligne tenue en main
	local index = p.lineIndex
	local line = index and order.lines[index]
	if not index or not line or order.holdingLine ~= index or line.done or line.failed
		or line.steps[line.stepIndex] ~= p.kind then
		return
	end
	if not isFiniteNumber(value) then
		return
	end

	local played: { [string]: any } = {}
	if p.kind == "slice" then
		line.sliceScore = math.clamp(value, 0, 1)
		played = {
			action = "slice",
			productId = line.productId,
			qty = line.qty, -- quantité demandée
			accuracy = line.sliceScore,
			station = p.station,
		}
		CleanlinessService.OnSlice() -- V1.5 §3
		local pct = math.floor((line.sliceScore :: number) * 100 + 0.5)
		ShopState.Notify(player, "Tranché : précision " .. pct .. " %", pct >= 70 and "success" or "info")
	elseif p.kind == "weigh" then
		local target = p.targetQty or line.qty
		local weighed = math.floor(math.clamp(value, 0, MG.ScaleMaxFactor * target) + 0.5)
		line.actualQty = weighed
		line.weighScore = weighScore(weighed, target)
		local prod = Products.Get(line.productId) :: Products.Product
		ShopState.Notify(player, "Pesé : " .. Format.Quantity(prod.unit, weighed) .. " (demandé " .. Format.Quantity(prod.unit, target) .. ")",
			(line.weighScore :: number) >= 1 and "success" or "info")
		played = {
			action = "weigh",
			productId = line.productId,
			qty = weighed, -- poids validé
			station = p.station,
		}
	else
		return
	end

	line.stepIndex += 1
	local ok = true
	if line.stepIndex > #line.steps then
		ok = consumeLine(order, index) -- dernière étape : stock consommé (rupture -> mains vides)
	end
	played.success = ok
	firePlayed(player, played)
	afterChange(order)
end

-- Prise de commande ----------------------------------------------------------------------

local function onTakeOrder(player: Player, customer: Customer)
	if not RateLimit.Allow(player, "takeorder", 3, 4) then
		return
	end
	if not ShopState.IsOwner(player) then
		ShopState.Notify(player, "Seul le patron peut servir les clients.", "warning")
		return
	end
	if not ShopState.IsServicePhase() then
		return
	end
	if currentOrder then
		ShopState.Notify(player, "Termine d'abord la commande en cours.", "info")
		return
	end
	if not CustomerService.IsPresent(customer) or customer.state ~= "Waiting" then
		return
	end
	if not playerNear(player, customer.root.Position, 14 + TRIGGER_DISTANCE_MARGIN) then
		return
	end

	local lines: { Line } = {}
	for _, l in customer.lines do
		local p = Products.Get(l.productId)
		if p then
			table.insert(lines, {
				productId = p.id,
				name = p.name,
				unit = p.unit,
				display = p.display,
				qty = l.qty,
				steps = table.clone(p.steps),
				stepIndex = 1,
				picked = false,
				done = false,
				failed = false,
				deposited = false,
				inBag = false,
				actualQty = nil,
				linePrice = nil,
				sliceScore = nil,
				weighScore = nil,
				penalty = 0,
			})
		end
	end
	if #lines == 0 then
		return
	end
	currentOrder = {
		player = player,
		customer = customer,
		lines = lines,
		holdingLine = nil,
		holdingBag = false,
		bagPlaced = false,
		customerAtTpe = false,
	}
	CustomerService.SetServed(customer, true)
	ShopState.Notify(player, "Commande de " .. customer.name .. " prise.", "info")
	firePlayed(player, { action = "orderTaken", success = true, customer = customer.model.Name })
	refreshPrompts()
	sendOrder()
end

-- Init -----------------------------------------------------------------------------------

local function createStationPrompts()
	local folder = ShopState.RuntimeFolder("Stations")
	for _, name in stationOrder do
		local st = stations[name]
		local pos = st.getPosition()
		if not pos then
			warn("[OrderService] poste introuvable :", name)
			continue
		end
		local anchor = Instance.new("Part")
		anchor.Name = name
		anchor.Size = Vector3.new(0.5, 0.5, 0.5)
		anchor.Transparency = 1
		anchor.Anchored = true
		anchor.CanCollide = false
		anchor.CanTouch = false
		anchor.CanQuery = false
		anchor.CastShadow = false
		anchor.CFrame = CFrame.new(pos)
		anchor.Parent = folder

		local prompt = Instance.new("ProximityPrompt")
		prompt.Name = "Prompt"
		prompt.ActionText = ""
		prompt.ObjectText = st.objectText
		prompt.MaxActivationDistance = STATION_PROMPT_DISTANCE
		prompt.RequiresLineOfSight = false
		prompt.HoldDuration = 0
		prompt.KeyboardKeyCode = Enum.KeyCode.E
		prompt.Enabled = false
		prompt.Parent = anchor
		prompt.Triggered:Connect(function(player: Player)
			onStationTriggered(player, name)
		end)

		st.anchor = anchor
		st.prompt = prompt
	end
end

function OrderService.Init()
	defineStations()
	createStationPrompts()

	CustomerService.TakeOrderRequested:Connect(onTakeOrder)
	CustomerService.CustomerLeft:Connect(function(customer: Customer, mood: string)
		local order = currentOrder
		if order and order.customer == customer then
			if mood == "angry" then
				ShopState.Notify(order.player, "Commande annulée : " .. customer.name .. " est parti(e).", "error")
			end
			endOrder()
		end
	end)

	ShopState.Event("MiniGameResult").OnServerEvent:Connect(onMiniGameResult)

	ShopState.PhaseChanged:Connect(function()
		if not ShopState.IsServicePhase() then
			OrderService.Reset()
		else
			refreshPrompts()
		end
	end)
	ShopState.OwnerChanged:Connect(function()
		OrderService.Reset()
	end)

	task.spawn(function()
		while true do
			task.wait(ORDER_REFRESH_INTERVAL)
			if currentOrder then
				sendOrder()
			end
		end
	end)
end

return OrderService
