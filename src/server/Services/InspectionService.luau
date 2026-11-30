--!strict
-- Inspection sanitaire mensuelle (spec V1.5 Lot B §4) : tirage à l'ouverture de chaque journée (au plus
-- une par mois, obligatoire le dernier jour ouvert du mois), heure aléatoire de la plage 1, PNJ inspecteur,
-- fautes, amende ou bonus, event InspectionReport.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared.Config.GameConfig)
local Products = require(Shared.Config.Products)
local Format = require(Shared.Format)
local ShopState = require(script.Parent.ShopState)
local EconomyService = require(script.Parent.EconomyService)

local CFG = (GameConfig :: any).Inspection
local CLEAN = (GameConfig :: any).Cleanliness

local TICK = 0.5
local STAY_SECONDS = 10
local VISIT_POINT = Vector3.new(28.0, 0.2, -16.6) -- allée devant les vitrines
local ENTRY_FALLBACK = Vector3.new(66, 0.7, -5)
local COLLISION_GROUP = "Clients"
local MARGIN_START, MARGIN_END = 20, 60 -- minutes : pas juste à l'ouverture ni juste avant 13h

local InspectionService = {}

local scheduled: { day: number, minute: number }? = nil
local running = false
local rng = Random.new()

local function entryPoint(): Vector3
	local map = workspace:FindFirstChild("Map")
	local reperes = map and map:FindFirstChild("Reperes")
	local marker = reperes and reperes:FindFirstChild("Repere_ArriveeClients")
	return if marker and marker:IsA("BasePart") then marker.Position else ENTRY_FALLBACK
end

-- Dernier jour OUVERT du mois de `day` ?
local function isLastOpenDayOfMonth(day: number): boolean
	local month = ShopState.MonthNumber(day)
	local d = day + 1
	while ShopState.MonthNumber(d) == month do
		if not ShopState.IsClosedDay(d) then
			return false
		end
		d += 1
	end
	return true
end

-- À appeler quand la journée s'ouvre (StartDay depuis Preparation).
function InspectionService.OnDayOpened()
	local data = ShopState.data
	if not data then
		return
	end
	local insp = (data :: any).inspection
	local month = ShopState.MonthNumber(data.day)
	if type(insp) ~= "table" or insp.lastMonth == month then
		return
	end
	if not (rng:NextNumber() < CFG.ChancePerOpenDay or isLastOpenDayOfMonth(data.day)) then
		return
	end
	local range = ShopState.OpenRanges(data.day)[1]
	if not range then
		return
	end
	local a = range[1] + MARGIN_START
	local b = math.max(a, range[2] - MARGIN_END)
	scheduled = { day = data.day, minute = rng:NextInteger(a, b) }
end

-- Fautes constatées --------------------------------------------------------------------------

local function findFaults(): { string }
	local data = ShopState.data :: ShopState.Data
	local faults = {}
	local clean = (data :: any).cleanliness or CLEAN.Start
	if clean < CFG.MinCleanliness then
		table.insert(faults, "Propreté insuffisante (" .. math.floor(clean + 0.5) .. " %)")
	end
	if ShopState.HasToStore() then
		table.insert(faults, "Cartons de livraison non rangés (chaîne du froid)")
	end
	local expiring = {}
	for _, p in Products.List do
		for _, lot in data.displayLots[p.id] or {} do
			if lot.expiresDay <= data.day and lot.qty > 0 then
				table.insert(expiring, p.name)
				break
			end
		end
	end
	if #expiring > 0 then
		table.insert(faults, "Produit en vitrine qui périme ce soir : " .. table.concat(expiring, ", "))
	end
	return faults
end

local function evaluate()
	local data = ShopState.data
	if not data or not ShopState.owner then
		return
	end
	local faults = findFaults()
	local fine, reputation = 0, 0
	if #faults == 0 then
		reputation = CFG.BonusReputation
		EconomyService.AddReputation(reputation, true)
		ShopState.Notify(nil, "Inspection réussie : aucune faute (+" .. reputation .. " réputation).", "success")
	else
		fine = CFG.FinePerFault * #faults
		reputation = -CFG.FaultReputation * #faults
		EconomyService.Fine(fine, "inspectionFines")
		EconomyService.AddReputation(reputation, true)
		ShopState.Notify(nil, "Inspection : " .. #faults .. (if #faults > 1 then " fautes" else " faute") .. ", amende de " .. Format.Money(fine) .. ".", "error")
	end
	ShopState.FireOwner("InspectionReport", { faults = faults, fine = fine, reputation = reputation })
	EconomyService.RequestSave()
end

-- PNJ inspecteur --------------------------------------------------------------------------------

local function walk(humanoid: Humanoid, root: BasePart, target: Vector3, timeout: number)
	humanoid:MoveTo(target)
	local t = 0
	while t < timeout and root.Parent do
		if Vector3.new(root.Position.X - target.X, 0, root.Position.Z - target.Z).Magnitude < 2.5 then
			return
		end
		t += task.wait(0.2)
		if t % 6 < 0.2 then
			humanoid:MoveTo(target) -- MoveTo expire après 8 s
		end
	end
end

local function spawnInspector(): Model?
	local desc = Instance.new("HumanoidDescription")
	desc.HeadColor = Color3.fromRGB(224, 172, 128)
	desc.LeftArmColor = Color3.fromRGB(35, 37, 45)
	desc.RightArmColor = Color3.fromRGB(35, 37, 45)
	desc.TorsoColor = Color3.fromRGB(35, 37, 45)
	desc.LeftLegColor = Color3.fromRGB(30, 31, 38)
	desc.RightLegColor = Color3.fromRGB(30, 31, 38)
	local ok, result = pcall(function()
		return Players:CreateHumanoidModelFromDescriptionAsync(desc, Enum.HumanoidRigType.R15)
	end)
	desc:Destroy()
	if not ok or typeof(result) ~= "Instance" then
		warn("[InspectionService] PNJ inspecteur impossible :", result)
		return nil
	end
	local model = result :: Model
	model.Name = "Inspecteur"
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.CollisionGroup = COLLISION_GROUP
			d.Anchored = false
		end
	end
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		humanoid.WalkSpeed = 9
		humanoid.BreakJointsOnDeath = false
		humanoid:SetStateEnabled(Enum.HumanoidStateType.Dead, false)
	end
	-- Étiquette « Inspecteur sanitaire »
	local head = model:FindFirstChild("Head")
	if head and head:IsA("BasePart") then
		local gui = Instance.new("BillboardGui")
		gui.Size = UDim2.new(4.2, 0, 0.7, 0)
		gui.StudsOffset = Vector3.new(0, 2, 0)
		gui.MaxDistance = 80
		gui.LightInfluence = 0
		gui.Adornee = head
		local l = Instance.new("TextLabel")
		l.Size = UDim2.fromScale(1, 1)
		l.BackgroundColor3 = Color3.fromHex("1E1F22")
		l.BackgroundTransparency = 0.15
		l.TextColor3 = Color3.fromRGB(245, 243, 236)
		l.Font = Enum.Font.GothamBold
		l.TextScaled = true
		l.Text = "Inspecteur sanitaire"
		l.Parent = gui
		gui.Parent = model
	end
	-- Marche / repos avec les animations fournies (le script Animate ne tourne pas sur un PNJ)
	local animate = model:FindFirstChild("Animate")
	local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
	model:PivotTo(CFrame.new(entryPoint() + Vector3.new(0, 3, 0)))
	if animate and animator and humanoid then
		local f = animate:FindFirstChild("walk")
		local anim = f and f:FindFirstChildOfClass("Animation")
		model.Parent = ShopState.RuntimeFolder("Visitors")
		if anim then
			local track = animator:LoadAnimation(anim)
			track.Looped = true
			humanoid.Running:Connect(function(speed: number)
				if speed > 0.5 and not track.IsPlaying then
					track:Play(0.15)
				elseif speed <= 0.5 and track.IsPlaying then
					track:Stop(0.2)
				end
			end)
		end
		animate:Destroy()
	end
	return model
end

local function runInspection()
	running = true
	local data = ShopState.data :: ShopState.Data
	local insp = (data :: any).inspection
	insp.lastMonth = ShopState.MonthNumber(data.day)
	ShopState.MarkDirty()
	ShopState.Notify(nil, "Un inspecteur sanitaire est arrivé !", "warning")

	local model = spawnInspector()
	local humanoid = model and model:FindFirstChildOfClass("Humanoid")
	local root = model and model:FindFirstChild("HumanoidRootPart")
	if model and humanoid and root and root:IsA("BasePart") then
		local entry = entryPoint()
		model:PivotTo(CFrame.lookAt(entry, Vector3.new(VISIT_POINT.X, entry.Y, VISIT_POINT.Z))
			+ Vector3.new(0, humanoid.HipHeight + root.Size.Y / 2, 0))
		model.Parent = ShopState.RuntimeFolder("Visitors")
		pcall(function()
			root:SetNetworkOwner(nil)
		end)
		walk(humanoid, root, VISIT_POINT, 25)
		if root.Parent then
			root.CFrame = CFrame.lookAt(root.Position, root.Position + Vector3.new(0, 0, -1))
		end
		task.wait(STAY_SECONDS)
		evaluate()
		if root.Parent then
			walk(humanoid, root, entry, 25)
		end
		model:Destroy()
	else
		if model then
			model:Destroy()
		end
		task.wait(STAY_SECONDS)
		evaluate()
	end
	running = false
end

local function tick()
	local s = scheduled
	local data = ShopState.data
	if not s or running or not data or not ShopState.owner then
		return
	end
	if data.day ~= s.day then
		scheduled = nil -- journée passée sans atteindre l'heure : retentera un autre jour
		return
	end
	if ShopState.phase == "Ouvert" and ShopState.clock >= s.minute then
		scheduled = nil
		task.spawn(function()
			local ok, err = pcall(runInspection)
			if not ok then
				running = false
				warn("[InspectionService] inspection :", err)
			end
		end)
	end
end

function InspectionService.Init()
	ShopState.OwnerChanged:Connect(function()
		scheduled = nil
	end)
	task.spawn(function()
		while true do
			task.wait(TICK)
			pcall(tick)
		end
	end)
end

return InspectionService
