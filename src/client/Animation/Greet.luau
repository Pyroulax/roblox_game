--!strict
-- PRISE DE COMMANDE (ActionPlayed orderTaken) : petit salut de la main droite, puis un carnet
-- apparaît dans la main gauche et la droite y griffonne avec un crayon ; tout redescend ensuite.

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Gestures = require(script.Parent.Gestures)

type Job = Util.Job
type Visual = Util.Visual

local Greet = {}

local function makePad(): Visual?
	local model = Instance.new("Model")
	local page = Util.part(Vector3.new(0.3, 0.015, 0.4), Color3.fromRGB(250, 248, 240), { Name = "Page" })
	page.Parent = model
	local cover = Util.part(Vector3.new(0.31, 0.03, 0.07), Color3.fromRGB(165, 196, 58), { Name = "Reliure" })
	cover.CFrame = CFrame.new(0, 0.008, -0.17)
	cover.Parent = model
	for i = 1, 3 do
		local line = Util.part(Vector3.new(0.2, 0.017, 0.008), Color3.fromRGB(150, 160, 190), { Name = "Ligne" })
		line.CFrame = CFrame.new(-0.02, 0.001, -0.08 + i * 0.07)
		line.Parent = model
	end
	model.PrimaryPart = page
	return Util.wrap(model, "Carnet")
end

local function makePencil(): Visual?
	local model = Instance.new("Model")
	local body = Util.part(Vector3.new(0.24, 0.03, 0.03), Color3.fromRGB(240, 196, 60), { Shape = Enum.PartType.Cylinder })
	body.Parent = model
	local tip = Util.part(Vector3.new(0.04, 0.02, 0.02), Color3.fromRGB(40, 40, 40), { Shape = Enum.PartType.Cylinder })
	tip.CFrame = CFrame.new(-0.13, 0, 0)
	tip.Parent = model
	model.PrimaryPart = body
	return Util.wrap(model, "Crayon")
end

local function run(job: Job)
	job:add(function()
		Arms.setTarget("Left", "action", nil)
		Arms.setTarget("Right", "action", nil)
	end)
	-- Salut : main ouverte, paume vers le client, petits balancements du poignet.
	local t0 = os.clock()
	Arms.setTarget("Right", "action", function()
		local t = os.clock() - t0
		local sway = math.sin(t * 10) * 0.12
		local p = Gestures.camCF(Vector3.new(0.6 + sway, -0.15, -1.35)).Position
		local fingers = Gestures.camDir(Vector3.new(sway * 1.5, 1, -0.15))
		local palm = Gestures.camDir(Vector3.new(0, 0, -1))
		return Arms.grip(p, fingers, palm)
	end)
	if not job:wait(0.9) then
		return
	end
	Arms.setTarget("Right", "action", nil)

	-- Carnet et crayon
	local pad = makePad()
	local pencil = makePencil()
	if not pad or not pencil then
		return
	end
	local pv, cv = pad :: Visual, pencil :: Visual
	job:add(pv.model)
	job:add(cv.model)
	local padLocal = Vector3.new(-0.2, -0.62, -1.6)
	local raise = 0
	local function padCF(): CFrame
		return Gestures.camCF(padLocal + Vector3.new(0, -0.7 * (1 - raise), 0), CFrame.Angles(math.rad(50), math.rad(12), 0))
	end
	local scribble = 0
	local function pencilCF(): CFrame
		local w = math.sin(scribble * 18) * 0.05
		local p = padCF() * CFrame.new(w, 0.07 + math.abs(math.sin(scribble * 9)) * 0.02, 0.02 + scribble * 0.02 % 0.12)
		return p * CFrame.Angles(0, math.rad(-35), math.rad(-30))
	end
	local conn = job:add(game:GetService("RunService").RenderStepped:Connect(function()
		Util.setCenter(pv, padCF())
		Util.setCenter(cv, pencilCF())
	end))
	-- main gauche sous le carnet (paume vers le haut), pour ne pas cacher la page
	Arms.setTarget("Left", "action", function()
		local c = padCF()
		local p = c * CFrame.new(-0.08, -0.16, 0.16)
		return Arms.grip(p.Position, c.LookVector, c.UpVector)
	end)
	Arms.setTarget("Right", "action", function()
		local c = pencilCF()
		return Arms.grip(c.Position + c.RightVector * 0.1 + Vector3.new(0, 0.05, 0), -c.RightVector, -Gestures.camDir(Vector3.xAxis))
	end)
	if not job:tween(0.3, function(a)
		raise = Util.easeOutBack(a)
	end, Util.linear) then
		return
	end
	local t1 = os.clock()
	while job.alive and os.clock() - t1 < 1.1 do
		scribble = os.clock() - t1
		task.wait()
	end
	if not job:tween(0.3, function(a)
		raise = 1 - Util.easeIn(a)
	end, Util.linear) then
		return
	end
	conn:Disconnect()
end

function Greet.play()
	Util.run("greet", run)
end

return Greet
