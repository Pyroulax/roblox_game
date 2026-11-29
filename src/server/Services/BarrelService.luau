--!strict
-- Tonneau d'entrée (spec §4) : prompt « Déplacer le tonneau » qui ouvre/ferme le passage
-- en déplaçant Workspace.Map.LEpiSeRit.Boutique.Tonneau_Entree (PivotTo), puis le remet en place.

local ShopState = require(script.Parent.ShopState)
local OrderService = require(script.Parent.OrderService)
local RateLimit = require(script.Parent.RateLimit)

-- Position « ouvert » : tonneau poussé dans la halle, à gauche du pilier de façade
-- (devant la poissonnerie, hors du chemin des clients). Relevé : fermé ≈ (12.6, 2.5, -21.6).
-- Valeur à valider par l'utilisateur.
-- Vérifié : aucune intersection avec le pilier de façade, la poubelle voisine ni la poissonnerie.
local OPEN_OFFSET = Vector3.new(-4.3, 0, 5.8)
local MOVE_DURATION = 0.5 -- s
local MOVE_STEPS = 12
local PROMPT_DISTANCE = 10 -- V1.1 première personne (V1 : 8)
local SERVER_DISTANCE = 14 -- tolérance serveur (V1 : 12)

local BarrelService = {}

local barrel: Model? = nil
local closedPivot = CFrame.identity
local closedBoxCenter = Vector3.zero
local openPivot = CFrame.identity
local isOpen = false
local moving = false
local anchor: Part? = nil

local function placeAnchor()
	local b = barrel
	local a = anchor
	if b and a then
		local cf = b:GetBoundingBox()
		a.CFrame = CFrame.new(cf.Position + Vector3.new(0, 0.8, 0))
	end
end

-- Un personnage occupe-t-il l'emplacement « fermé » ?
local function closedSpotOccupied(): boolean
	local b = barrel
	if not b then
		return false
	end
	local _, size = b:GetBoundingBox()
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { b }
	local parts = workspace:GetPartBoundsInBox(CFrame.new(closedBoxCenter), size, params)
	for _, part in parts do
		local model = part:FindFirstAncestorOfClass("Model")
		if model and model:FindFirstChildOfClass("Humanoid") then
			return true
		end
	end
	return false
end

local function moveTo(target: CFrame)
	local b = barrel
	if not b then
		return
	end
	moving = true
	local start = b:GetPivot()
	for i = 1, MOVE_STEPS do
		local alpha = i / MOVE_STEPS
		alpha = alpha * alpha * (3 - 2 * alpha) -- adoucissement
		b:PivotTo(start:Lerp(target, alpha))
		task.wait(MOVE_DURATION / MOVE_STEPS)
	end
	b:PivotTo(target)
	placeAnchor()
	OrderService.RefreshStationAnchors() -- le TPE est posé sur le tonneau
	moving = false
end

local function onTriggered(player: Player)
	if not RateLimit.Allow(player, "barrel", 2, 3) then
		return
	end
	if moving then
		return
	end
	if not ShopState.IsOwner(player) then
		ShopState.Notify(player, "Seul le patron peut déplacer le tonneau.", "warning")
		return
	end
	local char = player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local a = anchor
	if not root or not root:IsA("BasePart") or not a or (root.Position - a.Position).Magnitude > SERVER_DISTANCE then
		return
	end
	if isOpen then
		if closedSpotOccupied() then
			ShopState.Notify(player, "Le passage est occupé.", "warning")
			return
		end
		isOpen = false
		moveTo(closedPivot)
	else
		isOpen = true
		moveTo(openPivot)
	end
end

function BarrelService.IsOpen(): boolean
	return isOpen
end

function BarrelService.Init()
	local map = workspace:FindFirstChild("Map")
	local shop = map and map:FindFirstChild("LEpiSeRit")
	local boutique = shop and shop:FindFirstChild("Boutique")
	local b = boutique and boutique:FindFirstChild("Tonneau_Entree")
	if not b or not b:IsA("Model") then
		warn("[BarrelService] Tonneau_Entree introuvable")
		return
	end
	barrel = b
	closedPivot = b:GetPivot()
	closedBoxCenter = (b:GetBoundingBox()).Position
	openPivot = closedPivot + OPEN_OFFSET

	local a = Instance.new("Part")
	a.Name = "Tonneau"
	a.Size = Vector3.new(0.5, 0.5, 0.5)
	a.Transparency = 1
	a.Anchored = true
	a.CanCollide = false
	a.CanTouch = false
	a.CanQuery = false
	a.CastShadow = false
	a.Parent = ShopState.RuntimeFolder("Stations")
	anchor = a
	placeAnchor()

	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "Prompt"
	prompt.ActionText = "Déplacer le tonneau"
	prompt.ObjectText = "Tonneau"
	prompt.MaxActivationDistance = PROMPT_DISTANCE
	prompt.RequiresLineOfSight = false
	prompt.HoldDuration = 0
	-- Touche distincte du TPE (E), posé sur le même tonneau : sinon un seul des deux s'affiche.
	prompt.KeyboardKeyCode = Enum.KeyCode.F
	prompt.GamepadKeyCode = Enum.KeyCode.ButtonY
	prompt.Parent = a
	prompt.Triggered:Connect(onTriggered)
end

return BarrelService
