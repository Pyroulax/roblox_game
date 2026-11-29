--!strict
-- Léger balancement à la marche : décalage (espace caméra) appliqué aux mains et aux articles
-- tenus, plus un très léger Humanoid.CameraOffset. Désactivable :
--   Animation.SetWalkBob(false)  ou  attribut booléen `EpiWalkBob = false` sur le LocalPlayer.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Bob = {}

local AMPLITUDE_HANDS = Vector3.new(0.035, 0.03, 0)
local AMPLITUDE_CAMERA = 0.035
local FREQUENCY = 1.6 -- pas par seconde à vitesse de marche normale (cycle complet = 2 pas)

local enabled = true
local phase = 0
local intensity = 0
local current = Vector3.zero
local conn: RBXScriptConnection? = nil
local touchedHumanoid: Humanoid? = nil

local function isEnabled(): boolean
	local attr = Players.LocalPlayer:GetAttribute("EpiWalkBob")
	return enabled and attr ~= false
end

local function resetCamera()
	local h = touchedHumanoid
	if h and h.Parent then
		h.CameraOffset = Vector3.zero
	end
	touchedHumanoid = nil
end

local function update(dt: number)
	local char = Players.LocalPlayer.Character
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	local speed = 0
	if humanoid and isEnabled() and humanoid.FloorMaterial ~= Enum.Material.Air then
		local root = humanoid.RootPart
		if root then
			local v = root.AssemblyLinearVelocity
			speed = Vector3.new(v.X, 0, v.Z).Magnitude
		end
	end
	local walkSpeed = if humanoid and humanoid.WalkSpeed > 0 then humanoid.WalkSpeed else 16
	local goal = math.clamp(speed / walkSpeed, 0, 1)
	intensity += (goal - intensity) * (1 - math.exp(-dt * 8))
	phase += dt * FREQUENCY * math.pi * math.max(goal, 0.2)
	if intensity < 0.005 then
		current = Vector3.zero
		resetCamera()
		return
	end
	current = Vector3.new(
		math.sin(phase) * AMPLITUDE_HANDS.X,
		-math.abs(math.cos(phase)) * AMPLITUDE_HANDS.Y,
		0
	) * intensity
	if humanoid then
		touchedHumanoid = humanoid
		humanoid.CameraOffset = Vector3.new(0, -math.abs(math.cos(phase)) * AMPLITUDE_CAMERA * intensity, 0)
	end
end

function Bob.start()
	if conn then
		return
	end
	conn = RunService.RenderStepped:Connect(update)
end

function Bob.offset(): Vector3
	return current
end

function Bob.setEnabled(on: boolean)
	enabled = on
	if not on then
		current = Vector3.zero
		intensity = 0
		resetCamera()
	end
end

return Bob
