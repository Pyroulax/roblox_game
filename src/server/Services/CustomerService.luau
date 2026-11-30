--!strict
-- Clients PNJ (spec §3) : apparition, commande, file d'attente, bulle, patience, départ.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local PhysicsService = game:GetService("PhysicsService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Products = require(Shared.Config.Products)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local EconomyService = require(script.Parent.EconomyService)
local Signal = require(script.Parent.Signal)

local CFG = GameConfig.Customers

-- Valeurs de placement tirées de la spec §3 (géométrie de la map, pas des réglages de jeu).
local QUEUE_SLOTS = {
	Vector3.new(28.2, 0.2, -15.5),
	Vector3.new(24, 0.2, -15.5),
	Vector3.new(32.5, 0.2, -15.5),
	Vector3.new(20, 0.2, -15.5),
	Vector3.new(37, 0.2, -15.5),
}
local FACING = Vector3.new(0, 0, -1) -- les clients regardent les vitrines
local COLLISION_GROUP = "Clients"
local TICK = 0.2 -- s : boucle légère (patience, apparition)
local FIRST_SPAWN_DELAY = 3 -- s après l'ouverture
local SPAWN_JITTER = 0.15 -- ±15 % sur l'intervalle d'apparition
local ARRIVE_DISTANCE = 2.5 -- studs (distance horizontale)
local MAX_MOVE_RETRIES = 6
local LEAVE_TIMEOUT = 25 -- s : destruction forcée d'un client qui n'arrive pas à sortir
-- « Petite perte de réputation » quand un client repart faute de stock (non chiffrée dans GameConfig).
local NO_STOCK_REPUTATION_LOSS = GameConfig.Reputation.NeutralGain
-- V1.1 (docs/specs/V1_1_ANIMATIONS.md §3) : geste de départ et sac kraft.
local GESTURE_TIME = 1.3 -- s : le client fait son geste avant de repartir
local HEAD_SHAKE_ANGLE = 25 -- degrés
local HEAD_SHAKE_STEP = 0.14 -- s par demi-mouvement
local BAG_COLOR = Color3.fromRGB(190, 150, 104)
local BAG_FALLBACK_SIZE = Vector3.new(0.9, 1.1, 0.55)
-- V1.3 §2 : paiement au TPE. Point client côté allée ≈ (12.6, 0.2, -17.6) quand le tonneau est fermé ;
-- calculé depuis la position du TPE (+4 studs vers l'allée) pour suivre le tonneau.
local TPE_STAND_DEFAULT = Vector3.new(12.6, 0.2, -17.6)
local TPE_STAND_OFFSET = Vector3.new(0, 0, 4)
local CARD_SHOW_TIME = 0.6 -- s : le client montre sa carte avant de l'insérer
local CARD_INSERT_TIME = 0.6 -- s
local CARD_RETURN_TIME = 0.35 -- s
local CARD_INSERT_DEPTH = 0.45 -- fraction de la longueur de la carte entrée dans la fente
local CARD_FALLBACK_SIZE = Vector3.new(0.55, 0.03, 0.35)
local CARD_COLOR = Color3.fromRGB(40, 90, 170)

local FIRST_NAMES = {
	"Camille", "Louise", "Léa", "Chloé", "Manon", "Inès", "Jeanne", "Alice", "Lucie", "Juliette",
	"Hugo", "Lucas", "Louis", "Gabriel", "Arthur", "Jules", "Paul", "Nathan", "Théo", "Raphaël",
	"Martine", "Nicole", "Monique", "Bernard", "Jean", "Pierre", "Michel", "Sophie", "Isabelle", "Nathalie",
}
local SKIN_TONES = {
	Color3.fromRGB(255, 224, 196), Color3.fromRGB(241, 194, 157), Color3.fromRGB(224, 172, 128),
	Color3.fromRGB(198, 134, 92), Color3.fromRGB(160, 102, 66), Color3.fromRGB(112, 72, 48),
}
local SHIRT_COLORS = {
	Color3.fromRGB(52, 101, 164), Color3.fromRGB(200, 60, 60), Color3.fromRGB(240, 240, 235),
	Color3.fromRGB(70, 130, 90), Color3.fromRGB(230, 180, 60), Color3.fromRGB(120, 80, 150),
	Color3.fromRGB(40, 40, 45), Color3.fromRGB(230, 130, 150), Color3.fromRGB(90, 160, 200),
}
local PANTS_COLORS = {
	Color3.fromRGB(40, 50, 80), Color3.fromRGB(30, 30, 35), Color3.fromRGB(110, 90, 70),
	Color3.fromRGB(150, 150, 155), Color3.fromRGB(70, 80, 60), Color3.fromRGB(200, 190, 160),
}

local COLOR_BG = Color3.fromHex("1E1F22")
local COLOR_ANIS = Color3.fromHex("A5C43A")
local COLOR_TEXT = Color3.fromRGB(245, 243, 236)
local COLOR_DONE = Color3.fromRGB(140, 200, 90)
local COLOR_FAILED = Color3.fromRGB(230, 90, 80)
local COLOR_PATIENCE_LOW = Color3.fromRGB(220, 60, 50)
local COLOR_PATIENCE_HIGH = Color3.fromRGB(110, 200, 70)

export type OrderLine = { productId: string, qty: number }
export type CustomerState = "Arriving" | "Waiting" | "Served" | "Leaving"
export type Customer = {
	id: number,
	name: string,
	model: Model,
	humanoid: Humanoid,
	root: BasePart,
	lines: { OrderLine },
	patience: number,
	maxPatience: number,
	state: CustomerState,
	slot: number?,
	prompt: ProximityPrompt?,
	bubble: BillboardGui?,
	lineLabels: { TextLabel },
	barFill: Frame?,
	moveTarget: Vector3?,
	onArrive: (() -> ())?,
	moveRetries: number,
	conns: { RBXScriptConnection },
	waveTrack: AnimationTrack?,
	toTpe: boolean, -- V1.3 : en route vers le TPE ou en train de payer
	card: Instance?, -- V1.3 : sa carte bancaire (clone soudé à la main, puis dans la fente)
	-- V1.5 §2 : profil du client
	customerType: string, -- "normal" | "presse" | "bavard" | "regular"
	typeLabel: string, -- « Pressé », « Bavard », « Habitué » ou ""
	tipFactor: number,
	regularId: string?,
}

local CustomerService = {}

CustomerService.TakeOrderRequested = Signal.new() -- (player, customer)
CustomerService.CustomerLeft = Signal.new() -- (customer, mood)

local queue: { Customer } = {} -- clients présents (non partants), dans l'ordre d'arrivée
local leaving: { Customer } = {}
local spawning = 0
local nextSpawnIn = math.huge
local nextId = 0
local takeOrderAllowed = true
local exitPosition = Vector3.new(66, 0.7, -5)
local rng = Random.new()

local function pick<T>(list: { T }): T
	return list[rng:NextInteger(1, #list)]
end

local function flatDistance(a: Vector3, b: Vector3): number
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

-- Commande ---------------------------------------------------------------------------

-- Poids de tirage : rareté du produit (orderWeight, spec V1.3 §6) × sensibilité au prix.
local function productWeight(p: Products.Product): number
	local rarity = if type(p.orderWeight) == "number" then math.max(0, p.orderWeight) else 1
	local price = ShopState.data and ShopState.data.prices[p.id] or p.sellPrice
	if price <= p.sellPrice then
		return rarity
	end
	return rarity * math.max(0, 1 - CFG.PriceSensitivity * (price / p.sellPrice - 1))
end

-- V1.4 §2 : quantité max commandable selon la VITRINE (kg : marge pour l'écart de pesée).
local DISPLAY_KG_ORDER_MARGIN = 0.8
local function maxOrderQty(p: Products.Product): number
	local shown = ShopState.DisplayTotal(p.id)
	local cap = if p.unit == "kg" then shown * 1000 * DISPLAY_KG_ORDER_MARGIN else shown
	return math.min(p.orderMax, math.floor(cap / p.orderStep + 1e-6) * p.orderStep)
end

local function randomQty(p: Products.Product): number
	local top = math.max(p.orderMin, maxOrderQty(p))
	local steps = math.floor((top - p.orderMin) / p.orderStep)
	return p.orderMin + rng:NextInteger(0, math.max(0, steps)) * p.orderStep
end

-- Retourne les lignes de commande, ou nil + raison ("stock" | "prix").
-- favorite (V1.5 §2, habitué) : une ligne de ce produit d'abord, s'il est en vitrine.
local function generateOrder(favorite: string?): ({ OrderLine }?, string?)
	local candidates: { { p: Products.Product, w: number } } = {}
	local inStock = 0
	local favLine: OrderLine? = nil
	local fav = favorite and Products.Get(favorite)
	if fav and maxOrderQty(fav) >= fav.orderMin then
		favLine = { productId = fav.id, qty = randomQty(fav) }
	end
	for _, p in Products.List do
		-- V1.4 §2 : seuls les produits en vitrine (en quantité suffisante) peuvent être commandés.
		if maxOrderQty(p) >= p.orderMin and not (favLine and p.id == favLine.productId) then
			inStock += 1
			local w = productWeight(p)
			if w > 0 then
				table.insert(candidates, { p = p, w = w })
			end
		end
	end
	if inStock == 0 and not favLine then
		return nil, "stock"
	end
	-- Chaque produit en stock est retenu avec sa probabilité (prix) ; au moins une ligne si possible.
	local lines: { OrderLine } = {}
	if favLine then
		table.insert(lines, favLine)
	end
	local count = math.min(rng:NextInteger(CFG.ItemsMin, CFG.ItemsMax) - #lines, #candidates)
	for _ = 1, count do
		local sum = 0
		for _, c in candidates do
			sum += c.w
		end
		if sum <= 0 then
			break
		end
		local r = rng:NextNumber() * sum
		for i, c in candidates do
			r -= c.w
			if r <= 0 or i == #candidates then
				table.insert(lines, { productId = c.p.id, qty = randomQty(c.p) })
				table.remove(candidates, i)
				break
			end
		end
	end
	if #lines == 0 then
		return nil, "prix"
	end
	return lines, nil
end

-- Bulle -------------------------------------------------------------------------------

local function makeLabel(parent: Instance, text: string, color: Color3, bold: boolean, heightScale: number, order: number): TextLabel
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Size = UDim2.fromScale(1, heightScale)
	l.Text = text
	l.TextColor3 = color
	l.TextScaled = true
	l.RichText = true
	l.Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.LayoutOrder = order
	l.Parent = parent
	return l
end

local function buildBubble(c: Customer)
	local rows = #c.lines + 1
	local rowStuds = 0.55
	local barStuds = 0.25
	local padStuds = 0.25
	local height = rows * rowStuds + barStuds + padStuds * 2 + 0.1
	local head = c.model:FindFirstChild("Head") :: BasePart?

	local gui = Instance.new("BillboardGui")
	gui.Name = "Bulle"
	gui.Adornee = head or c.root
	gui.Size = UDim2.new(5.5, 0, height, 0)
	gui.StudsOffset = Vector3.new(0, 1.2 + height / 2, 0)
	gui.MaxDistance = 90
	gui.LightInfluence = 0
	gui.AlwaysOnTop = false

	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundColor3 = COLOR_BG
	frame.BackgroundTransparency = 0.12
	frame.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.12, 0)
	corner.Parent = frame
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(padStuds / height, 0)
	pad.PaddingBottom = UDim.new(padStuds / height, 0)
	pad.PaddingLeft = UDim.new(0.05, 0)
	pad.PaddingRight = UDim.new(0.05, 0)
	pad.Parent = frame
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0.1 / height, 0)
	layout.Parent = frame

	local inner = height - padStuds * 2
	local title = if c.typeLabel ~= "" and c.customerType ~= "regular" then c.name .. " · " .. c.typeLabel else c.name
	makeLabel(frame, title, COLOR_ANIS, true, rowStuds / inner, 0)
	c.lineLabels = {}
	for i, line in c.lines do
		local p = Products.Get(line.productId) :: Products.Product
		local text = Format.Quantity(p.unit, line.qty) .. " " .. p.name
		c.lineLabels[i] = makeLabel(frame, text, COLOR_TEXT, false, rowStuds / inner, i)
	end

	local barBack = Instance.new("Frame")
	barBack.Name = "Patience"
	barBack.Size = UDim2.fromScale(1, barStuds / inner)
	barBack.BackgroundColor3 = Color3.fromRGB(70, 70, 75)
	barBack.BorderSizePixel = 0
	barBack.LayoutOrder = 100
	barBack.Parent = frame
	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = COLOR_PATIENCE_HIGH
	fill.BorderSizePixel = 0
	fill.Parent = barBack
	c.barFill = fill

	gui.Parent = c.model
	c.bubble = gui
end

local function updateBar(c: Customer)
	local fill = c.barFill
	if not fill then
		return
	end
	local frac = math.clamp(c.patience / c.maxPatience, 0, 1)
	fill.Size = UDim2.fromScale(frac, 1)
	fill.BackgroundColor3 = COLOR_PATIENCE_LOW:Lerp(COLOR_PATIENCE_HIGH, frac)
end

-- Remplace le contenu de la bulle par un court message (départ).
local function setBubbleMessage(c: Customer, text: string, color: Color3)
	local gui = c.bubble
	if not gui then
		return
	end
	gui:ClearAllChildren()
	gui.Size = UDim2.new(4.5, 0, 0.9, 0)
	gui.StudsOffset = Vector3.new(0, 1.7, 0)
	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundColor3 = COLOR_BG
	frame.BackgroundTransparency = 0.12
	frame.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.3, 0)
	corner.Parent = frame
	local l = makeLabel(frame, text, color, true, 0.8, 0)
	l.Position = UDim2.fromScale(0.05, 0.1)
	l.Size = UDim2.fromScale(0.9, 0.8)
	l.TextXAlignment = Enum.TextXAlignment.Center
	c.lineLabels = {}
	c.barFill = nil
end

-- État d'une ligne dans la bulle : "todo" | "done" | "failed".
function CustomerService.SetLineState(c: Customer, index: number, state: string)
	local label = c.lineLabels[index]
	local line = c.lines[index]
	if not label or not line then
		return
	end
	local p = Products.Get(line.productId) :: Products.Product
	local text = Format.Quantity(p.unit, line.qty) .. " " .. p.name
	if state == "done" then
		label.Text = "<s>" .. text .. "</s>"
		label.TextColor3 = COLOR_DONE
	elseif state == "failed" then
		label.Text = "<s>" .. text .. "</s>"
		label.TextColor3 = COLOR_FAILED
	else
		label.Text = text
		label.TextColor3 = COLOR_TEXT
	end
end

-- Déplacement ----------------------------------------------------------------------------

local function walkTo(c: Customer, target: Vector3, onArrive: (() -> ())?)
	c.moveTarget = target
	c.onArrive = onArrive
	c.moveRetries = 0
	c.humanoid:MoveTo(target)
end

local function onMoveFinished(c: Customer)
	local target = c.moveTarget
	if not target or not c.root.Parent then
		return
	end
	if flatDistance(c.root.Position, target) <= ARRIVE_DISTANCE then
		local cb = c.onArrive
		c.moveTarget = nil
		c.onArrive = nil
		if cb then
			cb()
		end
		return
	end
	c.moveRetries += 1
	if c.moveRetries > MAX_MOVE_RETRIES then
		-- secours : téléportation au point visé
		c.model:PivotTo(CFrame.new(target + Vector3.new(0, c.humanoid.HipHeight + c.root.Size.Y / 2, 0)))
		local cb = c.onArrive
		c.moveTarget = nil
		c.onArrive = nil
		if cb then
			cb()
		end
		return
	end
	c.humanoid:MoveTo(target)
end

local function faceShop(c: Customer)
	local pos = c.root.Position
	c.root.CFrame = CFrame.lookAt(pos, pos + FACING)
end

local function refreshQueueSlots()
	local i = 0
	for _, c in queue do
		if c.toTpe then
			continue -- parti payer au TPE (V1.3) : ne reprend pas de place dans la file
		end
		i += 1
		local slotPos = QUEUE_SLOTS[math.min(i, #QUEUE_SLOTS)]
		if c.slot ~= i then
			c.slot = i
			walkTo(c, slotPos, function()
				if c.state == "Arriving" then
					c.state = "Waiting"
					CustomerService.RefreshPrompts()
				end
				faceShop(c)
			end)
		end
	end
end

local function updateWaitingCount()
	ShopState.SetWaiting(#queue + spawning)
end

-- Prompts « Prendre la commande » -----------------------------------------------------

function CustomerService.SetTakeOrderAllowed(allowed: boolean)
	takeOrderAllowed = allowed
	CustomerService.RefreshPrompts()
end

function CustomerService.RefreshPrompts()
	local service = ShopState.IsServicePhase()
	for _, c in queue do
		local prompt = c.prompt
		if prompt then
			prompt.Enabled = service and takeOrderAllowed and c.state == "Waiting"
		end
	end
end

-- Départ ---------------------------------------------------------------------------------

local function destroyCustomer(c: Customer)
	for _, conn in c.conns do
		conn:Disconnect()
	end
	table.clear(c.conns)
	local i = table.find(leaving, c)
	if i then
		table.remove(leaving, i)
	end
	if c.model.Parent then
		c.model:Destroy()
	end
end

local MOOD_TEXT: { [string]: { text: string, color: Color3 } } = {
	happy = { text = "Merci, à bientôt !", color = COLOR_DONE },
	angry = { text = "C'est trop long !", color = COLOR_FAILED },
	disappointed = { text = "Tant pis...", color = Color3.fromRGB(230, 170, 70) },
	neutral = { text = "Je reviendrai demain.", color = COLOR_TEXT },
}

-- Gestes (V1.1) --------------------------------------------------------------------------
-- Les rigs générés utilisent des AnimationConstraint (et non des Motor6D) pour les articulations :
-- l'équivalent de C0 est alors l'Attachment0 de la contrainte. On gère les deux cas.

local function jointOffsetTarget(c: Customer, partName: string, jointName: string): (Instance?, string?, CFrame?)
	local part = c.model:FindFirstChild(partName)
	local joint = part and part:FindFirstChild(jointName)
	if joint and joint:IsA("Motor6D") then
		return joint, "C0", joint.C0
	elseif joint and joint:IsA("AnimationConstraint") then
		local a0 = joint.Attachment0
		if a0 then
			return a0, "CFrame", a0.CFrame
		end
	end
	return nil, nil, nil
end

-- Joue une suite de rotations (relatives à la pose de repos) sur une articulation, puis la remet.
local function playJointSequence(c: Customer, partName: string, jointName: string, rotations: { CFrame }, step: number)
	local target, prop, rest = jointOffsetTarget(c, partName, jointName)
	if not target or not prop or not rest then
		return
	end
	task.spawn(function()
		local info = TweenInfo.new(step, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
		for _, rot in rotations do
			if not target.Parent or not c.model.Parent then
				return
			end
			TweenService:Create(target, info, { [prop] = rest * rot }):Play()
			task.wait(step)
		end
		if target.Parent then
			TweenService:Create(target, info, { [prop] = rest }):Play()
		end
	end)
end

local function shakeHead(c: Customer)
	local a = math.rad(HEAD_SHAKE_ANGLE)
	local seq = {}
	for _, k in { 1, -1, 0.8, -0.8, 0.5, -0.5 } do
		table.insert(seq, CFrame.Angles(0, a * k, 0))
	end
	playJointSequence(c, "Head", "Neck", seq, HEAD_SHAKE_STEP)
end

local function waveHand(c: Customer)
	local track = c.waveTrack
	if track then
		local ok = pcall(function()
			track.Looped = false
			track.Priority = Enum.AnimationPriority.Action
			track:Play(0.1)
		end)
		if ok then
			return
		end
	end
	-- Repli procédural : bras droit levé sur le côté, quelques balancements.
	local up = CFrame.Angles(0, 0, math.rad(150))
	local seq = { up }
	for _, k in { 1, -1, 1, -1 } do
		table.insert(seq, up * CFrame.Angles(0, 0, math.rad(18 * k)))
	end
	playJointSequence(c, "RightUpperArm", "RightShoulder", seq, 0.2)
end

-- Sac kraft (V1.1) -------------------------------------------------------------------------

local function bagTemplate(): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local props = assets and assets:FindFirstChild("Props")
	local sac = props and props:FindFirstChild("SacKraft")
	if sac and (sac:IsA("Model") or sac:IsA("BasePart")) then
		return sac
	end
	return nil
end

local function makeFallbackBag(): Part
	local p = Instance.new("Part")
	p.Name = "SacKraft"
	p.Size = BAG_FALLBACK_SIZE
	p.Color = BAG_COLOR
	local okMat, mat = pcall(function()
		return (Enum.Material :: any).Cardboard
	end)
	p.Material = if okMat and mat then mat else Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	return p
end

-- Remet un sac au client (soudé à la main droite). Sans effet si le client a disparu.
function CustomerService.GiveBag(c: Customer)
	local model = c.model
	if not model.Parent or model:FindFirstChild("SacKraft") then
		return
	end
	local hand = model:FindFirstChild("RightHand")
	if not hand or not hand:IsA("BasePart") then
		return
	end
	local grip = hand:FindFirstChild("RightGripAttachment")
	local gripCf = if grip and grip:IsA("Attachment") then grip.WorldCFrame else hand.CFrame

	local template = bagTemplate()
	local bag: Instance = if template then template:Clone() else makeFallbackBag()
	bag.Name = "SacKraft"
	local parts: { BasePart } = {}
	if bag:IsA("BasePart") then
		table.insert(parts, bag)
	end
	for _, d in bag:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(parts, d)
		end
	end
	if #parts == 0 then
		bag:Destroy()
		return
	end
	for _, p in parts do
		p.Anchored = false
		p.CanCollide = false
		p.CanTouch = false
		p.CanQuery = false
		p.Massless = true
		p.CollisionGroup = COLLISION_GROUP
	end

	-- Le haut du sac au niveau de la main, le sac pend sous la main.
	local upright = CFrame.new(gripCf.Position) * CFrame.Angles(0, select(2, c.root.CFrame:ToOrientation()), 0)
	local top: number
	if bag:IsA("Model") then
		bag:PivotTo(upright)
		local cf, size = bag:GetBoundingBox()
		top = cf.Position.Y + size.Y / 2
		bag:PivotTo(upright - Vector3.new(0, top - gripCf.Position.Y, 0))
	elseif bag:IsA("BasePart") then
		bag.CFrame = upright - Vector3.new(0, bag.Size.Y / 2, 0)
	end

	for _, p in parts do
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = hand
		weld.Part1 = p
		weld.Parent = p
	end
	bag.Parent = model
end

-- Paiement au TPE (V1.3 §2, étapes 7-8) --------------------------------------------------

local function tpeModel(): Instance?
	local map = workspace:FindFirstChild("Map")
	local shop = map and map:FindFirstChild("LEpiSeRit")
	local boutique = shop and shop:FindFirstChild("Boutique")
	local barrel = boutique and boutique:FindFirstChild("Tonneau_Entree")
	return barrel and barrel:FindFirstChild("TPE")
end

local function boxCenter(inst: Instance?): Vector3?
	if not inst then
		return nil
	end
	if inst:IsA("BasePart") then
		return inst.Position
	end
	if inst:IsA("Model") then
		local ok, cf = pcall(function()
			return (inst :: Model):GetBoundingBox()
		end)
		if ok then
			return cf.Position
		end
	end
	return nil
end

-- Point où se tient le client : côté allée du tonneau, face au TPE (suit le tonneau s'il est déplacé).
local function tpeStand(): (Vector3, Vector3)
	local center = boxCenter(tpeModel())
	if center then
		return Vector3.new(center.X, TPE_STAND_DEFAULT.Y, center.Z) + TPE_STAND_OFFSET, center
	end
	return TPE_STAND_DEFAULT, TPE_STAND_DEFAULT - TPE_STAND_OFFSET
end

-- Repère de la fente : regard = sens d'insertion (du bord vers le centre du boîtier).
local function slotCFrame(): CFrame?
	local tpe = tpeModel()
	if not tpe then
		return nil
	end
	local center = boxCenter(tpe)
	local fente = tpe:FindFirstChild("Fente", true)
	if fente and fente:IsA("Attachment") then
		local p = fente.WorldPosition
		local inward = if center then Vector3.new(center.X - p.X, 0, center.Z - p.Z) else Vector3.zero
		if inward.Magnitude < 1e-3 then
			inward = Vector3.zAxis
		end
		return CFrame.lookAt(p, p + inward.Unit)
	end
	if center then
		return CFrame.new(center + Vector3.new(0, 0.2, 0))
	end
	return nil
end

-- Carte : une pièce racine (cardRoot) à laquelle les autres pièces sont soudées.
local function makeCard(): (Instance?, BasePart?)
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local props = assets and assets:FindFirstChild("Props")
	local template = props and props:FindFirstChild("CarteBancaire")
	local card: Instance
	if template and (template:IsA("Model") or template:IsA("BasePart")) then
		card = template:Clone()
	else
		local p = Instance.new("Part")
		p.Size = CARD_FALLBACK_SIZE
		p.Color = CARD_COLOR
		p.Material = Enum.Material.SmoothPlastic
		card = p
	end
	card.Name = "CarteBancaire"
	local parts: { BasePart } = {}
	if card:IsA("BasePart") then
		table.insert(parts, card)
	end
	for _, d in card:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(parts, d)
		elseif d:IsA("Script") or d:IsA("LocalScript") then
			d:Destroy()
		end
	end
	if #parts == 0 then
		card:Destroy()
		return nil, nil
	end
	local root = if card:IsA("Model") and card.PrimaryPart then card.PrimaryPart else parts[1]
	for _, p in parts do
		p.Anchored = false
		p.CanCollide = false
		p.CanTouch = false
		p.CanQuery = false
		p.Massless = true
		p.CollisionGroup = COLLISION_GROUP
		if p ~= root then
			local w = Instance.new("WeldConstraint")
			w.Part0 = root
			w.Part1 = p
			w.Parent = p
		end
	end
	return card, root
end

local function cardRootOf(card: Instance): BasePart?
	if card:IsA("BasePart") then
		return card
	end
	if card:IsA("Model") then
		return card.PrimaryPart or card:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

-- Soude la carte (root) à la main droite du client, à plat dans la paume.
local function weldCardToHand(c: Customer, root: BasePart): boolean
	local hand = c.model:FindFirstChild("RightHand")
	if not hand or not hand:IsA("BasePart") then
		return false
	end
	local grip = hand:FindFirstChild("RightGripAttachment")
	local gripCf = if grip and grip:IsA("Attachment") then grip.WorldCFrame else hand.CFrame
	root.Anchored = false
	root.CFrame = gripCf
	local w = Instance.new("WeldConstraint")
	w.Name = "MainCarte"
	w.Part0 = hand
	w.Part1 = root
	w.Parent = root
	return true
end

local function destroyCard(c: Customer)
	local card = c.card
	c.card = nil
	if card then
		card:Destroy()
	end
end

-- Le client quitte la file, marche jusqu'au TPE, sort SA carte et l'insère dans la fente.
-- onReady() est appelé quand la carte est insérée (sauf si le client part ou disparaît entre-temps).
function CustomerService.GoToTpe(c: Customer, onReady: () -> ())
	if c.state == "Leaving" or not c.model.Parent then
		return
	end
	c.toTpe = true
	c.slot = nil
	refreshQueueSlots()
	local stand, tpeCenter = tpeStand()
	local function stillValid(): boolean
		return c.toTpe and c.state ~= "Leaving" and c.model.Parent ~= nil
	end
	walkTo(c, stand, function()
		if not stillValid() then
			return
		end
		local pos = c.root.Position
		c.root.CFrame = CFrame.lookAt(pos, Vector3.new(tpeCenter.X, pos.Y, tpeCenter.Z))

		destroyCard(c)
		local card, root = makeCard()
		if card and root and weldCardToHand(c, root) then
			card.Parent = c.model
			c.card = card
		elseif card then
			card:Destroy()
		end

		task.delay(CARD_SHOW_TIME, function()
			if not stillValid() then
				return
			end
			local current = c.card
			local cardRoot = current and cardRootOf(current)
			local slot = slotCFrame()
			if current and cardRoot and slot then
				local hold = cardRoot:FindFirstChild("MainCarte")
				if hold then
					hold:Destroy()
				end
				-- Carte à plat, grand côté dans le sens d'insertion, à moitié entrée dans la fente.
				local size = cardRoot.Size
				local rot = if size.X >= size.Z then CFrame.Angles(0, math.pi / 2, 0) else CFrame.identity
				local len = math.max(size.X, size.Z)
				local target = slot * CFrame.new(0, 0, len * (0.5 - CARD_INSERT_DEPTH)) * rot
				cardRoot.Anchored = true
				TweenService:Create(cardRoot, TweenInfo.new(CARD_INSERT_TIME, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), {
					CFrame = target,
				}):Play()
			end
			task.delay(CARD_INSERT_TIME, function()
				if stillValid() then
					onReady()
				end
			end)
		end)
	end)
end

-- Commande annulée pendant le trajet ou au TPE : la carte disparaît, le client reprend sa place.
function CustomerService.ReturnToQueue(c: Customer)
	if not c.toTpe then
		return
	end
	c.toTpe = false
	destroyCard(c)
	if c.state ~= "Leaving" and c.model.Parent then
		c.slot = nil
		refreshQueueSlots()
	end
end

-- Encaissement réussi : la carte revient dans la main puis disparaît, le client prend le sac et part.
function CustomerService.CompletePayment(c: Customer, mood: string)
	local card = c.card
	c.card = nil -- Leave ne la détruit pas : on termine son animation ici
	if card and c.model.Parent then
		local root = cardRootOf(card)
		local hand = c.model:FindFirstChild("RightHand")
		if root and hand and hand:IsA("BasePart") then
			root.Anchored = true
			TweenService:Create(root, TweenInfo.new(CARD_RETURN_TIME, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
				CFrame = hand.CFrame,
			}):Play()
		end
		task.delay(CARD_RETURN_TIME + 0.15, function()
			card:Destroy()
		end)
	elseif card then
		card:Destroy()
	end
	CustomerService.GiveBag(c)
	CustomerService.Leave(c, mood)
end

-- mood : "happy" | "angry" | "disappointed" | "neutral"
function CustomerService.Leave(c: Customer, mood: string)
	if c.state == "Leaving" then
		return
	end
	c.state = "Leaving"
	local i = table.find(queue, c)
	if i then
		table.remove(queue, i)
	end
	table.insert(leaving, c)
	if c.prompt then
		c.prompt:Destroy()
		c.prompt = nil
	end
	destroyCard(c) -- départ avant l'encaissement : la carte ne reste pas dans la fente
	c.toTpe = false
	local m = MOOD_TEXT[mood] or MOOD_TEXT.neutral
	setBubbleMessage(c, m.text, m.color)
	refreshQueueSlots()
	updateWaitingCount()
	ShopState.FireOwner("ActionPlayed", {
		action = "customerLeft",
		success = true,
		customer = c.model.Name,
		happy = mood ~= "angry" and mood ~= "disappointed",
	})
	CustomerService.CustomerLeft:Fire(c, mood)

	local gestureTime = 0
	if mood == "happy" then
		waveHand(c)
		gestureTime = GESTURE_TIME
	elseif mood == "angry" or mood == "disappointed" then
		shakeHead(c)
		gestureTime = GESTURE_TIME
	end
	local function goOut()
		if c.model.Parent then
			walkTo(c, exitPosition, function()
				destroyCustomer(c)
			end)
		end
	end
	if gestureTime > 0 then
		-- Immobile pendant le geste (annule un éventuel déplacement vers une place de la file).
		c.moveTarget = nil
		c.onArrive = nil
		if c.root.Parent then
			c.humanoid:MoveTo(c.root.Position)
		end
		task.delay(gestureTime, goOut)
	else
		goOut()
	end
	task.delay(LEAVE_TIMEOUT, function()
		if c.model.Parent then
			destroyCustomer(c)
		end
	end)
end

function CustomerService.SetServed(c: Customer, served: boolean)
	if c.state == "Leaving" then
		return
	end
	c.state = served and "Served" or "Waiting"
	if not served then
		CustomerService.ReturnToQueue(c)
	end
	CustomerService.RefreshPrompts()
end

function CustomerService.PatienceFraction(c: Customer): number
	return math.clamp(c.patience / c.maxPatience, 0, 1)
end

function CustomerService.IsPresent(c: Customer): boolean
	return c.state ~= "Leaving" and table.find(queue, c) ~= nil
end

-- Clients présents (en route, en file ou servis) + en cours de création.
function CustomerService.ActiveCount(): number
	return #queue + spawning
end

-- Fermeture : ceux qui attendent encore (non servis) partent sans pénalité.
function CustomerService.DismissWaiting()
	for _, c in table.clone(queue) do
		if c.state == "Waiting" or c.state == "Arriving" then
			CustomerService.Leave(c, "neutral")
		end
	end
end

-- Supprime immédiatement tous les clients (changement de propriétaire, Restart).
function CustomerService.ClearAll()
	for _, c in table.clone(queue) do
		c.state = "Leaving"
		destroyCustomer(c)
	end
	for _, c in table.clone(leaving) do
		destroyCustomer(c)
	end
	table.clear(queue)
	table.clear(leaving)
	nextSpawnIn = math.huge
	updateWaitingCount()
end

-- Apparition -------------------------------------------------------------------------------

local function spawnInterval(): number
	local rep = ShopState.data and ShopState.data.reputation or 0
	local base = math.max(CFG.MinSpawnInterval, CFG.BaseSpawnInterval - rep * CFG.SpawnIntervalPerReputation)
	return base * (1 + (rng:NextNumber() * 2 - 1) * SPAWN_JITTER)
end

local function setupAnimations(c: Customer, model: Model, humanoid: Humanoid): RBXScriptConnection?
	-- Le LocalScript « Animate » ne s'exécute pas sur un PNJ : on joue marche/repos côté serveur
	-- avec les animations par défaut fournies dans le modèle généré (dont « wave », vérifiée V1.1).
	local animate = model:FindFirstChild("Animate")
	local animator = humanoid:FindFirstChildOfClass("Animator")
	if not animate or not animator then
		return nil
	end
	local function find(folder: string): Animation?
		local f = animate:FindFirstChild(folder)
		return f and f:FindFirstChildOfClass("Animation") or nil
	end
	local walkAnim, idleAnim, waveAnim = find("walk"), find("idle"), find("wave")
	local walkTrack = walkAnim and animator:LoadAnimation(walkAnim) or nil
	local idleTrack = idleAnim and animator:LoadAnimation(idleAnim) or nil
	if waveAnim then
		local okWave, track = pcall(function()
			return animator:LoadAnimation(waveAnim)
		end)
		if okWave then
			c.waveTrack = track
		end
	end
	animate:Destroy()
	if idleTrack then
		idleTrack.Looped = true
		idleTrack:Play()
	end
	if not walkTrack then
		return nil
	end
	walkTrack.Looped = true
	return humanoid.Running:Connect(function(speed: number)
		if speed > 0.5 then
			if not walkTrack.IsPlaying then
				walkTrack:Play(0.15)
			end
			walkTrack:AdjustSpeed(speed / 12)
		elseif walkTrack.IsPlaying then
			walkTrack:Stop(0.2)
		end
	end)
end

-- Profil d'un nouveau client (V1.5 §2) : habitué (pas deux fois le même jour) ou type tiré au poids.
local regularsToday: { [string]: boolean } = {}

type Profile = {
	customerType: string,
	label: string,
	patience: number,
	tip: number,
	name: string?,
	favorite: string?,
	regularId: string?,
}

local function chooseProfile(): Profile
	local LB = GameConfig :: any
	local regulars = LB.Regulars
	if rng:NextNumber() < regulars.Chance then
		local free = {}
		for _, r in regulars.List do
			if not regularsToday[r.id] then
				table.insert(free, r)
			end
		end
		if #free > 0 then
			local r = free[rng:NextInteger(1, #free)]
			return {
				customerType = "regular", label = "Habitué", patience = 1, tip = regulars.TipBonus,
				name = r.name, favorite = r.favorite, regularId = r.id,
			}
		end
	end
	local total = 0
	for _, t in LB.CustomerTypes do
		total += math.max(0, t.weight)
	end
	local roll = rng:NextNumber() * total
	for id, t in LB.CustomerTypes do
		roll -= math.max(0, t.weight)
		if roll <= 0 then
			return { customerType = id, label = t.label or "", patience = t.patience, tip = t.tip }
		end
	end
	return { customerType = "normal", label = "", patience = 1, tip = 1 }
end

local function spawnCustomer()
	local owner = ShopState.owner
	local profile = chooseProfile()
	local lines, reason = generateOrder(profile.favorite)
	if not lines then
		EconomyService.RecordLost()
		if reason == "stock" then
			EconomyService.AddReputation(-NO_STOCK_REPUTATION_LOSS)
			ShopState.Notify(nil, "Un client est reparti : les vitrines sont vides !", "warning")
		else
			ShopState.Notify(nil, "Un client est reparti : les prix sont trop élevés.", "warning")
		end
		return
	end

	spawning += 1
	updateWaitingCount()

	local desc = Instance.new("HumanoidDescription")
	local skin = pick(SKIN_TONES)
	local shirt = pick(SHIRT_COLORS)
	local pants = pick(PANTS_COLORS)
	desc.HeadColor = skin
	desc.LeftArmColor = rng:NextNumber() < 0.5 and skin or shirt
	desc.RightArmColor = desc.LeftArmColor
	desc.TorsoColor = shirt
	desc.LeftLegColor = pants
	desc.RightLegColor = pants

	local ok, result = pcall(function()
		return Players:CreateHumanoidModelFromDescriptionAsync(desc, Enum.HumanoidRigType.R15)
	end)
	desc:Destroy()
	spawning -= 1

	-- La partie a pu changer pendant la création (propriétaire parti, fermeture...).
	if not ok or ShopState.owner ~= owner or owner == nil or not ShopState.IsServicePhase() then
		if not ok then
			warn("[CustomerService] création du PNJ impossible :", result)
		elseif typeof(result) == "Instance" then
			result:Destroy()
		end
		updateWaitingCount()
		return
	end

	local model = result :: Model
	local humanoid = model:FindFirstChildOfClass("Humanoid") :: Humanoid
	local root = model:FindFirstChild("HumanoidRootPart") :: BasePart
	if not humanoid or not root then
		model:Destroy()
		updateWaitingCount()
		return
	end

	nextId += 1
	local name = profile.name or pick(FIRST_NAMES)
	if profile.regularId then
		regularsToday[profile.regularId] = true
	end
	model.Name = "Client_" .. nextId .. "_" .. (name:gsub("[^%w]", ""))
	local patience = CFG.Patience * profile.patience * ShopState.UpgradeFactor("patience")
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.WalkSpeed = CFG.WalkSpeed
	humanoid.BreakJointsOnDeath = false
	humanoid:SetStateEnabled(Enum.HumanoidStateType.Dead, false)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.CollisionGroup = COLLISION_GROUP
			d.Anchored = false
		end
	end

	local c: Customer = {
		id = nextId,
		name = name,
		model = model,
		humanoid = humanoid,
		root = root,
		lines = lines,
		patience = patience,
		maxPatience = patience,
		state = "Arriving",
		slot = nil,
		prompt = nil,
		bubble = nil,
		lineLabels = {},
		barFill = nil,
		moveTarget = nil,
		onArrive = nil,
		moveRetries = 0,
		conns = {},
		waveTrack = nil,
		toTpe = false,
		card = nil,
		customerType = profile.customerType,
		typeLabel = profile.label,
		tipFactor = profile.tip,
		regularId = profile.regularId,
	}

	local firstSlot = QUEUE_SLOTS[1]
	local spawnCf = CFrame.lookAt(exitPosition, Vector3.new(firstSlot.X, exitPosition.Y, firstSlot.Z))
	model:PivotTo(spawnCf + Vector3.new(0, humanoid.HipHeight + root.Size.Y / 2, 0))

	buildBubble(c)

	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "PrendreCommande"
	prompt.ActionText = "Prendre la commande"
	prompt.ObjectText = name
	prompt.MaxActivationDistance = 14
	prompt.RequiresLineOfSight = false
	prompt.HoldDuration = 0
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.Enabled = false
	prompt.Parent = root
	c.prompt = prompt
	table.insert(c.conns, prompt.Triggered:Connect(function(player: Player)
		CustomerService.TakeOrderRequested:Fire(player, c)
	end))
	table.insert(c.conns, humanoid.MoveToFinished:Connect(function()
		onMoveFinished(c)
	end))

	model.Parent = ShopState.RuntimeFolder("Customers")
	pcall(function()
		root:SetNetworkOwner(nil) -- physique gérée par le serveur (déplacement fluide, non manipulable)
	end)
	local animConn = setupAnimations(c, model, humanoid)
	if animConn then
		table.insert(c.conns, animConn)
	end

	table.insert(queue, c)
	refreshQueueSlots()
	updateWaitingCount()
end

local function update(dt: number)
	local phase = ShopState.phase
	if ShopState.owner and phase == "Ouvert" and ShopState.CustomersMayArrive() then
		nextSpawnIn -= dt
		if nextSpawnIn <= 0 then
			if CustomerService.ActiveCount() < CFG.MaxWaiting then
				nextSpawnIn = spawnInterval()
				task.spawn(spawnCustomer)
			else
				nextSpawnIn = 1 -- file pleine : on réessaie bientôt
			end
		end
	end

	if not ShopState.IsServicePhase() then -- Ouvert, Pause (V1.3) ou Fermeture
		return
	end
	for _, c in table.clone(queue) do
		if c.state == "Waiting" or c.state == "Served" then
			local rate = c.state == "Served" and CFG.PatienceWhileServed or 1
			c.patience = math.max(0, c.patience - dt * rate)
			updateBar(c)
			if c.patience <= 0 then
				EconomyService.RecordLost()
				EconomyService.AddReputation(-GameConfig.Reputation.AngryLoss)
				ShopState.Notify(nil, c.name .. " est reparti(e) fâché(e) : trop d'attente.", "warning")
				CustomerService.Leave(c, "angry")
			end
		end
	end
end

function CustomerService.Init()
	local ok, err = pcall(function()
		if not PhysicsService:IsCollisionGroupRegistered(COLLISION_GROUP) then
			PhysicsService:RegisterCollisionGroup(COLLISION_GROUP)
		end
		PhysicsService:CollisionGroupSetCollidable(COLLISION_GROUP, COLLISION_GROUP, false)
	end)
	if not ok then
		warn("[CustomerService] groupe de collision :", err)
	end

	local marker = workspace:FindFirstChild("Map")
	marker = marker and marker:FindFirstChild("Reperes")
	marker = marker and marker:FindFirstChild("Repere_ArriveeClients")
	if marker and marker:IsA("BasePart") then
		exitPosition = marker.Position
	else
		warn("[CustomerService] Repere_ArriveeClients introuvable, position par défaut utilisée")
	end

	ShopState.PhaseChanged:Connect(function(phase: string)
		if phase == "Preparation" then
			table.clear(regularsToday) -- nouveau jour : les habitués peuvent revenir
		end
		if phase == "Ouvert" then
			nextSpawnIn = FIRST_SPAWN_DELAY
		elseif phase ~= "Fermeture" then
			nextSpawnIn = math.huge
		end
		CustomerService.RefreshPrompts()
	end)

	task.spawn(function()
		local last = os.clock()
		while true do
			task.wait(TICK)
			local now = os.clock()
			local dt = now - last
			last = now
			local okUpdate, errUpdate = pcall(update, dt)
			if not okUpdate then
				warn("[CustomerService] update :", errUpdate)
			end
		end
	end)
end

return CustomerService
