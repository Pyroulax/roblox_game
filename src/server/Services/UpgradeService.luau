--!strict
-- Améliorations achetées une fois (spec V1.5 Lot B §7) : achat, effets (lus via ShopState.UpgradeFactor)
-- et petits visuels en Parts (décoration, machine à café) dans Workspace.Runtime.Decor.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local EconomyService = require(script.Parent.EconomyService)
local StockService = require(script.Parent.StockService)

local LB = GameConfig :: any

local UpgradeService = {}

local byId: { [string]: any } = {}
for _, u in LB.Upgrades do
	byId[u.id] = u
end

-- Visuels -------------------------------------------------------------------------------

local function part(parent: Instance, name: string, shape: Enum.PartType, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Shape = shape
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.Anchored = true
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local VERTICAL = CFrame.Angles(0, 0, math.rad(90))

-- Plantes en pot côté clients + guirlande au-dessus des vitrines. Positions à valider en jeu.
local PLANT_SPOTS = { Vector3.new(14.2, 0.3, -15.0), Vector3.new(43.2, 0.3, -15.0), Vector3.new(27.9, 0.3, -18.0) }
local GARLAND_FROM, GARLAND_TO, GARLAND_Y, GARLAND_Z = 15.2, 42, 5.0, -18.7

local function buildDecoration(folder: Instance)
	local model = Instance.new("Model")
	model.Name = "Decoration"
	for i, pos in PLANT_SPOTS do
		part(model, "Pot", Enum.PartType.Cylinder, Vector3.new(0.9, 0.8, 0.8), VERTICAL + pos + Vector3.new(0, 0.45, 0),
			Color3.fromRGB(176, 96, 62), Enum.Material.Slate)
		part(model, "Feuillage", Enum.PartType.Ball, Vector3.new(1.3, 1.3, 1.3), CFrame.new(pos + Vector3.new(0, 1.45, 0)),
			Color3.fromRGB(70 + i * 8, 130, 60), Enum.Material.Grass)
	end
	local n = 14
	for i = 0, n do
		local x = GARLAND_FROM + (GARLAND_TO - GARLAND_FROM) * i / n
		local sag = math.sin((i % 2) * math.pi / 2) * 0.15
		local color = if i % 3 == 0 then Color3.fromRGB(70, 150, 70) elseif i % 3 == 1 then Color3.fromRGB(245, 243, 236) else Color3.fromRGB(200, 60, 55)
		local bulb = part(model, "Ampoule", Enum.PartType.Ball, Vector3.new(0.22, 0.22, 0.22),
			CFrame.new(x, GARLAND_Y - sag, GARLAND_Z), color, Enum.Material.Neon)
		bulb.CastShadow = false
	end
	model.Parent = folder
end

-- Machine à café sur le plan de travail côté personnel de la vitrine droite (≈ x 40.6). À valider.
local COFFEE_POS = Vector3.new(40.6, 3.2, -23.5)

local function buildCoffee(folder: Instance)
	local model = Instance.new("Model")
	model.Name = "MachineCafe"
	local base = COFFEE_POS
	part(model, "Corps", Enum.PartType.Block, Vector3.new(0.9, 1.1, 0.7), CFrame.new(base + Vector3.new(0, 0.55, 0)),
		Color3.fromRGB(40, 41, 44), Enum.Material.Metal)
	part(model, "Tete", Enum.PartType.Block, Vector3.new(0.9, 0.2, 0.9), CFrame.new(base + Vector3.new(0, 1.2, 0.1)),
		Color3.fromRGB(190, 192, 196), Enum.Material.Metal)
	part(model, "Bec", Enum.PartType.Cylinder, Vector3.new(0.25, 0.12, 0.12), VERTICAL + base + Vector3.new(0, 0.85, 0.42),
		Color3.fromRGB(190, 192, 196), Enum.Material.Metal)
	part(model, "Tasse", Enum.PartType.Cylinder, Vector3.new(0.2, 0.2, 0.2), VERTICAL + base + Vector3.new(0, 0.12, 0.42),
		Color3.fromRGB(245, 243, 236))
	model.Parent = folder
end

local function refreshVisuals()
	local folder = ShopState.Runtime and ShopState.RuntimeFolder("Decor")
	if not folder then
		return
	end
	local function sync(name: string, owned: boolean, build: (Instance) -> ())
		local existing = folder:FindFirstChild(name)
		if owned and not existing then
			build(folder)
		elseif not owned and existing then
			existing:Destroy()
		end
	end
	sync("Decoration", ShopState.HasUpgrade("decoration"), buildDecoration)
	sync("MachineCafe", ShopState.HasUpgrade("machine_cafe"), buildCoffee)
end

-- Remote --------------------------------------------------------------------------------

-- Remote : BuyUpgrade(upgradeId) -> ok, message
function UpgradeService.BuyUpgrade(player: Player, upgradeId: any): (boolean, string)
	local data = ShopState.data
	if not ShopState.IsOwner(player) or not data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase == "Faillite" then
		return false, "Impossible : le commerce est en faillite."
	end
	local u = type(upgradeId) == "string" and byId[upgradeId] or nil
	if not u then
		return false, "Amélioration inconnue."
	end
	if ShopState.HasUpgrade(u.id) then
		return false, u.name .. " : déjà achetée."
	end
	if not EconomyService.Spend(u.price) then
		return false, "Pas assez d'argent (" .. Format.Money(u.price) .. ")."
	end
	local d = data :: any
	d.upgrades = d.upgrades or {}
	d.upgrades[u.id] = true
	local fx = LB.UpgradeEffects[u.id]
	if type(fx) == "table" and type(fx.reputationNow) == "number" then
		EconomyService.AddReputation(fx.reputationNow, true)
	end
	refreshVisuals()
	StockService.NotifyChanged() -- capacité de vitrine, snapshot
	EconomyService.RequestSave()
	return true, u.name .. " achetée : " .. Format.Money(u.price) .. "."
end

function UpgradeService.Init()
	ShopState.DataReplaced:Connect(refreshVisuals)
	ShopState.OwnerChanged:Connect(refreshVisuals)
	refreshVisuals()
end

return UpgradeService
