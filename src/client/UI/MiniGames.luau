--!strict
-- Mini-jeux de service (MiniGameStart -> MiniGameResult(token, value)).
--   slice : jauge à curseur aller-retour, précision 0..1 envoyée ;
--   weigh : cadran de balance 0..ScaleMaxFactor × cible, grammes envoyés ;
--   pay   : écran de TPE, envoie true ;
--   pick  : bandeau « Choisis : <produit> » ; le joueur clique/touche un article 3D de la vitrine (Picker),
--           envoie le productId cliqué (seulement parmi payload.options). Gros plan caméra : module Animation.
-- « Annuler » envoie nil. Le client ne fait que mesurer et transmettre : le serveur valide et décide.
-- Arrêt : bouton, clic/toucher sur la jauge, Espace / Entrée, bouton A de la manette (B = annuler).
-- Pick : ◀ ▶ (flèches, croix directionnelle, L1/R1) pour parcourir, Entrée / Espace / A pour prendre,
-- Échap / B / Annuler pour annuler (ouvrir le menu Roblox annule aussi).

local ContextActionService = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format") :: ModuleScript)
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Theme = require(script.Parent.Theme)
local Picker = require(script.Parent.Picker)
local C = Theme.Colors

local GuiService = game:GetService("GuiService")

local ACTION_STOP = "EpiMiniGameStop"
local ACTION_CANCEL = "EpiMiniGameCancel"
local ACTION_CYCLE = "EpiMiniGameCycle"
local FEEDBACK_SECONDS = 0.8

export type MiniGames = {
	start: (payload: any) -> (),
	close: () -> (),
	onOrderCleared: () -> (),
	isOpen: () -> boolean,
}

type Session = {
	token: string,
	kind: string,
	payload: any,
	finished: boolean,
}

local MiniGames = {}

-- Onde triangulaire 0 -> 1 -> 0 ; `cycles` = nombre d'allers-retours écoulés.
local function triangle(cycles: number): number
	local f = cycles % 1
	return 1 - math.abs(1 - 2 * f)
end

-- Précision : 1 dans la zone parfaite centrale, puis décroît linéairement jusqu'à 0 au bord.
-- Nombre strictement positif du payload, sinon valeur par défaut.
local function posNum(v: any, default: number): number
	if type(v) == "number" and v == v and v > 0 then
		return v
	end
	return default
end

local function slicePrecision(pos: number, targetWidth: number): number
	local half = math.clamp(targetWidth / 2, 0, 0.49)
	local d = math.abs(pos - 0.5)
	if d <= half then
		return 1
	end
	return math.clamp(1 - (d - half) / (0.5 - half), 0, 1)
end

local function inputHint(): (string, string)
	local last = UserInputService:GetLastInputType()
	if last.Name:find("Gamepad") then
		return " (A)", " (B)"
	elseif last == Enum.UserInputType.Keyboard or last.Name:find("Mouse") then
		return " (Espace)", ""
	end
	return "", ""
end

function MiniGames.new(gui: ScreenGui, ctx: Theme.Ctx): MiniGames
	local cfg = GameConfig.MiniGames

	local card: Frame = Theme.make("Frame", {
		Name = "MiniGame",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -12),
		Size = UDim2.new(0.94, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.Black,
		BackgroundTransparency = 0.02,
		Visible = false,
		Parent = gui,
	})
	Theme.make("UISizeConstraint", { MaxSize = Vector2.new(520, math.huge), Parent = card })
	Theme.corner(card, 14)

	-- Écran de blocage (tactile) : pendant découpe, pesée, emballage et paiement, les gestes hors de la
	-- carte ne doivent pas faire tourner la caméra ni bouger le joystick. Un bouton transparent plein
	-- écran, sous la carte, absorbe ces touchers. Pas pendant le choix en vitrine (le toucher choisit
	-- l'article et le glissement fait défiler la vue).
	local blocker: TextButton = Theme.make("TextButton", {
		Name = "TouchBlocker",
		Text = "",
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Selectable = false,
		Position = UDim2.fromOffset(-400, -400),
		Size = UDim2.new(1, 800, 1, 800),
		ZIndex = 0,
		Visible = false,
		Parent = gui,
	})
	card.ZIndex = 1
	Theme.stroke(card, C.Inox, 2, 0.3)
	Theme.padding(card, 12)
	Theme.vlist(card, 8)

	local title = Theme.label({
		Name = "Title",
		FontFace = Theme.Font.Heavy,
		TextSize = 20,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, 0, 0, 24),
		LayoutOrder = 1,
		Parent = card,
	})
	local instruction = Theme.label({
		Name = "Instruction",
		TextColor3 = C.Inox,
		TextSize = 15,
		TextWrapped = true,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 2,
		Parent = card,
	})
	local stage: Frame = Theme.make("Frame", {
		Name = "Stage",
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = 3,
		Parent = card,
	})
	local feedback = Theme.label({
		Name = "Feedback",
		FontFace = Theme.Font.Bold,
		TextSize = 17,
		TextColor3 = C.Anis,
		TextXAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.new(1, 0, 0, 22),
		LayoutOrder = 4,
		Visible = false,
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
	local primaryBtn = Theme.button("Arrêter", "primary", {
		Name = "Primary",
		Size = UDim2.new(0.62, -4, 1, 0),
		LayoutOrder = 1,
		Modal = true, -- libère la souris en vue verrouillée
		Parent = buttons,
	})
	local cancelBtn = Theme.button("Annuler", "secondary", {
		Name = "Cancel",
		Size = UDim2.new(0.38, -4, 1, 0),
		LayoutOrder = 2,
		Parent = buttons,
	})

	local session: Session? = nil
	local renderConn: RBXScriptConnection? = nil
	local stageContent: Instance? = nil
	local position = 0 -- position du curseur / de l'aiguille, 0..1
	local maxWeight = 0
	-- Paramètres effectifs du mini-jeu en cours : MiniGameStart.targetWidth / tolerance / speed (V1.5, améliorations),
	-- sinon GameConfig.MiniGames.
	local targetWidth = cfg.SliceTargetWidth
	local tolerance = cfg.ScaleTolerance
	local picker = Picker.new()
	local menuConn: RBXScriptConnection? = nil

	local function unbind()
		if renderConn then
			renderConn:Disconnect()
			renderConn = nil
		end
		if menuConn then
			menuConn:Disconnect()
			menuConn = nil
		end
		picker.stop()
		ContextActionService:UnbindAction(ACTION_STOP)
		ContextActionService:UnbindAction(ACTION_CANCEL)
		ContextActionService:UnbindAction(ACTION_CYCLE)
	end

	local function close()
		unbind()
		session = nil
		card.Visible = false
		blocker.Visible = false
		if stageContent then
			stageContent:Destroy()
			stageContent = nil
		end
	end

	local function finish(value: any)
		local cur = session
		if not cur or cur.finished then
			return
		end
		cur.finished = true
		unbind()
		ctx.sendMiniGameResult(cur.token, value)
		if value == nil then
			close()
			return
		end
		Theme.setEnabled(primaryBtn, false)
		Theme.setEnabled(cancelBtn, false)
		feedback.Visible = true
		if cur.kind == "slice" then
			feedback.Text = string.format("Précision : %d %%", math.floor((value :: number) * 100 + 0.5))
		elseif cur.kind == "weigh" then
			feedback.Text = "Pesé : " .. Format.Quantity("kg", value :: number)
		elseif cur.kind == "pick" then
			local p = Products.Get(tostring(value))
			feedback.Text = "Article pris : " .. (if p then p.name else tostring(value))
		elseif cur.kind == "wrap" then
			feedback.Text = string.format("Emballé : %d %%", math.floor((value :: number) * 100 + 0.5))
		else
			feedback.Text = "Paiement envoyé"
		end
		task.delay(FEEDBACK_SECONDS, function()
			if session == cur then
				close()
			end
		end)
	end

	local function stop()
		local cur = session
		if not cur or cur.finished then
			return
		end
		if cur.kind == "slice" then
			local precision = slicePrecision(position, targetWidth)
			finish(math.floor(precision * 1000 + 0.5) / 1000)
		elseif cur.kind == "weigh" then
			finish(math.floor(position * maxWeight + 0.5))
		elseif cur.kind == "pay" then
			finish(true)
		elseif cur.kind == "pick" then
			picker.confirm() -- prend l'article en surbrillance, s'il y en a un
		end
	end

	local stickArmed = true -- stick gauche : un cran par poussée (il faut revenir au centre entre deux)
	local function onCycleAction(_: string, state: Enum.UserInputState, input: InputObject): Enum.ContextActionResult
		local k = input.KeyCode
		if k == Enum.KeyCode.Thumbstick1 then
			local x = input.Position.X
			if math.abs(x) < 0.3 then
				stickArmed = true
			elseif stickArmed and math.abs(x) > 0.6 then
				stickArmed = false
				picker.cycle(if x < 0 then -1 else 1)
			end
			return Enum.ContextActionResult.Sink
		end
		if state == Enum.UserInputState.Begin then
			local left = k == Enum.KeyCode.Left or k == Enum.KeyCode.DPadLeft or k == Enum.KeyCode.ButtonL1
			picker.cycle(if left then -1 else 1)
		end
		return Enum.ContextActionResult.Sink
	end

	-- Options du pick : payload.options (ids en stock de la vitrine) ; à défaut, les produits de la station.
	local function pickOptions(payload: any): { string }
		local out: { string } = {}
		if type(payload.options) == "table" then
			for _, id in payload.options do
				if type(id) == "string" and Products.Get(id) then
					table.insert(out, id)
				end
			end
			return out
		end
		for _, p in Products.List do
			if (p :: any).display == payload.station then
				table.insert(out, p.id)
			end
		end
		return out
	end

	local function cancel()
		finish(nil)
	end

	Theme.onClick(primaryBtn, stop)
	Theme.onClick(cancelBtn, cancel)

	local function onStopAction(_: string, state: Enum.UserInputState, _: InputObject): Enum.ContextActionResult
		if state == Enum.UserInputState.Begin then
			stop()
		end
		return Enum.ContextActionResult.Sink
	end
	local function onCancelAction(_: string, state: Enum.UserInputState, _: InputObject): Enum.ContextActionResult
		if state == Enum.UserInputState.Begin then
			cancel()
		end
		return Enum.ContextActionResult.Sink
	end

	-- Zone cliquable qui arrête aussi le mini-jeu.
	local function clickArea(height: number): TextButton
		local area: TextButton = Theme.make("TextButton", {
			Name = "Area",
			Text = "",
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, height),
			Selectable = false,
			Parent = stage,
		})
		area.Activated:Connect(stop)
		return area
	end

	-- Rayon du cadran : conteneur carré centré sur le pivot, tourné de `angle` degrés.
	local function ray(dial: Frame, angle: number, color: Color3, width: number, from: number, to: number, z: number)
		local holder: Frame = Theme.make("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 1),
			SizeConstraint = Enum.SizeConstraint.RelativeYY,
			Size = UDim2.fromScale(2, 2),
			BackgroundTransparency = 1,
			Rotation = angle,
			ZIndex = z,
			Parent = dial,
		})
		-- `from`/`to` : fractions du rayon (0 = pivot, 1 = bord)
		Theme.make("Frame", {
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromScale(0.5, 0.5 - to / 2),
			Size = UDim2.new(0, width, (to - from) / 2, 0),
			BackgroundColor3 = color,
			BorderSizePixel = 0,
			ZIndex = z,
			Parent = holder,
		})
		return holder
	end

	local function buildSlice(): (Instance, (number) -> ())
		local area = clickArea(64)
		local bar: Frame = Theme.make("Frame", {
			Name = "Gauge",
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.fromScale(0, 0.5),
			Size = UDim2.new(1, 0, 0, 40),
			BackgroundColor3 = C.CardHi,
			Parent = area,
		})
		Theme.corner(bar, 8)
		local zone: Frame = Theme.make("Frame", {
			Name = "Target",
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromScale(0.5, 0),
			Size = UDim2.fromScale(targetWidth, 1),
			BackgroundColor3 = C.Anis,
			Parent = bar,
		})
		Theme.corner(zone, 6)
		local cursor: Frame = Theme.make("Frame", {
			Name = "Cursor",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0, 0.5),
			Size = UDim2.new(0, 8, 1, 16),
			BackgroundColor3 = C.OffWhite,
			ZIndex = 3,
			Parent = bar,
		})
		Theme.corner(cursor, 4)
		Theme.stroke(cursor, C.Black, 2, 0)
		return area, function(p: number)
			cursor.Position = UDim2.fromScale(p, 0.5)
		end
	end

	local function buildWeigh(payload: any): (Instance, (number) -> ())
		local targetQty = Theme.num(payload.targetQty, 0)
		local unit = if type(payload.unit) == "string" then payload.unit else "kg"
		local area = clickArea(150)
		local dial: Frame = Theme.make("Frame", {
			Name = "Dial",
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromScale(0.5, 0),
			Size = UDim2.new(1, 0, 0, 118),
			BackgroundTransparency = 1,
			ClipsDescendants = true,
			Parent = area,
		})
		Theme.make("UIAspectRatioConstraint", { AspectRatio = 2, Parent = dial })
		local face: Frame = Theme.make("Frame", {
			Name = "Face",
			SizeConstraint = Enum.SizeConstraint.RelativeYY,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 1),
			Size = UDim2.fromScale(2, 2),
			BackgroundColor3 = C.OffWhite,
			ZIndex = 1,
			Parent = dial,
		})
		Theme.round(face)
		Theme.stroke(face, C.InoxDark, 4, 0)

		local function angleOf(fraction: number): number
			return -90 + 180 * math.clamp(fraction, 0, 1)
		end
		-- Graduations
		for i = 0, 10 do
			ray(dial, angleOf(i / 10), C.InoxDark, if i % 5 == 0 then 3 else 2, 0.84, 0.97, 2)
		end
		-- Zone de tolérance autour de la cible
		local targetFraction = if maxWeight > 0 then targetQty / maxWeight else 0.5
		local tol = tolerance
		local lo, hi = targetFraction * (1 - tol), targetFraction * (1 + tol)
		local steps = 8
		for i = 0, steps do
			ray(dial, angleOf(lo + (hi - lo) * i / steps), C.Anis, 4, 0.7, 0.97, 3)
		end
		ray(dial, angleOf(targetFraction), C.AnisDark, 5, 0.6, 1, 4)
		-- Aiguille
		local needle = ray(dial, angleOf(0), C.Danger, 4, 0, 0.92, 6)
		local hub: Frame = Theme.make("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 1),
			Size = UDim2.fromOffset(18, 18),
			BackgroundColor3 = C.Black,
			ZIndex = 7,
			Parent = dial,
		})
		Theme.round(hub)

		local readout = Theme.label({
			Name = "Readout",
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.fromScale(0.5, 1),
			Size = UDim2.new(1, 0, 0, 26),
			FontFace = Theme.Font.Heavy,
			TextSize = 20,
			RichText = true,
			TextXAlignment = Enum.TextXAlignment.Center,
			Parent = area,
		})
		local targetText = Format.Quantity(unit, targetQty)
		return area, function(p: number)
			needle.Rotation = angleOf(p)
			readout.Text = string.format(
				'<font color="%s">Cible %s</font>   ·   %s',
				Theme.hex(C.Anis),
				targetText,
				Format.Quantity(unit, math.floor(p * maxWeight + 0.5))
			)
		end
	end

	-- EMBALLER : 4 flèches à presser dans l'ordre ; chaque bonne flèche plie un rabat du papier.
	local ACTION_WRAP = "EpiMiniGameWrap"
	local ARROWS = { Enum.KeyCode.Left, Enum.KeyCode.Up, Enum.KeyCode.Right, Enum.KeyCode.Down }
	local ARROW_TEXT = { [Enum.KeyCode.Left] = "←", [Enum.KeyCode.Up] = "↑", [Enum.KeyCode.Right] = "→", [Enum.KeyCode.Down] = "↓" }
	local WASD = { [Enum.KeyCode.A] = Enum.KeyCode.Left, [Enum.KeyCode.Q] = Enum.KeyCode.Left, [Enum.KeyCode.W] = Enum.KeyCode.Up,
		[Enum.KeyCode.Z] = Enum.KeyCode.Up, [Enum.KeyCode.D] = Enum.KeyCode.Right, [Enum.KeyCode.S] = Enum.KeyCode.Down,
		[Enum.KeyCode.DPadLeft] = Enum.KeyCode.Left, [Enum.KeyCode.DPadUp] = Enum.KeyCode.Up,
		[Enum.KeyCode.DPadRight] = Enum.KeyCode.Right, [Enum.KeyCode.DPadDown] = Enum.KeyCode.Down }

	local function animationModule(): any
		local client = script.Parent and script.Parent.Parent
		local anim = client and client:FindFirstChild("Animation")
		if not anim then
			return nil
		end
		local ok, mod = pcall(require, anim :: any)
		return if ok then mod else nil
	end

	local function buildWrap(onDone: (number) -> ()): Instance
		local row: Frame = Theme.make("Frame", {
			Name = "Emballage",
			Size = UDim2.new(1, 0, 0, 90),
			BackgroundTransparency = 1,
			Parent = stage,
		})
		local layout = Instance.new("UIListLayout")
		layout.FillDirection = Enum.FillDirection.Horizontal
		layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
		layout.VerticalAlignment = Enum.VerticalAlignment.Center
		layout.Padding = UDim.new(0, 12)
		layout.Parent = row
		local seq: { Enum.KeyCode } = {}
		local cells: { TextButton } = {}
		for i = 1, 4 do
			seq[i] = ARROWS[math.random(1, #ARROWS)]
			local cell: TextButton = Theme.make("TextButton", {
				Name = "Fleche" .. i,
				Size = UDim2.fromOffset(70, 70),
				BackgroundColor3 = C.Black,
				Text = ARROW_TEXT[seq[i]],
				TextColor3 = C.OffWhite,
				TextScaled = true,
				AutoButtonColor = false,
				LayoutOrder = i,
				Parent = row,
			})
			Theme.corner(cell, 10)
			cells[i] = cell
		end
		local step, mistakes = 1, 0
		local function refresh()
			for i, cell in cells do
				cell.BackgroundColor3 = if i < step then C.Anis elseif i == step then C.Inox else C.Black
				cell.TextColor3 = if i == step then C.Black else C.OffWhite
			end
		end
		refresh()
		local function press(k: Enum.KeyCode)
			if step > 4 then
				return
			end
			if k == seq[step] then
				step += 1
				local anim = animationModule()
				if anim and anim.WrapFold then
					pcall(anim.WrapFold, (step - 1) / 4)
				end
				refresh()
				if step > 4 then
					onDone(math.max(0, 1 - mistakes * 0.25))
				end
			else
				mistakes += 1
				local cell = cells[step]
				cell.BackgroundColor3 = C.Danger
				task.delay(0.2, function()
					if cell.Parent then
						refresh()
					end
				end)
			end
		end
		for i, cell in cells do
			Theme.onClick(cell, function()
				press(seq[i]) -- tactile : toucher la case en surbrillance
			end)
		end
		local keys = { Enum.KeyCode.Left, Enum.KeyCode.Up, Enum.KeyCode.Right, Enum.KeyCode.Down }
		for k in WASD do
			table.insert(keys, k)
		end
		ContextActionService:BindActionAtPriority(ACTION_WRAP, function(_: string, state: Enum.UserInputState, input: InputObject)
			if state == Enum.UserInputState.Begin then
				press(WASD[input.KeyCode] or input.KeyCode)
			end
			return Enum.ContextActionResult.Sink
		end, false, Enum.ContextActionPriority.High.Value, table.unpack(keys))
		row.Destroying:Connect(function()
			ContextActionService:UnbindAction(ACTION_WRAP)
		end)
		return row
	end

	local function buildPay(payload: any): Instance
		local screen: Frame = Theme.make("Frame", {
			Name = "Terminal",
			Size = UDim2.new(1, 0, 0, 100),
			BackgroundColor3 = Color3.fromRGB(18, 22, 20),
			Parent = stage,
		})
		Theme.corner(screen, 10)
		Theme.stroke(screen, C.Inox, 3, 0)
		Theme.vlist(screen, 2, Enum.HorizontalAlignment.Center).VerticalAlignment = Enum.VerticalAlignment.Center
		Theme.label({
			Text = "Montant à encaisser",
			TextColor3 = C.Inox,
			TextSize = 15,
			TextXAlignment = Enum.TextXAlignment.Center,
			Size = UDim2.new(1, 0, 0, 20),
			LayoutOrder = 1,
			Parent = screen,
		})
		Theme.label({
			Text = Format.Money(Theme.num(payload.total, 0)),
			TextColor3 = C.Anis,
			FontFace = Theme.Font.Heavy,
			TextSize = 36,
			TextXAlignment = Enum.TextXAlignment.Center,
			Size = UDim2.new(1, 0, 0, 44),
			LayoutOrder = 2,
			Parent = screen,
		})
		return screen
	end

	local function start(payload: any)
		if type(payload) ~= "table" or type(payload.token) ~= "string" then
			return
		end
		local kind = payload.kind
		if kind ~= "slice" and kind ~= "weigh" and kind ~= "pay" and kind ~= "pick" and kind ~= "wrap" then
			return
		end
		-- Un nouveau mini-jeu remplace l'éventuel précédent (sans envoi : le serveur a émis un nouveau jeton).
		close()

		local cur: Session = { token = payload.token, kind = kind, payload = payload, finished = false }
		targetWidth = math.clamp(posNum(payload.targetWidth, cfg.SliceTargetWidth), 0.02, 0.9)
		tolerance = math.clamp(posNum(payload.tolerance, cfg.ScaleTolerance), 0, 0.9)
		session = cur
		position = 0
		feedback.Visible = false
		Theme.setEnabled(primaryBtn, true)
		Theme.setEnabled(cancelBtn, true)

		local productName = payload.productName
		if type(productName) ~= "string" and type(payload.productId) == "string" then
			local product = Products.Get(payload.productId)
			productName = if product then product.name else nil
		end
		local nameSuffix = if type(productName) == "string" then " — " .. productName else ""

		local stopHint, cancelHint = inputHint()
		local setPosition: ((number) -> ())? = nil
		local speed = 0

		-- Le pick n'a qu'un bouton Annuler (pleine largeur) ; les autres jeux ont Arrêter + Annuler.
		primaryBtn.Visible = kind ~= "pick" and kind ~= "wrap"
		card.Active = true -- un clic sur le bandeau ne doit pas choisir l'article caché derrière
		cancelBtn.Size = if kind == "pick" or kind == "wrap" then UDim2.new(1, 0, 1, 0) else UDim2.new(0.38, -4, 1, 0)
		-- Choix en vitrine sur écran bas (téléphone en paysage) : bandeau réduit au titre + Annuler,
		-- pour laisser voir les articles.
		instruction.Visible = not (kind == "pick" and gui.AbsoluteSize.Y > 0 and gui.AbsoluteSize.Y < 420)

		if kind == "pick" then
			title.Text = "Choisis : " .. (if type(productName) == "string" then productName else "l'article demandé")
			local last = UserInputService:GetLastInputType()
			if last.Name:find("Gamepad") then
				instruction.Text = "Croix ou stick gauche pour parcourir la vitrine, A pour prendre l'article (stick droit : faire défiler)."
			elseif last == Enum.UserInputType.Touch then
				instruction.Text = "Touche l'article dans la vitrine (glisse le doigt pour faire défiler)."
			else
				instruction.Text = "Clique sur l'article dans la vitrine (ou ◀ ▶ puis Entrée)."
			end
			cancelHint = if last.Name:find("Gamepad") then " (B)" elseif last == Enum.UserInputType.Touch then "" else " (Échap)"
			local options = pickOptions(payload)
			picker.start(options, function(productId: string)
				if session == cur and not cur.finished and table.find(options, productId) then
					finish(productId)
				end
			end)
			-- Échap ouvre le menu Roblox : on annule le choix dans ce cas.
			menuConn = GuiService.MenuOpened:Connect(function()
				if session == cur and not cur.finished then
					finish(nil)
				end
			end)
			ContextActionService:BindActionAtPriority(
				ACTION_CYCLE,
				onCycleAction,
				false,
				Enum.ContextActionPriority.High.Value,
				Enum.KeyCode.Left,
				Enum.KeyCode.Right,
				Enum.KeyCode.DPadLeft,
				Enum.KeyCode.DPadRight,
				Enum.KeyCode.ButtonL1,
				Enum.KeyCode.ButtonR1,
				Enum.KeyCode.Thumbstick1
			)
			stickArmed = true
		elseif kind == "wrap" then
			title.Text = "Emballer" .. nameSuffix
			local mode = Theme.inputMode()
			instruction.Text = if mode == "gamepad"
				then "Appuie sur la croix directionnelle dans l'ordre des flèches pour plier le papier."
				elseif mode == "touch" then "Touche les flèches dans l'ordre (case en surbrillance) pour plier le papier."
				else "Appuie sur les flèches dans l'ordre pour plier le papier (← ↑ → ↓ ou ZQSD)."
			stageContent = buildWrap(function(score: number)
				if session == cur and not cur.finished then
					finish(math.floor(score * 1000 + 0.5) / 1000)
				end
			end)
		elseif kind == "slice" then
			title.Text = "Trancheuse" .. nameSuffix
			instruction.Text = "Arrête le curseur dans la zone verte."
			primaryBtn.Text = "Arrêter" .. stopHint
			local content, setter = buildSlice()
			stageContent, setPosition = content, setter
			speed = posNum(payload.speed, cfg.SliceCursorSpeed)
		elseif kind == "weigh" then
			local unit = if type(payload.unit) == "string" then payload.unit else "kg"
			maxWeight = cfg.ScaleMaxFactor * Theme.num(payload.targetQty, 0)
			title.Text = "Balance" .. nameSuffix
			instruction.Text = "Arrête l'aiguille sur " .. Format.Quantity(unit, Theme.num(payload.targetQty, 0)) .. "."
			primaryBtn.Text = "Arrêter" .. stopHint
			local content, setter = buildWeigh(payload)
			stageContent, setPosition = content, setter
			speed = posNum(payload.speed, cfg.ScaleSpeed)
		else
			title.Text = "Terminal de paiement"
			instruction.Text = "Valide le paiement sur le TPE."
			primaryBtn.Text = "Valider le paiement" .. (if stopHint == " (Espace)" then " (Entrée)" else stopHint)
			stageContent = buildPay(payload)
		end
		cancelBtn.Text = "Annuler" .. cancelHint
		card.Visible = true
		blocker.Visible = kind ~= "pick"

		ContextActionService:BindActionAtPriority(
			ACTION_STOP,
			onStopAction,
			false,
			Enum.ContextActionPriority.High.Value,
			Enum.KeyCode.Space,
			Enum.KeyCode.Return,
			Enum.KeyCode.ButtonA
		)
		ContextActionService:BindActionAtPriority(
			ACTION_CANCEL,
			onCancelAction,
			false,
			Enum.ContextActionPriority.High.Value,
			Enum.KeyCode.ButtonB,
			Enum.KeyCode.Escape
		)

		local setter = setPosition
		if setter then
			setter(0)
			local elapsed = 0
			renderConn = RunService.RenderStepped:Connect(function(dt: number)
				elapsed += dt
				position = triangle(elapsed * speed)
				setter(position)
			end)
		end
	end

	return {
		start = start,
		close = close,
		-- La commande a disparu (client parti…) : le jeton n'a plus d'objet, on ferme sans envoyer.
		onOrderCleared = function()
			if session then
				close()
			end
		end,
		isOpen = function(): boolean
			return session ~= nil
		end,
	}
end

return MiniGames
