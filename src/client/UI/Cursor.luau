--!strict
-- Souris et viseur en première personne (V1.1).
-- Fenêtre ouverte (tablette, mini-jeu, rapport, faillite) : souris libérée (bouton Modal visible)
-- et curseur système affiché ; viseur masqué.
-- Aucune fenêtre ouverte en LockFirstPerson : curseur système masqué, viseur (point) au centre réel de l'écran.
-- Hors première personne : curseur système normal, pas de viseur.
-- Purement événementiel : aucun travail par frame.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Theme = require(script.Parent.Theme)
local C = Theme.Colors

export type Cursor = {
	-- Ajoute une source « fenêtre ouverte » : `isOpen()` est relue à chaque déclenchement de `changed`.
	track: (changed: RBXScriptSignal, isOpen: () -> boolean) -> (),
	refresh: () -> (),
	anyOpen: () -> boolean,
}

local Cursor = {}

function Cursor.new(playerGui: Instance): Cursor
	local player = Players.LocalPlayer

	local old = playerGui:FindFirstChild("EpiCursor")
	if old then
		old:Destroy()
	end
	-- ScreenInsets None : le centre de ce ScreenGui est le vrai centre de l'écran (barre du haut incluse).
	local gui: ScreenGui = Theme.make("ScreenGui", {
		Name = "EpiCursor",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ScreenInsets = Enum.ScreenInsets.None,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 4, -- sous le HUD et les fenêtres
		Parent = playerGui,
	})

	-- Viseur : point blanc cassé cerclé de noir, lisible sur tout fond, n'intercepte aucune entrée.
	local crosshair: Frame = Theme.make("Frame", {
		Name = "Crosshair",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(6, 6),
		BackgroundColor3 = C.OffWhite,
		BackgroundTransparency = 0.1,
		BorderSizePixel = 0,
		Active = false,
		Visible = false,
		Parent = gui,
	})
	Theme.round(crosshair)
	Theme.stroke(crosshair, C.Black, 1.5, 0.35)

	-- Bouton Modal invisible : tant qu'il est visible, le moteur libère la souris malgré LockFirstPerson.
	local modal: TextButton = Theme.make("TextButton", {
		Name = "MouseRelease",
		Text = "",
		Modal = true,
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Selectable = false,
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.fromOffset(1, 1),
		Visible = false,
		Parent = gui,
	})

	local sources: { () -> boolean } = {}
	local lastIcon: boolean? = nil

	local function anyOpen(): boolean
		for _, isOpen in sources do
			if isOpen() then
				return true
			end
		end
		return false
	end

	-- Les scripts caméra de Roblox remettent MouseBehavior = LockCenter à chaque frame en première personne,
	-- et le bouton Modal ne suffit pas toujours : tant que la souris doit être libre, on la relâche
	-- juste APRÈS la caméra, à chaque frame.
	local RunService = game:GetService("RunService")
	local releaseBound = false
	local function setRelease(on: boolean)
		if on and not releaseBound then
			releaseBound = true
			RunService:BindToRenderStep("EpiMouseRelease", Enum.RenderPriority.Camera.Value + 1, function()
				if UserInputService.MouseBehavior ~= Enum.MouseBehavior.Default then
					UserInputService.MouseBehavior = Enum.MouseBehavior.Default
				end
			end)
		elseif not on and releaseBound then
			releaseBound = false
			RunService:UnbindFromRenderStep("EpiMouseRelease")
		end
	end

	local function refresh()
		local open = anyOpen()
		local firstPerson = player.CameraMode == Enum.CameraMode.LockFirstPerson
		setRelease(open and firstPerson)
		modal.Visible = open
		crosshair.Visible = firstPerson and not open
		-- Curseur système : masqué seulement en première personne sans fenêtre (le viseur le remplace).
		local icon = open or not firstPerson
		if icon ~= lastIcon or UserInputService.MouseIconEnabled ~= icon then
			lastIcon = icon
			UserInputService.MouseIconEnabled = icon
		end
	end

	local function track(changed: RBXScriptSignal, isOpen: () -> boolean)
		table.insert(sources, isOpen)
		changed:Connect(refresh)
		refresh()
	end

	-- Menu Échap de Roblox : on rend aussi le curseur pendant qu'il est ouvert.
	local menuOpen = false
	table.insert(sources, function()
		return menuOpen
	end)
	GuiService.MenuOpened:Connect(function()
		menuOpen = true
		refresh()
	end)
	GuiService.MenuClosed:Connect(function()
		menuOpen = false
		refresh()
	end)

	player:GetPropertyChangedSignal("CameraMode"):Connect(refresh)
	player.CharacterAdded:Connect(function()
		task.defer(refresh)
	end)
	refresh()

	return {
		track = track,
		refresh = refresh,
		anyOpen = anyOpen,
	}
end

return Cursor
