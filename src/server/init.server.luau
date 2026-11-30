--!strict
-- Point d'entrée serveur de L'Epi Se Rit (V1).
-- Crée les remotes, initialise les services, gère le propriétaire du commerce (spec §2).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)

Net.Setup()

local Services = script:WaitForChild("Services")
local DataService = require(Services.DataService) :: any
local ShopState = require(Services.ShopState)
local RateLimit = require(Services.RateLimit)
local StockService = require(Services.StockService)
local EconomyService = require(Services.EconomyService)
local CustomerService = require(Services.CustomerService)
local OrderService = require(Services.OrderService)
local TimeService = require(Services.TimeService)
local DisplayService = require(Services.DisplayService)
local BarrelService = require(Services.BarrelService)
local CleanlinessService = require(Services.CleanlinessService)
local UpgradeService = require(Services.UpgradeService)
local PaperworkService = require(Services.PaperworkService)
local CateringService = require(Services.CateringService)
local InspectionService = require(Services.InspectionService)
local EmployeeService = require(Services.EmployeeService)
local LightingService = require(Services.LightingService) -- Lot C : ambiance horaire

DataService.Init()
ShopState.Init()
CustomerService.Init()
OrderService.Init()
TimeService.Init()
DisplayService.Init()
BarrelService.Init()
CleanlinessService.Init()
UpgradeService.Init()
PaperworkService.Init()
CateringService.Init()
InspectionService.Init()
EmployeeService.Init()
LightingService.Init()

-- Le changement de propriétaire (ou un Restart) vide la boutique.
ShopState.OwnerChanged:Connect(function()
	CustomerService.ClearAll()
end)
ShopState.PhaseChanged:Connect(function(phase: string)
	if phase == "Faillite" or phase == "Preparation" then
		CustomerService.ClearAll()
	end
end)

DataService.SetAutosaveSource(function(player: Player)
	if ShopState.owner == player and ShopState.canSave then
		return ShopState.data
	end
	return nil
end)

-- Fonctions distantes ---------------------------------------------------------------------

local FUNCTION_RATE = 4 -- appels par seconde regagnés
local FUNCTION_BURST = 8

type Handler = (Player, ...any) -> (boolean, string)

local function bindAction(name: string, handler: Handler)
	local remote = Net.Func(name)
	remote.OnServerInvoke = function(player: Player, ...: any)
		if not RateLimit.Allow(player, name, FUNCTION_RATE, FUNCTION_BURST) then
			return false, "Trop de demandes, patiente un instant."
		end
		if not ShopState.IsOwner(player) then
			return false, "Tu n'es pas le patron de ce commerce."
		end
		local ok, success, message = pcall(handler, player, ...)
		if not ok then
			warn("[Server] erreur dans " .. name .. " :", success)
			return false, "Erreur du serveur."
		end
		return success == true, if type(message) == "string" then message else ""
	end
end

bindAction("StartDay", TimeService.StartDay)
bindAction("NextDay", TimeService.NextDay)
bindAction("PlaceSupplierOrder", StockService.PlaceSupplierOrder)
bindAction("SetPrice", StockService.SetPrice)
bindAction("Restart", EconomyService.Restart)
bindAction("AssignMission", EmployeeService.AssignMission) -- V1.4
bindAction("CancelMission", EmployeeService.CancelMission) -- V1.4
bindAction("RespondCatering", CateringService.RespondCatering) -- V1.5
bindAction("BuyUpgrade", UpgradeService.BuyUpgrade) -- V1.5
bindAction("SubmitPaperwork", PaperworkService.SubmitPaperwork) -- V1.5

-- V1.5 : GetPaperwork renvoie (true, { questions, month }) ou (false, message) : charge utile non textuelle.
Net.Func("GetPaperwork").OnServerInvoke = function(player: Player)
	if not RateLimit.Allow(player, "GetPaperwork", FUNCTION_RATE, FUNCTION_BURST) then
		return false, "Trop de demandes, patiente un instant."
	end
	if not ShopState.IsOwner(player) then
		return false, "Tu n'es pas le patron de ce commerce."
	end
	local ok, success, payload = pcall(PaperworkService.GetPaperwork, player)
	if not ok then
		warn("[Server] erreur dans GetPaperwork :", success)
		return false, "Erreur du serveur."
	end
	return success == true, payload
end

Net.Func("GetState").OnServerInvoke = function(player: Player)
	if not RateLimit.Allow(player, "GetState", FUNCTION_RATE, FUNCTION_BURST) then
		return nil
	end
	if not ShopState.IsOwner(player) then
		return nil -- pas propriétaire, ou données pas encore chargées (StateChanged suivra)
	end
	return ShopState.BuildSnapshot()
end

-- Propriétaire ----------------------------------------------------------------------------

local loadingPlayer: Player? = nil
local departed: { [Player]: boolean } = {} -- joueurs en cours de départ (encore listés dans Players)

local function assignOwner()
	if ShopState.owner or loadingPlayer then
		return
	end
	local candidate: Player? = nil
	for _, p in Players:GetPlayers() do
		if not departed[p] and p.Parent == Players then
			candidate = p
			break
		end
	end
	if not candidate then
		return
	end
	loadingPlayer = candidate

	local okLoad, data, persistence = pcall(DataService.LoadAsync, candidate)
	loadingPlayer = nil
	local canSave = true
	if not okLoad or type(data) ~= "table" then
		warn("[Server] chargement impossible, partie sans sauvegarde :", data)
		data = DataService.NewDefault()
		persistence = false
		canSave = false
	end

	if candidate.Parent ~= Players or departed[candidate] then
		-- parti pendant le chargement
		if okLoad then
			task.spawn(DataService.Release, candidate, nil)
		end
		assignOwner()
		return
	end

	ShopState.SetOwner(candidate, data, persistence == true, canSave)
	if ShopState.data and ShopState.data.money < 0 then
		-- Données sauvegardées après une faillite non relancée : on reste en faillite.
		ShopState.SetPhase("Faillite")
		ShopState.FireOwner("GameOver", {
			month = ShopState.MonthNumber(ShopState.data.day),
			money = ShopState.data.money,
		})
	end
	ShopState.Notify(candidate, "Bienvenue à L'Epi Se Rit ! Prépare la boutique puis ouvre-la.", "info")
	if persistence ~= true then
		ShopState.Notify(candidate, "Sauvegarde indisponible : la progression ne sera pas enregistrée.", "warning")
	end

	-- Un autre joueur non propriétaire est informé.
	for _, p in Players:GetPlayers() do
		if p ~= candidate then
			ShopState.Notify(p, candidate.DisplayName .. " tient le commerce.", "info")
		end
	end
end

local function setupSpawn(player: Player)
	local map = workspace:FindFirstChild("Map")
	local reperes = map and map:FindFirstChild("Reperes")
	local spawn = reperes and reperes:FindFirstChild("Spawn_Patron")
	if spawn and spawn:IsA("SpawnLocation") then
		player.RespawnLocation = spawn
	end
end

local function onPlayerAdded(player: Player)
	setupSpawn(player)
	if ShopState.owner and ShopState.owner ~= player then
		ShopState.Notify(player, ShopState.owner.DisplayName .. " tient déjà le commerce.", "info")
		return
	end
	task.spawn(assignOwner)
end

local function onPlayerRemoving(player: Player)
	RateLimit.Clear(player)
	departed[player] = true
	task.delay(30, function()
		departed[player] = nil
	end)
	if ShopState.owner ~= player then
		return
	end
	local data = ShopState.data
	OrderService.Reset()
	CustomerService.ClearAll()
	ShopState.ClearOwner()
	if data then
		task.spawn(function()
			local ok, err = pcall(DataService.Release, player, data)
			if not ok then
				warn("[Server] Release a échoué :", err)
			end
		end)
	end
	task.defer(assignOwner)
end

Players.PlayerAdded:Connect(onPlayerAdded)
Players.PlayerRemoving:Connect(onPlayerRemoving)
for _, player in Players:GetPlayers() do
	onPlayerAdded(player)
end
