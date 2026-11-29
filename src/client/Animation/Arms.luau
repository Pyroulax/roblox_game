--!strict
-- Bras R15 visibles en première personne, posés par cinématique inverse à deux os.
-- Les poses modifient le « C0 » des articulations d'épaule et de coude (Motor6D.C0, ou
-- Attachment0.CFrame pour une AnimationConstraint) et neutralisent leur Transform (Animator),
-- avec un poids interpolé : poids 0 = articulations rendues exactement à leur valeur d'origine.
-- Client uniquement (ces propriétés ne se répliquent pas) ; ignoré proprement en R6.
--
-- Couches de cibles par bras : « action » (prioritaire) puis « hold » (porter les articles).
-- Une cible est une fonction qui renvoie une position monde (centre de la main) ou nil.

local RunService = game:GetService("RunService")

local Util = require(script.Parent.Util)
local Bob = require(script.Parent.Bob)

local Arms = {}

export type Side = "Left" | "Right"
export type Layer = "action" | "hold"
type TargetFn = () -> Vector3?

-- Une articulation générique : Motor6D ou AnimationConstraint.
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
	weight: number,
	targetLocal: Vector3?, -- cible lissée, en espace caméra
	targets: { [Layer]: TargetFn? },
}

local BLEND_SPEED = 7 -- vitesse d'interpolation du poids (1/s)
local FOLLOW_SPEED = 14 -- lissage de la cible
local VISIBLE_WEIGHT = 0.05 -- au-delà, le bras est rendu visible en première personne

-- Positions de repos de la main (espace caméra) d'où les bras « montent » dans le champ.
local REST_LOCAL = {
	Left = Vector3.new(-0.7, -2.3, -0.3),
	Right = Vector3.new(0.7, -2.3, -0.3),
}

local arms: { [Side]: ArmState } = {}
-- Cibles conservées hors du personnage (survivent au respawn).
local targets: { [Side]: { [Layer]: TargetFn? } } = { Left = {}, Right = {} }
local character: Model? = nil
local enabled = true
local connections: { RBXScriptConnection } = {}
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
	for _, j in { arm.shoulder, arm.elbow } do
		pcall(j.setC0, j.origC0)
	end
	arm.weight = 0
	arm.targetLocal = nil
end

-- Rotation qui amène le repère de repos d'un os (direction `restVec`, pôle `restPole`, en espace
-- articulation) sur la direction monde `dir` avec le pôle monde `pole`.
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

-- Résout les C0 d'épaule et de coude pour amener le centre de la main en `target`.
-- Renvoie (C0 épaule, C0 coude) ou nil.
function Arms.solve(
	torsoCF: CFrame,
	shoulderC0: CFrame,
	shoulderC1: CFrame,
	elbowC0: CFrame,
	elbowC1: CFrame,
	wristC0: CFrame,
	wristC1: CFrame,
	target: Vector3,
	pole: Vector3
): (CFrame?, CFrame?)
	-- Vecteurs de repos, en espace articulation (Transform = identité).
	local restUpper = (shoulderC1:Inverse() * elbowC0).Position
	local restLower = (elbowC1:Inverse() * wristC0 * wristC1:Inverse()).Position
	local l1, l2 = restUpper.Magnitude, restLower.Magnitude
	if l1 < 1e-3 or l2 < 1e-3 then
		return nil, nil
	end
	local restPoleUpper = shoulderC1:VectorToObjectSpace(Vector3.zAxis)
	local restPoleLower = elbowC1:VectorToObjectSpace(Vector3.zAxis)

	local s = (torsoCF * shoulderC0).Position
	local toTarget = target - s
	local dist = math.clamp(toTarget.Magnitude, math.abs(l1 - l2) + 0.05, (l1 + l2) * 0.999)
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
	return c0Shoulder, c0Elbow
end

local function effectiveTarget(arm: ArmState): Vector3?
	for _, layer in { "action", "hold" } :: { Layer } do
		local fn = arm.targets[layer]
		if fn then
			local ok, pos = pcall(fn)
			if ok and typeof(pos) == "Vector3" then
				return pos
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
				-- Au repos : on mémorise les C0 courants (mise à l'échelle de l'avatar, etc.).
				arm.shoulder.origC0 = arm.shoulder.getC0()
				arm.elbow.origC0 = arm.elbow.getC0()
			end
			continue
		end

		-- Cible lissée en espace caméra (pas de traînée quand la caméra tourne).
		local goalLocal = if target then camCF:PointToObjectSpace(target) + bob else REST_LOCAL[side]
		local cur = arm.targetLocal or REST_LOCAL[side]
		cur = cur:Lerp(goalLocal, Util.smooth(dt, FOLLOW_SPEED))
		arm.targetLocal = cur
		local worldTarget = camCF:PointToWorldSpace(cur)

		local sign = if side == "Right" then 1 else -1
		local pole = (-camCF.UpVector + camCF.RightVector * (0.6 * sign) + camCF.LookVector * 0.15)
		local sh, el, wr = arm.shoulder, arm.elbow, arm.wrist
		local ok, c0s, c0e = pcall(
			Arms.solve,
			sh.part0.CFrame,
			sh.origC0,
			sh.getC1(),
			el.origC0,
			el.getC1(),
			wr.getC0(),
			wr.getC1(),
			worldTarget,
			pole
		)
		if not ok or not c0s or not c0e then
			continue
		end
		local w = math.clamp(arm.weight, 0, 1)
		sh.setC0(sh.origC0:Lerp(c0s, w))
		el.setC0(el.origC0:Lerp(c0e, w))
		for _, j in { sh, el, wr } do
			j.setTransform(j.getTransform():Lerp(CFrame.identity, w))
		end
	end
end

-- Après le contrôleur de transparence de la caméra : bras visibles quand ils sont posés.
local function renderVisibility()
	for _, arm in arms do
		if arm.weight > VISIBLE_WEIGHT then
			for _, p in arm.parts do
				if p.Parent then
					p.LocalTransparencyModifier = 0
				end
			end
		end
	end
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
	character = nil
end

local function setupArm(char: Model, side: Side): ArmState?
	local shoulder = findJoint(char, side .. "Shoulder")
	local elbow = findJoint(char, side .. "Elbow")
	local wrist = findJoint(char, side .. "Wrist")
	if not (shoulder and elbow and wrist) then
		return nil
	end
	local parts: { BasePart } = {}
	for _, n in { "UpperArm", "LowerArm", "Hand" } do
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
		weight = 0,
		targetLocal = nil,
		targets = targets[side],
	}
end

-- (Ré)initialise pour un personnage. Les cibles déjà réglées sont conservées.
function Arms.attach(char: Model)
	teardown()
	local humanoid = char:WaitForChild("Humanoid", 10)
	if not humanoid or not humanoid:IsA("Humanoid") or humanoid.RigType ~= Enum.HumanoidRigType.R15 then
		return -- R6 ou personnage inhabituel : pas de bras procéduraux
	end
	char:WaitForChild("RightHand", 10)
	char:WaitForChild("LeftHand", 10)
	if char.Parent == nil then
		return
	end
	character = char
	for _, side in { "Left", "Right" } :: { Side } do
		local arm = setupArm(char, side)
		if arm then
			arms[side] = arm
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
	targets[side][layer] = fn -- partagé avec l'état du bras ; conservé au respawn
end

function Arms.clearLayer(layer: Layer)
	for _, side in { "Left", "Right" } :: { Side } do
		Arms.setTarget(side, layer, nil)
	end
end

-- Position monde actuelle d'une main (nil si indisponible).
function Arms.handPosition(side: Side): Vector3?
	local char = character
	local hand = char and char:FindFirstChild(side .. "Hand")
	if hand and hand:IsA("BasePart") then
		return hand.Position
	end
	return nil
end

-- Point devant la caméra (espace caméra -> monde), utile pour les cibles « en vue ».
function Arms.cameraPoint(offset: Vector3): Vector3?
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	return cam.CFrame:PointToWorldSpace(offset)
end

function Arms.setEnabled(on: boolean)
	enabled = on
end

function Arms.isR15(): boolean
	return next(arms) ~= nil
end

return Arms
