--!strict
-- Placement aux postes (spec V1.3 §3) : le joueur glisse jusqu'au `stand` du poste en ~0,2 s,
-- tourné vers `look`, il est figé (WalkSpeed / saut à 0, restaurés ensuite) et la caméra est
-- orientée vers `look`. Gros plan pour le choix en vitrine (« pick ») : caméra Scriptable qui
-- cadre la vitrine depuis le côté personnel, puis retour en première personne.
-- Tout est local au client ; le serveur reste autoritaire (il vérifie la distance au poste).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Util = require(script.Parent.Util)

local Placement = {}

local GLIDE_MIN, GLIDE_MAX = 0.15, 0.25
local CAMERA_TURN = 0.28
local CLOSEUP_IN, CLOSEUP_OUT = 0.35, 0.3
local CAMERA_BIND = "EpiPlacementCamera"

type Saved = {
	humanoid: Humanoid,
	walkSpeed: number,
	jumpPower: number,
	jumpHeight: number,
}

local saved: Saved? = nil
local currentToken = 0
local lockedToken: number? = nil
local glideConn: RBXScriptConnection? = nil
local cameraBound = false

-- Gros plan
local closeupActive = false
local panAmount = 0 -- défilement horizontal du gros plan (-1..1)
local closeupConn: RBXScriptConnection? = nil
local previousCameraType: Enum.CameraType? = nil

local function stationConfig(station: string?): { stand: Vector3, look: Vector3 }?
	if not station then
		return nil
	end
	local stations = (GameConfig :: any).Stations
	local cfg = stations and stations[station]
	if type(cfg) == "table" and typeof(cfg.stand) == "Vector3" and typeof(cfg.look) == "Vector3" then
		return cfg
	end
	return nil
end

function Placement.lookPoint(station: string?): Vector3?
	local cfg = stationConfig(station)
	return if cfg then cfg.look else nil
end

local function characterParts(): (Humanoid?, BasePart?)
	local char = Players.LocalPlayer.Character
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	local root = humanoid and humanoid.RootPart
	if humanoid and humanoid.Health > 0 and root then
		return humanoid, root
	end
	return nil, nil
end

local function unbindCamera()
	if cameraBound then
		cameraBound = false
		RunService:UnbindFromRenderStep(CAMERA_BIND)
	end
end

local function stopGlide()
	if glideConn then
		glideConn:Disconnect()
		glideConn = nil
	end
	unbindCamera()
end

local function restoreHumanoid()
	local s = saved
	saved = nil
	if s and s.humanoid.Parent then
		s.humanoid.WalkSpeed = s.walkSpeed
		s.humanoid.JumpPower = s.jumpPower
		s.humanoid.JumpHeight = s.jumpHeight
	end
end

-- Oriente progressivement la caméra (mode normal) vers un point, après le module caméra.
local function turnCamera(look: Vector3, duration: number)
	unbindCamera()
	local cam = workspace.CurrentCamera
	if not cam then
		return
	end
	local fromLook = cam.CFrame.LookVector
	local t = 0
	cameraBound = true
	RunService:BindToRenderStep(CAMERA_BIND, Enum.RenderPriority.Camera.Value + 2, function(dt: number)
		if closeupActive then
			return
		end
		t += dt
		local a = Util.easeInOut(math.min(t / duration, 1))
		local c = workspace.CurrentCamera
		if not c then
			return
		end
		local pos = c.CFrame.Position
		local toLook = (look - pos)
		if toLook.Magnitude < 1e-3 then
			return
		end
		local dir = fromLook:Lerp(toLook.Unit, a)
		if dir.Magnitude > 1e-3 then
			c.CFrame = CFrame.lookAt(pos, pos + dir.Unit)
		end
		if a >= 1 then
			unbindCamera()
		end
	end)
end

-- Place et fige le joueur au poste. Renvoie un jeton à passer à `release`.
function Placement.lock(station: string?): number
	currentToken += 1
	local token = currentToken
	local cfg = stationConfig(station)
	local humanoid, root = characterParts()
	if not cfg or not humanoid or not root then
		lockedToken = token
		return token
	end
	local h = humanoid :: Humanoid
	local r = root :: BasePart
	-- Valeurs d'origine mémorisées une seule fois (un nouveau verrou ne les écrase pas par des zéros).
	if not saved or saved.humanoid ~= h then
		restoreHumanoid()
		saved = { humanoid = h, walkSpeed = h.WalkSpeed, jumpPower = h.JumpPower, jumpHeight = h.JumpHeight }
	end
	h.WalkSpeed = 0
	h.JumpPower = 0
	h.JumpHeight = 0
	lockedToken = token

	-- Glissement horizontal (la hauteur actuelle est conservée : pas de saut visible).
	stopGlide()
	local from = r.CFrame
	local y = from.Position.Y
	local targetPos = Vector3.new(cfg.stand.X, y, cfg.stand.Z)
	local flatLook = Vector3.new(cfg.look.X, y, cfg.look.Z)
	if (flatLook - targetPos).Magnitude < 1e-3 then
		flatLook = targetPos + from.LookVector
	end
	local target = CFrame.lookAt(targetPos, flatLook)
	local dist = (targetPos - from.Position).Magnitude
	local duration = math.clamp(dist / 12, GLIDE_MIN, GLIDE_MAX)
	if dist < 8 then
		local t = 0
		glideConn = RunService.Heartbeat:Connect(function(dt: number)
			if not r.Parent then
				stopGlide()
				return
			end
			t += dt
			local a = Util.easeInOut(math.min(t / duration, 1))
			r.CFrame = from:Lerp(target, a)
			r.AssemblyLinearVelocity = Vector3.zero
			if a >= 1 and glideConn then
				glideConn:Disconnect()
				glideConn = nil
			end
		end)
	end
	turnCamera(cfg.look, CAMERA_TURN)
	return token
end

-- Libère le joueur (seulement si `token` est le verrou courant ; nil = libération forcée).
function Placement.release(token: number?)
	if token ~= nil and token ~= lockedToken then
		return
	end
	lockedToken = nil
	stopGlide()
	restoreHumanoid()
end

function Placement.isLocked(): boolean
	return lockedToken ~= nil
end

----------------------------------------------------------------------------------------------------
-- Gros plan sur une vitrine
----------------------------------------------------------------------------------------------------

local function closeupCFrame(station: string?): CFrame?
	local cfg = stationConfig(station)
	if not cfg then
		return nil
	end
	local look = cfg.look
	local toStand = Vector3.new(cfg.stand.X - look.X, 0, cfg.stand.Z - look.Z)
	local dir = if toStand.Magnitude > 1e-3 then toStand.Unit else Vector3.new(0, 0, -1)
	local high = look.Y > 4.5 -- étagère murale à hauteur des yeux
	-- Le joueur se penche au-dessus du plan de travail : caméra plus haute et plus avancée vers la vitrine.
	local dist = if high then 2.6 else 1.9
	local up = if high then 0.35 else 1.95
	local pos = look + dir * dist + Vector3.new(0, up, 0)
	return CFrame.lookAt(pos, look)
end

local function headCFrame(lookAt: Vector3?): CFrame?
	local char = Players.LocalPlayer.Character
	local head = char and char:FindFirstChild("Head")
	if not head or not head:IsA("BasePart") then
		return nil
	end
	local pos = head.Position + Vector3.new(0, 0.2, 0)
	local cam = workspace.CurrentCamera
	local target = lookAt or (if cam then pos + cam.CFrame.LookVector else pos + Vector3.new(0, 0, -1))
	return CFrame.lookAt(pos, target)
end

-- Caméra Scriptable cadrant la vitrine `station`.
function Placement.beginCloseup(station: string?)
	local goal = closeupCFrame(station)
	local cam = workspace.CurrentCamera
	if not goal or not cam then
		return
	end
	if closeupConn then
		closeupConn:Disconnect()
		closeupConn = nil
	end
	if not closeupActive then
		previousCameraType = cam.CameraType
	end
	closeupActive = true
	panAmount = 0
	unbindCamera()
	local from = cam.CFrame
	cam.CameraType = Enum.CameraType.Scriptable
	local t = 0
	local g = goal :: CFrame
	closeupConn = RunService.RenderStepped:Connect(function(dt: number)
		t += dt
		local a = Util.easeInOut(math.min(t / CLOSEUP_IN, 1))
		local c = workspace.CurrentCamera
		if c then
			-- Souris à gauche/droite : la caméra glisse et pivote légèrement de ce côté,
			-- pour atteindre les articles aux extrémités de la vitrine.
			local mx = 0
			local vs = c.ViewportSize
			if vs.X > 0 then
				mx = math.clamp(game:GetService("UserInputService"):GetMouseLocation().X / vs.X * 2 - 1, -1, 1)
			end
			-- Défilement par les bords : souris dans les 20 % de gauche/droite = la vue glisse de ce côté
			-- et RESTE décalée quand la souris revient vers l'article (pour pouvoir cliquer dessus).
			if math.abs(mx) > 0.6 then
				panAmount = math.clamp(panAmount + math.sign(mx) * dt * 1.4 * ((math.abs(mx) - 0.6) / 0.4), -1, 1)
			end
			local m = panAmount
			-- glissement horizontal + rotation autour de la verticale du monde (pas de roulis quand on regarde vers le bas)
			local right = Vector3.new(g.RightVector.X, 0, g.RightVector.Z)
			right = if right.Magnitude > 1e-3 then right.Unit else Vector3.xAxis
			local target = CFrame.new(g.Position + right * (m * 3.5)) * CFrame.fromAxisAngle(Vector3.yAxis, -m * 0.5) * g.Rotation
			c.CFrame = from:Lerp(target, a)
		end
	end)
end

-- Retour en première personne (glissement vers la tête, puis caméra normale).
function Placement.endCloseup(lookAt: Vector3?)
	if not closeupActive then
		return
	end
	if closeupConn then
		closeupConn:Disconnect()
		closeupConn = nil
	end
	local cam = workspace.CurrentCamera
	if not cam then
		closeupActive = false
		return
	end
	local from = cam.CFrame
	local t = 0
	closeupConn = RunService.RenderStepped:Connect(function(dt: number)
		t += dt
		local a = Util.easeInOut(math.min(t / CLOSEUP_OUT, 1))
		local c = workspace.CurrentCamera
		local goal = headCFrame(lookAt)
		if c and goal then
			c.CFrame = from:Lerp(goal, a)
		end
		if a >= 1 then
			if closeupConn then
				closeupConn:Disconnect()
				closeupConn = nil
			end
			closeupActive = false
			if c then
				c.CameraType = previousCameraType or Enum.CameraType.Custom
				if goal then
					c.CFrame = goal
				end
			end
			previousCameraType = nil
		end
	end)
end

function Placement.inCloseup(): boolean
	return closeupActive
end

-- Remise à zéro immédiate (commande annulée, mort, changement de phase).
function Placement.reset()
	if closeupConn then
		closeupConn:Disconnect()
		closeupConn = nil
	end
	if closeupActive then
		closeupActive = false
		local cam = workspace.CurrentCamera
		if cam then
			cam.CameraType = previousCameraType or Enum.CameraType.Custom
		end
		previousCameraType = nil
	end
	Placement.release(nil)
end

return Placement
