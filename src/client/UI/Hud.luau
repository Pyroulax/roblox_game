--!strict
-- HUD : jour de la semaine/jour/mois, phase (dont Pause de midi), horloge, horaires du jour, argent,
-- réputation, clients en attente, avertissement de sauvegarde, et boutons d'action
-- (Ouvrir la boutique / Rouvrir à 16h, Journée suivante, Tablette).

local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript) :: any
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

local PHASES: { [string]: { text: string, color: Color3 } } = {
	Preparation = { text = "Préparation", color = C.Inox },
	Ouvert = { text = "Ouvert", color = C.Anis },
	Fermeture = { text = "Fermeture", color = C.Warning },
	Pause = { text = "Pause", color = C.Pause },
	Bilan = { text = "Bilan", color = C.Inox },
	Faillite = { text = "Faillite", color = C.Danger },
}

-- Mission en version courte pour le HUD : « vitrine Coppa », « rangement », « cuisine Lasagnes ».
local function shortMission(m: any): string
	local function nameOf(id: any): string
		local p = if type(id) == "string" then Products.Get(id) else nil
		return if p then p.name else tostring(id)
	end
	if m.type == "refill" then
		return "vitrine " .. nameOf(m.productId)
	elseif m.type == "store" then
		return "rangement"
	elseif m.type == "cook" then
		return "cuisine " .. nameOf(m.recipe)
	elseif m.type == "clean" then
		return "ménage"
	elseif m.type == "catering" then
		return "traiteur"
	end
	return if type(m.label) == "string" then m.label else tostring(m.type)
end

-- Nom du jour : snapshot.weekdayName, sinon calcul depuis GameConfig.Time (spec V1.3 §4).
local function weekdayNameOf(weekday: any, day: number): string
	local T = GameConfig.Time
	local names = if type(T) == "table" and type(T.WeekdayNames) == "table" then T.WeekdayNames else nil
	if not names then
		return ""
	end
	local wd = if type(weekday) == "number"
		then weekday
		else ((Theme.num(T.FirstWeekday, 1) - 1 + day - 1) % 7) + 1
	return names[wd] or ""
end

-- Plages d'ouverture -> "9h–13h · 16h–19h30" ; "" si fermé ; nil si la donnée est absente.
-- Accepte { {début, fin}, … } ou { {from=, to=}, … } / { {open=, close=}, … }.
local function rangesText(ranges: any): string?
	if type(ranges) ~= "table" then
		return nil
	end
	local parts = {}
	for _, r in ranges do
		if type(r) == "table" then
			local a = r[1] or r.from or r.open or r.start
			local b = r[2] or r.to or r.close or r["end"]
			if type(a) == "number" and type(b) == "number" then
				table.insert(parts, Theme.hourText(a) .. "–" .. Theme.hourText(b))
			end
		end
	end
	return table.concat(parts, " · ")
end

export type Handlers = {
	toggleTablet: () -> (),
	openDayReport: () -> (),
}

export type Hud = {
	update: (s: Theme.Snapshot) -> (),
	topColumn: Frame,
	actions: Frame, -- colonne de boutons en bas à droite (le panneau de commande s'arrête au-dessus sur écran étroit)
}

local Hud = {}

local function chip(parent: Instance, name: string, order: number): (Frame, TextLabel)
	local frame: Frame = Theme.make("Frame", {
		Name = name,
		BackgroundColor3 = C.Black,
		BackgroundTransparency = 0.08,
		Size = UDim2.fromOffset(0, 40),
		AutomaticSize = Enum.AutomaticSize.X,
		LayoutOrder = order,
		Parent = parent,
	})
	Theme.corner(frame, 10)
	Theme.stroke(frame, C.Inox, 1, 0.75)
	Theme.padding(frame, 0, 12, 0, 12)
	Theme.hlist(frame, 8)
	local label = Theme.label({
		Name = "Value",
		Size = UDim2.fromScale(0, 1),
		AutomaticSize = Enum.AutomaticSize.X,
		FontFace = Theme.Font.Bold,
		TextSize = 17,
		RichText = true,
		Text = "—",
		LayoutOrder = 1,
		Parent = frame,
	})
	return frame, label
end

function Hud.new(gui: ScreenGui, ctx: Theme.Ctx, handlers: Handlers): Hud
	-- Colonne du haut : pastilles + avertissement
	local topColumn: Frame = Theme.make("Frame", {
		Name = "TopColumn",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 8),
		Size = UDim2.new(1, -24, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = gui,
	})
	Theme.vlist(topColumn, 6, Enum.HorizontalAlignment.Center)

	local chipsRow: Frame = Theme.make("Frame", {
		Name = "Chips",
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = 1,
		Parent = topColumn,
	})
	local chipsLayout = Theme.hlist(chipsRow, 6, Enum.VerticalAlignment.Center, Enum.HorizontalAlignment.Center)
	chipsLayout.Wraps = true

	local _, dayLabel = chip(chipsRow, "Day", 1)
	local phaseChip, phaseLabel = chip(chipsRow, "Phase", 2)
	phaseChip.BackgroundTransparency = 0
	phaseLabel.TextColor3 = C.Black
	local _, clockLabel = chip(chipsRow, "Clock", 3)
	clockLabel.FontFace = Theme.Font.Heavy
	clockLabel.TextSize = 20
	local _, moneyLabel = chip(chipsRow, "Money", 4)
	moneyLabel.TextColor3 = C.Anis
	local repChip, repLabel = chip(chipsRow, "Reputation", 5)
	local repBar: Frame = Theme.make("Frame", {
		Name = "Bar",
		BackgroundColor3 = C.CardHi,
		Size = UDim2.fromOffset(56, 8),
		LayoutOrder = 2,
		Parent = repChip,
	})
	Theme.round(repBar)
	local repFill: Frame = Theme.make("Frame", {
		Name = "Fill",
		BackgroundColor3 = C.Anis,
		Size = UDim2.fromScale(0.5, 1),
		Parent = repBar,
	})
	Theme.round(repFill)
	local _, waitLabel = chip(chipsRow, "Waiting", 6)
	-- V1.5 : propreté (%), note moyenne des avis (★), badge « Papiers à faire ». Masqués si la donnée manque.
	local cleanChip, cleanLabel = chip(chipsRow, "Cleanliness", 7)
	cleanChip.Visible = false
	local ratingChip, ratingLabel = chip(chipsRow, "Rating", 8)
	ratingChip.Visible = false
	local paperChip, paperLabel = chip(chipsRow, "Paperwork", 9)
	paperChip.Visible = false
	paperChip.BackgroundColor3 = C.Warning
	paperChip.BackgroundTransparency = 0
	paperLabel.TextColor3 = C.Black
	paperLabel.Text = "Papiers à faire"

	-- Horaires du jour (openRanges du snapshot), sous les pastilles.
	local scheduleLabel = Theme.label({
		Name = "Schedule",
		Size = UDim2.new(0, 0, 0, 24),
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundColor3 = C.Black,
		BackgroundTransparency = 0.25,
		FontFace = Theme.Font.Medium,
		TextSize = 15,
		RichText = true,
		TextXAlignment = Enum.TextXAlignment.Center,
		LayoutOrder = 2,
		Visible = false,
		Parent = topColumn,
	})
	Theme.corner(scheduleLabel, 8)
	Theme.padding(scheduleLabel, 0, 10)

	local warning: Frame = Theme.make("Frame", {
		Name = "PersistenceWarning",
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.Warning,
		LayoutOrder = 3,
		Visible = false,
		Parent = topColumn,
	})
	Theme.make("UISizeConstraint", { MaxSize = Vector2.new(560, math.huge), Parent = warning })
	Theme.corner(warning, 8)
	local warningLabel = Theme.label({
		Text = "Sauvegarde indisponible : la progression de cette session ne sera pas enregistrée.",
		TextColor3 = C.Black,
		FontFace = Theme.Font.Bold,
		TextSize = 15,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Parent = warning,
	})
	Theme.padding(warningLabel, 6, 10)

	-- Boutons d'action (à droite, au-dessus de la zone du bouton de saut mobile)
	local actions: Frame = Theme.make("Frame", {
		Name = "Actions",
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -12, 1, -140),
		Size = UDim2.new(0.4, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = gui,
	})
	Theme.make("UISizeConstraint", { MinSize = Vector2.new(150, 0), MaxSize = Vector2.new(220, math.huge), Parent = actions })
	Theme.vlist(actions, 8, Enum.HorizontalAlignment.Right)

	-- Bouton de saut tactile Roblox : 70 px (haut à 90 px du bas) sur petit écran, 120 px (haut à 210 px du bas)
	-- quand le plus petit côté dépasse 500 px (tablettes). On reste toujours au-dessus, en portrait comme en paysage.
	-- Téléphone (tactile, petit côté ≤ 500 px) : la colonne descend au plus près du bouton de saut (haut à 90 px)
	-- pour laisser de la place aux pastilles en paysage (ex. 812×375).
	local function placeActions()
		local size = gui.AbsoluteSize
		local touch = UserInputService.TouchEnabled
		local bigTouch = touch and math.min(size.X, size.Y) > 500
		actions.Position = UDim2.new(1, -12, 1, if bigTouch then -224 elseif touch then -100 else -140)
	end
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(placeActions)
	placeActions()

	-- Visibilité voulue des étiquettes d'information ; fitActions décide si elles tiennent à l'écran.
	local wantMissions, wantCatering = false, false
	local fitActions: () -> ()
	-- Indicateur des missions de l'équipe, au-dessus des boutons (ne décale pas le panneau de commande).
	local missionsLabel = Theme.label({
		Name = "Missions",
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.Black,
		BackgroundTransparency = 0.2,
		FontFace = Theme.Font.Bold,
		TextSize = 14,
		RichText = true,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		LayoutOrder = 0,
		Visible = false,
		Parent = actions,
	})
	Theme.corner(missionsLabel, 8)
	Theme.padding(missionsLabel, 6, 8)

	-- V1.5 : commandes traiteur à livrer (« Traiteur : 1 commande pour demain 12h »).
	local cateringLabel = missionsLabel:Clone()
	cateringLabel.Name = "Catering"
	cateringLabel.LayoutOrder = -1
	cateringLabel.Parent = actions

	-- Raccourcis affichés selon le dernier appareil utilisé (Lot C) :
	-- clavier O / N / B / T, manette X / X / croix ↓ / Y, tactile : aucun (on touche le bouton).
	local KEYS: { [string]: { open: string, next: string, report: string, tablet: string } } = {
		keyboard = { open = " (O)", next = " (N)", report = " (B)", tablet = " (T)" },
		gamepad = { open = " (X)", next = " (X)", report = " (↓)", tablet = " (Y)" },
		touch = { open = "", next = "", report = "", tablet = "" },
	}
	local keys = KEYS[Theme.inputMode()] or KEYS.keyboard
	local keyO = keys.open
	local openBase = "Ouvrir la boutique"
	local openBtn = Theme.button(openBase .. keyO, "primary", { Name = "OpenShop", LayoutOrder = 1, Visible = false, Parent = actions })
	local nextBtn = Theme.button("Journée suivante" .. keys.next, "primary", { Name = "NextDay", LayoutOrder = 2, Visible = false, Parent = actions })
	local reportBtn = Theme.button("Voir le bilan" .. keys.report, "secondary", { Name = "DayReport", LayoutOrder = 3, Visible = false, Parent = actions })
	local tabletBtn = Theme.button("Tablette" .. keys.tablet, "secondary", { Name = "Tablet", LayoutOrder = 4, Parent = actions })
	local mouseHint: TextLabel = Theme.make("TextLabel", {
		Name = "MouseHint",
		LayoutOrder = 5,
		Size = UDim2.new(1, 0, 0, 18),
		BackgroundTransparency = 1,
		Text = "M : libérer la souris",
		TextColor3 = C.OffWhite,
		TextStrokeTransparency = 0.4,
		TextScaled = true,
		Visible = Theme.inputMode() == "keyboard",
		Parent = actions,
	})
	local function refreshKeys()
		keys = KEYS[Theme.inputMode()] or KEYS.keyboard
		keyO = keys.open
		openBtn.Text = openBase .. keyO
		nextBtn.Text = "Journée suivante" .. keys.next
		reportBtn.Text = "Voir le bilan" .. keys.report
		tabletBtn.Text = "Tablette" .. keys.tablet
		mouseHint.Visible = Theme.inputMode() == "keyboard"
	end
	local lastMode = Theme.inputMode()
	UserInputService.LastInputTypeChanged:Connect(function()
		local mode = Theme.inputMode()
		if mode ~= lastMode then
			lastMode = mode
			refreshKeys()
		end
	end)

	Theme.onClick(openBtn, function()
		ctx.request("StartDay")
	end)
	Theme.onClick(nextBtn, function()
		ctx.request("NextDay")
	end)
	Theme.onClick(reportBtn, function()
		handlers.openDayReport()
	end)
	Theme.onClick(tabletBtn, function()
		handlers.toggleTablet()
	end)

	local lastRep = -1

	-- ---- Adaptation aux petits écrans (Lot C) ----
	-- Écran bas (< 500 px, téléphone en paysage) : pastilles et boutons plus compacts.
	local function applyCompact()
		local compact = gui.AbsoluteSize.Y > 0 and (gui.AbsoluteSize.Y < 500 or gui.AbsoluteSize.X < 500)
		for _, c in chipsRow:GetChildren() do
			if c:IsA("Frame") then
				c.Size = UDim2.fromOffset(0, if compact then 32 else 40)
				local v = c:FindFirstChild("Value")
				if v and v:IsA("TextLabel") then
					v.TextSize = if c.Name == "Clock" then (if compact then 17 else 20) else (if compact then 15 else 17)
				end
			end
		end
		scheduleLabel.TextSize = if compact then 13 else 15
		scheduleLabel.Size = UDim2.new(0, 0, 0, if compact then 20 else 24)
		for _, b in { openBtn, nextBtn, reportBtn, tabletBtn } do
			b.Size = UDim2.new(1, 0, 0, if compact then 44 else 48)
			b.TextSize = if compact then 15 else 17
		end
	end

	-- Étiquettes d'information (traiteur, missions) au-dessus des boutons : affichées seulement si elles
	-- tiennent entre la colonne du haut et les boutons ; sinon masquées (l'info reste dans la tablette).
	local function estimateHeight(lbl: TextLabel): number
		local h = lbl.AbsoluteSize.Y
		if h > 0 then
			return h
		end
		local _, lines = lbl.Text:gsub("\n", "")
		return (lines + 1) * (lbl.TextSize + 3) + 12
	end
	fitActions = function()
		local gh = gui.AbsoluteSize.Y
		if gh <= 0 then
			missionsLabel.Visible = wantMissions
			cateringLabel.Visible = wantCatering
			return
		end
		local gap = 8
		local bottom = gh + actions.Position.Y.Offset -- haut du bas de la colonne (offset négatif)
		local topLimit = (topColumn.AbsolutePosition.Y - gui.AbsolutePosition.Y) + topColumn.AbsoluteSize.Y + 8
		local avail = bottom - topLimit
		local used, count = 0, 0
		for _, c in actions:GetChildren() do
			if c:IsA("GuiObject") and c ~= missionsLabel and c ~= cateringLabel and c.Visible then
				used += c.AbsoluteSize.Y
				count += 1
			end
		end
		used += math.max(count - 1, 0) * gap
		for _, pair in { { cateringLabel, wantCatering }, { missionsLabel, wantMissions } } do
			local lbl, want = pair[1] :: TextLabel, pair[2] :: boolean
			if want then
				local h = estimateHeight(lbl)
				if used + gap + h <= avail then
					lbl.Visible = true
					used += gap + h
				else
					lbl.Visible = false
				end
			else
				lbl.Visible = false
			end
		end
	end
	local fitQueued = false
	local function queueFit()
		if fitQueued then
			return
		end
		fitQueued = true
		task.defer(function()
			fitQueued = false
			fitActions()
		end)
	end
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		applyCompact()
		queueFit()
	end)
	topColumn:GetPropertyChangedSignal("AbsoluteSize"):Connect(queueFit)
	applyCompact()

	local function update(s: Theme.Snapshot)
		local day = Theme.num(s.day, 1)
		local dpm = Theme.num(s.daysPerMonth, 1)
		local monthNumber = if type(s.month) == "number" then s.month else math.floor((day - 1) / math.max(dpm, 1)) + 1
		local weekdayName = if type(s.weekdayName) == "string" then s.weekdayName else weekdayNameOf(s.weekday, day)
		dayLabel.Text = string.format("%sJour %d · Mois %d", if weekdayName ~= "" then weekdayName .. " · " else "", day, monthNumber)

		local phase = if type(s.phase) == "string" then s.phase else ""
		local info = PHASES[phase]
		phaseLabel.Text = if info then info.text else phase
		phaseChip.BackgroundColor3 = if info then info.color else C.Inox

		-- Horaires du jour ; en pause, l'heure de réouverture est mise en avant.
		local ranges = rangesText(s.openRanges)
		if ranges == nil then
			scheduleLabel.Visible = false
		else
			scheduleLabel.Visible = true
			scheduleLabel.Text = if ranges == "" then "Fermé aujourd'hui" else "Horaires : " .. ranges
		end
		local reopen = if type(s.nextOpenMinute) == "number" then Theme.hourText(s.nextOpenMinute) else nil
		openBase = if phase == "Pause"
			then (if reopen then "Rouvrir à " .. reopen else "Rouvrir la boutique")
			else "Ouvrir la boutique"
		openBtn.Text = openBase .. keyO

		clockLabel.Text = Format.Clock(Theme.num(s.clock, 480))

		local money = Theme.num(s.money, 0)
		moneyLabel.Text = Format.Money(money)
		moneyLabel.TextColor3 = if money < 0 then C.Danger else C.Anis

		local rep = math.clamp(Theme.num(s.reputation, 0), 0, 100)
		repLabel.Text = string.format("Réputation %d", math.floor(rep + 0.5))
		if rep ~= lastRep then
			lastRep = rep
			TweenService:Create(repFill, TweenInfo.new(0.3), { Size = UDim2.fromScale(math.max(rep / 100, 0.02), 1) }):Play()
			repFill.BackgroundColor3 = if rep >= 40 then C.Anis elseif rep >= 20 then C.Warning else C.Danger
		end

		waitLabel.Text = string.format("En attente : %d", Theme.num(s.waitingCustomers, 0))

		warning.Visible = s.persistence == false

		-- Missions en cours de l'équipe (V1.4) : « Marco : vitrine Coppa 60 % ».
		local lines = {}
		if type(s.employees) == "table" then
			for _, e in s.employees do
				if type(e) == "table" and type(e.mission) == "table" then
					local name = if type(e.name) == "string" then e.name else tostring(e.id)
					local queued = if type(e.queue) == "table" then #e.queue else 0
					table.insert(lines, string.format(
						"%s : %s %d\u{A0}%%%s", -- espace insécable : « 60 % » ne se coupe pas en fin de ligne
						name,
						shortMission(e.mission),
						math.floor(math.clamp(Theme.num(e.progress, 0), 0, 1) * 100 + 0.5),
						if queued > 0 then string.format(' <font color="%s">(+%d)</font>', Theme.hex(C.Inox), queued) else ""
					))
				end
			end
		end
		wantMissions = #lines > 0
		missionsLabel.Text = table.concat(lines, "\n")

		-- Propreté
		if type(s.cleanliness) == "number" then
			local cl = math.clamp(s.cleanliness, 0, 100)
			local cfgClean = if type(GameConfig.Cleanliness) == "table" then GameConfig.Cleanliness else {}
			local dirty = Theme.num(cfgClean.DirtyThreshold, 50)
			local veryDirty = Theme.num(cfgClean.VeryDirtyThreshold, 25)
			cleanChip.Visible = true
			cleanLabel.Text = string.format("Propreté %d %%", math.floor(cl + 0.5))
			cleanLabel.TextColor3 = if cl < veryDirty then C.Danger elseif cl < dirty then C.Warning else C.OffWhite
		else
			cleanChip.Visible = false
		end

		-- Note moyenne des avis
		local rating = s.rating
		if type(rating) == "table" and Theme.num(rating.count, 0) > 0 then
			ratingChip.Visible = true
			ratingLabel.Text = string.format(
				'<font color="%s">★</font> %s <font color="%s" size="14">(%d)</font>',
				Theme.hex(C.Warning),
				Theme.dec1(Theme.num(rating.average, 0)),
				Theme.hex(C.Inox),
				math.floor(Theme.num(rating.count, 0))
			)
		else
			ratingChip.Visible = false
		end

		-- Papiers du mois
		local pw = s.paperwork
		paperChip.Visible = type(pw) == "table" and pw.available == true and pw.done ~= true and phase ~= "Faillite"

		-- Traiteur : commandes acceptées, prochaine échéance
		local catering = s.catering
		local active = if type(catering) == "table" and type(catering.active) == "table" then catering.active else {}
		local nextDay, nextMinute, readyCount = math.huge, math.huge, 0
		for _, o in active do
			if type(o) == "table" then
				local d, m = Theme.num(o.deadlineDay, math.huge), Theme.num(o.deadlineMinute, 0)
				if d < nextDay or (d == nextDay and m < nextMinute) then
					nextDay, nextMinute = d, m
				end
				if o.status == "ready" then
					readyCount += 1
				end
			end
		end
		local offers = if type(catering) == "table" and type(catering.offers) == "table" then #catering.offers else 0
		local parts = {}
		if #active > 0 then
			table.insert(parts, string.format(
				"Traiteur : %d commande%s, prochaine %s%s",
				#active,
				if #active > 1 then "s" else "",
				Theme.deadlineText(if nextDay < math.huge then nextDay else nil, nextMinute, Theme.num(s.day, 0)),
				if readyCount > 0 then string.format(' <font color="%s">(%d prête%s)</font>', Theme.hex(C.Anis), readyCount, if readyCount > 1 then "s" else "") else ""
			))
		end
		if offers > 0 then
			table.insert(parts, string.format('<font color="%s">%d offre%s traiteur à étudier (tablette)</font>', Theme.hex(C.Warning), offers, if offers > 1 then "s" else ""))
		end
		wantCatering = #parts > 0
		cateringLabel.Text = table.concat(parts, "\n")

		openBtn.Visible = phase == "Preparation" or phase == "Pause"
		nextBtn.Visible = phase == "Bilan"
		reportBtn.Visible = phase == "Bilan"
		fitActions()
	end

	return {
		update = update,
		topColumn = topColumn,
		actions = actions,
	}
end

return Hud
