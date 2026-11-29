--!strict
-- Articles terminés de la commande en cours, posés sur un petit plateau tenu en bas de l'écran
-- (espace caméra), un par ligne de commande (clé = productId). Les deux mains tiennent le plateau ;
-- quand une main est occupée par un geste, l'autre le tient seule et il s'abaisse un peu.

local RunService = game:GetService("RunService")

local Util = require(script.Parent.Util)
local Bob = require(script.Parent.Bob)
local Arms = require(script.Parent.Arms)

type Visual = Util.Visual

type Item = {
	productId: string,
	visual: Visual,
	localCF: CFrame, -- position lissée, relative au plateau
}

local Held = {}

local TRAY_SIZE = Vector3.new(1.3, 0.05, 0.62)
local TRAY_LOCAL = CFrame.new(0.05, -1.3, -2.15) * CFrame.Angles(math.rad(24), 0, 0)
local TRAY_TUCKED = CFrame.new(0.05, -1.85, -1.9) * CFrame.Angles(math.rad(30), 0, 0)
local SPACING = 0.42
local FOLLOW_SPEED = 10
local RENDER_NAME = "EpiHeldItems"

local items: { Item } = {}
local bound = false
local tray: Model? = nil
local trayLocal = TRAY_TUCKED
local trayAlpha = 0 -- 0 = caché sous l'écran, 1 = en place
local tucked = false

local function makeTray(): Model
	local model = Instance.new("Model")
	model.Name = "EpiPlateau"
	local board = Util.part(TRAY_SIZE, Color3.fromRGB(30, 31, 34), { Name = "Fond" })
	board.Material = Enum.Material.Wood
	board.Parent = model
	local rim = Util.part(Vector3.new(TRAY_SIZE.X, 0.08, 0.04), Color3.fromRGB(165, 196, 58), { Name = "Bord" })
	rim.CFrame = CFrame.new(0, 0.05, TRAY_SIZE.Z / 2)
	rim.Parent = model
	local rimBack = rim:Clone()
	rimBack.CFrame = CFrame.new(0, 0.05, -TRAY_SIZE.Z / 2)
	rimBack.Parent = model
	model.PrimaryPart = board
	model.Parent = Util.visualsFolder()
	return model
end

local function slotLocal(i: number, n: number, v: Visual): CFrame
	local x = (i - (n + 1) / 2) * SPACING
	return CFrame.new(x, TRAY_SIZE.Y / 2 + v.size.Y / 2, 0) * CFrame.Angles(0, -x * 0.35, 0)
end

local function trayGoal(): CFrame
	return if tucked then TRAY_TUCKED else TRAY_LOCAL
end

local function trayWorld(): CFrame?
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	local hidden = TRAY_TUCKED * CFrame.new(0, -0.8, 0.2)
	local cf = hidden:Lerp(trayLocal, trayAlpha)
	return cam.CFrame * CFrame.new(Bob.offset()) * cf
end

local function update(dt: number)
	local goal = if #items > 0 then 1 else 0
	trayAlpha += (goal - trayAlpha) * Util.smooth(dt, 8)
	trayLocal = trayLocal:Lerp(trayGoal(), Util.smooth(dt, 6))
	local base = trayWorld()
	if not base then
		return
	end
	if tray then
		(tray :: Model):PivotTo(base)
	end
	local n = #items
	local alpha = Util.smooth(dt, FOLLOW_SPEED)
	for i, item in items do
		item.localCF = item.localCF:Lerp(slotLocal(i, n, item.visual), alpha)
		if item.visual.model.Parent then
			Util.setCenter(item.visual, base * item.localCF)
		end
	end
	if n == 0 and trayAlpha < 0.02 then
		Held.unbind()
	end
end

-- Prises des mains sur les bords du plateau (paume vers le haut, doigts vers l'avant).
local function handOnTray(side: Arms.Side): () -> CFrame?
	return function(): CFrame?
		if #items == 0 or trayAlpha < 0.3 then
			return nil
		end
		local base = trayWorld()
		if not base then
			return nil
		end
		local sign = if side == "Right" then 1 else -1
		local pos = base:PointToWorldSpace(Vector3.new(sign * (TRAY_SIZE.X / 2 - 0.05), -0.12, 0.08))
		local fingers = base:VectorToWorldSpace(Vector3.new(-sign * 0.35, 0, -1))
		local palm = base.UpVector
		return Arms.grip(pos, fingers, palm)
	end
end

function Held.bind()
	if bound then
		return
	end
	bound = true
	if not tray or not (tray :: Model).Parent then
		tray = makeTray()
	end
	RunService:BindToRenderStep(RENDER_NAME, Enum.RenderPriority.Camera.Value + 2, function(dt)
		local ok, err = pcall(update, dt)
		if not ok then
			Util.debugWarn("plateau", err)
		end
	end)
	Arms.setTarget("Left", "hold", handOnTray("Left"))
	Arms.setTarget("Right", "hold", handOnTray("Right"))
end

function Held.unbind()
	if not bound then
		return
	end
	bound = false
	RunService:UnbindFromRenderStep(RENDER_NAME)
	Arms.clearLayer("hold")
	if tray then
		(tray :: Model):Destroy()
		tray = nil
	end
	trayAlpha = 0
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
	Util.fit(visual, Util.HELD_MAX_DIM)
	Held.bind()
	local base = trayWorld()
	local start = if base then base:ToObjectSpace(Util.getCenter(visual)) else CFrame.new()
	table.insert(items, { productId = productId, visual = visual, localCF = start })
end

function Held.has(productId: string): boolean
	return indexOf(productId) ~= nil
end

function Held.count(): number
	return #items
end

function Held.take(productId: string): Visual?
	local i = indexOf(productId)
	if not i then
		return nil
	end
	local item = table.remove(items, i)
	return if item then item.visual else nil
end

function Held.takeAll(): { Visual }
	local out = {}
	for _, item in items do
		table.insert(out, item.visual)
	end
	table.clear(items)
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

-- Abaisse le plateau (une main est occupée par un geste).
function Held.setTucked(on: boolean)
	tucked = on
end

-- Emplacement monde où arrivera un nouvel article (pour les trajectoires).
function Held.nextSlotWorld(v: Visual?): CFrame?
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	local base = trayWorld()
	if not base or trayAlpha < 0.5 then
		base = cam.CFrame * TRAY_LOCAL
	end
	local n = #items + 1
	local x = (n - 1) / 2 * SPACING -- le nouvel article est le dernier de la rangée
	local h = if v then v.size.Y / 2 else 0.15
	return (base :: CFrame) * CFrame.new(x, TRAY_SIZE.Y / 2 + h, 0)
end

return Held
