--!strict
-- UNE seule chose en main (spec V1.3 §2) : l'article de la ligne en cours (produit entier choisi en
-- vitrine, paquet après trancheuse/balance, bocal, barquette…) ou le sac kraft (clé "bag").
-- L'article est tenu par la main droite en bas à droite de l'écran (le sac pend par ses anses) ;
-- quand un geste occupe les mains, il descend hors du champ (`setTucked`).
-- `source` (facultatif) = exemplaire de vitrine d'où vient l'article, pour l'y rendre plus tard.

local RunService = game:GetService("RunService")

local Util = require(script.Parent.Util)
local Bob = require(script.Parent.Bob)
local Arms = require(script.Parent.Arms)

type Visual = Util.Visual

local Held = {}

local BAG_KEY = "bag"
local ITEM_LOCAL = CFrame.new(0.3, -0.98, -1.8) * CFrame.Angles(math.rad(14), math.rad(-18), 0)
local BAG_LOCAL = CFrame.new(0.42, -1.12, -1.55) * CFrame.Angles(0, math.rad(-20), 0)
local TUCK_OFFSET = CFrame.new(0.15, -0.9, 0.25)
local FOLLOW_SPEED = 12
local RENDER_NAME = "EpiHeldItem"

type Item = {
	key: string,
	visual: Visual,
	source: any?,
	localCF: CFrame, -- position lissée en espace caméra
}

local item: Item? = nil
local tucked = false
local tuckAlpha = 0
local bound = false

local function restLocal(it: Item): CFrame
	local base = if it.key == BAG_KEY then BAG_LOCAL else ITEM_LOCAL
	return base * TUCK_OFFSET:Lerp(CFrame.new(), 1 - tuckAlpha)
end

local function update(dt: number)
	local it = item
	local cam = workspace.CurrentCamera
	if not it or not cam then
		return
	end
	tuckAlpha += ((if tucked then 1 else 0) - tuckAlpha) * Util.smooth(dt, 9)
	it.localCF = it.localCF:Lerp(restLocal(it), Util.smooth(dt, FOLLOW_SPEED))
	if it.visual.model.Parent then
		Util.setCenter(it.visual, cam.CFrame * CFrame.new(Bob.offset()) * it.localCF)
	end
end

-- Prise de la main droite : sous l'article (paume vers le haut), ou aux anses du sac.
local function rightHand(): CFrame?
	local it = item
	local cam = workspace.CurrentCamera
	if not it or not cam or tuckAlpha > 0.6 then
		return nil
	end
	local c = Util.getCenter(it.visual)
	local look = cam.CFrame.LookVector
	if it.key == BAG_KEY then
		local top = c.Position + Vector3.new(0, it.visual.size.Y / 2 + 0.05, 0)
		return Arms.grip(top, -Vector3.yAxis + look * 0.3, -cam.CFrame.RightVector)
	end
	local under = c.Position - Vector3.new(0, it.visual.size.Y / 2 + 0.1, 0) + cam.CFrame.RightVector * 0.05
	-- Main sur le côté droit de l'article (pas dessous) : elle ne traverse plus l'objet ni ne cache la vue.
	local right = cam.CFrame.RightVector
	local side = c.Position + right * (math.max(it.visual.size.X, it.visual.size.Z) / 2 + 0.07)
		- Vector3.new(0, it.visual.size.Y * 0.2, 0)
	local _ = under
	return Arms.grip(side, look, -right)
end

local function bind()
	if bound then
		return
	end
	bound = true
	RunService:BindToRenderStep(RENDER_NAME, Enum.RenderPriority.Camera.Value + 2, function(dt)
		local ok, err = pcall(update, dt)
		if not ok then
			Util.debugWarn("article tenu", err)
		end
	end)
	Arms.setTarget("Right", "hold", rightHand)
end

local function unbind()
	if not bound then
		return
	end
	bound = false
	RunService:UnbindFromRenderStep(RENDER_NAME)
	Arms.setTarget("Right", "hold", nil)
end

-- Tient `visual` (remplace ce qui était tenu). Le visuel glisse depuis sa position actuelle.
function Held.add(key: string, visual: Visual, source: any?)
	local old = item
	if old and old.visual ~= visual then
		Util.destroy(old.visual)
	end
	if key ~= BAG_KEY then
		Util.fit(visual, Util.HELD_MAX_DIM)
	end
	local cam = workspace.CurrentCamera
	local start = if cam then cam.CFrame:ToObjectSpace(Util.getCenter(visual)) else ITEM_LOCAL
	item = { key = key, visual = visual, source = source, localCF = start }
	bind()
end

function Held.current(): string?
	return if item then item.key else nil
end

function Held.has(key: string): boolean
	return item ~= nil and item.key == key
end

-- Visuel tenu (sans le retirer).
function Held.peek(key: string?): Visual?
	local it = item
	if not it or (key ~= nil and it.key ~= key) then
		return nil
	end
	return it.visual
end

function Held.count(): number
	return if item then 1 else 0
end

function Held.productIds(): { string }
	return if item then { item.key } else {}
end

-- Retire l'article tenu (sans le détruire). `key` nil = quel qu'il soit.
function Held.take(key: string?): (Visual?, any?)
	local it = item
	if not it or (key ~= nil and it.key ~= key) then
		return nil, nil
	end
	item = nil
	unbind()
	return it.visual, it.source
end

function Held.remove(key: string?)
	local v, source = Held.take(key)
	Util.destroy(v)
	if source and type(source.show) == "function" then
		pcall(source.show)
	end
end

function Held.clear()
	Held.remove(nil)
end

function Held.setTucked(on: boolean)
	tucked = on
end

-- Repère monde où se tient un article (pour les trajectoires vers la main).
function Held.nextSlotWorld(v: Visual?): CFrame?
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	local _ = v
	return cam.CFrame * ITEM_LOCAL
end

function Held.bagSlotWorld(): CFrame?
	local cam = workspace.CurrentCamera
	return if cam then cam.CFrame * BAG_LOCAL else nil
end

Held.BAG_KEY = BAG_KEY

return Held
