--!strict
-- Menu principal : affiché à l'arrivée dans le jeu, avant d'entrer dans la boutique.
-- Fond : plan de caméra lent sur la façade de L'Epi Se Rit. Le joueur est figé tant que le menu est ouvert.
-- Boutons : Jouer (Entrée / A), Comment jouer, Paramètres (balancement de la caméra).

local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Theme = require(script.Parent.Theme)
local Format = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Format") :: ModuleScript)
local C = Theme.Colors

export type Options = {
	onPlay: () -> (),
	onWalkBob: ((boolean) -> ())?,
}

export type Menu = {
	gui: ScreenGui,
	isOpen: () -> boolean,
	changed: RBXScriptSignal,
	setState: (any) -> (),
}

local MainMenu = {}

local CAM_RENDER = "EpiMenuCamera"
local ACTION_PLAY = "EpiMenuPlay"
-- Plan de la façade (vu depuis l'allée de la halle)
local CAM_FROM = Vector3.new(36, 8.5, -3)
local CAM_TO = Vector3.new(26, 5.2, -22)

function MainMenu.new(playerGui: Instance, options: Options): Menu
	local player = Players.LocalPlayer
	local open = true
	local changedEvent = Instance.new("BindableEvent")

	local gui: ScreenGui = Theme.make("ScreenGui", {
		Name = "EpiMenu",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 100,
		Parent = playerGui,
	})

	-- Voile sombre à gauche pour la lisibilité
	local shade: Frame = Theme.make("Frame", {
		Name = "Voile",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		Parent = gui,
	})
	local grad = Instance.new("UIGradient")
	grad.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.05),
		NumberSequenceKeypoint.new(0.45, 0.35),
		NumberSequenceKeypoint.new(1, 1),
	})
	grad.Parent = shade

	local panel: Frame = Theme.make("Frame", {
		Name = "Panneau",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 48, 0.5, 0),
		Size = UDim2.new(0.34, 0, 0.78, 0),
		BackgroundTransparency = 1,
		Parent = gui,
	})
	local sc = Instance.new("UISizeConstraint")
	sc.MinSize = Vector2.new(300, 360)
	sc.MaxSize = Vector2.new(460, 620)
	sc.Parent = panel
	Theme.vlist(panel, 12, Enum.HorizontalAlignment.Left)

	Theme.label({
		Text = "L'Epi Se Rit",
		TextColor3 = C.Anis,
		FontFace = Theme.Font.Heavy,
		TextSize = 54,
		Size = UDim2.new(1, 0, 0, 64),
		LayoutOrder = 1,
		Parent = panel,
	})
	Theme.label({
		Text = "Épicerie italienne · Halle du marché",
		TextColor3 = C.OffWhite,
		TextSize = 18,
		Size = UDim2.new(1, 0, 0, 24),
		LayoutOrder = 2,
		Parent = panel,
	})
	local info = Theme.label({
		Text = "Chargement de ta boutique…",
		TextColor3 = C.Inox,
		TextSize = 16,
		Size = UDim2.new(1, 0, 0, 22),
		LayoutOrder = 3,
		Parent = panel,
	})
	Theme.make("Frame", { Size = UDim2.new(1, 0, 0, 10), BackgroundTransparency = 1, LayoutOrder = 4, Parent = panel })

	local playBtn = Theme.button("Jouer", "primary", { Name = "Jouer", Size = UDim2.new(1, 0, 0, 56), LayoutOrder = 5, Parent = panel })
	local helpBtn = Theme.button("Comment jouer", "secondary", { Name = "Aide", Size = UDim2.new(1, 0, 0, 46), LayoutOrder = 6, Parent = panel })
	local settingsBtn = Theme.button("Paramètres", "secondary", { Name = "Parametres", Size = UDim2.new(1, 0, 0, 46), LayoutOrder = 7, Parent = panel })

	-- Panneau d'information à droite (aide ou paramètres)
	local side: Frame = Theme.make("Frame", {
		Name = "Detail",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -48, 0.5, 0),
		Size = UDim2.new(0.4, 0, 0.7, 0),
		BackgroundColor3 = C.Black,
		BackgroundTransparency = 0.08,
		Visible = false,
		Parent = gui,
	})
	Theme.corner(side, 14)
	Theme.padding(side, 18, 20, 18, 20)
	Theme.vlist(side, 10, Enum.HorizontalAlignment.Left)
	local sideTitle = Theme.label({ Text = "", TextColor3 = C.Anis, FontFace = Theme.Font.Heavy, TextSize = 26, Size = UDim2.new(1, 0, 0, 32), LayoutOrder = 1, Parent = side })
	local sideBody = Theme.label({
		Text = "",
		TextColor3 = C.OffWhite,
		TextSize = 16,
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		Size = UDim2.new(1, 0, 1, -100),
		LayoutOrder = 2,
		Parent = side,
	})
	local bobBtn = Theme.button("", "secondary", { Name = "Balancement", Size = UDim2.new(1, 0, 0, 44), LayoutOrder = 3, Visible = false, Parent = side })

	local HELP = table.concat({
		"Tu es le patron de L'Epi Se Rit. Sers les clients vite et bien pour gagner de l'argent et de la réputation, puis paie tes employés et ton loyer en fin de mois.",
		"",
		"• O : ouvrir la boutique (et rouvrir après la pause de midi)",
		"• E : prendre une commande, utiliser un poste",
		"• Clique sur le bon article dans la vitrine (souris contre le bord pour faire défiler)",
		"• Espace / Entrée : arrêter la trancheuse ou la balance",
		"• Flèches ou ZQSD : emballer à la planche",
		"• Pose chaque article sur la planche, prends un sac, remplis-le et pose-le au TPE",
		"• T : tablette (stock, commandes, prix, comptes)",
		"• M : afficher la souris · F : déplacer le tonneau",
	}, "\n")

	local bobOn = true
	local function refreshBob()
		bobBtn.Text = "Balancement de la caméra : " .. (if bobOn then "Oui" else "Non")
	end
	refreshBob()

	local function showSide(kind: string?)
		if kind == nil or (side.Visible and sideTitle.Text == (if kind == "help" then "Comment jouer" else "Paramètres")) then
			side.Visible = false
			return
		end
		side.Visible = true
		if kind == "help" then
			sideTitle.Text = "Comment jouer"
			sideBody.Text = HELP
			bobBtn.Visible = false
		else
			sideTitle.Text = "Paramètres"
			sideBody.Text = "Réglages enregistrés pour cette session."
			sideBody.Size = UDim2.new(1, 0, 0, 30)
			bobBtn.Visible = true
		end
		if kind == "help" then
			sideBody.Size = UDim2.new(1, 0, 1, -50)
		end
	end

	-- Caméra de fond : lent travelling devant la façade
	local cam = workspace.CurrentCamera
	local t0 = os.clock()
	RunService:BindToRenderStep(CAM_RENDER, Enum.RenderPriority.Camera.Value + 5, function()
		if not open then
			return
		end
		local c = workspace.CurrentCamera
		if not c then
			return
		end
		c.CameraType = Enum.CameraType.Scriptable
		local t = os.clock() - t0
		local sway = Vector3.new(math.sin(t * 0.12) * 4, math.sin(t * 0.09) * 0.4, 0)
		c.CFrame = CFrame.lookAt(CAM_FROM + sway, CAM_TO)
	end)
	local _ = cam

	local function close()
		if not open then
			return
		end
		open = false
		RunService:UnbindFromRenderStep(CAM_RENDER)
		ContextActionService:UnbindAction(ACTION_PLAY)
		local c = workspace.CurrentCamera
		if c then
			c.CameraType = Enum.CameraType.Custom
			local char = player.Character
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if hum then
				c.CameraSubject = hum
			end
		end
		Theme.unfocus(gui)
		local fade = TweenService:Create(shade, TweenInfo.new(0.35), { BackgroundTransparency = 1 })
		fade:Play()
		panel.Visible = false
		side.Visible = false
		task.delay(0.36, function()
			gui.Enabled = false
		end)
		changedEvent:Fire(false)
		options.onPlay()
	end

	Theme.onClick(playBtn, close)
	Theme.onClick(helpBtn, function()
		showSide("help")
	end)
	Theme.onClick(settingsBtn, function()
		showSide("settings")
	end)
	Theme.onClick(bobBtn, function()
		bobOn = not bobOn
		refreshBob()
		if options.onWalkBob then
			options.onWalkBob(bobOn)
		end
	end)
	ContextActionService:BindActionAtPriority(ACTION_PLAY, function(_: string, inputState: Enum.UserInputState, _: InputObject)
		if inputState == Enum.UserInputState.Begin and open then
			close()
			return Enum.ContextActionResult.Sink
		end
		return Enum.ContextActionResult.Pass
	end, false, Enum.ContextActionPriority.High.Value, Enum.KeyCode.Return, Enum.KeyCode.ButtonA)
	-- Focus manette sur « Jouer » : seulement avec une manette, et une fois le bouton affiché
	-- (le faire tout de suite, sans manette, provoquait « Setting GuiService.SelectedObject to invalid GuiObject »).
	Theme.focus(playBtn)
	local UserInputService = game:GetService("UserInputService")
	local playKey = ""
	local playWord = "Jouer"
	local function refreshPlayText()
		local mode = Theme.inputMode()
		playKey = if mode == "gamepad" then " (A)" elseif mode == "touch" then "" else " (Entrée)"
		playBtn.Text = playWord .. playKey
	end
	refreshPlayText()
	local inputConn: RBXScriptConnection
	inputConn = UserInputService.LastInputTypeChanged:Connect(function()
		if not open then
			inputConn:Disconnect()
			return
		end
		refreshPlayText()
		if Theme.inputMode() == "gamepad" and GuiService.SelectedObject == nil then
			Theme.focus(playBtn)
		end
	end)

	local function setState(s: any)
		if type(s) ~= "table" then
			return
		end
		local day = Theme.num(s.day, 1)
		local weekday = if type(s.weekdayName) == "string" then s.weekdayName .. " · " else ""
		local money = Format.Money(Theme.num(s.money, 0))
		info.Text = string.format("%sJour %d · %s · Réputation %d", weekday, day, money, math.floor(Theme.num(s.reputation, 0) + 0.5))
		playWord = if day > 1 then "Reprendre" else "Jouer"
		refreshPlayText()
	end

	return {
		gui = gui,
		isOpen = function()
			return open
		end,
		changed = changedEvent.Event,
		setState = setState,
	}
end

return MainMenu
