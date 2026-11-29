--!strict
-- Animations de service en première personne (client, joueur local uniquement).
-- Contrat : docs/specs/V1_1_ANIMATIONS.md §3 (ActionPlayed) et §4.
-- Écoute MiniGameStart / ActionPlayed / OrderUpdated / StateChanged ; n'envoie JAMAIS rien au serveur.
-- Point d'entrée : require(script.Animation).Start()
--
-- Modules : Slice (trancher), Weigh (peser), Take (prendre), Pay (encaisser), Greet (prise de
-- commande), Held (plateau des articles), Arms (bras IK + manches), Bob (balancement), Paper
-- (feuille pliable), Gestures (gestes communs), Stations (équipements), Util (outils, jobs).
-- Emplacements de jobs : slice, weigh, pay, deliver, greet, take_<productId>.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)

local Util = require(script.Util)
local Bob = require(script.Bob)
local Arms = require(script.Arms)
local Held = require(script.Held)
local Stations = require(script.Stations)
local Gestures = require(script.Gestures)
local Slice = require(script.Slice)
local Weigh = require(script.Weigh)
local Take = require(script.Take)
local Pay = require(script.Pay)
local Greet = require(script.Greet)

local Animation = {}

local player = Players.LocalPlayer

local SYNC_GRACE = 2.5 -- s : délai avant de recréer un article « terminé » non animé

local started = false
local currentPhase: string? = nil
local orderCustomer: string? = nil
local doneSince: { [string]: number } = {}

local function str(v: any): string?
	return if type(v) == "string" then v else nil
end

----------------------------------------------------------------------------------------------------
-- Événements
----------------------------------------------------------------------------------------------------

local function prepSlots(): { string }
	local list = { "slice", "weigh", "greet" }
	for _, p in Products.List do
		table.insert(list, "take_" .. p.id)
	end
	return list
end

local function cancelPreparation()
	for _, slot in prepSlots() do
		Util.cancel(slot)
	end
	local pay = Util.get("pay")
	if pay and pay.data.result == nil then
		Util.cancel("pay")
	end
end

local function resetAll()
	Util.cancelAll()
	Held.clear()
	Held.setTucked(false)
	Arms.clearLayer("action")
	Stations.showAllExemplars()
	table.clear(doneSince)
	orderCustomer = nil
end

local function onMiniGameStart(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local kind = payload.kind
	if kind == "slice" then
		Slice.start(payload)
	elseif kind == "weigh" then
		Weigh.start(payload)
	elseif kind == "pay" then
		Pay.start(payload)
	end
end

local function onActionPlayed(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local action = payload.action
	if action == "slice" then
		Slice.result(payload)
	elseif action == "weigh" then
		Weigh.result(payload)
	elseif action == "take" then
		Take.play(payload)
	elseif action == "pay" then
		Pay.result(payload)
	elseif action == "orderTaken" then
		Greet.play()
	end
	-- customerLeft : rien côté joueur (réactions du client gérées par le serveur).
end

local function busy(): boolean
	for _, slot in prepSlots() do
		if slot ~= "greet" and Util.get(slot) then
			return true
		end
	end
	return false
end

-- Synchronise les articles tenus avec la commande (filet de sécurité si une animation a été manquée).
local function onOrderUpdated(order: any)
	if type(order) ~= "table" then
		cancelPreparation()
		Held.clear()
		Held.setTucked(false)
		Stations.showAllExemplars()
		table.clear(doneSince)
		orderCustomer = nil
		return
	end
	local customer = str(order.customerName)
	if customer ~= orderCustomer then
		table.clear(doneSince)
		orderCustomer = customer
	end
	local inOrder: { [string]: boolean } = {}
	local items = if type(order.items) == "table" then order.items else {}
	local now = os.clock()
	for _, line in items do
		if type(line) ~= "table" then
			continue
		end
		local pid = str(line.productId)
		if not pid then
			continue
		end
		local id = pid :: string
		if line.failed == true then
			Held.remove(id)
			doneSince[id] = nil
			continue
		end
		inOrder[id] = true
		if line.done == true then
			doneSince[id] = doneSince[id] or now
			if not Held.has(id) and now - doneSince[id] > SYNC_GRACE and not busy() and not Util.get("pay") then
				local product = Products.Get(id)
				local v = if product and product.unit == "kg" then Util.packetVisual(id) else Util.productVisual(id)
				if v then
					Util.setCenter(v, Gestures.camCF(Vector3.new(0, -1.6, -1.6)))
					Held.add(id, v)
				end
			end
		end
	end
	if not Util.get("pay") then
		for _, id in Held.productIds() do
			if not inOrder[id] then
				Held.remove(id)
			end
		end
	end
end

local function onStateChanged(snapshot: any)
	if type(snapshot) ~= "table" then
		return
	end
	local phase = str(snapshot.phase)
	if phase and phase ~= currentPhase then
		currentPhase = phase
		if phase ~= "Ouvert" and phase ~= "Fermeture" then
			resetAll()
		end
	end
end

local function waitChild(parent: Instance, name: string): Instance
	local child = parent:FindFirstChild(name)
	while not child do
		parent.ChildAdded:Wait()
		child = parent:FindFirstChild(name)
	end
	return child
end

-- Connexion non bloquante à un RemoteEvent (aucune erreur si le remote n'existe pas encore).
local function onRemote(name: string, handler: (...any) -> ())
	task.spawn(function()
		local folder = waitChild(ReplicatedStorage, "Remotes")
		local remote = waitChild(folder, name)
		if not remote:IsA("RemoteEvent") then
			return
		end
		(remote :: RemoteEvent).OnClientEvent:Connect(function(...)
			local ok, err = pcall(handler, ...)
			if not ok then
				Util.debugWarn(name, err)
			end
		end)
	end)
end

local function onCharacter(char: Model)
	resetAll()
	player.CameraMode = Enum.CameraMode.LockFirstPerson
	task.spawn(function()
		local ok, err = pcall(Arms.attach, char)
		if not ok then
			Util.debugWarn("personnage", err)
		end
	end)
	local humanoid = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 10)
	if humanoid and humanoid:IsA("Humanoid") then
		humanoid.Died:Connect(resetAll)
	end
end

----------------------------------------------------------------------------------------------------
-- API
----------------------------------------------------------------------------------------------------

function Animation.Start()
	if started then
		return
	end
	started = true
	player.CameraMode = Enum.CameraMode.LockFirstPerson
	Bob.start()
	onRemote("MiniGameStart", onMiniGameStart)
	onRemote("ActionPlayed", onActionPlayed)
	onRemote("OrderUpdated", onOrderUpdated)
	onRemote("StateChanged", onStateChanged)
	player.CharacterAdded:Connect(function(char)
		task.spawn(onCharacter, char)
	end)
	if player.Character then
		task.spawn(onCharacter, player.Character)
	end
end

function Animation.IsStarted(): boolean
	return started
end

-- Balancement à la marche (caméra + mains), activé par défaut.
function Animation.SetWalkBob(enabled: boolean)
	Bob.setEnabled(enabled)
end

-- Bras procéduraux en première personne, activés par défaut.
function Animation.SetArmsEnabled(enabled: boolean)
	Arms.setEnabled(enabled)
end

-- Manches de tablier (couleur ou nil), appliquées au prochain personnage.
function Animation.SetSleeves(color: Color3?, cuff: Color3?)
	Arms.setSleeves(color, cuff)
end

-- Arrête et nettoie toutes les animations en cours (objets de la map remis à l'origine).
function Animation.StopAll()
	resetAll()
end

-- Rejoue localement un événement (tests en Studio uniquement ; purement visuel).
function Animation.Simulate(eventName: string, payload: any)
	if not game:GetService("RunService"):IsStudio() then
		return
	end
	if eventName == "MiniGameStart" then
		onMiniGameStart(payload)
	elseif eventName == "ActionPlayed" then
		onActionPlayed(payload)
	elseif eventName == "OrderUpdated" then
		onOrderUpdated(payload)
	end
end

return Animation
