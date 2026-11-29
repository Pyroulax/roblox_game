--!strict
-- Outils communs des animations client : tâches annulables (Job), interpolations, recherche
-- tolérante des modèles de la map / des Assets, visuels de repli, écrans (SurfaceGui).
-- Rien ici n'envoie quoi que ce soit au serveur.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)

local Util = {}

-- Plus grande dimension d'un article tenu en main (studs), après HeldScale.
Util.HELD_MAX_DIM = 0.7

----------------------------------------------------------------------------------------------------
-- Job : une animation annulable. Tout ce qui est ajouté (Instance, connexion, fonction) est nettoyé
-- à la fin ou à l'annulation, dans l'ordre inverse.
----------------------------------------------------------------------------------------------------

export type Job = {
	alive: boolean,
	name: string,
	data: { [string]: any },
	add: (self: Job, item: any) -> any,
	remove: (self: Job, item: any) -> (),
	wait: (self: Job, seconds: number) -> boolean,
	tween: (self: Job, duration: number, step: (number) -> (), ease: ((number) -> number)?) -> boolean,
	waitUntil: (self: Job, predicate: () -> boolean, timeout: number) -> boolean,
	cancel: (self: Job) -> (),
}

local JobMethods = {}

function JobMethods.add(self: Job, item: any): any
	local list = (self :: any)._cleanup
	table.insert(list, item)
	return item
end

function JobMethods.remove(self: Job, item: any)
	local list = (self :: any)._cleanup
	local i = table.find(list, item)
	if i then
		table.remove(list, i)
	end
end

function JobMethods.wait(self: Job, seconds: number): boolean
	if not self.alive then
		return false
	end
	task.wait(seconds)
	return self.alive
end

-- Interpolation image par image ; `step(alpha)` reçoit 0..1 (après easing). Renvoie false si annulé.
function JobMethods.tween(self: Job, duration: number, step: (number) -> (), ease: ((number) -> number)?): boolean
	local e = ease or Util.easeInOut
	local t = 0
	while self.alive and t < duration do
		t += RunService.RenderStepped:Wait()
		if not self.alive then
			return false
		end
		step(e(math.min(t / math.max(duration, 1e-3), 1)))
	end
	return self.alive
end

function JobMethods.waitUntil(self: Job, predicate: () -> boolean, timeout: number): boolean
	local t0 = os.clock()
	while self.alive do
		if predicate() then
			return true
		end
		if os.clock() - t0 > timeout then
			return false
		end
		task.wait()
	end
	return false
end

function JobMethods.cancel(self: Job)
	if not self.alive then
		return
	end
	self.alive = false
	local raw: any = self
	local list = raw._cleanup
	raw._cleanup = {}
	for i = #list, 1, -1 do
		local item = list[i]
		local ok, err = pcall(function()
			local t = typeof(item)
			if t == "Instance" then
				item:Destroy()
			elseif t == "RBXScriptConnection" then
				item:Disconnect()
			elseif t == "function" then
				item()
			elseif t == "thread" then
				if coroutine.status(item) ~= "dead" and item ~= coroutine.running() then
					task.cancel(item)
				end
			end
		end)
		if not ok then
			Util.debugWarn("nettoyage", err)
		end
	end
end

local function newJob(name: string): Job
	local job = {
		alive = true,
		name = name,
		data = {},
		_cleanup = {},
	}
	return (setmetatable(job, { __index = JobMethods }) :: any) :: Job
end

-- Emplacements : un seul job par emplacement ; en démarrer un nouveau annule le précédent.
local slots: { [string]: Job } = {}

function Util.run(slot: string, fn: (Job) -> ()): Job
	local old = slots[slot]
	if old then
		old:cancel()
	end
	local job = newJob(slot)
	slots[slot] = job
	task.spawn(function()
		local ok, err = pcall(fn, job)
		if not ok then
			Util.debugWarn(slot, err)
		end
		job:cancel()
		if slots[slot] == job then
			slots[slot] = nil
		end
	end)
	return job
end

function Util.get(slot: string): Job?
	local job = slots[slot]
	if job and job.alive then
		return job
	end
	return nil
end

function Util.cancel(slot: string)
	local job = slots[slot]
	if job then
		slots[slot] = nil
		job:cancel()
	end
end

function Util.cancelAll()
	local all = {}
	for k, job in slots do
		all[k] = job
	end
	table.clear(slots)
	for _, job in all do
		job:cancel()
	end
end

function Util.debugWarn(where: string, err: any)
	if RunService:IsStudio() then
		warn("[Animation] " .. where .. " : " .. tostring(err))
	end
end

----------------------------------------------------------------------------------------------------
-- Maths
----------------------------------------------------------------------------------------------------

function Util.easeInOut(t: number): number
	return t * t * (3 - 2 * t)
end

function Util.easeOut(t: number): number
	return 1 - (1 - t) * (1 - t)
end

function Util.easeIn(t: number): number
	return t * t
end

function Util.linear(t: number): number
	return t
end

-- Onde triangulaire 0 -> 1 -> 0 (un aller-retour par cycle).
function Util.triangle(cycles: number): number
	local f = cycles % 1
	return 1 - math.abs(1 - 2 * f)
end

-- Facteur de lissage exponentiel indépendant du framerate.
function Util.smooth(dt: number, speed: number): number
	return 1 - math.exp(-dt * speed)
end

-- Courbe en cloche entre deux points (pour les objets qui « volent »).
function Util.arc(a: Vector3, b: Vector3, t: number, height: number): Vector3
	return a:Lerp(b, t) + Vector3.new(0, math.sin(t * math.pi) * height, 0)
end

-- Demi-hauteur monde d'une pièce (boîte alignée sur les axes du monde).
function Util.halfHeight(part: BasePart): number
	local cf, s = part.CFrame, part.Size
	return 0.5 * (math.abs(cf.RightVector.Y) * s.X + math.abs(cf.UpVector.Y) * s.Y + math.abs(cf.LookVector.Y) * s.Z)
end

-- Axe monde de la plus petite dimension d'une pièce (ex. axe d'une lame en disque).
function Util.thinAxis(part: BasePart): Vector3
	local s = part.Size
	if s.X <= s.Y and s.X <= s.Z then
		return part.CFrame.RightVector
	elseif s.Y <= s.Z then
		return part.CFrame.UpVector
	end
	return part.CFrame.LookVector
end

function Util.unitAttribute(inst: Instance?, name: string): Vector3?
	if not inst then
		return nil
	end
	local v = inst:GetAttribute(name)
	if typeof(v) == "Vector3" and v.Magnitude > 1e-3 then
		return v.Unit
	end
	return nil
end

function Util.numberAttribute(inst: Instance?, name: string): number?
	if not inst then
		return nil
	end
	local v = inst:GetAttribute(name)
	if type(v) == "number" and v == v then
		return v
	end
	return nil
end

----------------------------------------------------------------------------------------------------
-- Recherche dans la map
----------------------------------------------------------------------------------------------------

function Util.boutique(): Instance?
	local map = workspace:FindFirstChild("Map")
	local shop = map and map:FindFirstChild("LEpiSeRit")
	return shop and shop:FindFirstChild("Boutique")
end

function Util.findClass(root: Instance?, name: string, className: string): Instance?
	if not root then
		return nil
	end
	for _, d in root:GetDescendants() do
		if d.Name == name and d:IsA(className) then
			return d
		end
	end
	return nil
end

-- Pièces d'un élément : la pièce elle-même, ou toutes les BasePart d'un Model/Folder.
function Util.partsOf(inst: Instance?): { BasePart }
	local out: { BasePart } = {}
	if not inst then
		return out
	end
	if inst:IsA("BasePart") then
		table.insert(out, inst)
	end
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(out, d)
		end
	end
	return out
end

-- Première pièce (ou modèle) dont le nom vérifie `match`.
function Util.findByName(root: Instance?, match: (string) -> boolean): Instance?
	if not root then
		return nil
	end
	for _, d in root:GetDescendants() do
		if (d:IsA("BasePart") or d:IsA("Model")) and match(d.Name) then
			return d
		end
	end
	return nil
end

function Util.largestPart(parts: { BasePart }): BasePart?
	local best: BasePart? = nil
	local bestVol = -1
	for _, p in parts do
		local v = p.Size.X * p.Size.Y * p.Size.Z
		if v > bestVol then
			best, bestVol = p, v
		end
	end
	return best
end

function Util.centerOf(parts: { BasePart }): Vector3?
	if #parts == 0 then
		return nil
	end
	local sum = Vector3.zero
	for _, p in parts do
		sum += p.Position
	end
	return sum / #parts
end

function Util.runtimeChild(folder: string, name: string): Instance?
	local runtime = workspace:FindFirstChild("Runtime")
	local f = runtime and runtime:FindFirstChild(folder)
	return f and f:FindFirstChild(name)
end

function Util.positionOf(inst: Instance?): Vector3?
	if not inst then
		return nil
	end
	if inst:IsA("BasePart") then
		return inst.Position
	elseif inst:IsA("Attachment") then
		return inst.WorldPosition
	elseif inst:IsA("Model") then
		local ok, cf = pcall(function()
			return (inst :: Model):GetBoundingBox()
		end)
		if ok then
			return (cf :: CFrame).Position
		end
	end
	return nil
end

----------------------------------------------------------------------------------------------------
-- Visuels (clones locaux, ancrés, sans collision ni physique)
----------------------------------------------------------------------------------------------------

export type Visual = {
	model: Model,
	offset: CFrame, -- pivot -> centre de la boîte englobante
	size: Vector3,
}

local function prepare(root: Instance)
	local all = root:GetDescendants()
	table.insert(all, root)
	for _, d in all do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.CastShadow = false
			d.Massless = true
		elseif d:IsA("BaseScript") or d:IsA("ModuleScript") or d:IsA("ProximityPrompt") then
			d:Destroy()
		end
	end
end

local function runtimeVisualsFolder(): Folder
	local f = workspace:FindFirstChild("EpiLocalVisuals")
	if f and f:IsA("Folder") then
		return f
	end
	local nf = Instance.new("Folder")
	nf.Name = "EpiLocalVisuals" -- créé côté client : n'existe que pour le joueur local
	nf.Parent = workspace
	return nf
end

local function measure(model: Model): Visual
	local bbcf, size = model:GetBoundingBox()
	return {
		model = model,
		offset = model:GetPivot():ToObjectSpace(bbcf),
		size = size,
	}
end

-- Encapsule une Instance (Model ou BasePart) dans un Visual prêt à déplacer.
function Util.wrap(inst: Instance, name: string): Visual?
	local model: Model
	if inst:IsA("Model") then
		model = inst
	elseif inst:IsA("BasePart") then
		model = Instance.new("Model")
		inst.Parent = model
		model.PrimaryPart = inst
	else
		return nil
	end
	model.Name = name
	if not model.PrimaryPart then
		model.PrimaryPart = Util.largestPart(Util.partsOf(model))
	end
	if not model.PrimaryPart then
		model:Destroy()
		return nil
	end
	prepare(model)
	model.Parent = runtimeVisualsFolder()
	return measure(model)
end

-- Mise à l'échelle pour que la plus grande dimension vaille au plus `maxDim`.
function Util.fit(v: Visual, maxDim: number, minDim: number?)
	local biggest = math.max(v.size.X, v.size.Y, v.size.Z)
	if biggest <= 1e-3 then
		return
	end
	local factor = 1
	if biggest > maxDim then
		factor = maxDim / biggest
	elseif minDim and biggest < minDim then
		factor = minDim / biggest
	end
	if math.abs(factor - 1) > 1e-3 then
		Util.scale(v, v.model:GetScale() * factor)
	end
end

function Util.scale(v: Visual, scale: number)
	local center = Util.getCenter(v)
	pcall(function()
		v.model:ScaleTo(math.max(scale, 0.01))
	end)
	local m = measure(v.model)
	v.offset, v.size = m.offset, m.size
	Util.setCenter(v, center)
end

function Util.setCenter(v: Visual, cf: CFrame)
	v.model:PivotTo(cf * v.offset:Inverse())
end

function Util.getCenter(v: Visual): CFrame
	return v.model:GetPivot() * v.offset
end

function Util.destroy(v: Visual?)
	if v then
		v.model:Destroy()
	end
end

local function fallbackPart(size: Vector3, color: Color3, shape: Enum.PartType?): Part
	local p = Instance.new("Part")
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	if shape then
		p.Shape = shape
	end
	return p
end

local function assets(folder: string, name: string): Instance?
	local a = ReplicatedStorage:FindFirstChild("Assets")
	local f = a and a:FindFirstChild(folder)
	return f and f:FindFirstChild(name)
end

function Util.productColor(productId: string?): Color3
	local p = productId and Products.Get(productId)
	return if p then p.color else Color3.fromRGB(200, 200, 200)
end

-- Copie d'un produit (Assets.Products.<id>), à l'échelle « tenue en main » (HeldScale).
function Util.productVisual(productId: string): Visual?
	local template = assets("Products", productId)
	local v: Visual? = nil
	local heldScale: number? = nil
	if template and (template:IsA("Model") or template:IsA("BasePart")) then
		heldScale = Util.numberAttribute(template, "HeldScale")
		v = Util.wrap(template:Clone(), "Produit_" .. productId)
	end
	if not v then
		local product = Products.Get(productId)
		local color = Util.productColor(productId)
		local part
		if product and product.category == "Tapenade" then
			part = fallbackPart(Vector3.new(0.7, 0.55, 0.55), color, Enum.PartType.Cylinder)
			part.CFrame = CFrame.Angles(0, 0, math.pi / 2)
		elseif product and product.category == "Fromage" then
			part = fallbackPart(Vector3.new(0.7, 0.45, 0.7), color, Enum.PartType.Cylinder)
			part.CFrame = CFrame.Angles(0, 0, math.pi / 2)
		else
			part = fallbackPart(Vector3.new(0.8, 0.45, 0.55), color)
		end
		v = Util.wrap(part, "Produit_" .. productId)
		return v
	end
	local vis = v :: Visual
	if heldScale and heldScale > 0 then
		Util.scale(vis, vis.model:GetScale() * heldScale)
	end
	Util.fit(vis, Util.HELD_MAX_DIM)
	return vis
end

-- Paquet de papier boucher (Assets.Props.PapierBoucher), repli : paquet beige + bande couleur produit.
function Util.packetVisual(productId: string?): Visual?
	local template = assets("Props", "PapierBoucher")
	if template and (template:IsA("Model") or template:IsA("BasePart")) then
		local v = Util.wrap(template:Clone(), "Paquet")
		if v then
			Util.fit(v, Util.HELD_MAX_DIM, 0.4)
			return v
		end
	end
	local model = Instance.new("Model")
	local body = fallbackPart(Vector3.new(0.75, 0.18, 0.5), Color3.fromRGB(236, 226, 204))
	body.Name = "Papier"
	body.Parent = model
	local band = fallbackPart(Vector3.new(0.12, 0.19, 0.51), Util.productColor(productId))
	band.Name = "Bande"
	band.Parent = model
	model.PrimaryPart = body
	return Util.wrap(model, "Paquet")
end

-- Feuille de papier posée sous les tranches.
function Util.sheetVisual(): Visual?
	return Util.wrap(fallbackPart(Vector3.new(1.05, 0.02, 1.05), Color3.fromRGB(240, 234, 220)), "Feuille")
end

-- Une tranche (Assets.Props.Tranche colorée), repli : disque fin.
function Util.sliceVisual(productId: string?): Visual?
	local color = Util.productColor(productId)
	local template = assets("Props", "Tranche")
	if template and (template:IsA("BasePart") or template:IsA("Model")) then
		local clone = template:Clone()
		for _, p in Util.partsOf(clone) do
			p.Color = color
			if p:IsA("MeshPart") then
				p.TextureID = ""
			end
		end
		local v = Util.wrap(clone, "Tranche")
		if v then
			return v
		end
	end
	local disc = fallbackPart(Vector3.new(0.04, 0.9, 0.9), color, Enum.PartType.Cylinder)
	disc.CFrame = CFrame.Angles(0, 0, math.pi / 2) -- disque à plat
	return Util.wrap(disc, "Tranche")
end

function Util.cardVisual(): Visual?
	local template = assets("Props", "CarteBancaire")
	if template and (template:IsA("BasePart") or template:IsA("Model")) then
		local v = Util.wrap(template:Clone(), "Carte")
		if v then
			Util.fit(v, 0.6, 0.35)
			return v
		end
	end
	local card = fallbackPart(Vector3.new(0.54, 0.02, 0.34), Color3.fromRGB(40, 70, 150))
	local chip = fallbackPart(Vector3.new(0.09, 0.025, 0.07), Color3.fromRGB(214, 180, 90))
	chip.CFrame = CFrame.new(-0.15, 0, 0)
	local model = Instance.new("Model")
	card.Parent = model
	chip.Parent = model
	model.PrimaryPart = card
	return Util.wrap(model, "Carte")
end

----------------------------------------------------------------------------------------------------
-- Écrans (balance, TPE)
----------------------------------------------------------------------------------------------------

export type Screen = {
	set: (text: string, color: Color3?) -> (),
	restore: () -> (),
}

-- Écran d'un modèle : `Ecran.Affichage.Texte` si présent ; sinon SurfaceGui local temporaire
-- (dans le PlayerGui, Adornee = pièce écran) qui disparaît à `restore`.
function Util.screen(root: Instance?): Screen?
	if not root then
		return nil
	end
	local label: TextLabel? = nil
	for _, d in root:GetDescendants() do
		if d.Name == "Texte" and d:IsA("TextLabel") and d:FindFirstAncestorWhichIsA("SurfaceGui") then
			label = d
			break
		end
	end
	if label then
		local l = label :: TextLabel
		local origText, origColor = l.Text, l.TextColor3
		return {
			set = function(text: string, color: Color3?)
				l.Text = text
				if color then
					l.TextColor3 = color
				end
			end,
			restore = function()
				l.Text = origText
				l.TextColor3 = origColor
			end,
		}
	end

	local part = Util.findByName(root, function(n)
		return n == "Ecran" or n:find("Ecran") ~= nil
	end)
	if part and part:IsA("Model") then
		part = Util.largestPart(Util.partsOf(part))
	end
	if not part or not part:IsA("BasePart") then
		return nil
	end
	local screenPart = part :: BasePart
	local localPlayer = Players.LocalPlayer
	local playerGui = localPlayer and localPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return nil
	end
	-- Face la plus tournée vers la caméra.
	local cam = workspace.CurrentCamera
	local toCam = if cam then (cam.CFrame.Position - screenPart.Position) else Vector3.yAxis
	local bestFace, bestDot = Enum.NormalId.Front, -math.huge
	for _, face in Enum.NormalId:GetEnumItems() do
		local n = screenPart.CFrame:VectorToWorldSpace(Vector3.FromNormalId(face :: Enum.NormalId))
		local d = n:Dot(toCam.Unit)
		if d > bestDot then
			bestFace, bestDot = face :: Enum.NormalId, d
		end
	end
	local gui = Instance.new("SurfaceGui")
	gui.Name = "EpiEcranLocal"
	gui.Adornee = screenPart
	gui.Face = bestFace
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 200
	gui.LightInfluence = 0
	gui.ResetOnSpawn = false
	local bg = Instance.new("Frame")
	bg.Size = UDim2.fromScale(1, 1)
	bg.BackgroundColor3 = Color3.fromRGB(18, 26, 20)
	bg.BorderSizePixel = 0
	bg.Parent = gui
	local text = Instance.new("TextLabel")
	text.Name = "Texte"
	text.Size = UDim2.fromScale(0.94, 0.9)
	text.Position = UDim2.fromScale(0.03, 0.05)
	text.BackgroundTransparency = 1
	text.TextScaled = true
	text.Font = Enum.Font.Code
	text.TextColor3 = Color3.fromRGB(165, 196, 58)
	text.Text = ""
	text.Parent = bg
	gui.Parent = playerGui
	return {
		set = function(t: string, color: Color3?)
			text.Text = t
			if color then
				text.TextColor3 = color
			end
		end,
		restore = function()
			gui:Destroy()
		end,
	}
end

----------------------------------------------------------------------------------------------------
-- Textes
----------------------------------------------------------------------------------------------------

-- Grammes -> « 0,350 kg ». Utilise Format.Weight s'il existe (contrat partagé), sinon format local.
function Util.weightText(grams: number): string
	local f = (Format :: any).Weight
	if type(f) == "function" then
		local ok, s = pcall(f, grams)
		if ok and type(s) == "string" then
			return s
		end
	end
	return (string.format("%.3f", math.max(grams, 0) / 1000):gsub("%.", ",")) .. " kg"
end

function Util.moneyText(amount: number): string
	return Format.Money(amount)
end

-- Fenêtre de mini-jeu ouverte ? true/false ; nil si l'interface est introuvable.
function Util.miniGameGuiOpen(): boolean?
	local localPlayer = Players.LocalPlayer
	local playerGui = localPlayer and localPlayer:FindFirstChildOfClass("PlayerGui")
	local gui = playerGui and playerGui:FindFirstChild("EpiMiniGame")
	if not gui then
		return nil
	end
	local card = gui:FindFirstChild("MiniGame", true)
	if card and card:IsA("GuiObject") then
		return card.Visible
	end
	return nil
end

return Util
