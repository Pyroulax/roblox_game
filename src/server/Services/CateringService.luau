--!strict
-- Commandes traiteur (spec V1.5 Lot B §6) : offres le matin, accepter/refuser, préparation par un
-- employé (mission « catering »), livraison ou échec à l'échéance.
-- Décision coordinateur (option a) : les articles sont vérifiés au démarrage de la mission et retirés
-- de la RÉSERVE seulement à la fin de la préparation (revérifiés à ce moment-là).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Products = require(Shared.Config.Products)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local StockService = require(script.Parent.StockService)
local EconomyService = require(script.Parent.EconomyService)

local CFG = (GameConfig :: any).Catering
local TICK = 0.5
local EPS = 1e-6

-- Plateaux prêts : posés au sol côté personnel, près de l'entrée (tonneau / TPE). À valider en jeu.
local READY_BASE = Vector3.new(14.6, 0.3, -25.6)
local TRAY_SIZE = Vector3.new(1.6, 0.5, 1.1)

local CateringService = {}

local rng = Random.new()

local function store(): any
	local data = ShopState.data
	return data and (data :: any).catering
end

local function findActive(orderId: any): any
	local c = store()
	if not c then
		return nil
	end
	for _, o in c.active do
		if o.id == orderId then
			return o
		end
	end
	return nil
end

function CateringService.Get(orderId: any): any
	return findActive(orderId)
end

-- Articles manquants en réserve (liste de noms) ; vide si tout est disponible.
function CateringService.Missing(o: any): { string }
	local missing = {}
	for id, qty in o.items or {} do
		local p = Products.Get(id)
		if not p or ShopState.StockTotal(id) + EPS < qty then
			table.insert(missing, if p then p.name else id)
		end
	end
	table.sort(missing)
	return missing
end

-- Visuel des commandes prêtes -------------------------------------------------------------

local function refreshVisuals()
	local folder = ShopState.Runtime and ShopState.RuntimeFolder("Catering")
	if not folder then
		return
	end
	folder:ClearAllChildren()
	local c = store()
	if not c then
		return
	end
	local n = 0
	for _, o in c.active do
		if o.status == "ready" then
			n += 1
			local box = Instance.new("Part")
			box.Name = "Traiteur_" .. tostring(o.id)
			box.Size = TRAY_SIZE
			box.CFrame = CFrame.new(READY_BASE + Vector3.new(0, TRAY_SIZE.Y * (n - 0.5), 0))
			box.Color = Color3.fromRGB(176, 136, 92)
			local okMat, mat = pcall(function()
				return (Enum.Material :: any).Cardboard
			end)
			box.Material = if okMat and mat then mat else Enum.Material.SmoothPlastic
			box.Anchored = true
			box.CanCollide = false
			box.CanTouch = false
			box.CanQuery = false
			local band = Instance.new("Part")
			band.Name = "Ruban"
			band.Size = Vector3.new(0.12, TRAY_SIZE.Y + 0.02, TRAY_SIZE.Z + 0.02)
			band.CFrame = box.CFrame
			band.Color = Color3.fromHex("A5C43A")
			band.Anchored = true
			band.CanCollide = false
			band.CanTouch = false
			band.CanQuery = false
			band.Parent = box
			box.Parent = folder
		end
	end
end

local function changed()
	ShopState.MarkDirty()
	refreshVisuals()
end

-- Mission employé (appelée par EmployeeService) ---------------------------------------------

-- Peut-on commencer la préparation ? (commande acceptée, à faire, réserve suffisante)
function CateringService.CanPrepare(orderId: any): (boolean, string?)
	local o = findActive(orderId)
	if not o then
		return false, "Commande traiteur introuvable."
	end
	if o.status ~= "todo" then
		return false, o.name .. " : déjà " .. (if o.status == "ready" then "prête." else "en préparation.")
	end
	local missing = CateringService.Missing(o)
	if #missing > 0 then
		return false, "Il manque en réserve pour " .. o.name .. " : " .. table.concat(missing, ", ") .. "."
	end
	return true, nil
end

function CateringService.BeginPrepare(orderId: any)
	local o = findActive(orderId)
	if o then
		o.status = "preparing"
		changed()
	end
end

-- Interruption : la commande redevient « à faire » (rien n'a été retiré de la réserve).
function CateringService.AbortPrepare(orderId: any)
	local o = findActive(orderId)
	if o and o.status == "preparing" then
		o.status = "todo"
		changed()
	end
end

-- Fin de préparation : revérifie et retire les articles de la réserve. (ok, message)
function CateringService.FinishPrepare(orderId: any): (boolean, string)
	local o = findActive(orderId)
	if not o then
		return false, "Commande traiteur annulée."
	end
	local missing = CateringService.Missing(o)
	if #missing > 0 then
		o.status = "todo"
		changed()
		return false, "Il manque en réserve pour " .. o.name .. " : " .. table.concat(missing, ", ") .. "."
	end
	for id, qty in o.items do
		StockService.Consume(id, qty)
	end
	o.status = "ready"
	changed()
	return true, o.name .. " est prête."
end

-- Offres ---------------------------------------------------------------------------------------

local function pick<T>(list: { T }): T
	return list[rng:NextInteger(1, #list)]
end

local function newOffer(day: number): any
	local c = store()
	local template = pick(CFG.Templates)
	local items = {}
	local price = 0
	for id, qty in template.items do
		local p = Products.Get(id)
		if p then
			items[id] = qty
			price += qty * p.sellPrice
		end
	end
	local deadlineDay = day + pick(CFG.DeadlineDays)
	local guard = 0
	while ShopState.IsClosedDay(deadlineDay) and guard < 7 do
		deadlineDay += 1
		guard += 1
	end
	local offer = {
		id = c.nextId,
		name = template.name,
		items = items,
		price = math.floor(price * CFG.PriceFactor + 0.5),
		deadlineDay = deadlineDay,
		deadlineMinute = pick(CFG.DeadlineHours),
	}
	c.nextId += 1
	return offer
end

-- Chaque NextDay (après le changement de jour) : les offres non répondues expirent, une nouvelle arrive peut-être.
function CateringService.OnNewDay()
	local data = ShopState.data
	local c = store()
	if not data or not c then
		return
	end
	if #c.offers > 0 then
		table.clear(c.offers)
	end
	if #c.offers < CFG.MaxOffers and rng:NextNumber() < CFG.OfferChancePerDay then
		local offer = newOffer(data.day)
		table.insert(c.offers, offer)
		ShopState.Notify(nil, "Nouvelle demande traiteur : " .. offer.name .. " (" .. Format.Money(offer.price) .. ").", "info")
	end
	changed()
end

-- Remote : RespondCatering(offerId, accept) -> ok, message
function CateringService.RespondCatering(player: Player, offerId: any, accept: any): (boolean, string)
	if not ShopState.IsOwner(player) or not ShopState.data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase == "Faillite" then
		return false, "Impossible : le commerce est en faillite."
	end
	if type(accept) ~= "boolean" then
		return false, "Réponse invalide."
	end
	local c = store()
	local index, offer = nil, nil
	for i, o in c.offers do
		if o.id == offerId then
			index, offer = i, o
			break
		end
	end
	if not index or not offer then
		return false, "Offre introuvable."
	end
	if accept then
		if #c.active >= CFG.MaxActive then
			return false, "Déjà " .. CFG.MaxActive .. " commandes traiteur en cours."
		end
		table.remove(c.offers, index)
		offer.status = "todo"
		table.insert(c.active, offer)
		changed()
		EconomyService.RequestSave()
		return true, "Commande acceptée : " .. offer.name .. "."
	end
	table.remove(c.offers, index)
	changed()
	return true, "Offre refusée : " .. offer.name .. "."
end

-- Échéances ------------------------------------------------------------------------------------

local function resolve(index: number)
	local c = store()
	local o = table.remove(c.active, index)
	if not o then
		return
	end
	if o.status == "ready" then
		EconomyService.RecordCatering(o.price)
		ShopState.Notify(nil, "Commande traiteur livrée : +" .. Format.Money(o.price) .. " (" .. o.name .. ").", "success")
	else
		EconomyService.AddReputation(-CFG.FailReputation, true)
		ShopState.Notify(nil, "Commande traiteur ratée : " .. o.name .. " n'était pas prête (−" .. CFG.FailReputation .. " réputation).", "error")
	end
	changed()
	EconomyService.RequestSave()
end

-- Heure limite atteinte le jour limite (ou fin de journée de ce jour, ou jour dépassé).
local function checkDeadlines()
	local data = ShopState.data
	local c = store()
	if not data or not c or not ShopState.owner then
		return
	end
	local phase = ShopState.phase
	for i = #c.active, 1, -1 do
		local o = c.active[i]
		local due = false
		if data.day > o.deadlineDay then
			due = true
		elseif data.day == o.deadlineDay then
			if phase == "Bilan" or phase == "Fermeture" then
				due = true
			elseif (phase == "Ouvert" or phase == "Pause") and ShopState.clock >= o.deadlineMinute then
				due = true
			end
		end
		if due and phase ~= "Faillite" then
			resolve(i)
		end
	end
end

function CateringService.Init()
	ShopState.DataReplaced:Connect(function()
		-- une préparation interrompue par un rechargement redevient « à faire » (rien n'a été retiré)
		local c = store()
		if c then
			for _, o in c.active do
				if o.status == "preparing" then
					o.status = "todo"
				end
			end
		end
		refreshVisuals()
	end)
	task.spawn(function()
		while true do
			task.wait(TICK)
			local ok, err = pcall(checkDeadlines)
			if not ok then
				warn("[CateringService] échéances :", err)
			end
		end
	end)
	refreshVisuals()
end

return CateringService
