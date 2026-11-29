--!strict
-- Planche de préparation (spec V1.3 §2) : les articles déposés y restent visibles, rangés en rangée
-- le long de la planche (deuxième rangée au-delà de 4), jusqu'à ce qu'ils partent dans le sac.
-- Planche : Workspace.Map.LEpiSeRit.Boutique.Planche_Preparation (repli : GameConfig.Stations.Preparation.look).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(Shared:WaitForChild("Config"):WaitForChild("GameConfig") :: ModuleScript)

local Util = require(script.Parent.Util)

type Visual = Util.Visual

local Board = {}

local PER_ROW = 4
local SPACING = 0.48
local ROW_GAP = 0.45

type Entry = { productId: string, visual: Visual, source: any? }
local entries: { Entry } = {}

-- Repère du dessus de la planche : X = le long de la planche, Y = haut, Z = profondeur.
function Board.topFrame(): CFrame
	local shop = Util.boutique()
	local plank = shop and shop:FindFirstChild("Planche_Preparation")
	local part: BasePart? = nil
	if plank then
		if plank:IsA("BasePart") then
			part = plank
		elseif plank:IsA("Model") then
			part = Util.largestPart(Util.partsOf(plank))
		end
	end
	if part then
		local p = part :: BasePart
		local top = p.Position + Vector3.new(0, Util.halfHeight(p), 0)
		-- grand axe horizontal de la planche
		local along = if p.Size.X >= p.Size.Z then p.CFrame.RightVector else p.CFrame.LookVector
		along = Vector3.new(along.X, 0, along.Z)
		along = if along.Magnitude > 1e-3 then along.Unit else Vector3.xAxis
		return CFrame.fromMatrix(top, along, Vector3.yAxis, along:Cross(Vector3.yAxis))
	end
	local stations = (GameConfig :: any).Stations
	local look = stations and stations.Preparation and stations.Preparation.look or Vector3.new(31.6, 3.2, -23.4)
	return CFrame.new(look + Vector3.new(0, 0.12, 0))
end

local function slotCF(i: number, n: number, v: Visual): CFrame
	local row = math.floor((i - 1) / PER_ROW)
	local inRow = math.min(n - row * PER_ROW, PER_ROW)
	local col = (i - 1) % PER_ROW
	local x = (col - (inRow - 1) / 2) * SPACING
	local z = (row - 0.5 * math.floor((n - 1) / PER_ROW)) * ROW_GAP
	return Board.topFrame() * CFrame.new(x, v.size.Y / 2 + 0.005, z) * CFrame.Angles(0, (col - 1.5) * 0.08, 0)
end

local function relayout()
	for i, e in entries do
		if e.visual.model.Parent then
			Util.setCenter(e.visual, slotCF(i, #entries, e.visual))
		end
	end
end

-- Emplacement monde du prochain article (pour la trajectoire de dépôt).
function Board.nextSlot(v: Visual): CFrame
	return slotCF(#entries + 1, #entries + 1, v)
end

function Board.add(productId: string, v: Visual, source: any?)
	table.insert(entries, { productId = productId, visual = v, source = source })
	relayout()
end

function Board.has(productId: string): boolean
	for _, e in entries do
		if e.productId == productId then
			return true
		end
	end
	return false
end

-- Retire un article de la planche (sans le détruire) ; nil = le premier.
function Board.take(productId: string?): Visual?
	for i, e in entries do
		if productId == nil or e.productId == productId then
			table.remove(entries, i)
			relayout()
			return e.visual
		end
	end
	return nil
end

function Board.productIds(): { string }
	local out = {}
	for _, e in entries do
		table.insert(out, e.productId)
	end
	return out
end

function Board.remove(productId: string)
	Util.destroy(Board.take(productId))
end

function Board.clear()
	for _, e in entries do
		Util.destroy(e.visual)
	end
	table.clear(entries)
end

return Board
