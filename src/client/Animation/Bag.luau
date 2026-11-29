--!strict
-- SAC KRAFT (spec V1.3 §2, étapes 4 à 8)
--   takeBag  : un sac local vient de la pile (Boutique.PileSacs, repli : GameConfig.Stations.PileSacs.look)
--              dans la main ;
--   fillBag  : l'article de la planche vole dans le sac tenu ;
--   placeBag : le sac est posé sur le tonneau à côté du TPE et y reste jusqu'au paiement ;
--   paiement : le sac part vers la main du client et disparaît (le serveur soude alors le sien).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Util = require(script.Parent.Util)
local Arms = require(script.Parent.Arms)
local Held = require(script.Parent.Held)
local Board = require(script.Parent.Board)
local Stations = require(script.Parent.Stations)
local Gestures = require(script.Parent.Gestures)
local Placement = require(script.Parent.Placement)

type Job = Util.Job
type Visual = Util.Visual

local Bag = {}

local placed: Visual? = nil -- sac posé à côté du TPE

local function pilePoint(): Vector3
	local shop = Util.boutique()
	local pile = shop and shop:FindFirstChild("PileSacs")
	local p = Util.positionOf(pile)
	if p then
		return p
	end
	local stations = (GameConfig :: any).Stations
	return stations and stations.PileSacs and stations.PileSacs.look or Gestures.camCF(Vector3.new(0, -0.5, -2)).Position
end

function Bag.customerPoint(name: string?): Vector3?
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

local function lockFor(job: Job, station: string)
	local token = Placement.lock(station)
	job:add(function()
		Arms.setTarget("Right", "action", nil)
		Arms.setTarget("Left", "action", nil)
		Placement.release(token)
	end)
end

-- Prendre un sac sur la pile.
function Bag.take()
	Util.run("takeBag", function(job)
		Util.cancel("greet")
		lockFor(job, "PileSacs")
		local from = pilePoint()
		Arms.setTarget("Right", "action", Gestures.reachGrip("Right", function()
			return from + Vector3.new(0, 0.2, 0)
		end))
		if not job:wait(0.3) then
			return
		end
		local v = Util.bagVisual()
		if not v then
			return
		end
		local bag = v :: Visual
		job:add(bag.model)
		-- le sac se déplie en sortant de la pile
		local s1 = bag.model:GetScale()
		Util.scale(bag, s1 * 0.35)
		Util.setCenter(bag, CFrame.new(from + Vector3.new(0, 0.1, 0)))
		Arms.setTarget("Right", "action", function()
			return Util.getCenter(bag).Position + Vector3.new(0, bag.size.Y / 2, 0)
		end)
		if
			not Gestures.fly(job, bag, function()
				return Held.bagSlotWorld() or Util.getCenter(bag)
			end, 0.45, 0.3, Util.easeInOut, s1)
		then
			return
		end
		job:remove(bag.model)
		Held.add(Held.BAG_KEY, bag)
	end)
end

-- Mettre un article de la planche dans le sac tenu.
function Bag.fill(productId: string?)
	Util.run("fillBag_" .. tostring(productId), function(job)
		lockFor(job, "Preparation")
		local item = Board.take(productId)
		if not item then
			return
		end
		local iv = item :: Visual
		job:add(iv.model)
		local bag = Held.peek(Held.BAG_KEY)
		Arms.setTarget("Left", "action", Gestures.reachGrip("Left", function()
			return Util.getCenter(iv).Position
		end))
		if not job:wait(0.2) then
			return
		end
		local function intoBag(): CFrame
			if bag and bag.model.Parent then
				local c = Util.getCenter(bag)
				return CFrame.new(c.Position + Vector3.new(0, bag.size.Y * 0.2, 0))
			end
			return Gestures.camCF(Vector3.new(0.4, -1.2, -1.5))
		end
		Gestures.fly(job, iv, intoBag, 0.45, 0.35, Util.easeInOut, iv.model:GetScale() * 0.55)
		iv.model:Destroy()
		if bag and bag.model.Parent then
			Gestures.pop(job, bag, 0.07)
		end
	end)
end

-- Poser le sac sur le tonneau, à côté du TPE.
function Bag.place()
	Util.run("placeBag", function(job)
		lockFor(job, "TPE")
		local bv = Held.take(Held.BAG_KEY)
		if not bv then
			bv = Util.bagVisual()
			if bv then
				Util.setCenter(bv, Held.bagSlotWorld() or Gestures.camCF(Vector3.new(0.4, -1.1, -1.5)))
			end
		end
		if not bv then
			return
		end
		local bag = bv :: Visual
		job:add(bag.model)
		local tpe = Stations.terminal()
		local spot = if tpe then tpe.bagSpot() else Gestures.camYawCF(Vector3.new(-0.5, -1.1, -2))
		Arms.setTarget("Right", "action", function()
			return Util.getCenter(bag).Position + Vector3.new(0, bag.size.Y / 2, 0)
		end)
		if
			not Gestures.fly(job, bag, function()
				return spot * CFrame.new(0, bag.size.Y / 2, 0)
			end, 0.5, 0.25, Util.easeInOut)
		then
			return
		end
		job:remove(bag.model)
		if placed and placed ~= bag then
			Util.destroy(placed)
		end
		placed = bag
		job:spawn(function()
			Gestures.pop(job, bag, 0.05)
		end)
		job:wait(0.25)
	end)
end

function Bag.placed(): Visual?
	if placed and (placed :: Visual).model.Parent then
		return placed
	end
	return nil
end

-- Le sac posé part vers la main du client puis disparaît (le serveur soude son propre sac).
function Bag.handOver(job: Job, customer: string?)
	local bag = Bag.placed()
	if not bag then
		return
	end
	placed = nil
	local b = bag :: Visual
	job:add(b.model)
	local from = Util.getCenter(b)
	local lifted = from * CFrame.new(0, 0.3, 0)
	job:tween(0.2, function(a)
		Util.setCenter(b, from:Lerp(lifted, a))
	end, Util.easeOut)
	local fallback = (from * CFrame.new(0, 0, -3)).Position
	Gestures.fly(job, b, function()
		local p = Bag.customerPoint(customer) or fallback
		return CFrame.new(p) * lifted.Rotation
	end, 0.45, 0.2, Util.easeInOut, b.model:GetScale() * 0.85)
	b.model:Destroy()
end

-- Filet : sac posé recréé directement à côté du TPE (animation manquée).
function Bag.ensurePlaced()
	if Bag.placed() then
		return
	end
	local v = Util.bagVisual()
	if not v then
		return
	end
	local tpe = Stations.terminal()
	local spot = if tpe then tpe.bagSpot() else Gestures.camYawCF(Vector3.new(-0.5, -1.1, -2))
	Util.setBottom(v, spot)
	placed = v
end

function Bag.clear()
	Util.destroy(placed)
	placed = nil
end

return Bag
