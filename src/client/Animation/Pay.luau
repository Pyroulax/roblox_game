--!strict
-- ENCAISSER (MiniGameStart pay -> ActionPlayed pay)
-- Pendant le mini-jeu : un sac kraft local apparaît sur le tonneau, les articles du plateau y sont
-- déposés, l'écran du TPE affiche le montant, la carte est présentée et à moitié insérée dans la fente.
-- Au résultat : « Paiement accepté », un ticket sort et rejoint le sac, la carte ressort, puis le
-- sac est tendu vers le client et disparaît à la remise (le serveur soude son propre sac au client).
-- Annulation : les articles reviennent sur le plateau.

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Held = require(script.Parent.Held)
local Stations = require(script.Parent.Stations)
local Gestures = require(script.Parent.Gestures)

type Job = Util.Job
type Visual = Util.Visual

local Pay = {}

local OK_COLOR = Color3.fromRGB(165, 196, 58)
local ERR_COLOR = Color3.fromRGB(220, 80, 70)

local function customerPoint(name: string?): Vector3?
	if not name then
		return nil
	end
	local model = Util.runtimeChild("Customers", name)
	if not model then
		return nil
	end
	local hand = model:FindFirstChild("RightHand") or model:FindFirstChild("HumanoidRootPart")
	return Util.positionOf(hand) or Util.positionOf(model)
end

-- Articles du plateau qui partent directement vers le client (filet si l'encaissement n'a pas été vu).
local function deliverDirect(customer: string?)
	local visuals = Held.takeAll()
	if #visuals == 0 then
		return
	end
	Util.run("deliver", function(job)
		for _, v in visuals do
			job:add(v.model)
		end
		local fallback = Gestures.camCF(Vector3.new(0, -0.5, -6)).Position
		local remaining = #visuals
		for i, v in visuals do
			job:spawn(function()
				job:wait((i - 1) * 0.12)
				Gestures.fly(job, v, function()
					return CFrame.new(customerPoint(customer) or fallback)
				end, 0.6, 0.8, Util.easeInOut, v.model:GetScale() * 0.3)
				v.model:Destroy()
				remaining -= 1
			end)
		end
		job:waitUntil(function()
			return remaining <= 0
		end, 4)
	end)
end

local function run(job: Job, total: number)
	Util.cancel("greet")
	Held.setTucked(true)
	job:add(function()
		Held.setTucked(false)
		Arms.setTarget("Left", "action", nil)
		Arms.setTarget("Right", "action", nil)
	end)
	local tpe = Stations.terminal()
	if tpe then
		job:add(tpe.restore)
		if tpe.screen then
			tpe.screen.set(Util.moneyText(total), OK_COLOR)
		end
	end
	local bagSpot = if tpe then tpe.bagSpot() else Gestures.camYawCF(Vector3.new(-0.6, -1.1, -2))

	-- Sac local qui « pousse » sur le tonneau
	local bag = Util.bagVisual()
	if not bag then
		return
	end
	local bv = bag :: Visual
	job:add(bv.model)
	local bagScale = bv.model:GetScale()
	Util.scale(bv, bagScale * 0.2)
	Util.setBottom(bv, bagSpot)
	job:tween(0.25, function(a)
		Util.scale(bv, bagScale * (0.2 + 0.8 * Util.easeOutBack(a)))
		Util.setBottom(bv, bagSpot)
	end, Util.linear)

	-- Articles du plateau déposés dans le sac
	local bagged: { { productId: string, visual: Visual } } = {}
	local cancelledRestore = true
	job:add(function()
		if not cancelledRestore then
			return
		end
		for _, entry in bagged do
			if entry.visual.model.Parent then
				Util.setTransparency(entry.visual, 0)
				Held.add(entry.productId, entry.visual)
			end
		end
	end)
	local ids = Held.productIds()
	Arms.setTarget("Left", "action", Gestures.reachGrip("Left", function()
		return Util.getCenter(bv).Position + Vector3.new(0, 0.25, 0)
	end))
	for _, id in ids do
		local v = Held.take(id)
		if v then
			local vv = v :: Visual
			table.insert(bagged, { productId = id, visual = vv })
			local into = function(): CFrame
				return CFrame.new(Util.getCenter(bv).Position + Vector3.new(0, bv.size.Y * 0.25, 0))
			end
			Gestures.fly(job, vv, into, 0.35, 0.35, Util.easeInOut)
			if not job.alive then
				return
			end
			Util.setTransparency(vv, 1)
			job:spawn(function()
				Gestures.pop(job, bv, 0.06)
			end)
		end
	end
	Arms.setTarget("Left", "action", nil)

	-- Carte présentée puis à moitié insérée
	local card = Util.cardVisual()
	if not card then
		return
	end
	local cv = card :: Visual
	job:add(cv.model)
	local cardLen = math.max(cv.size.X, cv.size.Z)
	local slot = if tpe then tpe.slot() else Gestures.camYawCF(Vector3.new(0.2, -0.9, -1.8))
	-- carte à plat, grand côté dans le sens d'insertion
	local cardRot = if cv.size.X >= cv.size.Z then CFrame.Angles(0, math.pi / 2, 0) else CFrame.new()
	local function cardAt(depth: number): CFrame
		-- depth = longueur déjà entrée dans la fente
		return slot * CFrame.new(0, 0, cardLen / 2 - depth) * cardRot
	end
	local inHand = function(): CFrame
		return Gestures.camCF(Vector3.new(0.42, -0.62, -1.3), CFrame.Angles(math.rad(-25), math.rad(15), 0)) * cardRot
	end
	Util.setCenter(cv, inHand())
	local function holdCard(): CFrame
		local c = Util.getCenter(cv)
		local back = slot.LookVector
		local p = c.Position - back * (cardLen / 2 + 0.05)
		return Arms.grip(p, back, -Vector3.yAxis)
	end
	Arms.setTarget("Right", "action", holdCard)
	if not job:wait(0.2) then
		return
	end
	local from = Util.getCenter(cv)
	if not job:tween(0.5, function(a)
		local to = cardAt(-0.05)
		Util.setCenter(cv, CFrame.new(Util.arc(from.Position, to.Position, a, 0.15)) * from.Rotation:Lerp(to.Rotation, a))
	end, Util.easeInOut) then
		return
	end
	if not job:tween(0.25, function(a)
		Util.setCenter(cv, cardAt(-0.05 + cardLen * 0.55 * a))
	end, Util.easeOutCubic) then
		return
	end
	Util.setCenter(cv, cardAt(cardLen * 0.5))

	if not Gestures.awaitResult(job) then
		return
	end
	local result = job.data.result
	if result.success == false then
		if tpe and tpe.screen then
			tpe.screen.set("Paiement refusé", ERR_COLOR)
		end
		job:tween(0.25, function(a)
			Util.setCenter(cv, cardAt(cardLen * 0.5 * (1 - a) - 0.1 * a))
		end)
		job:wait(1)
		return -- le nettoyage remet les articles sur le plateau
	end

	-- Paiement accepté
	if tpe and tpe.screen then
		tpe.screen.set("Paiement accepté", OK_COLOR)
	end
	cancelledRestore = false
	for _, entry in bagged do
		job:add(entry.visual.model)
	end
	-- Ticket qui sort de l'imprimante
	local exit = if tpe then tpe.ticketExit() else Gestures.camCF(Vector3.new(-0.2, -0.8, -1.8))
	local ticket = Util.part(Vector3.new(0.26, 0.01, 0.006), Color3.fromRGB(252, 252, 248), { Name = "Ticket" })
	ticket.Parent = Util.visualsFolder()
	job:add(ticket)
	local ticketLen = 0.34
	job:spawn(function()
		job:tween(0.55, function(a)
			local len = ticketLen * a
			ticket.Size = Vector3.new(0.26, math.max(len, 0.01), 0.006)
			ticket.CFrame = exit * CFrame.new(0, len / 2, 0)
		end, Util.linear)
	end)
	-- la carte ressort et disparaît dans la main
	if not job:tween(0.3, function(a)
		Util.setCenter(cv, cardAt(cardLen * 0.5 * (1 - a) - 0.15 * a))
	end, Util.easeInOut) then
		return
	end
	local cardFrom = Util.getCenter(cv)
	job:tween(0.25, function(a)
		Util.setCenter(cv, cardFrom:Lerp(Gestures.camCF(Vector3.new(0.6, -1.4, -0.9)), a))
	end, Util.easeIn)
	cv.model:Destroy()
	if not job:wait(0.1) then
		return
	end
	-- le ticket est arraché et glissé dans le sac
	local ticketFrom = ticket.CFrame
	Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
		return ticket.Position
	end))
	if not job:tween(0.35, function(a)
		local to = CFrame.new(Util.getCenter(bv).Position + Vector3.new(0, bv.size.Y * 0.3, 0))
		ticket.CFrame = CFrame.new(Util.arc(ticketFrom.Position, to.Position, a, 0.25)) * ticketFrom.Rotation:Lerp(to.Rotation, a)
	end, Util.easeInOut) then
		return
	end
	ticket:Destroy()

	-- Le sac est soulevé et tendu au client
	local customer = if type(result.customer) == "string" then result.customer else nil
	Arms.setTarget("Right", "action", function()
		local c = Util.getCenter(bv)
		return Arms.grip(c.Position + Vector3.new(0, bv.size.Y / 2 + 0.05, 0), -Vector3.yAxis + Gestures.camDir(-Vector3.zAxis) * 0.3, Gestures.camDir(-Vector3.xAxis))
	end)
	if not job:wait(0.2) then
		return
	end
	local bagFrom = Util.getCenter(bv)
	local lifted = bagFrom * CFrame.new(0, 0.35, 0)
	if not job:tween(0.22, function(a)
		Util.setCenter(bv, bagFrom:Lerp(lifted, a))
	end, Util.easeOut) then
		return
	end
	local fallback = Gestures.camCF(Vector3.new(0.2, -0.3, -5)).Position
	local function handOff(): CFrame
		local p = customerPoint(customer) or fallback
		return CFrame.new(p) * lifted.Rotation
	end
	-- la main accompagne jusqu'à mi-chemin, puis le client prend le sac
	Gestures.fly(job, bv, function()
		local hand = handOff()
		return CFrame.new(lifted.Position:Lerp(hand.Position, 0.45)) * lifted.Rotation
	end, 0.3, 0.05, Util.easeOut)
	Arms.setTarget("Right", "action", nil)
	Gestures.fly(job, bv, handOff, 0.3, 0.1, Util.easeIn, bv.model:GetScale() * 0.6)
	bv.model:Destroy()
	if tpe and tpe.screen then
		job:wait(0.6)
	end
end

function Pay.start(payload: { [string]: any })
	local total = if type(payload.total) == "number" then payload.total else 0
	Util.run("pay", function(job)
		run(job, total)
	end)
end

function Pay.result(payload: { [string]: any })
	local job = Util.get("pay")
	if job and job.data.result == nil then
		job.data.result = payload
		return
	end
	if payload.success ~= false then
		deliverDirect(if type(payload.customer) == "string" then payload.customer else nil)
	end
end

return Pay
