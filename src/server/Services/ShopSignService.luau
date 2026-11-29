--!strict
-- Pancarte « OUVERT / FERMÉ » dans la boutique (première personne).
-- Un prompt E sur la pancarte ouvre la boutique (Preparation) ou passe à la journée suivante (Bilan),
-- pour ne pas dépendre de la souris, verrouillée en première personne.

local ShopState = require(script.Parent.ShopState)
local TimeService = require(script.Parent.TimeService)

local ShopSignService = {}

-- Posée sur le meuble du four, face au couloir, à quelques pas du point d'apparition du patron.
local SIGN_POSITION = Vector3.new(33.5, 3.2, -29.3)

local sign: Part? = nil
local label: TextLabel? = nil
local prompt: ProximityPrompt? = nil

local LOOKS = {
	Preparation = { text = "FERMÉ", color = Color3.fromRGB(200, 55, 50), action = "Ouvrir la boutique" },
	Ouvert = { text = "OUVERT", color = Color3.fromRGB(120, 170, 50), action = nil },
	Pause = { text = "PAUSE", color = Color3.fromRGB(230, 170, 40), action = "Rouvrir" }, -- texte complété : « Rouvrir à 16h »
	Fermeture = { text = "FERMETURE", color = Color3.fromRGB(220, 150, 40), action = nil },
	Bilan = { text = "FERMÉ", color = Color3.fromRGB(200, 55, 50), action = "Journée suivante" },
	Faillite = { text = "FAILLITE", color = Color3.fromRGB(90, 90, 95), action = nil },
}

local function build()
	local folder = ShopState.RuntimeFolder("Stations")
	local stand = Instance.new("Part")
	stand.Name = "Pancarte_Pied"
	stand.Anchored = true
	stand.CanCollide = false
	stand.Size = Vector3.new(0.2, 0.9, 0.2)
	stand.CFrame = CFrame.new(SIGN_POSITION + Vector3.new(0, 0.45, 0))
	stand.Color = Color3.fromRGB(40, 41, 44)
	stand.Material = Enum.Material.SmoothPlastic
	stand.Parent = folder

	local board = Instance.new("Part")
	board.Name = "Pancarte"
	board.Anchored = true
	board.CanCollide = false
	board.Size = Vector3.new(2.4, 1.1, 0.12)
	-- face avant (-Z local) tournée vers le couloir (+Z monde)
	board.CFrame = CFrame.lookAt(SIGN_POSITION + Vector3.new(0, 1.45, 0), SIGN_POSITION + Vector3.new(0, 1.45, 5))
	board.Color = Color3.fromRGB(30, 31, 34)
	board.Material = Enum.Material.SmoothPlastic
	board.Parent = folder

	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 60
	gui.LightInfluence = 0
	gui.Parent = board
	local t = Instance.new("TextLabel")
	t.Size = UDim2.fromScale(1, 1)
	t.BackgroundTransparency = 1
	t.TextScaled = true
	t.Font = Enum.Font.GothamBold
	t.Parent = gui

	local p = Instance.new("ProximityPrompt")
	p.Name = "PancartePrompt"
	p.ObjectText = "Pancarte"
	p.KeyboardKeyCode = Enum.KeyCode.E
	p.GamepadKeyCode = Enum.KeyCode.ButtonX
	p.HoldDuration = 0
	p.MaxActivationDistance = 10
	p.RequiresLineOfSight = false
	p.Parent = board
	p.Triggered:Connect(function(player: Player)
		if not ShopState.IsOwner(player) then
			return
		end
		local ok, message
		if ShopState.phase == "Preparation" or ShopState.phase == "Pause" then
			ok, message = TimeService.StartDay(player)
		elseif ShopState.phase == "Bilan" then
			ok, message = TimeService.NextDay(player)
		else
			return
		end
		if type(message) == "string" and message ~= "" then
			ShopState.Notify(player, message, if ok then "success" else "warning")
		end
	end)

	sign, label, prompt = board, t, p
end

local function refresh()
	if not sign or not label or not prompt then
		return
	end
	local look = LOOKS[ShopState.phase] or LOOKS.Preparation
	label.Text = look.text
	label.TextColor3 = look.color
	local action = look.action
	if ShopState.phase == "Pause" then
		-- « Rouvrir à 16h » (heure de la plage suivante, minutes affichées si non nulles)
		local nextOpen = ShopState.NextOpenMinute()
		if nextOpen then
			local h, m = math.floor(nextOpen / 60), math.floor(nextOpen % 60)
			action = "Rouvrir à " .. h .. "h" .. (if m > 0 then string.format("%02d", m) else "")
		end
	end
	prompt.Enabled = action ~= nil and ShopState.owner ~= nil
	prompt.ActionText = action or ""
end

function ShopSignService.Init()
	build()
	ShopState.PhaseChanged:Connect(refresh)
	ShopState.OwnerChanged:Connect(refresh)
	ShopState.DataReplaced:Connect(refresh)
	refresh()
end

return ShopSignService
