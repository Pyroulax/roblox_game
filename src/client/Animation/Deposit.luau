--!strict
-- POSER (ActionPlayed deposit, spec V1.3 §2.3) : le joueur est placé devant la planche de
-- préparation, l'article tenu y est posé à son emplacement (rangée) et y reste visible.
-- L'exemplaire de vitrine d'où il venait est réaffiché (le serveur met la vitrine à jour selon le stock).

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Held = require(script.Parent.Held)
local Board = require(script.Parent.Board)
local Products = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)
local Gestures = require(script.Parent.Gestures)
local Placement = require(script.Parent.Placement)

type Visual = Util.Visual

local Deposit = {}

function Deposit.play(productId: string)
	Util.run("deposit_" .. productId, function(job)
		Util.cancel("greet")
		local token = Placement.lock("Preparation")
		job:add(function()
			Arms.setTarget("Right", "action", nil)
			Placement.release(token)
		end)
		local v, source = Held.take(productId)
		if not v then
			-- rien en main (animation manquée) : article recréé à partir de la main
			local product = Products.Get(productId)
			local hasSteps = product ~= nil and #product.steps > 0
			v = if hasSteps then Util.packetVisual(productId) else Util.productVisual(productId)
			if v then
				Util.setCenter(v, Held.nextSlotWorld(v) or Gestures.camCF(Vector3.new(0.3, -0.9, -1.7)))
			end
		end
		if not v then
			return
		end
		local item = v :: Visual
		local delivered = false
		job:add(function()
			if not delivered then
				Util.destroy(item)
			end
		end)
		if not job:wait(0.12) then
			return
		end
		Arms.setTarget("Right", "action", function()
			return Util.getCenter(item).Position - Vector3.new(0, item.size.Y / 2 + 0.08, 0)
		end)
		if
			not Gestures.fly(job, item, function()
				return Board.nextSlot(item)
			end, 0.45, 0.22, Util.easeInOut)
		then
			return
		end
		delivered = true
		Board.add(productId, item)
		if source and type(source.show) == "function" then
			pcall(source.show)
		end
		-- petit tassement en posant
		job:spawn(function()
			Gestures.pop(job, item, 0.05)
		end)
		job:wait(0.2)
	end)
end

return Deposit
