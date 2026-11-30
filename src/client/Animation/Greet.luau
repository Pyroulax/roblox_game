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
		-- écriture qui apparaît au fil du griffonnage (rendue visible dans run)
		local ink = Util.part(Vector3.new(0.17, 0.02, 0.012), Color3.fromRGB(30, 40, 90), { Name = "Encre" .. i })
		ink.CFrame = CFrame.new(-0.035, 0.002, -0.095 + i * 0.07)
		ink.Transparency = 1
		ink.Parent = model
	end
	model.PrimaryPart = page
	return Util.wrap(model, "Carnet")
end

local function makePencil(): Visual?
	local model = Instance.new("Model")
	local body = Util.part(Vector3.new(0.34, 0.035, 0.035), Color3.fromRGB(240, 196, 60), { Shape = Enum.PartType.Cylinder })
	body.Parent = model
	local tip = Util.part(Vector3.new(0.04, 0.02, 0.02), Color3.fromRGB(40, 40, 40), { Shape = Enum.PartType.Cylinder })
	tip.CFrame = CFrame.new(-0.18, 0, 0)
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
	-- Carnet bien au centre, incliné vers le regard, pour voir l'écriture apparaître.
	local padLocal = Vector3.new(-0.22, -0.18, -1.55)
	local raise = 0
	local function padCF(): CFrame
		return Gestures.camCF(padLocal + Vector3.new(0, -0.7 * (1 - raise), 0), CFrame.Angles(math.rad(62), math.rad(6), 0))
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
	-- main gauche : bas du carnet, côté gauche (ne passe plus devant la page)
	Arms.setTarget("Left", "action", function()
		local c = padCF()
		local p = c * CFrame.new(-0.2, -0.05, 0.22)
		return Arms.grip(p.Position, c.LookVector, -c.RightVector)
	end)
	Arms.setTarget("Right", "action", function()
		local c = pencilCF()
		-- main tenue en bas à droite du crayon : l'avant-bras passe sous le carnet, la page reste visible
		local cam = workspace.CurrentCamera
		local r = if cam then cam.CFrame.RightVector else c.RightVector
		return Arms.grip(c.Position + r * 0.3 + Vector3.new(0, -0.22, 0), -c.RightVector, -Gestures.camDir(Vector3.xAxis))
	end)
	if not job:tween(0.3, function(a)
		raise = Util.easeOutBack(a)
	end, Util.linear) then
		return
	end
	local t1 = os.clock()
	while job.alive and os.clock() - t1 < 1.4 do
		scribble = os.clock() - t1
		for i = 1, 3 do
			local ink = pv.model:FindFirstChild("Encre" .. i, true)
			if ink and ink:IsA("BasePart") then
				ink.Transparency = if scribble > (i - 1) * 0.42 + 0.15 then 0 else 1
			end
		end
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
