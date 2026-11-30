--!strict
-- Tablette : onglets « Stock » (vitrine / réserve / à ranger, panier fournisseur produits + ingrédients
-- -> PlaceSupplierOrder ; les plats faits maison ne se commandent pas), « Équipe » (V1.4 : employés,
-- missions -> AssignMission / CancelMission),
-- « Prix » (SetPrice) et « Comptes » (aujourd'hui, mois en cours, factures dues).
-- La tablette n'affiche que l'état reçu du serveur et envoie des demandes ; le serveur valide.

local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Theme = require(script.Parent.Theme)
local TabCatering = require(script.Parent.TabCatering)
local TabUpgrades = require(script.Parent.TabUpgrades)
local TabPaperwork = require(script.Parent.TabPaperwork)
local C = Theme.Colors

local CART_MAX = 99
local PRICE_DEBOUNCE = 0.6

local CATEGORY_LABELS: { [string]: string } = {
	Charcuterie = "Charcuterie",
	Fromage = "Fromages",
	Plat = "Plats cuisinés",
	Epicerie = "Épicerie fine",
	Cave = "Cave",
	Tapenade = "Tapenades",
}
local CATEGORY_ORDER = { "Charcuterie", "Fromage", "Plat", "Epicerie", "Cave" }

-- Produits regroupés par catégorie (ordre fixe, puis catégories inconnues), ordre du catalogue à l'intérieur.
-- Évite un second en-tête quand une catégorie revient plus loin dans Products.List (ex. panettone).
local function orderedProducts(): { Products.Product }
	local rank: { [string]: number } = {}
	for i, cat in CATEGORY_ORDER do
		rank[cat] = i
	end
	local index: { [string]: number } = {}
	for i, p in Products.List do
		index[p.id] = i
		if rank[p.category] == nil then
			rank[p.category] = 100 + i
		end
	end
	local list = table.clone(Products.List)
	table.sort(list, function(a, b)
		local ra, rb = rank[a.category], rank[b.category]
		if ra ~= rb then
			return ra < rb
		end
		return index[a.id] < index[b.id]
	end)
	return list
end

export type Tablet = {
	open: () -> (),
	close: () -> (),
	toggle: () -> (),
	isOpen: () -> boolean,
	onState: (s: Theme.Snapshot) -> (),
}

local Tablet = {}

local function tableOf(v: any): { [any]: any }
	if type(v) == "table" then
		return v
	end
	return {}
end

-- Statistiques du mois : le contrat nomme `month` à la fois le numéro et le tableau des cumuls ;
-- on accepte le tableau sous `month` ou sous un autre nom courant.
local function monthStats(s: Theme.Snapshot): { [string]: any }
	if type(s.month) == "table" then
		return s.month
	end
	return tableOf(s.monthStats or s.monthTotals)
end

local function monthNumber(s: Theme.Snapshot): number
	if type(s.month) == "number" then
		return s.month
	end
	local dpm = math.max(Theme.num(s.daysPerMonth, 1), 1)
	return math.floor((Theme.num(s.day, 1) - 1) / dpm) + 1
end

local function cartQtyText(unit: string, qty: number): string
	local unitText = if unit == "kg" then "kg"
		elseif unit == "kit" then (if qty > 1 then "kits" else "kit")
		else (if qty > 1 then "pièces" else "pièce")
	return string.format('<b>%d</b>\n<font size="11">%s</font>', qty, unitText)
end

local function roundToStep(value: number, step: number): number
	return math.floor(value / step + 0.5) * step
end

-- Prix d'achat fournisseur d'un produit ou d'un ingrédient (nil si inconnu ou fait maison).
local function buyPriceOf(id: string): number?
	local p = Products.Get(id)
	if p then
		return if Products.IsHomemade(id) then nil else p.buyPrice
	end
	local ing = Products.IngredientsById[id]
	return if ing then ing.buyPrice else nil
end

-- Quantité courte : "1,2" / "1,2 kg" (kg), "6" / "6 pc" (pièces), "2" / "2 kits".
local function shortQty(unit: string, qty: number, withUnit: boolean?): string
	if unit == "kg" then
		local v = math.floor(qty * 10 + 0.5) / 10
		local s = (string.format(if v % 1 == 0 then "%d" else "%.1f", v):gsub("%.", ","))
		return if withUnit then s .. " kg" else s
	end
	local n = math.floor(qty + 0.5)
	if not withUnit then
		return tostring(n)
	end
	if unit == "kit" then
		return string.format("%d kit%s", n, if n > 1 then "s" else "")
	end
	return string.format("%d pc", n)
end

-- Capacité de vitrine : snapshot.displayCapacity, sinon GameConfig.Display.
local function displayCapacityOf(s: Theme.Snapshot, id: string): number
	local caps = s.displayCapacity
	if type(caps) == "table" and type(caps[id]) == "number" then
		return caps[id]
	end
	local p = Products.Get(id)
	local D = (GameConfig :: any).Display
	if type(D) ~= "table" then
		return 0
	end
	return if p and p.unit == "kg" then Theme.num(D.CapacityKg, 0) else Theme.num(D.CapacityPieces, 0)
end

function Tablet.new(gui: ScreenGui, ctx: Theme.Ctx): Tablet
	local Economy = GameConfig.Economy
	local state: Theme.Snapshot? = nil

	gui.Enabled = false
	Theme.dim(gui)

	local panel: Frame = Theme.make("Frame", {
		Name = "Panel",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.96, 0.94),
		BackgroundColor3 = C.Black,
		Parent = gui,
	})
	Theme.make("UISizeConstraint", { MaxSize = Vector2.new(760, 620), Parent = panel })
	Theme.corner(panel, 18)
	Theme.stroke(panel, C.InoxDark, 5, 0) -- cadre « inox » de la tablette
	Theme.padding(panel, 10)

	-- En-tête
	local header: Frame = Theme.make("Frame", {
		Name = "Header",
		Size = UDim2.new(1, 0, 0, 44),
		BackgroundTransparency = 1,
		Parent = panel,
	})
	Theme.label({
		Text = "Tablette",
		FontFace = Theme.Font.Heavy,
		TextSize = 22,
		Size = UDim2.new(1, -54, 1, 0),
		Parent = header,
	})
	local closeBtn = Theme.button("×", "secondary", {
		Name = "Close",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(44, 44),
		Modal = true,
		Parent = header,
	})

	-- Onglets
	-- 7 onglets : barre défilante horizontale (tout tient sur PC ; on fait glisser sur mobile).
	local tabsRow: ScrollingFrame = Theme.make("ScrollingFrame", {
		Name = "Tabs",
		Position = UDim2.fromOffset(0, 48),
		Size = UDim2.new(1, 0, 0, 50),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.X,
		ScrollingDirection = Enum.ScrollingDirection.X,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = C.Inox,
		VerticalScrollBarInset = Enum.ScrollBarInset.None,
		Parent = panel,
	})
	Theme.hlist(tabsRow, 6, Enum.VerticalAlignment.Top)

	local pagesHost: Frame = Theme.make("Frame", {
		Name = "Pages",
		Position = UDim2.fromOffset(0, 102),
		Size = UDim2.new(1, 0, 1, -102),
		BackgroundTransparency = 1,
		Parent = panel,
	})

	-- Écran bas (téléphone en paysage, ~340 px de haut) : le titre « Tablette » est masqué et les onglets
	-- montent à côté du bouton ×, pour laisser la place au contenu (sinon à peine une ligne visible).
	local titleLabel = header:FindFirstChildWhichIsA("TextLabel")
	local function fitHeight()
		local compact = panel.AbsoluteSize.Y > 0 and panel.AbsoluteSize.Y < 420
		if titleLabel then
			titleLabel.Visible = not compact
		end
		if compact then
			tabsRow.Position = UDim2.fromOffset(0, 0)
			tabsRow.Size = UDim2.new(1, -52, 0, 50)
			pagesHost.Position = UDim2.fromOffset(0, 54)
			pagesHost.Size = UDim2.new(1, 0, 1, -54)
		else
			tabsRow.Position = UDim2.fromOffset(0, 48)
			tabsRow.Size = UDim2.new(1, 0, 0, 50)
			pagesHost.Position = UDim2.fromOffset(0, 102)
			pagesHost.Size = UDim2.new(1, 0, 1, -102)
		end
	end
	panel:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitHeight)
	task.defer(fitHeight)

	local tabButtons: { [string]: TextButton } = {}
	local pages: { [string]: Frame } = {}
	local currentTab = "stock"

	local function makePage(id: string): Frame
		local page: Frame = Theme.make("Frame", {
			Name = id,
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Visible = false,
			Parent = pagesHost,
		})
		pages[id] = page
		return page
	end

	local function makeScroll(parent: Instance, bottomReserve: number): ScrollingFrame
		local scroll: ScrollingFrame = Theme.make("ScrollingFrame", {
			Name = "List",
			Size = UDim2.new(1, 0, 1, -bottomReserve),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			ScrollBarThickness = 6,
			ScrollBarImageColor3 = C.Inox,
			Parent = parent,
		})
		Theme.vlist(scroll, 6)
		Theme.padding(scroll, 2, 10, 2, 0)
		return scroll
	end

	local function sectionHeader(parent: Instance, text: string, order: number): TextLabel
		return Theme.label({
			Text = text,
			FontFace = Theme.Font.Heavy,
			TextColor3 = C.Anis,
			TextSize = 17,
			Size = UDim2.new(1, 0, 0, 28),
			LayoutOrder = order,
			Parent = parent,
		})
	end

	local function productRow(parent: Instance, order: number): (Frame, TextLabel, TextLabel, TextLabel, Frame)
		local row: Frame = Theme.make("Frame", {
			Size = UDim2.new(1, 0, 0, 72),
			BackgroundColor3 = C.Card,
			LayoutOrder = order,
			Parent = parent,
		})
		Theme.corner(row, 10)
		Theme.padding(row, 6, 8, 6, 10)
		local info: Frame = Theme.make("Frame", {
			Name = "Info",
			Size = UDim2.new(1, -156, 1, 0),
			BackgroundTransparency = 1,
			Parent = row,
		})
		Theme.vlist(info, 1).VerticalAlignment = Enum.VerticalAlignment.Center
		local nameLabel = Theme.label({
			FontFace = Theme.Font.Bold,
			TextSize = 17,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Size = UDim2.new(1, 0, 0, 20),
			LayoutOrder = 1,
			Parent = info,
		})
		local line1 = Theme.label({
			TextColor3 = C.Inox,
			TextSize = 14,
			RichText = true,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Size = UDim2.new(1, 0, 0, 17),
			LayoutOrder = 2,
			Parent = info,
		})
		local line2 = Theme.label({
			TextSize = 14,
			RichText = true,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Size = UDim2.new(1, 0, 0, 17),
			LayoutOrder = 3,
			Parent = info,
		})
		local controls: Frame = Theme.make("Frame", {
			Name = "Controls",
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.fromScale(1, 0.5),
			Size = UDim2.fromOffset(150, 44),
			BackgroundTransparency = 1,
			Parent = row,
		})
		Theme.hlist(controls, 4, Enum.VerticalAlignment.Center, Enum.HorizontalAlignment.Right)
		return row, nameLabel, line1, line2, controls
	end

	local function stepper(controls: Frame, valueWidth: number): (TextButton, TextLabel, TextButton)
		local minus = Theme.button("−", "secondary", { Size = UDim2.fromOffset(44, 44), TextSize = 24, LayoutOrder = 1, Parent = controls })
		local value = Theme.label({
			FontFace = Theme.Font.Bold,
			TextSize = 16,
			RichText = true,
			TextWrapped = true,
			TextXAlignment = Enum.TextXAlignment.Center,
			Size = UDim2.fromOffset(valueWidth, 44),
			LayoutOrder = 2,
			Parent = controls,
		})
		local plus = Theme.button("+", "secondary", { Size = UDim2.fromOffset(44, 44), TextSize = 24, LayoutOrder = 3, Parent = controls })
		return minus, value, plus
	end

	-- ============ Onglet Stock & commandes ============
	local stockPage = makePage("stock")
	local stockList = makeScroll(stockPage, 112)
	local cart: { [string]: number } = {}
	local stockRows: { [string]: { line1: TextLabel, line2: TextLabel, qty: TextLabel? } } = {}

	local footer: Frame = Theme.make("Frame", {
		Name = "Footer",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, 104),
		BackgroundColor3 = C.Card,
		Parent = stockPage,
	})
	Theme.corner(footer, 10)
	Theme.padding(footer, 6, 8)
	local cartTotal = Theme.label({
		FontFace = Theme.Font.Bold,
		TextSize = 17,
		RichText = true,
		Size = UDim2.new(1, 0, 0, 20),
		Parent = footer,
	})
	local cartNote = Theme.label({
		TextColor3 = C.Inox,
		TextSize = 13,
		TextWrapped = true,
		Position = UDim2.fromOffset(0, 20),
		Size = UDim2.new(1, 0, 0, 30),
		TextYAlignment = Enum.TextYAlignment.Top,
		Parent = footer,
	})
	local footerButtons: Frame = Theme.make("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, 44),
		BackgroundTransparency = 1,
		Parent = footer,
	})
	Theme.hlist(footerButtons, 8)
	local clearBtn = Theme.button("Vider", "secondary", { Size = UDim2.new(0.35, -4, 1, 0), LayoutOrder = 1, Parent = footerButtons })
	local orderBtn = Theme.button("Commander", "primary", { Size = UDim2.new(0.65, -4, 1, 0), LayoutOrder = 2, Parent = footerButtons })

	-- Pied de page compact sur écran large (paysage, PC) : texte à gauche, boutons à droite.
	local function layoutFooter()
		local wide = panel.AbsoluteSize.X >= 560
		if wide then
			footer.Size = UDim2.new(1, 0, 0, 62)
			stockList.Size = UDim2.new(1, 0, 1, -70)
			cartTotal.Size = UDim2.new(1, -290, 0, 20)
			cartNote.Size = UDim2.new(1, -290, 0, 30)
			footerButtons.AnchorPoint = Vector2.new(1, 0.5)
			footerButtons.Position = UDim2.fromScale(1, 0.5)
			footerButtons.Size = UDim2.fromOffset(280, 44)
		else
			footer.Size = UDim2.new(1, 0, 0, 104)
			stockList.Size = UDim2.new(1, 0, 1, -112)
			cartTotal.Size = UDim2.new(1, 0, 0, 20)
			cartNote.Size = UDim2.new(1, 0, 0, 30)
			footerButtons.AnchorPoint = Vector2.new(0, 1)
			footerButtons.Position = UDim2.fromScale(0, 1)
			footerButtons.Size = UDim2.new(1, 0, 0, 44)
		end
	end
	panel:GetPropertyChangedSignal("AbsoluteSize"):Connect(layoutFooter)
	layoutFooter()

	local function canOrder(): boolean
		local phase = if state then state.phase else nil
		return phase == "Preparation" or phase == "Bilan"
	end

	local function refreshCart()
		local total, lines = 0, 0
		for id, qty in cart do
			local price = buyPriceOf(id)
			if price and qty > 0 then
				total += price * qty
				lines += 1
			end
		end
		cartTotal.Text = string.format("Panier : %s <font color=\"%s\">(%d produit%s)</font>", Format.Money(total), Theme.hex(C.Inox), lines, if lines > 1 then "s" else "")
		if canOrder() then
			cartNote.Text = "Livraison demain matin. Montant ajouté à la facture fournisseur, payée en fin de mois."
			cartNote.TextColor3 = C.Inox
		else
			cartNote.Text = "Commandes possibles avant l'ouverture ou pendant le bilan du soir."
			cartNote.TextColor3 = C.Warning
		end
		Theme.setEnabled(orderBtn, canOrder() and lines > 0)
		Theme.setEnabled(clearBtn, lines > 0)
		for id, row in stockRows do
			local qtyLabel = row.qty
			if qtyLabel then
				local p = Products.Get(id)
				qtyLabel.Text = cartQtyText(if p then p.unit else "kit", cart[id] or 0)
			end
		end
	end

	local function refreshStock()
		local s = state
		if not s then
			return
		end
		local stock = tableOf(s.stock)
		local expiring = tableOf(s.expiringSoon)
		local pending = tableOf(s.pendingDeliveries)
		local toStore = tableOf(s.toStore)
		local ingredients = tableOf(s.ingredients)
		local hasDisplay = type(s.display) == "table"
		local ink, dim, warnHex = Theme.hex(C.OffWhite), Theme.hex(C.InoxDark), Theme.hex(C.Warning)
		for id, row in stockRows do
			local p = Products.Get(id)
			local ing = Products.IngredientsById[id]
			local unit = if p then p.unit else "kit"
			local parts = {}
			if p then
				-- Colonnes : Vitrine (x/capacité) · Réserve · À ranger
				if hasDisplay then
					local shown = Theme.num(s.display[id], 0)
					local cap = displayCapacityOf(s, id)
					table.insert(parts, string.format('Vitrine <font color="%s"><b>%s</b>/%s</font>', if shown <= 0 then warnHex else ink, shortQty(unit, shown), shortQty(unit, cap, true)))
				end
				table.insert(parts, string.format('Réserve <font color="%s"><b>%s</b></font>', ink, shortQty(unit, Theme.num(stock[id], 0), true)))
			elseif ing then
				table.insert(parts, string.format('Réserve <font color="%s"><b>%s</b></font>', ink, shortQty(unit, Theme.num(ingredients[id], 0), true)))
			end
			local waiting = Theme.num(toStore[id], 0)
			if waiting > 0 then
				table.insert(parts, string.format('À ranger <font color="%s"><b>%s</b></font>', warnHex, shortQty(unit, waiting, true)))
			end
			row.line1.Text = table.concat(parts, "  ·  ")

			local notes = {}
			local exp = Theme.num(expiring[id], 0)
			if exp > 0 then
				table.insert(notes, string.format('<font color="%s">Périme ce soir : %s</font>', warnHex, shortQty(unit, exp, true)))
			end
			local pend = Theme.num(pending[id], 0)
			if pend > 0 then
				table.insert(notes, string.format('<font color="%s">Livraison demain : %s</font>', Theme.hex(C.Anis), shortQty(unit, pend, true)))
			end
			if #notes == 0 then
				if p and Products.IsHomemade(id) then
					table.insert(notes, string.format('<font color="%s">Fait maison : à cuisiner (onglet Équipe)</font>', dim))
				elseif p then
					table.insert(notes, string.format('<font color="%s">Achat %s · conservation %d j</font>', dim, Format.UnitPrice(p.unit, p.buyPrice), p.shelfLife))
				elseif ing then
					table.insert(notes, string.format('<font color="%s">Achat %s le kit · conservation %d j</font>', dim, Format.Money(ing.buyPrice), ing.shelfLife))
				end
			end
			row.line2.Text = table.concat(notes, " · ")
		end
		refreshCart()
	end

	-- Stepper de panier (+/−) pour un produit ou un ingrédient.
	local function addCartStepper(id: string, controls: Frame, line1: TextLabel, line2: TextLabel)
		local minus, qtyLabel, plus = stepper(controls, 54)
		stockRows[id] = { line1 = line1, line2 = line2, qty = qtyLabel }
		Theme.onClick(minus, function()
			cart[id] = math.max((cart[id] or 0) - 1, 0)
			if cart[id] == 0 then
				cart[id] = nil
			end
			refreshCart()
		end)
		Theme.onClick(plus, function()
			cart[id] = math.min((cart[id] or 0) + 1, CART_MAX)
			refreshCart()
		end)
	end

	do
		local order = 0
		local lastCategory: string? = nil
		for _, p in orderedProducts() do
			if p.category ~= lastCategory then
				lastCategory = p.category
				order += 1
				sectionHeader(stockList, CATEGORY_LABELS[p.category] or p.category, order)
			end
			order += 1
			local _, nameLabel, line1, line2, controls = productRow(stockList, order)
			nameLabel.Text = p.name
			if Products.IsHomemade(p.id) then
				-- Fait maison : pas de commande fournisseur (on commande les ingrédients plus bas).
				Theme.label({
					Text = "Fait maison",
					FontFace = Theme.Font.Bold,
					TextColor3 = C.Anis,
					TextSize = 15,
					TextXAlignment = Enum.TextXAlignment.Right,
					Size = UDim2.fromOffset(146, 44),
					Parent = controls,
				})
				stockRows[p.id] = { line1 = line1, line2 = line2 }
			else
				addCartStepper(p.id, controls, line1, line2)
			end
		end

		-- Ingrédients (kits pour les plats faits maison) : stock en réserve, commande fournisseur.
		order += 1
		sectionHeader(stockList, "Ingrédients (cuisine)", order)
		for _, ing in Products.Ingredients do
			order += 1
			local _, nameLabel, line1, line2, controls = productRow(stockList, order)
			nameLabel.Text = ing.name
			addCartStepper(ing.id, controls, line1, line2)
		end
	end

	Theme.onClick(clearBtn, function()
		table.clear(cart)
		refreshCart()
	end)
	Theme.onClick(orderBtn, function()
		local payload: { [string]: number } = {}
		local any = false
		for id, qty in cart do
			if qty > 0 then
				payload[id] = math.floor(qty)
				any = true
			end
		end
		if not any then
			return
		end
		local ok = ctx.request("PlaceSupplierOrder", payload)
		if ok then
			table.clear(cart)
		end
		refreshCart()
	end)

	-- ============ Onglet Prix ============
	local pricePage = makePage("prices")
	local priceList = makeScroll(pricePage, 40)
	Theme.label({
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, 36),
		TextColor3 = C.Inox,
		TextSize = 13,
		TextWrapped = true,
		Text = string.format(
			"Pas de %s. Prix maximum : %d × le prix par défaut. Un prix élevé fait commander moins de clients.",
			Format.Money(Economy.PriceStep),
			Economy.MaxPriceFactor
		),
		Parent = pricePage,
	})
	local priceRows: { [string]: { value: TextLabel, minus: TextButton, plus: TextButton } } = {}
	local drafts: { [string]: number } = {}
	local draftVersion: { [string]: number } = {}
	local awaitingState: { [string]: boolean } = {}

	local function currentPrice(id: string): number
		if drafts[id] then
			return drafts[id]
		end
		local p = Products.Get(id)
		local prices = if state then tableOf(state.prices) else {}
		return Theme.num(prices[id], if p then p.sellPrice else 0)
	end

	local function refreshPrices()
		local editable = state ~= nil and state.phase ~= "Faillite"
		for id, row in priceRows do
			local p = Products.Get(id)
			if p then
				local price = currentPrice(id)
				local color = if drafts[id] then Theme.hex(C.Anis) else Theme.hex(C.OffWhite)
				row.value.Text = string.format('<font color="%s">%s</font>\n<font size="11">%s</font>', color, Format.Money(price), if p.unit == "kg" then "le kg" else "la pièce")
				local maxPrice = p.sellPrice * Economy.MaxPriceFactor
				Theme.setEnabled(row.minus, editable and price > Economy.MinPrice + 1e-6)
				Theme.setEnabled(row.plus, editable and price < maxPrice - 1e-6)
			end
		end
	end

	local function schedulePrice(id: string)
		local version = (draftVersion[id] or 0) + 1
		draftVersion[id] = version
		task.delay(PRICE_DEBOUNCE, function()
			if draftVersion[id] ~= version then
				return
			end
			local price = drafts[id]
			if price == nil then
				return
			end
			local ok = ctx.request("SetPrice", id, price)
			if draftVersion[id] ~= version then
				return -- le joueur a encore modifié ce prix entre-temps
			end
			if ok then
				-- On garde le brouillon jusqu'au prochain état reçu (au plus 1,5 s).
				awaitingState[id] = true
				task.delay(1.5, function()
					if draftVersion[id] == version and drafts[id] ~= nil then
						drafts[id] = nil
						awaitingState[id] = nil
						refreshPrices()
					end
				end)
			else
				drafts[id] = nil
			end
			refreshPrices()
		end)
	end

	local function nudgePrice(id: string, direction: number)
		local p = Products.Get(id)
		if not p or not state or state.phase == "Faillite" then
			return
		end
		local step = Economy.PriceStep
		local maxPrice = p.sellPrice * Economy.MaxPriceFactor
		local nextPrice = math.clamp(roundToStep(currentPrice(id) + direction * step, step), Economy.MinPrice, maxPrice)
		drafts[id] = nextPrice
		awaitingState[id] = nil
		refreshPrices()
		schedulePrice(id)
	end

	do
		local order = 0
		local lastCategory: string? = nil
		for _, p in orderedProducts() do
			if p.category ~= lastCategory then
				lastCategory = p.category
				order += 1
				sectionHeader(priceList, CATEGORY_LABELS[p.category] or p.category, order)
			end
			order += 1
			local _, nameLabel, line1, line2, controls = productRow(priceList, order)
			controls.Size = UDim2.fromOffset(172, 44)
			local infoFrame = (nameLabel.Parent :: any) :: Frame
			infoFrame.Size = UDim2.new(1, -178, 1, 0)
			nameLabel.Text = p.name
			line1.Text = "Défaut : " .. Format.UnitPrice(p.unit, p.sellPrice)
			line2.Text = string.format('<font color="%s">Achat : %s</font>', Theme.hex(C.InoxDark), Format.UnitPrice(p.unit, p.buyPrice))
			local minus, value, plus = stepper(controls, 76)
			priceRows[p.id] = { value = value, minus = minus, plus = plus }
			local id = p.id
			Theme.onClick(minus, function()
				nudgePrice(id, -1)
			end)
			Theme.onClick(plus, function()
				nudgePrice(id, 1)
			end)
		end
	end

	-- ============ Onglet Comptes ============
	local accountsPage = makePage("accounts")
	local accountsList = makeScroll(accountsPage, 0)
	local accountOrder = 0

	local function kvRow(labelText: string): (TextLabel, TextLabel)
		accountOrder += 1
		local row: Frame = Theme.make("Frame", {
			Size = UDim2.new(1, 0, 0, 30),
			BackgroundColor3 = C.Card,
			LayoutOrder = accountOrder,
			Parent = accountsList,
		})
		Theme.corner(row, 6)
		Theme.padding(row, 0, 10)
		local key = Theme.label({
			Text = labelText,
			TextColor3 = C.Inox,
			TextSize = 15,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Size = UDim2.new(0.62, 0, 1, 0),
			Parent = row,
		})
		local value = Theme.label({
			FontFace = Theme.Font.Bold,
			TextSize = 16,
			TextXAlignment = Enum.TextXAlignment.Right,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.fromScale(1, 0),
			Size = UDim2.new(0.38, 0, 1, 0),
			Parent = row,
		})
		return key, value
	end
	local function accountsHeader(text: string): TextLabel
		accountOrder += 1
		return sectionHeader(accountsList, text, accountOrder)
	end

	accountsHeader("Caisse")
	local _, vMoney = kvRow("Argent en caisse")
	local _, vReputation = kvRow("Réputation")

	accountsHeader("Aujourd'hui")
	local _, vTodayRevenue = kvRow("Recettes")
	local _, vTodayTips = kvRow("Pourboires")
	local _, vTodayServed = kvRow("Clients servis")
	local _, vTodayLost = kvRow("Clients perdus")
	local _, vTodayWaste = kvRow("Pertes (produits périmés)")

	local monthHeader = accountsHeader("Mois en cours")
	local _, vMonthRevenue = kvRow("Recettes")
	local _, vMonthTips = kvRow("Pourboires")
	local _, vMonthSupplier = kvRow("Achats fournisseurs")
	local _, vMonthServed = kvRow("Clients servis")
	local _, vMonthLost = kvRow("Clients perdus")
	local _, vMonthWaste = kvRow("Pertes (produits périmés)")

	local billsHeader = accountsHeader("Factures dues en fin de mois")
	local kSalaries, vSalaries = kvRow("Salaires")
	local _, vRent = kvRow("Loyer")
	local _, vSupplierBill = kvRow("Facture fournisseurs")
	local _, vBillsTotal = kvRow("Total à payer")
	local _, vAfter = kvRow("Solde après paiement (estimé)")

	local function refreshAccounts()
		local s = state
		if not s then
			return
		end
		local today = tableOf(s.today)
		local month = monthStats(s)
		local costs = tableOf(s.monthlyCosts)
		local money = Theme.num(s.money, 0)

		vMoney.Text = Format.Money(money)
		vMoney.TextColor3 = if money < 0 then C.Danger else C.Anis
		vReputation.Text = string.format("%d / 100", math.floor(Theme.num(s.reputation, 0) + 0.5))

		vTodayRevenue.Text = Format.Money(Theme.num(today.revenue, 0))
		vTodayTips.Text = Format.Money(Theme.num(today.tips, 0))
		vTodayServed.Text = tostring(Theme.num(today.customersServed, 0))
		vTodayLost.Text = tostring(Theme.num(today.customersLost, 0))
		vTodayWaste.Text = Format.Money(Theme.num(today.waste, 0))

		monthHeader.Text = string.format("Mois %d — jour %d/%d", monthNumber(s), Theme.num(s.dayInMonth, 1), Theme.num(s.daysPerMonth, 1))
		vMonthRevenue.Text = Format.Money(Theme.num(month.revenue, 0))
		vMonthTips.Text = Format.Money(Theme.num(month.tips, 0))
		vMonthSupplier.Text = Format.Money(Theme.num(month.supplierCosts, 0))
		vMonthServed.Text = tostring(Theme.num(month.customersServed, 0))
		vMonthLost.Text = tostring(Theme.num(month.customersLost, 0))
		vMonthWaste.Text = Format.Money(Theme.num(month.waste, 0))

		local remaining = Theme.num(s.daysPerMonth, 1) - Theme.num(s.dayInMonth, 1)
		billsHeader.Text = if remaining <= 0
			then "Factures dues ce soir (fin du mois)"
			else string.format("Factures dues en fin de mois (dans %d jour%s)", remaining, if remaining > 1 then "s" else "")
		local salaries = Theme.num(costs.salaries, 0)
		local rent = Theme.num(costs.rent, 0)
		local bill = Theme.num(s.supplierBill, 0)
		local total = salaries + rent + bill
		kSalaries.Text = string.format("Salaires (%d employés)", #Economy.Salaries)
		vSalaries.Text = Format.Money(salaries)
		vRent.Text = Format.Money(rent)
		vSupplierBill.Text = Format.Money(bill)
		vBillsTotal.Text = Format.Money(total)
		local after = money - total
		vAfter.Text = Format.Money(after)
		vAfter.TextColor3 = if after < 0 then C.Danger else C.Anis
	end

	-- ============ Onglet Équipe (V1.4) ============
	-- Cartes employés (snapshot.employees) + choix de mission -> AssignMission ; ✕ -> CancelMission.
	local EmployeesCfg: any = (GameConfig :: any).Employees or {}
	local queueMax = Theme.num(EmployeesCfg.QueueMax, 3)
	local STATUS_TEXT: { [string]: { text: string, color: Color3 } } = {
		idle = { text = "Libre", color = C.Inox },
		walking = { text = "En route", color = C.Warning },
		working = { text = "Au travail", color = C.Anis },
	}
	local recipeIds: { string } = {}
	for id in Products.Recipes do
		table.insert(recipeIds, id)
	end
	table.sort(recipeIds)

	local teamPage = makePage("team")
	local teamList = makeScroll(teamPage, 0)
	local teamEmpty = Theme.label({
		Name = "Empty",
		Text = "Les informations de l'équipe ne sont pas encore disponibles.",
		TextColor3 = C.Inox,
		TextSize = 15,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 40),
		LayoutOrder = 0,
		Parent = teamList,
	})

	local function phaseAllowsMissions(): boolean
		local phase = if state then state.phase else nil
		return phase ~= nil and phase ~= "Bilan" and phase ~= "Faillite"
	end

	local function missionLabel(m: any): string
		if type(m) ~= "table" then
			return ""
		end
		if type(m.label) == "string" and m.label ~= "" then
			return m.label
		end
		if m.type == "refill" then
			local p = if type(m.productId) == "string" then Products.Get(m.productId) else nil
			return "Remplir la vitrine : " .. (if p then p.name else "?")
		elseif m.type == "store" then
			return "Ranger la livraison"
		elseif m.type == "cook" then
			local p = if type(m.recipe) == "string" then Products.Get(m.recipe) else nil
			return "Cuisiner : " .. (if p then p.name else tostring(m.recipe))
		elseif m.type == "clean" then
			return "Nettoyer la boutique"
		elseif m.type == "catering" then
			return "Traiteur : " .. (if type(m.name) == "string" then m.name else tostring(m.orderId or ""))
		end
		return tostring(m.type)
	end

	local function bar(parent: Instance, order: number, height: number): (Frame, Frame)
		local back: Frame = Theme.make("Frame", {
			BackgroundColor3 = C.CardHi,
			Size = UDim2.new(1, 0, 0, height),
			LayoutOrder = order,
			Parent = parent,
		})
		Theme.round(back)
		local fill: Frame = Theme.make("Frame", {
			Name = "Fill",
			BackgroundColor3 = C.Anis,
			Size = UDim2.fromScale(0, 1),
			Parent = back,
		})
		Theme.round(fill)
		return back, fill
	end

	-- ---- Sélecteur de mission (recouvre l'onglet) ----
	local chooser: Frame = Theme.make("Frame", {
		Name = "MissionChooser",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = C.Black,
		Active = true,
		Visible = false,
		ZIndex = 5,
		Parent = teamPage,
	})
	local chooserTitle = Theme.label({
		FontFace = Theme.Font.Heavy,
		TextSize = 18,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, -128, 0, 44),
		ZIndex = 5,
		Parent = chooser,
	})
	local chooserBack = Theme.button("Retour", "secondary", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(120, 44),
		ZIndex = 5,
		Parent = chooser,
	})
	local chooserList: ScrollingFrame = makeScroll(chooser, 52)
	chooserList.AnchorPoint = Vector2.new(0, 1)
	chooserList.Position = UDim2.fromScale(0, 1)
	chooserList.ZIndex = 5

	local chooserKind: string? = nil
	local chooserEmployee: string? = nil
	type ChoiceRow = { kind: string, id: string, row: Frame, line: TextLabel, button: TextButton }
	local choiceRows: { ChoiceRow } = {}

	local function closeChooser()
		chooser.Visible = false
		chooserKind = nil
		chooserEmployee = nil
	end
	Theme.onClick(chooserBack, closeChooser)

	local refreshTeam: () -> ()

	local function assign(mission: { [string]: any })
		local empId = chooserEmployee
		if not empId then
			return
		end
		local ok = ctx.request("AssignMission", empId, mission)
		if ok then
			closeChooser()
		end
		refreshTeam()
	end

	do
		local order = 0
		local function choiceRow(kind: string, id: string, name: string, buttonText: string, mission: { [string]: any })
			order += 1
			local row, nameLabel, line1, _, controls = productRow(chooserList, order)
			nameLabel.Text = name
			local btn = Theme.button(buttonText, "primary", { Size = UDim2.fromOffset(140, 44), TextSize = 15, Parent = controls })
			Theme.onClick(btn, function()
				assign(mission)
			end)
			table.insert(choiceRows, { kind = kind, id = id, row = row, line = line1, button = btn })
		end
		for _, p in orderedProducts() do
			choiceRow("refill", p.id, p.name, "Remplir", { type = "refill", productId = p.id })
		end
		for _, rid in recipeIds do
			local p = Products.Get(rid)
			local recipe = Products.Recipes[rid]
			local name = string.format("%s (%d portions)", if p then p.name else rid, Theme.num(recipe.portions, 0))
			choiceRow("cook", rid, name, "Cuisiner", { type = "cook", recipe = rid })
		end
	end

	local function refreshChooser()
		local s = state
		if not chooser.Visible or not s then
			return
		end
		local stock = tableOf(s.stock)
		local ingredients = tableOf(s.ingredients)
		local hasDisplay = type(s.display) == "table"
		local allowed = phaseAllowsMissions()
		for _, c in choiceRows do
			c.row.Visible = c.kind == chooserKind
			if c.row.Visible then
				if c.kind == "refill" then
					local p = Products.Get(c.id)
					local unit = if p then p.unit else "piece"
					local reserve = Theme.num(stock[c.id], 0)
					local shown = if hasDisplay then Theme.num(s.display[c.id], 0) else 0
					local cap = displayCapacityOf(s, c.id)
					c.line.Text = string.format(
						"Vitrine <b>%s</b>/%s  ·  Réserve <b>%s</b>",
						shortQty(unit, shown),
						shortQty(unit, cap, true),
						shortQty(unit, reserve, true)
					)
					local full = hasDisplay and cap > 0 and shown >= cap - 1e-6
					Theme.setEnabled(c.button, allowed and reserve > 0 and not full)
					c.button.Text = if reserve <= 0 then "Réserve vide" elseif full then "Vitrine pleine" else "Remplir"
				else
					local recipe = Products.Recipes[c.id]
					local kits = Theme.num(ingredients[recipe.ingredient], 0)
					local cookTime = Theme.num(recipe.prepSeconds, 0) + Theme.num(recipe.cookSeconds, 0)
					c.line.Text = string.format(
						"Kits en réserve : <b>%d</b>  ·  %s",
						math.floor(kits + 0.5),
						if Theme.num(recipe.cookSeconds, 0) > 0 then string.format("préparation + four ≈ %d s", cookTime) else string.format("préparation ≈ %d s", cookTime)
					)
					Theme.setEnabled(c.button, allowed and kits >= 1)
					c.button.Text = if kits >= 1 then "Cuisiner" else "Pas de kit"
				end
			end
		end
	end

	local function openChooser(kind: string, empId: string, empName: string)
		chooserKind = kind
		chooserEmployee = empId
		chooserTitle.Text = (if kind == "refill" then "Remplir la vitrine" else "Cuisiner") .. " — " .. empName
		chooser.Visible = true
		chooserList.CanvasPosition = Vector2.zero
		refreshChooser()
		local first: TextButton? = nil
		for _, c in choiceRows do
			if c.kind == kind and not c.button:GetAttribute("Disabled") then
				first = c.button
				break
			end
		end
		Theme.focus(first or chooserBack)
	end

	-- ---- Cartes employés ----
	type Card = {
		frame: Frame,
		name: TextLabel,
		status: TextLabel,
		xpFill: Frame,
		xpText: TextLabel,
		mission: TextLabel,
		progressRow: Frame,
		progressFill: Frame,
		progressText: TextLabel,
		queueHost: Frame,
		queueSig: string,
		refillBtn: TextButton,
		storeBtn: TextButton,
		cookBtn: TextButton,
		cleanBtn: TextButton,
		data: any,
	}
	local cards: { [string]: Card } = {}

	local function cancelMission(empId: string, index: number)
		ctx.request("CancelMission", empId, index)
		refreshTeam()
	end

	local function makeCard(empId: string, order: number): Card
		local frame: Frame = Theme.make("Frame", {
			Name = "Employee_" .. empId,
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = C.Card,
			LayoutOrder = order,
			Parent = teamList,
		})
		Theme.corner(frame, 10)
		Theme.padding(frame, 8, 10)
		Theme.vlist(frame, 6)

		local head: Frame = Theme.make("Frame", { Size = UDim2.new(1, 0, 0, 26), BackgroundTransparency = 1, LayoutOrder = 1, Parent = frame })
		local name = Theme.label({
			FontFace = Theme.Font.Heavy,
			TextSize = 18,
			RichText = true,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Size = UDim2.new(1, -110, 1, 0),
			Parent = head,
		})
		local status = Theme.label({
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.fromScale(1, 0),
			Size = UDim2.fromOffset(104, 26),
			BackgroundTransparency = 0,
			BackgroundColor3 = C.Inox,
			TextColor3 = C.Black,
			FontFace = Theme.Font.Bold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Center,
			Parent = head,
		})
		Theme.corner(status, 13)

		local _, xpFill = bar(frame, 2, 6)
		local xpText = Theme.label({ TextColor3 = C.Inox, TextSize = 13, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 3, Parent = frame })

		local mission = Theme.label({
			TextSize = 15,
			RichText = true,
			TextWrapped = true,
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 4,
			Parent = frame,
		})

		-- Progression de la mission en cours + ✕ (interrompre = CancelMission(id, 0))
		local progressRow: Frame = Theme.make("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundTransparency = 1, LayoutOrder = 5, Visible = false, Parent = frame })
		local progressBack: Frame = Theme.make("Frame", {
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.fromScale(0, 0.5),
			Size = UDim2.new(1, -104, 0, 10),
			BackgroundColor3 = C.CardHi,
			Parent = progressRow,
		})
		Theme.round(progressBack)
		local progressFill: Frame = Theme.make("Frame", { BackgroundColor3 = C.Anis, Size = UDim2.fromScale(0, 1), Parent = progressBack })
		Theme.round(progressFill)
		local progressText = Theme.label({
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -50, 0.5, 0),
			Size = UDim2.fromOffset(48, 20),
			FontFace = Theme.Font.Bold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Right,
			Parent = progressRow,
		})
		local stopBtn = Theme.button("×", "danger", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.fromScale(1, 0.5),
			Size = UDim2.fromOffset(44, 44),
			Parent = progressRow,
		})
		Theme.onClick(stopBtn, function()
			cancelMission(empId, 0)
		end)

		local queueHost: Frame = Theme.make("Frame", {
			Name = "Queue",
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			LayoutOrder = 6,
			Parent = frame,
		})
		Theme.vlist(queueHost, 4)

		local actions: Frame = Theme.make("Frame", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			LayoutOrder = 7,
			Parent = frame,
		})
		local layout = Theme.hlist(actions, 6)
		layout.Wraps = true
		local function actionBtn(text: string, i: number): TextButton
			local b = Theme.button(text, "secondary", { Size = UDim2.new(0.5, -3, 0, 48), TextSize = 15, LayoutOrder = i, Parent = actions })
			Theme.make("UISizeConstraint", { MinSize = Vector2.new(120, 44), Parent = b })
			return b
		end
		local refillBtn = actionBtn("Remplir la vitrine", 1)
		local storeBtn = actionBtn("Ranger la livraison", 2)
		local cookBtn = actionBtn("Cuisiner", 3)
		local cleanBtn = actionBtn("Nettoyer", 4) -- V1.5 : AssignMission(id, { type = "clean" })

		local card: Card
		card = {
			frame = frame,
			name = name,
			status = status,
			xpFill = xpFill,
			xpText = xpText,
			mission = mission,
			progressRow = progressRow,
			progressFill = progressFill,
			progressText = progressText,
			queueHost = queueHost,
			queueSig = "",
			refillBtn = refillBtn,
			storeBtn = storeBtn,
			cookBtn = cookBtn,
			cleanBtn = cleanBtn,
			data = nil,
		}
		local function nameOf(): string
			return if card.data and type(card.data.name) == "string" then card.data.name else empId
		end
		Theme.onClick(refillBtn, function()
			openChooser("refill", empId, nameOf())
		end)
		Theme.onClick(storeBtn, function()
			chooserEmployee = empId
			assign({ type = "store" })
			chooserEmployee = nil
		end)
		Theme.onClick(cookBtn, function()
			openChooser("cook", empId, nameOf())
		end)
		Theme.onClick(cleanBtn, function()
			chooserEmployee = empId
			assign({ type = "clean" })
			chooserEmployee = nil
		end)
		return card
	end

	local function rebuildQueue(card: Card, empId: string, queue: { any })
		for _, child in card.queueHost:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		if #queue == 0 then
			return
		end
		Theme.label({
			Text = string.format("En attente (%d/%d)", #queue, queueMax),
			TextColor3 = C.Inox,
			TextSize = 13,
			Size = UDim2.new(1, 0, 0, 16),
			LayoutOrder = 0,
			Parent = card.queueHost,
		})
		for i, m in queue do
			local row: Frame = Theme.make("Frame", {
				Size = UDim2.new(1, 0, 0, 44),
				BackgroundColor3 = C.CardHi,
				LayoutOrder = i,
				Parent = card.queueHost,
			})
			Theme.corner(row, 8)
			Theme.label({
				Text = string.format("%d. %s", i, missionLabel(m)),
				TextSize = 15,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Position = UDim2.fromOffset(10, 0),
				Size = UDim2.new(1, -64, 1, 0),
				Parent = row,
			})
			local x = Theme.button("×", "secondary", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.fromScale(1, 0.5),
				Size = UDim2.fromOffset(44, 44),
				Parent = row,
			})
			local index = i
			Theme.onClick(x, function()
				cancelMission(empId, index)
			end)
		end
	end

	refreshTeam = function()
		local s = state
		local list = if s and type(s.employees) == "table" then s.employees else nil
		teamEmpty.Visible = list == nil or #list == 0
		if not s or not list then
			for _, card in cards do
				card.frame.Visible = false
			end
			return
		end
		local toStore = tableOf(s.toStore)
		local anyToStore = false
		for _, q in toStore do
			if type(q) == "number" and q > 0 then
				anyToStore = true
				break
			end
		end
		local ingredients = tableOf(s.ingredients)
		local anyKit = false
		for _, rid in recipeIds do
			if Theme.num(ingredients[Products.Recipes[rid].ingredient], 0) >= 1 then
				anyKit = true
			end
		end
		local allowed = phaseAllowsMissions()
		local seen: { [string]: boolean } = {}
		for i, e in list do
			if type(e) == "table" and type(e.id) == "string" then
				local empId: string = e.id
				seen[empId] = true
				local card = cards[empId]
				if not card then
					card = makeCard(empId, i)
					cards[empId] = card
				end
				card.data = e
				card.frame.Visible = true
				card.frame.LayoutOrder = i

				local level = Theme.num(e.level, 1)
				local maxLevel = Theme.num(EmployeesCfg.MaxLevel, 0)
				card.name.Text = string.format(
					'%s  <font size="14" color="%s">Niveau %d</font>',
					if type(e.name) == "string" then e.name else empId,
					Theme.hex(C.Anis),
					level
				)
				local st = STATUS_TEXT[tostring(e.status)] or STATUS_TEXT.idle
				card.status.Text = st.text
				card.status.BackgroundColor3 = st.color

				local xp, xpNext = Theme.num(e.xp, 0), Theme.num(e.xpNext, 0)
				local atMax = maxLevel > 0 and level >= maxLevel
				card.xpFill.Size = UDim2.fromScale(if atMax then 1 elseif xpNext > 0 then math.clamp(xp / xpNext, 0, 1) else 0, 1)
				card.xpText.Text = if atMax
					then "Niveau maximum"
					else string.format("XP %d / %d  ·  vitesse ×%s", math.floor(xp), math.floor(xpNext), (string.format("%.2f", Theme.num(e.speed, 1)):gsub("%.", ",")))

				local m = e.mission
				local hasMission = type(m) == "table"
				if hasMission then
					card.mission.Text = string.format('<font color="%s">Mission :</font> <b>%s</b>', Theme.hex(C.Inox), missionLabel(m))
					local prog = math.clamp(Theme.num(e.progress, 0), 0, 1)
					card.progressFill.Size = UDim2.fromScale(prog, 1)
					card.progressText.Text = string.format("%d %%", math.floor(prog * 100 + 0.5))
				else
					card.mission.Text = string.format('<font color="%s">Aucune mission en cours.</font>', Theme.hex(C.Inox))
				end
				card.progressRow.Visible = hasMission

				local queue = if type(e.queue) == "table" then e.queue else {}
				local sigParts = {}
				for _, q in queue do
					table.insert(sigParts, missionLabel(q))
				end
				local sig = table.concat(sigParts, "|")
				if sig ~= card.queueSig then
					card.queueSig = sig
					rebuildQueue(card, empId, queue)
				end

				local full = hasMission and #queue >= queueMax
				local canGive = allowed and not full
				Theme.setEnabled(card.refillBtn, canGive)
				Theme.setEnabled(card.storeBtn, canGive and anyToStore)
				Theme.setEnabled(card.cookBtn, canGive and anyKit)
				-- Nettoyer : inutile si la boutique est déjà propre (100 %) ; actif si la donnée manque.
				local clean = s.cleanliness
				Theme.setEnabled(card.cleanBtn, canGive and not (type(clean) == "number" and clean >= 99.5))
			end
		end
		for empId, card in cards do
			if not seen[empId] then
				card.frame.Visible = false
			end
		end
		-- Le sélecteur se ferme si l'employé choisi a disparu ou si sa file est pleine.
		if chooser.Visible then
			local empCard = if chooserEmployee then cards[chooserEmployee] else nil
			if not empCard or not empCard.frame.Visible or empCard.refillBtn:GetAttribute("Disabled") then
				closeChooser()
			else
				refreshChooser()
			end
		end
	end

	-- ============ Onglets V1.5 : Traiteur, Boutique (améliorations), Papiers ============
	-- Modules séparés ; ils reçoivent les constructeurs communs de la tablette.
	local kit = {
		ctx = ctx,
		getState = function(): Theme.Snapshot?
			return state
		end,
		makeScroll = makeScroll,
		sectionHeader = sectionHeader,
		shortQty = shortQty,
		missionLabel = missionLabel,
		queueMax = queueMax,
	}
	local cateringTab = TabCatering.new(makePage("catering"), kit)
	local shopTab = TabUpgrades.new(makePage("shop"), kit)
	local papersTab = TabPaperwork.new(makePage("papers"), kit)

	-- ============ Onglets ============
	local TABS = {
		{ id = "stock", text = "Stock" },
		{ id = "team", text = "Équipe" },
		{ id = "catering", text = "Traiteur" },
		{ id = "shop", text = "Boutique" },
		{ id = "papers", text = "Papiers" },
		{ id = "prices", text = "Prix" },
		{ id = "accounts", text = "Comptes" },
	}
	local TAB_WIDTH = 100

	local function refreshCurrent()
		if currentTab == "stock" then
			refreshStock()
		elseif currentTab == "team" then
			refreshTeam()
		elseif currentTab == "catering" then
			cateringTab.refresh()
		elseif currentTab == "shop" then
			shopTab.refresh()
		elseif currentTab == "papers" then
			papersTab.refresh()
		elseif currentTab == "prices" then
			refreshPrices()
		else
			refreshAccounts()
		end
	end

	-- Pastilles sur les onglets : offres traiteur en attente, papiers à faire.
	local function refreshTabBadges()
		local s = state
		local offers = if s and type(s.catering) == "table" and type(s.catering.offers) == "table" then #s.catering.offers else 0
		local cat = tabButtons["catering"]
		if cat then
			cat.Text = if offers > 0 then string.format("Traiteur (%d)", offers) else "Traiteur"
		end
		local pw = if s then s.paperwork else nil
		local due = type(pw) == "table" and pw.available == true and pw.done ~= true
		local pap = tabButtons["papers"]
		if pap then
			pap.Text = if due then "Papiers !" else "Papiers"
		end
	end

	local function selectTab(id: string)
		if id ~= currentTab then
			closeChooser()
			cateringTab.onHide()
		end
		currentTab = id
		for tabId, btn in tabButtons do
			local active = tabId == id
			btn.BackgroundColor3 = if active then C.Anis else C.Card
			btn.TextColor3 = if active then C.Black else C.OffWhite
			pages[tabId].Visible = active
		end
		refreshCurrent()
		-- Sélection manette restée dans une page masquée : on la ramène sur l'onglet actif.
		local sel = GuiService.SelectedObject
		if sel and sel:IsDescendantOf(pagesHost) and not Theme.isFocusable(sel) then
			Theme.focus(tabButtons[id])
		end
	end

	for i, tab in TABS do
		local btn = Theme.button(tab.text, "secondary", {
			Name = tab.id,
			Size = UDim2.fromOffset(TAB_WIDTH, 44),
			TextSize = 15,
			LayoutOrder = i,
			Parent = tabsRow,
		})
		tabButtons[tab.id] = btn
		Theme.onClick(btn, function()
			selectTab(tab.id)
		end)
	end

	-- Manette : LB / RB = onglet précédent / suivant, B = fermer (le sous-panneau ouvert d'abord).
	-- Actif seulement tant que la tablette est ouverte.
	local ACTION_TABS = "EpiTabletTabs"
	local ACTION_BACK = "EpiTabletBack"
	local close: () -> ()

	local function stepTab(direction: number)
		local index = 1
		for i, tab in TABS do
			if tab.id == currentTab then
				index = i
			end
		end
		local nextIndex = ((index - 1 + direction) % #TABS) + 1
		local id = TABS[nextIndex].id
		selectTab(id)
		Theme.focus(tabButtons[id])
	end

	local function bindNavigation()
		ContextActionService:BindActionAtPriority(ACTION_TABS, function(_: string, inputState: Enum.UserInputState, input: InputObject)
			if inputState == Enum.UserInputState.Begin then
				stepTab(if input.KeyCode == Enum.KeyCode.ButtonL1 then -1 else 1)
			end
			return Enum.ContextActionResult.Sink
		end, false, Enum.ContextActionPriority.High.Value, Enum.KeyCode.ButtonL1, Enum.KeyCode.ButtonR1)
		ContextActionService:BindActionAtPriority(ACTION_BACK, function(_: string, inputState: Enum.UserInputState, _: InputObject)
			if inputState == Enum.UserInputState.Begin then
				if chooser.Visible then
					closeChooser()
					Theme.focus(tabButtons[currentTab])
				elseif cateringTab.overlayOpen() then
					cateringTab.onHide()
					Theme.focus(tabButtons[currentTab])
				else
					close()
				end
			end
			return Enum.ContextActionResult.Sink
		end, false, Enum.ContextActionPriority.High.Value, Enum.KeyCode.ButtonB)
	end

	local function open()
		gui.Enabled = true
		selectTab(currentTab)
		bindNavigation()
		Theme.focus(tabButtons[currentTab])
	end
	close = function()
		ContextActionService:UnbindAction(ACTION_TABS)
		ContextActionService:UnbindAction(ACTION_BACK)
		Theme.unfocus(gui)
		gui.Enabled = false
	end

	Theme.onClick(closeBtn, close)

	return {
		open = open,
		close = close,
		toggle = function()
			if gui.Enabled then
				close()
			else
				open()
			end
		end,
		isOpen = function(): boolean
			return gui.Enabled
		end,
		onState = function(s: Theme.Snapshot)
			state = s
			for id in awaitingState do
				drafts[id] = nil
			end
			table.clear(awaitingState)
			refreshTabBadges()
			if gui.Enabled then
				refreshCurrent()
			end
		end,
	}
end

return Tablet
