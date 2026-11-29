--!strict
-- Stock en lots FIFO, péremption, livraisons, commandes fournisseurs, prix (spec §5).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Products = require(Shared.Config.Products)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local Signal = require(script.Parent.Signal)

type Lot = ShopState.Lot

-- Garde-fou anti-abus (non défini dans GameConfig) : quantité max par produit et par commande.
local MAX_ORDER_QTY_PER_PRODUCT = 999
local EPS = 1e-6

local StockService = {}

-- Déclenché quand le stock ou un prix change (vitrines, snapshot).
StockService.Changed = Signal.new()

local function changed()
	ShopState.MarkDirty()
	StockService.Changed:Fire()
end

function StockService.NotifyChanged()
	changed()
end

local function sortLots(lots: { Lot })
	table.sort(lots, function(a, b)
		return a.expiresDay < b.expiresDay
	end)
end

-- Consomme `qty` (unités de stock) en FIFO (lots les plus anciens d'abord).
-- Retourne false sans rien consommer si le stock est insuffisant.
function StockService.Consume(productId: string, qty: number): boolean
	local data = ShopState.data
	if not data then
		return false
	end
	if qty <= EPS then
		return true
	end
	if ShopState.StockTotal(productId) + EPS < qty then
		return false
	end
	local lots = data.stockLots[productId]
	sortLots(lots)
	local remaining = qty
	while remaining > EPS and #lots > 0 do
		local lot = lots[1]
		if lot.qty <= remaining + EPS then
			remaining -= lot.qty
			table.remove(lots, 1)
		else
			lot.qty = ShopState.Round(lot.qty - remaining, 6)
			remaining = 0
		end
	end
	changed()
	return true
end

-- Jette les lots périmés pour le nouveau jour (expiresDay < newDay). Retourne la valeur d'achat perdue.
function StockService.ExpireLots(newDay: number): number
	local data = ShopState.data
	local today = ShopState.today
	if not data or not today then
		return 0
	end
	local lost = 0
	for _, p in Products.List do
		local lots = data.stockLots[p.id]
		for i = #lots, 1, -1 do
			if lots[i].expiresDay < newDay then
				lost += lots[i].qty * p.buyPrice
				table.remove(lots, i)
			end
		end
	end
	lost = ShopState.Round(lost, 2)
	data.month.waste += lost
	today.waste += lost
	changed()
	return lost
end

-- Ajoute les livraisons en attente comme nouveaux lots. Retourne le nombre de produits livrés.
function StockService.DeliverPending(newDay: number): number
	local data = ShopState.data
	if not data then
		return 0
	end
	local count = 0
	for _, p in Products.List do
		local qty = data.pendingDeliveries[p.id]
		if type(qty) == "number" and qty > 0 then
			local lots = data.stockLots[p.id]
			table.insert(lots, { qty = qty, expiresDay = newDay + p.shelfLife - 1 })
			sortLots(lots)
			count += 1
		end
	end
	data.pendingDeliveries = {}
	changed()
	return count
end

local function isInteger(n: number): boolean
	return n == n and n ~= math.huge and n ~= -math.huge and math.floor(n) == n
end

-- Remote : PlaceSupplierOrder({[productId] = qty}) -> ok, message
function StockService.PlaceSupplierOrder(player: Player, cart: any): (boolean, string)
	local data = ShopState.data
	if not ShopState.IsOwner(player) or not data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase ~= "Preparation" and ShopState.phase ~= "Bilan" then
		return false, "Les commandes fournisseurs se passent avant l'ouverture ou pendant le bilan."
	end
	if type(cart) ~= "table" then
		return false, "Panier invalide."
	end
	local lines: { { id: string, qty: number } } = {}
	local entries = 0
	for id, qty in cart do
		entries += 1
		if entries > #Products.List then
			return false, "Panier invalide."
		end
		if type(id) ~= "string" or not Products.Get(id) then
			return false, "Produit inconnu."
		end
		if type(qty) ~= "number" or not isInteger(qty) or qty < 0 or qty > MAX_ORDER_QTY_PER_PRODUCT then
			return false, "Quantité invalide."
		end
		if qty > 0 then
			table.insert(lines, { id = id, qty = qty })
		end
	end
	if #lines == 0 then
		return false, "Le panier est vide."
	end
	local cost = 0
	for _, line in lines do
		local p = Products.Get(line.id) :: Products.Product
		cost += p.buyPrice * line.qty
		data.pendingDeliveries[line.id] = (data.pendingDeliveries[line.id] or 0) + line.qty
	end
	cost = ShopState.Round(cost, 2)
	data.supplierBill = ShopState.Round(data.supplierBill + cost, 2)
	data.month.supplierCosts = ShopState.Round(data.month.supplierCosts + cost, 2)
	ShopState.MarkDirty()
	return true, "Commande passée : " .. Format.Money(cost) .. " (livraison demain matin, payée en fin de mois)."
end

-- Remote : SetPrice(productId, price) -> ok, message
function StockService.SetPrice(player: Player, productId: any, price: any): (boolean, string)
	local data = ShopState.data
	if not ShopState.IsOwner(player) or not data then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	if ShopState.phase == "Faillite" then
		return false, "Impossible : le commerce est en faillite."
	end
	if type(productId) ~= "string" then
		return false, "Produit inconnu."
	end
	local p = Products.Get(productId)
	if not p then
		return false, "Produit inconnu."
	end
	if type(price) ~= "number" or price ~= price or price == math.huge or price == -math.huge then
		return false, "Prix invalide."
	end
	local step = GameConfig.Economy.PriceStep
	local rounded = math.floor(price / step + 0.5) * step
	local maxPrice = math.floor(p.sellPrice * GameConfig.Economy.MaxPriceFactor / step) * step
	rounded = math.clamp(rounded, GameConfig.Economy.MinPrice, math.max(GameConfig.Economy.MinPrice, maxPrice))
	rounded = ShopState.Round(rounded, 2)
	data.prices[p.id] = rounded
	changed()
	return true, p.name .. " : " .. Format.UnitPrice(p.unit, rounded)
end

function StockService.Price(productId: string): number
	local data = ShopState.data
	local p = Products.Get(productId)
	if data and data.prices[productId] then
		return data.prices[productId]
	end
	return p and p.sellPrice or 0
end

return StockService
