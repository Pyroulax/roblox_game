--!strict
-- Ambiance lumineuse de la halle (Lot C) : l'éclairage suit l'horloge du jeu (ShopState.clock)
-- et la phase (Preparation/Ouvert/Pause/Fermeture/Bilan/Faillite).
-- Matin clair et légèrement doré, midi neutre-chaud, fin d'après-midi orangée et tamisée, bilan = nuit.
-- Purement cosmétique : aucune logique de jeu ici. Tout est créé/modifié à l'exécution
-- (rien n'est supprimé ni déplacé ; les effets existants de Lighting sont laissés tels quels).
-- Les propriétés de Lighting et des lampes réglées côté serveur sont répliquées aux clients.

local Lighting = game:GetService("Lighting")

local ShopState = require(script.Parent.ShopState)

---------------------------------------------------------------------------------------------
-- RÉGLAGES (tout est ici)
---------------------------------------------------------------------------------------------

local UPDATE_INTERVAL = 0.25 -- s : fréquence de lecture de l'horloge et d'application
local SMOOTH_TAU = 1.5 -- s : constante de lissage (plus grand = transitions plus lentes)
local PHASE_SMOOTH_TAU = 3.0 -- s : lissage juste après un changement de phase (saut d'ambiance)
local PHASE_SMOOTH_DURATION = 8 -- s : durée pendant laquelle PHASE_SMOOTH_TAU s'applique

local PREPARATION_OFFSET_HOURS = -0.5 -- préparation : un peu avant l'ouverture (lumière d'aube)
local PAUSE_HOUR = 14.5 -- pause de midi : ambiance « début d'après-midi »
local NIGHT_HOUR = 21 -- bilan / faillite : nuit
local GEOGRAPHIC_LATITUDE: number? = 38 -- soleil oblique (Italie) ; nil = ne pas toucher

-- Lampes de la halle et de la boutique (Workspace.Map)
local LAMP_WARM_COLOR = Color3.fromRGB(255, 214, 170)
local LAMP_SKIP_COOL = true -- ne réchauffe pas les lampes froides (ex. chambre froide)

-- Effets de post-traitement créés par le service (s'ils n'existent pas)
local CC_NAME = "Epi_ColorCorrection"
local BLOOM_NAME = "Epi_Bloom"
local ATMOSPHERE_NAME = "Epi_Atmosphere" -- créé seulement si Lighting n'a aucune Atmosphere

type Key = {
	hour: number, -- heure de jeu (9.5 = 9h30)
	clockTime: number, -- Lighting.ClockTime (position du soleil)
	brightness: number,
	ambient: Color3, -- lumière d'appoint intérieure (lisibilité des vitrines)
	outdoorAmbient: Color3,
	colorShiftTop: Color3, -- teinte des surfaces face au soleil
	ccBrightness: number,
	ccContrast: number,
	ccSaturation: number,
	ccTint: Color3,
	bloomIntensity: number,
	bloomSize: number,
	bloomThreshold: number,
	atmDensity: number,
	atmHaze: number,
	atmGlare: number,
	atmColor: Color3,
	atmDecay: Color3,
	lampMult: number, -- multiplicateur de luminosité des lampes existantes
	lampWarmth: number, -- 0 = couleur d'origine, 1 = LAMP_WARM_COLOR
}

local rgb = Color3.fromRGB

-- Clés horaires, triées par heure. Interpolation linéaire entre deux clés.
local KEYS: { Key } = {
	{ -- aube / préparation
		hour = 8.5, clockTime = 8.3, brightness = 2.2,
		ambient = rgb(64, 58, 50), outdoorAmbient = rgb(165, 155, 140), colorShiftTop = rgb(110, 80, 35),
		ccBrightness = 0.03, ccContrast = 0, ccSaturation = 0.04, ccTint = rgb(255, 246, 228),
		bloomIntensity = 0.2, bloomSize = 24, bloomThreshold = 1.5,
		atmDensity = 0.30, atmHaze = 0.9, atmGlare = 0.1, atmColor = rgb(230, 214, 190), atmDecay = rgb(200, 170, 130),
		lampMult = 1.0, lampWarmth = 0.5,
	},
	{ -- matin : clair, légèrement doré
		hour = 10, clockTime = 9.8, brightness = 2.4,
		ambient = rgb(64, 60, 54), outdoorAmbient = rgb(160, 156, 148), colorShiftTop = rgb(85, 65, 30),
		ccBrightness = 0.03, ccContrast = 0, ccSaturation = 0.05, ccTint = rgb(255, 248, 235),
		bloomIntensity = 0.18, bloomSize = 24, bloomThreshold = 1.5,
		atmDensity = 0.28, atmHaze = 0.8, atmGlare = 0.05, atmColor = rgb(225, 218, 200), atmDecay = rgb(190, 175, 150),
		lampMult = 1.0, lampWarmth = 0.5,
	},
	{ -- midi : neutre-chaud
		hour = 12.5, clockTime = 12.3, brightness = 2.5,
		ambient = rgb(62, 60, 56), outdoorAmbient = rgb(155, 155, 150), colorShiftTop = rgb(50, 42, 28),
		ccBrightness = 0.02, ccContrast = 0, ccSaturation = 0.05, ccTint = rgb(255, 251, 242),
		bloomIntensity = 0.15, bloomSize = 24, bloomThreshold = 1.5,
		atmDensity = 0.26, atmHaze = 0.4, atmGlare = 0, atmColor = rgb(220, 218, 210), atmDecay = rgb(180, 175, 165),
		lampMult = 1.0, lampWarmth = 0.55,
	},
	{ -- début d'après-midi
		hour = 15, clockTime = 14.8, brightness = 2.4,
		ambient = rgb(64, 58, 50), outdoorAmbient = rgb(160, 150, 135), colorShiftTop = rgb(90, 62, 30),
		ccBrightness = 0.02, ccContrast = 0, ccSaturation = 0.07, ccTint = rgb(255, 244, 226),
		bloomIntensity = 0.18, bloomSize = 24, bloomThreshold = 1.5,
		atmDensity = 0.28, atmHaze = 0.6, atmGlare = 0.1, atmColor = rgb(228, 212, 190), atmDecay = rgb(200, 170, 135),
		lampMult = 1.0, lampWarmth = 0.7,
	},
	{ -- fin d'après-midi : orangé
		hour = 17.5, clockTime = 16.8, brightness = 2.1,
		ambient = rgb(66, 54, 42), outdoorAmbient = rgb(165, 140, 115), colorShiftTop = rgb(140, 80, 30),
		ccBrightness = 0.01, ccContrast = 0.02, ccSaturation = 0.09, ccTint = rgb(255, 236, 208),
		bloomIntensity = 0.22, bloomSize = 24, bloomThreshold = 1.45,
		atmDensity = 0.30, atmHaze = 0.8, atmGlare = 0.25, atmColor = rgb(235, 200, 160), atmDecay = rgb(215, 150, 95),
		lampMult = 1.1, lampWarmth = 0.85,
	},
	{ -- soir (fermeture 19h30) : orangé, tamisé, lampes plus présentes
		hour = 19.5, clockTime = 17.9, brightness = 1.7,
		ambient = rgb(64, 48, 36), outdoorAmbient = rgb(150, 115, 90), colorShiftTop = rgb(160, 80, 30),
		ccBrightness = -0.01, ccContrast = 0.03, ccSaturation = 0.1, ccTint = rgb(255, 226, 192),
		bloomIntensity = 0.26, bloomSize = 24, bloomThreshold = 1.4,
		atmDensity = 0.32, atmHaze = 1.1, atmGlare = 0.35, atmColor = rgb(230, 180, 135), atmDecay = rgb(200, 120, 70),
		lampMult = 1.25, lampWarmth = 1,
	},
	{ -- nuit (bilan) : plus sombre, lampes chaudes, ambiance un peu bleutée
		hour = 21, clockTime = 19.3, brightness = 1.0,
		ambient = rgb(44, 40, 44), outdoorAmbient = rgb(80, 78, 100), colorShiftTop = rgb(20, 18, 40),
		ccBrightness = -0.04, ccContrast = 0.04, ccSaturation = 0, ccTint = rgb(240, 232, 240),
		bloomIntensity = 0.3, bloomSize = 24, bloomThreshold = 1.3,
		atmDensity = 0.32, atmHaze = 0.6, atmGlare = 0, atmColor = rgb(120, 115, 140), atmDecay = rgb(90, 80, 110),
		lampMult = 1.4, lampWarmth = 1,
	},
}

---------------------------------------------------------------------------------------------

local LightingService = {}

type LampInfo = { light: Light, color: Color3, brightness: number, warm: boolean }

local lamps: { LampInfo } = {}
local known: { [Light]: boolean } = {}
local current: Key? = nil
local cc: ColorCorrectionEffect? = nil
local bloom: BloomEffect? = nil
local atmosphere: Atmosphere? = nil
local lastLampMult = -1
local lastLampWarmth = -1
local phaseChangedAt = -math.huge
local started = false

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

-- Interpolation entre deux états (clockTime : toujours vers l'avant, la nuit enchaîne sur le matin).
local function blend(a: Key, b: Key, t: number, forwardClock: boolean): Key
	local ca, cb = a.clockTime, b.clockTime
	if forwardClock and cb < ca - 6 then
		cb += 24
	end
	local clockTime = lerp(ca, cb, t) % 24
	return {
		hour = lerp(a.hour, b.hour, t),
		clockTime = clockTime,
		brightness = lerp(a.brightness, b.brightness, t),
		ambient = a.ambient:Lerp(b.ambient, t),
		outdoorAmbient = a.outdoorAmbient:Lerp(b.outdoorAmbient, t),
		colorShiftTop = a.colorShiftTop:Lerp(b.colorShiftTop, t),
		ccBrightness = lerp(a.ccBrightness, b.ccBrightness, t),
		ccContrast = lerp(a.ccContrast, b.ccContrast, t),
		ccSaturation = lerp(a.ccSaturation, b.ccSaturation, t),
		ccTint = a.ccTint:Lerp(b.ccTint, t),
		bloomIntensity = lerp(a.bloomIntensity, b.bloomIntensity, t),
		bloomSize = lerp(a.bloomSize, b.bloomSize, t),
		bloomThreshold = lerp(a.bloomThreshold, b.bloomThreshold, t),
		atmDensity = lerp(a.atmDensity, b.atmDensity, t),
		atmHaze = lerp(a.atmHaze, b.atmHaze, t),
		atmGlare = lerp(a.atmGlare, b.atmGlare, t),
		atmColor = a.atmColor:Lerp(b.atmColor, t),
		atmDecay = a.atmDecay:Lerp(b.atmDecay, t),
		lampMult = lerp(a.lampMult, b.lampMult, t),
		lampWarmth = lerp(a.lampWarmth, b.lampWarmth, t),
	}
end

-- État cible pour une heure de jeu donnée (bornée aux clés extrêmes).
local function sample(hour: number): Key
	if hour <= KEYS[1].hour then
		return KEYS[1]
	end
	for i = 1, #KEYS - 1 do
		local a, b = KEYS[i], KEYS[i + 1]
		if hour <= b.hour then
			return blend(a, b, (hour - a.hour) / (b.hour - a.hour), false)
		end
	end
	return KEYS[#KEYS]
end

-- Heure « d'ambiance » selon la phase et l'horloge.
local function targetHour(): number
	local phase = ShopState.phase :: string
	local clockHours = ShopState.clock / 60
	if phase == "Preparation" then
		return clockHours + PREPARATION_OFFSET_HOURS
	elseif phase == "Pause" then
		return math.max(PAUSE_HOUR, clockHours)
	elseif phase == "Bilan" or phase == "Faillite" then
		return NIGHT_HOUR
	end
	return clockHours -- Ouvert, Fermeture
end

local function ensureEffect<T>(className: string, name: string): T
	local existing = Lighting:FindFirstChild(name)
	if existing and existing.ClassName == className then
		return existing :: any
	end
	local inst = Instance.new(className :: any)
	inst.Name = name
	inst.Parent = Lighting
	return inst :: any
end

local function isCool(color: Color3): boolean
	return color.B > color.R + 0.02
end

local function registerLight(d: Instance)
	if not d:IsA("Light") or known[d] then
		return
	end
	known[d] = true
	local light = d :: Light
	table.insert(lamps, {
		light = light,
		color = light.Color,
		brightness = light.Brightness,
		warm = not (LAMP_SKIP_COOL and isCool(light.Color)),
	})
end

local function applyLamps(mult: number, warmth: number)
	if math.abs(mult - lastLampMult) < 0.005 and math.abs(warmth - lastLampWarmth) < 0.005 then
		return
	end
	lastLampMult, lastLampWarmth = mult, warmth
	for i = #lamps, 1, -1 do
		local info = lamps[i]
		local light = info.light
		if light.Parent == nil then
			known[light] = nil
			table.remove(lamps, i)
		else
			light.Brightness = info.brightness * mult
			if info.warm then
				light.Color = info.color:Lerp(LAMP_WARM_COLOR, warmth)
			end
		end
	end
end

local function apply(s: Key)
	Lighting.ClockTime = s.clockTime
	Lighting.Brightness = s.brightness
	Lighting.Ambient = s.ambient
	Lighting.OutdoorAmbient = s.outdoorAmbient
	Lighting.ColorShift_Top = s.colorShiftTop
	if cc then
		cc.Brightness = s.ccBrightness
		cc.Contrast = s.ccContrast
		cc.Saturation = s.ccSaturation
		cc.TintColor = s.ccTint
	end
	if bloom then
		bloom.Intensity = s.bloomIntensity
		bloom.Size = s.bloomSize
		bloom.Threshold = s.bloomThreshold
	end
	if atmosphere then
		atmosphere.Density = s.atmDensity
		atmosphere.Haze = s.atmHaze
		atmosphere.Glare = s.atmGlare
		atmosphere.Color = s.atmColor
		atmosphere.Decay = s.atmDecay
	end
	applyLamps(s.lampMult, s.lampWarmth)
end

local function step(dt: number)
	local target = sample(targetHour())
	local cur = current
	if not cur then
		current = target
		apply(target)
		return
	end
	local tau = if os.clock() - phaseChangedAt < PHASE_SMOOTH_DURATION then PHASE_SMOOTH_TAU else SMOOTH_TAU
	local alpha = 1 - math.exp(-dt / tau)
	local nextState = blend(cur, target, alpha, true)
	current = nextState
	apply(nextState)
end

function LightingService.Init()
	if started then
		return
	end
	started = true

	if GEOGRAPHIC_LATITUDE then
		Lighting.GeographicLatitude = GEOGRAPHIC_LATITUDE
	end
	cc = ensureEffect("ColorCorrectionEffect", CC_NAME)
	bloom = ensureEffect("BloomEffect", BLOOM_NAME)
	atmosphere = Lighting:FindFirstChildOfClass("Atmosphere") or ensureEffect("Atmosphere", ATMOSPHERE_NAME)

	local map = workspace:FindFirstChild("Map")
	if map then
		for _, d in map:GetDescendants() do
			registerLight(d)
		end
		map.DescendantAdded:Connect(function(d)
			if d:IsA("Light") then
				registerLight(d)
				lastLampMult = -1 -- force la réapplication
			end
		end)
	else
		warn("[LightingService] Workspace.Map introuvable : lampes non gérées.")
	end

	ShopState.PhaseChanged:Connect(function()
		phaseChangedAt = os.clock()
	end)

	step(0)
	task.spawn(function()
		local last = os.clock()
		while true do
			task.wait(UPDATE_INTERVAL)
			local now = os.clock()
			local ok, err = pcall(step, now - last)
			last = now
			if not ok then
				warn("[LightingService] erreur :", err)
			end
		end
	end)
end

-- Pour les tests : état cible à une heure donnée.
LightingService._Sample = sample

return LightingService
