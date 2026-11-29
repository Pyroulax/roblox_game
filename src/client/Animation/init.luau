--!strict
-- Animations de service en première personne (client, joueur local uniquement).
-- Contrat : docs/specs/V1_1_ANIMATIONS.md §3 (ActionPlayed) et §4.
-- Écoute MiniGameStart / ActionPlayed / OrderUpdated / StateChanged ; n'envoie JAMAIS rien au serveur.
-- Point d'entrée : require(script.Animation).Start()
--
-- Emplacements de jobs (un seul actif par emplacement, cf. Util.run) :
--   slice, weigh, pay, deliver, wave, take_<productId>, pop_<n>

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Util = require(script.Util)
local Bob = require(script.Bob)
local Arms = require(script.Arms)
local Held = require(script.Held)
local Stations = require(script.Stations)

type Job = Util.Job
type Visual = Util.Visual

local Animation = {}

local player = Players.LocalPlayer

-- Réglages visuels
local BLADE_SPEED = 26 -- rad/s
local BLADE_ACCEL = 30 -- rad/s²
local CARRIAGE_RATE = 0.7 -- allers-retours du chariot par seconde
local MAX_SLICES = 30
local GRAMS_PER_SLICE = 25
local SLICE_INTERVAL = 0.07
local GUI_CLOSED_GRACE = 1.5 -- s : fenêtre de mini-jeu fermée sans résultat = annulé
local RESULT_TIMEOUT = 120
local SYNC_GRACE = 2.5 -- s : délai avant de recréer un article « terminé » non animé
local PLATE_DEPTH = 0.06

local OK_COLOR = Color3.fromRGB(165, 196, 58)
local ERR_COLOR = Color3.fromRGB(220, 80, 70)

local started = false
local currentPhase: string? = nil
local orderCustomer: string? = nil
local doneSince: { [string]: number } = {}
local popCounter = 0

----------------------------------------------------------------------------------------------------
-- Aides
----------------------------------------------------------------------------------------------------

local function camCF(offset: Vector3): CFrame
	local cam = workspace.CurrentCamera
	if not cam then
		return CFrame.new(offset)
	end
	return cam.CFrame * CFrame.new(offset)
end

local function str(v: any): string?
	return if type(v) == "string" then v else nil
end

local function num(v: any): number?
	return if type(v) == "number" and v == v then v else nil
end

-- Vol d'un visuel vers une cible (éventuellement mobile), en cloche.
local function fly(job: Job, v: Visual, toFn: () -> CFrame, duration: number, height: number): boolean
	local from = Util.getCenter(v)
	return job:tween(duration, function(a)
		local to = toFn()
		local pos = Util.arc(from.Position, to.Position, a, height)
		Util.setCenter(v, CFrame.new(pos) * from.Rotation:Lerp(to.Rotation, a))
	end, Util.easeInOut)
end

local function heldSlot(v: Visual): () -> CFrame
	return function()
		return Held.nextSlotWorld() or Util.getCenter(v)
	end
end

-- Attend le résultat d'un mini-jeu (job.data.result, rempli par ActionPlayed). Renvoie false si la
-- fenêtre de mini-jeu s'est fermée sans résultat, si le job est annulé ou au délai maximal.
local function awaitResult(job: Job): boolean
	local closedSince: number? = nil
	job:waitUntil(function()
		if job.data.result ~= nil then
			return true
		end
		local open = Util.miniGameGuiOpen()
		if open == false then
			closedSince = closedSince or os.clock()
			if os.clock() - (closedSince :: number) > GUI_CLOSED_GRACE then
				return true
			end
		else
			closedSince = nil
		end
		return false
	end, RESULT_TIMEOUT)
	return job.alive and job.data.result ~= nil
end

local function clearAction(side: Arms.Side)
	Arms.setTarget(side, "action", nil)
end

-- « Pop » d'échelle local sur un produit en vitrine, remis exactement ensuite.
local function pop(inst: Instance?)
	if not inst then
		return
	end
	popCounter += 1
	Util.run("pop_" .. popCounter % 8, function(job)
		if inst:IsA("Model") then
			local m = inst :: Model
			local s0 = m:GetScale()
			job:add(function()
				if m.Parent then
					pcall(m.ScaleTo, m, s0)
				end
			end)
			if not job:tween(0.1, function(a)
				m:ScaleTo(s0 * (1 + 0.15 * a))
			end) then
				return
			end
			job:tween(0.16, function(a)
				m:ScaleTo(s0 * (1.15 - 0.15 * a))
			end)
		elseif inst:IsA("BasePart") then
			local p = inst :: BasePart
			local size0, cf0 = p.Size, p.CFrame
			job:add(function()
				if p.Parent then
					p.Size = size0
					p.CFrame = cf0
				end
			end)
			if not job:tween(0.1, function(a)
				p.Size = size0 * (1 + 0.15 * a)
				p.CFrame = cf0
			end) then
				return
			end
			job:tween(0.16, function(a)
				p.Size = size0 * (1.15 - 0.15 * a)
				p.CFrame = cf0
			end)
		end
	end)
end

----------------------------------------------------------------------------------------------------
-- Trancher
----------------------------------------------------------------------------------------------------

-- Tranches qui tombent sur une feuille, puis paquet qui vient en main.
local function slicesAndPacket(job: Job, productId: string, qty: number?, slicer: Stations.Slicer?)
	local outlet = if slicer then slicer.outlet() else CFrame.new(camCF(Vector3.new(0.2, -1.1, -2.4)).Position)
	local folder = Instance.new("Folder")
	folder.Name = "EpiTranches"
	folder.Parent = workspace
	job:add(folder)

	local sheet = Util.sheetVisual()
	if sheet then
		sheet.model.Parent = folder
		Util.setCenter(sheet, outlet)
	end
	local base = outlet.Position + Vector3.new(0, 0.02, 0)
	local count = math.clamp(math.floor((qty or 150) / GRAMS_PER_SLICE + 0.5), 3, MAX_SLICES)
	local slices: { Visual } = {}
	for i = 1, count do
		if not job.alive then
			return
		end
		local s = Util.sliceVisual(productId)
		if s then
			s.model.Parent = folder
			table.insert(slices, s)
			local rest = CFrame.new(base + Vector3.new((math.random() - 0.5) * 0.12, 0.015 * i, (math.random() - 0.5) * 0.12))
				* CFrame.Angles(0, math.random() * math.pi * 2, 0)
			local start = rest + Vector3.new(0, 0.7, 0)
			Util.setCenter(s, start * CFrame.Angles(math.pi / 2, 0, 0))
			task.spawn(function()
				job:tween(0.22, function(a)
					Util.setCenter(s, start:Lerp(rest, a) * CFrame.Angles(math.pi / 2 * (1 - a), 0, 0))
				end, Util.easeIn)
			end)
		end
		if not job:wait(SLICE_INTERVAL) then
			return
		end
	end
	if not job:wait(0.35) then
		return
	end

	-- Pliage : la pile se resserre et s'aplatit, puis le paquet apparaît.
	local center = base + Vector3.new(0, 0.015 * count / 2, 0)
	local starts = {}
	for i, s in slices do
		starts[i] = Util.getCenter(s)
	end
	local sheetStart = if sheet then Util.getCenter(sheet) else nil
	if not job:tween(0.3, function(a)
		for i, s in slices do
			local c = starts[i]
			Util.setCenter(s, CFrame.new(c.Position:Lerp(center, a)) * c.Rotation)
		end
		if sheet and sheetStart then
			Util.setCenter(sheet, sheetStart * CFrame.Angles(0, a * 0.6, 0))
		end
	end) then
		return
	end
	folder:ClearAllChildren()

	local packet = Util.packetVisual(productId)
	if not packet then
		return
	end
	job:add(packet.model)
	local finalCF = CFrame.new(center + Vector3.new(0, packet.size.Y / 2, 0))
	local fullScale = packet.model:GetScale()
	Util.scale(packet, fullScale * 0.3)
	Util.setCenter(packet, finalCF)
	if not job:tween(0.18, function(a)
		Util.scale(packet, fullScale * (0.3 + 0.7 * a))
		Util.setCenter(packet, finalCF)
	end, Util.easeOut) then
		return
	end
	if not job:wait(0.15) then
		return
	end
	if not fly(job, packet, heldSlot(packet), 0.45, 0.5) then
		return
	end
	job:remove(packet.model)
	Held.add(productId, packet)
end

local function sliceStart(payload: { [string]: any })
	local productId = str(payload.productId)
	Util.run("slice", function(job)
		local slicer = Stations.slicer()
		job:add(function()
			clearAction("Right")
		end)
		local spin, speed, t, offset = 0, 0, 0, 0
		local conn: RBXScriptConnection? = nil
		if slicer then
			job:add(slicer.restore)
			Arms.setTarget("Right", "action", slicer.handle)
			conn = job:add(RunService.RenderStepped:Connect(function(dt: number)
				t += dt
				speed = math.min(speed + BLADE_ACCEL * dt, BLADE_SPEED)
				spin = (spin + speed * dt) % (math.pi * 2)
				offset = Util.triangle(t * CARRIAGE_RATE) * slicer.travel
				slicer.setBlade(spin)
				slicer.setCarriage(offset)
			end))
		end
		if not awaitResult(job) then
			return
		end
		local result = job.data.result
		-- Arrêt : le chariot revient, la lame ralentit, puis retour exact à l'origine.
		if slicer then
			if conn then
				conn:Disconnect()
			end
			local spin0, offset0, speed0 = spin, offset, speed
			job:tween(0.4, function(a)
				slicer.setCarriage(offset0 * (1 - a))
				slicer.setBlade(spin0 + speed0 * 0.4 * (a - a * a / 2))
			end, Util.linear)
			slicer.restore()
		end
		clearAction("Right")
		if result.success == false then
			return
		end
		local pid = str(result.productId) or productId
		if pid then
			slicesAndPacket(job, pid, num(result.qty), slicer)
		end
	end)
end

----------------------------------------------------------------------------------------------------
-- Peser
----------------------------------------------------------------------------------------------------

local function weighStart(payload: { [string]: any })
	local productId = str(payload.productId)
	if not productId then
		return
	end
	local pid = productId :: string
	local targetQty = num(payload.targetQty) or 250
	Util.run("weigh", function(job)
		local scale = Stations.scale()
		if scale then
			job:add(scale.restore)
		end
		job:add(function()
			clearAction("Right")
		end)

		-- L'article : le paquet déjà en main (éventuellement en route depuis la trancheuse), sinon
		-- une copie du produit prise en vitrine.
		if not Held.has(pid) and Util.get("slice") then
			job:waitUntil(function()
				return Held.has(pid) or Util.get("slice") == nil
			end, 5)
		end
		local item = Held.take(pid)
		local fromHeld = item ~= nil
		if not item then
			item = Util.productVisual(pid)
			if item then
				local src = Stations.productSource(pid, nil)
				Util.setCenter(item, if src then CFrame.new(src) else camCF(Vector3.new(0.5, -0.6, -2.5)))
			end
		end
		if not item then
			return
		end
		local v = item :: Visual
		local delivered = false
		job:add(function()
			if delivered then
				return
			end
			if fromHeld and v.model.Parent then
				Held.add(pid, v)
			else
				Util.destroy(v)
			end
		end)

		local function onPlate(): CFrame
			if scale then
				return CFrame.new(scale.pose() + Vector3.new(0, v.size.Y / 2, 0))
			end
			return camCF(Vector3.new(0, -0.9, -2.2))
		end

		-- La main pose l'article sur le plateau.
		Arms.setTarget("Right", "action", function()
			return Util.getCenter(v).Position + Vector3.new(0.1, 0.05, 0)
		end)
		if not fly(job, v, onPlate, 0.5, 0.35) then
			return
		end
		clearAction("Right")
		local follow = job:add(RunService.RenderStepped:Connect(function()
			Util.setCenter(v, onPlate())
		end))
		if scale then
			job:tween(0.2, function(a)
				scale.setDepth(PLATE_DEPTH * a)
			end, Util.easeOut)
		end

		-- Écran : la valeur oscille comme l'aiguille du mini-jeu tant que le résultat n'est pas connu.
		local screen = scale and scale.screen
		local shown = 0
		local cfg = GameConfig.MiniGames
		local maxW = cfg.ScaleMaxFactor * targetQty
		local t0 = os.clock()
		local ticker: RBXScriptConnection? = nil
		if screen then
			local acc = 0
			ticker = job:add(RunService.RenderStepped:Connect(function(dt: number)
				acc += dt
				if acc < 0.08 then
					return
				end
				acc = 0
				shown = Util.triangle((os.clock() - t0) * cfg.ScaleSpeed) * maxW
				screen.set(Util.weightText(shown), OK_COLOR)
			end))
		end

		if not awaitResult(job) then
			return
		end
		local result = job.data.result
		if ticker then
			ticker:Disconnect()
		end
		if result.success == false then
			if screen then
				screen.set("----", ERR_COLOR)
			end
			job:wait(0.7)
			delivered = true
			Util.destroy(v)
			return
		end
		local final = num(result.qty) or targetQty
		if screen then
			local from = shown
			job:tween(0.6, function(a)
				screen.set(Util.weightText(from + (final - from) * a), OK_COLOR)
			end, Util.easeOut)
			screen.set(Util.weightText(final), OK_COLOR)
		end
		if not job:wait(0.7) then
			return
		end
		follow:Disconnect()

		-- Produit pesé non emballé : il devient un paquet de papier boucher.
		local finalVisual = v
		if v.model.Name ~= "Paquet" then
			local packet = Util.packetVisual(pid)
			if packet then
				Util.setCenter(packet, Util.getCenter(v))
				delivered = true
				Util.destroy(v)
				finalVisual = packet
				job:add(packet.model)
			end
		end
		local fv = finalVisual
		if scale then
			task.spawn(function()
				job:tween(0.2, function(a)
					scale.setDepth(PLATE_DEPTH * (1 - a))
				end)
			end)
		end
		if not fly(job, fv, heldSlot(fv), 0.45, 0.45) then
			return
		end
		job:remove(fv.model)
		delivered = true
		Held.add(pid, fv)
	end)
end

----------------------------------------------------------------------------------------------------
-- Prendre
----------------------------------------------------------------------------------------------------

local function take(payload: { [string]: any })
	local productId = str(payload.productId)
	if not productId then
		return
	end
	local pid = productId :: string
	Util.run("take_" .. pid, function(job)
		local srcPos, srcInst = Stations.productSource(pid, str(payload.station))
		local source = srcPos or camCF(Vector3.new(0.5, -0.4, -3)).Position
		job:add(function()
			clearAction("Right")
		end)
		Arms.setTarget("Right", "action", function()
			return source
		end)
		if not job:wait(0.28) then
			return
		end
		pop(srcInst)
		local v = Util.productVisual(pid)
		if not v then
			return
		end
		job:add(v.model)
		Util.setCenter(v, CFrame.new(source))
		local hand = Arms.handPosition("Right")
		clearAction("Right")
		if hand and (hand - source).Magnitude < 3 then
			Util.setCenter(v, CFrame.new(hand))
		end
		if not fly(job, v, heldSlot(v), 0.45, 0.4) then
			return
		end
		job:remove(v.model)
		Held.add(pid, v)
	end)
end

----------------------------------------------------------------------------------------------------
-- Encaisser
----------------------------------------------------------------------------------------------------

local function customerTarget(name: string?): Vector3?
	if not name then
		return nil
	end
	local model = Util.runtimeChild("Customers", name)
	if not model then
		return nil
	end
	local hand = model:FindFirstChild("RightHand") or model:FindFirstChild("HumanoidRootPart")
	return Util.positionOf(hand) or Util.positionOf(model)
end

-- Les articles tenus partent vers le client (le sac persistant est créé par le serveur).
local function deliver(customer: string?)
	local visuals = Held.takeAll()
	if #visuals == 0 then
		return
	end
	Util.run("deliver", function(job)
		for _, v in visuals do
			job:add(v.model)
		end
		local fallback = (camCF(Vector3.new(0, -0.5, -6))).Position
		local remaining = #visuals
		for i, v in visuals do
			task.spawn(function()
				job:wait((i - 1) * 0.12)
				local s0 = v.model:GetScale()
				fly(job, v, function()
					return CFrame.new(customerTarget(customer) or fallback)
				end, 0.6, 0.8)
				if job.alive then
					job:tween(0.12, function(a)
						Util.scale(v, s0 * (1 - 0.9 * a))
					end)
					v.model:Destroy()
				end
				remaining -= 1
			end)
		end
		job:waitUntil(function()
			return remaining <= 0
		end, 4)
	end)
end

local function payStart(payload: { [string]: any })
	local total = num(payload.total) or 0
	Util.run("pay", function(job)
		local tpe = Stations.terminal()
		if tpe then
			job:add(tpe.restore)
			if tpe.screen then
				tpe.screen.set(Util.moneyText(total), OK_COLOR)
			end
		end
		job:add(function()
			clearAction("Right")
		end)
		local card = Util.cardVisual()
		if not card then
			return
		end
		job:add(card.model)

		local function inHand(): CFrame
			return camCF(Vector3.new(0.45, -0.75, -1.45)) * CFrame.Angles(-0.4, 0.2, 0)
		end
		local function aboveSlot(): CFrame
			if tpe then
				return tpe.slot() * CFrame.new(0, card.size.X / 2 + 0.1, 0) * CFrame.Angles(0, 0, math.pi / 2)
			end
			return camCF(Vector3.new(0.2, -0.8, -2))
		end
		local function inSlot(): CFrame
			if tpe then
				return tpe.slot() * CFrame.new(0, card.size.X / 4, 0) * CFrame.Angles(0, 0, math.pi / 2)
			end
			return camCF(Vector3.new(0.2, -0.95, -2))
		end

		-- La carte apparaît en main puis se présente au-dessus de la fente.
		Util.setCenter(card, inHand())
		Arms.setTarget("Right", "action", function()
			return Util.getCenter(card).Position - Vector3.new(0, 0.15, 0)
		end)
		if not job:wait(0.2) then
			return
		end
		if not job:tween(0.55, function(a)
			Util.setCenter(card, inHand():Lerp(aboveSlot(), a))
		end) then
			return
		end
		local hold = job:add(RunService.RenderStepped:Connect(function()
			Util.setCenter(card, aboveSlot())
		end))

		if not awaitResult(job) then
			return
		end
		local result = job.data.result
		hold:Disconnect()
		if result.success == false then
			if tpe and tpe.screen then
				tpe.screen.set("Paiement refusé", ERR_COLOR)
			end
			job:wait(1.2)
			return
		end
		-- Insertion, validation, articles vers le client, retrait de la carte.
		if not job:tween(0.25, function(a)
			Util.setCenter(card, aboveSlot():Lerp(inSlot(), a))
		end) then
			return
		end
		if tpe and tpe.screen then
			tpe.screen.set("Paiement accepté", OK_COLOR)
		end
		deliver(str(result.customer))
		if not job:wait(0.6) then
			return
		end
		job:tween(0.3, function(a)
			Util.setCenter(card, inSlot():Lerp(inHand(), a))
		end)
		card.model:Destroy()
		clearAction("Right")
		job:wait(1)
	end)
end

----------------------------------------------------------------------------------------------------
-- Prise de commande : salut
----------------------------------------------------------------------------------------------------

local function wave()
	Util.run("wave", function(job)
		local t0 = os.clock()
		job:add(function()
			clearAction("Right")
		end)
		Arms.setTarget("Right", "action", function()
			local t = os.clock() - t0
			return camCF(Vector3.new(0.55 + math.sin(t * 11) * 0.18, -0.1, -1.45)).Position
		end)
		job:wait(1.2)
	end)
end

----------------------------------------------------------------------------------------------------
-- Événements
----------------------------------------------------------------------------------------------------

local PREP_SLOTS = { "slice", "weigh", "wave" }

local function cancelPreparation()
	for _, slot in PREP_SLOTS do
		Util.cancel(slot)
	end
	for _, p in Products.List do
		Util.cancel("take_" .. p.id)
	end
	local pay = Util.get("pay")
	if pay and pay.data.result == nil then
		Util.cancel("pay")
	end
end

local function resetAll()
	Util.cancelAll()
	Held.clear()
	Arms.clearLayer("action")
	table.clear(doneSince)
	orderCustomer = nil
end

local function onMiniGameStart(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local kind = payload.kind
	if kind == "slice" then
		sliceStart(payload)
	elseif kind == "weigh" then
		weighStart(payload)
	elseif kind == "pay" then
		payStart(payload)
	end
end

local function onActionPlayed(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local action = payload.action
	if action == "slice" then
		local job = Util.get("slice")
		if job and job.data.result == nil then
			job.data.result = payload
		elseif payload.success ~= false then
			local pid = str(payload.productId)
			if pid then
				Util.run("slice", function(j)
					slicesAndPacket(j, pid :: string, num(payload.qty), Stations.slicer())
				end)
			end
		end
	elseif action == "weigh" then
		local job = Util.get("weigh")
		if job and job.data.result == nil then
			job.data.result = payload
		elseif payload.success ~= false then
			local pid = str(payload.productId)
			if pid and not Held.has(pid) then
				local packet = Util.packetVisual(pid)
				if packet then
					Util.setCenter(packet, camCF(Vector3.new(0, -1.6, -1.6)))
					Held.add(pid, packet)
				end
			end
		end
	elseif action == "take" then
		if payload.success ~= false then
			take(payload)
		end
	elseif action == "pay" then
		local job = Util.get("pay")
		if job and job.data.result == nil then
			job.data.result = payload
		elseif payload.success ~= false then
			deliver(str(payload.customer))
		end
	elseif action == "orderTaken" then
		wave()
	end
	-- customerLeft : rien côté joueur (réactions du client gérées par le serveur).
end

local function busy(): boolean
	if Util.get("slice") or Util.get("weigh") then
		return true
	end
	for _, p in Products.List do
		if Util.get("take_" .. p.id) then
			return true
		end
	end
	return false
end

-- Synchronise les articles tenus avec la commande (filet de sécurité si une animation a été manquée).
local function onOrderUpdated(order: any)
	if type(order) ~= "table" then
		cancelPreparation()
		Held.clear()
		Arms.clearLayer("action")
		table.clear(doneSince)
		orderCustomer = nil
		return
	end
	local customer = str(order.customerName)
	if customer ~= orderCustomer then
		table.clear(doneSince)
		orderCustomer = customer
	end
	local inOrder: { [string]: boolean } = {}
	local items = if type(order.items) == "table" then order.items else {}
	local now = os.clock()
	for _, line in items do
		if type(line) ~= "table" then
			continue
		end
		local pid = str(line.productId)
		if not pid then
			continue
		end
		local id = pid :: string
		if line.failed == true then
			Held.remove(id)
			doneSince[id] = nil
			continue
		end
		inOrder[id] = true
		if line.done == true then
			doneSince[id] = doneSince[id] or now
			if not Held.has(id) and now - doneSince[id] > SYNC_GRACE and not busy() then
				local product = Products.Get(id)
				local v = if product and product.unit == "kg" then Util.packetVisual(id) else Util.productVisual(id)
				if v then
					Util.setCenter(v, camCF(Vector3.new(0, -1.6, -1.6)))
					Held.add(id, v)
				end
			end
		end
	end
	for _, id in Held.productIds() do
		if not inOrder[id] then
			Held.remove(id)
		end
	end
end

local function onStateChanged(snapshot: any)
	if type(snapshot) ~= "table" then
		return
	end
	local phase = str(snapshot.phase)
	if phase and phase ~= currentPhase then
		currentPhase = phase
		if phase ~= "Ouvert" and phase ~= "Fermeture" then
			resetAll()
		end
	end
end

-- Connexion non bloquante à un RemoteEvent (ne lève jamais d'erreur si le remote n'existe pas encore).
local function waitChild(parent: Instance, name: string): Instance
	local child = parent:FindFirstChild(name)
	while not child do
		parent.ChildAdded:Wait()
		child = parent:FindFirstChild(name)
	end
	return child
end

local function onRemote(name: string, handler: (...any) -> ())
	task.spawn(function()
		local folder = waitChild(ReplicatedStorage, "Remotes")
		local remote = waitChild(folder, name)
		if not remote:IsA("RemoteEvent") then
			return
		end
		(remote :: RemoteEvent).OnClientEvent:Connect(function(...)
			local ok, err = pcall(handler, ...)
			if not ok then
				Util.debugWarn(name, err)
			end
		end)
	end)
end

local function onCharacter(char: Model)
	resetAll()
	player.CameraMode = Enum.CameraMode.LockFirstPerson
	task.spawn(function()
		local ok, err = pcall(Arms.attach, char)
		if not ok then
			Util.debugWarn("personnage", err)
		end
	end)
	local humanoid = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 10)
	if humanoid and humanoid:IsA("Humanoid") then
		humanoid.Died:Connect(resetAll)
	end
end

----------------------------------------------------------------------------------------------------
-- API
----------------------------------------------------------------------------------------------------

function Animation.Start()
	if started then
		return
	end
	started = true
	player.CameraMode = Enum.CameraMode.LockFirstPerson
	Bob.start()
	onRemote("MiniGameStart", onMiniGameStart)
	onRemote("ActionPlayed", onActionPlayed)
	onRemote("OrderUpdated", onOrderUpdated)
	onRemote("StateChanged", onStateChanged)
	player.CharacterAdded:Connect(function(char)
		task.spawn(onCharacter, char)
	end)
	if player.Character then
		task.spawn(onCharacter, player.Character)
	end
end

-- Balancement à la marche (caméra + mains), activé par défaut.
function Animation.SetWalkBob(enabled: boolean)
	Bob.setEnabled(enabled)
end

-- Bras procéduraux en première personne, activés par défaut.
function Animation.SetArmsEnabled(enabled: boolean)
	Arms.setEnabled(enabled)
end

-- Arrête et nettoie toutes les animations en cours (objets de la map remis à l'origine).
function Animation.StopAll()
	resetAll()
end

return Animation
