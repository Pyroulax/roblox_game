--!strict
-- Rapports modaux : bilan du jour (DayReport -> « Journée suivante » = NextDay),
-- bilan du mois (MonthReport), faillite (GameOver -> « Recommencer » = Restart).
-- Les rapports arrivent dans une file et s'affichent un par un.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

export type Reports = {
	pushDay: (data: any) -> (),
	pushMonth: (data: any) -> (),
	pushGameOver: (data: any) -> (),
	pushInspection: (data: any) -> (),
	openDay: () -> (),
	onState: (s: Theme.Snapshot) -> (),
	isOpen: () -> boolean,
}

type Entry = { kind: "day" | "month" | "gameover" | "inspection", data: { [string]: any } }

local Reports = {}

function Reports.new(gui: ScreenGui, ctx: Theme.Ctx): Reports
	gui.Enabled = false
	Theme.dim(gui)

	local card: Frame = Theme.make("Frame", {
		Name = "Report",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(0.92, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.Black,
		Parent = gui,
	})
	Theme.make("UISizeConstraint", { MaxSize = Vector2.new(440, math.huge), Parent = card })
	Theme.corner(card, 16)
	Theme.stroke(card, C.Anis, 2, 0.2)
	Theme.padding(card, 14)
	Theme.vlist(card, 6)

	local title = Theme.label({
		FontFace = Theme.Font.Heavy,
		TextSize = 24,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
		Parent = card,
	})
	local subtitle = Theme.label({
		TextColor3 = C.Inox,
		TextSize = 15,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 2,
		Parent = card,
	})
	local rows: Frame = Theme.make("Frame", {
		Name = "Rows",
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = 3,
		Parent = card,
	})
	Theme.vlist(rows, 4)
	local note = Theme.label({
		TextColor3 = C.Warning,
		TextSize = 14,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 4,
		Parent = card,
	})
	local buttons: Frame = Theme.make("Frame", {
		Name = "Buttons",
		Size = UDim2.new(1, 0, 0, 48),
		BackgroundTransparency = 1,
		LayoutOrder = 5,
		Parent = card,
	})
	Theme.hlist(buttons, 8)
	local secondaryBtn = Theme.button("Fermer", "secondary", { Size = UDim2.new(0.38, -4, 1, 0), LayoutOrder = 1, Parent = buttons })
	local primaryBtn = Theme.button("Journée suivante", "primary", { Size = UDim2.new(0.62, -4, 1, 0), LayoutOrder = 2, Modal = true, Parent = buttons })

	local queue: { Entry } = {}
	local current: Entry? = nil
	local lastDay: { [string]: any }? = nil
	local lastState: Theme.Snapshot? = nil

	local function addRow(label: string, value: string, color: Color3?, bold: boolean?)
		local row: Frame = Theme.make("Frame", {
			Size = UDim2.new(1, 0, 0, 30),
			BackgroundColor3 = C.Card,
			Parent = rows,
		})
		row.LayoutOrder = #rows:GetChildren()
		Theme.corner(row, 6)
		Theme.padding(row, 0, 10)
		Theme.label({ Text = label, TextColor3 = C.Inox, TextSize = 15, Size = UDim2.new(0.6, 0, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd, Parent = row })
		Theme.label({
			Text = value,
			TextColor3 = color or C.OffWhite,
			FontFace = if bold then Theme.Font.Heavy else Theme.Font.Bold,
			TextSize = 16,
			TextXAlignment = Enum.TextXAlignment.Right,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.fromScale(1, 0),
			Size = UDim2.new(0.4, 0, 1, 0),
			Parent = row,
		})
	end

	local function moneyColor(v: number): Color3
		return if v < 0 then C.Danger else C.Anis
	end

	local showNext: () -> ()

	local function hide()
		current = nil
		gui.Enabled = false
		showNext()
	end

	local function render(entry: Entry)
		for _, child in rows:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		note.Text = ""
		note.Visible = false
		local d = entry.data
		if entry.kind == "day" then
			title.Text = string.format("Bilan du jour %d", Theme.num(d.day, 0))
			subtitle.Text = "La boutique est fermée."
			addRow("Recettes", Format.Money(Theme.num(d.revenue, 0)))
			addRow("Pourboires", Format.Money(Theme.num(d.tips, 0)))
			addRow("Clients servis", tostring(Theme.num(d.customersServed, 0)))
			addRow("Clients perdus", tostring(Theme.num(d.customersLost, 0)))
			addRow("Pertes (produits périmés)", Format.Money(Theme.num(d.waste, 0)))
			local money = Theme.num(d.money, 0)
			addRow("Argent en caisse", Format.Money(money), moneyColor(money), true)
			local s = lastState
			if s and Theme.num(s.dayInMonth, 0) >= Theme.num(s.daysPerMonth, math.huge) then
				note.Visible = true
				note.Text = "Dernier jour du mois : salaires, loyer et facture fournisseurs seront payés au passage à la journée suivante."
			end
			primaryBtn.Text = "Journée suivante"
			secondaryBtn.Text = "Fermer"
			secondaryBtn.Visible = true
		elseif entry.kind == "month" then
			title.Text = string.format("Bilan du mois %d", Theme.num(d.month, 0))
			subtitle.Text = "Fin du mois : les factures ont été payées."
			addRow("Recettes du mois", Format.Money(Theme.num(d.revenue, 0)))
			addRow("Salaires", Format.Money(Theme.num(d.salaries, 0)))
			addRow("Loyer", Format.Money(Theme.num(d.rent, 0)))
			addRow("Facture fournisseurs", Format.Money(Theme.num(d.supplierBill, 0)))
			-- V1.5 : amendes éventuelles (inspection, papiers en retard ou faux)
			local inspectionFines = Theme.num(d.inspectionFines, 0)
			-- Amendes d'inspection et erreurs de papiers : débitées sur le moment (hors « Total payé »).
			-- Retard des papiers : payé maintenant, compris dans « Total payé ».
			-- (paperworkFine = paperworkFines = erreurs + retard : ne pas additionner les deux champs.)
			if inspectionFines > 0 then
				addRow("Amendes d'inspection (déjà payées)", Format.Money(inspectionFines), C.Danger)
			end
			local lateFine = Theme.num(d.paperworkLateFine, Theme.num(d.lateFine, 0))
			local paperTotal = Theme.num(d.paperworkFines, Theme.num(d.paperworkFine, 0))
			local errorFine = math.max(paperTotal - lateFine, 0)
			if errorFine > 0 then
				addRow("Erreurs de papiers (déjà payées)", Format.Money(errorFine), C.Danger)
			end
			if lateFine > 0 then
				addRow("Papiers en retard", Format.Money(lateFine), C.Danger)
			end
			addRow("Total payé", Format.Money(Theme.num(d.totalPaid, 0)), C.Warning, true)
			local money = Theme.num(d.money, 0)
			addRow("Solde", Format.Money(money), moneyColor(money), true)
			primaryBtn.Text = "Continuer"
			secondaryBtn.Visible = false
		elseif entry.kind == "inspection" then
			-- V1.5 : rapport d'inspection sanitaire { faults = {string}, fine, reputation }
			local faults = if type(d.faults) == "table" then d.faults else {}
			local fine = Theme.num(d.fine, 0)
			local rep = Theme.num(d.reputation, 0)
			title.Text = "Inspection sanitaire"
			if #faults == 0 then
				subtitle.Text = "Aucune faute constatée : bravo, la boutique est impeccable !"
			else
				subtitle.Text = string.format("%d faute%s constatée%s.", #faults, if #faults > 1 then "s" else "", if #faults > 1 then "s" else "")
				local lines = {}
				for _, f in faults do
					table.insert(lines, "• " .. tostring(f))
				end
				note.Visible = true
				note.Text = table.concat(lines, "\n") -- texte long : il passe à la ligne
			end
			addRow("Amende", Format.Money(fine), if fine > 0 then C.Danger else C.Anis, true)
			local repText = (Theme.dec1(rep):gsub(",0$", ""))
			addRow("Réputation", (if rep > 0 then "+" else "") .. repText, if rep < 0 then C.Danger else C.Anis, true)
			primaryBtn.Text = "Compris"
			secondaryBtn.Visible = false
		else
			title.Text = "Faillite"
			title.TextColor3 = C.Danger
			local money = Theme.num(d.money, 0)
			subtitle.Text = string.format("Après les paiements du mois %d, le solde est négatif.", Theme.num(d.month, 0))
			addRow("Solde", Format.Money(money), C.Danger, true)
			note.Visible = true
			note.Text = "La partie recommence avec une boutique neuve."
			primaryBtn.Text = "Recommencer"
			secondaryBtn.Visible = false
		end
		if entry.kind ~= "gameover" then
			title.TextColor3 = C.OffWhite
		end
		-- Bouton principal sur toute la largeur quand il est seul (mois, inspection, faillite).
		primaryBtn.Size = if secondaryBtn.Visible then UDim2.new(0.62, -4, 1, 0) else UDim2.new(1, 0, 1, 0)
		Theme.setEnabled(primaryBtn, true)
		gui.Enabled = true
		Theme.focus(primaryBtn)
	end

	showNext = function()
		if current or #queue == 0 then
			return
		end
		-- Le bilan du mois passe en premier (la faillite le suit).
		local index = 1
		for i, e in queue do
			if e.kind == "month" then
				index = i
				break
			end
		end
		local entry = table.remove(queue, index) :: Entry
		current = entry
		render(entry)
	end

	local function push(entry: Entry)
		-- Pas de doublon du même type dans la file.
		for i = #queue, 1, -1 do
			if queue[i].kind == entry.kind then
				table.remove(queue, i)
			end
		end
		if current and current.kind == entry.kind then
			current = entry
			render(entry)
			return
		end
		if entry.kind == "month" and current and current.kind == "gameover" then
			-- Le bilan du mois arrive après l'écran de faillite : on le montre d'abord.
			table.insert(queue, 1, current)
			current = nil
		end
		table.insert(queue, entry)
		showNext()
	end

	Theme.onClick(primaryBtn, function()
		local entry = current
		if not entry then
			return
		end
		if entry.kind == "day" then
			local ok = ctx.request("NextDay")
			if ok and current == entry then
				hide()
			end
		elseif entry.kind == "gameover" then
			local ok = ctx.request("Restart")
			if ok and current == entry then
				hide()
			end
		else
			hide()
		end
	end)
	Theme.onClick(secondaryBtn, function()
		if current and current.kind ~= "gameover" then
			hide()
		end
	end)

	-- Manette B ou clavier Entrée : ferme le rapport affiché (sauf la faillite, qui demande « Recommencer »).
	-- A valide le bouton sélectionné (navigation manette standard, focus sur le bouton principal).
	game:GetService("ContextActionService"):BindActionAtPriority("EpiReportsBack", function(_: string, inputState: Enum.UserInputState, _: InputObject)
		if not gui.Enabled or not current then
			return Enum.ContextActionResult.Pass
		end
		if inputState == Enum.UserInputState.Begin and current.kind ~= "gameover" then
			Theme.unfocus(gui)
			hide()
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value, Enum.KeyCode.ButtonB, Enum.KeyCode.Return, Enum.KeyCode.KeypadEnter)

	local function asTable(v: any): { [string]: any }
		return if type(v) == "table" then v else {}
	end

	return {
		pushDay = function(data: any)
			lastDay = asTable(data)
			push({ kind = "day", data = asTable(data) })
		end,
		pushMonth = function(data: any)
			push({ kind = "month", data = asTable(data) })
		end,
		pushGameOver = function(data: any)
			push({ kind = "gameover", data = asTable(data) })
		end,
		pushInspection = function(data: any)
			push({ kind = "inspection", data = asTable(data) })
		end,
		-- Rouvre le bilan du jour (bouton du HUD en phase Bilan) ; à défaut, le reconstruit depuis l'état.
		openDay = function()
			local data = lastDay
			local s = lastState
			if not data and s then
				local today = asTable(s.today)
				data = {
					day = s.day,
					revenue = today.revenue,
					tips = today.tips,
					customersServed = today.customersServed,
					customersLost = today.customersLost,
					waste = today.waste,
					money = s.money,
				}
			end
			if data then
				push({ kind = "day", data = data })
			end
		end,
		onState = function(s: Theme.Snapshot)
			lastState = s
			local phase = s.phase
			-- Le bilan du jour n'a plus lieu d'être hors de la phase Bilan.
			if phase ~= "Bilan" then
				for i = #queue, 1, -1 do
					if queue[i].kind == "day" then
						table.remove(queue, i)
					end
				end
				if current and current.kind == "day" then
					hide()
				end
				if phase == "Preparation" then
					lastDay = nil
				end
			end
			if phase ~= "Faillite" then
				for i = #queue, 1, -1 do
					if queue[i].kind == "gameover" then
						table.remove(queue, i)
					end
				end
				if current and current.kind == "gameover" then
					hide()
				end
			else
				-- Faillite sans écran (ex. reconnexion) : on l'affiche depuis l'état.
				local shown = current and current.kind == "gameover"
				local queued = false
				for _, e in queue do
					if e.kind == "gameover" then
						queued = true
					end
				end
				if not shown and not queued then
					local monthValue = if type(s.month) == "number"
						then s.month
						else math.floor((Theme.num(s.day, 1) - 1) / math.max(Theme.num(s.daysPerMonth, 1), 1)) + 1
					push({ kind = "gameover", data = { month = monthValue, money = s.money } })
				end
			end
		end,
		isOpen = function(): boolean
			return current ~= nil
		end,
	}
end

return Reports
