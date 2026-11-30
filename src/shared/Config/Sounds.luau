--!strict
-- Bruitages de L'Epi Se Rit (V1).
-- Sources : assets/audio/<nom>.mp3, générés avec ElevenLabs (Sound Effects v2), flow « EpiSeRit - bruitages V1 », le 2026-11-30.
-- Assets Roblox « EpiSeRit_<nom> » envoyés le 2026-11-30 (compte 7065238535), modération « Reviewing » à l'envoi.
-- Un son dont l'id est vide est ignoré par le code appelant.
-- volume : valeur de Sound.Volume (0–10, 0.5 par défaut) ; ambiance volontairement basse.
-- group : SoundGroup conseillé ("Ambiance", "Effets", "Interface").

export type SoundDef = {
	id: string,
	volume: number,
	looped: boolean,
	group: string,
}

local Sounds: { [string]: SoundDef } = {
	ambiance_halle = { id = "rbxassetid://115611585132272", volume = 0.2, looped = true, group = "Ambiance" }, -- 20 s, boucle
	trancheuse = { id = "rbxassetid://115507929109884", volume = 0.4, looped = true, group = "Effets" }, -- 4 s, boucle (moteur + lame)
	tranche = { id = "rbxassetid://133809148292930", volume = 0.5, looped = false, group = "Effets" }, -- 1 s
	balance_bip = { id = "rbxassetid://127904132509391", volume = 0.4, looped = false, group = "Effets" }, -- 0,5 s
	papier_froisse = { id = "rbxassetid://93272890791243", volume = 0.5, looped = false, group = "Effets" }, -- 1,5 s
	sac_kraft = { id = "rbxassetid://116997192204613", volume = 0.5, looped = false, group = "Effets" }, -- 1,5 s
	tpe = { id = "rbxassetid://88671347952718", volume = 0.45, looped = false, group = "Effets" }, -- 2 s (bip + ticket)
	clochette = { id = "rbxassetid://114311864253250", volume = 0.45, looped = false, group = "Effets" }, -- 1 s
	four_ding = { id = "rbxassetid://77700031491861", volume = 0.45, looped = false, group = "Effets" }, -- 1 s
	rideau = { id = "rbxassetid://137515727075455", volume = 0.5, looped = false, group = "Effets" }, -- 3 s
	ui_clic = { id = "rbxassetid://97343874724543", volume = 0.3, looped = false, group = "Interface" }, -- 0,5 s
	ui_succes = { id = "rbxassetid://99903284299734", volume = 0.35, looped = false, group = "Interface" }, -- 1 s
	ui_erreur = { id = "rbxassetid://80682016922873", volume = 0.35, looped = false, group = "Interface" }, -- 1 s
}

return Sounds
