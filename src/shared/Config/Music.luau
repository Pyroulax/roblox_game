--!strict
-- Musique de fond : playlist de pistes APM Music de la bibliothèque Roblox (créateur « APMOfficial »),
-- gratuites et sous licence pour les expériences Roblox. Rien n'est importé : les ids sont lus directement.
-- Choisies le 2026-11-30 à la demande de l'utilisateur (« n'importe quelle musique, dans Roblox ou ElevenLabs »).

export type Track = { id: string, name: string }

local Music = {
	Volume = 0.22, -- volume de chaque piste (la musique reste sous les bruitages)
	GroupVolume = 0.8, -- SoundGroup « Musique »
	FadeSeconds = 2,
	GapSeconds = 3, -- silence entre deux pistes
	BilanFactor = 0.6, -- volume pendant le bilan (part du volume normal)
	Tracks = {
		{ id = "rbxassetid://1839408249", name = "Italian Accordion" },
		{ id = "rbxassetid://1840225468", name = "Pavement Cafe" },
		{ id = "rbxassetid://135219478899202", name = "Da Sempre" },
		{ id = "rbxassetid://101020467354087", name = "Due Amici" },
	} :: { Track },
}

return Music
