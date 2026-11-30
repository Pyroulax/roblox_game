--!strict
-- Animations de service en première personne (client, joueur local uniquement).
-- Contrats : docs/specs/V1_1_ANIMATIONS.md (§3-4) et docs/specs/V1_3_SERVICE.md (§2-3, prioritaire).
-- Écoute MiniGameStart / ActionPlayed / OrderUpdated / StateChanged ; n'envoie JAMAIS rien au serveur.
-- Point d'entrée : require(script.Animation).Start()
--
-- Modules : Pick (choisir en vitrine + gros plan), Slice (trancher), Weigh (peser), Deposit (poser
-- sur la planche), Bag (sac : prendre, remplir, poser, remettre), Pay (encaisser), Greet (prise de
-- commande), Placement (placement/immobilisation aux postes, caméra), Held (une chose en main),
-- Board (planche de préparation), Arms (bras IK + manches + lumière), Bob (balancement), Paper
-- (feuille pliable), Gestures (gestes communs), Stations (équipements), Util (outils, jobs).
-- Emplacements de jobs : pick, slice, weigh, pay, deliver, greet, takeBag, placeBag,
-- deposit_<productId>, fillBag_<productId>.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Products = require(Shared:WaitForChild("Config"):WaitForChild("Products") :: ModuleScript)

local Util = require(script.Util)
local Bob = require(script.Bob)
local Arms = require(script.Arms)
local Held = require(script.Held)
local Board = require(script.Board)
local Stations = require(script.Stations)
local Gestures = require(script.Gestures)
local Placement = require(script.Placement)
local Pick = require(script.Pick)
local Slice = require(script.Slice)
local Weigh = require(script.Weigh)
local Deposit = require(script.Deposit)
local Bag = require(script.Bag)
local Pay = require(script.Pay)
local Greet = require(script.Greet)
local Wrap = require(script.Wrap)

local Animation = {}

local player = Players.LocalPlayer

local SYNC_GRACE = 2.5 -- s : délai avant de corriger un état visuel qui ne correspond pas à la commande

local started = false
local currentPhase: string? = nil
local orderCustomer: string? = nil
local mismatchSince: { [string]: number } = {}

local function str(v: any): string?
	return if type(v) == "string" then v else nil
end

----------------------------------------------------------------------------------------------------
-- Nettoyage
----------------------------------------------------------------------------------------------------

-- Annule tout ce qui prépare la commande (l'encaissement validé et la remise du sac continuent).
local function cancelPreparation()
	for _, slot in Util.activeSlots() do
		if slot ~= "pay" and slot ~= "deliver" then
			Util.cancel(slot)
		end
	end
	local pay = Util.get("pay")
	if pay and pay.data.result == nil then
		Util.cancel("pay")
	end
end

local function clearOrderVisuals()
	Held.clear()
	Held.setTucked(false)
	Board.clear()
	if not Util.get("pay") and not Util.get("deliver") then
		Bag.clear()
	end
	Arms.clearLayer("action")
	Stations.showAllExemplars()
	table.clear(mismatchSince)
end

local function resetAll()
	Util.cancelAll()
	Placement.reset()
	Held.clear()
	Held.setTucked(false)
	Board.clear()
	Bag.clear()
	Arms.clearLayer("action")
	Stations.showAllExemplars()
	table.clear(mismatchSince)
	orderCustomer = nil
end

----------------------------------------------------------------------------------------------------
-- Événements
----------------------------------------------------------------------------------------------------

local function onMiniGameStart(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local kind = payload.kind
	if kind == "pick" then
		Pick.start(payload)
	elseif kind == "slice" then
		Slice.start(payload)
	elseif kind == "weigh" then
		Weigh.start(payload)
	elseif kind == "pay" then
		Pay.start(payload)
	elseif kind == "wrap" then
		Wrap.start(payload)
	end
end

local function onActionPlayed(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local action = payload.action
	local pid = str(payload.productId)
	if action == "pick" then
		Pick.result(payload)
	elseif action == "slice" then
		Slice.result(payload)
	elseif action == "weigh" then
		Weigh.result(payload)
	elseif action == "wrap" then
		Wrap.result(payload)
	elseif action == "deposit" then
		if pid then
			Deposit.play(pid)
		end
	elseif action == "takeBag" then
		Bag.take()
	elseif action == "fillBag" then
		Bag.fill(pid)
	elseif action == "placeBag" then
		Bag.place()
	elseif action == "pay" then
		Pay.result(payload)
	elseif action == "orderTaken" then
		Greet.play()
	end
	-- bagFull, customerAtTpe, customerLeft : rien côté joueur (le serveur anime le client).
end

local function busy(): boolean
	for _, slot in Util.activeSlots() do
		if slot ~= "greet" then
			return true
		end
	end
	return false
end

-- Vrai si l'écart `key` persiste depuis plus de SYNC_GRACE (et rien n'est en cours d'animation).
local function mismatch(key: string, isMismatch: boolean): boolean
	if not isMismatch then
		mismatchSince[key] = nil
		return false
	end
	local now = os.clock()
	mismatchSince[key] = mismatchSince[key] or now
	if now - mismatchSince[key] > SYNC_GRACE and not busy() then
		mismatchSince[key] = nil
		return true
	end
	return false
end

-- Filet de sécurité : remet l'état visuel en accord avec la commande si une animation a été manquée.
local function onOrderUpdated(order: any)
	if type(order) ~= "table" then
		cancelPreparation()
		clearOrderVisuals()
		Placement.reset()
		orderCustomer = nil
		return
	end
	local customer = str(order.customerName)
	if customer ~= orderCustomer then
		table.clear(mismatchSince)
		orderCustomer = customer
	end
	local items = if type(order.items) == "table" then order.items else {}
	local lineById: { [string]: any } = {}
	for _, line in items do
		if type(line) == "table" and type(line.productId) == "string" then
			lineById[line.productId] = line
		end
	end

	-- Ce qui est en main
	local holding = str(order.holding)
	local current = Held.current()
	if mismatch("held", holding ~= current) then
		if holding == nil then
			Held.clear()
		elseif holding == Held.BAG_KEY then
			local bag = Util.bagVisual()
			if bag then
				Util.setCenter(bag, Held.bagSlotWorld() or Gestures.camCF(Vector3.new(0.4, -1.6, -1.5)))
				Held.add(Held.BAG_KEY, bag)
			end
		else
			local id = holding :: string
			local line = lineById[id]
			local product = Products.Get(id)
			local steps = if line and type(line.steps) == "table" then #line.steps else (if product then #product.steps else 0)
			local stepIndex = if line and type(line.stepIndex) == "number" then line.stepIndex else 1
			local v = if steps > 0 and stepIndex > steps then Util.packetVisual(id) else Util.productVisual(id)
			if v then
				Util.setCenter(v, Gestures.camCF(Vector3.new(0.3, -1.6, -1.6)))
				Held.add(id, v)
			end
		end
	end

	-- Planche : articles déposés et pas encore dans le sac
	for id, line in lineById do
		local shouldBeOnBoard = line.deposited == true and line.inBag ~= true and line.failed ~= true
		if mismatch("board_" .. id, shouldBeOnBoard ~= Board.has(id)) then
			if shouldBeOnBoard then
				local product = Products.Get(id)
				local v = if product and #product.steps > 0 then Util.packetVisual(id) else Util.productVisual(id)
				if v then
					Board.add(id, v)
				end
			else
				Board.remove(id)
			end
		end
	end
	for _, id in Board.productIds() do
		if not lineById[id] then
			Board.remove(id)
		end
	end

	-- Sac posé à côté du TPE
	local stage = str(order.stage)
	local bagShouldBePlaced = stage == "WaitCustomer" or stage == "ReadyToPay"
	if mismatch("placedBag", bagShouldBePlaced and Bag.placed() == nil) then
		Bag.ensurePlaced()
	end
end

local function onStateChanged(snapshot: any)
	if type(snapshot) ~= "table" then
		return
	end
	local phase = str(snapshot.phase)
	if phase and phase ~= currentPhase then
		currentPhase = phase
		-- Pendant la pause de midi, les clients restants peuvent encore être servis.
		if phase ~= "Ouvert" and phase ~= "Fermeture" and phase ~= "Pause" then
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

-- À appeler par l'interface quand une fenêtre de mini-jeu est fermée SANS résultat (Annuler) :
-- l'animation correspondante s'arrête, le joueur est libéré et la caméra revient.
-- `kind` = "pick" | "slice" | "weigh" | "pay" (nil = tous).
function Animation.MiniGameClosed(kind: string?)
	if kind == nil or kind == "pick" then
		Pick.cancel()
	end
	if kind == nil or kind == "wrap" then
		Wrap.cancel()
	end
	for _, slot in { "slice", "weigh", "pay" } do
		if kind == nil or kind == slot then
			local job = Util.get(slot)
			if job and job.data.result == nil then
				job.data.cancelled = true
			end
		end
	end
end

-- Choix en vitrine à la manette / au clavier : position de l'article sélectionné, que le gros plan
-- fait défiler jusqu'à l'écran (nil = aucun). Appelée par l'interface (Picker).
function Animation.PickFocus(pos: Vector3?)
	Placement.setPanFocus(pos)
end

-- Progression du pliage pendant le mini-jeu « Emballer » (0..1), appelée par l'interface.
function Animation.WrapFold(progress: number)
	Wrap.fold(progress)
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
	if not RunService:IsStudio() then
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
