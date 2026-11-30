--!strict
-- EMBALLER (MiniGameStart wrap -> ActionPlayed wrap) : c'est le joueur qui emballe.
-- Le joueur est placé devant la planche ; la portion ouverte (tranches ou morceau sur sa feuille)
-- est posée sur une feuille de papier boucher neuve ; chaque bonne flèche du mini-jeu plie un rabat
-- (Animation.WrapFold, appelé par l'interface) ; à la validation, le paquet fermé revient en main,
-- puis l'animation « Poser » l'installe sur la planche.

local Util = require(script.Parent.Util)
local Held = require(script.Parent.Held)
local Board = require(script.Parent.Board)
local Paper = require(script.Parent.Paper)
local Gestures = require(script.Parent.Gestures)
local Placement = require(script.Parent.Placement)

type Visual = Util.Visual

local Wrap = {}

type State = {
	productId: string,
	sheet: Paper.Sheet,
	content: Visual?,
	source: any?,
	height: number,
	frame: CFrame,
	done: boolean,
}

local state: State? = nil

function Wrap.start(payload: { [string]: any })
	local productId = if type(payload.productId) == "string" then payload.productId else nil
	if not productId then
		return
	end
	local pid = productId :: string
	Util.run("wrap", function(job)
		local token = Placement.lock("Preparation")
		job:add(function()
			Placement.release(token)
		end)
		local content, source = Held.take(pid)
		local top = Board.topFrame()
		-- feuille au bord avant de la planche (côté patron), à plat
		local frame = top * CFrame.new(0, 0.01, 0.25)
		local w = 1.2
		if content then
			local c = content :: Visual
			w = math.clamp(math.max(c.size.X, c.size.Z) * 1.4 + 0.25, 0.9, 1.8)
		end
		local sheet = Paper.new(w, w * 0.8, frame)
		job:add(sheet.model)
		local s: State = {
			productId = pid,
			sheet = sheet,
			content = content,
			source = source,
			height = if content then (content :: Visual).size.Y + 0.02 else 0.1,
			frame = frame,
			done = false,
		}
		state = s
		job:add(function()
			-- annulation / fin : si rien n'a été validé, la portion revient en main
			if state == s then
				state = nil
			end
			if not s.done and s.content and (s.content :: Visual).model.Parent then
				Held.add(pid, s.content :: Visual, s.source)
			end
		end)
		if content then
			local c = content :: Visual
			if not Gestures.fly(job, c, function()
				return frame * CFrame.new(0, c.size.Y / 2 + 0.02, 0)
			end, 0.4, 0.18, Util.easeInOut) then
				return
			end
		end
		-- attend le résultat (ou l'annulation)
		job:waitUntil(function()
			return s.done
		end, 90)
	end)
end

-- Progression du pliage (0..1), appelée par l'interface à chaque bonne flèche.
function Wrap.fold(progress: number)
	local s = state
	if not s or s.done then
		return
	end
	local target = math.clamp(progress, 0, 1) * 2
	local job = Util.get("wrap")
	if job then
		local from = (s :: any).current or 0
		;(s :: any).current = target
		job:spawn(function()
			job:tween(0.18, function(a)
				s.sheet.setFold(from + (target - from) * a, s.height)
			end, Util.easeOut)
		end)
	else
		s.sheet.setFold(target, s.height)
	end
end

-- Validation serveur : le paquet fermé remplace feuille + portion et revient en main
-- (immédiatement, car l'action « deposit » suit aussitôt).
function Wrap.result(payload: { [string]: any })
	local s = state
	local pid = if type(payload.productId) == "string" then payload.productId else nil
	if not s or not pid or s.productId ~= pid then
		return
	end
	s.done = true
	s.sheet.setFold(2, s.height)
	if s.content then
		Util.destroy(s.content)
	end
	local packet = Util.packetVisual(pid)
	s.sheet.destroy()
	if packet then
		Util.setBottom(packet, s.frame)
		Held.add(pid, packet, s.source)
	end
	state = nil
	Util.cancel("wrap")
end

function Wrap.cancel()
	local s = state
	if s and not s.done then
		Util.cancel("wrap") -- le nettoyage du job rend la portion
	end
end

return Wrap
