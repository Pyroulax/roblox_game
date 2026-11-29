--!strict
-- Accès tolérant aux équipements de la map (trancheuse, balance, TPE, vitrines) et déplacements
-- LOCAUX de leurs pièces. Chaque « mover » mémorise les CFrame d'origine et `restore()` les remet
-- exactement. Contrat des noms : docs/specs/V1_1_ANIMATIONS.md §2. Replis pour chaque élément.

local Util = require(script.Parent.Util)

local Stations = {}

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
	offset: () -> number,
	travel: number,
	axis: Vector3, -- CarriageAxis (monde)
	normal: Vector3, -- BladeAxis : normale de la lame, vers l'opérateur
	handle: () -> Vector3, -- point de prise de la main (suit le chariot)
	-- Repère de pose du produit sur le chariot (suit le chariot) : origine = coin bas côté lame et
	-- côté butée ; X = vers la butée (-u), Y = haut, Z = vers l'opérateur. Le produit occupe
	-- x ∈ [-largeur, 0], y ∈ [0, hauteur], z ∈ [0, longueur].
	productFrame: () -> CFrame,
	productRoom: Vector3, -- place disponible (le long du chariot, hauteur, profondeur)
	bladeEdge: () -> Vector3, -- bord de la lame côté opérateur (gauche), où sortent les tranches
	bladeCenter: Vector3,
	bladeRadius: number,
	sheetSpot: () -> CFrame, -- emplacement de la feuille sur le plan de travail, côté opérateur
	restore: () -> (),
}

local function isCarriageName(name: string): boolean
	return name:sub(1, 7) == "Chariot"
end

local FALLBACK_CARRIAGE = { Poussoir = true, Tige_Poussoir = true, Poignee = true }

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

	local mainBlade = Util.largestPart(bladeParts)
	local normal = Util.unitAttribute(root, "BladeAxis")
		or Util.unitAttribute(lame, "BladeAxis")
		or (if mainBlade then Util.thinAxis(mainBlade) else Vector3.zAxis)
	local bladeCenter = if mainBlade then mainBlade.Position else (Util.positionOf(root) or Vector3.zero)
	local bladeRadius = if mainBlade then math.max(mainBlade.Size.X, mainBlade.Size.Y, mainBlade.Size.Z) / 2 else 0.75

	local carriageCenter = Util.centerOf(carriage) or bladeCenter
	local axis = Util.unitAttribute(root, "CarriageAxis")
	if not axis then
		local horiz = normal:Cross(Vector3.yAxis)
		local a = if horiz.Magnitude > 1e-3 then horiz.Unit else Vector3.xAxis
		if (bladeCenter - carriageCenter):Dot(a) < 0 then
			a = -a
		end
		axis = a
	end
	local u = axis :: Vector3
	local travel = Util.numberAttribute(root, "CarriageTravel") or 0.8

	local bladeOrig = snapshot(bladeParts)
	local carriageOrig = snapshot(carriage)
	local currentOffset = 0

	-- Poignée
	local handleAtt = Util.findClass(root, "PoigneeChariot", "Attachment") :: Attachment?
	local handleBase: Vector3
	local handleMoves = false
	if handleAtt then
		handleBase = handleAtt.WorldPosition
		local parent = handleAtt.Parent
		handleMoves = parent ~= nil and parent:IsA("BasePart") and carriageOrig[parent :: BasePart] ~= nil
	else
		handleBase = Util.positionOf(root:FindFirstChild("Poignee", true)) or (carriageCenter + Vector3.new(0, 0.4, 0))
	end

	-- Plateau du chariot et butée
	local plate = Util.findPart(root, "Chariot_Plateau") or Util.largestPart(carriage)
	local butee = Util.findPart(root, "Chariot_Butee")
	local plateTop = if plate then plate.Position.Y + Util.halfHeight(plate) else bladeCenter.Y - bladeRadius * 0.5
	for _, name in { "Chariot_Nervures" } do
		local p = Util.findPart(root, name)
		if p then
			plateTop = math.max(plateTop, p.Position.Y + Util.halfHeight(p))
		end
	end
	local bladePlane = bladeCenter:Dot(normal) + 0.03 -- face coupée juste devant la lame
	-- côté butée : à l'opposé du mouvement de coupe (-u)
	local buteeU: number
	if butee then
		buteeU = butee.Position:Dot(-u) - Util.extent(butee, u) - 0.01
	elseif plate then
		buteeU = plate.Position:Dot(-u) + Util.extent(plate, u) - 0.02
	else
		buteeU = bladeCenter:Dot(-u) + 0.6
	end
	-- Profondeur (vers l'opérateur) : le produit peut dépasser du plateau ; les pointes du
	-- poussoir se plantent dans son extrémité, comme sur une vraie trancheuse.
	local depthRoom = Util.numberAttribute(root, "ProduitLongueurMax") or 1.5
	local lengthRoom = 0.95
	if plate then
		lengthRoom = math.clamp(Util.extent(plate, u) * 2 - 0.2, 0.4, 1.1)
	end

	-- Repère du produit : origine au coin (côté lame, côté butée, en bas)
	local frameRest: CFrame
	do
		local horizontalBack = Vector3.new(normal.X, 0, normal.Z)
		local z = if horizontalBack.Magnitude > 1e-3 then horizontalBack.Unit else Vector3.zAxis
		local x = -u -- vers la butée
		local y = Vector3.yAxis
		-- point : coordonnée butée le long de -u, plan de lame le long de la normale, dessus du chariot
		local basePoint = bladeCenter
		basePoint += x * (buteeU - bladeCenter:Dot(x))
		basePoint += z * (bladePlane - bladeCenter:Dot(z))
		basePoint = Vector3.new(basePoint.X, plateTop, basePoint.Z)
		frameRest = CFrame.fromMatrix(basePoint, x, y, z)
	end

	local outletAtt = Util.findClass(root, "SortieTranches", "Attachment") :: Attachment?
	local _ = outletAtt

	-- Feuille : sur le plan de travail, à gauche de la trancheuse vue de l'opérateur.
	local sheetCF: CFrame
	do
		local ok, bbcf, size = pcall(function()
			return (root :: Model):GetBoundingBox()
		end)
		local center = if ok then (bbcf :: CFrame).Position else bladeCenter
		local half = if ok then (size :: Vector3) / 2 else Vector3.new(1.2, 1.2, 1.2)
		local bottom = center.Y - half.Y
		local facing = -Vector3.new(normal.X, 0, normal.Z).Unit -- l'opérateur regarde vers la lame
		local right = facing:Cross(Vector3.yAxis).Unit
		local leftDist = math.abs(right.X) * half.X + math.abs(right.Z) * half.Z + 0.75
		local pos = center - right * leftDist - facing * 0.45
		local spot = Util.numberAttribute(root, "FeuilleDecalage")
		if spot then
			pos -= right * spot
		end
		sheetCF = CFrame.lookAt(Vector3.new(pos.X, bottom + 0.012, pos.Z), Vector3.new(pos.X, bottom + 0.012, pos.Z) + facing)
	end

	-- Bord de la lame côté opérateur, à gauche (là où la tranche se détache).
	local edgeDir = -(-u) -- le mouvement de coupe va vers u : la tranche se détache du côté u
	local bladeEdgeRest = bladeCenter + edgeDir * (bladeRadius * 0.75) + normal * 0.08 - Vector3.new(0, bladeRadius * 0.25, 0)

	return {
		model = root,
		travel = travel,
		axis = u,
		normal = normal,
		bladeCenter = bladeCenter,
		bladeRadius = bladeRadius,
		productRoom = Vector3.new(lengthRoom, 0.62, depthRoom),
		offset = function()
			return currentOffset
		end,
		setBlade = function(angle: number)
			local pivot = CFrame.new(bladeCenter) * CFrame.fromAxisAngle(normal, angle) * CFrame.new(-bladeCenter)
			for p, cf in bladeOrig do
				p.CFrame = pivot * cf
			end
		end,
		setCarriage = function(offset: number)
			currentOffset = offset
			local delta = u * offset
			for p, cf in carriageOrig do
				p.CFrame = cf + delta
			end
		end,
		handle = function(): Vector3
			if handleAtt and handleAtt.Parent and handleMoves then
				return handleAtt.WorldPosition
			end
			return handleBase + u * currentOffset
		end,
		productFrame = function(): CFrame
			return frameRest + u * currentOffset
		end,
		bladeEdge = function(): Vector3
			return bladeEdgeRest
		end,
		sheetSpot = function(): CFrame
			return sheetCF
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
	pose: () -> CFrame, -- repère de pose (dessus du plateau, Y vers le haut, suit l'enfoncement)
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
	local poseMoves = poseAtt ~= nil
		and poseAtt.Parent ~= nil
		and poseAtt.Parent:IsA("BasePart")
		and orig[poseAtt.Parent :: BasePart] ~= nil
	local main = Util.largestPart(plateParts)
	local yaw = if main then Util.yawOnly(main.CFrame) else CFrame.new()
	local poseBase: Vector3
	if poseAtt then
		poseBase = poseAtt.WorldPosition
	elseif main then
		poseBase = main.Position + Vector3.new(0, Util.halfHeight(main), 0)
	elseif root:IsA("Model") then
		local cf, size = (root :: Model):GetBoundingBox()
		poseBase = cf.Position + Vector3.new(0, size.Y / 2, 0)
	else
		poseBase = (Util.positionOf(root) or Vector3.zero) + Vector3.new(0, 0.5, 0)
	end
	-- l'attachement Pose est au-dessus du plateau : on pose sur le dessus réel du plateau
	if main then
		local top = main.Position.Y + Util.halfHeight(main)
		poseBase = Vector3.new(poseBase.X, math.min(poseBase.Y, top + 0.005), poseBase.Z)
	end

	local screen = Util.screen(root)

	return {
		model = root,
		pose = function(): CFrame
			if poseAtt and poseAtt.Parent and poseMoves then
				local p = (poseAtt :: Attachment).WorldPosition
				return CFrame.new(p.X, poseBase.Y - depthNow, p.Z) * yaw
			end
			return CFrame.new(poseBase - Vector3.new(0, depthNow, 0)) * yaw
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
	slot: () -> CFrame, -- entrée de la fente : LookVector = sens d'insertion, Y = haut
	ticketExit: () -> CFrame, -- sortie du ticket (dessus de l'imprimante)
	bagSpot: () -> CFrame, -- emplacement du sac sur le tonneau (Y = haut)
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
	local body = Util.findPart(root, "Boitier") or Util.largestPart(Util.partsOf(root))
	local bodyPos = if body then body.Position else (Util.positionOf(root) or Vector3.zero)
	local bottom = if body then body.Position.Y - Util.halfHeight(body) else bodyPos.Y
	local fente = Util.findClass(root, "Fente", "Attachment") :: Attachment?
	local slotCF: CFrame
	if fente then
		local p = fente.WorldPosition
		-- on insère du bord vers le centre du boîtier (horizontalement)
		local inward = Vector3.new(bodyPos.X - p.X, 0, bodyPos.Z - p.Z)
		inward = if inward.Magnitude > 1e-3 then inward.Unit else Vector3.zAxis
		slotCF = CFrame.lookAt(p, p + inward)
	else
		local top = bodyPos + Vector3.new(0, (if body then Util.halfHeight(body) else 0.15) + 0.02, 0)
		slotCF = CFrame.lookAt(top, top + Vector3.zAxis)
	end
	local ticketPart = Util.findPart(root, "Ticket") or Util.findPart(root, "Capot_Imprimante")
	local ticketCF: CFrame
	if ticketPart then
		local top = ticketPart.Position + Vector3.new(0, Util.halfHeight(ticketPart) - 0.06, 0)
		ticketCF = CFrame.new(top) * Util.yawOnly(ticketPart.CFrame)
	else
		ticketCF = CFrame.new(bodyPos + Vector3.new(0, 0.2, 0))
	end
	-- Sac : sur le couvercle du tonneau, à côté du TPE (côté +X local du tonneau)
	local bagCF: CFrame
	do
		local lid = tonneau and Util.findPart(tonneau, "Couvercle")
		local y = bottom
		if lid then
			y = lid.Position.Y + Util.halfHeight(lid)
		end
		local side = if body then body.CFrame.RightVector else Vector3.xAxis
		local half = if body then Util.extent(body, side) else 0.3
		local p = bodyPos + side * (half + 0.55)
		bagCF = CFrame.new(p.X, y, p.Z) * (if body then Util.yawOnly(body.CFrame) else CFrame.new())
	end
	local screen = Util.screen(root)
	return {
		model = root,
		slot = function(): CFrame
			return slotCF
		end,
		ticketExit = function(): CFrame
			return ticketCF
		end,
		bagSpot = function(): CFrame
			return bagCF
		end,
		screen = screen,
		restore = function()
			if screen then
				screen.restore()
			end
		end,
	}
end

----------------------------------------------------------------------------------------------------
-- Vitrines
----------------------------------------------------------------------------------------------------

export type Source = {
	position: Vector3,
	cframe: CFrame, -- pivot de l'exemplaire (ou position seule)
	scale: number, -- échelle du modèle d'exemplaire (1 si inconnue)
	inst: Instance?,
	hide: () -> (),
	show: () -> (),
}

local hiddenExemplars: { [Instance]: () -> () } = {}

-- Exemplaire visible d'un produit en vitrine (le dernier ExemplaireN non masqué), sinon modèle
-- d'affichage, sinon ancre de station. Renvoie nil si rien n'est trouvé.
function Stations.productSource(productId: string?, station: string?): Source?
	local target: Instance? = nil
	if productId then
		local display = Util.runtimeChild("Display", productId)
		if display then
			local best: Instance? = nil
			local bestN = -1
			for _, c in display:GetChildren() do
				local n = tonumber(c.Name:match("^Exemplaire(%d+)$"))
				if n and n > bestN and not hiddenExemplars[c] then
					best, bestN = c, n
				end
			end
			target = best
		end
	end
	if target then
		local inst = target :: Instance
		local cf = if inst:IsA("Model") then (inst :: Model):GetPivot() elseif inst:IsA("BasePart") then inst.CFrame else CFrame.new()
		local scale = if inst:IsA("Model") then (inst :: Model):GetScale() else 1
		local pos = Util.positionOf(inst) or cf.Position
		local src: Source
		src = {
			position = pos,
			cframe = cf,
			scale = scale,
			inst = inst,
			hide = function()
				if not hiddenExemplars[inst] then
					hiddenExemplars[inst] = Util.hideLocal(inst)
				end
			end,
			show = function()
				local f = hiddenExemplars[inst]
				hiddenExemplars[inst] = nil
				if f then
					f()
				end
			end,
		}
		return src
	end
	local pos: Vector3? = nil
	if station then
		pos = Util.positionOf(Util.runtimeChild("Stations", station))
		if not pos then
			local shop = Util.boutique()
			pos = Util.positionOf(shop and shop:FindFirstChild(station, true))
		end
	end
	if not pos then
		return nil
	end
	local p = pos :: Vector3
	return {
		position = p,
		cframe = CFrame.new(p),
		scale = 1,
		inst = nil,
		hide = function() end,
		show = function() end,
	}
end

function Stations.showAllExemplars()
	for inst, f in hiddenExemplars do
		hiddenExemplars[inst] = nil
		pcall(f)
	end
end

return Stations
