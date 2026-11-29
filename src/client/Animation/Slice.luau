--!strict
-- TRANCHER (MiniGameStart slice -> ActionPlayed slice)
--  1. le produit entier déjà en main (choisi en vitrine, V1.3) est pris à deux mains ;
--  2. tenu à deux mains, il est posé sur le chariot contre la butée ; la main gauche pose une feuille
--     de papier boucher sur le plan de travail, côté opérateur ;
--  3. pendant le mini-jeu : la main droite pousse la poignée, le chariot fait des allers-retours avec
--     le produit, la lame tourne ; à chaque passage une tranche se détache au bord de la lame, la main
--     gauche la recueille et la pose sur la feuille (pile légèrement décalée) ; le produit raccourcit ;
--  4. au résultat : dernières tranches, le produit retourne en vitrine, la feuille se plie (rabats)
--     et devient un paquet qui revient dans la main.

local RunService = game:GetService("RunService")

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Held = require(script.Parent.Held)
local Stations = require(script.Parent.Stations)
local Gestures = require(script.Parent.Gestures)
local Paper = require(script.Parent.Paper)
local Placement = require(script.Parent.Placement)

type Job = Util.Job
type Visual = Util.Visual

local Slice = {}

local BLADE_SPEED = 24 -- rad/s
local BLADE_ACCEL = 28
local RATE_PLAY = 0.55 -- allers-retours du chariot par seconde pendant le mini-jeu
local RATE_FINISH = 1.1
local MAX_SLICES_PLAY = 6
local MAX_SLICES = 8
local GRAMS_PER_SLICE = 50
local SHRINK_PER_SLICE = 0.985
local SHEET_W, SHEET_D = 1.1, 0.85

local function setPartSize(v: Visual, width: number, height: number)
	local part = v.model.PrimaryPart
	if not part then
		return
	end
	local center = Util.getCenter(v)
	if part:IsA("Part") and part.Shape == Enum.PartType.Cylinder then
		part.Size = Vector3.new(part.Size.X, height, width)
	else
		part.Size = Vector3.new(width, part.Size.Y, height)
	end
	Util.remeasure(v)
	Util.setCenter(v, center)
end

-- Placement du produit sur le chariot.
type Placement = {
	yaw: CFrame,
	baseScale: number,
	dims: Vector3, -- (longueur le long du chariot, hauteur, profondeur) à baseScale
	ratio: number,
}

-- Le grand axe horizontal du produit est orienté vers la lame (on coupe en travers) : la face coupée
-- est la section (largeur le long du chariot × hauteur).
local function computePlacement(v: Visual, slicer: Stations.Slicer): Placement
	local s = v.size
	local yaw = CFrame.new()
	local W, L = s.X, s.Z
	if s.X > s.Z then
		yaw = CFrame.Angles(0, math.pi / 2, 0)
		W, L = s.Z, s.X
	end
	local H = s.Y
	local room = slicer.productRoom
	local f = math.min(room.X * 0.92 / W, room.Y / H, room.Z / L, 1.8)
	return {
		yaw = yaw,
		baseScale = v.model:GetScale() * f,
		dims = Vector3.new(W * f, H * f, L * f),
		ratio = 1,
	}
end

local function placedCF(p: Placement, v: Visual, slicer: Stations.Slicer): CFrame
	local d = p.dims * p.ratio
	return slicer.productFrame() * CFrame.new(-d.X / 2, d.Y / 2, d.Z / 2) * p.yaw * v.offset.Rotation
end

local function run(job: Job, productId: string)
	Util.cancel("greet")
	local token = Placement.lock("Trancheuse")
	Held.setTucked(true)
	job:add(function()
		Held.setTucked(false)
		Arms.setTarget("Left", "action", nil)
		Arms.setTarget("Right", "action", nil)
		Placement.release(token)
	end)

	local slicer = Stations.slicer()
	if slicer then
		job:add(slicer.restore)
	end

	-- 1. Produit entier : celui déjà en main (choisi en vitrine), amené à deux mains
	local product, src, release, done = Gestures.fromHand(job, productId)
	if not product or not release then
		return
	end
	local v = product :: Visual
	if not job:wait(0.2) then
		return
	end

	if not slicer then
		-- Repli sans trancheuse : on garde le produit en main jusqu'au résultat.
		if not Gestures.awaitResult(job) then
			return
		end
		release()
		done()
		Gestures.giveBack(job, v, src)
		local packet = Util.packetVisual(productId)
		if packet then
			Util.setCenter(packet, Gestures.camCF(Vector3.new(0, -1.1, -1.5)))
			Held.add(productId, packet)
		end
		return
	end
	local sl = slicer :: Stations.Slicer

	-- 2. Pose sur le chariot (les deux mains accompagnent), puis la feuille.
	local placement = computePlacement(v, sl)
	release()
	local halfW = placement.dims.X / 2
	local function productCenter(): CFrame
		return Util.getCenter(v)
	end
	Arms.setTarget("Left", "action", Gestures.sideGrip("Left", productCenter, halfW))
	Arms.setTarget("Right", "action", Gestures.sideGrip("Right", productCenter, halfW))
	if
		not Gestures.fly(job, v, function()
			return placedCF(placement, v, sl)
		end, 0.6, 0.25, Util.easeInOut, placement.baseScale)
	then
		return
	end
	pcall(function()
		v.model:ScaleTo(placement.baseScale)
	end)
	Util.remeasure(v)
	Util.setCenter(v, placedCF(placement, v, sl))
	-- petit tassement contre la butée
	job:tween(0.12, function(a)
		local cf = placedCF(placement, v, sl)
		Util.setCenter(v, cf * CFrame.new(0, 0.03 * math.sin(a * math.pi), 0))
	end, Util.linear)

	-- Le produit suit le chariot jusqu'à la fin.
	job:add(RunService.RenderStepped:Connect(function()
		if v.model.Parent then
			Util.setCenter(v, placedCF(placement, v, sl))
		end
	end))

	-- Feuille posée par la main gauche
	local sheetSpot = sl.sheetSpot()
	local sheet = Paper.new(SHEET_W, SHEET_D, Gestures.camYawCF(Vector3.new(-0.5, -0.9, -1.3)))
	job:add(sheet.model)
	Arms.setTarget("Right", "action", Gestures.reachGrip("Right", sl.handle))
	Arms.setTarget("Left", "action", Gestures.reachGrip("Left", function()
		return sheet.getCFrame().Position + Vector3.new(0, 0.05, 0)
	end))
	do
		local from = sheet.getCFrame()
		if not job:tween(0.45, function(a)
			local p = Util.arc(from.Position, sheetSpot.Position, a, 0.25)
			sheet.setCFrame(CFrame.new(p) * from.Rotation:Lerp(sheetSpot.Rotation, a))
		end, Util.easeInOut) then
			return
		end
		sheet.setCFrame(sheetSpot)
	end
	-- main gauche prête à recueillir les tranches, au-dessus de la feuille
	local function leftIdle(): CFrame
		local cam = workspace.CurrentCamera
		local p = sheetSpot.Position + Vector3.new(0, 0.35, 0)
		local from = if cam then cam.CFrame.Position else p
		local dir = (p - from).Unit
		return Arms.grip(p, dir, -Vector3.yAxis)
	end
	Arms.setTarget("Left", "action", leftIdle)

	-- 3. Coupe pendant le mini-jeu
	local slices: { Visual } = {}
	local sliceFolder = Instance.new("Folder")
	sliceFolder.Name = "EpiTranches"
	sliceFolder.Parent = Util.visualsFolder()
	job:add(sliceFolder)
	local inFlight = 0
	local catching = 0

	local function stackCF(i: number): CFrame
		local x = -0.12 + (i - 1) * 0.04
		local z = (if i % 2 == 0 then 1 else -1) * 0.035
		local yaw = CFrame.Angles(0, (math.noise(i * 1.7, 0.3) * 0.6), 0)
		return sheetSpot * CFrame.new(x, 0.02 + (i - 1) * 0.008, z) * yaw
	end

	local function spawnSlice()
		if #slices >= MAX_SLICES then
			return
		end
		local d = placement.dims * placement.ratio
		local w, h = d.X * 0.95, d.Y * 0.95
		local s = Util.sliceVisual(productId, w, h)
		if not s then
			return
		end
		local sv = s :: Visual
		sv.model.Parent = sliceFolder
		table.insert(slices, sv)
		local index = #slices
		-- le produit raccourcit un peu
		placement.ratio *= SHRINK_PER_SLICE
		pcall(function()
			v.model:ScaleTo(placement.baseScale * placement.ratio)
		end)
		Util.remeasure(v)

		-- Tranche verticale contre la lame, au bord côté opérateur
		local u, n = sl.axis, sl.normal
		local startRot = CFrame.fromMatrix(Vector3.zero, u, n, u:Cross(n))
		local start = CFrame.new(sl.bladeEdge()) * startRot
		Util.setCenter(sv, start)
		inFlight += 1
		job:spawn(function()
			-- se détache (petit glissement), puis la main gauche la porte jusqu'à la feuille
			local peel = start * CFrame.new(0, 0.04, 0)
			job:tween(0.12, function(a)
				Util.setCenter(sv, start:Lerp(peel, a))
			end, Util.easeOut)
			catching += 1
			local token = catching
			Arms.setTarget("Left", "action", Gestures.reachGrip("Left", function()
				return Util.getCenter(sv).Position + Vector3.new(0, 0.06, 0)
			end))
			local target = stackCF(index)
			local w2 = math.min(w, SHEET_W * 0.5 - 0.04)
			local h2 = math.min(h, SHEET_D * 0.5 - 0.04)
			local from = Util.getCenter(sv)
			job:tween(0.5, function(a)
				setPartSize(sv, w + (w2 - w) * a, h + (h2 - h) * a)
				local p = Util.arc(from.Position, target.Position, a, 0.3)
				Util.setCenter(sv, CFrame.new(p) * from.Rotation:Lerp(target.Rotation, Util.easeInOut(a)))
			end, Util.easeInOut)
			Util.setCenter(sv, target)
			inFlight -= 1
			if catching == token and job.alive then
				Arms.setTarget("Left", "action", leftIdle)
			end
		end)
	end

	local spin, speed, t = 0, 0, 0
	local rate = RATE_PLAY
	local lastPhase = 0
	local allowSlices = MAX_SLICES_PLAY
	local motion = job:add(RunService.RenderStepped:Connect(function(dt: number)
		t += dt * rate
		speed = math.min(speed + BLADE_ACCEL * dt, BLADE_SPEED)
		spin = (spin + speed * dt) % (math.pi * 2)
		sl.setBlade(spin)
		sl.setCarriage(Util.wave(t) * sl.travel)
		local phase = t % 1
		if lastPhase < 0.5 and phase >= 0.5 and #slices < allowSlices then
			spawnSlice()
		end
		lastPhase = phase
	end))

	if not Gestures.awaitResult(job) then
		return
	end
	local result = job.data.result
	if result.success == false then
		allowSlices = #slices
	else
		local qty = if type(result.qty) == "number" then result.qty else 150
		allowSlices = math.clamp(math.floor(qty / GRAMS_PER_SLICE + 0.5), 3, MAX_SLICES)
		allowSlices = math.max(allowSlices, #slices)
		rate = RATE_FINISH
		job:waitUntil(function()
			return #slices >= allowSlices
		end, 5)
	end

	-- Retour du chariot au repos et arrêt de la lame
	job:waitUntil(function()
		return (t % 1) < 0.08 or (t % 1) > 0.92
	end, 2)
	motion:Disconnect()
	local off0, spin0, speed0 = sl.offset(), spin, speed
	job:tween(0.5, function(a)
		sl.setCarriage(off0 * (1 - a))
		sl.setBlade(spin0 + speed0 * 0.5 * (a - a * a / 2))
	end, Util.easeOut)
	job:waitUntil(function()
		return inFlight <= 0
	end, 1.5)
	Arms.setTarget("Right", "action", nil)
	Arms.setTarget("Left", "action", nil)

	-- 4a. Le produit entier retourne en vitrine
	done()
	Gestures.giveBack(job, v, src)
	sl.restore()
	if result.success == false or not job.alive then
		return
	end

	-- 4b. Pliage de la feuille, les deux mains aux bords
	local function sheetSide(side: Arms.Side): () -> CFrame
		return function()
			local sign = if side == "Right" then 1 else -1
			local p = sheetSpot * CFrame.new(sign * SHEET_W * 0.42, 0.12, 0.05)
			local cam = workspace.CurrentCamera
			local from = if cam then cam.CFrame.Position else p.Position
			return Arms.grip(p.Position, (p.Position - from).Unit, -Vector3.yAxis)
		end
	end
	if Gestures.withinReach(sheetSpot.Position) then
		Arms.setTarget("Left", "action", sheetSide("Left"))
		Arms.setTarget("Right", "action", sheetSide("Right"))
		if not job:wait(0.25) then
			return
		end
	end
	local stackHeight = 0.02 + #slices * 0.01
	if not sheet.fold(job, stackHeight) then
		return
	end
	sliceFolder:ClearAllChildren()
	local packet = sheet.toPacket(job, productId)
	if not packet then
		return
	end
	local pk = packet :: Visual
	job:add(pk.model)
	if not job:wait(0.12) then
		return
	end
	Arms.setTarget("Left", "action", nil)
	Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
		return Util.getCenter(pk).Position
	end))
	if not job:wait(0.2) then
		return
	end
	Held.setTucked(false)
	if
		not Gestures.fly(job, pk, function()
			return Held.nextSlotWorld(pk) or Util.getCenter(pk)
		end, 0.5, 0.45, Util.easeInOut)
	then
		return
	end
	job:remove(pk.model)
	Held.add(productId, pk)
end

function Slice.start(payload: { [string]: any })
	local productId = if type(payload.productId) == "string" then payload.productId else nil
	if not productId then
		return
	end
	Util.run("slice", function(job)
		run(job, productId :: string)
	end)
end

-- ActionPlayed slice : transmet le résultat au job en cours, sinon paquet direct (filet).
function Slice.result(payload: { [string]: any })
	local job = Util.get("slice")
	if job and job.data.result == nil then
		job.data.result = payload
		return
	end
	if payload.success == false then
		return
	end
	local productId = payload.productId
	if type(productId) == "string" and not Held.has(productId) then
		local packet = Util.packetVisual(productId)
		if packet then
			Util.setCenter(packet, Gestures.camCF(Vector3.new(0, -1.6, -1.6)))
			Held.add(productId, packet)
		end
	end
end

return Slice
