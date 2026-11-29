--!strict
-- Vitrines (spec §5) : un objet low-poly simple par produit en stock, avec étiquette prix.
-- Tout est créé dans Workspace.Runtime.Display ; la map n'est jamais modifiée.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Products = require(Shared.Config.Products)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local StockService = require(script.Parent.StockService)

type Product = Products.Product

-- Géométrie des présentoirs (spec §5, relevée dans la map).
type Shelf = {
	xMin: number,
	xMax: number,
	y: number, -- dessus du plateau
	z: number, -- profondeur des produits
	labelZ: number, -- position de l'étiquette
	labelFace: Enum.NormalId, -- face lisible
	slots: number,
}
local SHELVES: { [string]: Shelf } = {
	Etalage_Gauche = { xMin = 15, xMax = 26.6, y = 2.85, z = -20.6, labelZ = -19.05, labelFace = Enum.NormalId.Back, slots = 5 },
	Etalage_Droit = { xMin = 29.7, xMax = 42, y = 2.85, z = -20.6, labelZ = -19.05, labelFace = Enum.NormalId.Back, slots = 7 },
	Etageres_Murales = { xMin = 16.6, xMax = 43.6, y = 4.6, z = -30.2, labelZ = -29.62, labelFace = Enum.NormalId.Back, slots = 2 },
}

local REFRESH_DEBOUNCE = 0.1

local DisplayService = {}

local items: { [string]: Model } = {}
local lastCount: { [string]: number } = {}
local refreshQueued = false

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
	p.CastShadow = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function slotCenter(p: Product): (Vector3?, Shelf?)
	local shelf = SHELVES[p.display]
	if not shelf then
		return nil, nil
	end
	local width = (shelf.xMax - shelf.xMin) / shelf.slots
	local x = shelf.xMin + (p.slot - 0.5) * width
	return Vector3.new(x, shelf.y, shelf.z), shelf
end

-- Nombre de pièces visibles selon le stock (1 à 3).
local function visualCount(p: Product, stock: number): number
	local per = p.unit == "kg" and 1 or 4
	return math.clamp(math.ceil(stock / per), 1, 3)
end

local VERTICAL = CFrame.Angles(0, 0, math.rad(90)) -- axe des cylindres vertical

local function buildShape(model: Model, p: Product, base: Vector3, count: number)
	local color = p.color
	if p.category == "Charcuterie" then
		-- pièces cylindriques couchées (axe X), une tranche plus claire devant
		for i = 1, count do
			local offset = Vector3.new(0, 0, (i - (count + 1) / 2) * 0.75)
			local d = 0.65
			part(model, "Piece", Enum.PartType.Cylinder, Vector3.new(1.3, d, d),
				CFrame.new(base + offset + Vector3.new(0, d / 2, 0)), color)
			part(model, "Coupe", Enum.PartType.Cylinder, Vector3.new(0.05, d * 0.85, d * 0.85),
				CFrame.new(base + offset + Vector3.new(0.66, d / 2, 0)), color:Lerp(Color3.new(1, 1, 1), 0.35))
		end
	elseif p.category == "Fromage" and p.unit == "kg" then
		-- meules (cylindres verticaux) empilées
		for i = 1, count do
			local h = 0.4
			part(model, "Meule", Enum.PartType.Cylinder, Vector3.new(h, 1.2, 1.2),
				VERTICAL + base + Vector3.new(0, h / 2 + (i - 1) * h, 0), color)
		end
	elseif p.category == "Fromage" then
		-- boules (mozzarella)
		for i = 1, count do
			part(model, "Boule", Enum.PartType.Ball, Vector3.new(0.5, 0.5, 0.5),
				CFrame.new(base + Vector3.new((i - 2) * 0.5, 0.25, 0)), color)
		end
	elseif p.category == "Plat" then
		-- barquettes : bac gris + garniture colorée
		for i = 1, math.min(count, 2) do
			local offset = Vector3.new(0, 0, (i - 1.5) * 1.1)
			part(model, "Bac", Enum.PartType.Block, Vector3.new(1.3, 0.3, 1.0),
				CFrame.new(base + offset + Vector3.new(0, 0.15, 0)), Color3.fromRGB(170, 172, 176), Enum.Material.Metal)
			part(model, "Garniture", Enum.PartType.Block, Vector3.new(1.15, 0.1, 0.85),
				CFrame.new(base + offset + Vector3.new(0, 0.33, 0)), color)
		end
	else
		-- pots (tapenade) : corps sombre + couvercle
		for i = 1, count do
			local pos = base + Vector3.new((i - 2) * 0.6, 0, 0)
			part(model, "Pot", Enum.PartType.Cylinder, Vector3.new(0.55, 0.45, 0.45),
				VERTICAL + pos + Vector3.new(0, 0.275, 0), color, Enum.Material.Glass)
			part(model, "Couvercle", Enum.PartType.Cylinder, Vector3.new(0.1, 0.47, 0.47),
				VERTICAL + pos + Vector3.new(0, 0.6, 0), Color3.fromRGB(165, 196, 58))
		end
	end
end

local function buildLabel(model: Model, p: Product, base: Vector3, shelf: Shelf, price: number)
	local size = Vector3.new(1.5, 0.55, 0.05)
	local y = shelf.y + 0.3
	local label = part(model, "Etiquette", Enum.PartType.Block, size,
		CFrame.new(base.X, y, shelf.labelZ), Color3.fromRGB(30, 31, 34))
	local gui = Instance.new("SurfaceGui")
	gui.Name = "Prix"
	gui.Face = shelf.labelFace
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 100
	gui.LightInfluence = 0
	gui.Parent = label

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "Nom"
	nameLabel.BackgroundTransparency = 1
	nameLabel.Size = UDim2.fromScale(1, 0.42)
	nameLabel.Position = UDim2.fromScale(0, 0.04)
	nameLabel.Text = p.name
	nameLabel.TextColor3 = Color3.fromRGB(245, 243, 236)
	nameLabel.TextScaled = true
	nameLabel.Font = Enum.Font.Gotham
	nameLabel.Parent = gui

	local priceLabel = Instance.new("TextLabel")
	priceLabel.Name = "Montant"
	priceLabel.BackgroundTransparency = 1
	priceLabel.Size = UDim2.fromScale(1, 0.5)
	priceLabel.Position = UDim2.fromScale(0, 0.46)
	priceLabel.Text = Format.UnitPrice(p.unit, price)
	priceLabel.TextColor3 = Color3.fromHex("A5C43A")
	priceLabel.TextScaled = true
	priceLabel.Font = Enum.Font.GothamBold
	priceLabel.Parent = gui
end

local function setPriceText(model: Model, p: Product, price: number)
	local label = model:FindFirstChild("Etiquette")
	local gui = label and label:FindFirstChild("Prix")
	local amount = gui and gui:FindFirstChild("Montant")
	if amount and amount:IsA("TextLabel") then
		amount.Text = Format.UnitPrice(p.unit, price)
	end
end

local function refreshProduct(p: Product, folder: Folder)
	local stock = ShopState.data and ShopState.StockTotal(p.id) or 0
	local existing = items[p.id]
	if stock <= 0 then
		if existing then
			existing:Destroy()
			items[p.id] = nil
			lastCount[p.id] = nil
		end
		return
	end
	local base, shelf = slotCenter(p)
	if not base or not shelf then
		return
	end
	local price = StockService.Price(p.id)
	local count = visualCount(p, stock)
	if existing and lastCount[p.id] == count then
		setPriceText(existing, p, price)
		return
	end
	if existing then
		existing:Destroy()
	end
	local model = Instance.new("Model")
	model.Name = p.id
	buildShape(model, p, base, count)
	buildLabel(model, p, base, shelf, price)
	model.Parent = folder
	items[p.id] = model
	lastCount[p.id] = count
end

function DisplayService.Refresh()
	local folder = ShopState.RuntimeFolder("Display")
	for _, p in Products.List do
		refreshProduct(p, folder)
	end
end

local function queueRefresh()
	if refreshQueued then
		return
	end
	refreshQueued = true
	task.delay(REFRESH_DEBOUNCE, function()
		refreshQueued = false
		DisplayService.Refresh()
	end)
end

function DisplayService.Init()
	StockService.Changed:Connect(queueRefresh)
	ShopState.DataReplaced:Connect(queueRefresh)
	DisplayService.Refresh()
end

return DisplayService
