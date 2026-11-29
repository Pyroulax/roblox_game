--!strict
-- Accès tolérant aux équipements de la map (trancheuse, balance, TPE) et déplacements LOCAUX de
-- leurs pièces. Chaque « mover » mémorise les CFrame d'origine et `restore()` les remet exactement.
-- Contrat des noms : docs/specs/V1_1_ANIMATIONS.md §2. Replis documentés pour chaque élément.

local Util = require(script.Parent.Util)

local Stations = {}

export type Mover = {
	parts: { BasePart },
	restore: () -> (),
}

local function snapshot(parts: { BasePart }): { [BasePart]: CFrame }
	local orig = {}
	for _, p in parts do
		orig[p] = p.CFrame
	end
	return orig
end

local function restorer(orig: { [BasePart]: CFrame }): () -> ()
	return function()
		for p, cf in orig do
			if p.Parent then
				p.CFrame = cf
			end
		end
	end
end

----------------------------------------------------------------------------------------------------
-- Trancheuse
----------------------------------------------------------------------------------------------------

export type Slicer = {
	model: Instance,
	setBlade: (angle: number) -> (),
	setCarriage: (offset: number) -> (), -- 0..travel le long de l'axe
	travel: number,
	handle: () -> Vector3, -- point de prise de la main (suit le chariot)
	outlet: () -> CFrame, -- là où tombent les tranches (repère horizontal)
	restore: () -> (),
}

local function isCarriageName(name: string): boolean
	return name:sub(1, 7) == "Chariot"
end

local FALLBACK_CARRIAGE = { Poussoir = true, Tige_Poussoir = true, Poignee = true }

-- Pièces du chariot : nom (ou nom d'un ancêtre dans la trancheuse) commençant par « Chariot » ;
-- repli (trancheuse v1) : noms contenant « Chariot » + poussoir/poignée.
local function carriageParts(root: Instance): { BasePart }
	local function collect(match: (string) -> boolean): { BasePart }
		local out: { BasePart } = {}
		for _, p in root:GetDescendants() do
			if p:IsA("BasePart") then
				local node: Instance? = p
				while node and node ~= root do
					if match(node.Name) then
						table.insert(out, p)
						break
					end
					node = node.Parent
				end
			end
		end
		return out
	end
	local strict = collect(isCarriageName)
	if #strict > 0 then
		return strict
	end
	return collect(function(n)
		return (n:find("Chariot") ~= nil and n:find("Butee") == nil) or FALLBACK_CARRIAGE[n] == true
	end)
end

function Stations.slicer(): Slicer?
	local shop = Util.boutique()
	local root = shop and shop:FindFirstChild("Trancheuse")
	if not root then
		return nil
	end
	local lame = root:FindFirstChild("Lame", true)
	local bladeParts = Util.partsOf(lame)
	local carriage = carriageParts(root)

	-- Axe et centre de la lame
	local mainBlade = Util.largestPart(bladeParts)
	local bladeAxis = Util.unitAttribute(root, "BladeAxis")
		or Util.unitAttribute(lame, "BladeAxis")
		or (if mainBlade then Util.thinAxis(mainBlade) else Vector3.xAxis)
	local bladeCenter = if mainBlade then mainBlade.Position else (Util.positionOf(root) or Vector3.zero)
	local bladeRadius = if mainBlade then math.max(mainBlade.Size.X, mainBlade.Size.Y, mainBlade.Size.Z) / 2 else 0.8

	-- Axe et course du chariot
	local carriageCenter = Util.centerOf(carriage) or bladeCenter
	local carriageAxis = Util.unitAttribute(root, "CarriageAxis")
	if not carriageAxis then
		local horiz = bladeAxis:Cross(Vector3.yAxis)
		local axis = if horiz.Magnitude > 1e-3 then horiz.Unit else Vector3.zAxis
		-- orienté du chariot vers la lame
		if (bladeCenter - carriageCenter):Dot(axis) < 0 then
			axis = -axis
		end
		carriageAxis = axis
	end
	local axisC = carriageAxis :: Vector3
	local travel = Util.numberAttribute(root, "CarriageTravel") or 0.8

	local bladeOrig = snapshot(bladeParts)
	local carriageOrig = snapshot(carriage)
	local currentOffset = 0

	-- Poignée (au repos) : PoigneeChariot, sinon pièce « Poignee », sinon dessus du chariot.
	local handleAtt = Util.findClass(root, "PoigneeChariot", "Attachment") :: Attachment?
	local handleBase: Vector3
	local handleMoves = false
	if handleAtt then
		handleBase = handleAtt.WorldPosition
		local parent = handleAtt.Parent
		handleMoves = parent ~= nil and parent:IsA("BasePart") and carriageOrig[parent :: BasePart] ~= nil
	else
		local poignee = root:FindFirstChild("Poignee", true)
		handleBase = Util.positionOf(poignee) or (carriageCenter + Vector3.new(0, 0.4, 0))
	end

	local outletAtt = Util.findClass(root, "SortieTranches", "Attachment") :: Attachment?
	local outletFallback: CFrame
	do
		local side = if (carriageCenter - bladeCenter):Dot(bladeAxis) > 0 then -bladeAxis else bladeAxis
		local pos = bladeCenter + side * 0.65 - Vector3.new(0, bladeRadius * 0.9, 0)
		outletFallback = CFrame.new(pos)
	end

	return {
		model = root,
		travel = travel,
		setBlade = function(angle: number)
			local pivot = CFrame.new(bladeCenter) * CFrame.fromAxisAngle(bladeAxis, angle) * CFrame.new(-bladeCenter)
			for p, cf in bladeOrig do
				p.CFrame = pivot * cf
			end
		end,
		setCarriage = function(offset: number)
			currentOffset = offset
			local delta = axisC * offset
			for p, cf in carriageOrig do
				p.CFrame = cf + delta
			end
		end,
		handle = function(): Vector3
			if handleAtt and handleAtt.Parent and handleMoves then
				return handleAtt.WorldPosition
			end
			return handleBase + axisC * currentOffset
		end,
		outlet = function(): CFrame
			if outletAtt and outletAtt.Parent then
				return CFrame.new(outletAtt.WorldPosition)
			end
			return outletFallback
		end,
		restore = function()
			restorer(bladeOrig)()
			restorer(carriageOrig)()
			currentOffset = 0
		end,
	}
end

----------------------------------------------------------------------------------------------------
-- Balance
----------------------------------------------------------------------------------------------------

export type Scale = {
	model: Instance,
	pose: () -> Vector3, -- point où poser (dessus du plateau, suit l'enfoncement)
	setDepth: (depth: number) -> (),
	screen: Util.Screen?,
	restore: () -> (),
}

function Stations.scale(): Scale?
	local shop = Util.boutique()
	local root = shop and shop:FindFirstChild("Balance")
	if not root then
		return nil
	end
	local plate = root:FindFirstChild("Plateau", true)
		or Util.findByName(root, function(n)
			return n:find("Plateau") ~= nil
		end)
	local plateParts = Util.partsOf(plate)
	local orig = snapshot(plateParts)
	local depthNow = 0

	local poseAtt = Util.findClass(root, "Pose", "Attachment") :: Attachment?
	local poseMoves = poseAtt ~= nil and poseAtt.Parent ~= nil and poseAtt.Parent:IsA("BasePart")
		and orig[poseAtt.Parent :: BasePart] ~= nil
	local poseBase: Vector3
	if poseAtt then
		poseBase = poseAtt.WorldPosition
	else
		local main = Util.largestPart(plateParts)
		if main then
			poseBase = main.Position + Vector3.new(0, Util.halfHeight(main), 0)
		elseif root:IsA("Model") then
			local cf, size = (root :: Model):GetBoundingBox()
			poseBase = cf.Position + Vector3.new(0, size.Y / 2, 0)
		else
			poseBase = (Util.positionOf(root) or Vector3.zero) + Vector3.new(0, 0.5, 0)
		end
	end

	local screen = Util.screen(root)

	return {
		model = root,
		pose = function(): Vector3
			if poseAtt and poseAtt.Parent and poseMoves then
				return poseAtt.WorldPosition
			end
			return poseBase - Vector3.new(0, depthNow, 0)
		end,
		setDepth = function(depth: number)
			depthNow = depth
			local delta = Vector3.new(0, -depth, 0)
			for p, cf in orig do
				p.CFrame = cf + delta
			end
		end,
		screen = screen,
		restore = function()
			restorer(orig)()
			depthNow = 0
			if screen then
				screen.restore()
			end
		end,
	}
end

----------------------------------------------------------------------------------------------------
-- TPE
----------------------------------------------------------------------------------------------------

export type Terminal = {
	model: Instance,
	slot: () -> CFrame, -- entrée de la fente (repère : Y = vers le haut de la fente)
	screen: Util.Screen?,
	restore: () -> (),
}

function Stations.terminal(): Terminal?
	local shop = Util.boutique()
	if not shop then
		return nil
	end
	local tonneau = shop:FindFirstChild("Tonneau_Entree")
	local root = (tonneau and tonneau:FindFirstChild("TPE")) or shop:FindFirstChild("TPE", true)
	if not root then
		return nil
	end
	local fente = Util.findClass(root, "Fente", "Attachment") :: Attachment?
	local fallback: CFrame
	do
		local body = root:FindFirstChild("Boitier") or Util.largestPart(Util.partsOf(root))
		if body and body:IsA("BasePart") then
			fallback = CFrame.new(body.Position + Vector3.new(0, Util.halfHeight(body) + 0.05, 0))
		else
			fallback = CFrame.new(Util.positionOf(root) or Vector3.zero)
		end
	end
	local screen = Util.screen(root)
	return {
		model = root,
		slot = function(): CFrame
			if fente and fente.Parent then
				return fente.WorldCFrame
			end
			return fallback
		end,
		screen = screen,
		restore = function()
			if screen then
				screen.restore()
			end
		end,
	}
end

-- Source d'un produit pris (vitrine) : Runtime.Display.<id>.ExemplaireN (le dernier), sinon le
-- modèle d'affichage, sinon l'ancre de la station.
function Stations.productSource(productId: string?, station: string?): (Vector3?, Instance?)
	if productId then
		local display = Util.runtimeChild("Display", productId)
		if display then
			local best: Instance? = nil
			local bestN = -1
			for _, c in display:GetChildren() do
				local n = tonumber(c.Name:match("^Exemplaire(%d+)$"))
				if n and n > bestN then
					best, bestN = c, n
				end
			end
			local target = best or display
			local pos = Util.positionOf(target)
			if pos then
				return pos, target
			end
		end
	end
	if station then
		local anchor = Util.runtimeChild("Stations", station)
		local pos = Util.positionOf(anchor)
		if pos then
			return pos, nil
		end
		local shop = Util.boutique()
		local s = shop and shop:FindFirstChild(station, true)
		return Util.positionOf(s), nil
	end
	return nil, nil
end

return Stations
