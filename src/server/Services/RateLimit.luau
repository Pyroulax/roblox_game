--!strict
-- Limitation de débit simple (seau à jetons) par joueur et par clé de remote.

local RateLimit = {}

type Bucket = { tokens: number, last: number }

local buckets: { [Player]: { [string]: Bucket } } = {}

-- ratePerSecond : jetons regagnés par seconde ; burst : réserve maximale.
function RateLimit.Allow(player: Player, key: string, ratePerSecond: number, burst: number): boolean
	local perPlayer = buckets[player]
	if not perPlayer then
		perPlayer = {}
		buckets[player] = perPlayer
	end
	local now = os.clock()
	local b = perPlayer[key]
	if not b then
		b = { tokens = burst, last = now }
		perPlayer[key] = b
	end
	b.tokens = math.min(burst, b.tokens + (now - b.last) * ratePerSecond)
	b.last = now
	if b.tokens < 1 then
		return false
	end
	b.tokens -= 1
	return true
end

function RateLimit.Clear(player: Player)
	buckets[player] = nil
end

return RateLimit
