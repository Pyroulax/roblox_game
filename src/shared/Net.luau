--!strict
-- Contrat réseau V1. Le serveur crée les remotes (Net.Setup) ; le client les récupère (Net.Event / Net.Func).
-- Les charges utiles sont décrites dans docs/specs/V1_GAMEPLAY.md (section « Contrat réseau »).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Net = {}

Net.Events = {
	"StateChanged", -- S->C : snapshot de l'état du commerce
	"OrderUpdated", -- S->C : commande en cours du joueur (ou nil)
	"MiniGameStart", -- S->C : lancement d'un mini-jeu
	"MiniGameResult", -- C->S : résultat d'un mini-jeu
	"Notify", -- S->C : message court
	"DayReport", -- S->C : bilan de fin de journée
	"MonthReport", -- S->C : bilan de fin de mois
	"GameOver", -- S->C : faillite
	"ActionPlayed", -- S->C : action validée (animations) — voir docs/specs/V1_1_ANIMATIONS.md
	"CustomerReview", -- S->C : avis d'un client servi { stars, name, comment } — V1.5
	"InspectionReport", -- S->C : résultat d'inspection { faults = {string}, fine, reputation } — V1.5
}

Net.Functions = {
	"GetState", -- () -> snapshot
	"StartDay", -- () -> ok, message
	"NextDay", -- () -> ok, message
	"PlaceSupplierOrder", -- ({[productId]: number}) -> ok, message
	"SetPrice", -- (productId, price) -> ok, message
	"Restart", -- () -> ok, message (seulement en faillite)
	"AssignMission", -- (employeeId, mission) -> ok, message — V1.4
	"CancelMission", -- (employeeId, queueIndex) -> ok, message — V1.4
	"RespondCatering", -- (offerId, accept: boolean) -> ok, message — V1.5
	"BuyUpgrade", -- (upgradeId) -> ok, message — V1.5
	"GetPaperwork", -- () -> ok, message|{ questions } — V1.5
	"SubmitPaperwork", -- ({ [questionIndex]: choiceIndex }) -> ok, message — V1.5
}

local FOLDER_NAME = "Remotes"

function Net.Setup()
	assert(RunService:IsServer(), "Net.Setup est réservé au serveur")
	local folder = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = FOLDER_NAME
		folder.Parent = ReplicatedStorage
	end
	for _, name in Net.Events do
		if not folder:FindFirstChild(name) then
			local e = Instance.new("RemoteEvent")
			e.Name = name
			e.Parent = folder
		end
	end
	for _, name in Net.Functions do
		if not folder:FindFirstChild(name) then
			local f = Instance.new("RemoteFunction")
			f.Name = name
			f.Parent = folder
		end
	end
	return folder
end

local function folder(): Instance
	return ReplicatedStorage:WaitForChild(FOLDER_NAME)
end

function Net.Event(name: string): RemoteEvent
	return folder():WaitForChild(name) :: RemoteEvent
end

function Net.Func(name: string): RemoteFunction
	return folder():WaitForChild(name) :: RemoteFunction
end

return Net
