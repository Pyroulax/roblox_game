--!strict
-- Employés PNJ à missions (spec V1.4 Lot A §5) : remplir la vitrine, ranger la livraison, cuisiner.
-- Ils ne servent jamais les clients. Une mission à la fois + file d'attente (Employees.QueueMax).
-- Déplacements réels (PathfindingService), groupe de collision « Clients », bulle et animation simple.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local PathfindingService = game:GetService("PathfindingService")
local PhysicsService = game:GetService("PhysicsService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Products = require(Shared.Config.Products)
local ShopState = require(script.Parent.ShopState)
local StockService = require(script.Parent.StockService)
local CleanlinessService = require(script.Parent.CleanlinessService)
local CateringService = require(script.Parent.CateringService)

local CFG = GameConfig.Employees

-- Géométrie (relevée dans la map ; repères de la spec V1.4 §5). Points au sol (y = 0.3).
local FLOOR_Y = 0.3
local REST_POINTS = { Vector3.new(19.0, FLOOR_Y, -35.0), Vector3.new(21.6, FLOOR_Y, -35.0) } -- cuisine
local REST_LOOK = Vector3.new(20, 2, -38) -- vers le plan de travail
local COLD_DOOR = Vector3.new(30.0, FLOOR_Y, -33.4) -- devant l'ouverture de la chambre froide (x ≈ 31.2)
local COLD_LOOK = Vector3.new(32.5, 3, -33.4)
local CARTONS_STAND = Vector3.new(28.6, FLOOR_Y, -32.4)
local CARTONS_LOOK = Vector3.new(30, 1, -33)
local KITCHEN_FALLBACK = Vector3.new(16.6, FLOOR_Y, -35.6)
-- V1.5 : centre de la boutique côté personnel (l'allée clients n'est pas atteignable : tonneau fermé, Pathfinding NoPath)
local CLEAN_POINT = Vector3.new(29.0, FLOOR_Y, -26.0)
local OVEN_FALLBACK = Vector3.new(41.95, FLOOR_Y, -26.9)

local COLLISION_GROUP = "Clients" -- même groupe que les clients (ils ne se bloquent pas entre eux)
local PLAYER_GROUP = "Joueurs" -- le joueur traverse les PNJ (employés et clients)
local ARRIVE_DISTANCE = 2.2
local STEP = 0.2 -- s : pas de mise à jour du travail
local SPAWN_RETRY_SECONDS = 5

local SKIN_TONES = { Color3.fromRGB(241, 194, 157), Color3.fromRGB(198, 134, 92), Color3.fromRGB(224, 172, 128) }
local PANTS_COLOR = Color3.fromRGB(40, 41, 48)
local COLOR_BG = Color3.fromHex("1E1F22")
local COLOR_ANIS = Color3.fromHex("A5C43A")
local COLOR_TEXT = Color3.fromRGB(245, 243, 236)

-- Textes de fin de cuisson (pluriels) ; repli : nom du produit.
local COOK_DONE: { [string]: (string, number) -> string } = {
	lasagnes = function(name: string, n: number)
		return name .. " a sorti " .. n .. " lasagnes du four"
	end,
	tiramisu = function(name: string, n: number)
		return name .. " a préparé " .. n .. " tiramisus"
	end,
}

export type Mission = { type: string, productId: string?, recipe: string?, orderId: number?, label: string }

type Job = {
	kind: "mission" | "return",
	cancelled: boolean,
	refund: { id: string, qty: number, expiresDay: number }?,
	cateringId: number?, -- V1.5 : commande traiteur en préparation (remise « à faire » si interruption)
}

type Employee = {
	id: string,
	name: string,
	shirt: Color3,
	index: number,
	model: Model?,
	humanoid: Humanoid?,
	root: BasePart?,
	spawning: boolean,
	status: "idle" | "walking" | "working",
	current: Mission?,
	progress: number,
	queue: { Mission },
	job: Job?,
	working: boolean,
	jointRest: { [Instance]: CFrame },
	nameLabel: TextLabel?,
	missionLabel: TextLabel?,
	barFill: Frame?,
}

local EmployeeService = {}

local employees: { Employee } = {}
local byId: { [string]: Employee } = {}

local PRESENT_PHASES = { Preparation = true, Ouvert = true, Pause = true, Fermeture = true }

-- Niveau, XP, vitesse ------------------------------------------------------------------

local function record(e: Employee): { level: number, xp: number }
	local data = ShopState.data
	if not data then
		return { level = 1, xp = 0 }
	end
	data.employees = data.employees or {}
	local r = data.employees[e.id]
	if type(r) ~= "table" then
		r = { level = 1, xp = 0 }
		data.employees[e.id] = r
	end
	r.level = math.clamp(math.floor(tonumber(r.level) or 1), 1, CFG.MaxLevel)
	r.xp = math.max(0, math.floor(tonumber(r.xp) or 0))
	return r
end

local function speedOf(e: Employee): number
	return CFG.BaseSpeed + (record(e).level - 1) * CFG.SpeedPerLevel
end

local function xpNext(level: number): number
	return level * CFG.XpPerLevel -- XP cumulée à atteindre pour passer au niveau suivant
end

local function missionLabel(m: Mission): string
	if m.type == "refill" then
		local p = m.productId and Products.Get(m.productId)
		return "Vitrine : " .. (if p then p.name else "?")
	elseif m.type == "store" then
		return "Ranger la livraison"
	elseif m.type == "cook" then
		local p = m.recipe and Products.Get(m.recipe)
		return "Cuisiner : " .. (if p then p.name else "?")
	elseif m.type == "clean" then
		return "Nettoyer la boutique"
	elseif m.type == "catering" then
		local o = CateringService.Get(m.orderId)
		return "Traiteur : " .. (if o then o.name else "?")
	end
	return m.type
end

-- Bulle ----------------------------------------------------------------------------------

local function refreshBubble(e: Employee)
	local level = record(e).level
	if e.nameLabel then
		e.nameLabel.Text = e.name .. "  ·  Niv. " .. level
	end
	if e.missionLabel then
		local m = e.current
		e.missionLabel.Text = if m then m.label else (if #e.queue > 0 then "En attente…" else "Disponible")
	end
	if e.barFill then
		e.barFill.Size = UDim2.fromScale(math.clamp(e.progress, 0, 1), 1)
		local back = e.barFill.Parent
		if back and back:IsA("GuiObject") then
			back.Visible = e.current ~= nil
		end
	end
	ShopState.MarkDirty()
end

local function buildBubble(e: Employee, model: Model)
	local head = model:FindFirstChild("Head") :: BasePart?
	local gui = Instance.new("BillboardGui")
	gui.Name = "Bulle"
	gui.Adornee = head
	gui.Size = UDim2.new(4.6, 0, 1.45, 0)
	gui.StudsOffset = Vector3.new(0, 2.3, 0)
	gui.MaxDistance = 60
	gui.LightInfluence = 0
	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundColor3 = COLOR_BG
	frame.BackgroundTransparency = 0.15
	frame.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.15, 0)
	corner.Parent = frame
	local function label(y: number, h: number, color: Color3, bold: boolean): TextLabel
		local l = Instance.new("TextLabel")
		l.BackgroundTransparency = 1
		l.Position = UDim2.fromScale(0.05, y)
		l.Size = UDim2.fromScale(0.9, h)
		l.TextScaled = true
		l.TextColor3 = color
		l.Font = if bold then Enum.Font.GothamBold else Enum.Font.Gotham
		l.Parent = frame
		return l
	end
	e.nameLabel = label(0.06, 0.36, COLOR_ANIS, true)
	e.missionLabel = label(0.42, 0.3, COLOR_TEXT, false)
	local back = Instance.new("Frame")
	back.Name = "Progression"
	back.Position = UDim2.fromScale(0.08, 0.78)
	back.Size = UDim2.fromScale(0.84, 0.12)
	back.BackgroundColor3 = Color3.fromRGB(70, 70, 75)
	back.BorderSizePixel = 0
	back.Parent = frame
	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = COLOR_ANIS
	fill.BorderSizePixel = 0
	fill.Parent = back
	e.barFill = fill
	gui.Parent = model
	refreshBubble(e)
end

-- Animation simple (bras qui bougent) -----------------------------------------------------
-- Les rigs générés utilisent des AnimationConstraint : on anime l'Attachment0 (équivalent de C0).

local function jointTarget(model: Model, partName: string, jointName: string): (Instance?, string?)
	local part = model:FindFirstChild(partName)
	local joint = part and part:FindFirstChild(jointName)
	if joint and joint:IsA("Motor6D") then
		return joint, "C0"
	elseif joint and joint:IsA("AnimationConstraint") and joint.Attachment0 then
		return joint.Attachment0, "CFrame"
	end
	return nil, nil
end

local ARM_JOINTS = { { "RightUpperArm", "RightShoulder", 1 }, { "LeftUpperArm", "LeftShoulder", -1 } }

local function startWorkAnimation(e: Employee)
	local model = e.model
	if not model or e.working then
		return
	end
	e.working = true
	local targets: { { inst: Instance, prop: string, rest: CFrame, sign: number } } = {}
	for _, j in ARM_JOINTS do
		local inst, prop = jointTarget(model, j[1] :: string, j[2] :: string)
		if inst and prop then
			local rest = e.jointRest[inst]
			if not rest then
				rest = (inst :: any)[prop] :: CFrame
				e.jointRest[inst] = rest
			end
			table.insert(targets, { inst = inst, prop = prop, rest = rest, sign = j[3] :: number })
		end
	end
	task.spawn(function()
		local phase = 1
		local info = TweenInfo.new(0.35, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
		while e.working and model.Parent do
			for _, t in targets do
				if t.inst.Parent then
					-- bras tendus vers l'avant, en alternance (geste de rangement / préparation)
					local angle = math.rad(if phase * t.sign > 0 then 70 else 35)
					TweenService:Create(t.inst, info, { [t.prop] = t.rest * CFrame.Angles(angle, 0, 0) }):Play()
				end
			end
			phase = -phase
			task.wait(0.4)
		end
		for _, t in targets do
			if t.inst.Parent then
				TweenService:Create(t.inst, info, { [t.prop] = t.rest }):Play()
			end
		end
	end)
end

local function stopWorkAnimation(e: Employee)
	e.working = false
end

local function setupWalkAnimation(model: Model, humanoid: Humanoid): RBXScriptConnection?
	local animate = model:FindFirstChild("Animate")
	local animator = humanoid:FindFirstChildOfClass("Animator")
	if not animate or not animator then
		return nil
	end
	local function find(folder: string): Animation?
		local f = animate:FindFirstChild(folder)
		return f and f:FindFirstChildOfClass("Animation") or nil
	end
	local walkAnim, idleAnim = find("walk"), find("idle")
	local walkTrack = walkAnim and animator:LoadAnimation(walkAnim) or nil
	local idleTrack = idleAnim and animator:LoadAnimation(idleAnim) or nil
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

-- Points de travail ------------------------------------------------------------------------

local function mapRoot(): Instance?
	local map = workspace:FindFirstChild("Map")
	return map and map:FindFirstChild("LEpiSeRit")
end

local function boxOf(inst: Instance?): (CFrame?, Vector3?)
	if inst and inst:IsA("Model") then
		local ok, cf, size = pcall(function()
			return (inst :: Model):GetBoundingBox()
		end)
		if ok then
			return cf, size
		end
	elseif inst and inst:IsA("BasePart") then
		return inst.CFrame, inst.Size
	end
	return nil, nil
end

-- Devant un meuble dont la face utile regarde +Z (vers la boutique / la cuisine).
local function frontOf(inst: Instance?, fallback: Vector3, margin: number): (Vector3, Vector3)
	local cf, size = boxOf(inst)
	if cf and size then
		local p = cf.Position
		return Vector3.new(p.X, FLOOR_Y, p.Z + size.Z / 2 + margin), p
	end
	return fallback, fallback + Vector3.new(0, 2, -2)
end

local function kitchenPoint(): (Vector3, Vector3)
	local root = mapRoot()
	local cuisine = root and root:FindFirstChild("Cuisine")
	return frontOf(cuisine and cuisine:FindFirstChild("PlanDeTravail"), KITCHEN_FALLBACK, 1.2)
end

local function ovenPoint(): (Vector3, Vector3)
	local root = mapRoot()
	local boutique = root and root:FindFirstChild("Boutique")
	return frontOf(boutique and boutique:FindFirstChild("Four"), OVEN_FALLBACK, 1.6)
end

local function displayPoint(display: string): (Vector3, Vector3)
	local st = (GameConfig.Stations :: any)[display]
	if st then
		return Vector3.new(st.stand.X, FLOOR_Y, st.stand.Z), st.look
	end
	return COLD_DOOR, COLD_LOOK
end

-- Déplacement ----------------------------------------------------------------------------

local function alive(e: Employee, job: Job): boolean
	local h = e.humanoid
	return not job.cancelled and e.job == job and h ~= nil and h.Parent ~= nil and e.model ~= nil and e.model.Parent ~= nil
end

local function flat(a: Vector3, b: Vector3): number
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

-- MoveTo vers un point, attend l'arrivée (ou un délai). false si la tâche est annulée.
local function moveStep(e: Employee, job: Job, target: Vector3): boolean
	local h = e.humanoid :: Humanoid
	local root = e.root :: BasePart
	local done = false
	local conn = h.MoveToFinished:Connect(function()
		done = true
	end)
	h:MoveTo(target)
	local timeout = flat(root.Position, target) / math.max(h.WalkSpeed, 1) + 2
	local t = 0
	while not done and t < timeout do
		if not alive(e, job) then
			conn:Disconnect()
			return false
		end
		t += task.wait(0.1)
	end
	conn:Disconnect()
	return alive(e, job)
end

local function walkTo(e: Employee, job: Job, target: Vector3): boolean
	if not alive(e, job) then
		return false
	end
	local root = e.root :: BasePart
	if flat(root.Position, target) <= ARRIVE_DISTANCE then
		return true
	end
	e.status = "walking"
	refreshBubble(e)
	local path = PathfindingService:CreatePath({ AgentRadius = 1.2, AgentHeight = 5, AgentCanJump = false })
	local ok = pcall(function()
		path:ComputeAsync(root.Position, target)
	end)
	if ok and path.Status == Enum.PathStatus.Success then
		local waypoints = path:GetWaypoints()
		for i = 2, #waypoints do
			if not moveStep(e, job, waypoints[i].Position) then
				return false
			end
		end
	elseif not moveStep(e, job, target) then
		return false
	end
	if not alive(e, job) then
		return false
	end
	if flat(root.Position, target) > ARRIVE_DISTANCE + 1 then
		-- secours : chemin bloqué (joueur, porte...) -> téléportation au point visé
		local h = e.humanoid :: Humanoid
		(e.model :: Model):PivotTo(CFrame.new(target + Vector3.new(0, h.HipHeight + root.Size.Y / 2, 0)))
	end
	return true
end

local function face(e: Employee, look: Vector3)
	local root = e.root
	if root and root.Parent then
		local p = root.Position
		if flat(p, look) > 0.1 then
			root.CFrame = CFrame.lookAt(p, Vector3.new(look.X, p.Y, look.Z))
		end
	end
end

-- Travail : `seconds` (déjà divisées par la vitesse), progression de p0 à p1.
local function work(e: Employee, job: Job, seconds: number, p0: number, p1: number): boolean
	if not alive(e, job) then
		return false
	end
	e.status = "working"
	startWorkAnimation(e)
	local t = 0
	local lastShown = -1
	while t < seconds do
		if not alive(e, job) then
			stopWorkAnimation(e)
			return false
		end
		t += task.wait(STEP)
		e.progress = p0 + (p1 - p0) * math.clamp(t / math.max(seconds, 1e-3), 0, 1)
		if math.abs(e.progress - lastShown) >= 0.03 then
			lastShown = e.progress
			refreshBubble(e)
		end
	end
	stopWorkAnimation(e)
	e.progress = p1
	refreshBubble(e)
	return alive(e, job)
end

-- Missions --------------------------------------------------------------------------------

-- Ressources disponibles au démarrage ? (spec §6)
local function canStart(m: Mission): (boolean, string?)
	if m.type == "refill" then
		return StockService.CanRefill(m.productId :: string)
	elseif m.type == "store" then
		if not ShopState.HasToStore() then
			return false, "Aucun carton à ranger."
		end
		return true, nil
	elseif m.type == "cook" then
		local recipe = Products.Recipes[m.recipe :: string]
		if not recipe then
			return false, "Recette inconnue."
		end
		if ShopState.IngredientTotal(recipe.ingredient) < 1 then
			local ing = Products.IngredientsById[recipe.ingredient]
			return false, "Pas de kit en réserve (" .. (if ing then ing.name else recipe.ingredient) .. ")."
		end
		return true, nil
	elseif m.type == "clean" then
		return true, nil
	elseif m.type == "catering" then
		return CateringService.CanPrepare(m.orderId)
	end
	return false, "Mission inconnue."
end

local function gainXp(e: Employee)
	local r = record(e)
	r.xp += CFG.XpPerMission
	local newLevel = math.min(CFG.MaxLevel, 1 + math.floor(r.xp / CFG.XpPerLevel))
	if newLevel > r.level then
		r.level = newLevel
		ShopState.Notify(nil, e.name .. " passe au niveau " .. newLevel .. " !", "success")
	end
	local h = e.humanoid
	if h and h.Parent then
		h.WalkSpeed = CFG.WalkSpeed * speedOf(e)
	end
end

-- Exécute la mission ; retourne (réussie, texte de fin).
local function perform(e: Employee, job: Job, m: Mission): (boolean, string?)
	local speed = speedOf(e)
	if m.type == "refill" then
		local p = Products.Get(m.productId :: string) :: Products.Product
		local base = CFG.Missions.refill / speed
		if not walkTo(e, job, COLD_DOOR) then
			return false, nil
		end
		face(e, COLD_LOOK)
		if not work(e, job, base * 0.4, 0, 0.4) then
			return false, nil
		end
		local stand, look = displayPoint(p.display)
		if not walkTo(e, job, stand) then
			return false, nil
		end
		face(e, look)
		if not work(e, job, base * 0.6, 0.4, 1) then
			return false, nil
		end
		local moved = StockService.RefillDisplay(p.id)
		if moved <= 0 then
			return false, e.name .. " n'a rien pu mettre en vitrine : " .. p.name .. "."
		end
		return true, e.name .. " a rempli la vitrine : " .. p.name
	elseif m.type == "store" then
		if not walkTo(e, job, CARTONS_STAND) then
			return false, nil
		end
		face(e, CARTONS_LOOK)
		if not work(e, job, CFG.Missions.store / speed, 0, 1) then
			return false, nil
		end
		local n = StockService.StoreDelivery()
		if n <= 0 then
			return false, e.name .. " n'a trouvé aucun carton à ranger."
		end
		return true, e.name .. " a rangé la livraison (" .. n .. " référence" .. (if n > 1 then "s" else "") .. ")"
	elseif m.type == "cook" then
		local recipeId = m.recipe :: string
		local recipe = Products.Recipes[recipeId]
		local expiry = StockService.OldestIngredientExpiry(recipe.ingredient)
		if not expiry or not StockService.ConsumeIngredient(recipe.ingredient, 1) then
			return false, e.name .. " : pas de kit en réserve."
		end
		job.refund = { id = recipe.ingredient, qty = 1, expiresDay = expiry } -- rendu si interruption
		local prep = recipe.prepSeconds / speed
		local cook = recipe.cookSeconds / speed
		local total = math.max(prep + cook, 1e-3)
		local spot, look = kitchenPoint()
		if not walkTo(e, job, spot) then
			return false, nil
		end
		face(e, look)
		if not work(e, job, prep, 0, prep / total) then
			return false, nil
		end
		if cook > 0 then
			local ovenSpot, ovenLook = ovenPoint()
			if not walkTo(e, job, ovenSpot) then
				return false, nil
			end
			face(e, ovenLook)
			if not work(e, job, cook, prep / total, 1) then
				return false, nil
			end
		end
		job.refund = nil
		StockService.AddToReserve(recipeId, recipe.portions)
		local text = COOK_DONE[recipeId]
		local p = Products.Get(recipeId)
		return true, if text then text(e.name, recipe.portions)
			else e.name .. " a préparé " .. recipe.portions .. " × " .. (if p then p.name else recipeId)
	elseif m.type == "clean" then
		-- V1.5 §3 : centre de la boutique, durée Missions.clean, +CleanAmount
		if not walkTo(e, job, CLEAN_POINT) then
			return false, nil
		end
		if not work(e, job, (CFG.Missions :: any).clean / speed, 0, 1) then
			return false, nil
		end
		CleanlinessService.Add((GameConfig :: any).Cleanliness.CleanAmount)
		return true, e.name .. " a nettoyé la boutique (propreté " .. math.floor(CleanlinessService.Get() + 0.5) .. " %)"
	elseif m.type == "catering" then
		-- V1.5 §6 (option a) : vérifié au démarrage, articles retirés de la réserve à la FIN
		local orderId = m.orderId :: number
		CateringService.BeginPrepare(orderId)
		job.cateringId = orderId
		local st = (GameConfig.Stations :: any).Preparation
		local spot = if st then Vector3.new(st.stand.X, FLOOR_Y, st.stand.Z) else COLD_DOOR
		if not walkTo(e, job, spot) then
			return false, nil
		end
		if st then
			face(e, st.look)
		end
		if not work(e, job, (GameConfig :: any).Catering.PrepSeconds / speed, 0, 1) then
			return false, nil
		end
		job.cateringId = nil
		local ok, text = CateringService.FinishPrepare(orderId)
		if not ok then
			return false, e.name .. " : " .. text
		end
		return true, e.name .. " a préparé la commande traiteur : " .. text
	end
	return false, nil
end

local processNext: (Employee) -> ()

local function finishJob(e: Employee, job: Job)
	if job.cateringId then
		local id = job.cateringId
		job.cateringId = nil
		CateringService.AbortPrepare(id)
	end
	if job.refund then
		local r = job.refund
		job.refund = nil
		StockService.RefundIngredient(r.id, r.qty, r.expiresDay)
	end
	stopWorkAnimation(e)
	if e.job == job then
		e.job = nil
	end
end

-- Retour au point de repos (annulé dès qu'une mission démarre).
local function returnToRest(e: Employee)
	if not e.model or e.job then
		return
	end
	local job: Job = { kind = "return", cancelled = false, refund = nil }
	e.job = job
	task.spawn(function()
		local ok = walkTo(e, job, REST_POINTS[e.index] or REST_POINTS[1])
		if ok then
			face(e, REST_LOOK)
		end
		if e.job == job then
			e.job = nil
			e.status = "idle"
			refreshBubble(e)
		end
	end)
end

local function startMission(e: Employee, m: Mission)
	local previous = e.job
	if previous then
		previous.cancelled = true -- retour au repos interrompu
		e.job = nil
	end
	local job: Job = { kind = "mission", cancelled = false, refund = nil }
	e.job = job
	e.current = m
	e.progress = 0
	refreshBubble(e)
	task.spawn(function()
		local okRun, success, text = pcall(perform, e, job, m)
		if not okRun then
			warn("[EmployeeService] mission :", success)
			success, text = false, nil
		end
		local interrupted = job.cancelled
		finishJob(e, job)
		if e.current == m then
			e.current = nil
		end
		if e.current == nil then -- une autre mission a pu démarrer entre-temps (annulation)
			e.progress = 0
			e.status = "idle"
		end
		if success then
			gainXp(e)
			ShopState.Notify(nil, text :: string, "success")
		elseif text and not interrupted then
			ShopState.Notify(nil, text, "warning")
		end
		refreshBubble(e)
		processNext(e)
	end)
end

processNext = function(e: Employee)
	if e.current or not e.model or e.spawning or not PRESENT_PHASES[ShopState.phase] then
		return
	end
	if e.job and e.job.kind == "mission" then
		return
	end
	while #e.queue > 0 do
		local m = table.remove(e.queue, 1) :: Mission
		local ok, reason = canStart(m)
		if ok then
			startMission(e, m)
			return
		end
		ShopState.Notify(nil, e.name .. " : mission annulée (" .. m.label .. "). " .. (reason or ""), "warning")
	end
	refreshBubble(e)
	returnToRest(e)
end

-- Interrompt la mission en cours (sans perte de stock) ; vide la file si demandé.
local function interrupt(e: Employee, clearQueue: boolean)
	if clearQueue then
		table.clear(e.queue)
	end
	local job = e.job
	if job then
		job.cancelled = true
		finishJob(e, job) -- rend un kit éventuel tout de suite
	end
	e.current = nil
	e.progress = 0
	e.status = "idle"
end

-- PNJ ----------------------------------------------------------------------------------------

local function ensureCollisionGroups()
	pcall(function()
		for _, g in { COLLISION_GROUP, PLAYER_GROUP } do
			if not PhysicsService:IsCollisionGroupRegistered(g) then
				PhysicsService:RegisterCollisionGroup(g)
			end
		end
		PhysicsService:CollisionGroupSetCollidable(COLLISION_GROUP, COLLISION_GROUP, false)
		PhysicsService:CollisionGroupSetCollidable(COLLISION_GROUP, PLAYER_GROUP, false)
	end)
end

local function despawn(e: Employee)
	interrupt(e, false)
	local model = e.model
	e.model, e.humanoid, e.root = nil, nil, nil
	e.nameLabel, e.missionLabel, e.barFill = nil, nil, nil
	table.clear(e.jointRest)
	if model then
		model:Destroy()
	end
end

local function spawnEmployee(e: Employee)
	if e.model or e.spawning then
		return
	end
	e.spawning = true
	local desc = Instance.new("HumanoidDescription")
	local skin = SKIN_TONES[(e.index - 1) % #SKIN_TONES + 1]
	desc.HeadColor = skin
	desc.LeftArmColor = skin
	desc.RightArmColor = skin
	desc.TorsoColor = e.shirt
	desc.LeftLegColor = PANTS_COLOR
	desc.RightLegColor = PANTS_COLOR
	local ok, result = pcall(function()
		return Players:CreateHumanoidModelFromDescriptionAsync(desc, Enum.HumanoidRigType.R15)
	end)
	desc:Destroy()
	e.spawning = false
	if not ok or typeof(result) ~= "Instance" then
		warn("[EmployeeService] création du PNJ impossible :", result)
		task.delay(SPAWN_RETRY_SECONDS, function()
			if ShopState.owner and PRESENT_PHASES[ShopState.phase] then
				spawnEmployee(e)
			end
		end)
		return
	end
	local model = result :: Model
	if not ShopState.owner or not PRESENT_PHASES[ShopState.phase] or e.model then
		model:Destroy()
		return
	end
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart")
	if not humanoid or not root or not root:IsA("BasePart") then
		model:Destroy()
		return
	end
	model.Name = "Employe_" .. e.name
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.BreakJointsOnDeath = false
	humanoid:SetStateEnabled(Enum.HumanoidStateType.Dead, false)
	humanoid.WalkSpeed = CFG.WalkSpeed * speedOf(e)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.CollisionGroup = COLLISION_GROUP
			d.Anchored = false
		end
	end
	local rest = REST_POINTS[e.index] or REST_POINTS[1]
	model:PivotTo(CFrame.lookAt(rest, Vector3.new(REST_LOOK.X, rest.Y, REST_LOOK.Z))
		+ Vector3.new(0, humanoid.HipHeight + root.Size.Y / 2, 0))
	e.model, e.humanoid, e.root = model, humanoid, root
	e.status = "idle"
	buildBubble(e, model)
	model.Parent = ShopState.RuntimeFolder("Employees")
	pcall(function()
		root:SetNetworkOwner(nil)
	end)
	local walkConn = setupWalkAnimation(model, humanoid)
	if walkConn then
		model.Destroying:Connect(function()
			walkConn:Disconnect()
		end)
	end
	processNext(e)
end

local function syncPresence()
	local present = ShopState.owner ~= nil and ShopState.data ~= nil and PRESENT_PHASES[ShopState.phase] == true
	for _, e in employees do
		if present then
			if not e.model then
				task.spawn(spawnEmployee, e)
			else
				processNext(e)
			end
		else
			-- Bilan / Faillite / pas de patron : missions interrompues, file vidée (spec §5)
			interrupt(e, true)
			despawn(e)
		end
	end
	ShopState.MarkDirty()
end

-- Joueurs : groupe « Joueurs » qui traverse les PNJ (spec : les employés ne bloquent pas le joueur).
local function setCharacterGroup(character: Model)
	local function apply(d: Instance)
		if d:IsA("BasePart") then
			d.CollisionGroup = PLAYER_GROUP
		end
	end
	for _, d in character:GetDescendants() do
		apply(d)
	end
	character.DescendantAdded:Connect(apply)
end

-- Remotes ----------------------------------------------------------------------------------

-- Remote : AssignMission(employeeId, mission) -> ok, message
function EmployeeService.AssignMission(player: Player, employeeId: any, mission: any): (boolean, string)
	if not ShopState.IsOwner(player) then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if not PRESENT_PHASES[ShopState.phase] then
		return false, "L'équipe ne travaille pas maintenant."
	end
	local e = type(employeeId) == "string" and byId[employeeId] or nil
	if not e then
		return false, "Employé inconnu."
	end
	if type(mission) ~= "table" or type(mission.type) ~= "string" then
		return false, "Mission invalide."
	end
	local m: Mission
	if mission.type == "refill" then
		local id = mission.productId
		if type(id) ~= "string" or #id > 64 or not Products.Get(id) then
			return false, "Produit inconnu."
		end
		m = { type = "refill", productId = id, recipe = nil, label = "" }
	elseif mission.type == "store" then
		m = { type = "store", productId = nil, recipe = nil, label = "" }
	elseif mission.type == "cook" then
		local r = mission.recipe
		if type(r) ~= "string" or #r > 64 or not Products.Recipes[r] then
			return false, "Recette inconnue."
		end
		m = { type = "cook", productId = nil, recipe = r, label = "" }
	elseif mission.type == "clean" then
		m = { type = "clean", productId = nil, recipe = nil, label = "" }
	elseif mission.type == "catering" then
		local id = mission.orderId
		if type(id) ~= "number" or not CateringService.Get(id) then
			return false, "Commande traiteur introuvable."
		end
		-- une même commande ne peut être confiée qu'une fois
		for _, other in employees do
			if other.current and other.current.orderId == id then
				return false, "Cette commande est déjà en préparation."
			end
			for _, q in other.queue do
				if q.orderId == id then
					return false, "Cette commande est déjà confiée à " .. other.name .. "."
				end
			end
		end
		m = { type = "catering", productId = nil, recipe = nil, orderId = id, label = "" }
	else
		return false, "Mission inconnue."
	end
	m.label = missionLabel(m)

	local busy = e.current ~= nil or e.spawning or e.model == nil
	if busy then
		if #e.queue >= CFG.QueueMax then
			return false, e.name .. " a déjà " .. CFG.QueueMax .. " missions en attente."
		end
		table.insert(e.queue, m)
		refreshBubble(e)
		return true, e.name .. " : " .. m.label .. " (en attente, position " .. #e.queue .. ")"
	end
	local ok, reason = canStart(m)
	if not ok then
		return false, reason or "Mission impossible."
	end
	startMission(e, m)
	return true, e.name .. " : " .. m.label
end

-- Remote : CancelMission(employeeId, queueIndex) -> ok, message (0 = mission en cours)
function EmployeeService.CancelMission(player: Player, employeeId: any, queueIndex: any): (boolean, string)
	if not ShopState.IsOwner(player) then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	local e = type(employeeId) == "string" and byId[employeeId] or nil
	if not e then
		return false, "Employé inconnu."
	end
	if type(queueIndex) ~= "number" or queueIndex ~= queueIndex or math.floor(queueIndex) ~= queueIndex then
		return false, "Index invalide."
	end
	if queueIndex == 0 then
		local m = e.current
		if not m then
			return false, e.name .. " n'a pas de mission en cours."
		end
		interrupt(e, false) -- la tâche en cours s'arrête et passe à la suivante
		refreshBubble(e)
		return true, e.name .. " : mission interrompue (" .. m.label .. ")."
	end
	local m = e.queue[queueIndex]
	if not m then
		return false, "Mission introuvable."
	end
	table.remove(e.queue, queueIndex)
	refreshBubble(e)
	return true, e.name .. " : mission retirée (" .. m.label .. ")."
end

-- Snapshot (spec §6) ------------------------------------------------------------------------

local function missionView(m: Mission): { [string]: any }
	return { type = m.type, productId = m.productId, recipe = m.recipe, orderId = m.orderId, label = m.label }
end

function EmployeeService.Snapshot(): { any }
	local list = {}
	for _, e in employees do
		local r = record(e)
		local queue = {}
		for _, m in e.queue do
			table.insert(queue, missionView(m))
		end
		table.insert(list, {
			id = e.id,
			name = e.name,
			level = r.level,
			xp = r.xp,
			xpNext = if r.level >= CFG.MaxLevel then r.xp else xpNext(r.level),
			speed = ShopState.Round(speedOf(e), 2),
			status = e.status,
			mission = if e.current then missionView(e.current) else nil,
			progress = ShopState.Round(e.progress, 3),
			queue = queue,
		})
	end
	return list
end

-- Init ----------------------------------------------------------------------------------------

function EmployeeService.Init()
	ensureCollisionGroups()
	for i, entry in CFG.Roster do
		local e: Employee = {
			id = entry.id,
			name = entry.name,
			shirt = entry.shirt,
			index = i,
			model = nil,
			humanoid = nil,
			root = nil,
			spawning = false,
			status = "idle",
			current = nil,
			progress = 0,
			queue = {},
			job = nil,
			working = false,
			jointRest = {},
			nameLabel = nil,
			missionLabel = nil,
			barFill = nil,
		}
		table.insert(employees, e)
		byId[e.id] = e
	end
	ShopState.EmployeesSnapshot = EmployeeService.Snapshot

	ShopState.PhaseChanged:Connect(syncPresence)
	ShopState.OwnerChanged:Connect(function()
		for _, e in employees do
			interrupt(e, true)
			despawn(e)
		end
		syncPresence()
	end)
	ShopState.DataReplaced:Connect(function()
		for _, e in employees do
			local h = e.humanoid
			if h and h.Parent then
				h.WalkSpeed = CFG.WalkSpeed * speedOf(e)
			end
			if e.model then
				refreshBubble(e)
			end
		end
	end)

	local function onPlayer(player: Player)
		if player.Character then
			setCharacterGroup(player.Character)
		end
		player.CharacterAdded:Connect(setCharacterGroup)
	end
	Players.PlayerAdded:Connect(onPlayer)
	for _, p in Players:GetPlayers() do
		onPlayer(p)
	end

	syncPresence()
end

return EmployeeService
