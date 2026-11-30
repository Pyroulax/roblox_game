--!strict
-- Panneau de la commande en cours (événement OrderUpdated) :
-- client, étape (stage), barre de patience, ce qui est en main (holding), prochaine action (hint),
-- lignes avec leur chaîne d'étapes (vitrine › trancheuse/balance › planche › sac), total.

local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

export type OrderPanel = {
	update: (order: any) -> (),
	setTopOffset: (y: number) -> (),
	setBottomReserve: (px: number) -> (),
}

local OrderPanel = {}

local function patienceColor(p: number): Color3
	if p > 0.5 then
		return C.Warning:Lerp(C.Anis, (p - 0.5) / 0.5)
	end
	return C.Danger:Lerp(C.Warning, p / 0.5)
end

-- Étiquette du type de client (V1.5) : habitué, ou label de GameConfig.CustomerTypes (vide pour « normal »).
local function customerTag(customerType: any): string
	if type(customerType) ~= "string" or customerType == "" or customerType == "normal" then
		return ""
	end
	if customerType == "regular" or customerType == "habitue" then
		return "Habitué"
	end
	local types = (GameConfig :: any).CustomerTypes
	local t = if type(types) == "table" then types[customerType] else nil
	if type(t) == "table" and type(t.label) == "string" then
		return t.label
	end
	return customerType -- déjà un libellé (ex. « Pressé »)
end

-- Texte de l'étape globale de la commande (OrderUpdated.stage, spec V1.3 §2).
local STAGE_TEXT: { [string]: string } = {
	Lines = "Préparation des articles",
	Bag = "Articles prêts : prends un sac",
	Fill = "Remplis le sac",
	PlaceBag = "Pose le sac à côté du TPE",
	WaitCustomer = "Le client vient payer",
	ReadyToPay = "À encaisser au TPE",
}

-- Chaîne d'étapes d'une ligne : Vitrine › [Trancheuse › Balance] › Planche › Sac
-- (choisi ✓, étapes ✓, posé ✓, dans le sac ✓) ; l'étape en cours est en gras.
local function stepsText(item: any, bagStarted: boolean): string
	local product = if type(item.productId) == "string" then Products.Get(item.productId) else nil
	local display = if product then (product :: any).display else nil
	local steps = if type(item.steps) == "table" then item.steps else {}
	local stepIndex = Theme.num(item.stepIndex, 1)
	local legacyDone = item.done == true and item.picked == nil -- serveur V1 : « done » sans champs V1.3

	local chain: { { name: string, done: boolean } } = {}
	table.insert(chain, { name = Theme.stepName("pick", display), done = item.picked == true or legacyDone or item.deposited == true or item.inBag == true })
	for i, step in steps do
		table.insert(chain, {
			name = Theme.stepName(tostring(step), display),
			done = i < stepIndex or legacyDone or item.deposited == true or item.inBag == true,
		})
	end
	table.insert(chain, { name = Theme.stepName("deposit"), done = item.deposited == true or item.inBag == true or legacyDone })
	if bagStarted or item.inBag == true then
		table.insert(chain, { name = Theme.stepName("bag"), done = item.inBag == true })
	end

	local parts = {}
	local currentFound = item.failed == true
	for _, link in chain do
		if link.done then
			table.insert(parts, string.format('<font color="%s">%s ✓</font>', Theme.hex(C.Anis), link.name))
		elseif not currentFound then
			currentFound = true
			table.insert(parts, string.format("<b>%s</b>", link.name))
		else
			table.insert(parts, string.format('<font color="%s">%s</font>', Theme.hex(C.InoxDark), link.name))
		end
	end
	return table.concat(parts, "  ›  ")
end

local function signature(order: any): string
	local parts = { tostring(order.stage), tostring(order.holding) }
	if type(order.items) == "table" then
		for _, item in order.items do
			table.insert(parts, table.concat({
				tostring(item.productId),
				tostring(item.qty),
				tostring(item.stepIndex),
				tostring(item.done),
				tostring(item.failed),
				tostring(item.picked),
				tostring(item.deposited),
				tostring(item.inBag),
				tostring(item.actualQty),
				tostring(item.linePrice),
			}, ":"))
		end
	end
	return table.concat(parts, "|")
end

-- Index de la ligne tenue en main (holding = productId) : première ligne de ce produit pas encore posée.
local function heldLineIndex(order: any): number?
	if type(order.holding) ~= "string" or order.holding == "bag" or type(order.items) ~= "table" then
		return nil
	end
	for i, item in order.items do
		if item.productId == order.holding and item.deposited ~= true and item.failed ~= true then
			return i
		end
	end
	return nil
end

function OrderPanel.new(gui: ScreenGui): OrderPanel
	local root: Frame = Theme.make("Frame", {
		Name = "OrderPanel",
		Position = UDim2.new(0, 12, 0, 64),
		Size = UDim2.new(0.3, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.Black,
		BackgroundTransparency = 0.06,
		Visible = false,
		Parent = gui,
	})
	Theme.make("UISizeConstraint", { MinSize = Vector2.new(230, 0), MaxSize = Vector2.new(330, math.huge), Parent = root })
	Theme.corner(root, 12)
	Theme.stroke(root, C.Anis, 1.5, 0.35)
	Theme.padding(root, 10)
	Theme.vlist(root, 6)

	local title = Theme.label({
		Name = "Customer",
		FontFace = Theme.Font.Bold,
		TextSize = 18,
		RichText = true,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, 0, 0, 22),
		LayoutOrder = 1,
		Parent = root,
	})
	local status = Theme.label({
		Name = "Status",
		TextColor3 = C.Inox,
		TextSize = 14,
		Size = UDim2.new(1, 0, 0, 16),
		LayoutOrder = 2,
		Parent = root,
	})

	local patienceBar: Frame = Theme.make("Frame", {
		Name = "Patience",
		BackgroundColor3 = C.CardHi,
		Size = UDim2.new(1, 0, 0, 8),
		LayoutOrder = 3,
		Parent = root,
	})
	Theme.round(patienceBar)
	local patienceFill: Frame = Theme.make("Frame", {
		Name = "Fill",
		BackgroundColor3 = C.Anis,
		Size = UDim2.fromScale(1, 1),
		Parent = patienceBar,
	})
	Theme.round(patienceFill)

	-- Ce que le joueur tient (holding) : « En main : Salami » ou « Sac en main ».
	local holdingLabel = Theme.label({
		Name = "Holding",
		BackgroundColor3 = C.CardHi,
		BackgroundTransparency = 0,
		FontFace = Theme.Font.Bold,
		TextSize = 15,
		RichText = true,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, 0, 0, 26),
		LayoutOrder = 4,
		Visible = false,
		Parent = root,
	})
	Theme.corner(holdingLabel, 8)
	Theme.padding(holdingLabel, 0, 8)

	local hintFrame: Frame = Theme.make("Frame", {
		Name = "Hint",
		BackgroundColor3 = C.Anis,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 5,
		Parent = root,
	})
	Theme.corner(hintFrame, 8)
	local hintLabel = Theme.label({
		TextColor3 = C.Black,
		FontFace = Theme.Font.Bold,
		TextSize = 15,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Parent = hintFrame,
	})
	Theme.padding(hintLabel, 6, 8)

	-- Lignes de la commande : liste défilante dont la hauteur suit le contenu, plafonnée pour que le
	-- panneau tienne à l'écran (téléphone en paysage, 812×375).
	local lines: ScrollingFrame = Theme.make("ScrollingFrame", {
		Name = "Lines",
		Size = UDim2.new(1, 0, 0, 0),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = C.Inox,
		LayoutOrder = 6,
		Parent = root,
	})
	local linesLayout = Theme.vlist(lines, 6)
	local bottomReserve = 0 -- px gardés libres en bas de l'écran (colonne d'actions sur écran étroit)
	local function fitLines()
		local gui = root.Parent
		if not gui or not gui:IsA("GuiBase2d") then
			return
		end
		local content = linesLayout.AbsoluteContentSize.Y
		local screenH = (gui :: GuiBase2d).AbsoluteSize.Y
		local top = root.AbsolutePosition.Y - (gui :: GuiBase2d).AbsolutePosition.Y
		local others = root.AbsoluteSize.Y - lines.AbsoluteSize.Y
		local avail = screenH - bottomReserve - top - others - 8
		local h = if screenH > 0 then math.clamp(content, 0, math.max(avail, 60)) else content
		if math.abs(lines.Size.Y.Offset - h) > 0.5 then
			lines.Size = UDim2.new(1, 0, 0, h)
		end
		-- Barre de défilement seulement si nécessaire (sinon le texte garde toute la largeur).
		lines.ScrollBarThickness = if content > h + 0.5 then 4 else 0
	end
	local fitQueued = false
	local function queueFitLines()
		if fitQueued then
			return
		end
		fitQueued = true
		task.defer(function()
			fitQueued = false
			fitLines()
		end)
	end
	linesLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(queueFitLines)
	root:GetPropertyChangedSignal("AbsolutePosition"):Connect(queueFitLines)
	root:GetPropertyChangedSignal("Parent"):Connect(queueFitLines)
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(queueFitLines)

	local totalLabel = Theme.label({
		Name = "Total",
		FontFace = Theme.Font.Bold,
		TextSize = 17,
		TextXAlignment = Enum.TextXAlignment.Right,
		Size = UDim2.new(1, 0, 0, 22),
		LayoutOrder = 7,
		Parent = root,
	})

	local lastSignature = ""
	local lastPatience = -1

	local function buildLines(order: any)
		for _, child in lines:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		if type(order.items) ~= "table" then
			return
		end
		local stage = if type(order.stage) == "string" then order.stage else nil
		local bagStarted = stage ~= nil and stage ~= "Lines"
		local held = heldLineIndex(order)
		for i, item in order.items do
			local isHeld = i == held
			local row: Frame = Theme.make("Frame", {
				Name = "Line" .. i,
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundColor3 = C.Card,
				BackgroundTransparency = if isHeld then 0 else 1,
				LayoutOrder = i,
				Parent = lines,
			})
			if isHeld then
				-- Ligne tenue en main : encadrée en vert anis.
				Theme.corner(row, 8)
				Theme.stroke(row, C.Anis, 1.5, 0)
				Theme.padding(row, 4, 6)
			end
			local failed = item.failed == true
			local done = not failed
				and (item.inBag == true or item.deposited == true or (item.done == true and item.picked == nil))
			local dot: Frame = Theme.make("Frame", {
				Name = "State",
				BackgroundColor3 = if failed then C.Danger elseif done then C.Anis else C.CardHi,
				Size = UDim2.fromOffset(22, 22),
				Position = UDim2.fromOffset(0, 1),
				Parent = row,
			})
			Theme.round(dot)
			Theme.label({
				Text = if failed then "✕" elseif done then "✓" else tostring(i),
				TextColor3 = if done then C.Black else C.OffWhite,
				FontFace = Theme.Font.Bold,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Center,
				Size = UDim2.fromScale(1, 1),
				Parent = dot,
			})

			local textCol: Frame = Theme.make("Frame", {
				Position = UDim2.fromOffset(30, 0),
				Size = UDim2.new(1, -30, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
				Parent = row,
			})
			Theme.vlist(textCol, 2)
			local unit = if type(item.unit) == "string" then item.unit else "piece"
			local name = if type(item.name) == "string" then item.name else tostring(item.productId)
			Theme.label({
				Text = Format.Quantity(unit, Theme.num(item.qty, 0)) .. " " .. name .. (if isHeld then "  ·  en main" else ""),
				FontFace = Theme.Font.Bold,
				TextSize = 16,
				TextWrapped = true,
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				LayoutOrder = 1,
				Parent = textCol,
			})
			local detail: string
			if failed then
				detail = string.format('<font color="%s">Rupture de stock</font>', Theme.hex(C.Danger))
			else
				detail = stepsText(item, bagStarted)
				local extras = {}
				if type(item.actualQty) == "number" and unit == "kg" then
					table.insert(extras, "pesé : " .. Format.Quantity(unit, item.actualQty))
				end
				if type(item.linePrice) == "number" then
					table.insert(extras, Format.Money(item.linePrice))
				end
				if #extras > 0 then
					detail ..= string.format('<font color="%s">  ·  %s</font>', Theme.hex(C.Inox), table.concat(extras, "  ·  "))
				end
			end
			Theme.label({
				Text = detail,
				RichText = true,
				TextColor3 = C.OffWhite,
				TextSize = 14,
				TextWrapped = true,
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				LayoutOrder = 2,
				Parent = textCol,
			})
		end
	end

	local function update(order: any)
		if type(order) ~= "table" then
			root.Visible = false
			lastSignature = ""
			lastPatience = -1
			return
		end
		root.Visible = true
		local customer = if type(order.customerName) == "string" and order.customerName ~= "" then order.customerName else "Client"
		-- V1.5 : habitué (nom) ou type de client (« Pressé », « Bavard ») en étiquette colorée.
		local tag = customerTag(order.customerType)
		if tag == customer then
			tag = ""
		end
		title.Text = "Commande de " .. customer .. (if tag ~= "" then string.format('  <font color="%s" size="15">· %s</font>', Theme.hex(C.Anis), tag) else "")
		local stage = if type(order.stage) == "string" then order.stage else nil
		if stage == "ReadyToPay" or order.status == "ReadyToPay" then
			status.Text = STAGE_TEXT.ReadyToPay
			status.TextColor3 = C.Anis
		elseif stage and STAGE_TEXT[stage] then
			status.Text = STAGE_TEXT[stage]
			status.TextColor3 = if stage == "Lines" then C.Inox else C.OffWhite
		else
			status.Text = "En préparation"
			status.TextColor3 = C.Inox
		end

		local holding = order.holding
		if holding == "bag" then
			holdingLabel.Visible = true
			holdingLabel.Text = "Sac en main"
		elseif type(holding) == "string" and holding ~= "" then
			local p = Products.Get(holding)
			holdingLabel.Visible = true
			holdingLabel.Text = string.format('<font color="%s">En main :</font> %s', Theme.hex(C.Inox), if p then p.name else holding)
		else
			holdingLabel.Visible = false
		end

		local patience = math.clamp(Theme.num(order.patience, 1), 0, 1)
		if patience ~= lastPatience then
			lastPatience = patience
			TweenService:Create(patienceFill, TweenInfo.new(0.4), {
				Size = UDim2.fromScale(math.max(patience, 0.01), 1),
				BackgroundColor3 = patienceColor(patience),
			}):Play()
		end

		local hint = if type(order.hint) == "string" then order.hint else ""
		hintFrame.Visible = hint ~= ""
		hintLabel.Text = "→ " .. hint

		local sig = signature(order)
		if sig ~= lastSignature then
			lastSignature = sig
			buildLines(order)
		end

		totalLabel.Text = "Total : " .. Format.Money(Theme.num(order.total, 0))
	end

	return {
		update = update,
		setTopOffset = function(y: number)
			root.Position = UDim2.new(0, 12, 0, y)
			queueFitLines()
		end,
		-- Hauteur à laisser libre en bas de l'écran (0 = aucune) : la liste des lignes défile au besoin.
		setBottomReserve = function(px: number)
			if math.abs(px - bottomReserve) > 0.5 then
				bottomReserve = math.max(px, 0)
				queueFitLines()
			end
		end,
	}
end

return OrderPanel
