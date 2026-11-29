--[[
	OpenChest.server.lua — ouverture du coffre par script (solution de secours sans animation FBX)

	Placement : Script (serveur) DANS le Model du coffre, qui contient deux MeshParts :
	    Chest_Base  (corps fixe)
	    Chest_Lid   (couvercle)

	Le couvercle pivote autour de la CHARNIÈRE (arête arrière-basse), pas autour du centre du mesh.
	Position de la charnière, par ordre de priorité :
	  1. une Attachment nommée "Hinge" placée dans Chest_Lid (recommandé : vous la placez/ajustez
	     dans Studio, sur l'axe des charnières dorées à l'arrière) ;
	  2. sinon, elle est calculée automatiquement (arrière du couvercle, en haut du corps)
	     et une Attachment "Hinge" est créée pour que vous puissiez la vérifier visuellement.
	Si la détection avant/arrière se trompe, mettez l'attribut "HingeBackSign" (nombre 1 ou -1)
	sur le Model pour forcer le côté.

	Le sens de rotation est choisi automatiquement : celui qui fait MONTER l'avant du couvercle.
	Attribut publié sur le Model : "IsOpen" (bool). Un ProximityPrompt est créé sur Chest_Base.
]]

local RunService = game:GetService("RunService")

local model = script.Parent
local base = model:WaitForChild("Chest_Base") :: BasePart
local lid = model:WaitForChild("Chest_Lid") :: BasePart

local CONFIG = {
	FPS = 30,
	ReferenceWidth = 5.21, -- largeur du couvercle exporté (studs) ; sert à l'échelle des valeurs ci-dessous
	HingeBelowBaseTop = 0.06, -- l'axe est 0,06 stud sous le haut des fûts de charnière (rayon du fût)
	PromptDistance = 10,
}

-- Mêmes courbes que l'animation Blender : {image_début, image_fin, angle_début, angle_fin, easing}
local OPEN_SEGS = {
	{ 1, 6, 0, 0, "lin" },
	{ 6, 9, 0, 5, "outQuad" }, -- anticipation
	{ 9, 12, 5, 0.3, "inQuad" },
	{ 12, 26, 0.3, 112, "outCubic" }, -- ouverture
	{ 26, 32, 112, 101, "inOutSine" }, -- rebond
	{ 32, 38, 101, 107, "inOutSine" },
	{ 38, 44, 107, 104.3, "inOutSine" },
	{ 44, 49, 104.3, 105, "inOutSine" }, -- stabilisation à 105°
}
local CLOSE_SEGS = {
	{ 1, 7, 105, 111, "outQuad" }, -- anticipation
	{ 7, 20, 111, 0, "inCubic" }, -- chute
	{ 20, 23, 0, 4, "outQuad" }, -- rebond
	{ 23, 26, 4, 0, "inQuad" },
	{ 26, 28, 0, 1, "outQuad" },
	{ 28, 30, 1, 0, "inQuad" },
}

local EASE = {
	lin = function(x) return x end,
	outQuad = function(x) return 1 - (1 - x) ^ 2 end,
	inQuad = function(x) return x * x end,
	outCubic = function(x) return 1 - (1 - x) ^ 3 end,
	inCubic = function(x) return x ^ 3 end,
	inOutSine = function(x) return 0.5 - 0.5 * math.cos(math.pi * x) end,
}

local function sizeAlong(size: Vector3, i: number): number
	return if i == 1 then size.X elseif i == 2 then size.Y else size.Z
end

local function halfExtentAlong(part: BasePart, dir: Vector3): number
	local cf, s = part.CFrame, part.Size
	return (math.abs(cf.RightVector:Dot(dir)) * s.X + math.abs(cf.UpVector:Dot(dir)) * s.Y
		+ math.abs(cf.LookVector:Dot(dir)) * s.Z) / 2
end

base.Anchored = true
lid.Anchored = true
local closedCF = lid.CFrame

-- Axes locaux du couvercle exprimés en monde : +X, +Y, +Z
local axes = { closedCF.RightVector, closedCF.UpVector, -closedCF.LookVector }
local upIdx, best = 1, -1
for i, v in axes do
	local d = math.abs(v:Dot(Vector3.yAxis))
	if d > best then
		best, upIdx = d, i
	end
end
local others = {}
for i = 1, 3 do
	if i ~= upIdx then
		table.insert(others, i)
	end
end
local widthIdx, depthIdx = others[1], others[2]
if sizeAlong(lid.Size, depthIdx) > sizeAlong(lid.Size, widthIdx) then
	widthIdx, depthIdx = depthIdx, widthIdx
end
local up = axes[upIdx]
if up.Y < 0 then
	up = -up
end
local widthAxis = axes[widthIdx] -- axe de la charnière (largeur du coffre)
local depthAxis = axes[depthIdx]

local hinge = lid:FindFirstChild("Hinge")
local hingePos: Vector3
if hinge and hinge:IsA("Attachment") then
	hingePos = hinge.WorldPosition
else
	-- Le moraillon pend à l'avant du couvercle : son centre est décalé vers l'avant
	-- par rapport à celui du corps -> l'arrière est du côté opposé.
	local diff = (lid.Position - base.Position):Dot(depthAxis)
	local backSign = if diff <= 0 then 1 else -1
	local override = model:GetAttribute("HingeBackSign")
	if typeof(override) == "number" and override ~= 0 then
		backSign = math.sign(override)
	end
	local scale = sizeAlong(lid.Size, widthIdx) / CONFIG.ReferenceWidth
	local baseTop = base.Position:Dot(up) + halfExtentAlong(base, up)
	local back = lid.Position + depthAxis * backSign * (sizeAlong(lid.Size, depthIdx) / 2)
	hingePos = back + up * ((baseTop - CONFIG.HingeBelowBaseTop * scale) - back:Dot(up))

	local att = Instance.new("Attachment")
	att.Name = "Hinge"
	att.Position = closedCF:PointToObjectSpace(hingePos)
	att.Parent = lid
	warn(("[OpenChest] Pas d'Attachment 'Hinge' : charnière calculée en %s. Vérifiez-la dans Studio."):format(
		tostring(hingePos)
	))
end

-- Repère de charnière : X = axe de rotation
local hingeCF = CFrame.fromMatrix(hingePos, widthAxis, up)
local lidOffset = hingeCF:ToObjectSpace(closedCF)

local function poseAt(angleDeg: number, sign: number): CFrame
	return hingeCF * CFrame.Angles(sign * math.rad(angleDeg), 0, 0) * lidOffset
end

-- Sens d'ouverture = celui qui fait monter le couvercle (donc il part vers l'arrière)
local openSign = if poseAt(10, 1).Position:Dot(up) > poseAt(10, -1).Position:Dot(up) then 1 else -1

local function setAngle(a: number)
	lid.CFrame = poseAt(a, openSign)
end

local function sample(segs, frame: number): number
	for _, s in segs do
		if frame <= s[2] then
			local x = math.clamp((frame - s[1]) / (s[2] - s[1]), 0, 1)
			return s[3] + (s[4] - s[3]) * EASE[s[5]](x)
		end
	end
	return segs[#segs][4]
end

-- Interaction joueur
local prompt = Instance.new("ProximityPrompt")
prompt.ObjectText = "Coffre"
prompt.ActionText = "Ouvrir"
prompt.MaxActivationDistance = CONFIG.PromptDistance
prompt.RequiresLineOfSight = false
prompt.Parent = base

local busy = false
local isOpen = false
model:SetAttribute("IsOpen", false)

local function play(segs)
	local last = segs[#segs][2]
	local t0 = os.clock()
	while true do
		local frame = 1 + (os.clock() - t0) * CONFIG.FPS
		if frame >= last then
			setAngle(segs[#segs][4])
			break
		end
		setAngle(sample(segs, frame))
		RunService.Heartbeat:Wait()
	end
end

local function setOpen(open: boolean)
	if busy or open == isOpen then
		return
	end
	busy = true
	prompt.Enabled = false
	play(if open then OPEN_SEGS else CLOSE_SEGS)
	isOpen = open
	model:SetAttribute("IsOpen", open)
	prompt.ActionText = if open then "Fermer" else "Ouvrir"
	prompt.Enabled = true
	busy = false
end

prompt.Triggered:Connect(function()
	setOpen(not isOpen)
end)

-- Pilotage depuis d'autres scripts : model:SetAttribute("RequestOpen", true/false)
model:GetAttributeChangedSignal("RequestOpen"):Connect(function()
	local want = model:GetAttribute("RequestOpen")
	if typeof(want) == "boolean" then
		task.spawn(setOpen, want)
	end
end)

setAngle(0)
