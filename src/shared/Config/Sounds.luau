--!strict
-- Bruitages de L'Epi Se Rit (V1).
-- Sources : assets/audio/<nom>.mp3, générés avec ElevenLabs (Sound Effects v2), flow « EpiSeRit - bruitages V1 », le 2026-11-30.
-- id = "" : asset pas encore envoyé sur Roblox (le dossier assets/audio doit être approuvé dans
-- Assistant Settings -> MCP Permissions). Le code appelant doit ignorer un son dont l'id est vide.
-- volume : valeur de Sound.Volume (0–10, 0.5 par défaut) ; ambiance volontairement basse.
-- group : SoundGroup conseillé ("Ambiance", "Effets", "Interface").

export type SoundDef = {
	id: string,
	volume: number,
	looped: boolean,
	group: string,
}

local Sounds: { [string]: SoundDef } = {
	ambiance_halle = { id = "", volume = 0.2, looped = true, group = "Ambiance" }, -- 20 s, boucle
	trancheuse = { id = "", volume = 0.4, looped = true, group = "Effets" }, -- 4 s, boucle (moteur + lame)
	tranche = { id = "", volume = 0.5, looped = false, group = "Effets" }, -- 1 s
	balance_bip = { id = "", volume = 0.4, looped = false, group = "Effets" }, -- 0,5 s
	papier_froisse = { id = "", volume = 0.5, looped = false, group = "Effets" }, -- 1,5 s
	sac_kraft = { id = "", volume = 0.5, looped = false, group = "Effets" }, -- 1,5 s
	tpe = { id = "", volume = 0.45, looped = false, group = "Effets" }, -- 2 s (bip + ticket)
	clochette = { id = "", volume = 0.45, looped = false, group = "Effets" }, -- 1 s
	four_ding = { id = "", volume = 0.45, looped = false, group = "Effets" }, -- 1 s
	rideau = { id = "", volume = 0.5, looped = false, group = "Effets" }, -- 3 s
	ui_clic = { id = "", volume = 0.3, looped = false, group = "Interface" }, -- 0,5 s
	ui_succes = { id = "", volume = 0.35, looped = false, group = "Interface" }, -- 1 s
	ui_erreur = { id = "", volume = 0.35, looped = false, group = "Interface" }, -- 1 s
}

return Sounds
