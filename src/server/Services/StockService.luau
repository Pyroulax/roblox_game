--!strict
-- Stock en lots FIFO, péremption, livraisons, commandes fournisseurs, prix (spec §5).
-- V1.4 (Lot A) : réserve (stockLots) / vitrine (displayLots) / cartons à ranger (toStoreLots) /
-- ingrédients (ingredientLots). Les clients achètent en vitrine ; la livraison arrive en cartons.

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

-- Déclenché quand le stock, la vitrine, les cartons ou un prix changent (vitrines, snapshot).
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

local lotsTotal = ShopState.LotsTotal

-- Consomme `qty` d'une liste de lots en FIFO. false (rien consommé) si insuffisant.
local function consumeLots(lots: { Lot }?, qty: number): boolean
	if qty <= EPS then
		return true
	end
	if not lots or lotsTotal(lots) + EPS < qty then
		return false
	end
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
	return true
end

-- Vente : consomme `qty` (unités de stock) dans la VITRINE (V1.4 §2).
function StockService.ConsumeDisplay(productId: string, qty: number): boolean
	local data = ShopState.data
	if not data or not consumeLots(data.displayLots[productId], qty) then
		return false
	end
	changed()
	return true
end

-- Consomme dans la réserve (conservé pour compatibilité ; plus utilisé par la vente).
function StockService.Consume(productId: string, qty: number): boolean
	local data = ShopState.data
	if not data or not consumeLots(data.stockLots[productId], qty) then
		return false
	end
	changed()
	return true
end

-- Remplit la vitrine d'un produit depuis la réserve (FIFO, échéances conservées), jusqu'à la capacité.
-- Retourne la quantité déplacée (0 si vitrine pleine ou réserve vide).
function StockService.RefillDisplay(productId: string): number
	local data = ShopState.data
	local p = Products.Get(productId)
	if not data or not p then
		return 0
	end
	local room = ShopState.DisplayCapacity(p) - ShopState.DisplayTotal(productId)
	local available = ShopState.StockTotal(productId)
	local qty = math.min(room, available)
	if p.unit ~= "kg" then
		qty = math.floor(qty + EPS)
	end
	if qty <= EPS then
		return 0
	end
	local moved = ShopState.MoveLots(data.stockLots[productId], data.displayLots[productId], qty)
	changed()
	return moved
end

-- Peut-on remplir la vitrine de ce produit maintenant ? (place libre et réserve non vide)
function StockService.CanRefill(productId: string): (boolean, string?)
	local p = Products.Get(productId)
	if not p then
		return false, "Produit inconnu."
	end
	local room = ShopState.DisplayCapacity(p) - ShopState.DisplayTotal(productId)
	if room <= EPS or (p.unit ~= "kg" and room < 1) then
		return false, "La vitrine de " .. p.name .. " est déjà pleine."
	end
	if ShopState.StockTotal(productId) <= EPS then
		return false, "Plus de " .. p.name .. " en réserve."
	end
	return true, nil
end

-- Range toute la livraison en cartons : produits -> réserve, kits -> réserve d'ingrédients.
-- Retourne le nombre de références rangées.
function StockService.StoreDelivery(): number
	local data = ShopState.data
	if not data then
		return 0
	end
	local count = 0
	for id, lots in data.toStoreLots do
		if lotsTotal(lots) > 0 then
			local target: { Lot }? = nil
			if Products.Get(id) then
				target = data.stockLots[id]
			elseif Products.IngredientsById[id] then
				target = data.ingredientLots[id]
			end
			if target then
				for _, lot in lots do
					table.insert(target, { qty = lot.qty, expiresDay = lot.expiresDay })
				end
				sortLots(target)
				count += 1
			end
		end
	end
	data.toStoreLots = {}
	changed()
	return count
end

-- Ingrédients (V1.4 §4) -----------------------------------------------------------------

function StockService.ConsumeIngredient(id: string, qty: number): boolean
	local data = ShopState.data
	if not data or not consumeLots(data.ingredientLots[id], qty) then
		return false
	end
	changed()
	return true
end

-- Rend un kit (mission de cuisine interrompue : aucune perte de stock).
function StockService.RefundIngredient(id: string, qty: number, expiresDay: number)
	local data = ShopState.data
	if not data or qty <= 0 then
		return
	end
	local lots = data.ingredientLots[id]
	if not lots then
		lots = {}
		data.ingredientLots[id] = lots
	end
	table.insert(lots, { qty = qty, expiresDay = expiresDay })
	sortLots(lots)
	changed()
end

-- Échéance du plus ancien kit (pour un éventuel remboursement).
function StockService.OldestIngredientExpiry(id: string): number?
	local data = ShopState.data
	local lots = data and data.ingredientLots[id]
	if not lots or #lots == 0 then
		return nil
	end
	sortLots(lots)
	return lots[1].expiresDay
end

-- Ajoute des portions cuisinées à la réserve (échéance : shelfLife du produit à partir d'aujourd'hui).
function StockService.AddToReserve(productId: string, qty: number)
	local data = ShopState.data
	local p = Products.Get(productId)
	if not data or not p or qty <= 0 then
		return
	end
	local lots = data.stockLots[productId]
	table.insert(lots, { qty = qty, expiresDay = data.day + p.shelfLife - 1 })
	sortLots(lots)
	changed()
end

-- Péremption / livraisons ---------------------------------------------------------------

-- Jette les lots périmés (expiresDay < newDay) de lots[] ; retourne la valeur perdue.
local function expire(lots: { Lot }?, newDay: number, unitCost: number): number
	local lost = 0
	if not lots then
		return 0
	end
	for i = #lots, 1, -1 do
		if lots[i].expiresDay < newDay then
			lost += lots[i].qty * unitCost
			table.remove(lots, i)
		end
	end
	return lost
end

local function buyPriceOf(id: string): number
	local p = Products.Get(id)
	if p then
		return p.buyPrice
	end
	local ing = Products.IngredientsById[id]
	return if ing then ing.buyPrice else 0
end

-- Jette les lots périmés pour le nouveau jour (réserve, vitrine, cartons, ingrédients).
-- Retourne la valeur d'achat perdue.
function StockService.ExpireLots(newDay: number): number
	local data = ShopState.data
	local today = ShopState.today
	if not data or not today then
		return 0
	end
	local lost = 0
	for _, p in Products.List do
		lost += expire(data.stockLots[p.id], newDay, p.buyPrice)
		lost += expire(data.displayLots[p.id], newDay, p.buyPrice)
	end
	for _, ing in Products.Ingredients do
		lost += expire(data.ingredientLots[ing.id], newDay, ing.buyPrice)
	end
	for id, lots in data.toStoreLots do
		lost += expire(lots, newDay, buyPriceOf(id))
	end
	lost = ShopState.Round(lost, 2)
	data.month.waste += lost
	today.waste += lost
	changed()
	return lost
end

-- V1.4 §3 : les livraisons arrivent en cartons à ranger (toStoreLots), pas en réserve.
-- Retourne le nombre de références livrées.
function StockService.DeliverPending(newDay: number): number
	local data = ShopState.data
	if not data then
		return 0
	end
	local count = 0
	for id, qty in data.pendingDeliveries do
		if type(qty) == "number" and qty > 0 then
			local p = Products.Get(id)
			local ing = Products.IngredientsById[id]
			local shelfLife = if p then p.shelfLife elseif ing then ing.shelfLife else nil
			if shelfLife then
				local lots = data.toStoreLots[id]
				if not lots then
					lots = {}
					data.toStoreLots[id] = lots
				end
				table.insert(lots, { qty = qty, expiresDay = newDay + shelfLife - 1 })
				sortLots(lots)
				count += 1
			end
		end
	end
	data.pendingDeliveries = {}
	changed()
	return count
end

local function isInteger(n: number): boolean
	return n == n and n ~= math.huge and n ~= -math.huge and math.floor(n) == n
end

-- Remote : PlaceSupplierOrder({[productId | ingredientId] = qty}) -> ok, message
-- V1.4 §4 : les produits faits maison sont refusés ; les kits d'ingrédients sont acceptés.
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
	local lines: { { id: string, qty: number, price: number } } = {}
	local entries = 0
	for id, qty in cart do
		entries += 1
		if entries > #Products.List + #Products.Ingredients then
			return false, "Panier invalide."
		end
		if type(id) ~= "string" then
			return false, "Produit inconnu."
		end
		local p = Products.Get(id)
		local ing = Products.IngredientsById[id]
		if not p and not ing then
			return false, "Produit inconnu."
		end
		if p and Products.IsHomemade(id) then
			return false, p.name .. " est fait maison : commande plutôt ses ingrédients."
		end
		if type(qty) ~= "number" or not isInteger(qty) or qty < 0 or qty > MAX_ORDER_QTY_PER_PRODUCT then
			return false, "Quantité invalide."
		end
		if qty > 0 then
			table.insert(lines, { id = id, qty = qty, price = if p then p.buyPrice else (ing :: any).buyPrice })
		end
	end
	if #lines == 0 then
		return false, "Le panier est vide."
	end
	local cost = 0
	for _, line in lines do
		cost += line.price * line.qty
		data.pendingDeliveries[line.id] = (data.pendingDeliveries[line.id] or 0) + line.qty
	end
	cost = ShopState.Round(cost, 2)
	data.supplierBill = ShopState.Round(data.supplierBill + cost, 2)
	data.month.supplierCosts = ShopState.Round(data.month.supplierCosts + cost, 2)
	ShopState.MarkDirty()
	return true, "Commande passée : " .. Format.Money(cost) .. " (livraison demain matin en cartons, payée en fin de mois)."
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
