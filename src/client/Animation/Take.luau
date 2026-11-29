--!strict
-- PRENDRE (ActionPlayed take : mozzarella, lasagnes, tapenades)
-- La main se tend vers l'exemplaire réel (vitrine / étagère), le saisit (il est masqué localement
-- pendant le geste), puis l'objet rejoint le plateau tenu en bas de l'écran avec un léger arc.
-- L'exemplaire réapparaît ensuite ; le serveur met à jour la vitrine selon le stock.

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Held = require(script.Parent.Held)
local Stations = require(script.Parent.Stations)
local Gestures = require(script.Parent.Gestures)

type Job = Util.Job
type Visual = Util.Visual

local Take = {}

local REAPPEAR_DELAY = 1.6

local function run(job: Job, productId: string, station: string?)
	Util.cancel("greet")
	job:add(function()
		Arms.setTarget("Right", "action", nil)
	end)
	local src = Stations.productSource(productId, station)
	local target = if src then src.position else Gestures.camCF(Vector3.new(0.5, -0.5, -3)).Position

	-- Anticipation puis main tendue, paume vers le bas.
	Arms.setTarget("Right", "action", function()
		return Gestures.camCF(Vector3.new(0.55, -0.5, -0.95)).Position
	end)
	if not job:wait(0.12) then
		return
	end
	Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
		return target + Vector3.new(0, 0.12, 0)
	end))
	if not job:wait(0.32) then
		return
	end

	local v = Util.productCopy(productId)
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
		task.delay(REAPPEAR_DELAY, source.show)
	else
		Util.setCenter(copy, CFrame.new(target))
	end
	-- petite saisie : l'objet se soulève avec la main
	local lift = Util.getCenter(copy)
	if not job:tween(0.14, function(a)
		Util.setCenter(copy, lift * CFrame.new(0, 0.12 * Util.easeOut(a), 0))
	end, Util.linear) then
		return
	end
	Arms.setTarget("Right", "action", function()
		return Util.getCenter(copy).Position + Gestures.camDir(Vector3.new(0.1, -0.06, 0.05))
	end)

	-- Échelle finale sur le plateau
	local template = Util.asset("Products", productId)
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
		end, 0.55, 0.35, Util.easeInOut, endScale)
	then
		return
	end
	job:remove(copy.model)
	Held.add(productId, copy)
end

function Take.play(payload: { [string]: any })
	local productId = if type(payload.productId) == "string" then payload.productId else nil
	if not productId or payload.success == false then
		return
	end
	local station = if type(payload.station) == "string" then payload.station else nil
	Util.run("take_" .. productId, function(job)
		run(job, productId :: string, station)
	end)
end

return Take
