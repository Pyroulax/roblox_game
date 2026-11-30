--!strict
-- Client de L'Epi Se Rit (V1.5) : construit l'interface et la relie au contrat réseau (src/shared/Net.luau).
-- Le client affiche l'état reçu du serveur et envoie des demandes ; il ne décide jamais d'un résultat.

local ContextActionService = game:GetService("ContextActionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net") :: ModuleScript)

local UI = script:WaitForChild("UI")
local Theme = require(UI:WaitForChild("Theme") :: ModuleScript)
local Toasts = require(UI:WaitForChild("Toasts") :: ModuleScript)
local Hud = require(UI:WaitForChild("Hud") :: ModuleScript)
local OrderPanel = require(UI:WaitForChild("OrderPanel") :: ModuleScript)
local MiniGames = require(UI:WaitForChild("MiniGames") :: ModuleScript)
local Tablet = require(UI:WaitForChild("Tablet") :: ModuleScript)
local Reports = require(UI:WaitForChild("Reports") :: ModuleScript)
local Cursor = require(UI:WaitForChild("Cursor") :: ModuleScript)

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

-- ScreenGuis (ordre d'affichage croissant)
local hudGui = Theme.screenGui("EpiHud", 5, playerGui)
local tabletGui = Theme.screenGui("EpiTablet", 10, playerGui)
local reportsGui = Theme.screenGui("EpiReports", 15, playerGui)
local miniGameGui = Theme.screenGui("EpiMiniGame", 20, playerGui)
local toastsGui = Theme.screenGui("EpiToasts", 30, playerGui)

local miniGameResult = Net.Event("MiniGameResult")

local state: { [string]: any }? = nil

local toasts = Toasts.new(toastsGui)

-- Appelle une RemoteFunction du contrat ; renvoie (ok, message) et affiche le message en toast.
local function request(name: string, ...: any): (boolean, string)
	local remote = Net.Func(name)
	local called, ok, message = pcall(remote.InvokeServer, remote, ...)
	if not called then
		toasts.show("Le serveur ne répond pas. Réessaie.", "error")
		return false, ""
	end
	local success = ok == true
	local text = if type(message) == "string" then message else ""
	if text ~= "" then
		toasts.show(text, if success then "success" else "error")
	end
	return success, text
end

-- Appelle une RemoteFunction et renvoie sa réponse brute (ok, données) sans toast automatique
-- (ex. GetPaperwork renvoie une table de questions). Le toast d'erreur est affiché si le message est un texte.
local function invoke(name: string, ...: any): (boolean, any)
	local remote = Net.Func(name)
	local called, ok, data = pcall(remote.InvokeServer, remote, ...)
	if not called then
		toasts.show("Le serveur ne répond pas. Réessaie.", "error")
		return false, nil
	end
	if ok ~= true and type(data) == "string" and data ~= "" then
		toasts.show(data, "error")
	end
	return ok == true, data
end

local ctx = {
	request = request,
	invoke = invoke,
	toast = toasts.show,
	getState = function()
		return state
	end,
	sendMiniGameResult = function(token: string, value: any)
		if value == nil then
			miniGameResult:FireServer(token)
			-- Fenêtre fermée sans résultat : le module Animation libère le joueur et la caméra.
			local anim = script:FindFirstChild("Animation")
			if anim then
				pcall(function()
					(require(anim :: any) :: any).MiniGameClosed(nil)
				end)
			end
		else
			miniGameResult:FireServer(token, value)
		end
	end,
}

local tablet = Tablet.new(tabletGui, ctx)
local reports = Reports.new(reportsGui, ctx)
local miniGames = MiniGames.new(miniGameGui, ctx)
local orderPanel = OrderPanel.new(hudGui)
local hud = Hud.new(hudGui, ctx, {
	toggleTablet = tablet.toggle,
	openDayReport = reports.openDay,
})

-- Première personne : toute fenêtre ouverte libère et affiche la souris ; sinon viseur au centre.
local cursor = Cursor.new(playerGui)
cursor.track(tabletGui:GetPropertyChangedSignal("Enabled"), tablet.isOpen)
cursor.track(reportsGui:GetPropertyChangedSignal("Enabled"), function()
	return reportsGui.Enabled
end)
local miniGameCard = miniGameGui:FindFirstChild("MiniGame") :: GuiObject?
if miniGameCard then
	local card: GuiObject = miniGameCard
	cursor.track(card:GetPropertyChangedSignal("Visible"), function()
		return card.Visible
	end)
else
	warn("[Client] Carte des mini-jeux introuvable : la souris ne sera pas libérée pendant les mini-jeux.")
end

-- Menu principal : affiché à l'arrivée, avant d'entrer dans la boutique. HUD et notifications masqués,
-- personnage figé, caméra sur la façade ; « Jouer » (ou Entrée / A) rend la main.
local MainMenu = require(UI:WaitForChild("MainMenu") :: ModuleScript)
local savedMove: { walk: number, jump: number, height: number }? = nil
local function setFrozen(on: boolean)
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then
		return
	end
	if on then
		if not savedMove then
			savedMove = { walk = hum.WalkSpeed, jump = hum.JumpPower, height = hum.JumpHeight }
		end
		hum.WalkSpeed, hum.JumpPower, hum.JumpHeight = 0, 0, 0
	elseif savedMove then
		local s = savedMove :: { walk: number, jump: number, height: number }
		hum.WalkSpeed, hum.JumpPower, hum.JumpHeight = s.walk, s.jump, s.height
		savedMove = nil
	end
end
hudGui.Enabled = false
toastsGui.Enabled = false
local menu = MainMenu.new(playerGui, {
	onPlay = function()
		setFrozen(false)
		hudGui.Enabled = true
		toastsGui.Enabled = true
	end,
	onWalkBob = function(on: boolean)
		local anim = script:FindFirstChild("Animation")
		if anim then
			pcall(function()
				(require(anim :: any) :: any).SetWalkBob(on)
			end)
		end
	end,
})
cursor.track(menu.changed, menu.isOpen)
setFrozen(true)
player.CharacterAdded:Connect(function()
	if menu.isOpen() then
		savedMove = nil
		task.defer(setFrozen, true)
	end
end)

-- Le panneau de commande et les toasts se placent sous la colonne du HUD (dont la hauteur varie).
local function placeUnderHud()
	local y = hud.topColumn.AbsoluteSize.Y + 16
	orderPanel.setTopOffset(y)
	toasts.setTopOffset(y)
end
hud.topColumn:GetPropertyChangedSignal("AbsoluteSize"):Connect(placeUnderHud)
placeUnderHud()

-- Raccourci Tablette : T au clavier, Y à la manette.
ContextActionService:BindAction("EpiToggleTablet", function(_: string, inputState: Enum.UserInputState, _: InputObject)
	if inputState == Enum.UserInputState.Begin and not menu.isOpen() then
		tablet.toggle()
		return Enum.ContextActionResult.Sink
	end
	return Enum.ContextActionResult.Pass
end, false, Enum.KeyCode.T, Enum.KeyCode.ButtonY)

-- Première personne : la souris est verrouillée, donc les boutons du HUD ont aussi des touches.
-- O = ouvrir la boutique (ou rouvrir après la pause de midi), N = journée suivante, B = voir le bilan ; X à la manette = action principale.
local function phase(): string
	return if type(state) == "table" and type(state.phase) == "string" then state.phase else ""
end
local function mainAction(): boolean
	if cursor.anyOpen() then
		return false -- une fenêtre est ouverte : elle gère ses propres touches
	end
	local p = phase()
	if p == "Preparation" or p == "Pause" then
		ctx.request("StartDay") -- en pause : rouvre pour la plage de l'après-midi
		return true
	elseif p == "Bilan" then
		ctx.request("NextDay")
		return true
	end
	return false
end
ContextActionService:BindAction("EpiHudOpen", function(_: string, inputState: Enum.UserInputState, _: InputObject)
	if inputState == Enum.UserInputState.Begin and (phase() == "Preparation" or phase() == "Pause") and mainAction() then
		return Enum.ContextActionResult.Sink
	end
	return Enum.ContextActionResult.Pass
end, false, Enum.KeyCode.O)
ContextActionService:BindAction("EpiHudNext", function(_: string, inputState: Enum.UserInputState, _: InputObject)
	if inputState == Enum.UserInputState.Begin and phase() == "Bilan" and mainAction() then
		return Enum.ContextActionResult.Sink
	end
	return Enum.ContextActionResult.Pass
end, false, Enum.KeyCode.N)
ContextActionService:BindAction("EpiHudMain", function(_: string, inputState: Enum.UserInputState, _: InputObject)
	if inputState == Enum.UserInputState.Begin and mainAction() then
		return Enum.ContextActionResult.Sink
	end
	return Enum.ContextActionResult.Pass
end, false, Enum.KeyCode.ButtonX)
ContextActionService:BindAction("EpiHudReport", function(_: string, inputState: Enum.UserInputState, _: InputObject)
	if inputState == Enum.UserInputState.Begin and phase() == "Bilan" and not cursor.anyOpen() then
		reports.openDay()
		return Enum.ContextActionResult.Sink
	end
	return Enum.ContextActionResult.Pass
end, false, Enum.KeyCode.B)

-- Libérer la souris : M bascule, Alt gauche maintenu libère temporairement (pour cliquer sur le HUD).
local mouseToggled = false
local altHeld = false
local mouseFreeChanged = Instance.new("BindableEvent")
cursor.track(mouseFreeChanged.Event, function()
	return mouseToggled or altHeld
end)
ContextActionService:BindAction("EpiFreeMouse", function(_: string, inputState: Enum.UserInputState, input: InputObject)
	if input.KeyCode == Enum.KeyCode.M then
		if inputState == Enum.UserInputState.Begin then
			mouseToggled = not mouseToggled
			mouseFreeChanged:Fire()
		end
	elseif input.KeyCode == Enum.KeyCode.LeftAlt then
		altHeld = inputState == Enum.UserInputState.Begin
		mouseFreeChanged:Fire()
	end
	return Enum.ContextActionResult.Pass
end, false, Enum.KeyCode.M, Enum.KeyCode.LeftAlt)

-- État du commerce
local stateVersion = 0
local function applyState(s: any)
	if type(s) ~= "table" then
		return
	end
	state = s
	stateVersion += 1
	hud.update(s)
	menu.setState(s)
	tablet.onState(s)
	reports.onState(s)
end

Net.Event("StateChanged").OnClientEvent:Connect(applyState)
-- Pendant le choix en vitrine, le panneau de commande est masqué (il cachait les articles).
local picking = false
local function setPicking(on: boolean)
	picking = on
	local p = hudGui:FindFirstChild("OrderPanel")
	if p and p:IsA("GuiObject") then
		p.Visible = not on
	end
end
Net.Event("MiniGameStart").OnClientEvent:Connect(function(payload: any)
	setPicking(type(payload) == "table" and payload.kind == "pick")
end)
Net.Event("ActionPlayed").OnClientEvent:Connect(function(a: any)
	if picking and type(a) == "table" and a.action == "pick" then
		setPicking(false)
	end
end)
Net.Event("OrderUpdated").OnClientEvent:Connect(function(order: any)
	if type(order) ~= "table" then
		setPicking(false)
	end
	if picking then
		return
	end
	orderPanel.update(order)
	if type(order) ~= "table" then
		miniGames.onOrderCleared()
	end
end)
Net.Event("MiniGameStart").OnClientEvent:Connect(function(payload: any)
	miniGames.start(payload)
end)
Net.Event("Notify").OnClientEvent:Connect(function(text: any, kind: any)
	if type(text) == "string" then
		toasts.show(text, if type(kind) == "string" then kind else "info")
	end
end)
Net.Event("DayReport").OnClientEvent:Connect(function(data: any)
	reports.pushDay(data)
end)
Net.Event("MonthReport").OnClientEvent:Connect(function(data: any)
	reports.pushMonth(data)
end)
Net.Event("GameOver").OnClientEvent:Connect(function(data: any)
	reports.pushGameOver(data)
end)

-- V1.5 : avis client (toast étoilé) et rapport d'inspection (fenêtre). Connectés à part pour ne jamais
-- bloquer le démarrage si un serveur plus ancien n'a pas encore créé ces remotes.
task.spawn(function()
	Net.Event("CustomerReview").OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		local stars = math.clamp(math.floor(Theme.num(data.stars, 0) + 0.5), 0, 5)
		local who = if type(data.name) == "string" and data.name ~= "" then data.name else "Un client"
		local comment = if type(data.comment) == "string" and data.comment ~= "" then " : « " .. data.comment .. " »" else ""
		toasts.show(
			string.format("%s  %s%s", Theme.stars(stars), who, comment),
			if stars >= 4 then "success" elseif stars <= 2 then "warning" else "info"
		)
	end)
end)
task.spawn(function()
	Net.Event("InspectionReport").OnClientEvent:Connect(function(data: any)
		reports.pushInspection(data)
	end)
end)

-- État initial : on ne l'applique que si aucun StateChanged plus récent n'est arrivé entre-temps.
task.spawn(function()
	local versionBefore = stateVersion
	local getState = Net.Func("GetState")
	local ok, snapshot = pcall(getState.InvokeServer, getState)
	if ok and stateVersion == versionBefore then
		applyState(snapshot)
	elseif not ok then
		toasts.show("Impossible de récupérer l'état de la boutique.", "error")
	end
end)

-- Caméra première personne et animations (src/client/Animation, ModuleScript facultatif).
do
	local Animation = script:FindFirstChild("Animation")
	if Animation then
		local ok, err = pcall(function()
			(require(Animation :: any) :: any).Start()
		end)
		if not ok then
			warn("[Client] Échec du démarrage du module Animation : " .. tostring(err))
		end
	end
	-- Le module a pu passer la caméra en LockFirstPerson : on réapplique souris et viseur.
	cursor.refresh()
end
