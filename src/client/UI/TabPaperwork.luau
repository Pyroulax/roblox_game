--!strict
-- Onglet « Papiers » de la tablette (V1.5) : déclaration mensuelle.
-- snapshot.paperwork = { available, done } ; GetPaperwork() -> ok, { questions = { { text, choices = {…} } } } ;
-- SubmitPaperwork({ [i] = indexDuChoix }) -> ok, message. Le serveur garde les bonnes réponses et applique les amendes.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript) :: any

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

export type Tab = {
	refresh: () -> (),
	onHide: () -> (),
}

local TabPaperwork = {}

function TabPaperwork.new(page: Frame, kit: any): Tab
	local ctx = kit.ctx
	local cfg = if type(GameConfig.Paperwork) == "table" then GameConfig.Paperwork else {}
	local list: ScrollingFrame = kit.makeScroll(page, 0)

	local status = Theme.label({
		Name = "Status",
		TextSize = 16,
		RichText = true,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
		Parent = list,
	})
	local rules = Theme.label({
		Name = "Rules",
		TextColor3 = C.Inox,
		TextSize = 14,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 2,
		Text = string.format(
			"Réponds avec les chiffres du mois (onglet Comptes). Chaque erreur coûte %s ; des papiers non faits en fin de mois coûtent %s.",
			if type(cfg.ErrorFine) == "number" then string.format("%d €", cfg.ErrorFine) else "une amende",
			if type(cfg.LateFine) == "number" then string.format("%d €", cfg.LateFine) else "une amende"
		),
		Parent = list,
	})
	local startBtn = Theme.button("Remplir les papiers", "primary", {
		Name = "Start",
		Size = UDim2.new(1, 0, 0, 48),
		LayoutOrder = 3,
		Visible = false,
		Parent = list,
	})
	local form: Frame = Theme.make("Frame", {
		Name = "Form",
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = 4,
		Visible = false,
		Parent = list,
	})
	Theme.vlist(form, 10)
	local submitBtn = Theme.button("Envoyer la déclaration", "primary", {
		Name = "Submit",
		Size = UDim2.new(1, 0, 0, 48),
		LayoutOrder = 5,
		Visible = false,
		Parent = list,
	})

	local questions: { any }? = nil
	local answers: { [number]: number } = {}
	local choiceButtons: { { TextButton } } = {}

	local function clearForm()
		questions = nil
		table.clear(answers)
		table.clear(choiceButtons)
		for _, c in form:GetChildren() do
			if c:IsA("GuiObject") then
				c:Destroy()
			end
		end
		form.Visible = false
		submitBtn.Visible = false
	end

	local function paintChoices()
		local qs = questions
		if not qs then
			return
		end
		for qi, buttons in choiceButtons do
			for ci, b in buttons do
				local selected = answers[qi] == ci
				b.BackgroundColor3 = if selected then C.Anis else C.Card
				b.TextColor3 = if selected then C.Black else C.OffWhite
			end
		end
		local all = true
		for qi = 1, #qs do
			if answers[qi] == nil then
				all = false
			end
		end
		Theme.setEnabled(submitBtn, all)
		-- setEnabled remet la transparence : la couleur du bouton principal reste l'anis
	end

	local function buildForm(qs: { any })
		clearForm()
		questions = qs
		for qi, q in qs do
			local block: Frame = Theme.make("Frame", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundColor3 = C.Card,
				LayoutOrder = qi,
				Parent = form,
			})
			Theme.corner(block, 10)
			Theme.padding(block, 8, 10)
			Theme.vlist(block, 6)
			Theme.label({
				Text = string.format("%d. %s", qi, if type(q.text) == "string" then q.text else "?"),
				FontFace = Theme.Font.Bold,
				TextSize = 16,
				TextWrapped = true,
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				LayoutOrder = 1,
				Parent = block,
			})
			local row: Frame = Theme.make("Frame", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
				LayoutOrder = 2,
				Parent = block,
			})
			local layout = Theme.hlist(row, 6)
			layout.Wraps = true
			local choices = if type(q.choices) == "table" then q.choices else {}
			local buttons: { TextButton } = {}
			for ci, choice in choices do
				local b = Theme.button(tostring(choice), "secondary", {
					Size = UDim2.new(1 / math.max(#choices, 1), -6, 0, 48),
					TextSize = 16,
					LayoutOrder = ci,
					Parent = row,
				})
				Theme.make("UISizeConstraint", { MinSize = Vector2.new(96, 44), Parent = b })
				local qIndex, cIndex = qi, ci
				Theme.onClick(b, function()
					answers[qIndex] = cIndex
					paintChoices()
				end)
				table.insert(buttons, b)
			end
			choiceButtons[qi] = buttons
		end
		form.Visible = true
		submitBtn.Visible = true
		paintChoices()
		Theme.focus(if choiceButtons[1] then choiceButtons[1][1] else submitBtn)
	end

	Theme.onClick(startBtn, function()
		local invoke = ctx.invoke
		if not invoke then
			ctx.toast("Papiers indisponibles pour l'instant.", "error")
			return
		end
		local ok, data = invoke("GetPaperwork")
		if not ok then
			return -- message d'erreur déjà affiché
		end
		local qs = if type(data) == "table" and type(data.questions) == "table" then data.questions else nil
		if not qs or #qs == 0 then
			ctx.toast("Aucune question reçue. Réessaie plus tard.", "error")
			return
		end
		buildForm(qs)
		startBtn.Visible = false
	end)

	Theme.onClick(submitBtn, function()
		local qs = questions
		if not qs then
			return
		end
		local payload: { number } = {}
		for qi = 1, #qs do
			local a = answers[qi]
			if a == nil then
				return
			end
			payload[qi] = a
		end
		-- Le serveur annonce déjà le résultat (Notify, couleur selon les erreurs) : pas de second toast.
		local ok = ctx.invoke("SubmitPaperwork", payload)
		if ok then
			clearForm()
		end
	end)

	local function refresh()
		local s = kit.getState()
		local pw = if s then s.paperwork else nil
		if type(pw) ~= "table" then
			status.Text = "Les papiers ne sont pas encore disponibles."
			status.TextColor3 = C.Inox
			startBtn.Visible = false
			clearForm()
			return
		end
		if s and s.phase == "Faillite" then
			status.Text = "Plus de papiers à faire : la boutique est en faillite."
			status.TextColor3 = C.Inox
			startBtn.Visible = false
			clearForm()
			return
		end
		if pw.done == true then
			status.Text = string.format('<font color="%s"><b>Papiers du mois envoyés ✓</b></font>', Theme.hex(C.Anis))
			startBtn.Visible = false
			clearForm()
			return
		end
		if pw.available ~= true then
			local from = Theme.num(cfg.AvailableFromDayInMonth, 0)
			local today = if s then Theme.num(s.dayInMonth, 0) else 0
			status.Text = if from > 0
				then string.format("Les papiers du mois seront à faire à partir du jour %d du mois (aujourd'hui : jour %d).", from, today)
				else "Les papiers du mois ne sont pas encore à faire."
			status.TextColor3 = C.OffWhite
			startBtn.Visible = false
			clearForm()
			return
		end
		status.Text = string.format('<font color="%s"><b>Papiers à faire ce mois-ci</b></font> : %d questions sur les chiffres du mois.', Theme.hex(C.Warning), Theme.num(cfg.Questions, 3))
		startBtn.Visible = questions == nil
	end

	local _ = rules
	return {
		refresh = refresh,
		onHide = function() end,
	}
end

return TabPaperwork
