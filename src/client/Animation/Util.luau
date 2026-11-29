--!strict
-- Outils communs des animations client : tâches annulables (Job), interpolations, recherche
-- tolérante des modèles de la map / des Assets, visuels locaux, masquage local, écrans.
-- Rien ici n'envoie quoi que ce soit au serveur.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)

local Util = {}

-- Plus grande dimension d'un article tenu sur le plateau (studs).
Util.HELD_MAX_DIM = 0.55
-- Plus grande dimension d'un produit entier tenu à deux mains.
Util.HAND_MAX_DIM = 0.8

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
	spawn: (self: Job, fn: () -> ()) -> (),
	cancel: (self: Job) -> (),
}

local JobMethods = {}

function JobMethods.add(self: Job, item: any): any
	local raw: any = self
	table.insert(raw._cleanup, item)
	return item
end

function JobMethods.remove(self: Job, item: any)
	local raw: any = self
	local i = table.find(raw._cleanup, item)
	if i then
		table.remove(raw._cleanup, i)
	end
end

function JobMethods.wait(self: Job, seconds: number): boolean
	if not self.alive then
		return false
	end
	local t0 = os.clock()
	while self.alive and os.clock() - t0 < seconds do
		task.wait()
	end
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

-- Sous-tâche parallèle liée au job (les erreurs sont avalées et signalées en Studio).
function JobMethods.spawn(self: Job, fn: () -> ())
	task.spawn(function()
		if not self.alive then
			return
		end
		local ok, err = pcall(fn)
		if not ok then
			Util.debugWarn(self.name, err)
		end
	end)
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

function Util.activeSlots(): { string }
	local out = {}
	for k, job in slots do
		if job.alive then
			table.insert(out, k)
		end
	end
	return out
end

function Util.debugWarn(where: string, err: any)
	if RunService:IsStudio() then
		warn("[Animation] " .. where .. " : " .. tostring(err))
	end
end

----------------------------------------------------------------------------------------------------
-- Maths et courbes
----------------------------------------------------------------------------------------------------

function Util.easeInOut(t: number): number
	return t * t * (3 - 2 * t)
end

function Util.easeOut(t: number): number
	return 1 - (1 - t) * (1 - t)
end

function Util.easeOutCubic(t: number): number
	local u = 1 - t
	return 1 - u * u * u
end

function Util.easeIn(t: number): number
	return t * t
end

function Util.linear(t: number): number
	return t
end

-- Dépasse légèrement la cible puis revient (petit rebond).
function Util.easeOutBack(t: number): number
	local c1 = 1.70158
	local c3 = c1 + 1
	local u = t - 1
	return 1 + c3 * u * u * u + c1 * u * u
end

-- Onde triangulaire 0 -> 1 -> 0 (un aller-retour par cycle).
function Util.triangle(cycles: number): number
	local f = cycles % 1
	return 1 - math.abs(1 - 2 * f)
end

-- Aller-retour « doux » 0 -> 1 -> 0 (sinusoïde).
function Util.wave(cycles: number): number
	return 0.5 - 0.5 * math.cos(cycles * math.pi * 2)
end

-- Facteur de lissage exponentiel indépendant du framerate.
function Util.smooth(dt: number, speed: number): number
	return 1 - math.exp(-dt * speed)
end

-- Courbe en cloche entre deux points (pour les objets qui « volent »).
function Util.arc(a: Vector3, b: Vector3, t: number, height: number): Vector3
	return a:Lerp(b, t) + Vector3.new(0, math.sin(t * math.pi) * height, 0)
end

-- Demi-étendue monde d'une pièce le long d'une direction unitaire.
function Util.extent(part: BasePart, dir: Vector3): number
	local cf, s = part.CFrame, part.Size
	return 0.5
		* (math.abs(cf.RightVector:Dot(dir)) * s.X + math.abs(cf.UpVector:Dot(dir)) * s.Y + math.abs(
			cf.LookVector:Dot(dir)
		) * s.Z)
end

function Util.halfHeight(part: BasePart): number
	return Util.extent(part, Vector3.yAxis)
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

-- Rotation « horizontale » (lacet seul) d'un CFrame.
function Util.yawOnly(cf: CFrame): CFrame
	local look = cf.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude < 1e-3 then
		flat = Vector3.new(0, 0, -1)
	end
	return CFrame.lookAt(Vector3.zero, flat.Unit)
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

function Util.findPart(root: Instance?, name: string): BasePart?
	local p = Util.findClass(root, name, "BasePart")
	return if p then p :: BasePart else nil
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

-- Masque localement un objet (LocalTransparencyModifier, rien n'est répliqué). Renvoie la
-- fonction qui le réaffiche.
function Util.hideLocal(inst: Instance?): () -> ()
	if not inst then
		return function() end
	end
	local parts = Util.partsOf(inst)
	local guis: { SurfaceGui } = {}
	for _, p in parts do
		p.LocalTransparencyModifier = 1
	end
	for _, d in inst:GetDescendants() do
		if d:IsA("SurfaceGui") and d.Enabled then
			d.Enabled = false
			table.insert(guis, d)
		end
	end
	return function()
		for _, p in parts do
			if p.Parent then
				p.LocalTransparencyModifier = 0
			end
		end
		for _, g in guis do
			if g.Parent then
				g.Enabled = true
			end
		end
	end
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
			d.LocalTransparencyModifier = 0
		elseif d:IsA("BaseScript") or d:IsA("ModuleScript") or d:IsA("ProximityPrompt") then
			d:Destroy()
		end
	end
end

function Util.visualsFolder(): Folder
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
	model.Parent = Util.visualsFolder()
	return measure(model)
end

function Util.remeasure(v: Visual)
	local m = measure(v.model)
	v.offset, v.size = m.offset, m.size
end

-- Facteur d'échelle pour que la plus grande dimension vaille `maxDim` (au plus).
function Util.fitFactor(v: Visual, maxDim: number, minDim: number?): number
	local biggest = math.max(v.size.X, v.size.Y, v.size.Z)
	if biggest <= 1e-3 then
		return 1
	end
	if biggest > maxDim then
		return maxDim / biggest
	elseif minDim and biggest < minDim then
		return minDim / biggest
	end
	return 1
end

function Util.fit(v: Visual, maxDim: number, minDim: number?)
	local factor = Util.fitFactor(v, maxDim, minDim)
	if math.abs(factor - 1) > 1e-3 then
		Util.scale(v, v.model:GetScale() * factor)
	end
end

-- Change l'échelle en gardant le centre de la boîte englobante en place.
function Util.scale(v: Visual, scale: number)
	local center = Util.getCenter(v)
	pcall(function()
		v.model:ScaleTo(math.max(scale, 0.01))
	end)
	Util.remeasure(v)
	Util.setCenter(v, center)
end

function Util.setCenter(v: Visual, cf: CFrame)
	v.model:PivotTo(cf * v.offset:Inverse())
end

function Util.getCenter(v: Visual): CFrame
	return v.model:GetPivot() * v.offset
end

-- Pose le visuel : centre du dessous en `cf` (repère dont Y = vers le haut).
function Util.setBottom(v: Visual, cf: CFrame)
	Util.setCenter(v, cf * CFrame.new(0, v.size.Y / 2, 0))
end

function Util.destroy(v: Visual?)
	if v then
		v.model:Destroy()
	end
end

function Util.setTransparency(v: Visual, t: number)
	for _, p in Util.partsOf(v.model) do
		p.LocalTransparencyModifier = t
	end
end

function Util.part(size: Vector3, color: Color3, props: { [string]: any }?): Part
	local p = Instance.new("Part")
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	if props then
		for k, val in props do
			(p :: any)[k] = val
		end
	end
	return p
end

function Util.asset(folder: string, name: string): Instance?
	local a = ReplicatedStorage:FindFirstChild("Assets")
	local f = a and a:FindFirstChild(folder)
	return f and f:FindFirstChild(name)
end

function Util.productColor(productId: string?): Color3
	local p = productId and Products.Get(productId)
	return if p then p.color else Color3.fromRGB(200, 200, 200)
end

-- Repli d'un produit : forme simple à sa couleur.
local function fallbackProduct(productId: string): Instance
	local product = Products.Get(productId)
	local color = Util.productColor(productId)
	if product and product.category == "Cave" then
		-- bouteille : corps + goulot
		local model = Instance.new("Model")
		local body = Util.part(Vector3.new(0.9, 0.32, 0.32), color, { Shape = Enum.PartType.Cylinder, Name = "Corps" })
		body.CFrame = CFrame.Angles(0, 0, math.pi / 2)
		body.Parent = model
		local neck = Util.part(Vector3.new(0.35, 0.12, 0.12), color, { Shape = Enum.PartType.Cylinder, Name = "Goulot" })
		neck.CFrame = CFrame.new(0, 0.6, 0) * CFrame.Angles(0, 0, math.pi / 2)
		neck.Parent = model
		model.PrimaryPart = body
		return model
	elseif product and product.category == "Epicerie" and product.unit == "piece" and productId ~= "panettone" then
		local jar = Util.part(Vector3.new(0.7, 0.55, 0.55), color, { Shape = Enum.PartType.Cylinder })
		jar.CFrame = CFrame.Angles(0, 0, math.pi / 2)
		return jar
	elseif productId == "panettone" then
		local dome = Util.part(Vector3.new(0.75, 0.7, 0.7), color, { Shape = Enum.PartType.Cylinder })
		dome.CFrame = CFrame.Angles(0, 0, math.pi / 2)
		return dome
	elseif product and product.category == "Fromage" then
		local wheel = Util.part(Vector3.new(0.45, 0.9, 0.9), color, { Shape = Enum.PartType.Cylinder })
		wheel.CFrame = CFrame.Angles(0, 0, math.pi / 2)
		return wheel
	elseif product and product.category == "Charcuterie" then
		local log = Util.part(Vector3.new(1.4, 0.5, 0.5), color, { Shape = Enum.PartType.Cylinder })
		return log
	end
	return Util.part(Vector3.new(0.9, 0.3, 0.65), color)
end

-- Copie locale d'un produit (Assets.Products.<id>) à son échelle d'origine (vitrine).
function Util.productCopy(productId: string): Visual?
	local template = Util.asset("Products", productId)
	if template and (template:IsA("Model") or template:IsA("BasePart")) then
		local v = Util.wrap(template:Clone(), "Produit_" .. productId)
		if v then
			return v
		end
	end
	return Util.wrap(fallbackProduct(productId), "Produit_" .. productId)
end

-- Copie d'un produit à l'échelle « tenue en main » (HeldScale), bornée à `maxDim`.
function Util.productVisual(productId: string, maxDim: number?): Visual?
	local v = Util.productCopy(productId)
	if not v then
		return nil
	end
	local template = Util.asset("Products", productId)
	local heldScale = Util.numberAttribute(template, "HeldScale")
	if heldScale and heldScale > 0 then
		Util.scale(v, v.model:GetScale() * heldScale)
	end
	Util.fit(v, maxDim or Util.HELD_MAX_DIM)
	return v
end

-- Paquet de papier boucher (Assets.Props.PapierBoucher), repli : paquet beige + bande couleur produit.
function Util.packetVisual(productId: string?): Visual?
	local template = Util.asset("Props", "PapierBoucher")
	if template and (template:IsA("Model") or template:IsA("BasePart")) then
		local v = Util.wrap(template:Clone(), "Paquet")
		if v then
			Util.fit(v, Util.HELD_MAX_DIM, 0.4)
			return v
		end
	end
	local model = Instance.new("Model")
	local body = Util.part(Vector3.new(0.55, 0.14, 0.38), Color3.fromRGB(236, 226, 204))
	body.Name = "Papier"
	body.Parent = model
	local band = Util.part(Vector3.new(0.09, 0.15, 0.39), Util.productColor(productId))
	band.Name = "Bande"
	band.Parent = model
	model.PrimaryPart = body
	return Util.wrap(model, "Paquet")
end

-- Une tranche (Assets.Props.Tranche), colorée et dimensionnée (largeur, hauteur de la face coupée).
function Util.sliceVisual(productId: string?, width: number, height: number): Visual?
	local color = Util.productColor(productId)
	local template = Util.asset("Props", "Tranche")
	local part: BasePart
	if template and template:IsA("BasePart") then
		part = template:Clone()
		if part:IsA("MeshPart") then
			part.TextureID = ""
		end
	else
		part = Util.part(Vector3.new(0.9, 0.03, 0.9), color, { Shape = Enum.PartType.Cylinder })
		part.Size = Vector3.new(0.03, 0.9, 0.9)
	end
	part.Color = color
	part.Material = Enum.Material.SmoothPlastic
	-- Disque à plat : on le met à la taille de la face (axe fin = Y si la tranche est un MeshPart à plat).
	if part:IsA("Part") and part.Shape == Enum.PartType.Cylinder then
		part.Size = Vector3.new(0.03, height, width)
		part.CFrame = CFrame.Angles(0, 0, math.pi / 2)
	else
		local s = part.Size
		local thin = math.min(s.X, s.Y, s.Z)
		part.Size = Vector3.new(width, math.max(thin, 0.025), height)
	end
	return Util.wrap(part, "Tranche")
end

function Util.cardVisual(): Visual?
	local template = Util.asset("Props", "CarteBancaire")
	if template and (template:IsA("BasePart") or template:IsA("Model")) then
		local v = Util.wrap(template:Clone(), "Carte")
		if v then
			Util.fit(v, 0.45, 0.3)
			return v
		end
	end
	local card = Util.part(Vector3.new(0.43, 0.02, 0.27), Color3.fromRGB(40, 70, 150))
	local chip = Util.part(Vector3.new(0.07, 0.025, 0.06), Color3.fromRGB(214, 180, 90))
	chip.CFrame = CFrame.new(-0.12, 0, 0)
	local model = Instance.new("Model")
	card.Parent = model
	chip.Parent = model
	model.PrimaryPart = card
	return Util.wrap(model, "Carte")
end

function Util.bagVisual(): Visual?
	local template = Util.asset("Props", "SacKraft")
	if template and (template:IsA("BasePart") or template:IsA("Model")) then
		local v = Util.wrap(template:Clone(), "Sac")
		if v then
			Util.fit(v, 0.75)
			return v
		end
	end
	return Util.wrap(Util.part(Vector3.new(0.45, 0.6, 0.28), Color3.fromRGB(190, 150, 100)), "Sac")
end

----------------------------------------------------------------------------------------------------
-- Écrans (balance, TPE)
----------------------------------------------------------------------------------------------------

export type Screen = {
	set: (text: string, color: Color3?) -> (),
	restore: () -> (),
}

-- Écran d'un modèle : tous les `SurfaceGui (Affichage, AffichageClient…).Texte` du modèle sont
-- pilotés ensemble (côté opérateur et côté client) ; sinon SurfaceGui local temporaire (dans le
-- PlayerGui, Adornee = pièce écran). `restore` remet textes, couleurs et activation d'origine.
function Util.screen(root: Instance?): Screen?
	if not root then
		return nil
	end
	type Entry = { label: TextLabel, gui: SurfaceGui, text: string, color: Color3, enabled: boolean }
	local entries: { Entry } = {}
	for _, d in root:GetDescendants() do
		if d:IsA("SurfaceGui") and d.Name:find("Affichage") then
			local t = d:FindFirstChild("Texte", true)
			if t and t:IsA("TextLabel") then
				table.insert(entries, { label = t, gui = d, text = t.Text, color = t.TextColor3, enabled = d.Enabled })
			end
		end
	end
	if #entries > 0 then
		return {
			set = function(text: string, color: Color3?)
				for _, e in entries do
					e.gui.Enabled = true
					e.label.Text = text
					if color then
						e.label.TextColor3 = color
					end
				end
			end,
			restore = function()
				for _, e in entries do
					e.label.Text = e.text
					e.label.TextColor3 = e.color
					e.gui.Enabled = e.enabled
				end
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
