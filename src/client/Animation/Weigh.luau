--!strict
-- PESER (MiniGameStart weigh -> ActionPlayed weigh)
--  * paquet déjà en main (après la trancheuse) : posé sur le plateau ;
--  * fromage : produit entier déjà en main (choisi en vitrine), un couteau détache un morceau
--    (« clac »), le fromage retourne en vitrine, le morceau est posé sur une feuille sur le plateau ;
--  * pâtes, olives… : produit déjà en main, une portion est versée dans une barquette, posée sur une
--    feuille sur le plateau, le produit retourne en vitrine.
-- Le plateau s'enfonce, l'écran suit l'aiguille du mini-jeu puis affiche le poids validé ; la
-- portion est emballée (rabats) et le paquet revient dans la main.

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Held = require(script.Parent.Held)
local Stations = require(script.Parent.Stations)
local Gestures = require(script.Parent.Gestures)
local Paper = require(script.Parent.Paper)
local Placement = require(script.Parent.Placement)

type Job = Util.Job
type Visual = Util.Visual

local Weigh = {}

local PLATE_DEPTH = 0.05
local SHEET_W, SHEET_D = 0.95, 0.75
local OK_COLOR = Color3.fromRGB(165, 196, 58)
local ERR_COLOR = Color3.fromRGB(220, 80, 70)
local METAL = Color3.fromRGB(200, 204, 210)

-- Couteau local (lame + manche), tenu par la main droite.
local function makeKnife(): Visual?
	local model = Instance.new("Model")
	local blade = Util.part(Vector3.new(0.5, 0.11, 0.016), METAL, { Name = "Lame", Material = Enum.Material.Metal })
	blade.CFrame = CFrame.new(0.25, 0, 0)
	blade.Parent = model
	local handle = Util.part(Vector3.new(0.24, 0.07, 0.05), Color3.fromRGB(30, 31, 34), { Name = "Manche" })
	handle.CFrame = CFrame.new(-0.12, 0.01, 0)
	handle.Parent = model
	model.PrimaryPart = handle
	return Util.wrap(model, "Couteau")
end

local function makeWedge(color: Color3, size: Vector3): Visual?
	local w = Instance.new("WedgePart")
	w.Size = size
	w.Color = color
	w.Material = Enum.Material.SmoothPlastic
	return Util.wrap(w, "Quartier")
end

local function makeTray(): Visual?
	local model = Instance.new("Model")
	local white = Color3.fromRGB(246, 246, 242)
	local bottom = Util.part(Vector3.new(0.5, 0.02, 0.36), white, { Name = "Fond" })
	bottom.Parent = model
	for i, spec in { { 0.5, 0.012, 0, 0.18 }, { 0.5, 0.012, 0, -0.18 }, { 0.012, 0.36, 0.25, 0 }, { 0.012, 0.36, -0.25, 0 } } do
		local wall = Util.part(Vector3.new(spec[1], 0.09, spec[2]), white, { Name = "Bord" .. i })
		wall.CFrame = CFrame.new(spec[3], 0.045, spec[4])
		wall.Parent = model
	end
	model.PrimaryPart = bottom
	return Util.wrap(model, "Barquette")
end

-- Pièce versée (raviolis : carré plat ; gnocchis : petit cylindre ; olives : petite boule).
local function makePiece(productId: string): Visual?
	local color = Util.productColor(productId)
	if productId:find("olive") then
		return Util.wrap(Util.part(Vector3.new(0.085, 0.085, 0.085), color, { Shape = Enum.PartType.Ball }), "Piece")
	elseif productId == "gnocchis" then
		return Util.wrap(Util.part(Vector3.new(0.1, 0.075, 0.075), color, { Shape = Enum.PartType.Cylinder }), "Piece")
	end
	return Util.wrap(Util.part(Vector3.new(0.12, 0.035, 0.12), color), "Piece")
end

local function run(job: Job, productId: string, targetQty: number)
	Util.cancel("greet")
	local t0 = os.clock()
	local token = Placement.lock("Balance")
	Held.setTucked(true)
	job:add(function()
		Held.setTucked(false)
		Arms.setTarget("Left", "action", nil)
		Arms.setTarget("Right", "action", nil)
		Placement.release(token)
	end)
	local scale = Stations.scale()
	if scale then
		job:add(scale.restore)
	end
	local screen = scale and scale.screen
	if screen then
		screen.set(Util.weightText(0), OK_COLOR)
	end
	local function poseCF(): CFrame
		if scale then
			return scale.pose()
		end
		return Gestures.camYawCF(Vector3.new(0, -1.0, -2.0))
	end

	-- Le paquet arrive peut-être encore de la trancheuse.
	if not Held.has(productId) and Util.get("slice") then
		job:waitUntil(function()
			return Held.has(productId) or Util.get("slice") == nil
		end, 6)
	end

	local product = Products.Get(productId)
	-- Paquet déjà emballé (après la trancheuse) ? Sinon c'est le produit entier choisi en vitrine.
	local inHand = Held.peek(productId)
	local packet = if inHand and inHand.model.Name == "Paquet" then Held.take(productId) else nil
	local delivered = false
	local onPlate: Visual? = nil -- ce qui est pesé (paquet, quartier ou barquette)
	local extras: { Visual } = {} -- pièces de pâtes
	local sheet: Paper.Sheet? = nil

	if packet then
		local pk = packet :: Visual
		job:add(function()
			if not delivered then
				if pk.model.Parent then
					Held.add(productId, pk)
				end
			end
		end)
		Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
			return Util.getCenter(pk).Position
		end))
		if not Gestures.fly(job, pk, function()
			return Gestures.camYawCF(Vector3.new(0.35, -0.75, -1.4))
		end, 0.3, 0.1) then
			return
		end
		onPlate = pk
	else
		-- Feuille (créée au moment où la main gauche la pose sur le plateau).
		local function newSheet(): Paper.Sheet
			local s = Paper.new(SHEET_W, SHEET_D, Gestures.camYawCF(Vector3.new(-0.45, -1.0, -1.25)))
			sheet = s
			job:add(s.model)
			return s
		end

		local cut: Visual? = nil
		local fetched, src, release, done = Gestures.fromHand(job, productId)
		if not fetched or not release then
			return
		end
		local whole = fetched :: Visual
		if not job:wait(0.2) then
			return
		end

		if product and product.category == "Fromage" then
			-- Le fromage passe dans la main gauche, la droite prend le couteau.
			release()
			local holdL = Vector3.new(-0.12, -0.8, -1.8)
			local function wholeCF(): CFrame
				return Gestures.camYawCF(holdL)
			end
			local conn = job:add(RunService.RenderStepped:Connect(function()
				Util.setCenter(whole, wholeCF())
			end))
			Arms.setTarget("Left", "action", Gestures.sideGrip("Left", wholeCF, whole.size.X / 2))
			local knife = makeKnife()
			if not knife then
				return
			end
			local kv = knife :: Visual
			job:add(kv.model)
			local wsize = whole.size
			-- Couteau en travers (manche à droite, lame vers la gauche), au-dessus du bord avant
			-- du fromage : on détache un morceau côté joueur, la main reste au bord de l'écran.
			local cutZ = wsize.Z * 0.22
			local function knifeCF(lift: number): CFrame
				local c = wholeCF()
				return c * CFrame.new(wsize.X * 0.18, wsize.Y / 2 + 0.07 + lift, cutZ) * CFrame.Angles(0, math.pi, 0)
			end
			Util.setCenter(kv, Gestures.camCF(Vector3.new(0.7, -1.3, -1.1)))
			Arms.setTarget("Right", "action", function()
				local c = Util.getCenter(kv)
				local handle = c.Position - c.RightVector * 0.3 -- le manche est du côté -X de la lame
				return Arms.grip(handle, c.RightVector + Vector3.new(0, -0.3, 0), -Vector3.yAxis)
			end)
			if not Gestures.fly(job, kv, function()
				return knifeCF(0.25)
			end, 0.35, 0.05) then
				return
			end
			-- anticipation : petite montée, puis coupe sèche
			if not job:tween(0.18, function(a)
				Util.setCenter(kv, knifeCF(0.25 + 0.12 * a))
			end, Util.easeOut) then
				return
			end
			if not job:tween(0.1, function(a)
				Util.setCenter(kv, knifeCF(0.37 - (0.37 + wsize.Y + 0.04) * a))
			end, Util.easeIn) then
				return
			end
			-- « clac » : le morceau avant se détache (petit recul + bascule), le fromage tressaute
			local pieceDepth = wsize.Z / 2 - cutZ
			local wedge = makeWedge(Util.productColor(productId), Vector3.new(wsize.X * 0.85, wsize.Y * 0.8, pieceDepth))
			if not wedge then
				return
			end
			local wv = wedge :: Visual
			job:add(wv.model)
			local cutStart = wholeCF() * CFrame.new(0, -wsize.Y * 0.05, cutZ + pieceDepth / 2) * CFrame.Angles(0, math.pi, 0)
			Util.setCenter(wv, cutStart)
			pcall(function()
				whole.model:ScaleTo(whole.model:GetScale() * 0.9)
			end)
			Util.remeasure(whole)
			job:tween(0.2, function(a)
				local k = Util.easeOutBack(a)
				Util.setCenter(wv, cutStart * CFrame.new(0, -0.03 * k, -0.12 * k) * CFrame.Angles(-0.3 * k, 0, 0))
				Util.setCenter(kv, knifeCF(-wsize.Y - 0.04 + 0.2 * a))
			end, Util.linear)
			cut = wv
			-- le couteau repart, le fromage retourne en vitrine
			Gestures.fly(job, kv, function()
				return Gestures.camCF(Vector3.new(0.7, -1.6, -0.9))
			end, 0.25, 0)
			kv.model:Destroy()
			conn:Disconnect()
			Arms.setTarget("Left", "action", nil)
			done()
			Gestures.giveBack(job, whole, src)
		else
			-- Pâtes : la main gauche tient une barquette devant soi, la droite y verse une portion,
			-- puis la barquette est posée sur une feuille sur le plateau.
			local tray = makeTray()
			if not tray then
				return
			end
			local tv = tray :: Visual
			job:add(tv.model)
			local trayLocal = Vector3.new(-0.28, -1.0, -1.75)
			local trayInHand = true
			local function trayCF(): CFrame
				return Gestures.camYawCF(trayLocal)
			end
			release()
			local function wholeCF(): CFrame
				return Gestures.camYawCF(Gestures.HOLD_LOCAL + Vector3.new(0.25, 0, 0))
			end
			local hold = job:add(RunService.RenderStepped:Connect(function()
				Util.setCenter(whole, wholeCF())
				if trayInHand then
					Util.setCenter(tv, trayCF())
				end
			end))
			-- la barquette apparaît dans la main gauche (petit « pop »)
			local trayScale = tv.model:GetScale()
			Util.scale(tv, trayScale * 0.3)
			Arms.setTarget("Left", "action", Gestures.sideGrip("Left", trayCF, 0.25))
			Arms.setTarget("Right", "action", Gestures.sideGrip("Right", wholeCF, whole.size.X / 2))
			if not job:tween(0.25, function(a)
				Util.scale(tv, trayScale * (0.3 + 0.7 * Util.easeOutBack(a)))
			end, Util.linear) then
				return
			end
			-- le produit vient au-dessus de la barquette et s'incline
			hold:Disconnect()
			local hold2 = job:add(RunService.RenderStepped:Connect(function()
				if trayInHand then
					Util.setCenter(tv, trayCF())
				end
			end))
			local tilt = 0
			local function aboveCF(): CFrame
				return trayCF() * CFrame.new(0.14, 0.32 + whole.size.Y / 2, 0) * CFrame.Angles(0, 0, math.rad(60) * tilt)
			end
			Arms.setTarget("Right", "action", Gestures.sideGrip("Right", function()
				return Util.getCenter(whole)
			end, whole.size.X / 2))
			if not Gestures.fly(job, whole, aboveCF, 0.35, 0.1) then
				return
			end
			local follow = job:add(RunService.RenderStepped:Connect(function()
				Util.setCenter(whole, aboveCF())
			end))
			if not job:tween(0.25, function(a)
				tilt = Util.easeOut(a)
			end, Util.linear) then
				return
			end
			local folder = Instance.new("Folder")
			folder.Name = "EpiPortion"
			folder.Parent = Util.visualsFolder()
			job:add(folder)
			local piecesLocal: { CFrame } = {}
			local landed: { boolean } = {}
			job:add(RunService.RenderStepped:Connect(function()
				for i, pv in extras do
					if landed[i] then
						Util.setCenter(pv, Util.getCenter(tv) * piecesLocal[i])
					end
				end
			end))
			for i = 1, 6 do
				local piece = makePiece(productId)
				if piece then
					local pv = piece :: Visual
					pv.model.Parent = folder
					table.insert(extras, pv)
					local idx = #extras
					piecesLocal[idx] = CFrame.new((math.random() - 0.5) * 0.3, -0.03 + pv.size.Y / 2 + (i > 3 and 0.03 or 0), (math.random() - 0.5) * 0.2)
						* CFrame.Angles(0, math.random() * 6.28, 0)
					local start = aboveCF() * CFrame.new(-whole.size.X * 0.4, -whole.size.Y * 0.3, (math.random() - 0.5) * 0.12)
					Util.setCenter(pv, start)
					job:spawn(function()
						job:tween(0.25, function(a)
							local land = Util.getCenter(tv) * piecesLocal[idx]
							Util.setCenter(pv, CFrame.new(start.Position:Lerp(land.Position, a)) * start.Rotation:Lerp(land.Rotation, a))
						end, Util.easeIn)
						landed[idx] = true
					end)
				end
				if not job:wait(0.08) then
					return
				end
			end
			if not job:wait(0.3) then
				return
			end
			job:tween(0.2, function(a)
				tilt = 1 - a
			end, Util.easeInOut)
			follow:Disconnect()
			done()
			Gestures.giveBack(job, whole, src)

			-- feuille sur le plateau, puis la barquette dessus
			local sh = newSheet()
			local from = sh.getCFrame()
			if not job:tween(0.35, function(a)
				local to = poseCF()
				sh.setCFrame(CFrame.new(Util.arc(from.Position, to.Position, a, 0.2)) * from.Rotation:Lerp(to.Rotation, a))
			end, Util.easeInOut) then
				return
			end
			trayInHand = false
			hold2:Disconnect()
			Arms.setTarget("Left", "action", Gestures.reachGrip("Left", function()
				return Util.getCenter(tv).Position
			end))
			if not Gestures.fly(job, tv, function()
				return poseCF() * CFrame.new(0, 0.025 + tv.size.Y / 2, 0)
			end, 0.45, 0.2) then
				return
			end
			Arms.setTarget("Left", "action", nil)
			onPlate = tv
		end

		if cut then
			-- feuille posée sur le plateau, puis le quartier dessus
			local cv = cut :: Visual
			local sh = newSheet()
			Arms.setTarget("Left", "action", Gestures.reachGrip("Left", function()
				return sh.getCFrame().Position + Vector3.new(0, 0.1, 0)
			end))
			local from = sh.getCFrame()
			if not job:tween(0.4, function(a)
				local to = poseCF()
				sh.setCFrame(CFrame.new(Util.arc(from.Position, to.Position, a, 0.2)) * from.Rotation:Lerp(to.Rotation, a))
			end, Util.easeInOut) then
				return
			end
			Arms.setTarget("Left", "action", nil)
			onPlate = cv
		end
	end

	local item = onPlate
	if not item then
		return
	end
	local iv = item :: Visual
	-- Pose sur le plateau (ou sur la feuille) avec la main droite
	local sheetH = if sheet then 0.025 else 0
	local layFlat = iv.model.Name == "Quartier" -- le morceau coupé est couché sur sa face
	local function onPoseCF(): CFrame
		if layFlat then
			return poseCF() * CFrame.new(0, sheetH + iv.size.Z / 2, 0) * CFrame.Angles(math.pi / 2, 0, 0)
		end
		return poseCF() * CFrame.new(0, sheetH + iv.size.Y / 2, 0)
	end
	if iv.model.Name ~= "Barquette" then
		Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
			return Util.getCenter(iv).Position
		end))
		if not Gestures.fly(job, iv, onPoseCF, 0.45, 0.25, Util.easeInOut) then
			return
		end
	end
	Arms.setTarget("Right", "action", nil)
	-- tout suit le plateau
	local extrasLocal: { CFrame } = {}
	for i, pv in extras do
		extrasLocal[i] = poseCF():ToObjectSpace(Util.getCenter(pv))
	end
	local itemLocal = poseCF():ToObjectSpace(Util.getCenter(iv))
	local follow = job:add(RunService.RenderStepped:Connect(function()
		local base = poseCF()
		if sheet then
			(sheet :: Paper.Sheet).setCFrame(base)
		end
		Util.setCenter(iv, base * itemLocal)
		for i, pv in extras do
			Util.setCenter(pv, base * extrasLocal[i])
		end
	end))
	if scale then
		job:tween(0.25, function(a)
			scale.setDepth(PLATE_DEPTH * Util.easeOutBack(a))
		end, Util.linear)
	end

	-- Écran : suit l'aiguille du mini-jeu jusqu'au résultat
	local cfg = GameConfig.MiniGames
	local maxW = cfg.ScaleMaxFactor * targetQty
	local shown = 0
	local ticker: RBXScriptConnection? = nil
	if screen then
		local acc = 0
		ticker = job:add(RunService.RenderStepped:Connect(function(dt: number)
			acc += dt
			if acc < 0.06 then
				return
			end
			acc = 0
			shown = Util.triangle((os.clock() - t0) * cfg.ScaleSpeed) * maxW
			screen.set(Util.weightText(shown), OK_COLOR)
		end))
	end
	if not Gestures.awaitResult(job) then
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
		job:wait(0.8)
		return
	end
	local final = if type(result.qty) == "number" then result.qty else targetQty
	if screen then
		local from = shown
		job:tween(0.45, function(a)
			screen.set(Util.weightText(from + (final - from) * a), OK_COLOR)
		end, Util.easeOutCubic)
		screen.set(Util.weightText(final), OK_COLOR)
	end
	if not job:wait(0.6) then
		return
	end
	follow:Disconnect()

	-- Emballage
	local finalVisual = iv
	if sheet then
		local sh = sheet :: Paper.Sheet
		local function sheetSide(side: Arms.Side): () -> CFrame
			return function()
				local sign = if side == "Right" then 1 else -1
				local p = sh.getCFrame() * CFrame.new(sign * SHEET_W * 0.42, 0.12, 0.05)
				local cam = workspace.CurrentCamera
				local from = if cam then cam.CFrame.Position else p.Position
				return Arms.grip(p.Position, (p.Position - from).Unit, -Vector3.yAxis)
			end
		end
		if Gestures.withinReach(sh.getCFrame().Position) then
			Arms.setTarget("Left", "action", sheetSide("Left"))
			Arms.setTarget("Right", "action", sheetSide("Right"))
			if not job:wait(0.2) then
				return
			end
		else
			Arms.setTarget("Right", "action", nil)
		end
		if not sh.fold(job, (if layFlat then iv.size.Z else iv.size.Y) + 0.02) then
			return
		end
		iv.model:Destroy()
		for _, pv in extras do
			pv.model:Destroy()
		end
		local pk = sh.toPacket(job, productId)
		if not pk then
			return
		end
		finalVisual = pk :: Visual
		job:add(finalVisual.model)
		Arms.setTarget("Left", "action", nil)
	end
	if scale then
		local sc = scale :: Stations.Scale
		job:spawn(function()
			job:tween(0.2, function(a)
				sc.setDepth(PLATE_DEPTH * (1 - a))
			end)
		end)
	end
	local fv = finalVisual
	Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
		return Util.getCenter(fv).Position
	end))
	if not job:wait(0.2) then
		return
	end
	Held.setTucked(false)
	if not Gestures.fly(job, fv, function()
		return Held.nextSlotWorld(fv) or Util.getCenter(fv)
	end, 0.5, 0.45) then
		return
	end
	job:remove(fv.model)
	delivered = true
	Held.add(productId, fv)
	if screen then
		job:wait(0.8)
	end
end

function Weigh.start(payload: { [string]: any })
	local productId = if type(payload.productId) == "string" then payload.productId else nil
	if not productId then
		return
	end
	local targetQty = if type(payload.targetQty) == "number" then payload.targetQty else 250
	Util.run("weigh", function(job)
		run(job, productId :: string, targetQty)
	end)
end

function Weigh.result(payload: { [string]: any })
	local job = Util.get("weigh")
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

return Weigh
