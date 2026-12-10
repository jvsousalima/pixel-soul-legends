--!strict
--[[
	Roteiro de teste ao vivo (cliente). SÓ existe no place gerado por tests/studio/build.luau.
	Tudo passa pelos Remotes reais do jogo; o Output mostra [LIVE] PASS/FAIL e um resumo no fim.
]]

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local GameConstants = require("@game/ReplicatedStorage/Shared/Constants/GameConstants")
local HeroCatalog = require("@game/ReplicatedStorage/Shared/Constants/HeroCatalog")

local STARTER_PACK_ID = 900000001

local remotes = ReplicatedStorage:WaitForChild(GameConstants.Network.RemoteFolderName, 30) :: any
local admin = ReplicatedStorage:WaitForChild("PSLLiveTest", 30) :: any
assert(remotes ~= nil and admin ~= nil, "servidor não iniciou")

local passed, failed = 0, 0
local function check(name: string, condition: boolean, detail: any?)
	if condition then
		passed += 1
		print("[LIVE] PASS " .. name)
	else
		failed += 1
		warn("[LIVE] FAIL " .. name .. " | " .. if detail ~= nil then HttpService:JSONEncode(detail) else "")
	end
end

local function section(title: string)
	print("[LIVE] --- " .. title)
end

local function request(name: string, payload: any): any
	return (remotes:WaitForChild(name) :: RemoteFunction):InvokeServer(payload)
end

local function tx(): string
	return (string.gsub(HttpService:GenerateGUID(false), "-", ""))
end

local function snapshot(): any
	return admin:InvokeServer("Snapshot")
end

local function count(map: any): number
	local total = 0
	for _ in map do
		total += 1
	end
	return total
end

local function waitUntil(timeoutSeconds: number, condition: () -> boolean): boolean
	local deadline = os.clock() + timeoutSeconds
	while not condition() do
		if os.clock() > deadline then
			return false
		end
		task.wait()
	end
	return true
end

-- Gravação dos ServerEvents.
local log: { [string]: { any } } = {}
for _, name in
	{
		"ProfileReady",
		"ProfilePatch",
		"SessionUpdate",
		"BattleStart",
		"CombatTick",
		"Notify",
		"RewardPopup",
		"BadgeAwarded",
	}
do
	log[name] = {}
	local remote = remotes:WaitForChild(name) :: RemoteEvent
	remote.OnClientEvent:Connect(function(payload: any)
		table.insert(log[name], payload)
	end)
end

type BattleReport = {
	Ended: boolean,
	Victory: boolean,
	Reward: any,
	Stars: number,
	Seconds: number,
	Packets: number,
	Events: { [string]: number },
	TelegraphSeconds: { number },
	MaxEventsInPacket: number,
}

-- Acompanha uma batalha pelo stream de CombatTick. onEvent pode reagir (ex.: Ultimate no Telegraph).
local function watchBattle(battleId: string, timeoutSeconds: number, onEvent: ((event: any) -> ())?): BattleReport
	local report: BattleReport = {
		Ended = false,
		Victory = false,
		Reward = nil,
		Stars = 0,
		Seconds = 0,
		Packets = 0,
		Events = {},
		TelegraphSeconds = {},
		MaxEventsInPacket = 0,
	}
	local startedAt = os.clock()
	local cursor = 1
	local telegraphAt = 0
	while not report.Ended and os.clock() - startedAt < timeoutSeconds do
		local packet = log.CombatTick[cursor]
		if packet == nil then
			task.wait()
		else
			cursor += 1
			if packet.BattleId == battleId then
				report.Packets += 1
				report.MaxEventsInPacket = math.max(report.MaxEventsInPacket, #packet.Events)
				for _, event in packet.Events do
					report.Events[event.Kind] = (report.Events[event.Kind] or 0) + 1
					if event.Kind == "Telegraph" then
						telegraphAt = os.clock()
						table.insert(report.TelegraphSeconds, event.WindowTicks * GameConstants.Combat.TickSeconds)
					elseif event.Kind == "Interrupted" then
						print(string.format("[LIVE] interrompido %.2f s após o telegraph", os.clock() - telegraphAt))
					elseif event.Kind == "BattleEnd" then
						report.Ended = true
						report.Victory = event.Victory
						report.Reward = event.Reward
						report.Stars = event.Stars
					end
					if onEvent ~= nil then
						onEvent(event)
					end
				end
			end
		end
	end
	report.Seconds = os.clock() - startedAt
	return report
end

-- =====================================================================
section("Boot, perfil mock e onboarding")
local initial = request("GetInitialState", {})
check("GetInitialState Ok", initial.Ok == true, initial)
local state = initial.Data.Profile
check(
	"ProfileReady recebido",
	waitUntil(5, function()
		return #log.ProfileReady > 0
	end)
)
check("moedas iniciais 500/300", state.Currencies.Gold == 500 and state.Currencies.BoundGems == 300, state.Currencies)
check("3 heróis iniciais", count(state.Inventory.Heroes) == 3, state.Inventory.Heroes)
local roles: { [string]: boolean } = {}
for slot = 1, 3 do
	local hero = state.Inventory.Heroes[state.Team.HeroUids[slot]]
	check(`slot {slot} equipado e Soulbound`, hero ~= nil and hero.IsSoulbound == true and not hero.IsPaidOrigin, hero)
	if hero ~= nil then
		roles[HeroCatalog.ById[hero.HeroId].Role] = true
	end
end
check("Tank + DPS + Support", roles.Tank == true and roles.DPS == true and roles.Support == true, roles)
check("slot 4 livre", state.Team.HeroUids[4] == "", state.Team)
check(
	"popup da equipe inicial",
	waitUntil(5, function()
		return log.RewardPopup[1] ~= nil and log.RewardPopup[1].Source == "StarterPack"
	end),
	log.RewardPopup
)
check("Trust/AntiFarm não vazam", state.Trust == nil and state.AntiFarm == nil)
check(
	"política resolvida",
	waitUntil(10, function()
		local last = log.SessionUpdate[#log.SessionUpdate]
		return initial.Data.Session.Policy.Resolved == true or (last ~= nil and last.Policy.Resolved == true)
	end),
	initial.Data.Session
)

-- =====================================================================
section("Validação de rede")
local function expectError(name: string, response: any, code: string)
	check(name, response.Ok == false and response.Error == code, response)
end
expectError("payload nil", request("StartBattle", nil), "InvalidPayload")
expectError("NaN na velocidade", request("UpdateSettings", { BattleSpeed = 0 / 0 }), "InvalidPayload")
expectError("chave extra", request("UpdateSettings", { AutoBattle = true, Hack = 1 }), "InvalidPayload")
expectError("3x sem gamepass", request("UpdateSettings", { BattleSpeed = 3 }), "RequirementNotMet")
expectError("pular estágio", request("StartBattle", { StageId = "story_1_5" }), "Locked")
expectError("herói de outra conta", request("SetTeam", { HeroUids = { "h999", "", "", "" }, PetUid = "" }), "NotFound")
expectError("dummy em servidor público", request("SetTrainingDummy", { Enabled = true }), "RequirementNotMet")

-- =====================================================================
section("Primeira batalha (1x, Auto ligado)")
check("AutoContinue desligado", request("UpdateSettings", { AutoContinue = "Off" }).Ok == true)
task.wait(1)
local first = request("StartBattle", { StageId = "story_1_1" })
check("StartBattle 1_1", first.Ok == true, first)
task.wait(2) -- recarrega o token bucket do StartBattle (0,5/s)
expectError("batalha dupla recusada", request("StartBattle", { StageId = "story_1_1" }), "Busy")
local firstReport = watchBattle(first.Data.BattleId, 120)
print("[LIVE] 1_1: " .. HttpService:JSONEncode(firstReport))
check("time inicial vence o 1_1", firstReport.Ended and firstReport.Victory, firstReport)
task.wait(1)
local afterFirst = snapshot()
check("470 BoundGems após a 1ª vitória", afterFirst.Currencies.BoundGems == 470, afterFirst.Currencies)
check("badge FirstVictory", afterFirst.Badges.Awarded.FirstVictory ~= nil, afterFirst.Badges)
check("evento BadgeAwarded", log.BadgeAwarded[1] ~= nil and log.BadgeAwarded[1].BadgeKey == "FirstVictory")
check("estágio 1 registrado", afterFirst.Account.HighestStageCleared == 1, afterFirst.Account)

-- =====================================================================
section("Primeiro Summon 10x")
local summonPayload = { BannerId = "standard", Count = 10, Currency = "BoundGems", TxId = tx() }
local summon = request("Summon", summonPayload)
check("Summon 10x Ok", summon.Ok == true and #summon.Data.Drops == 10, summon)
local replay = request("Summon", summonPayload)
check(
	"mesmo TxId devolve a mesma resposta",
	replay.Ok == true and replay.Data.Drops[1].Uid == summon.Data.Drops[1].Uid,
	replay
)
summonPayload.Count = 1
expectError("TxId reusado com outro payload", request("Summon", summonPayload), "Duplicate")
task.wait(2)
local afterSummon = snapshot()
check("um único débito", afterSummon.Gacha.TotalSummons == 10, afterSummon.Gacha)
check("13 heróis", count(afterSummon.Inventory.Heroes) == 13, count(afterSummon.Inventory.Heroes))
check("badge FirstSummon", afterSummon.Badges.Awarded.FirstSummon ~= nil)
print("[LIVE] moedas após o 10x: " .. HttpService:JSONEncode(afterSummon.Currencies))
local premium = request("Summon", { BannerId = "standard", Count = 1, Currency = "PremiumGems", TxId = tx() })
check(
	"PremiumGems sem saldo ou restrito",
	premium.Ok == false and (premium.Error == "InsufficientFunds" or premium.Error == "PolicyRestricted"),
	premium
)

-- =====================================================================
section("Time, level-up, login e missões")
local fourth = ""
for uid in afterSummon.Inventory.Heroes do
	if table.find(afterSummon.Team.HeroUids, uid) == nil then
		fourth = uid
		break
	end
end
local heroUids = table.clone(afterSummon.Team.HeroUids)
heroUids[4] = fourth
local setTeam = request("SetTeam", { HeroUids = heroUids, PetUid = "" })
check("SetTeam com 4 heróis", setTeam.Ok == true and setTeam.Data.HeroUids[4] == fourth, setTeam)
local levelUp = request("LevelUpHero", { HeroUid = heroUids[2], Levels = 1, TxId = tx() })
check("LevelUpHero", levelUp.Ok == true and levelUp.Data.Level == 2, levelUp)
expectError("vender herói equipado", request("SellUnits", { Uids = { heroUids[1] }, TxId = tx() }), "Locked")
local login = request("ClaimDailyLogin", {})
check("login diário", login.Ok == true, login)
expectError("login diário repetido", request("ClaimDailyLogin", {}), "AlreadyClaimed")
check("missões diárias sorteadas", count(snapshot().Quests.Daily) > 0)

-- =====================================================================
section("Chefe 1_10: Telegraph + Interrupt manual")
check("Auto desligado, 2x", request("UpdateSettings", { AutoBattle = false, BattleSpeed = 2 }).Ok == true)
-- Só os 3 heróis iniciais: o 4º veio do Summon e mudaria o resultado a cada execução.
heroUids[4] = ""
check("time só com os iniciais", request("SetTeam", { HeroUids = heroUids, PetUid = "" }).Ok == true)
admin:InvokeServer("PrepareBoss", 16)
local bossTeam = snapshot().Inventory.Heroes
local interruptSlots: { number } = {}
local supportSlots: { [number]: boolean } = {}
for slot = 1, 3 do
	if HeroCatalog.ById[bossTeam[heroUids[slot]].HeroId].Ultimate.CanInterrupt then
		table.insert(interruptSlots, slot)
	else
		supportSlots[slot] = true
	end
end
check("há herói com Interrupt no time", #interruptSlots > 0)
local boss = request("StartBattle", { StageId = "story_1_10" })
check("StartBattle 1_10", boss.Ok == true, boss)
local useUltimate = remotes:WaitForChild("UseUltimate") :: RemoteEvent
local energy: { [number]: number } = {}
local ultimatesSent = 0
local bossReport = watchBattle(boss.Data.BattleId, 200, function(event)
	if event.Kind == "Energy" then
		energy[event.Slot] = event.Energy
		-- Como um jogador faria: cura/escudo assim que carregam; a Ultimate de Interrupt fica guardada.
		if supportSlots[event.Slot] and event.Energy >= GameConstants.Combat.MaxEnergy then
			useUltimate:FireServer({ BattleId = boss.Data.BattleId, Slot = event.Slot })
		end
	elseif event.Kind == "Telegraph" then
		for _, slot in interruptSlots do
			if (energy[slot] or 0) >= GameConstants.Combat.MaxEnergy then
				useUltimate:FireServer({ BattleId = boss.Data.BattleId, Slot = slot })
				ultimatesSent += 1
				break
			end
		end
	end
end)
print("[LIVE] 1_10: " .. HttpService:JSONEncode(bossReport))
check("chefe telegrafou", #bossReport.TelegraphSeconds > 0, bossReport)
check("janela de 2 s mesmo a 2x", bossReport.TelegraphSeconds[1] == 2, bossReport.TelegraphSeconds)
check("Interrupt aplicado", ultimatesSent > 0 and (bossReport.Events.Interrupted or 0) > 0, {
	Sent = ultimatesSent,
	Report = bossReport,
})
check("batalha do chefe terminou", bossReport.Ended, bossReport)
task.wait(1)
local afterBoss = snapshot()
check("InterruptsLanded contado", afterBoss.Stats.InterruptsLanded > 0, afterBoss.Stats)
if bossReport.Victory then
	check("capítulo 1 concluído + badge", afterBoss.Badges.Awarded.Chapter1 ~= nil, afterBoss.Account)
end

-- =====================================================================
section("Auto-Continue e Retreat")
task.wait(GameConstants.Combat.ResultScreenSeconds + 1) -- passa a tela de resultado do chefe
check("Repeat ligado", request("UpdateSettings", { AutoBattle = true, AutoContinue = "Repeat" }).Ok == true)
task.wait(2)
local startsBefore = #log.BattleStart
local loopBattle = request("StartBattle", { StageId = "story_1_1" })
check("StartBattle em Repeat", loopBattle.Ok == true, loopBattle)
local loopReport = watchBattle(loopBattle.Data.BattleId, 90)
check("vitória repetida", loopReport.Victory, loopReport)
check(
	"servidor iniciou a próxima batalha sozinho",
	waitUntil(10, function()
		return #log.BattleStart > startsBefore
	end)
)
local nextBattle = log.BattleStart[#log.BattleStart]
if nextBattle ~= nil then
	check("Retreat Ok", request("RetreatBattle", { BattleId = nextBattle.BattleId }).Ok == true)
	local startsAfterRetreat = #log.BattleStart
	task.wait(6)
	check("Retreat cancela o Auto-Continue", #log.BattleStart == startsAfterRetreat)
end

-- =====================================================================
section("Offline")
admin:InvokeServer("SimulateOffline", 3600)
local offline = request("ClaimOfflineRewards", {})
check("1 h offline rende ouro", offline.Ok == true and (offline.Data.Gold or 0) > 0, offline)
print("[LIVE] 1 h offline: " .. HttpService:JSONEncode(offline))
expectError("offline repetido", request("ClaimOfflineRewards", {}), "RequirementNotMet")

-- =====================================================================
section("Starter Pack (recibos simulados)")
local function receipt(purchaseId: string): string
	return admin:InvokeServer("Receipt", { PurchaseId = purchaseId, ProductId = STARTER_PACK_ID })
end
local beforePack = snapshot()
local firstReceiptAt = os.clock()
local firstReceipt = receipt("live-1")
print(string.format("[LIVE] 1º recibo: %s em %.1f s", firstReceipt, os.clock() - firstReceiptAt))
check("1º recibo confirmado", firstReceipt == "PurchaseGranted", firstReceipt)
local afterPack = snapshot()
check(
	"1º recibo: +1.200 PremiumGems e +25.000 Ouro",
	afterPack.Currencies.PremiumGems - beforePack.Currencies.PremiumGems == 1200
		and afterPack.Currencies.Gold - beforePack.Currencies.Gold == 25000,
	afterPack.Currencies
)
check("compra registrada no perfil", afterPack.Monetization.ShopPurchases.starter_pack == 1, afterPack.Monetization)
local lastMonetization: any = nil
for _, patch in log.ProfilePatch do
	if patch.Section == "Monetization" then
		lastMonetization = patch.Value
	end
end
check(
	"cliente recebe o registro para esconder a oferta",
	lastMonetization ~= nil and lastMonetization.ShopPurchases.starter_pack == 1,
	lastMonetization
)
check("reenvio do mesmo recibo confirmado", receipt("live-1") == "PurchaseGranted")
check("reenvio não credita de novo", snapshot().Currencies.PremiumGems == afterPack.Currencies.PremiumGems)
check("2º recibo não fica pendente", receipt("live-2") == "PurchaseGranted")
local afterSecond = snapshot()
check(
	"2º recibo: +1.050 PremiumGems, sem ouro",
	afterSecond.Currencies.PremiumGems - afterPack.Currencies.PremiumGems == 1050
		and afterSecond.Currencies.Gold == afterPack.Currencies.Gold,
	afterSecond.Currencies
)

-- =====================================================================
section("Códigos")
local function redeem(code: string): any
	local response = request("RedeemCode", { Code = code, TxId = tx() })
	while response.Ok == false and response.Error == "RateLimited" do
		task.wait(3)
		response = request("RedeemCode", { Code = code, TxId = tx() })
	end
	return response
end
local beforeCode = snapshot().Currencies
local code = redeem("pixelsoul")
check("PIXELSOUL (minúsculas aceitas)", code.Ok == true and code.Data.BoundGems == 300, code)
check("recompensa creditada", snapshot().Currencies.BoundGems == beforeCode.BoundGems + 300)
expectError("código repetido", redeem("PIXELSOUL"), "AlreadyClaimed")
expectError("código de marco exige nível", redeem("SOULRISE55"), "RequirementNotMet")
local lastWrong: any = nil
for attempt = 1, 5 do
	lastWrong = redeem("ERRADO" .. tostring(attempt))
end
expectError("5 erros bloqueiam", lastWrong, "Cooldown")
expectError("bloqueio vale para código válido", redeem("LAUNCHDAY"), "Cooldown")
check("bloqueio gravado no perfil", (snapshot().Cooldowns.code_block or 0) > os.time())

-- =====================================================================
section("Fim")
local final = snapshot()
print("[LIVE] badges: " .. HttpService:JSONEncode(final.Badges.Awarded))
print("[LIVE] trust: " .. HttpService:JSONEncode(final.Trust))
print("[LIVE] tempo ativo: " .. tostring(final.Account.ActivePlaySeconds))
print(string.format("[LIVE] RESULTADO: %d PASS, %d FAIL", passed, failed))
