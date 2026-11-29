--!strict
-- Articles terminés de la commande en cours, tenus en bas de l'écran (espace caméra), un par ligne
-- de commande (clé = productId). Les deux mains se placent de part et d'autre de la pile.

local RunService = game:GetService("RunService")

local Util = require(script.Parent.Util)
local Bob = require(script.Parent.Bob)
local Arms = require(script.Parent.Arms)

type Visual = Util.Visual

type Item = {
	productId: string,
	visual: Visual,
	localCF: CFrame, -- position lissée en espace caméra
}

local Held = {}

local SPACING = 0.5
local BASE = Vector3.new(0, -1.1, -1.75) -- centre de la pile, espace caméra
local MAX_DIM = Util.HELD_MAX_DIM
local FOLLOW_SPEED = 10
local RENDER_NAME = "EpiHeldItems"

local items: { Item } = {}
local bound = false

local function slotLocal(i: number, n: number): CFrame
	local x = (i - (n + 1) / 2) * SPACING
	return CFrame.new(BASE + Vector3.new(x, 0, 0)) * CFrame.Angles(0.25, -x * 0.25, 0)
end

local function update(dt: number)
	local cam = workspace.CurrentCamera
	if not cam then
		return
	end
	local camCF = cam.CFrame
	local bob = CFrame.new(Bob.offset())
	local n = #items
	local alpha = Util.smooth(dt, FOLLOW_SPEED)
	for i, item in items do
		item.localCF = item.localCF:Lerp(slotLocal(i, n), alpha)
		if item.visual.model.Parent then
			Util.setCenter(item.visual, camCF * bob * item.localCF)
		end
	end
end

local function leftHand(): Vector3?
	local n = #items
	if n == 0 then
		return nil
	end
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	local x = (1 - (n + 1) / 2) * SPACING - 0.32
	return cam.CFrame:PointToWorldSpace(BASE + Vector3.new(x, -0.12, 0.05))
end

local function rightHand(): Vector3?
	local n = #items
	if n == 0 then
		return nil
	end
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	local x = (n - (n + 1) / 2) * SPACING + 0.32
	return cam.CFrame:PointToWorldSpace(BASE + Vector3.new(x, -0.12, 0.05))
end

local function refreshBinding()
	if #items > 0 and not bound then
		bound = true
		RunService:BindToRenderStep(RENDER_NAME, Enum.RenderPriority.Camera.Value + 2, function(dt)
			local ok, err = pcall(update, dt)
			if not ok then
				Util.debugWarn("articles tenus", err)
			end
		end)
		Arms.setTarget("Left", "hold", leftHand)
		Arms.setTarget("Right", "hold", rightHand)
	elseif #items == 0 and bound then
		bound = false
		RunService:UnbindFromRenderStep(RENDER_NAME)
		Arms.clearLayer("hold")
	end
end

local function indexOf(productId: string): number?
	for i, item in items do
		if item.productId == productId then
			return i
		end
	end
	return nil
end

-- Ajoute (ou remplace) l'article d'une ligne. Le visuel glisse depuis sa position actuelle.
function Held.add(productId: string, visual: Visual)
	local existing = indexOf(productId)
	if existing then
		local old = table.remove(items, existing)
		if old and old.visual ~= visual then
			Util.destroy(old.visual)
		end
	end
	Util.fit(visual, MAX_DIM)
	local cam = workspace.CurrentCamera
	local start = if cam then cam.CFrame:ToObjectSpace(Util.getCenter(visual)) else slotLocal(#items + 1, #items + 1)
	table.insert(items, { productId = productId, visual = visual, localCF = start })
	refreshBinding()
end

function Held.has(productId: string): boolean
	return indexOf(productId) ~= nil
end

-- Retire l'article (sans le détruire) et le rend à l'appelant.
function Held.take(productId: string): Visual?
	local i = indexOf(productId)
	if not i then
		return nil
	end
	local item = table.remove(items, i)
	refreshBinding()
	return if item then item.visual else nil
end

function Held.takeAll(): { Visual }
	local out = {}
	for _, item in items do
		table.insert(out, item.visual)
	end
	table.clear(items)
	refreshBinding()
	return out
end

function Held.remove(productId: string)
	Util.destroy(Held.take(productId))
end

function Held.productIds(): { string }
	local out = {}
	for _, item in items do
		table.insert(out, item.productId)
	end
	return out
end

function Held.clear()
	for _, v in Held.takeAll() do
		Util.destroy(v)
	end
end

-- Position monde de l'emplacement où arrivera un nouvel article (pour les trajectoires).
function Held.nextSlotWorld(): CFrame?
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	return cam.CFrame * slotLocal(#items + 1, #items + 1)
end

return Held
