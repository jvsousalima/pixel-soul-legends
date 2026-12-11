--!strict
--[[
	BattleAdmission.luau — Decisão pura: aceitar ou recusar um BattleStart recebido por evento.

	O Auto-Continue de um estágio que o jogador já abandonou deve ser recusado (StayInLobby). Mas batalhas
	de modo (Raid dos membros não-líderes, World Boss, PvP, Infinito) chegam só por evento e precisam entrar
	mesmo com StayInLobby = true. Sem Instances: roda no Lune (tests/a5_battle_admission.spec.luau).
]]

export type Input = {
	StayInLobby: boolean,
	InRaidRoom: boolean, -- há RaidRoomUpdate com sala (qualquer estado)
	ExpectingModeBattle: boolean, -- o jogador acabou de pedir uma batalha de modo e a janela não expirou
}

local BattleAdmission = {}

function BattleAdmission.Accept(input: Input): boolean
	if not input.StayInLobby then
		return true
	end
	return input.InRaidRoom or input.ExpectingModeBattle
end

-- O RaidProgress guardado antes de haver batalha só vale por pouco tempo.
function BattleAdmission.IsFresh(receivedAt: number, now: number, maxAgeSeconds: number): boolean
	return now - receivedAt <= maxAgeSeconds and now >= receivedAt
end

return table.freeze(BattleAdmission)
