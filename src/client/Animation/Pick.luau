--!strict
-- CHOISIR EN VITRINE (spec V1.3 §2-3)
-- MiniGameStart pick : le joueur est placé et figé devant la vitrine `station`, la caméra passe en
-- gros plan (Scriptable) côté personnel. L'interface (autre module) gère le clic et la surbrillance.
-- ActionPlayed pick :
--   * success = true  : la main prend l'exemplaire (masqué localement) et l'article reste EN MAIN ;
--   * success = false : l'article choisi est soulevé puis reposé, petit geste de « non ».
-- Fin : retour en première personne et libération du joueur (aussi sur annulation / commande
-- annulée / mort / délai).

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Held = require(script.Parent.Held)
local Stations = require(script.Parent.Stations)
local Gestures = require(script.Parent.Gestures)
local Placement = require(script.Parent.Placement)

type Job = Util.Job
type Visual = Util.Visual

local Pick = {}

local PICK_TIMEOUT = 90

local function run(job: Job, payload: { [string]: any })
	Util.cancel("greet")
	local station = if type(payload.station) == "string" then payload.station else nil
	local token = Placement.lock(station)
	local lookAt = Placement.lookPoint(station)
	job:add(function()
		Arms.setTarget("Right", "action", nil)
		Arms.setTarget("Left", "action", nil)
		Placement.endCloseup(lookAt)
		Placement.release(token)
	end)
	job.data.station = station
	if not job:wait(0.18) then
		return
	end
	Placement.beginCloseup(station)

	-- Attente du choix (ActionPlayed pick) ; annulation via Animation.MiniGameClosed, commande
	-- annulée, nouvelle action ou délai.
	job:waitUntil(function()
		return job.data.result ~= nil or job.data.cancelled == true
	end, PICK_TIMEOUT)
	local result = job.data.result
	if not result or not job.alive then
		return
	end
	local productId = if type(result.productId) == "string" then result.productId else nil
	if not productId then
		return
	end
	local pid = productId :: string
	local src = Stations.productSource(pid, station)
	local target = if src then src.position else (lookAt or Gestures.camCF(Vector3.new(0.4, -0.5, -3)).Position)

	-- La main se tend vers l'article choisi.
	Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
		return target + Vector3.new(0, 0.1, 0)
	end))
	if not job:wait(0.3) then
		return
	end
	local v = Util.productCopy(pid)
	if not v then
		return
	end
	local copy = v :: Visual
	job:add(copy.model)
	if src then
		local source = src :: Stations.Source
		pcall(function()
			copy.model:ScaleTo(source.scale)
		end)
		Util.remeasure(copy)
		copy.model:PivotTo(source.cframe)
		source.hide()
	else
		Util.setCenter(copy, CFrame.new(target))
	end
	local lift = Util.getCenter(copy)
	if not job:tween(0.16, function(a)
		Util.setCenter(copy, lift * CFrame.new(0, 0.14 * Util.easeOut(a), 0))
	end, Util.linear) then
		return
	end

	if result.success == false then
		-- Mauvais article : on le repose et on fait « non ».
		job:spawn(function()
			Gestures.shakeNo(job, 0.75)
		end)
		job:wait(0.25)
		job:tween(0.22, function(a)
			Util.setCenter(copy, lift * CFrame.new(0, 0.14 * (1 - Util.easeInOut(a)), 0))
		end, Util.linear)
		if src then
			(src :: Stations.Source).show()
		end
		copy.model:Destroy()
		Arms.setTarget("Right", "action", nil)
		job:wait(0.5)
		return
	end

	-- Bon article : il vient dans la main (et y reste).
	Arms.setTarget("Right", "action", function()
		return Util.getCenter(copy).Position + Gestures.camDir(Vector3.new(0.1, -0.06, 0.05))
	end)
	Placement.endCloseup(lookAt)
	local template = Util.asset("Products", pid)
	local heldScale = Util.numberAttribute(template, "HeldScale") or 1
	local s0 = copy.model:GetScale()
	local biggest = math.max(copy.size.X, copy.size.Y, copy.size.Z)
	local endScale = s0 * heldScale
	if biggest * heldScale > Util.HELD_MAX_DIM then
		endScale = s0 * Util.HELD_MAX_DIM / biggest
	end
	if
		not Gestures.fly(job, copy, function()
			return Held.nextSlotWorld(copy) or Util.getCenter(copy)
		end, 0.5, 0.3, Util.easeInOut, endScale)
	then
		return
	end
	job:remove(copy.model)
	Held.add(pid, copy, src)
end

function Pick.start(payload: { [string]: any })
	Util.run("pick", function(job)
		run(job, payload)
	end)
end

function Pick.result(payload: { [string]: any })
	local job = Util.get("pick")
	if job and job.data.result == nil then
		job.data.result = payload
	end
end

-- Choix annulé par l'interface (fenêtre fermée sans choix).
function Pick.cancel()
	local job = Util.get("pick")
	if job and job.data.result == nil then
		job.data.cancelled = true
	end
end

return Pick
