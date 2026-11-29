--!strict
-- Service d'une commande (spec §4) : postes et prompts, jetons de mini-jeu, étapes,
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

type Customer = CustomerService.Customer

local MG = GameConfig.MiniGames
local REP = GameConfig.Reputation

local STATION_PROMPT_DISTANCE = 10 -- V1.1 première personne : on vise l'objet, un peu plus de marge (V1 : 8)
local TRIGGER_DISTANCE_MARGIN = 4 -- tolérance serveur au déclenchement d'un prompt (latence)
local MIN_MINIGAME_SECONDS = 0.25 -- un résultat plus rapide est refusé (anti-triche simple)
local ORDER_REFRESH_INTERVAL = 1 -- s : envoi périodique de OrderUpdated (patience)

type Line = {
	productId: string,
	name: string,
	unit: string,
	qty: number,
	steps: { string },
	stepIndex: number,
	done: boolean,
	failed: boolean,
	actualQty: number?,
	linePrice: number?,
	sliceScore: number?,
	weighScore: number?,
}

type Order = {
	player: Player,
	customer: Customer,
	lines: { Line },
	status: "Preparation" | "ReadyToPay",
}

type Pending = {
	token: string,
	player: Player,
	kind: string,
	station: string,
	lineIndex: number?,
	targetQty: number?,
	startedAt: number,
}

type Station = {
	name: string,
	objectText: string,
	actionText: string,
	step: string, -- "slice" | "weigh" | "take" | "pay"
	getPosition: () -> Vector3?,
	anchor: Part?,
	prompt: ProximityPrompt?,
}

local OrderService = {}

local currentOrder: Order? = nil
local pending: Pending? = nil
local stations: { [string]: Station } = {}
local stationOrder = { "Trancheuse", "Balance", "Etalage_Droit", "Etageres_Murales", "TPE" }

local STEP_STATION = { slice = "Trancheuse", weigh = "Balance" }
local STATION_LABEL = {
	Trancheuse = "Trancheuse",
	Balance = "Balance",
	Etalage_Droit = "Vitrine",
	Etageres_Murales = "Étagère",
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

-- Position relative au centre de la boîte englobante (décalages tirés des repères de la spec §4).
local function findPath(path: { string }): Instance?
	local inst: Instance? = boutique()
	for _, name in path do
		inst = inst and inst:FindFirstChild(name)
	end
	return inst
end

-- Repère optionnel fourni par le modèle (V1.1 : Attachment `Pose` de la Balance, `Fente` du TPE).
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
-- boîte englobante du modèle (+ bboxOffset). Aucune dépendance aux noms des pièces internes.
local function relativeTo(path: { string }, bboxOffset: Vector3, attachmentName: string?, attachOffset: Vector3?): () -> Vector3?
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
		return nil
	end
end

local function defineStations()
	stations.Trancheuse = {
		name = "Trancheuse", objectText = "Trancheuse", actionText = "Trancher", step = "slice",
		getPosition = relativeTo({ "Trancheuse" }, Vector3.zero),
	}
	stations.Balance = {
		-- bbox ≈ (28.1, 2.3, -20) -> ancre côté personnel ≈ (28.2, 3.6, -22.8)
		name = "Balance", objectText = "Balance", actionText = "Peser", step = "weigh",
		getPosition = relativeTo({ "Balance" }, Vector3.new(0.1, 1.3, -2.8), "Pose", Vector3.new(0, 0.3, 0)),
	}
	stations.Etalage_Droit = {
		-- bbox ≈ (35.8, 2.5, -21.5) -> ancre côté personnel ≈ (36, 3.5, -23.5)
		name = "Etalage_Droit", objectText = "Vitrine", actionText = "Prendre", step = "take",
		getPosition = relativeTo({ "Etalage_Droit" }, Vector3.new(0.2, 1.0, -2.0)),
	}
	stations.Etageres_Murales = {
		-- bbox ≈ (30.1, 7, -30.2) -> ancre ≈ (30, 5, -29.5)
		name = "Etageres_Murales", objectText = "Étagère", actionText = "Prendre", step = "take",
		getPosition = relativeTo({ "Etageres_Murales" }, Vector3.new(-0.1, -2.0, 0.7)),
	}
	stations.TPE = {
		name = "TPE", objectText = "TPE", actionText = "Encaisser", step = "pay",
		getPosition = relativeTo({ "Tonneau_Entree", "TPE" }, Vector3.zero, "Fente", Vector3.zero),
	}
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

-- Charge utile OrderUpdated ----------------------------------------------------------

local function lineTotal(order: Order): number
	local total = 0
	for _, line in order.lines do
		if line.done and line.linePrice then
			total += line.linePrice
		end
	end
	return ShopState.Round(total, 2)
end

local function stationForLine(line: Line): string?
	local step = line.steps[line.stepIndex]
	if not step then
		return nil
	end
	if step == "take" then
		local p = Products.Get(line.productId)
		return p and p.takeStation or nil
	end
	return STEP_STATION[step]
end

local function hintFor(order: Order): string
	if order.status == "ReadyToPay" then
		return "TPE : encaisser " .. Format.Money(lineTotal(order))
	end
	for _, line in order.lines do
		if not line.done and not line.failed then
			local station = stationForLine(line)
			return (station and STATION_LABEL[station] or "?") .. " : " .. line.name
		end
	end
	return ""
end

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
			done = line.done,
			failed = line.failed,
			actualQty = line.actualQty,
			linePrice = line.linePrice,
		})
	end
	return {
		customerName = order.customer.name,
		status = order.status,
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

-- Charge utile ActionPlayed (docs/specs/V1_1_ANIMATIONS.md §3), au seul propriétaire.
local function firePlayed(player: Player, payload: { [string]: any })
	if player.Parent == Players and ShopState.IsOwner(player) then
		ShopState.Event("ActionPlayed"):FireClient(player, payload)
	end
end

-- Prompts des postes -----------------------------------------------------------------

local function refreshPrompts()
	local order = currentOrder
	local service = ShopState.IsServicePhase()
	local needed: { [string]: boolean } = {}
	if order and service then
		if order.status == "ReadyToPay" then
			needed.TPE = true
		else
			for _, line in order.lines do
				if not line.done and not line.failed then
					local st = stationForLine(line)
					if st then
						needed[st] = true
					end
				end
			end
		end
	end
	for name, st in stations do
		if st.prompt then
			st.prompt.Enabled = needed[name] == true
		end
	end
	CustomerService.SetTakeOrderAllowed(order == nil)
end

local function clearPending()
	pending = nil
end

local function endOrder()
	local order = currentOrder
	currentOrder = nil
	clearPending()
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
		CustomerService.SetServed(order.customer, false)
	end
	endOrder()
end

-- Satisfaction -------------------------------------------------------------------------

local function weighScore(actual: number, target: number): number
	if target <= 0 then
		return 1
	end
	local dev = math.abs(actual - target) / target
	if dev <= MG.ScaleTolerance then
		return 1
	end
	local span = 0.5 - MG.ScaleTolerance
	if span <= 0 then
		return 0
	end
	return math.clamp(1 - (dev - MG.ScaleTolerance) / span, 0, 1)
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
	if n == 0 then
		return 1 -- « take » uniquement
	end
	return sum / n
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

local function applyReputation(satisfaction: number)
	if satisfaction >= 0.8 then
		EconomyService.AddReputation(REP.HappyGain)
	elseif satisfaction < 0.4 then
		EconomyService.AddReputation(-REP.BadServiceLoss)
	else
		EconomyService.AddReputation(REP.NeutralGain)
	end
end

-- Étapes -------------------------------------------------------------------------------

local function checkOrderComplete(order: Order)
	for _, line in order.lines do
		if not line.done and not line.failed then
			return
		end
	end
	if lineTotal(order) <= 0 then
		-- Toutes les lignes ont échoué (rupture) : le client repart déçu, sans payer.
		local customer = order.customer
		EconomyService.RecordLost()
		EconomyService.AddReputation(-REP.BadServiceLoss)
		ShopState.Notify(order.player, customer.name .. " repart les mains vides.", "error")
		endOrder()
		CustomerService.Leave(customer, "disappointed")
		return
	end
	order.status = "ReadyToPay"
end

-- Avance la ligne d'une étape ; à la dernière étape, consomme le stock (FIFO).
-- onResolved(line) est appelé dès que l'issue de l'étape est connue (stock consommé ou rupture),
-- avant la fin éventuelle de la commande : ActionPlayed part donc avant OrderUpdated.
local function advanceLine(order: Order, index: number, onResolved: ((Line) -> ())?)
	local line = order.lines[index]
	line.stepIndex += 1
	if line.stepIndex <= #line.steps then
		if onResolved then
			onResolved(line)
		end
		return
	end
	local p = Products.Get(line.productId) :: Products.Product
	local qty = line.actualQty or line.qty
	if StockService.Consume(p.id, Products.ToStockUnits(p, qty)) then
		line.done = true
		line.actualQty = qty
		line.linePrice = ShopState.Round(Products.LinePrice(p, qty, StockService.Price(p.id)), 2)
		CustomerService.SetLineState(order.customer, index, "done")
	else
		line.failed = true
		CustomerService.SetLineState(order.customer, index, "failed")
		ShopState.Notify(order.player, "Rupture de stock : " .. p.name, "error")
	end
	if onResolved then
		onResolved(line)
	end
	checkOrderComplete(order)
end

local function newToken(): string
	return HttpService:GenerateGUID(false)
end

local function startMiniGame(player: Player, station: string, kind: string, lineIndex: number?, payload: { [string]: any })
	local token = newToken()
	-- Un nouveau mini-jeu remplace l'éventuel jeton précédent (fenêtre perdue côté client).
	pending = {
		token = token,
		player = player,
		kind = kind,
		station = station,
		lineIndex = lineIndex,
		targetQty = payload.targetQty,
		startedAt = os.clock(),
	}
	payload.token = token
	payload.kind = kind
	ShopState.Event("MiniGameStart"):FireClient(player, payload)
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
	if not playerNear(player, OrderService.StationPosition(stationName), STATION_PROMPT_DISTANCE + TRIGGER_DISTANCE_MARGIN) then
		ShopState.Notify(player, "Rapproche-toi du poste.", "warning")
		return
	end

	if stationName == "TPE" then
		if order.status ~= "ReadyToPay" then
			ShopState.Notify(player, "La commande n'est pas prête.", "info")
			return
		end
		startMiniGame(player, "TPE", "pay", nil, { total = lineTotal(order) })
		return
	end

	for index, line in order.lines do
		if not line.done and not line.failed and stationForLine(line) == stationName then
			local step = line.steps[line.stepIndex]
			local p = Products.Get(line.productId) :: Products.Product
			if step == "slice" then
				startMiniGame(player, stationName, "slice", index, {
					productId = p.id, productName = p.name, unit = p.unit,
				})
			elseif step == "weigh" then
				startMiniGame(player, stationName, "weigh", index, {
					productId = p.id, productName = p.name, unit = p.unit, targetQty = line.qty,
				})
			else -- take : validé immédiatement
				line.actualQty = line.qty
				ShopState.Notify(player, Format.Quantity(p.unit, line.qty) .. " " .. p.name .. " : pris.", "success")
				advanceLine(order, index, function(l: Line)
					firePlayed(player, {
						action = "take",
						productId = p.id,
						qty = l.actualQty or l.qty,
						success = not l.failed,
						station = stationName,
					})
				end)
				if currentOrder == order then
					refreshPrompts()
					sendOrder()
				end
			end
			return
		end
	end
	ShopState.Notify(player, "Rien à faire ici. " .. hintFor(order), "info")
end

local function finishPayment(order: Order)
	local total = lineTotal(order)
	local satisfaction = orderSatisfaction(order)
	local tip = ShopState.Round(total * GameConfig.Economy.MaxTipFraction * math.max(0, (satisfaction - 0.6) / 0.4), 2)
	EconomyService.RecordSale(total, tip)
	applyReputation(satisfaction)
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
	CustomerService.GiveBag(customer)
	CustomerService.Leave(customer, if happy then "happy" else "disappointed")
end

local function isFiniteNumber(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function onMiniGameResult(player: Player, token: any, value: any)
	if not RateLimit.Allow(player, "minigame", 5, 8) then
		return
	end
	local p = pending
	if type(token) ~= "string" or #token > 64 or not p or p.token ~= token or p.player ~= player then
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
	if not playerNear(player, OrderService.StationPosition(p.station), MG.StationMaxDistance) then
		ShopState.Notify(player, "Trop loin du poste : action annulée.", "warning")
		return
	end
	if os.clock() - p.startedAt < MIN_MINIGAME_SECONDS then
		ShopState.Notify(player, "Action trop rapide : recommence.", "warning")
		return
	end

	if p.kind == "pay" then
		if value ~= true or order.status ~= "ReadyToPay" then
			return
		end
		finishPayment(order)
		return
	end

	local index = p.lineIndex
	local line = index and order.lines[index]
	if not index or not line or line.done or line.failed or line.steps[line.stepIndex] ~= p.kind then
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

	advanceLine(order, index, function(l: Line)
		played.success = not l.failed
		firePlayed(player, played)
	end)
	if currentOrder == order then
		refreshPrompts()
		sendOrder()
	end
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
				qty = l.qty,
				steps = table.clone(p.steps),
				stepIndex = 1,
				done = false,
				failed = false,
				actualQty = nil,
				linePrice = nil,
				sliceScore = nil,
				weighScore = nil,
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
		status = "Preparation",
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
			warn("[OrderService] poste introuvable dans la map :", name)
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
		prompt.ActionText = st.actionText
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

	ShopState.PhaseChanged:Connect(function(phase: string)
		if phase ~= "Ouvert" and phase ~= "Fermeture" then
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
