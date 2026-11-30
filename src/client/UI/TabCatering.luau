--!strict
-- Onglet « Traiteur » de la tablette (V1.5).
-- Offres : nom, articles, prix, échéance, Accepter / Refuser -> RespondCatering(offerId, accept).
-- Commandes acceptées : statut (à préparer / en préparation / prête), articles manquants en réserve,
-- « Préparer » -> choix de l'employé -> AssignMission(employeeId, { type = "catering", orderId }).
-- Données : snapshot.catering = { offers = {…}, active = {…} }, snapshot.stock (réserve), snapshot.employees.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript) :: any

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

export type Tab = {
	refresh: () -> (),
	onHide: () -> (),
}

local STATUS: { [string]: { text: string, color: Color3 } } = {
	todo = { text = "À préparer", color = C.Warning },
	preparing = { text = "En préparation", color = C.Inox },
	ready = { text = "Prête ✓", color = C.Anis },
}

local TabCatering = {}

local function tableOf(v: any): { [any]: any }
	return if type(v) == "table" then v else {}
end

-- Articles triés par nom (ordre stable pour l'affichage).
local function sortedItems(items: any): { { id: string, qty: number } }
	local out = {}
	for id, qty in tableOf(items) do
		if type(id) == "string" and type(qty) == "number" then
			table.insert(out, { id = id, qty = qty })
		end
	end
	table.sort(out, function(a, b)
		local pa, pb = Products.Get(a.id), Products.Get(b.id)
		return (if pa then pa.name else a.id) < (if pb then pb.name else b.id)
	end)
	return out
end

function TabCatering.new(page: Frame, kit: any): Tab
	local ctx = kit.ctx
	local cfg = if type(GameConfig.Catering) == "table" then GameConfig.Catering else {}
	local maxActive = Theme.num(cfg.MaxActive, 2)
	local queueMax = Theme.num(kit.queueMax, 3)
	local shortQty: (string, number, boolean?) -> string = kit.shortQty

	local list: ScrollingFrame = kit.makeScroll(page, 0)
	local lastSig = ""

	local function itemText(id: string, qty: number): string
		local p = Products.Get(id)
		return string.format("%s %s", if p then p.name else id, shortQty(if p then p.unit else "piece", qty, true))
	end

	-- ---- Choix de l'employé (recouvre l'onglet) ----
	local picker: Frame = Theme.make("Frame", {
		Name = "EmployeePicker",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = C.Black,
		Active = true,
		Visible = false,
		ZIndex = 5,
		Parent = page,
	})
	local pickerTitle = Theme.label({
		FontFace = Theme.Font.Heavy,
		TextSize = 18,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, -128, 0, 44),
		Parent = picker,
	})
	local pickerBack = Theme.button("Retour", "secondary", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(120, 44),
		Parent = picker,
	})
	local pickerList: ScrollingFrame = kit.makeScroll(picker, 52)
	pickerList.AnchorPoint = Vector2.new(0, 1)
	pickerList.Position = UDim2.fromScale(0, 1)
	local pickerOrder: string? = nil

	local function closePicker()
		picker.Visible = false
		pickerOrder = nil
	end
	Theme.onClick(pickerBack, closePicker)

	local refresh: () -> ()

	local function openPicker(orderId: any, orderName: string)
		local s = kit.getState()
		local employees = if s and type(s.employees) == "table" then s.employees else {}
		for _, c in pickerList:GetChildren() do
			if c:IsA("GuiObject") then
				c:Destroy()
			end
		end
		pickerOrder = tostring(orderId)
		pickerTitle.Text = "Préparer : " .. orderName
		if #employees == 0 then
			Theme.label({
				Text = "Aucun employé disponible.",
				TextColor3 = C.Inox,
				TextSize = 15,
				Size = UDim2.new(1, 0, 0, 30),
				Parent = pickerList,
			})
		end
		local allowed = s ~= nil and s.phase ~= "Bilan" and s.phase ~= "Faillite"
		local first: TextButton? = nil
		for i, e in employees do
			if type(e) == "table" and type(e.id) == "string" then
				local queue = if type(e.queue) == "table" then #e.queue else 0
				local busy = type(e.mission) == "table"
				local full = busy and queue >= queueMax
				local detail = if busy
					then string.format("Occupé : %s%s", kit.missionLabel(e.mission), if queue > 0 then string.format(" (+%d en attente)", queue) else "")
					else "Libre"
				local row: Frame = Theme.make("Frame", {
					Size = UDim2.new(1, 0, 0, 64),
					BackgroundColor3 = C.Card,
					LayoutOrder = i,
					Parent = pickerList,
				})
				Theme.corner(row, 10)
				Theme.padding(row, 6, 8, 6, 10)
				Theme.label({
					Text = string.format('<b>%s</b>  <font color="%s" size="14">Niveau %d</font>\n<font color="%s" size="14">%s</font>',
						if type(e.name) == "string" then e.name else e.id,
						Theme.hex(C.Anis),
						Theme.num(e.level, 1),
						Theme.hex(C.Inox),
						detail
					),
					RichText = true,
					TextSize = 16,
					TextTruncate = Enum.TextTruncate.AtEnd,
					Size = UDim2.new(1, -150, 1, 0),
					Parent = row,
				})
				local btn = Theme.button(if full then "File pleine" else "Confier", "primary", {
					AnchorPoint = Vector2.new(1, 0.5),
					Position = UDim2.fromScale(1, 0.5),
					Size = UDim2.fromOffset(140, 48),
					Parent = row,
				})
				Theme.setEnabled(btn, allowed and not full)
				local empId: string = e.id
				Theme.onClick(btn, function()
					local ok = ctx.request("AssignMission", empId, { type = "catering", orderId = orderId })
					if ok then
						closePicker()
					end
					refresh()
				end)
				if not first and allowed and not full then
					first = btn
				end
			end
		end
		picker.Visible = true
		Theme.focus(first or pickerBack)
	end

	-- Employé à qui la commande est déjà confiée (mission en cours ou en file), s'il y en a un.
	local function assignedTo(s: any, orderId: string): string?
		for _, e in tableOf(s.employees) do
			if type(e) == "table" then
				local m = e.mission
				if type(m) == "table" and m.type == "catering" and tostring(m.orderId) == orderId then
					return if type(e.name) == "string" then e.name else e.id
				end
				for _, q in tableOf(e.queue) do
					if type(q) == "table" and q.type == "catering" and tostring(q.orderId) == orderId then
						return if type(e.name) == "string" then e.name else e.id
					end
				end
			end
		end
		return nil
	end

	local function card(order: number): Frame
		local frame: Frame = Theme.make("Frame", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = C.Card,
			LayoutOrder = order,
			Parent = list,
		})
		Theme.corner(frame, 10)
		Theme.padding(frame, 8, 10)
		Theme.vlist(frame, 4)
		return frame
	end

	local function text(parent: Instance, t: string, order: number, size: number?, color: Color3?, bold: boolean?): TextLabel
		return Theme.label({
			Text = t,
			RichText = true,
			TextWrapped = true,
			FontFace = if bold then Theme.Font.Bold else Theme.Font.Medium,
			TextSize = size or 15,
			TextColor3 = color or C.OffWhite,
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = order,
			Parent = parent,
		})
	end

	local function buttonsRow(parent: Instance, order: number): Frame
		local row: Frame = Theme.make("Frame", {
			Size = UDim2.new(1, 0, 0, 48),
			BackgroundTransparency = 1,
			LayoutOrder = order,
			Parent = parent,
		})
		Theme.hlist(row, 8, Enum.VerticalAlignment.Center, Enum.HorizontalAlignment.Right)
		return row
	end

	local function rebuild(s: any)
		for _, c in list:GetChildren() do
			if c:IsA("GuiObject") then
				c:Destroy()
			end
		end
		local catering = s.catering
		if type(catering) ~= "table" then
			text(list, "Le service traiteur n'est pas encore disponible.", 1, 15, C.Inox)
			return
		end
		local offers = tableOf(catering.offers)
		local active = tableOf(catering.active)
		local stock = tableOf(s.stock)
		local today = Theme.num(s.day, 0)
		local order = 0
		local function nextOrder(): number
			order += 1
			return order
		end

		-- Offres
		kit.sectionHeader(list, string.format("Offres reçues (%d)", #offers), nextOrder())
		if #offers == 0 then
			text(list, "Aucune offre pour l'instant. De nouvelles demandes arrivent certains matins.", nextOrder(), 14, C.Inox)
		end
		local full = #active >= maxActive
		for _, o in offers do
			if type(o) == "table" then
				local f = card(nextOrder())
				local name = if type(o.name) == "string" then o.name else "Commande traiteur"
				text(f, name, 1, 17, nil, true)
				local parts = {}
				for _, it in sortedItems(o.items) do
					table.insert(parts, itemText(it.id, it.qty))
				end
				text(f, table.concat(parts, " · "), 2, 14, C.Inox)
				text(f, string.format('<font color="%s"><b>%s</b></font>  ·  à livrer %s',
					Theme.hex(C.Anis),
					Format.Money(Theme.num(o.price, 0)),
					Theme.deadlineText(o.deadlineDay, o.deadlineMinute, today)
				), 3, 15)
				if full then
					text(f, string.format("Tu as déjà %d commandes en cours (maximum).", maxActive), 4, 13, C.Warning)
				end
				local row = buttonsRow(f, 5)
				local refuse = Theme.button("Refuser", "secondary", { Size = UDim2.fromOffset(120, 44), LayoutOrder = 1, Parent = row })
				local accept = Theme.button("Accepter", "primary", { Size = UDim2.fromOffset(140, 44), LayoutOrder = 2, Parent = row })
				Theme.setEnabled(accept, not full and s.phase ~= "Faillite")
				local offerId = o.id
				Theme.onClick(refuse, function()
					ctx.request("RespondCatering", offerId, false)
				end)
				Theme.onClick(accept, function()
					ctx.request("RespondCatering", offerId, true)
				end)
			end
		end

		-- Commandes acceptées
		kit.sectionHeader(list, string.format("Commandes acceptées (%d/%d)", #active, maxActive), nextOrder())
		if #active == 0 then
			text(list, "Aucune commande en cours.", nextOrder(), 14, C.Inox)
		end
		for _, o in active do
			if type(o) == "table" then
				local f = card(nextOrder())
				local name = if type(o.name) == "string" then o.name else "Commande traiteur"
				local st = STATUS[tostring(o.status)] or STATUS.todo
				text(f, string.format('%s  <font color="%s" size="14">%s</font>', name, Theme.hex(st.color), st.text), 1, 17, nil, true)
				local parts, missing = {}, {}
				for _, it in sortedItems(o.items) do
					table.insert(parts, itemText(it.id, it.qty))
					local have = Theme.num(stock[it.id], 0)
					if have + 1e-6 < it.qty then
						table.insert(missing, itemText(it.id, it.qty - have))
					end
				end
				text(f, table.concat(parts, " · "), 2, 14, C.Inox)
				text(f, string.format('<font color="%s"><b>%s</b></font>  ·  à livrer %s',
					Theme.hex(C.Anis),
					Format.Money(Theme.num(o.price, 0)),
					Theme.deadlineText(o.deadlineDay, o.deadlineMinute, today)
				), 3, 15)
				if o.status == "todo" or o.status == nil then
					if #missing > 0 then
						text(f, "Manque en réserve : " .. table.concat(missing, " · "), 4, 14, C.Danger, true)
					end
					local who = assignedTo(s, tostring(o.id))
					local row = buttonsRow(f, 5)
					if who then
						text(row, string.format("Confiée à %s", who), 1, 15, C.Anis, true).TextXAlignment = Enum.TextXAlignment.Right
					else
						local prep = Theme.button("Préparer", "primary", { Size = UDim2.fromOffset(160, 44), LayoutOrder = 2, Parent = row })
						Theme.setEnabled(prep, s.phase ~= "Bilan" and s.phase ~= "Faillite")
						local orderId, orderName = o.id, name
						Theme.onClick(prep, function()
							openPicker(orderId, orderName)
						end)
					end
				elseif o.status == "ready" then
					text(f, "Prête : elle sera livrée à l'heure prévue.", 4, 14, C.Anis)
				end
			end
		end
	end

	-- Signature : on ne reconstruit que si quelque chose d'affiché change (pas à chaque tic d'horloge).
	local function signature(s: any): string
		local parts = { tostring(s.phase), tostring(s.day) }
		local catering = s.catering
		if type(catering) ~= "table" then
			return "none"
		end
		for _, o in tableOf(catering.offers) do
			if type(o) == "table" then
				table.insert(parts, "o" .. tostring(o.id) .. tostring(o.price))
			end
		end
		for _, o in tableOf(catering.active) do
			if type(o) == "table" then
				table.insert(parts, "a" .. tostring(o.id) .. tostring(o.status) .. tostring(assignedTo(s, tostring(o.id))))
				for id, qty in tableOf(o.items) do
					local have = Theme.num(tableOf(s.stock)[id], 0)
					table.insert(parts, if have + 1e-6 < Theme.num(qty, 0) then "m" .. tostring(id) .. tostring(have) else "")
				end
			end
		end
		return table.concat(parts, "|")
	end

	refresh = function()
		local s = kit.getState()
		if not s then
			return
		end
		local sig = signature(s)
		if sig ~= lastSig then
			lastSig = sig
			rebuild(s)
		end
		-- La commande choisie a disparu ou n'est plus à préparer : on ferme le choix d'employé.
		if picker.Visible then
			local still = false
			local catering = s.catering
			for _, o in tableOf(if type(catering) == "table" then catering.active else nil) do
				if type(o) == "table" and tostring(o.id) == pickerOrder and (o.status == "todo" or o.status == nil) then
					still = true
				end
			end
			if not still then
				closePicker()
			end
		end
	end

	return {
		refresh = refresh,
		onHide = closePicker,
		-- Vrai si le choix d'employé est ouvert (B à la manette le ferme avant la tablette).
		overlayOpen = function(): boolean
			return picker.Visible
		end,
	}
end

return TabCatering
