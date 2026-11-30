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
-- Écran étroit (téléphone en portrait) : le panneau de commande et la colonne d'actions se partagent
-- la largeur, donc le panneau s'arrête au-dessus de la colonne (sa liste de lignes défile).
local function placeUnderHud()
	local y = hud.topColumn.AbsoluteSize.Y + 16
	orderPanel.setTopOffset(y)
	toasts.setTopOffset(y)
	local width = hudGui.AbsoluteSize.X
	local reserve = 0
	if width > 0 and width < 600 then
		local actionsTop = hud.actions.AbsolutePosition.Y - hudGui.AbsolutePosition.Y
		reserve = math.max(hudGui.AbsoluteSize.Y - actionsTop + 8, 0)
	end
	orderPanel.setBottomReserve(reserve)
end
hud.topColumn:GetPropertyChangedSignal("AbsoluteSize"):Connect(placeUnderHud)
hud.actions:GetPropertyChangedSignal("AbsolutePosition"):Connect(placeUnderHud)
hudGui:GetPropertyChangedSignal("AbsoluteSize"):Connect(placeUnderHud)
placeUnderHud()

-- Invites E affichées (ProximityPrompt) : à la manette, X et Y servent aussi à les déclencher.
-- Nos raccourcis manette laissent la priorité à une invite visible qui utilise la même touche.
local ProximityPromptService = game:GetService("ProximityPromptService")
local shownPrompts: { [ProximityPrompt]: boolean } = {}
ProximityPromptService.PromptShown:Connect(function(prompt: ProximityPrompt)
	shownPrompts[prompt] = true
end)
ProximityPromptService.PromptHidden:Connect(function(prompt: ProximityPrompt)
	shownPrompts[prompt] = nil
end)
local function promptUsesKey(key: Enum.KeyCode): boolean
	for prompt in shownPrompts do
		if not prompt.Parent or not prompt.Enabled then
			shownPrompts[prompt] = nil
		elseif prompt.GamepadKeyCode == key then
			return true
		end
	end
	return false
end

-- Une vraie fenêtre est ouverte (tablette, rapport, mini-jeu, menu) ; la souris libérée par M n'en est pas une.
local function windowOpen(): boolean
	return menu.isOpen() or tablet.isOpen() or reports.isOpen() or miniGames.isOpen()
end

-- Raccourci Tablette : T au clavier, Y à la manette (sauf si une invite Y est affichée, ex. le tonneau).
ContextActionService:BindAction("EpiToggleTablet", function(_: string, inputState: Enum.UserInputState, input: InputObject)
	if inputState ~= Enum.UserInputState.Begin or menu.isOpen() then
		return Enum.ContextActionResult.Pass
	end
	if input.KeyCode == Enum.KeyCode.ButtonY and not tablet.isOpen() and promptUsesKey(Enum.KeyCode.ButtonY) then
		return Enum.ContextActionResult.Pass
	end
	if not tablet.isOpen() and (reports.isOpen() or miniGames.isOpen()) then
		return Enum.ContextActionResult.Pass
	end
	tablet.toggle()
	return Enum.ContextActionResult.Sink
end, false, Enum.KeyCode.T, Enum.KeyCode.ButtonY)

-- Première personne : la souris est verrouillée, donc les boutons du HUD ont aussi des touches.
-- Clavier : O = ouvrir (ou rouvrir après la pause de midi), N = journée suivante, B = voir le bilan.
-- Manette : X = action principale (ouvrir / rouvrir / journée suivante), croix ↓ = voir le bilan.
-- Tactile : boutons de la barre d'actions du HUD (en bas à droite).
local function phase(): string
	return if type(state) == "table" and type(state.phase) == "string" then state.phase else ""
end
local function mainAction(): boolean
	if windowOpen() then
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
	-- Une invite E affichée près d'un poste ou d'un client garde la touche X.
	if inputState == Enum.UserInputState.Begin and not promptUsesKey(Enum.KeyCode.ButtonX) and mainAction() then
		return Enum.ContextActionResult.Sink
	end
	return Enum.ContextActionResult.Pass
end, false, Enum.KeyCode.ButtonX)
ContextActionService:BindAction("EpiHudReport", function(_: string, inputState: Enum.UserInputState, _: InputObject)
	if inputState == Enum.UserInputState.Begin and phase() == "Bilan" and not windowOpen() then
		reports.openDay()
		return Enum.ContextActionResult.Sink
	end
	return Enum.ContextActionResult.Pass
end, false, Enum.KeyCode.B, Enum.KeyCode.DPadDown)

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
local lastOrder: any = nil -- dernier OrderUpdated reçu (réaffiché à la fin du choix en vitrine)
local function setPicking(on: boolean)
	local was = picking
	picking = on
	local p = hudGui:FindFirstChild("OrderPanel")
	if p and p:IsA("GuiObject") then
		p.Visible = not on
	end
	if was and not on then
		orderPanel.update(lastOrder) -- les mises à jour reçues pendant le choix étaient ignorées
	end
end
-- Choix annulé (bouton Annuler, Échap, B) : le serveur n'envoie pas d'ActionPlayed « pick ».
-- Sans ceci, « picking » restait vrai : invites E désactivées et panneau de commande masqué
-- jusqu'à la fin de la commande (partie bloquée).
if miniGameCard then
	local card: GuiObject = miniGameCard
	card:GetPropertyChangedSignal("Visible"):Connect(function()
		if not card.Visible and picking then
			setPicking(false)
		end
	end)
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
	lastOrder = order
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

-- Pendant une action (mini-jeu ou choix en vitrine), les invites E des autres postes sont masquées :
-- on ne peut pas commencer une autre tâche avant d'avoir fini ou annulé (le serveur le refuse aussi).
game:GetService("RunService").Heartbeat:Connect(function()
	-- « picking » change à plusieurs endroits : contrôle léger à chaque image.
	local want = not (picking or (miniGameCard ~= nil and (miniGameCard :: GuiObject).Visible))
	if ProximityPromptService.Enabled ~= want then
		ProximityPromptService.Enabled = want
	end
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
		-- L'inspection tombe souvent pendant le service : on attend la fin du mini-jeu / du choix en
		-- vitrine pour ne pas recouvrir la carte du mini-jeu (ni bloquer ses boutons).
		task.spawn(function()
			local waited = 0
			while (miniGames.isOpen() or picking) and waited < 120 do
				waited += task.wait(0.25)
			end
			reports.pushInspection(data)
		end)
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

-- Bruitages (src/client/Audio.luau ; sons sans id ignorés).
local audioOk, audioErr = pcall(function()
	(require(script:WaitForChild("Audio") :: ModuleScript) :: any).Start()
end)
if not audioOk then
	warn("[Client] Échec du démarrage du module Audio : " .. tostring(audioErr))
end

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
