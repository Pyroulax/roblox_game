--!strict
-- Bruitages côté client (V1). Les sons sont décrits dans src/shared/Config/Sounds.luau ; un son dont l'id est
-- vide est ignoré sans erreur. Le module écoute uniquement les remotes existantes (aucune décision de jeu).
--   - Ambiance de halle en boucle pendant Preparation / Ouvert / Pause / Fermeture, plus basse en Bilan.
--   - Rideau quand la boutique ouvre (Ouvert après Preparation ou Pause).
--   - Trancheuse en boucle pendant le mini-jeu de découpe (3D au poste), tranche à la fin.
--   - Bip de balance (3D), papier froissé, sac kraft, TPE (3D), clochette à l'arrivée d'un client.
--   - Interface : clic sur les boutons de la tablette, petit carillon succès / erreur (pas sur les infos).
-- SoundGroups « Ambiance », « Effets », « Interface » créés sous SoundService ; Audio.SetGroupVolume les règle.

local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = Shared:WaitForChild("Config")
local Net = require(Shared:WaitForChild("Net") :: ModuleScript)
local SoundsConfig = require(Config:WaitForChild("Sounds") :: ModuleScript)
local GameConfig = require(Config:WaitForChild("GameConfig") :: ModuleScript)

local Audio = {}

local MusicConfig = require(Config:WaitForChild("Music") :: ModuleScript)

local GROUP_VOLUMES = { Ambiance = 0.8, Effets = 1, Interface = 1, Musique = MusicConfig.GroupVolume }
local AMBIENCE_BILAN_FACTOR = 0.35 -- volume de l'ambiance pendant le bilan (part du volume normal)
local AMBIENCE_PHASES = { Preparation = true, Ouvert = true, Pause = true, Fermeture = true }
local UI_FEEDBACK_COOLDOWN = 0.5 -- s entre deux carillons succès / erreur
local CLICK_COOLDOWN = 0.06
local BELL_COOLDOWN = 1.5
local SLICER_TIMEOUT = 45 -- s : sécurité si aucun signal de fin n'arrive

local started = false
local groups: { [string]: SoundGroup } = {}
local sounds2D: { [string]: Sound } = {}
local sounds3D: { [string]: Sound } = {}
local anchors: { [string]: Attachment } = {}

----------------------------------------------------------------------------------------------------
-- Création des sons
----------------------------------------------------------------------------------------------------

local function def(name: string): any
	local d = (SoundsConfig :: any)[name]
	if type(d) ~= "table" or type(d.id) ~= "string" or d.id == "" then
		return nil
	end
	return d
end

local function group(name: string): SoundGroup
	local g = groups[name]
	if g then
		return g
	end
	local existing = SoundService:FindFirstChild(name)
	if existing and existing:IsA("SoundGroup") then
		g = existing
	else
		g = Instance.new("SoundGroup")
		g.Name = name
		g.Volume = (GROUP_VOLUMES :: any)[name] or 1
		g.Parent = SoundService
	end
	groups[name] = g :: SoundGroup
	return g :: SoundGroup
end

local function configure(s: Sound, name: string, d: any)
	s.Name = "Epi_" .. name
	s.SoundId = d.id
	s.Volume = if type(d.volume) == "number" then d.volume else 0.5
	s.Looped = d.looped == true
	s.SoundGroup = group(if type(d.group) == "string" then d.group else "Effets")
end

-- Son non positionné (entendu partout au même volume).
local function get2D(name: string): Sound?
	local s = sounds2D[name]
	if s then
		return s
	end
	local d = def(name)
	if not d then
		return nil
	end
	local snd = Instance.new("Sound")
	configure(snd, name, d)
	snd.Parent = SoundService
	sounds2D[name] = snd
	return snd
end

-- Point d'émission d'un poste (GameConfig.Stations[station].look), dans le Terrain.
local function anchor(station: string): Attachment?
	local a = anchors[station]
	if a and a.Parent then
		return a
	end
	local st = (GameConfig :: any).Stations and (GameConfig :: any).Stations[station]
	if type(st) ~= "table" or typeof(st.look) ~= "Vector3" then
		return nil
	end
	local att = Instance.new("Attachment")
	att.Name = "EpiAudio_" .. station
	att.WorldPosition = st.look
	att.Parent = workspace.Terrain
	anchors[station] = att
	return att
end

-- Son positionné à un poste ; repli en 2D si le poste est inconnu.
local function get3D(name: string, station: string): Sound?
	local key = name .. "@" .. station
	local s = sounds3D[key]
	if s and s.Parent then
		return s
	end
	local d = def(name)
	if not d then
		return nil
	end
	local att = anchor(station)
	if not att then
		return get2D(name)
	end
	local snd = Instance.new("Sound")
	configure(snd, name, d)
	snd.RollOffMode = Enum.RollOffMode.InverseTapered
	snd.RollOffMinDistance = 6
	snd.RollOffMaxDistance = 60
	snd.Parent = att
	sounds3D[key] = snd
	return snd
end

local function play(name: string, station: string?)
	local s = if station then get3D(name, station) else get2D(name)
	if s then
		s.TimePosition = 0
		s:Play()
	end
end

----------------------------------------------------------------------------------------------------
-- Ambiance et phases
----------------------------------------------------------------------------------------------------

local lastPhase: string? = nil
local ambienceTween: Tween? = nil

local function setAmbience(phase: string)
	local s = get2D("ambiance_halle")
	if not s then
		return
	end
	local d = def("ambiance_halle")
	local base = if d and type(d.volume) == "number" then d.volume else 0.2
	local target = 0
	if AMBIENCE_PHASES[phase] then
		target = base
	elseif phase == "Bilan" then
		target = base * AMBIENCE_BILAN_FACTOR
	end
	if target > 0 and not s.IsPlaying then
		s.Volume = 0
		s:Play()
	end
	if ambienceTween then
		ambienceTween:Cancel()
	end
	local tween = TweenService:Create(s, TweenInfo.new(1.5), { Volume = target })
	ambienceTween = tween
	tween:Play()
	if target == 0 then
		tween.Completed:Once(function(state: Enum.PlaybackState)
			if state == Enum.PlaybackState.Completed and s.Volume == 0 then
				s:Stop()
			end
		end)
	end
end

----------------------------------------------------------------------------------------------------
-- Musique de fond (playlist en boucle, ordre mélangé, fondu entre les pistes)
----------------------------------------------------------------------------------------------------

local musicSound: Sound? = nil
local musicFactor = 1

local function musicTarget(): number
	return MusicConfig.Volume * musicFactor
end

local function startMusic()
	local tracks = MusicConfig.Tracks
	if #tracks == 0 then
		return
	end
	local s = Instance.new("Sound")
	s.Name = "Epi_Musique"
	s.Looped = false
	s.Volume = 0
	s.SoundGroup = group("Musique")
	s.Parent = SoundService
	musicSound = s
	task.spawn(function()
		local order: { number } = {}
		local last = 0
		while s.Parent do
			if #order == 0 then
				for i = 1, #tracks do
					table.insert(order, math.random(1, #order + 1), i)
				end
				if order[1] == last and #order > 1 then
					order[1], order[#order] = order[#order], order[1]
				end
			end
			local index = table.remove(order, 1) :: number
			last = index
			s.SoundId = tracks[index].id
			s.TimePosition = 0
			s:Play()
			TweenService:Create(s, TweenInfo.new(MusicConfig.FadeSeconds), { Volume = musicTarget() }):Play()
			-- Attend la fin de la piste (ou un échec de chargement : on passe à la suivante).
			local t0 = os.clock()
			while s.Parent and (s.IsPlaying or os.clock() - t0 < 5) do
				if s.IsLoaded and s.TimeLength > 0 and s.TimePosition >= s.TimeLength - MusicConfig.FadeSeconds then
					TweenService:Create(s, TweenInfo.new(MusicConfig.FadeSeconds), { Volume = 0 }):Play()
					task.wait(MusicConfig.FadeSeconds)
					s:Stop()
					break
				end
				task.wait(0.5)
			end
			task.wait(MusicConfig.GapSeconds)
		end
	end)
end

local function setMusicPhase(phase: string)
	musicFactor = if phase == "Bilan" then MusicConfig.BilanFactor else 1
	local s = musicSound
	if s and s.IsPlaying then
		TweenService:Create(s, TweenInfo.new(1.5), { Volume = musicTarget() }):Play()
	end
end

local function onState(snapshot: any)
	if type(snapshot) ~= "table" or type(snapshot.phase) ~= "string" then
		return
	end
	local phase: string = snapshot.phase
	if phase == lastPhase then
		return
	end
	local previous = lastPhase
	lastPhase = phase
	if phase == "Ouvert" and (previous == "Preparation" or previous == "Pause") then
		play("rideau")
	end
	setAmbience(phase)
	setMusicPhase(phase)
end

----------------------------------------------------------------------------------------------------
-- Trancheuse (boucle pendant le mini-jeu de découpe)
----------------------------------------------------------------------------------------------------

local slicerToken = 0

local function stopSlicer()
	slicerToken += 1
	local s = sounds3D["trancheuse@Trancheuse"] or sounds2D["trancheuse"]
	if s and s.IsPlaying then
		s:Stop()
	end
end

local function startSlicer()
	stopSlicer()
	local s = get3D("trancheuse", "Trancheuse")
	if not s then
		return
	end
	s.TimePosition = 0
	s:Play()
	slicerToken += 1
	local token = slicerToken
	task.delay(SLICER_TIMEOUT, function()
		if token == slicerToken then
			stopSlicer()
		end
	end)
end

----------------------------------------------------------------------------------------------------
-- Événements
----------------------------------------------------------------------------------------------------

local function onMiniGameStart(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if payload.kind == "slice" then
		startSlicer()
	else
		stopSlicer()
	end
end

local function onActionPlayed(a: any)
	if type(a) ~= "table" or a.success == false then
		return
	end
	local action = a.action
	if action == "slice" then
		stopSlicer()
		play("tranche", "Trancheuse")
	elseif action == "weigh" then
		play("balance_bip", "Balance")
	elseif action == "wrap" then
		play("papier_froisse")
	elseif action == "takeBag" or action == "fillBag" then
		play("sac_kraft")
	elseif action == "pay" then
		play("tpe", "TPE")
	end
end

local lastFeedback = 0
local function onNotify(text: any, kind: any)
	if type(text) ~= "string" then
		return
	end
	-- Cuisson terminée (ex. « … a sorti 4 lasagnes du four ») : ding de minuterie.
	if string.find(string.lower(text), "du four", 1, true) then
		play("four_ding")
		return
	end
	if kind ~= "success" and kind ~= "error" then
		return -- infos et avertissements : pas de son (trop fréquents)
	end
	local now = os.clock()
	if now - lastFeedback < UI_FEEDBACK_COOLDOWN then
		return
	end
	lastFeedback = now
	play(if kind == "success" then "ui_succes" else "ui_erreur")
end

-- Clochette : un nouveau client apparaît dans Workspace.Runtime.Customers.
local lastBell = 0
local function watchCustomers(folder: Instance)
	folder.ChildAdded:Connect(function()
		local now = os.clock()
		if now - lastBell < BELL_COOLDOWN then
			return
		end
		lastBell = now
		play("clochette")
	end)
end

-- Clic doux sur les boutons de la tablette.
local lastClick = 0
local function hookButton(b: Instance)
	if b:IsA("GuiButton") then
		b.Activated:Connect(function()
			local now = os.clock()
			if now - lastClick < CLICK_COOLDOWN then
				return
			end
			lastClick = now
			play("ui_clic")
		end)
	end
end

----------------------------------------------------------------------------------------------------
-- API
----------------------------------------------------------------------------------------------------

-- Règle le volume d'un groupe (« Ambiance », « Effets », « Interface »), 0..1.
function Audio.SetGroupVolume(name: string, volume: number)
	group(name).Volume = math.clamp(volume, 0, 1)
end

function Audio.GetGroupVolume(name: string): number
	return group(name).Volume
end

function Audio.Start()
	if started then
		return
	end
	started = true
	for name in GROUP_VOLUMES do
		group(name)
	end
	startMusic()

	-- Préchargement des sons disponibles (sans bloquer).
	task.spawn(function()
		local list: { Instance } = {}
		for name in (SoundsConfig :: any) do
			local s = get2D(name)
			if s then
				table.insert(list, s)
			end
		end
		if #list > 0 then
			pcall(ContentProvider.PreloadAsync, ContentProvider, list)
		end
	end)

	Net.Event("StateChanged").OnClientEvent:Connect(onState)
	Net.Event("MiniGameStart").OnClientEvent:Connect(onMiniGameStart)
	Net.Event("ActionPlayed").OnClientEvent:Connect(onActionPlayed)
	Net.Event("Notify").OnClientEvent:Connect(onNotify)
	Net.Event("OrderUpdated").OnClientEvent:Connect(function(order: any)
		if type(order) ~= "table" then
			stopSlicer()
		end
	end)

	-- État initial (sans son de rideau).
	task.spawn(function()
		local getState = Net.Func("GetState")
		local ok, snapshot = pcall(getState.InvokeServer, getState)
		if ok and lastPhase == nil and type(snapshot) == "table" then
			lastPhase = if type(snapshot.phase) == "string" then snapshot.phase else nil
			if lastPhase then
				setAmbience(lastPhase :: string)
			end
		end
	end)

	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")

	-- Fin du mini-jeu de découpe (validation, annulation, fermeture) : la carte EpiMiniGame.MiniGame se masque.
	task.spawn(function()
		local gui = playerGui:WaitForChild("EpiMiniGame", 30)
		local card = gui and gui:WaitForChild("MiniGame", 30)
		if card and card:IsA("GuiObject") then
			local c: GuiObject = card
			c:GetPropertyChangedSignal("Visible"):Connect(function()
				if not c.Visible then
					stopSlicer()
				end
			end)
		end
	end)

	-- Boutons de la tablette.
	task.spawn(function()
		local tablet = playerGui:WaitForChild("EpiTablet", 30)
		if tablet then
			for _, d in tablet:GetDescendants() do
				hookButton(d)
			end
			tablet.DescendantAdded:Connect(hookButton)
		end
	end)

	-- Clients : Workspace.Runtime.Customers (le dossier peut être créé plus tard par le serveur).
	task.spawn(function()
		local runtime = workspace:WaitForChild("Runtime", 60)
		if not runtime then
			return
		end
		local existing = runtime:FindFirstChild("Customers")
		if existing then
			watchCustomers(existing)
		end
		runtime.ChildAdded:Connect(function(child: Instance)
			if child.Name == "Customers" then
				watchCustomers(child)
			end
		end)
	end)
end

return Audio
