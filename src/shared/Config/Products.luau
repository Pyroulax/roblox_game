--!strict
-- Catalogue des produits de L'Epi Se Rit (V1).
-- unit = "kg" : vendu au poids (quantités de commande en grammes) ; "piece" : vendu à l'unité.
-- steps = étapes de préparation dans l'ordre : "slice" (Trancheuse), "weigh" (Balance), "take" (prise directe à `takeStation`).
-- display = vitrine/étagère où le produit est exposé ; slot = position (1..n) dans cette vitrine.
-- buyPrice = prix d'achat fournisseur (par kg ou par pièce) ; sellPrice = prix de vente par défaut.
-- shelfLife = nombre de journées avant péremption d'un lot livré.

export type Product = {
	id: string,
	name: string,
	category: "Charcuterie" | "Fromage" | "Plat" | "Tapenade",
	unit: "kg" | "piece",
	buyPrice: number,
	sellPrice: number,
	shelfLife: number,
	steps: { string },
	takeStation: string?,
	display: string,
	slot: number,
	color: Color3,
	orderMin: number, -- quantité minimale commandée par un client (grammes ou pièces)
	orderMax: number,
	orderStep: number,
	startStock: number, -- stock de départ (kg ou pièces)
}

local C = Color3.fromRGB

local list: { Product } = {
	-- Charcuterie : trancheuse puis balance
	{ id = "jambon_parme", name = "Jambon de Parme", category = "Charcuterie", unit = "kg", buyPrice = 18, sellPrice = 35, shelfLife = 6,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 1, color = C(214, 120, 118),
		orderMin = 100, orderMax = 400, orderStep = 50, startStock = 3 },
	{ id = "coppa", name = "Coppa", category = "Charcuterie", unit = "kg", buyPrice = 16, sellPrice = 32, shelfLife = 6,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 2, color = C(150, 52, 58),
		orderMin = 100, orderMax = 300, orderStep = 50, startStock = 2 },
	{ id = "salami", name = "Salami", category = "Charcuterie", unit = "kg", buyPrice = 12, sellPrice = 25, shelfLife = 8,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 3, color = C(168, 60, 62),
		orderMin = 100, orderMax = 300, orderStep = 50, startStock = 2 },
	{ id = "mortadelle", name = "Mortadelle", category = "Charcuterie", unit = "kg", buyPrice = 9, sellPrice = 19, shelfLife = 6,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 4, color = C(236, 170, 170),
		orderMin = 150, orderMax = 400, orderStep = 50, startStock = 2 },
	{ id = "speck", name = "Speck", category = "Charcuterie", unit = "kg", buyPrice = 17, sellPrice = 34, shelfLife = 6,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 5, color = C(120, 62, 52),
		orderMin = 100, orderMax = 300, orderStep = 50, startStock = 2 },

	-- Fromages : balance (mozzarella à l'unité)
	{ id = "parmesan", name = "Parmesan", category = "Fromage", unit = "kg", buyPrice = 14, sellPrice = 29.5, shelfLife = 10,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 1, color = C(236, 210, 140),
		orderMin = 150, orderMax = 500, orderStep = 50, startStock = 3 },
	{ id = "pecorino", name = "Pecorino", category = "Fromage", unit = "kg", buyPrice = 13, sellPrice = 26, shelfLife = 10,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 2, color = C(240, 226, 186),
		orderMin = 150, orderMax = 400, orderStep = 50, startStock = 2 },
	{ id = "mozzarella", name = "Mozzarella", category = "Fromage", unit = "piece", buyPrice = 1.2, sellPrice = 3.5, shelfLife = 3,
		steps = { "take" }, takeStation = "Etalage_Droit", display = "Etalage_Droit", slot = 3, color = C(248, 248, 244),
		orderMin = 1, orderMax = 3, orderStep = 1, startStock = 12 },
	{ id = "gorgonzola", name = "Gorgonzola", category = "Fromage", unit = "kg", buyPrice = 11, sellPrice = 24, shelfLife = 6,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 4, color = C(226, 222, 196),
		orderMin = 150, orderMax = 350, orderStep = 50, startStock = 2 },

	-- Plats cuisinés
	{ id = "lasagnes", name = "Lasagnes (portion)", category = "Plat", unit = "piece", buyPrice = 3.5, sellPrice = 8, shelfLife = 2,
		steps = { "take" }, takeStation = "Etalage_Droit", display = "Etalage_Droit", slot = 5, color = C(214, 120, 60),
		orderMin = 1, orderMax = 4, orderStep = 1, startStock = 10 },
	{ id = "raviolis", name = "Raviolis", category = "Plat", unit = "kg", buyPrice = 9, sellPrice = 22, shelfLife = 3,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 6, color = C(244, 222, 160),
		orderMin = 200, orderMax = 600, orderStep = 50, startStock = 2 },
	{ id = "gnocchis", name = "Gnocchis", category = "Plat", unit = "kg", buyPrice = 4, sellPrice = 12, shelfLife = 3,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 7, color = C(246, 236, 206),
		orderMin = 250, orderMax = 750, orderStep = 50, startStock = 2 },

	-- Tapenade : prise directe sur l'étagère murale
	{ id = "tapenade_noire", name = "Tapenade noire", category = "Tapenade", unit = "piece", buyPrice = 2.5, sellPrice = 6.9, shelfLife = 30,
		steps = { "take" }, takeStation = "Etageres_Murales", display = "Etageres_Murales", slot = 1, color = C(46, 40, 38),
		orderMin = 1, orderMax = 2, orderStep = 1, startStock = 10 },
	{ id = "tapenade_verte", name = "Tapenade verte", category = "Tapenade", unit = "piece", buyPrice = 2.5, sellPrice = 6.9, shelfLife = 30,
		steps = { "take" }, takeStation = "Etageres_Murales", display = "Etageres_Murales", slot = 2, color = C(110, 120, 52),
		orderMin = 1, orderMax = 2, orderStep = 1, startStock = 10 },
}

local byId: { [string]: Product } = {}
for _, p in list do
	byId[p.id] = p
end

local Products = {}
Products.List = list
Products.ById = byId

function Products.Get(id: string): Product?
	return byId[id]
end

-- Quantité de commande -> quantité de stock (grammes -> kg pour les produits au poids).
function Products.ToStockUnits(p: Product, orderQty: number): number
	if p.unit == "kg" then
		return orderQty / 1000
	end
	return orderQty
end

-- Prix d'une quantité de commande au prix de vente donné.
function Products.LinePrice(p: Product, orderQty: number, unitPrice: number): number
	return Products.ToStockUnits(p, orderQty) * unitPrice
end

return Products
