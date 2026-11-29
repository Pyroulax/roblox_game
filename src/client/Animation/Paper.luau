--!strict
-- Feuille de papier boucher locale : un panneau central + 4 rabats (gauche/droite pleine longueur,
-- avant/arrière). `fold` fait pivoter les rabats par-dessus le contenu, puis la feuille est
-- remplacée par un paquet (Assets.Props.PapierBoucher, repli : paquet simple) avec un petit « pop ».

local Util = require(script.Parent.Util)

type Job = Util.Job
type Visual = Util.Visual

local Paper = {}

local PAPER_COLOR = Color3.fromRGB(222, 196, 160) -- papier boucher kraft, visible sur le plan blanc
local PAPER_EDGE = Color3.fromRGB(208, 180, 142)
local THICK = 0.012

export type Sheet = {
	model: Model,
	size: Vector2, -- largeur (X), profondeur (Z)
	setCFrame: (cf: CFrame) -> (), -- repère de la feuille (centre, Y = haut)
	getCFrame: () -> CFrame,
	setFold: (progress: number, contentHeight: number) -> (),
	fold: (job: Job, contentHeight: number, stageDuration: number?) -> boolean,
	toPacket: (job: Job, productId: string?) -> Visual?,
	destroy: () -> (),
}

type Flap = {
	part: BasePart,
	hinge: CFrame, -- charnière dans le repère de la feuille (X = axe de rotation)
	offset: CFrame, -- centre du rabat relatif à la charnière (à plat)
	angle: number,
	lift: number,
}

function Paper.new(width: number, depth: number, cf: CFrame): Sheet
	local model = Instance.new("Model")
	model.Name = "FeuilleBoucher"
	local cw, cd = width * 0.5, depth * 0.5
	local center = Util.part(Vector3.new(cw, THICK, cd), PAPER_COLOR, { Name = "Centre" })
	center.Parent = model
	model.PrimaryPart = center

	local flaps: { Flap } = {}
	local function addFlap(name: string, size: Vector3, hinge: CFrame, offset: CFrame)
		local p = Util.part(size, if (name == "Gauche" or name == "Droite") then PAPER_COLOR else PAPER_EDGE, { Name = name })
		p.Parent = model
		table.insert(flaps, { part = p, hinge = hinge, offset = offset, angle = 0, lift = 0 })
	end
	-- Rabats gauche/droite : pleine profondeur, largeur w/4, charnière sur les bords du centre.
	-- Charnière : repère dont l'axe X est l'axe de rotation ; le rabat s'étend vers -Z (local).
	addFlap(
		"Gauche",
		Vector3.new(width * 0.25, THICK, depth),
		CFrame.new(-cw / 2, 0, 0) * CFrame.Angles(0, math.pi / 2, 0),
		CFrame.new(0, 0, -width * 0.125)
	)
	addFlap(
		"Droite",
		Vector3.new(width * 0.25, THICK, depth),
		CFrame.new(cw / 2, 0, 0) * CFrame.Angles(0, -math.pi / 2, 0),
		CFrame.new(0, 0, -width * 0.125)
	)
	addFlap("Avant", Vector3.new(cw, THICK, depth * 0.25), CFrame.new(0, 0, cd / 2) * CFrame.Angles(0, math.pi, 0), CFrame.new(0, 0, -depth * 0.125))
	addFlap("Arriere", Vector3.new(cw, THICK, depth * 0.25), CFrame.new(0, 0, -cd / 2), CFrame.new(0, 0, -depth * 0.125))

	-- Les rabats gauche/droite ont leur grande dimension le long de la charnière : on corrige
	-- l'orientation du rabat dans le repère de la charnière.
	for _, f in flaps do
		if f.part.Name == "Gauche" or f.part.Name == "Droite" then
			f.offset = f.offset * CFrame.Angles(0, math.pi / 2, 0)
		end
	end

	model.Parent = Util.visualsFolder()
	for _, p in Util.partsOf(model) do
		p.CastShadow = false
	end

	local frame = cf
	local function layout()
		center.CFrame = frame * CFrame.new(0, THICK / 2, 0)
		for _, f in flaps do
			-- rotation autour de X de la charnière : 0 = à plat, pi = replié par-dessus
			local h = frame * CFrame.new(0, THICK / 2 + f.lift, 0) * f.hinge * CFrame.Angles(f.angle, 0, 0)
			f.part.CFrame = h * f.offset
		end
	end
	layout()

	local sheet: Sheet
	sheet = {
		model = model,
		size = Vector2.new(width, depth),
		setCFrame = function(c: CFrame)
			frame = c
			layout()
		end,
		getCFrame = function()
			return frame
		end,
		setFold = function(progress: number, contentHeight: number)
			-- 0..1 : rabats gauche/droite ; 1..2 : avant/arrière
			for stage, pair in { { 1, 2 }, { 3, 4 } } do
				local a = Util.easeInOut(math.clamp(progress - (stage - 1), 0, 1))
				for _, idx in pair do
					local f = flaps[idx]
					f.angle = math.pi * a
					-- le rabat s'élève pour passer par-dessus le contenu, puis se pose
					f.lift = math.sin(a * math.pi * 0.5) * (contentHeight + THICK * (stage + 1))
				end
			end
			layout()
		end,
		fold = function(job: Job, contentHeight: number, stageDuration: number?): boolean
			for stage = 1, 2 do
				local ok = job:tween(stageDuration or 0.4, function(a)
					sheet.setFold(stage - 1 + a, contentHeight)
				end, Util.linear)
				if not ok then
					return false
				end
				if not job:wait(0.06) then
					return false
				end
			end
			return true
		end,
		toPacket = function(job: Job, productId: string?): Visual?
			local packet = Util.packetVisual(productId)
			if not packet then
				return nil
			end
			local base = frame * CFrame.new(0, 0, 0)
			local full = packet.model:GetScale()
			Util.scale(packet, full * 0.85)
			Util.setBottom(packet, base)
			model:Destroy()
			job:tween(0.22, function(a)
				local s = 0.85 + 0.15 * Util.easeOutBack(a)
				Util.scale(packet, full * s)
				Util.setBottom(packet, base)
			end, Util.linear)
			return packet
		end,
		destroy = function()
			model:Destroy()
		end,
	}
	return sheet
end

return Paper
