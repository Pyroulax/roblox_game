--!strict
-- Tablette : onglets « Stock & commandes » (panier fournisseur -> PlaceSupplierOrder),
-- « Prix » (SetPrice) et « Comptes » (aujourd'hui, mois en cours, factures dues).
-- La tablette n'affiche que l'état reçu du serveur et envoie des demandes ; le serveur valide.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Theme = require(script.Parent.Theme)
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
	local unitText = if unit == "kg" then "kg" else (if qty > 1 then "pièces" else "pièce")
	return string.format('<b>%d</b>\n<font size="11">%s</font>', qty, unitText)
end

local function roundToStep(value: number, step: number): number
	return math.floor(value / step + 0.5) * step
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
	local closeBtn = Theme.button("✕", "secondary", {
		Name = "Close",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(44, 44),
		Modal = true,
		Parent = header,
	})

	-- Onglets
	local tabsRow: Frame = Theme.make("Frame", {
		Name = "Tabs",
		Position = UDim2.fromOffset(0, 50),
		Size = UDim2.new(1, 0, 0, 44),
		BackgroundTransparency = 1,
		Parent = panel,
	})
	Theme.hlist(tabsRow, 6)

	local pagesHost: Frame = Theme.make("Frame", {
		Name = "Pages",
		Position = UDim2.fromOffset(0, 102),
		Size = UDim2.new(1, 0, 1, -102),
		BackgroundTransparency = 1,
		Parent = panel,
	})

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
	local stockRows: { [string]: { line1: TextLabel, line2: TextLabel, qty: TextLabel } } = {}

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
			local p = Products.Get(id)
			if p and qty > 0 then
				total += p.buyPrice * qty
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
			local p = Products.Get(id)
			if p then
				row.qty.Text = cartQtyText(p.unit, cart[id] or 0)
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
		for id, row in stockRows do
			local p = Products.Get(id)
			if p then
				row.line1.Text = string.format("Stock : %s · Achat %s", Format.Stock(p.unit, Theme.num(stock[id], 0)) .. (if p.unit == "kg" then "" else " pc"), Format.UnitPrice(p.unit, p.buyPrice))
				local parts = {}
				local exp = Theme.num(expiring[id], 0)
				if exp > 0 then
					table.insert(parts, string.format('<font color="%s">Périme ce soir : %s</font>', Theme.hex(C.Warning), Format.Stock(p.unit, exp)))
				end
				local pend = Theme.num(pending[id], 0)
				if pend > 0 then
					table.insert(parts, string.format('<font color="%s">Livraison demain : %s</font>', Theme.hex(C.Anis), Format.Stock(p.unit, pend)))
				end
				row.line2.Text = if #parts > 0 then table.concat(parts, " · ") else string.format('<font color="%s">Conservation : %d j</font>', Theme.hex(C.InoxDark), p.shelfLife)
			end
		end
		refreshCart()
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
			local minus, qtyLabel, plus = stepper(controls, 54)
			stockRows[p.id] = { line1 = line1, line2 = line2, qty = qtyLabel }
			local id = p.id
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

	-- ============ Onglets ============
	local TABS = {
		{ id = "stock", text = "Stock & commandes" },
		{ id = "prices", text = "Prix" },
		{ id = "accounts", text = "Comptes" },
	}

	local function refreshCurrent()
		if currentTab == "stock" then
			refreshStock()
		elseif currentTab == "prices" then
			refreshPrices()
		else
			refreshAccounts()
		end
	end

	local function selectTab(id: string)
		currentTab = id
		for tabId, btn in tabButtons do
			local active = tabId == id
			btn.BackgroundColor3 = if active then C.Anis else C.Card
			btn.TextColor3 = if active then C.Black else C.OffWhite
			pages[tabId].Visible = active
		end
		refreshCurrent()
	end

	for i, tab in TABS do
		local btn = Theme.button(tab.text, "secondary", {
			Name = tab.id,
			Size = UDim2.new(if i == 1 then 0.44 else 0.28, -4, 1, 0),
			TextSize = 15,
			LayoutOrder = i,
			Parent = tabsRow,
		})
		tabButtons[tab.id] = btn
		Theme.onClick(btn, function()
			selectTab(tab.id)
		end)
	end

	local function open()
		gui.Enabled = true
		selectTab(currentTab)
		Theme.focus(tabButtons[currentTab])
	end
	local function close()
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
			if gui.Enabled then
				refreshCurrent()
			end
		end,
	}
end

return Tablet
