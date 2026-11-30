--!strict
-- Bras R15 visibles en première personne, posés par cinématique inverse à deux os + poignet.
-- Les poses modifient le « C0 » des articulations d'épaule, de coude et de poignet (Motor6D.C0,
-- ou Attachment0.CFrame pour une AnimationConstraint) et neutralisent leur Transform (Animator),
-- avec un poids interpolé : poids 0 = articulations rendues exactement à leur valeur d'origine.
-- Client uniquement (ces propriétés ne se répliquent pas) ; ignoré proprement en R6.
--
-- Couches de cibles par bras : « action » (prioritaire) puis « hold » (porter le plateau).
-- Une cible est une fonction qui renvoie :
--   * une position monde (centre de la main), poignet laissé dans l'axe ;
--   * ou un CFrame « prise » (Arms.grip) : position de la main, LookVector = direction des
--     doigts, UpVector = normale de la paume.
-- Manches de tablier : cylindres locaux soudés aux bras (option, couleur réglable).
-- Patron : avant-bras, mains fines et manches retroussées en MeshParts (Assets.Patron), soudés
-- au coude / poignet R15 et affichés à la place des parts R15 quand le bras est levé.

local RunService = game:GetService("RunService")

local Util = require(script.Parent.Util)
local Bob = require(script.Parent.Bob)

local Arms = {}

export type Side = "Left" | "Right"
export type Layer = "action" | "hold"
type TargetFn = () -> any

type Joint = {
	inst: Instance,
	part0: BasePart,
	part1: BasePart,
	getC0: () -> CFrame,
	setC0: (CFrame) -> (),
	getC1: () -> CFrame,
	getTransform: () -> CFrame,
	setTransform: (CFrame) -> (),
	origC0: CFrame,
}

type ArmState = {
	side: Side,
	shoulder: Joint,
	elbow: Joint,
	wrist: Joint,
	parts: { BasePart },
	hidden: { BasePart }, -- parts R15 d'origine masquées quand les maillages du patron sont affichés
	weight: number,
	targetLocal: Vector3?, -- position lissée, espace caméra
	rotLocal: CFrame?, -- orientation de main lissée, espace caméra
	targets: { [Layer]: TargetFn? },
}

local BLEND_SPEED = 6
local FOLLOW_SPEED = 11
local ROT_SPEED = 9
local VISIBLE_WEIGHT = 0.05

-- Positions de repos de la main (espace caméra) d'où les bras « montent » dans le champ.
local REST_LOCAL = {
	Left = Vector3.new(-0.75, -2.4, -0.2),
	Right = Vector3.new(0.8, -2.4, -0.25),
}

-- Manches : couleur (nil = pas de manches). Vert anis de la boutique par défaut (le noir #1E1F22
-- est disponible via Animation.SetSleeves).
local sleeveColor: Color3? = Color3.fromRGB(232, 196, 160) -- beige (demande de l'utilisateur)
local cuffColor: Color3? = nil
local FOREARM_SLIM = 0.6
local HAND_SLIM = 0.62
local HAND_LENGTH = 0.85

-- Avant-bras et mains fines du patron (modèle Blender « PatronMains ») : MeshParts de
-- ReplicatedStorage.Assets.Patron clonées côté client et soudées au poignet / coude R15.
-- Chaque MeshPart porte les attributs « Articulation » (nom de l'attachement R15),
-- « OffsetArticulation » (CFrame du MeshPart dans le repère de cet attachement) et, pour
-- l'avant-bras et la manche, « LongueurModele » (longueur coude-poignet du modèle, en studs).
-- Repli : si le dossier ou un attachement manque, on garde les parts R15 affinées.
local usePatronMeshes = true
local PATRON_PIECES: { [string]: { hand: string, forearm: { string } } } = {
	Right = { hand = "Main_Droite", forearm = { "AvantBras_Droit", "Manche_Droite" } },
	Left = { hand = "Main_Gauche", forearm = { "AvantBras_Gauche", "Manche_Gauche" } },
}

local arms: { [Side]: ArmState } = {}
local targets: { [Side]: { [Layer]: TargetFn? } } = { Left = {}, Right = {} }
local character: Model? = nil
local enabled = true
local connections: { RBXScriptConnection } = {}
local sleeves: { Instance } = {}
local RENDER_NAME = "EpiArmsVisibility"
local renderBound = false

local function makeJoint(inst: Instance): Joint?
	if inst:IsA("Motor6D") then
		local m = inst :: Motor6D
		if not (m.Part0 and m.Part1) then
			return nil
		end
		return {
			inst = m,
			part0 = m.Part0 :: BasePart,
			part1 = m.Part1 :: BasePart,
			getC0 = function()
				return m.C0
			end,
			setC0 = function(cf: CFrame)
				m.C0 = cf
			end,
			getC1 = function()
				return m.C1
			end,
			getTransform = function()
				return m.Transform
			end,
			setTransform = function(cf: CFrame)
				m.Transform = cf
			end,
			origC0 = m.C0,
		}
	elseif inst:IsA("AnimationConstraint") then
		local c = inst :: AnimationConstraint
		local a0, a1 = c.Attachment0, c.Attachment1
		if not (a0 and a1) then
			return nil
		end
		local p0 = a0.Parent
		local p1 = a1.Parent
		if not (p0 and p0:IsA("BasePart") and p1 and p1:IsA("BasePart")) then
			return nil
		end
		return {
			inst = c,
			part0 = p0 :: BasePart,
			part1 = p1 :: BasePart,
			getC0 = function()
				return a0.CFrame
			end,
			setC0 = function(cf: CFrame)
				a0.CFrame = cf
			end,
			getC1 = function()
				return a1.CFrame
			end,
			getTransform = function()
				return c.Transform
			end,
			setTransform = function(cf: CFrame)
				c.Transform = cf
			end,
			origC0 = a0.CFrame,
		}
	end
	return nil
end

local function findJoint(char: Model, name: string): Joint?
	for _, d in char:GetDescendants() do
		if d.Name == name and (d:IsA("Motor6D") or d:IsA("AnimationConstraint")) then
			return makeJoint(d)
		end
	end
	return nil
end

local function restoreArm(arm: ArmState)
	for _, j in { arm.shoulder, arm.elbow, arm.wrist } do
		pcall(j.setC0, j.origC0)
	end
	arm.weight = 0
	arm.targetLocal = nil
	arm.rotLocal = nil
end

local function orth(v: Vector3, axis: Vector3, fallback: Vector3): Vector3
	local o = v - axis * v:Dot(axis)
	if o.Magnitude < 1e-4 then
		o = fallback - axis * fallback:Dot(axis)
		if o.Magnitude < 1e-4 then
			o = axis:Cross(Vector3.xAxis)
			if o.Magnitude < 1e-4 then
				o = axis:Cross(Vector3.zAxis)
			end
		end
	end
	return o.Unit
end

local function basis(dir: Vector3, pole: Vector3): CFrame
	local y = -dir.Unit
	local z = orth(pole, y, Vector3.zAxis)
	local x = y:Cross(z)
	return CFrame.fromMatrix(Vector3.zero, x, y, z)
end

local function boneRotation(restVec: Vector3, restPole: Vector3, dir: Vector3, pole: Vector3): CFrame
	return basis(dir, pole) * basis(restVec, restPole):Inverse()
end

-- Rotation monde de la main pour une prise (doigts, normale de paume).
function Arms.handRotation(side: Side, fingers: Vector3, palm: Vector3): CFrame
	local y = -fingers.Unit
	local outward = if side == "Right" then -palm else palm -- paume droite = -X, gauche = +X
	local x = orth(outward, y, Vector3.xAxis)
	local z = x:Cross(y)
	return CFrame.fromMatrix(Vector3.zero, x, y, z)
end

-- CFrame « prise » : position de la main, LookVector = doigts, UpVector = normale de la paume.
function Arms.grip(pos: Vector3, fingers: Vector3, palm: Vector3): CFrame
	local look = fingers.Unit
	local up = orth(palm, look, Vector3.yAxis)
	local right = look:Cross(up)
	return CFrame.fromMatrix(pos, right, up, -look)
end

-- Résout les C0 d'épaule, de coude et de poignet.
-- `handRot` (optionnel) = rotation monde voulue de la main ; sinon poignet dans l'axe.
function Arms.solve(
	torsoCF: CFrame,
	shoulderC0: CFrame,
	shoulderC1: CFrame,
	elbowC0: CFrame,
	elbowC1: CFrame,
	wristC0: CFrame,
	wristC1: CFrame,
	target: Vector3,
	pole: Vector3,
	handRot: CFrame?
): (CFrame?, CFrame?, CFrame?)
	local restUpper = (shoulderC1:Inverse() * elbowC0).Position
	local restLower: Vector3
	local goal = target
	if handRot then
		-- La cible devient l'articulation du poignet.
		restLower = (elbowC1:Inverse() * wristC0).Position
		goal = (CFrame.new(target) * handRot * wristC1).Position
	else
		restLower = (elbowC1:Inverse() * wristC0 * wristC1:Inverse()).Position
	end
	local l1, l2 = restUpper.Magnitude, restLower.Magnitude
	if l1 < 1e-3 or l2 < 1e-3 then
		return nil, nil, nil
	end
	local restPoleUpper = shoulderC1:VectorToObjectSpace(Vector3.zAxis)
	local restPoleLower = elbowC1:VectorToObjectSpace(Vector3.zAxis)

	local s = (torsoCF * shoulderC0).Position
	local toTarget = goal - s
	local dist = math.clamp(toTarget.Magnitude, math.abs(l1 - l2) + 0.05, (l1 + l2) * 0.995)
	local dir = if toTarget.Magnitude > 1e-4 then toTarget.Unit else -torsoCF.UpVector
	local perp = orth(pole, dir, -torsoCF.UpVector)
	local cosA = math.clamp((l1 * l1 + dist * dist - l2 * l2) / (2 * l1 * dist), -1, 1)
	local sinA = math.sqrt(1 - cosA * cosA)
	local e = s + dir * (l1 * cosA) + perp * (l1 * sinA)
	local t = s + dir * dist

	local r1 = boneRotation(restUpper, restPoleUpper, (e - s).Unit, pole)
	local jointShoulder = CFrame.new(s) * r1
	local c0Shoulder = torsoCF:ToObjectSpace(jointShoulder)
	local upperArmCF = jointShoulder * shoulderC1:Inverse()

	local r2 = boneRotation(restLower, restPoleLower, (t - e).Unit, pole)
	local jointElbow = CFrame.new(e) * r2
	local c0Elbow = upperArmCF:ToObjectSpace(jointElbow)

	local c0Wrist: CFrame? = nil
	if handRot then
		local lowerArmCF = jointElbow * elbowC1:Inverse()
		local rot = (lowerArmCF.Rotation:Inverse() * handRot * wristC1.Rotation)
		c0Wrist = CFrame.new(wristC0.Position) * rot
	end
	return c0Shoulder, c0Elbow, c0Wrist
end

local function effectiveTarget(arm: ArmState): any
	for _, layer in { "action", "hold" } :: { Layer } do
		local fn = arm.targets[layer]
		if fn then
			local ok, value = pcall(fn)
			if ok and (typeof(value) == "Vector3" or typeof(value) == "CFrame") then
				return value
			end
		end
	end
	return nil
end

local function step(dt: number)
	local cam = workspace.CurrentCamera
	if not cam or not character then
		return
	end
	local camCF = cam.CFrame
	local bob = Bob.offset()
	for side, arm in arms do
		local target = if enabled then effectiveTarget(arm) else nil
		local goal = if target then 1 else 0
		arm.weight += (goal - arm.weight) * Util.smooth(dt, BLEND_SPEED)
		if goal == 0 and arm.weight < 0.01 then
			if arm.weight ~= 0 or arm.targetLocal then
				restoreArm(arm)
			else
				arm.shoulder.origC0 = arm.shoulder.getC0()
				arm.elbow.origC0 = arm.elbow.getC0()
				arm.wrist.origC0 = arm.wrist.getC0()
			end
			continue
		end

		local sign = if side == "Right" then 1 else -1
		local targetPos: Vector3? = nil
		local targetRot: CFrame? = nil
		if typeof(target) == "CFrame" then
			targetPos = target.Position
			local cf = target :: CFrame
			targetRot = Arms.handRotation(side, cf.LookVector, cf.UpVector)
		elseif typeof(target) == "Vector3" then
			targetPos = target
		end

		-- Lissage en espace caméra (pas de traînée quand la caméra tourne).
		local goalLocal = if targetPos then camCF:PointToObjectSpace(targetPos) + bob else REST_LOCAL[side]
		local cur = arm.targetLocal or REST_LOCAL[side]
		cur = cur:Lerp(goalLocal, Util.smooth(dt, FOLLOW_SPEED))
		arm.targetLocal = cur
		local worldTarget = camCF:PointToWorldSpace(cur)

		local handRot: CFrame? = nil
		if targetRot then
			local localRot = camCF.Rotation:Inverse() * targetRot
			local r = if arm.rotLocal then arm.rotLocal:Lerp(localRot, Util.smooth(dt, ROT_SPEED)) else localRot
			arm.rotLocal = r
			handRot = camCF.Rotation * r
		else
			arm.rotLocal = nil
		end

		-- Coudes vers le bas et légèrement vers l'extérieur (asymétrie gauche/droite).
		local outward = if side == "Right" then 0.85 else 0.7
		local pole = -camCF.UpVector + camCF.RightVector * (outward * sign) + camCF.LookVector * 0.25
		local sh, el, wr = arm.shoulder, arm.elbow, arm.wrist
		local ok, c0s, c0e, c0w = pcall(
			Arms.solve,
			sh.part0.CFrame,
			sh.origC0,
			sh.getC1(),
			el.origC0,
			el.getC1(),
			wr.origC0,
			wr.getC1(),
			worldTarget,
			pole,
			handRot
		)
		if not ok or not c0s or not c0e then
			continue
		end
		local w = math.clamp(arm.weight, 0, 1)
		sh.setC0(sh.origC0:Lerp(c0s, w))
		el.setC0(el.origC0:Lerp(c0e, w))
		wr.setC0(if c0w then wr.origC0:Lerp(c0w, w) else wr.origC0)
		for _, j in { sh, el, wr } do
			j.setTransform(j.getTransform():Lerp(CFrame.identity, w))
		end
	end
end

-- Petite lumière locale qui suit la caméra pour éclairer les mains et ce qu'elles tiennent
-- (sans elle, l'ambiance très sombre les rend noires). Portée courte, n'existe que chez le joueur.
local handLight: BasePart? = nil
local function updateHandLight(visible: boolean)
	local cam = workspace.CurrentCamera
	if not visible or not cam then
		if handLight then
			(handLight :: BasePart).Parent = nil
		end
		return
	end
	if not handLight then
		local p = Util.part(Vector3.new(0.1, 0.1, 0.1), Color3.new(1, 1, 1), { Name = "EpiLumiereMains", Transparency = 1 })
		local light = Instance.new("PointLight")
		light.Range = 2.2 -- V1.3 : « éclairage trop puissant » → luminosité ÷ 2,6, portée réduite
		light.Brightness = 0.3
		light.Color = Color3.fromRGB(255, 244, 228)
		light.Shadows = false
		light.Parent = p
		handLight = p
	end
	local hl = handLight :: BasePart
	hl.CFrame = cam.CFrame * CFrame.new(0.2, 0.3, -0.6)
	if hl.Parent == nil then
		hl.Parent = Util.visualsFolder()
	end
end

local function renderVisibility()
	local any = false
	for _, arm in arms do
		if arm.weight > VISIBLE_WEIGHT then
			any = true
		end
	end
	updateHandLight(any)
	for _, arm in arms do
		local visible = arm.weight > VISIBLE_WEIGHT
		if #arm.hidden > 0 then
			-- Maillages du patron (hors personnage) : affichés seulement quand le bras est levé ;
			-- les parts R15 d'origine sont alors masquées. Bras baissé : la caméra gère ces
			-- dernières comme d'habitude (masquées en première personne).
			for _, p in arm.parts do
				if p.Parent then
					p.LocalTransparencyModifier = if visible then 0 else 1
				end
			end
			if visible then
				for _, p in arm.hidden do
					if p.Parent then
						p.LocalTransparencyModifier = 1
					end
				end
			end
		elseif visible then
			for _, p in arm.parts do
				if p.Parent then
					p.LocalTransparencyModifier = 0
				end
			end
		end
	end
end

local function clearSleeves()
	for _, s in sleeves do
		s:Destroy()
	end
	table.clear(sleeves)
end

local function teardown()
	for _, c in connections do
		c:Disconnect()
	end
	table.clear(connections)
	for _, arm in arms do
		pcall(restoreArm, arm)
	end
	table.clear(arms)
	clearSleeves()
	if handLight then
		(handLight :: BasePart):Destroy()
		handLight = nil
	end
	character = nil
end

-- Manches de tablier : recoloration LOCALE du haut et de l'avant-bras (non répliquée), avec un
-- vêtement (Shirt) éventuellement masqué localement pour que la couleur se voie ; remis à la fin.
local function buildSleeves(char: Model, arm: ArmState)
	if not sleeveColor then
		return
	end
	local upper = char:FindFirstChild(arm.side .. "UpperArm")
	local lower = char:FindFirstChild(arm.side .. "LowerArm")
	for _, part in { upper, lower } do
		if part and part:IsA("BasePart") then
			local p = part :: BasePart
			local orig = p.Color
			p.Color = sleeveColor :: Color3
			local marker = Instance.new("Folder")
			marker.Name = "EpiManche"
			marker.Destroying:Connect(function()
				if p.Parent then
					p.Color = orig
				end
			end)
			marker.Parent = p
			table.insert(sleeves, marker)
			if p:IsA("MeshPart") and (p :: MeshPart).TextureID ~= "" then
				local mp = p :: MeshPart
				local tex = mp.TextureID
				mp.TextureID = ""
				marker.Destroying:Connect(function()
					if mp.Parent then
						mp.TextureID = tex
					end
				end)
			end
		end
	end
end

local function setupArm(char: Model, side: Side): ArmState?
	local shoulder = findJoint(char, side .. "Shoulder")
	local elbow = findJoint(char, side .. "Elbow")
	local wrist = findJoint(char, side .. "Wrist")
	if not (shoulder and elbow and wrist) then
		return nil
	end
	-- Seuls l'avant-bras et la main sont rendus visibles : le haut du bras est trop près de l'objectif
	-- en première personne et masquerait la vue.
	local parts: { BasePart } = {}
	for _, n in { "LowerArm", "Hand" } do
		local p = char:FindFirstChild(side .. n)
		if p and p:IsA("BasePart") then
			table.insert(parts, p)
		end
	end
	return {
		side = side,
		shoulder = shoulder,
		elbow = elbow,
		wrist = wrist,
		parts = parts,
		hidden = {},
		weight = 0,
		targetLocal = nil,
		rotLocal = nil,
		targets = targets[side],
	}
end

local function patronFolder(): Instance?
	local assets = game:GetService("ReplicatedStorage"):FindFirstChild("Assets")
	return assets and assets:FindFirstChild("Patron")
end

-- Clone une pièce du patron et la soude à `part0` dans le repère `frame` (espace de part0).
-- `stretch` étire la pièce le long de son axe Y (longueur de l'avant-bras).
local function weldPiece(template: Instance?, part0: BasePart, frame: CFrame, stretch: number): MeshPart?
	if not (template and template:IsA("MeshPart")) then
		return nil
	end
	local offset = template:GetAttribute("OffsetArticulation")
	if typeof(offset) ~= "CFrame" then
		return nil
	end
	local p = template:Clone() :: MeshPart
	p.Anchored = false
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Massless = true
	p.LocalTransparencyModifier = 1
	local c0 = offset :: CFrame
	if stretch ~= 1 then
		local pos = c0.Position
		c0 = CFrame.new(pos.X, pos.Y * stretch, pos.Z) * c0.Rotation
		-- L'axe de longueur du maillage (Y du repère de conception) exprimé dans l'espace du MeshPart.
		local axis = c0.Rotation:VectorToObjectSpace(Vector3.yAxis)
		local function snap(v: number): number
			local m = math.abs(v)
			return if m < 1e-3 then 0 else m
		end
		local a = Vector3.new(snap(axis.X), snap(axis.Y), snap(axis.Z))
		local s = Vector3.one + a * (stretch - 1)
		p.Size = p.Size * s
	end
	p.CFrame = part0.CFrame * frame * c0
	local weld = Instance.new("Weld")
	weld.Name = "EpiPatronSoudure"
	weld.Part0 = part0
	weld.Part1 = p
	weld.C0 = frame * c0
	weld.C1 = CFrame.identity
	weld.Parent = p
	p.Parent = Util.visualsFolder()
	return p
end

-- Habille un bras avec les maillages du patron. Renvoie false (rien de créé) si un élément manque.
local function buildPatronArm(char: Model, arm: ArmState): boolean
	local folder = patronFolder()
	local pieces = PATRON_PIECES[arm.side]
	local lower = char:FindFirstChild(arm.side .. "LowerArm")
	local hand = char:FindFirstChild(arm.side .. "Hand")
	if not (folder and lower and lower:IsA("BasePart") and hand and hand:IsA("BasePart")) then
		return false
	end
	local elbowAtt = lower:FindFirstChild(arm.side .. "ElbowRigAttachment")
	local wristLowerAtt = lower:FindFirstChild(arm.side .. "WristRigAttachment")
	local wristHandAtt = hand:FindFirstChild(arm.side .. "WristRigAttachment")
	if not (elbowAtt and elbowAtt:IsA("Attachment") and wristLowerAtt and wristLowerAtt:IsA("Attachment")
		and wristHandAtt and wristHandAtt:IsA("Attachment")) then
		return false
	end
	-- Repère de l'avant-bras : origine au coude, Y du poignet vers le coude.
	local e = elbowAtt.CFrame
	local toElbow = e.Position - wristLowerAtt.Position
	local length = toElbow.Magnitude
	if length < 0.2 then
		return false
	end
	local yAxis = toElbow.Unit
	local xAxis = orth(e.RightVector, yAxis, Vector3.xAxis)
	local forearmFrame = CFrame.fromMatrix(e.Position, xAxis, yAxis, xAxis:Cross(yAxis))

	local created: { MeshPart } = {}
	local ok = true
	local h = weldPiece(folder:FindFirstChild(pieces.hand), hand, wristHandAtt.CFrame, 1)
	if h then
		table.insert(created, h)
	else
		ok = false
	end
	for _, name in pieces.forearm do
		local template = folder:FindFirstChild(name)
		local modelLength = template and template:GetAttribute("LongueurModele")
		local k = if typeof(modelLength) == "number" and modelLength > 0 then length / modelLength else 1
		local p = weldPiece(template, lower, forearmFrame, k)
		if p then
			table.insert(created, p)
		else
			ok = false
		end
	end
	if not ok then
		for _, p in created do
			p:Destroy()
		end
		return false
	end
	arm.hidden = arm.parts
	arm.parts = {}
	for _, p in created do
		table.insert(arm.parts, p)
		table.insert(sleeves, p)
	end
	return true
end

function Arms.attach(char: Model)
	teardown()
	local humanoid = char:WaitForChild("Humanoid", 10)
	if not humanoid or not humanoid:IsA("Humanoid") or humanoid.RigType ~= Enum.HumanoidRigType.R15 then
		return
	end
	char:WaitForChild("RightHand", 10)
	char:WaitForChild("LeftHand", 10)
	if char.Parent == nil then
		return
	end
	character = char
	-- Le haut (Shirt) recouvre la couleur des bras : masqué localement tant que les manches sont actives.
	if sleeveColor then
		local shirt = char:FindFirstChildOfClass("Shirt")
		if shirt then
			shirt.Parent = nil
			local marker = Instance.new("Folder")
			marker.Name = "EpiChemise"
			marker.Destroying:Connect(function()
				if char.Parent then
					shirt.Parent = char
				end
			end)
			marker.Parent = char
			table.insert(sleeves, marker)
		end
	end
	for _, side in { "Left", "Right" } :: { Side } do
		local arm = setupArm(char, side)
		if arm then
			arms[side] = arm
			if usePatronMeshes then
				local okMesh, built = pcall(buildPatronArm, char, arm)
				if not okMesh then
					Util.debugWarn("mains du patron", built)
				end
				if okMesh and built then
					continue
				end
			end
			-- Repli : avant-bras et mains affinés LOCALEMENT (taille du maillage seulement, articulations
			-- inchangées, non répliqué) pour qu'ils masquent moins la vue ; remis au démontage.
			for _, p in arm.parts do
				local orig = p.Size
				local isHand = p.Name:find("Hand") ~= nil
				local k = if isHand then HAND_SLIM else FOREARM_SLIM
				p.Size = Vector3.new(orig.X * k, orig.Y * (if isHand then HAND_LENGTH else 1), orig.Z * k)
				local marker = Instance.new("Folder")
				marker.Name = "EpiAffine"
				marker.Destroying:Connect(function()
					if p.Parent then
						p.Size = orig
					end
				end)
				marker.Parent = p
				table.insert(sleeves, marker)
			end
			local ok, err = pcall(buildSleeves, char, arm)
			if not ok then
				Util.debugWarn("manches", err)
			end
		end
	end
	table.insert(connections, RunService.PreSimulation:Connect(function(dt: number)
		local ok, err = pcall(step, dt)
		if not ok then
			Util.debugWarn("bras", err)
		end
	end))
	table.insert(connections, humanoid.Died:Connect(teardown))
	table.insert(connections, char.AncestryChanged:Connect(function()
		if char.Parent == nil then
			teardown()
		end
	end))
	if not renderBound then
		renderBound = true
		RunService:BindToRenderStep(RENDER_NAME, Enum.RenderPriority.Camera.Value + 1, renderVisibility)
	end
end

function Arms.detach()
	teardown()
end

function Arms.setTarget(side: Side, layer: Layer, fn: TargetFn?)
	targets[side][layer] = fn
end

function Arms.clearLayer(layer: Layer)
	for _, side in { "Left", "Right" } :: { Side } do
		Arms.setTarget(side, layer, nil)
	end
end

function Arms.hasAction(side: Side): boolean
	return targets[side].action ~= nil
end

function Arms.handCFrame(side: Side): CFrame?
	local char = character
	local hand = char and char:FindFirstChild(side .. "Hand")
	if hand and hand:IsA("BasePart") then
		return hand.CFrame
	end
	return nil
end

function Arms.handPosition(side: Side): Vector3?
	local cf = Arms.handCFrame(side)
	return if cf then cf.Position else nil
end

function Arms.setEnabled(on: boolean)
	enabled = on
end

-- Couleur des manches de tablier (nil = aucune). Appliqué au prochain personnage.
function Arms.setSleeves(color: Color3?, cuff: Color3?)
	sleeveColor = color
	cuffColor = cuff
end

-- Avant-bras / mains du patron en maillages (true par défaut). Appliqué au prochain personnage.
function Arms.setPatronMeshes(on: boolean)
	usePatronMeshes = on
end

function Arms.isR15(): boolean
	return next(arms) ~= nil
end

return Arms
