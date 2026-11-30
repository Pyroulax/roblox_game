--!strict
-- Vitrines (spec §5) : modèle importé Assets.Products.<id> (V1.1) ou repli low-poly V1, avec étiquette prix.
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
	depth: number, -- profondeur utilisable pour les modèles (studs, centrée sur z)
	maxHeight: number, -- hauteur utilisable au-dessus de y (vitre / tablette supérieure)
}
local SHELVES: { [string]: Shelf } = {
	Etalage_Gauche = { xMin = 15, xMax = 26.6, y = 2.85, z = -20.6, labelZ = -19.05, labelFace = Enum.NormalId.Back, slots = 8, depth = 1.8, maxHeight = 1.3 },
	Etalage_Droit = { xMin = 29.7, xMax = 42, y = 2.85, z = -20.6, labelZ = -19.05, labelFace = Enum.NormalId.Back, slots = 8, depth = 1.8, maxHeight = 1.3 },
	Etageres_Murales = { xMin = 16.6, xMax = 43.6, y = 4.6, z = -30.2, labelZ = -29.62, labelFace = Enum.NormalId.Back, slots = 2, depth = 0.9, maxHeight = 1.3 },
}

local REFRESH_DEBOUNCE = 0.1
-- Modèles V1.1 (ReplicatedStorage.Assets.Products.<id>) : place occupée dans un emplacement.
local SLOT_FILL = 0.85 -- fraction de la largeur d'un emplacement utilisée (marge entre produits)
local MAX_SLOT_WIDTH = 3 -- studs : les grands emplacements (étagère murale) restent compacts
local MIN_COPY_SCALE_RATIO = 0.6 -- en dessous (vs 1 exemplaire), on montre moins d'exemplaires

-- V1.3 : nombre d'emplacements par vitrine fourni par Products.DisplaySlots (8/8/2).
for name, shelf in SHELVES do
	local n = (Products.DisplaySlots :: any)[name]
	if type(n) == "number" and n >= 1 then
		shelf.slots = n
	end
end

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
-- Nombre d'exemplaires visibles (1 à 3) selon le remplissage de la VITRINE (V1.4 §2).
local function visualCount(p: Product, shown: number): number
	local capacity = math.max(ShopState.DisplayCapacity(p), 1e-3)
	return math.clamp(math.ceil(shown / capacity * 3 - 1e-6), 1, 3)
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
	elseif p.category == "Cave" then
		-- bouteilles : corps + goulot (repli V1.3)
		for i = 1, count do
			local pos = base + Vector3.new((i - 2) * 0.4, 0, 0)
			part(model, "Bouteille", Enum.PartType.Cylinder, Vector3.new(0.8, 0.32, 0.32),
				VERTICAL + pos + Vector3.new(0, 0.4, 0), color, Enum.Material.Glass)
			part(model, "Goulot", Enum.PartType.Cylinder, Vector3.new(0.35, 0.12, 0.12),
				VERTICAL + pos + Vector3.new(0, 0.97, 0), color, Enum.Material.Glass)
		end
	else
		-- pots (tapenade) : corps sombre + couvercle
		for i = 1, count do
			local pos = base + Vector3.new((i - 2) * 0.46, 0, 0) -- V1.3 : 8 emplacements, plus serrés
			part(model, "Pot", Enum.PartType.Cylinder, Vector3.new(0.55, 0.45, 0.45),
				VERTICAL + pos + Vector3.new(0, 0.275, 0), color, Enum.Material.Glass)
			part(model, "Couvercle", Enum.PartType.Cylinder, Vector3.new(0.1, 0.47, 0.47),
				VERTICAL + pos + Vector3.new(0, 0.6, 0), Color3.fromRGB(165, 196, 58))
		end
	end
end

-- Modèles importés (V1.1) -----------------------------------------------------------------

local function productTemplate(id: string): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild("Products")
	local m = folder and folder:FindFirstChild(id)
	if m and m:IsA("Model") and m:FindFirstChildWhichIsA("BasePart", true) then
		return m
	end
	return nil
end

-- Boîte englobante alignée sur les axes du monde (min, max) des pièces d'un modèle.
local function worldAABB(model: Model): (Vector3, Vector3)
	local minV = Vector3.one * math.huge
	local maxV = -Vector3.one * math.huge
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			local cf, half = d.CFrame, d.Size / 2
			for _, sx in { -1, 1 } do
				for _, sy in { -1, 1 } do
					for _, sz in { -1, 1 } do
						local c = cf:PointToWorldSpace(Vector3.new(half.X * sx, half.Y * sy, half.Z * sz))
						minV = minV:Min(c)
						maxV = maxV:Max(c)
					end
				end
			end
		end
	end
	return minV, maxV
end

-- Facteur de réduction (≤ 1) pour qu'une boîte `size` tienne dans w × h × d.
local function fitScale(size: Vector3, w: number, h: number, d: number): number
	return math.min(1, w / math.max(size.X, 1e-3), h / math.max(size.Y, 1e-3), d / math.max(size.Z, 1e-3))
end

-- Clone ancré, non collisionnable, réduit et posé (centre du bas de sa boîte) en `bottom`.
local function placeCopy(template: Model, scale: number, bottom: Vector3): Model
	local copy = template:Clone()
	for _, d in copy:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanTouch = false
			d.CanQuery = false
			d.CastShadow = false
		elseif d:IsA("Script") or d:IsA("LocalScript") then
			d:Destroy()
		end
	end
	if scale < 0.999 then
		copy:ScaleTo(copy:GetScale() * scale)
	end
	-- Recalage d'après la boîte réelle : ne dépend pas de l'exactitude du pivot du gabarit.
	local minV, maxV = worldAABB(copy)
	local currentBottom = Vector3.new((minV.X + maxV.X) / 2, minV.Y, (minV.Z + maxV.Z) / 2)
	copy:PivotTo(copy:GetPivot() + (bottom - currentBottom))
	return copy
end

-- Construit 1 à `count` exemplaires du modèle dans l'emplacement. Retourne false si impossible.
local function buildFromTemplate(model: Model, template: Model, base: Vector3, shelf: Shelf, count: number): boolean
	local minV, maxV = worldAABB(template)
	local size = maxV - minV
	if size.X ~= size.X or size.Magnitude <= 0 or size.Magnitude == math.huge then
		return false
	end
	local slotWidth = math.min((shelf.xMax - shelf.xMin) / shelf.slots, MAX_SLOT_WIDTH) * SLOT_FILL
	local single = fitScale(size, slotWidth, shelf.maxHeight, shelf.depth)

	-- Disposition côte à côte (X) ou l'un derrière l'autre (Z), la plus grande échelle l'emporte ;
	-- on retire des exemplaires plutôt que de les rendre minuscules.
	local n, scale, alongX = 1, single, true
	for tryCount = count, 1, -1 do
		local sx = fitScale(size, slotWidth / tryCount, shelf.maxHeight, shelf.depth)
		local sz = fitScale(size, slotWidth, shelf.maxHeight, shelf.depth / tryCount)
		local best = math.max(sx, sz)
		if tryCount == 1 or best >= single * MIN_COPY_SCALE_RATIO then
			n, scale, alongX = tryCount, best, sx >= sz
			break
		end
	end

	local step = if alongX then slotWidth / n else shelf.depth / n
	for i = 1, n do
		local offset = (i - (n + 1) / 2) * step
		local pos = base + (if alongX then Vector3.new(offset, 0, 0) else Vector3.new(0, 0, offset))
		local copy = placeCopy(template, scale, pos)
		copy.Name = "Exemplaire" .. i
		copy.Parent = model
	end
	return true
end

local function buildLabel(model: Model, p: Product, base: Vector3, shelf: Shelf, price: number)
	local size = Vector3.new(1.35, 0.55, 0.05) -- V1.3 : emplacements de 1,45 stud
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
	local stock = ShopState.data and ShopState.DisplayTotal(p.id) or 0 -- V1.4 : quantité en vitrine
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
	local template = productTemplate(p.id)
	local ok, built = false, false
	if template then
		ok, built = pcall(buildFromTemplate, model, template, base, shelf, count)
		if not ok then
			warn("[DisplayService] modèle " .. p.id .. " inutilisable, repli sur les Parts :", built)
		end
	end
	if not (ok and built) then
		model:ClearAllChildren()
		buildShape(model, p, base, count) -- repli V1
	end
	buildLabel(model, p, base, shelf, price)
	model.Parent = folder
	items[p.id] = model
	lastCount[p.id] = count
end

-- Cartons de livraison à ranger (V1.4 §3) : pile de Parts kraft devant la chambre froide.
local CARTONS_BASE = Vector3.new(30, 0.3, -33) -- sol devant la porte de la chambre froide
local CARTON_SIZE = Vector3.new(1.4, 1, 1.1)
local CARTONS_MAX = 8
local CARTON_COLOR = Color3.fromRGB(176, 136, 92)
local cartons: Model? = nil
local cartonCount = -1

local function refreshCartons(folder: Folder)
	local data = ShopState.data
	local n = 0
	if data and data.toStoreLots then
		for _, lots in data.toStoreLots do
			if ShopState.LotsTotal(lots) > 0 then
				n += 1
			end
		end
	end
	n = math.min(n, CARTONS_MAX)
	if n == cartonCount and (n == 0 or (cartons and cartons.Parent)) then
		return
	end
	cartonCount = n
	if cartons then
		cartons:Destroy()
		cartons = nil
	end
	if n == 0 then
		return
	end
	local model = Instance.new("Model")
	model.Name = "Cartons"
	local okMat, cardboard = pcall(function()
		return (Enum.Material :: any).Cardboard
	end)
	for i = 1, n do
		-- 2 colonnes de 4 au plus, légère rotation pour un aspect empilé
		local col = (i - 1) % 2
		local row = math.floor((i - 1) / 2)
		local pos = CARTONS_BASE + Vector3.new(col * (CARTON_SIZE.X + 0.1) - 0.75, CARTON_SIZE.Y * (row + 0.5), 0)
		local c = part(model, "Carton", Enum.PartType.Block, CARTON_SIZE,
			CFrame.new(pos) * CFrame.Angles(0, math.rad(((i * 37) % 11) - 5), 0), CARTON_COLOR,
			if okMat and cardboard then cardboard else Enum.Material.SmoothPlastic)
		c.CastShadow = true
	end
	model.Parent = folder
	cartons = model
end

function DisplayService.Refresh()
	local folder = ShopState.RuntimeFolder("Display")
	for _, p in Products.List do
		refreshProduct(p, folder)
	end
	refreshCartons(folder)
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
