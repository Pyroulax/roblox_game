--!strict
-- ENCAISSER (MiniGameStart pay -> ActionPlayed pay), spec V1.3 §2.8
-- La carte bancaire est celle du CLIENT (gérée par le serveur, visible de tous) : aucune carte locale.
-- Le joueur est placé au TPE ; l'écran affiche le montant, puis « Paiement accepté » ; un ticket sort
-- de l'imprimante et rejoint le sac posé à côté du TPE, puis le sac part vers la main du client et
-- disparaît (le serveur soude alors son propre SacKraft au client).

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Stations = require(script.Parent.Stations)
local Gestures = require(script.Parent.Gestures)
local Placement = require(script.Parent.Placement)
local Bag = require(script.Parent.Bag)

type Job = Util.Job
type Visual = Util.Visual

local Pay = {}

local OK_COLOR = Color3.fromRGB(165, 196, 58)
local ERR_COLOR = Color3.fromRGB(220, 80, 70)

-- Ticket qui sort de l'imprimante puis rejoint le sac (s'il est là).
local function printTicket(job: Job, tpe: Stations.Terminal?)
	local exit = if tpe then tpe.ticketExit() else Gestures.camCF(Vector3.new(-0.2, -0.8, -1.8))
	local ticket = Util.part(Vector3.new(0.26, 0.01, 0.006), Color3.fromRGB(252, 252, 248), { Name = "Ticket" })
	ticket.Parent = Util.visualsFolder()
	job:add(ticket)
	local len = 0.34
	job:tween(0.55, function(a)
		local l = len * a
		ticket.Size = Vector3.new(0.26, math.max(l, 0.01), 0.006)
		ticket.CFrame = exit * CFrame.new(0, l / 2, 0)
	end, Util.linear)
	local bag = Bag.placed()
	if not bag then
		return
	end
	local b = bag :: Visual
	local from = ticket.CFrame
	Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
		return ticket.Position
	end))
	job:tween(0.4, function(a)
		local to = CFrame.new(Util.getCenter(b).Position + Vector3.new(0, b.size.Y * 0.3, 0))
		ticket.CFrame = CFrame.new(Util.arc(from.Position, to.Position, a, 0.25)) * from.Rotation:Lerp(to.Rotation, a)
	end, Util.easeInOut)
	ticket:Destroy()
	Arms.setTarget("Right", "action", nil)
end

local function run(job: Job, total: number)
	Util.cancel("greet")
	local token = Placement.lock("TPE")
	job:add(function()
		Arms.setTarget("Right", "action", nil)
		Placement.release(token)
	end)
	local tpe = Stations.terminal()
	if tpe then
		job:add(tpe.restore)
		if tpe.screen then
			tpe.screen.set(Util.moneyText(total), OK_COLOR)
		end
	end
	if not Gestures.awaitResult(job) then
		return
	end
	local result = job.data.result
	if result.success == false then
		if tpe and tpe.screen then
			tpe.screen.set("Paiement refusé", ERR_COLOR)
		end
		job:wait(1.2)
		return
	end
	if tpe and tpe.screen then
		tpe.screen.set("Paiement accepté", OK_COLOR)
	end
	printTicket(job, tpe)
	Bag.handOver(job, if type(result.customer) == "string" then result.customer else nil)
	job:wait(0.6)
end

function Pay.start(payload: { [string]: any })
	local total = if type(payload.total) == "number" then payload.total else 0
	Util.run("pay", function(job)
		run(job, total)
	end)
end

-- ActionPlayed pay : résultat au job en cours, sinon remise directe du sac (filet).
function Pay.result(payload: { [string]: any })
	local job = Util.get("pay")
	if job and job.data.result == nil then
		job.data.result = payload
		return
	end
	if payload.success ~= false then
		local customer = if type(payload.customer) == "string" then payload.customer else nil
		Util.run("deliver", function(j)
			Bag.handOver(j, customer)
		end)
	end
end

return Pay
