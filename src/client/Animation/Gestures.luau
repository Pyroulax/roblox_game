--!strict
-- Gestes communs : points devant la caméra, vols avec changement d'échelle, prise d'un produit en
-- vitrine (l'exemplaire réel est masqué localement), tenue à deux mains, retour en vitrine,
-- attente du résultat d'un mini-jeu.

local RunService = game:GetService("RunService")

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Stations = require(script.Parent.Stations)
local Held = require(script.Parent.Held)

type Job = Util.Job
type Visual = Util.Visual

local Gestures = {}

local GUI_CLOSED_GRACE = 1.5
local RESULT_TIMEOUT = 120

-- Point de tenue à deux mains, espace caméra.
Gestures.HOLD_LOCAL = Vector3.new(0.02, -0.82, -2.0)

function Gestures.camCF(offset: Vector3, rot: CFrame?): CFrame
	local cam = workspace.CurrentCamera
	local base = if cam then cam.CFrame else CFrame.new()
	return base * CFrame.new(offset) * (rot or CFrame.new())
end

-- Repère « lacet caméra » (horizontal) placé à un point devant la caméra.
function Gestures.camYawCF(offset: Vector3): CFrame
	local cam = workspace.CurrentCamera
	local base = if cam then cam.CFrame else CFrame.new()
	local p = base:PointToWorldSpace(offset)
	return CFrame.new(p) * Util.yawOnly(base)
end

function Gestures.camDir(v: Vector3): Vector3
	local cam = workspace.CurrentCamera
	return if cam then cam.CFrame:VectorToWorldSpace(v) else v
end

-- Vol d'un visuel vers une cible (éventuellement mobile), en cloche, avec échelle optionnelle.
function Gestures.fly(
	job: Job,
	v: Visual,
	toFn: () -> CFrame,
	duration: number,
	height: number,
	ease: ((number) -> number)?,
	scaleTo: number?
): boolean
	local from = Util.getCenter(v)
	local s0 = v.model:GetScale()
	return job:tween(duration, function(a)
		if scaleTo then
			pcall(function()
				v.model:ScaleTo(s0 + (scaleTo - s0) * a)
			end)
			Util.remeasure(v)
		end
		local to = toFn()
		local pos = Util.arc(from.Position, to.Position, a, height)
		Util.setCenter(v, CFrame.new(pos) * from.Rotation:Lerp(to.Rotation, a))
	end, ease or Util.easeInOut)
end

-- Prise « main posée sur le côté d'un objet » (paume vers l'objet, doigts vers l'avant).
function Gestures.sideGrip(side: Arms.Side, getCenter: () -> CFrame, halfWidth: number): () -> CFrame
	return function(): CFrame
		local c = getCenter()
		local right = Gestures.camDir(Vector3.xAxis)
		local look = Gestures.camDir(-Vector3.zAxis)
		local up = Gestures.camDir(Vector3.yAxis)
		local sign = if side == "Right" then 1 else -1
		local pos = c.Position + right * sign * (halfWidth + 0.06) - up * 0.04
		local fingers = (look * 0.85 - up * 0.25 - right * sign * 0.2)
		local palm = -right * sign
		return Arms.grip(pos, fingers, palm)
	end
end

-- Main qui se tend vers un point (paume vers le bas, doigts vers la cible).
function Gestures.reachGrip(side: Arms.Side, getPoint: () -> Vector3): () -> CFrame
	return function(): CFrame
		local cam = workspace.CurrentCamera
		local from = if cam then cam.CFrame.Position else Vector3.zero
		local p = getPoint()
		local dir = p - from
		dir = if dir.Magnitude > 1e-3 then dir.Unit else Gestures.camDir(-Vector3.zAxis)
		local sign = if side == "Right" then 1 else -1
		local right = Gestures.camDir(Vector3.xAxis)
		local palm = -Vector3.yAxis + -right * sign * 0.3
		return Arms.grip(p - dir * 0.12, dir, palm)
	end
end

-- Tient `v` à deux mains devant la caméra (offset en espace caméra). Renvoie la fonction de
-- relâchement. Le visuel suit la caméra tant que la tenue est active.
function Gestures.holdTwoHands(job: Job, v: Visual, offset: Vector3?): () -> ()
	local localOffset = offset or Gestures.HOLD_LOCAL
	local function center(): CFrame
		return Gestures.camYawCF(localOffset) * CFrame.Angles(0, 0, 0)
	end
	local halfW = v.size.X / 2
	Arms.setTarget("Left", "action", Gestures.sideGrip("Left", center, halfW))
	Arms.setTarget("Right", "action", Gestures.sideGrip("Right", center, halfW))
	local conn = RunService.RenderStepped:Connect(function()
		Util.setCenter(v, center())
	end)
	job:add(conn)
	local released = false
	return function()
		if released then
			return
		end
		released = true
		conn:Disconnect()
		Arms.setTarget("Left", "action", nil)
		Arms.setTarget("Right", "action", nil)
	end
end

-- Va chercher un produit entier dans sa vitrine : la main se tend, l'exemplaire réel est masqué,
-- une copie identique vole jusqu'aux deux mains. Renvoie (copie, source) ; la copie est tenue à deux
-- mains (relâcher avec la fonction renvoyée). Le nettoyage du job remet l'exemplaire et détruit la copie.
function Gestures.fetch(job: Job, productId: string, station: string?): (Visual?, Stations.Source?, (() -> ())?)
	local src = Stations.productSource(productId, station)
	local v = Util.productCopy(productId)
	if not v then
		return nil, nil, nil
	end
	local copy = v :: Visual
	job:add(copy.model)
	if src then
		job:add(src.show)
	end
	-- Échelle « en main » : HeldScale puis borne.
	local template = Util.asset("Products", productId)
	local heldScale = Util.numberAttribute(template, "HeldScale") or 1
	local handScale = copy.model:GetScale() * heldScale
	do
		local biggest = math.max(copy.size.X, copy.size.Y, copy.size.Z) * heldScale
		if biggest > Util.HAND_MAX_DIM then
			handScale *= Util.HAND_MAX_DIM / biggest
		elseif biggest < 0.45 then
			handScale *= 0.45 / biggest
		end
	end

	if src then
		local source = src :: Stations.Source
		-- Anticipation : la main recule un peu, puis se tend vers l'exemplaire.
		Arms.setTarget("Right", "action", function()
			return Gestures.camCF(Vector3.new(0.55, -0.55, -0.9)).Position
		end)
		if not job:wait(0.14) then
			return nil, nil, nil
		end
		Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
			return source.position
		end))
		if not job:wait(0.3) then
			return nil, nil, nil
		end
		pcall(function()
			copy.model:ScaleTo(source.scale)
		end)
		Util.remeasure(copy)
		copy.model:PivotTo(source.cframe)
		source.hide()
	else
		Util.setCenter(copy, Gestures.camCF(Vector3.new(0.6, -1.2, -1.2)))
	end

	-- Vol jusqu'aux mains, la main droite accompagne la copie.
	Arms.setTarget("Right", "action", function()
		return Util.getCenter(copy).Position + Gestures.camDir(Vector3.new(0.12, -0.05, 0.05))
	end)
	if
		not Gestures.fly(job, copy, function()
			return Gestures.camYawCF(Gestures.HOLD_LOCAL)
		end, 0.55, 0.35, Util.easeOutCubic, handScale)
	then
		return nil, nil, nil
	end
	local release = Gestures.holdTwoHands(job, copy)
	return copy, src, release
end

-- V1.3 : part de l'article DÉJÀ EN MAIN (choisi en vitrine), amené à deux mains devant soi.
-- Si l'action est annulée avant `done()`, l'article revient dans la main (le serveur considère
-- toujours que le joueur le tient). Repli : prise en vitrine (`fetch`) si rien n'est tenu.
-- Renvoie (visuel, source, relâcher, terminé) ; appeler `done()` dès que l'article a changé de forme
-- (rendu en vitrine, emballé…).
function Gestures.fromHand(job: Job, productId: string): (Visual?, Stations.Source?, (() -> ())?, () -> ())
	local v, src = Held.take(productId)
	if not v then
		local fv, fsrc, frelease = Gestures.fetch(job, productId, nil)
		return fv, fsrc, frelease, function() end
	end
	local visual = v :: Visual
	local source = src :: Stations.Source?
	local finished = false
	job:add(function()
		if finished or not visual.model.Parent then
			return
		end
		-- annulé : l'article retourne dans la main
		Held.add(productId, visual, source)
	end)
	-- Taille « tenu à deux mains » (un peu plus grande que dans une seule main)
	local factor = Util.fitFactor(visual, Util.HAND_MAX_DIM, 0.45)
	Held.setTucked(true)
	Arms.setTarget("Right", "action", function()
		return Util.getCenter(visual).Position + Gestures.camDir(Vector3.new(0.12, -0.05, 0.05))
	end)
	if
		not Gestures.fly(job, visual, function()
			return Gestures.camYawCF(Gestures.HOLD_LOCAL)
		end, 0.35, 0.08, Util.easeOutCubic, visual.model:GetScale() * factor)
	then
		return nil, nil, nil, function() end
	end
	local release = Gestures.holdTwoHands(job, visual)
	return visual, source, release, function()
		finished = true
	end
end

-- Geste de « non » : main levée, index qui balance de gauche à droite.
function Gestures.shakeNo(job: Job, duration: number?)
	local t0 = os.clock()
	Arms.setTarget("Left", "action", function()
		local t = os.clock() - t0
		local sway = math.sin(t * 16) * 0.14
		local p = Gestures.camCF(Vector3.new(-0.35 + sway, -0.35, -1.45)).Position
		local fingers = Gestures.camDir(Vector3.new(sway * 2, 1, -0.1))
		return Arms.grip(p, fingers, Gestures.camDir(Vector3.new(0, 0, -1)))
	end)
	job:wait(duration or 0.7)
	Arms.setTarget("Left", "action", nil)
end

-- Remet un produit dans sa vitrine : vol + réapparition de l'exemplaire, copie détruite.
function Gestures.giveBack(job: Job, v: Visual, src: Stations.Source?)
	if not src then
		Gestures.fly(job, v, function()
			return Gestures.camCF(Vector3.new(0.4, -2, -1))
		end, 0.35, 0.1)
		v.model:Destroy()
		return
	end
	local source = src :: Stations.Source
	Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
		return Util.getCenter(v).Position
	end))
	-- centre final = centre de la boîte de l'exemplaire, orienté comme lui
	local targetCenter = CFrame.new(source.position) * source.cframe.Rotation * v.offset.Rotation
	Gestures.fly(job, v, function()
		return targetCenter
	end, 0.55, 0.45, Util.easeInOut, source.scale)
	Arms.setTarget("Right", "action", nil)
	source.show()
	v.model:Destroy()
end

-- Attend `job.data.result` (rempli par ActionPlayed). false si la fenêtre de mini-jeu s'est
-- fermée sans résultat, si le job est annulé ou au délai maximal.
function Gestures.awaitResult(job: Job): boolean
	local closedSince: number? = nil
	job:waitUntil(function()
		if job.data.result ~= nil or job.data.cancelled == true then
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

-- Un point est-il à portée de main (sinon on évite d'y tendre les bras pour un geste fin) ?
function Gestures.withinReach(p: Vector3, maxDistance: number?): boolean
	local cam = workspace.CurrentCamera
	if not cam then
		return false
	end
	return (p - cam.CFrame.Position).Magnitude <= (maxDistance or 2.6)
end

-- Petit « pop » d'échelle local sur un visuel.
function Gestures.pop(job: Job, v: Visual, amount: number?)
	local s0 = v.model:GetScale()
	local k = amount or 0.12
	job:tween(0.2, function(a)
		local s = s0 * (1 + k * math.sin(a * math.pi))
		Util.scale(v, s)
	end, Util.linear)
	Util.scale(v, s0)
end

return Gestures
