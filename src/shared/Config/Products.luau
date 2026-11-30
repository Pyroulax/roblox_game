--!strict
-- Catalogue des produits de L'Epi Se Rit (V1.3).
-- unit = "kg" : vendu au poids (quantités de commande en grammes) ; "piece" : vendu à l'unité.
-- Chaque ligne de commande se prépare ainsi (spec V1.3 §2) :
--   1. « pick » : choisir le bon article dans sa vitrine `display` (gros plan) ;
--   2. `steps` dans l'ordre : "slice" (Trancheuse) puis/ou "weigh" (Balance) — vide pour les articles à l'unité ;
--   3. « deposit » : poser l'article sur la planche de préparation.
-- display = vitrine/étagère où le produit est exposé et pris ; slot = emplacement (1..n, depuis X min).
-- buyPrice = prix d'achat fournisseur (par kg ou par pièce) ; sellPrice = prix de vente par défaut.
-- shelfLife = nombre de journées avant péremption d'un lot livré.
-- orderWeight = poids relatif dans le tirage des commandes (1 = normal ; 0.1 = rare).

export type Product = {
	id: string,
	name: string,
	category: "Charcuterie" | "Fromage" | "Plat" | "Epicerie" | "Cave",
	unit: "kg" | "piece",
	buyPrice: number,
	sellPrice: number,
	shelfLife: number,
	steps: { string },
	display: string,
	slot: number,
	color: Color3,
	orderMin: number, -- quantité minimale commandée par un client (grammes ou pièces)
	orderMax: number,
	orderStep: number,
	orderWeight: number,
	startStock: number, -- stock de départ (kg ou pièces)
}

local C = Color3.fromRGB

local list: { Product } = {
	-- Vitrine de gauche (Etalage_Gauche, X 15..26.6). Slots 1-3 = côté tonneau = droite vue du patron.
	{ id = "tapenade_figue", name = "Tapenade figue", category = "Epicerie", unit = "piece", buyPrice = 2.5, sellPrice = 6.9, shelfLife = 30,
		steps = {}, display = "Etalage_Gauche", slot = 1, color = C(110, 52, 70),
		orderMin = 1, orderMax = 2, orderStep = 1, orderWeight = 1, startStock = 10 },
	{ id = "tapenade_basilic", name = "Tapenade basilic", category = "Epicerie", unit = "piece", buyPrice = 2.5, sellPrice = 6.9, shelfLife = 30,
		steps = {}, display = "Etalage_Gauche", slot = 2, color = C(96, 130, 52),
		orderMin = 1, orderMax = 2, orderStep = 1, orderWeight = 1, startStock = 10 },
	{ id = "olives_provencales", name = "Olives provençales", category = "Epicerie", unit = "kg", buyPrice = 10, sellPrice = 24, shelfLife = 10,
		steps = { "weigh" }, display = "Etalage_Gauche", slot = 3, color = C(120, 112, 46),
		orderMin = 100, orderMax = 300, orderStep = 50, orderWeight = 1, startStock = 2 },
	{ id = "jambon_parme", name = "Jambon de Parme", category = "Charcuterie", unit = "kg", buyPrice = 18, sellPrice = 35, shelfLife = 6,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 4, color = C(214, 120, 118),
		orderMin = 100, orderMax = 400, orderStep = 50, orderWeight = 1, startStock = 3 },
	{ id = "coppa", name = "Coppa", category = "Charcuterie", unit = "kg", buyPrice = 16, sellPrice = 32, shelfLife = 6,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 5, color = C(150, 52, 58),
		orderMin = 100, orderMax = 300, orderStep = 50, orderWeight = 1, startStock = 2 },
	{ id = "salami", name = "Salami", category = "Charcuterie", unit = "kg", buyPrice = 12, sellPrice = 25, shelfLife = 8,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 6, color = C(168, 60, 62),
		orderMin = 100, orderMax = 300, orderStep = 50, orderWeight = 1, startStock = 2 },
	{ id = "mortadelle", name = "Mortadelle", category = "Charcuterie", unit = "kg", buyPrice = 9, sellPrice = 19, shelfLife = 6,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 7, color = C(236, 170, 170),
		orderMin = 150, orderMax = 400, orderStep = 50, orderWeight = 1, startStock = 2 },
	{ id = "speck", name = "Speck", category = "Charcuterie", unit = "kg", buyPrice = 17, sellPrice = 34, shelfLife = 6,
		steps = { "slice", "weigh" }, display = "Etalage_Gauche", slot = 8, color = C(120, 62, 52),
		orderMin = 100, orderMax = 300, orderStep = 50, orderWeight = 1, startStock = 2 },

	-- Vitrine de droite (Etalage_Droit, X 29.7..42) : fromages et plats.
	{ id = "parmesan", name = "Parmesan", category = "Fromage", unit = "kg", buyPrice = 14, sellPrice = 29.5, shelfLife = 10,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 1, color = C(236, 210, 140),
		orderMin = 150, orderMax = 500, orderStep = 50, orderWeight = 1, startStock = 3 },
	{ id = "pecorino", name = "Pecorino", category = "Fromage", unit = "kg", buyPrice = 13, sellPrice = 26, shelfLife = 10,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 2, color = C(240, 226, 186),
		orderMin = 150, orderMax = 400, orderStep = 50, orderWeight = 1, startStock = 2 },
	{ id = "mozzarella", name = "Mozzarella", category = "Fromage", unit = "piece", buyPrice = 1.2, sellPrice = 3.5, shelfLife = 3,
		steps = {}, display = "Etalage_Droit", slot = 3, color = C(248, 248, 244),
		orderMin = 1, orderMax = 3, orderStep = 1, orderWeight = 1, startStock = 12 },
	{ id = "gorgonzola", name = "Gorgonzola", category = "Fromage", unit = "kg", buyPrice = 11, sellPrice = 24, shelfLife = 6,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 4, color = C(226, 222, 196),
		orderMin = 150, orderMax = 350, orderStep = 50, orderWeight = 1, startStock = 2 },
	{ id = "lasagnes", name = "Lasagnes (portion)", category = "Plat", unit = "piece", buyPrice = 3.5, sellPrice = 8, shelfLife = 2,
		steps = {}, display = "Etalage_Droit", slot = 5, color = C(214, 120, 60),
		orderMin = 1, orderMax = 4, orderStep = 1, orderWeight = 1, startStock = 10 },
	{ id = "raviolis", name = "Raviolis", category = "Plat", unit = "kg", buyPrice = 9, sellPrice = 22, shelfLife = 3,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 6, color = C(244, 222, 160),
		orderMin = 200, orderMax = 600, orderStep = 50, orderWeight = 1, startStock = 2 },
	{ id = "gnocchis", name = "Gnocchis", category = "Plat", unit = "kg", buyPrice = 4, sellPrice = 12, shelfLife = 3,
		steps = { "weigh" }, display = "Etalage_Droit", slot = 7, color = C(246, 236, 206),
		orderMin = 250, orderMax = 750, orderStep = 50, orderWeight = 1, startStock = 2 },
	{ id = "tiramisu", name = "Tiramisu (portion)", category = "Plat", unit = "piece", buyPrice = 1.8, sellPrice = 4.5, shelfLife = 3,
		steps = {}, display = "Etalage_Droit", slot = 8, color = C(150, 104, 70),
		orderMin = 1, orderMax = 4, orderStep = 1, orderWeight = 1, startStock = 10 },

	-- Étagères murales (cave et épicerie fine) : demandés plus rarement.
	{ id = "vin", name = "Vin rouge (bouteille)", category = "Cave", unit = "piece", buyPrice = 5, sellPrice = 12, shelfLife = 365,
		steps = {}, display = "Etageres_Murales", slot = 1, color = C(110, 24, 40),
		orderMin = 1, orderMax = 2, orderStep = 1, orderWeight = 0.45, startStock = 12 },
	{ id = "panettone", name = "Panettone", category = "Epicerie", unit = "piece", buyPrice = 8, sellPrice = 18, shelfLife = 60,
		steps = {}, display = "Etageres_Murales", slot = 2, color = C(214, 160, 80),
		orderMin = 1, orderMax = 1, orderStep = 1, orderWeight = 0.45, startStock = 6 },
}

local byId: { [string]: Product } = {}
for _, p in list do
	byId[p.id] = p
end

local Products = {}
Products.List = list
Products.ById = byId

-- V1.4 : plats faits maison (cuisinés par les employés à partir d'ingrédients), jamais commandés au fournisseur.
-- ingredient = kit acheté au fournisseur ; portions = portions produites par kit ;
-- prepSeconds = préparation au plan de travail de la cuisine ; cookSeconds = cuisson au four (0 = frigo).
Products.Recipes = {
	lasagnes = { ingredient = "kit_lasagnes", portions = 6, prepSeconds = 15, cookSeconds = 45 },
	tiramisu = { ingredient = "kit_tiramisu", portions = 6, prepSeconds = 20, cookSeconds = 0 },
}

-- Ingrédients (achetés au fournisseur, stockés en chambre froide, jamais vendus).
Products.Ingredients = {
	{ id = "kit_lasagnes", name = "Ingrédients lasagnes (6 portions)", buyPrice = 11, shelfLife = 5 },
	{ id = "kit_tiramisu", name = "Ingrédients tiramisu (6 portions)", buyPrice = 8, shelfLife = 4 },
}
Products.IngredientsById = {}
for _, ing in Products.Ingredients do
	Products.IngredientsById[ing.id] = ing
end

-- Vrai si le produit est fait maison (pas de commande fournisseur possible).
function Products.IsHomemade(id: string): boolean
	return Products.Recipes[id] ~= nil
end

-- Nombre d'emplacements par vitrine (pour répartir les produits).
Products.DisplaySlots = {
	Etalage_Gauche = 8,
	Etalage_Droit = 8,
	Etageres_Murales = 2,
}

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
