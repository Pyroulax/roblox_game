--!strict
-- Propreté de la boutique (spec V1.5 Lot B §3) : 0..100, baisse par client servi et par découpe,
-- remontée chaque nuit et par la mission employé « clean ». En dessous de DirtyThreshold : taches au sol.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local ShopState = require(script.Parent.ShopState)

local CFG = (GameConfig :: any).Cleanliness

-- Zones de sol où apparaissent les taches (côté clients et côté personnel), y = dessus du sol.
local DIRT_ZONES = {
	{ min = Vector3.new(15, 0.31, -17.6), max = Vector3.new(42, 0.31, -15.2) }, -- allée clients
	{ min = Vector3.new(15, 0.31, -27.4), max = Vector3.new(42, 0.31, -24.6) }, -- derrière les vitrines
}
local MAX_SPOTS = 12
local SPOT_COLOR = Color3.fromRGB(78, 62, 44)

local CleanlinessService = {}

local spots: { BasePart } = {}
local positions: { Vector3 } = {} -- positions fixées une fois (les taches ne « sautent » pas)
local rng = Random.new()

function CleanlinessService.Get(): number
	local data = ShopState.data
	local v = data and (data :: any).cleanliness
	return if type(v) == "number" then v else CFG.Start
end

local function spotCount(value: number): number
	if value >= CFG.DirtyThreshold then
		return 0
	end
	return math.clamp(math.ceil((CFG.DirtyThreshold - value) / CFG.DirtyThreshold * MAX_SPOTS), 1, MAX_SPOTS)
end

local function refreshSpots()
	local folder = ShopState.Runtime and ShopState.RuntimeFolder("Dirt")
	if not folder then
		return
	end
	local want = if ShopState.data then spotCount(CleanlinessService.Get()) else 0
	while #spots > want do
		local s = table.remove(spots) :: BasePart
		s:Destroy()
	end
	while #spots < want do
		local i = #spots + 1
		if not positions[i] then
			local zone = DIRT_ZONES[(i - 1) % #DIRT_ZONES + 1]
			positions[i] = Vector3.new(
				rng:NextNumber(zone.min.X, zone.max.X),
				zone.min.Y,
				rng:NextNumber(zone.min.Z, zone.max.Z)
			)
		end
		local p = Instance.new("Part")
		p.Name = "Tache"
		p.Shape = Enum.PartType.Cylinder
		local d = rng:NextNumber(0.9, 1.8)
		p.Size = Vector3.new(0.02, d, d * rng:NextNumber(0.7, 1))
		p.CFrame = CFrame.new(positions[i]) * CFrame.Angles(0, rng:NextNumber(0, math.pi), math.rad(90))
		p.Color = SPOT_COLOR
		p.Material = Enum.Material.SmoothPlastic
		p.Transparency = 0.25
		p.Anchored = true
		p.CanCollide = false
		p.CanTouch = false
		p.CanQuery = false
		p.CastShadow = false
		p.Parent = folder
		table.insert(spots, p)
	end
end

-- Ajoute (ou retire si négatif) de la propreté, bornée 0..100.
function CleanlinessService.Add(delta: number)
	local data = ShopState.data
	if not data then
		return
	end
	local d = data :: any
	d.cleanliness = math.clamp((tonumber(d.cleanliness) or CFG.Start) + delta, 0, 100)
	ShopState.MarkDirty()
	refreshSpots()
end

function CleanlinessService.OnCustomerServed()
	CleanlinessService.Add(-CFG.PerCustomer)
end

function CleanlinessService.OnSlice()
	CleanlinessService.Add(-CFG.PerSlice)
end

-- Ménage rapide de fermeture (chaque NextDay).
function CleanlinessService.NightReset()
	CleanlinessService.Add(CFG.NightReset)
end

function CleanlinessService.Init()
	ShopState.DataReplaced:Connect(function()
		for _, s in spots do
			s:Destroy()
		end
		table.clear(spots)
		table.clear(positions)
		refreshSpots()
	end)
	refreshSpots()
end

return CleanlinessService
