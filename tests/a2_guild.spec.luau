--!strict
--[[
	Testes de Guildas — núcleo (Agente 2, Wave 3) — rodar com: lune run tests/a2_guild.spec.luau

	Cobre: catálogo puro (nome/tag/bloqueio/semana), fallback de store em memória, filtro de texto (falha recusa),
	criação (sink de 50.000 Gold tudo-ou-nada, TxId duplicado, nome/tag duplicados case-insensitive, store fora do ar),
	permissões de cada papel em cada ação, convites (expiração), limite de 30 membros, sucessão do líder, guilda vazia
	que some e libera o nome, cooldown de reentrada (anti hop), cross-server com store compartilhado, busca e badge.
]]

local Loader = (require :: any)("./support/world_loader")
local GameConstants = require("../src/shared/Constants/GameConstants")
local GuildCatalog = require("../src/shared/Constants/GuildCatalog")
local TitleCatalog = require("../src/shared/Constants/TitleCatalog")

local G = GameConstants.Guild

local passed = 0
local failed = 0

local function check(name: string, condition: boolean)
	if condition then
		passed += 1
	else
		failed += 1
		print("FALHOU: " .. name)
	end
end

type Server = any

local txCounter = 0
local function tx(): string
	txCounter += 1
	return string.format("tx-guild-%06d", txCounter)
end

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy: any = {}
	for key, entry in value do
		copy[key] = deepCopy(entry)
	end
	return copy
end

-- Store em memória compartilhável entre "servidores". Down = true simula a queda do DataStore.
local function newBackend(): any
	local data: any = {}
	local backend: any = { Data = data, Down = false, Name = "Fake" }
	function backend.Update(key: string, transform: (any) -> any): boolean
		if backend.Down then
			return false
		end
		local result = transform(deepCopy(data[key]))
		if result ~= nil then
			data[key] = deepCopy(result)
		end
		return true
	end
	function backend.Get(key: string): (boolean, any)
		if backend.Down then
			return false, nil
		end
		return true, deepCopy(data[key])
	end
	function backend.Remove(key: string): boolean
		if backend.Down then
			return false
		end
		data[key] = nil
		return true
	end
	return backend
end

local function boot(options: any?, backend: any?): Server
	local server = Loader.boot(options)
	for _, name in { "Systems/ProgressionService", "Systems/BadgeAwardService", "Systems/GuildService" } do
		local module = server.Require(name)
		module.Init()
		module.Start()
		server.Services[string.match(name, "/(.+)") :: string] = module
	end
	if backend ~= nil then
		server.Services.GuildService.SetBackend(backend)
	end
	server.Services.GuildService.SetTextFilter(function(text: string, _player: any): (boolean, string?)
		return true, text
	end)
	return server
end

local function addPlayer(server: Server, userId: number, name: string?): any
	local player = server.World.AddPlayer({ UserId = userId, Name = name })
	for _ = 1, 100 do
		server.World.Step(0.1)
		if server.Services.DataService.GetProfile(player) ~= nil then
			break
		end
	end
	local loaded = server.Services.DataService.GetProfile(player)
	if loaded ~= nil then
		loaded.Account.Level = math.max(loaded.Account.Level, GuildCatalog.MinAccountLevel)
	end
	return player
end

local function profileOf(server: Server, player: any): any
	return server.Services.DataService.GetProfile(player)
end

local function call(server: Server, player: any, name: string, payload: any, wait: number?): any
	server.World.Step(wait or 5.5)
	return server.World.Invoke(player, name, payload)
end

local function create(server: Server, player: any, name: string, tag: string, txId: string?): any
	return call(server, player, "CreateGuild", { Name = name, Tag = tag, TxId = txId or tx() }, 11)
end

local function leave(server: Server, player: any): any
	return call(server, player, "LeaveGuild", {}, 11)
end

-- Conta ServerEvents enviados (SentTo ignora payload nil, que é exatamente o "saiu" do GuildUpdate).
local function sentCount(server: Server, player: any, eventName: string): number
	local count = 0
	for _, entry in server.World.Sent do
		if entry.Player == player and entry.Name == eventName then
			count += 1
		end
	end
	return count
end

local function gold(server: Server, player: any): number
	return profileOf(server, player).Currencies.Gold
end

-- Acrescenta membros FALSOS (UserIds altos) direto no store para testar limites sem criar dezenas de jogadores.
local function stuff(backend: any, guildId: string, count: number, role: string, startId: number)
	backend.Update("g:" .. guildId, function(old: any): any
		for index = 0, count - 1 do
			local userId = startId + index
			old.Members[tostring(userId)] = {
				UserId = userId,
				Name = "Stuffed" .. userId,
				Role = role,
				JoinedAt = 1700000000 + index,
				WeeklyContribution = 0,
				WeekWins = 0,
			}
		end
		return old
	end)
end

local function roleOf(backend: any, guildId: string, userId: number): string?
	local record = backend.Data["g:" .. guildId]
	if record == nil then
		return nil
	end
	local member = record.Members[tostring(userId)]
	return if member ~= nil then member.Role else nil
end

local function countMembers(backend: any, guildId: string): number
	local record = backend.Data["g:" .. guildId]
	local count = 0
	if record ~= nil then
		for _ in record.Members do
			count += 1
		end
	end
	return count
end

-- =====================================================================
-- 1) Catálogo puro
-- =====================================================================
do
	check("nome válido", GuildCatalog.ValidateName("Iron Foxes") == "Iron Foxes")
	check("nome curto demais", GuildCatalog.ValidateName("ab") == nil)
	check("nome longo demais", GuildCatalog.ValidateName("abcdefghijklmnopq") == nil)
	check("nome com símbolo", GuildCatalog.ValidateName("Iron<Foxes") == nil)
	check(
		"nome com espaço sobrando",
		GuildCatalog.ValidateName(" Iron") == nil and GuildCatalog.ValidateName("Iron  Fox") == nil
	)
	check("nome só com números", GuildCatalog.ValidateName("12345") == nil)
	check("palavra bloqueada (inclusive leetspeak)", GuildCatalog.ValidateName("Fuck Club") == nil)
	check("leetspeak é normalizado", GuildCatalog.ValidateName("Sh1t Crew") == nil)
	check("palavra curta só bloqueia inteira", GuildCatalog.ValidateName("Grapes United") ~= nil)
	check("palavra curta inteira bloqueia", GuildCatalog.ValidateName("Sex Club") == nil)
	check("tag válida vira maiúscula", GuildCatalog.ValidateTag("ifx") == "IFX")
	check("tag curta/longa demais", GuildCatalog.ValidateTag("a") == nil and GuildCatalog.ValidateTag("abcde") == nil)
	check("tag bloqueada", GuildCatalog.ValidateTag("ASS") == nil)
	check(
		"NameKey ignora caixa e espaços",
		GuildCatalog.NameKey("Iron  Foxes") == GuildCatalog.NameKey("ironfoxes")
			and GuildCatalog.NameKey("IRON FOXES") == GuildCatalog.NameKey("iron foxes")
	)
	check(
		"semana/dia por os.time",
		GuildCatalog.WeekId(0) == 0 and GuildCatalog.WeekId(G.WeekSeconds) == 1 and GuildCatalog.DayKey(86399) == 0
	)
	check(
		"pontos do ouro e do chefe",
		GuildCatalog.PointsForGold(250) == 2
			and GuildCatalog.PointsForGold(99) == 0
			and GuildCatalog.PointsForGold(0 / 0) == 0
			and GuildCatalog.BossPoints(1e12) == G.BossMaxPointsPerEntry
			and GuildCatalog.BossPoints(-5) == 0
	)
	check("título da loja existe no TitleCatalog", TitleCatalog.ById["title_titan_challenger"] ~= nil)
	check("3 missões semanais", #GuildCatalog.Missions == 3)
end

-- =====================================================================
-- 2) Backend: memória SÓ em Studio, produção sem API = NotReady; filtro de texto
-- =====================================================================
do
	local server = boot() -- sem backend injetado: resolve sozinho
	local service = server.Services.GuildService
	local player = addPlayer(server, 7001, "Rica")
	profileOf(server, player).Currencies.Gold = 80000
	local name: string? = nil
	server.World.task.spawn(function()
		name = service.GetBackendName()
	end)
	server.World.Step(30)
	check("produção sem DataStore: backend indisponível (nunca memória)", name == "Unavailable")
	local down = create(server, player, "Iron Foxes", "IFX")
	check("produção sem DataStore: NotReady", not down.Ok and down.Error == "NotReady")
	check(
		"NotReady não cobra nem vincula",
		gold(server, player) == 80000 and profileOf(server, player).Guild.GuildId == ""
	)

	-- Studio: fallback em memória.
	server.World.game:GetService("RunService").IsStudio = function(_self: any): boolean
		return true
	end
	local studioName: string? = nil
	server.World.task.spawn(function()
		studioName = service.GetBackendName()
	end)
	server.World.Step(5)
	check("Studio: fallback em memória", studioName == "Memory")
	local studioCreate = create(server, player, "Iron Foxes", "IFX")
	check("Studio: criação funciona na memória", studioCreate.Ok and studioCreate.Data.Name == "Iron Foxes")
end

do
	local backend = newBackend()
	local server = boot(nil, backend)
	local service = server.Services.GuildService
	service.SetTextFilter(nil) -- filtro REAL: no mundo falso (produção) a API não existe
	local player = addPlayer(server, 7011, "Rica")
	profileOf(server, player).Currencies.Gold = 80000
	local refused = create(server, player, "Iron Foxes", "IFX")
	check("filtro indisponível (produção) recusa com NotReady", not refused.Ok and refused.Error == "NotReady")
	check("recusa não cobra nem cria", gold(server, player) == 80000 and profileOf(server, player).Guild.GuildId == "")

	service.SetTextFilter(function(_text: string, _p: any): (boolean, string?)
		return true, "####"
	end)
	local altered = create(server, player, "Iron Foxes", "IFX")
	check("texto alterado pelo filtro é recusado", not altered.Ok and altered.Error == "InvalidPayload")
	service.SetTextFilter(function(text: string, _p: any): (boolean, string?)
		return true, text
	end)
	local ok = create(server, player, "Iron Foxes", "IFX")
	check("com filtro aprovando, cria", ok.Ok and ok.Data.Name == "Iron Foxes" and ok.Data.Tag == "IFX")
end

-- =====================================================================
-- 2b) Gate anti-alt (nível), corrida de reserva, purge condicional
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(nil, backend)
	local newbie = addPlayer(server, 7021, "Novato")
	profileOf(server, newbie).Account.Level = GuildCatalog.MinAccountLevel - 1
	profileOf(server, newbie).Currencies.Gold = 80000
	local gated = create(server, newbie, "Alt Farm", "ALT")
	check(
		"nível baixo não cria guilda",
		not gated.Ok and gated.Error == "RequirementNotMet" and gold(server, newbie) == 80000
	)

	local leader = addPlayer(server, 7022, "Lider")
	profileOf(server, leader).Currencies.Gold = 130000
	local made = create(server, leader, "Gate Test", "GTE")
	call(server, leader, "SetGuildOpen", { Open = true })
	local gatedJoin = call(server, newbie, "JoinGuild", { GuildId = made.Data.GuildId })
	check("nível baixo não entra em guilda", not gatedJoin.Ok and gatedJoin.Error == "RequirementNotMet")
	profileOf(server, newbie).Account.Level = GuildCatalog.MinAccountLevel
	check("com o nível mínimo entra", call(server, newbie, "JoinGuild", { GuildId = made.Data.GuildId }).Ok)

	-- Corrida de nome entre servidores: reserva recente (criador ainda gravando) NÃO pode ser tomada.
	local rival = addPlayer(server, 7023, "Rival")
	profileOf(server, rival).Currencies.Gold = 60000
	backend.Data["n:racename"] = { GuildId = "Gpending", ClaimedAt = server.World.os.time() }
	local raced = create(server, rival, "Race Name", "RCE")
	check("reserva recente sem registro NÃO é tomada", not raced.Ok and raced.Error == "Duplicate")
	check("a reserva do outro continua intacta", backend.Data["n:racename"].GuildId == "Gpending")
	check("nada cobrado na corrida perdida", gold(server, rival) == 60000)
	server.World.EpochBase += 130
	local taken = create(server, rival, "Race Name", "RCE")
	check("reserva velha e órfã é tomada", taken.Ok and backend.Data["n:racename"].GuildId == taken.Data.GuildId)

	-- Purge só remove reservas que ainda são desta guilda.
	local solo = addPlayer(server, 7024, "Solo")
	profileOf(server, solo).Currencies.Gold = 60000
	local purge = create(server, solo, "Purge Me", "PRG")
	backend.Data["n:purgeme"] = { GuildId = "Gother", ClaimedAt = server.World.os.time() }
	check("sai e a guilda some", leave(server, solo).Ok and backend.Data["g:" .. purge.Data.GuildId] == nil)
	check(
		"reserva de nome de OUTRA guilda preservada",
		backend.Data["n:purgeme"] ~= nil and backend.Data["n:purgeme"].GuildId == "Gother"
	)
	check("a própria reserva de tag foi liberada", backend.Data["t:prg"] == nil)
end

-- =====================================================================
-- 3) Criação: sink, tudo-ou-nada, duplicados, TxId, store fora do ar
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(nil, backend)
	local poor = addPlayer(server, 7101, "Pobre")
	local rich = addPlayer(server, 7102, "Rico")
	local other = addPlayer(server, 7103, "Outro")
	profileOf(server, poor).Currencies.Gold = G.CreateCostGold - 1
	profileOf(server, rich).Currencies.Gold = 130000
	profileOf(server, other).Currencies.Gold = 130000

	local broke = create(server, poor, "Iron Foxes", "IFX")
	check("sem fundos: InsufficientFunds", not broke.Ok and broke.Error == "InsufficientFunds")
	check(
		"sem fundos: nada mudou",
		gold(server, poor) == G.CreateCostGold - 1 and profileOf(server, poor).Guild.GuildId == ""
	)

	local txId = tx()
	local first = create(server, rich, "Iron Foxes", "IFX", txId)
	check(
		"criação Ok com o criador Leader",
		first.Ok and first.Data.MyRole == "Leader" and first.Data.MemberCount == 1
	)
	check("sink exato de 50.000 Gold", gold(server, rich) == 130000 - G.CreateCostGold)
	check("perfil vinculado à guilda", profileOf(server, rich).Guild.GuildId == first.Data.GuildId)
	check("GuildUpdate enviado ao criador", #server.World.SentTo(rich, "GuildUpdate") >= 1)
	local again = create(server, rich, "Iron Foxes", "IFX", txId)
	check(
		"TxId duplicado não cobra duas vezes",
		again.Ok and gold(server, rich) == 130000 - G.CreateCostGold and again.Data.GuildId == first.Data.GuildId
	)
	local inGuild = create(server, rich, "Other Name", "OTH")
	check(
		"já em guilda: InvalidState e sem cobrança",
		not inGuild.Ok and gold(server, rich) == 130000 - G.CreateCostGold
	)

	local dupName = create(server, other, "iron foxes", "ZZZ")
	check("nome duplicado (case-insensitive)", not dupName.Ok and dupName.Error == "Duplicate")
	local dupSpaced = create(server, other, "IronFoxes", "ZZZ")
	check("nome duplicado ignorando espaços", not dupSpaced.Ok and dupSpaced.Error == "Duplicate")
	local dupTag = create(server, other, "Other Crew", "ifx")
	check("tag duplicada (case-insensitive)", not dupTag.Ok and dupTag.Error == "Duplicate")
	check("duplicados não cobram", gold(server, other) == 130000)
	check("tag duplicada não vaza reserva do nome", backend.Data["n:othercrew"] == nil)

	backend.Down = true
	local down = create(server, other, "Other Crew", "OTC")
	check(
		"store fora do ar: NotReady e sem cobrança",
		not down.Ok and down.Error == "NotReady" and gold(server, other) == 130000
	)
	backend.Down = false
	local badWord = create(server, other, "Fuck Club", "OTC")
	check(
		"palavra bloqueada recusada",
		not badWord.Ok and badWord.Error == "InvalidPayload" and gold(server, other) == 130000
	)
	local good = create(server, other, "Other Crew", "OTC")
	check("depois da queda a criação funciona", good.Ok and gold(server, other) == 130000 - G.CreateCostGold)

	-- Busca por prefixo de nome e de tag; sugestões só mostram abertas.
	local byName = call(server, poor, "SearchGuilds", { Query = "iron" })
	check(
		"busca por prefixo do nome",
		byName.Ok and #byName.Data.Guilds == 1 and byName.Data.Guilds[1].Name == "Iron Foxes"
	)
	local byTag = call(server, poor, "SearchGuilds", { Query = "OT" })
	check("busca por prefixo da tag", byTag.Ok and #byTag.Data.Guilds == 1 and byTag.Data.Guilds[1].Tag == "OTC")
	local none = call(server, poor, "SearchGuilds", { Query = "zzz" })
	check("busca sem resultado", none.Ok and #none.Data.Guilds == 0)
	local suggestions = call(server, poor, "SearchGuilds", { Query = "" })
	check("sugestões ignoram guildas fechadas", suggestions.Ok and #suggestions.Data.Guilds == 0)
	local overview = call(server, poor, "GetGuild", {})
	check(
		"GetGuild sem guilda traz custo e sugestões",
		overview.Ok and overview.Data.MyGuild == nil and overview.Data.CreateCostGold == G.CreateCostGold
	)
	local mine = call(server, rich, "GetGuild", {})
	check("GetGuild do líder traz a visão", mine.Ok and mine.Data.MyGuild ~= nil and #mine.Data.MyGuild.Missions == 3)
end

-- =====================================================================
-- 4) Permissões por papel, convites, expiração
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(nil, backend)
	local leader = addPlayer(server, 7201, "Lider")
	local officer = addPlayer(server, 7202, "Oficial")
	local member = addPlayer(server, 7203, "Membro")
	local guest = addPlayer(server, 7204, "Visitante")
	local extra = addPlayer(server, 7205, "Extra")
	profileOf(server, leader).Currencies.Gold = 60000
	local made = create(server, leader, "Role Test", "RLT")
	local guildId = made.Data.GuildId

	-- Guilda fechada: JoinGuild direto é recusado; só por convite.
	local closedJoin = call(server, guest, "JoinGuild", { GuildId = guildId })
	check("guilda fechada recusa JoinGuild", not closedJoin.Ok and closedJoin.Error == "RequirementNotMet")

	-- SetGuildOpen: só o Leader.
	check("Leader abre a guilda", call(server, leader, "SetGuildOpen", { Open = true }).Ok)
	local joinOfficer = call(server, officer, "JoinGuild", { GuildId = guildId })
	local joinMember = call(server, member, "JoinGuild", { GuildId = guildId })
	check("JoinGuild em guilda aberta", joinOfficer.Ok and joinMember.Ok and joinMember.Data.MyRole == "Member")
	check("membros novos recebem GuildUpdate", #server.World.SentTo(officer, "GuildUpdate") >= 1)
	check("SetGuildOpen: Member recusado", not call(server, member, "SetGuildOpen", { Open = false }).Ok)
	check("SetGuildOpen: Leader fecha", call(server, leader, "SetGuildOpen", { Open = false }).Ok)

	-- SetGuildRole: só o Leader.
	local promote = call(server, leader, "SetGuildRole", { UserId = 7202, Role = "Officer" })
	check("Leader promove Officer", promote.Ok and roleOf(backend, guildId, 7202) == "Officer")
	local officerPromotes = call(server, officer, "SetGuildRole", { UserId = 7203, Role = "Officer" })
	check("Officer não altera cargos", not officerPromotes.Ok and roleOf(backend, guildId, 7203) == "Member")
	local memberPromotes = call(server, member, "SetGuildRole", { UserId = 7203, Role = "Officer" })
	check("Member não altera cargos", not memberPromotes.Ok and roleOf(backend, guildId, 7203) == "Member")
	local demoteLeader = call(server, leader, "SetGuildRole", { UserId = 7201, Role = "Member" })
	check("cargo do Leader não muda", not demoteLeader.Ok and roleOf(backend, guildId, 7201) == "Leader")
	local unknown = call(server, leader, "SetGuildRole", { UserId = 99999999, Role = "Officer" })
	check("alvo inexistente", not unknown.Ok and unknown.Error == "NotFound")

	-- MaxOfficers.
	stuff(backend, guildId, G.MaxOfficers - 1, "Officer", 900000) -- completa 5 oficiais (7202 + 4 falsos)
	local tooMany = call(server, leader, "SetGuildRole", { UserId = 7203, Role = "Officer" })
	check("MaxOfficers respeitado", not tooMany.Ok and roleOf(backend, guildId, 7203) == "Member")
	local demote = call(server, leader, "SetGuildRole", { UserId = 900000, Role = "Member" })
	check("Leader rebaixa Officer", demote.Ok and roleOf(backend, guildId, 900000) == "Member")
	local nowPromote = call(server, leader, "SetGuildRole", { UserId = 7203, Role = "Officer" })
	check("vaga liberada permite promover", nowPromote.Ok and roleOf(backend, guildId, 7203) == "Officer")
	check("volta a Member", call(server, leader, "SetGuildRole", { UserId = 7203, Role = "Member" }).Ok)

	-- Convites.
	local memberInvites = call(server, member, "InviteToGuild", { UserId = 7204 })
	check("Member não convida", not memberInvites.Ok)
	local selfInvite = call(server, leader, "InviteToGuild", { UserId = 7201 })
	check("não convida a si mesmo", not selfInvite.Ok)
	local alreadyIn = call(server, leader, "InviteToGuild", { UserId = 7203 })
	check("não convida quem já tem guilda", not alreadyIn.Ok)
	local missing = call(server, leader, "InviteToGuild", { UserId = 5555555 })
	check("convite a jogador fora do servidor", not missing.Ok and missing.Error == "NotFound")
	local officerInvites = call(server, officer, "InviteToGuild", { UserId = 7204 })
	check("Officer convida", officerInvites.Ok)
	check("convite chega ao alvo (GuildInviteReceived)", #server.World.SentTo(guest, "GuildInviteReceived") == 1)
	local pending = call(server, guest, "GetGuild", {})
	check("GetGuild lista o convite pendente", pending.Ok and #pending.Data.PendingInvites == 1)
	local leaderInvites = call(server, leader, "InviteToGuild", { UserId = 7205 })
	check("Leader convida", leaderInvites.Ok)
	local decline = call(server, extra, "RespondGuildInvite", { GuildId = guildId, Accept = false })
	check("recusar convite", decline.Ok and decline.Data == nil and profileOf(server, extra).Guild.GuildId == "")
	local afterDecline = call(server, extra, "RespondGuildInvite", { GuildId = guildId, Accept = true })
	check("convite recusado some", not afterDecline.Ok and afterDecline.Error == "Expired")
	local accept = call(server, guest, "RespondGuildInvite", { GuildId = guildId, Accept = true })
	check(
		"aceitar convite entra mesmo em guilda fechada",
		accept.Ok and accept.Data ~= nil and accept.Data.MyRole == "Member"
	)

	-- Convite expira.
	check("Officer reconvida", call(server, officer, "InviteToGuild", { UserId = 7205 }).Ok)
	server.World.EpochBase += G.InviteExpirySeconds + 5
	local expired = call(server, extra, "RespondGuildInvite", { GuildId = guildId, Accept = true })
	check("convite expirado", not expired.Ok and expired.Error == "Expired")

	-- KickGuildMember.
	local selfKick = call(server, leader, "KickGuildMember", { UserId = 7201 })
	check("ninguém expulsa a si mesmo", not selfKick.Ok)
	local memberKicks = call(server, member, "KickGuildMember", { UserId = 7204 })
	check("Member não expulsa", not memberKicks.Ok and roleOf(backend, guildId, 7204) == "Member")
	local officerKicksLeader = call(server, officer, "KickGuildMember", { UserId = 7201 })
	check("Officer não expulsa o Leader", not officerKicksLeader.Ok and roleOf(backend, guildId, 7201) == "Leader")
	local officerKicksOfficer = call(server, officer, "KickGuildMember", { UserId = 900001 })
	check("Officer não expulsa Officer", not officerKicksOfficer.Ok and roleOf(backend, guildId, 900001) == "Officer")
	local leaderKickUnknown = call(server, leader, "KickGuildMember", { UserId = 123456789 })
	check("expulsar quem não é membro", not leaderKickUnknown.Ok and leaderKickUnknown.Error == "NotFound")
	local guestUpdatesBefore = sentCount(server, guest, "GuildUpdate")
	local officerKicksMember = call(server, officer, "KickGuildMember", { UserId = 7204 })
	check("Officer expulsa Member", officerKicksMember.Ok and roleOf(backend, guildId, 7204) == nil)
	local guestProfile = profileOf(server, guest)
	check(
		"expulso online: perfil limpo, cooldown e GuildUpdate nil",
		guestProfile.Guild.GuildId == ""
			and guestProfile.Guild.LeftAt > 0
			and sentCount(server, guest, "GuildUpdate") > guestUpdatesBefore
	)
	local leaderKicksOfficer = call(server, leader, "KickGuildMember", { UserId = 900001 })
	check("Leader expulsa Officer", leaderKicksOfficer.Ok and roleOf(backend, guildId, 900001) == nil)
	local suspicious = server.Services.AntiAbuseService.GetTrustScore ~= nil
	check("serviços de abuso disponíveis", suspicious)
end

-- =====================================================================
-- 5) Limite de 30 membros, sucessão, guilda vazia, cooldown de reentrada
-- =====================================================================
do
	local backend = newBackend()
	local server = boot(nil, backend)
	local leader = addPlayer(server, 7301, "Lider")
	local officer = addPlayer(server, 7302, "Oficial")
	local member = addPlayer(server, 7303, "Membro")
	local late = addPlayer(server, 7304, "Tardio")
	profileOf(server, leader).Currencies.Gold = 120000
	local made = create(server, leader, "Full House", "FUL")
	local guildId = made.Data.GuildId
	call(server, leader, "SetGuildOpen", { Open = true })

	stuff(backend, guildId, G.MaxMembers - 1, "Member", 800000)
	check("30 membros no registro", countMembers(backend, guildId) == G.MaxMembers)
	local full = call(server, officer, "JoinGuild", { GuildId = guildId })
	check("guilda cheia recusa (limite 30)", not full.Ok and countMembers(backend, guildId) == G.MaxMembers)
	check("recusa não vincula o perfil", profileOf(server, officer).Guild.GuildId == "")
	local fullInvite = call(server, leader, "InviteToGuild", { UserId = 7302 })
	check("guilda cheia não convida", not fullInvite.Ok)

	-- Esvazia os falsos para seguir com os testes reais.
	backend.Update("g:" .. guildId, function(old: any): any
		for key in old.Members do
			if tonumber(key) :: number >= 800000 then
				old.Members[key] = nil
			end
		end
		return old
	end)
	check("entra com vaga", call(server, officer, "JoinGuild", { GuildId = guildId }).Ok)
	check("entra com vaga (2)", call(server, member, "JoinGuild", { GuildId = guildId }).Ok)
	server.World.EpochBase += 60
	check("promove oficial", call(server, leader, "SetGuildRole", { UserId = 7302, Role = "Officer" }).Ok)

	-- Líder sai: o oficial vira Leader.
	local leaderLeaves = leave(server, leader)
	check("líder sai", leaderLeaves.Ok and profileOf(server, leader).Guild.GuildId == "")
	check("sucessão: oficial vira Leader", roleOf(backend, guildId, 7302) == "Leader")
	check("o líder que saiu deixou de ser membro", roleOf(backend, guildId, 7301) == nil)
	check("membros online recebem a mudança", sentCount(server, officer, "GuildUpdate") >= 2)
	local leaderView = call(server, officer, "GetGuild", {})
	check(
		"novo líder vê MyRole Leader",
		leaderView.Ok and leaderView.Data.MyGuild ~= nil and leaderView.Data.MyGuild.MyRole == "Leader"
	)

	-- Cooldown de reentrada (anti hop): perfil guarda LeftAt.
	local hop = call(server, leader, "JoinGuild", { GuildId = guildId })
	check("reentrada imediata bloqueada (Cooldown)", not hop.Ok and hop.Error == "Cooldown")
	check("cooldown guardado no perfil", profileOf(server, leader).Guild.LeftAt > 0)
	server.World.EpochBase += G.RejoinCooldownSeconds + 5
	local back = call(server, leader, "JoinGuild", { GuildId = guildId })
	check("após o cooldown entra de novo", back.Ok)

	-- Sem oficiais: o membro mais antigo herda.
	local officerLeaves = leave(server, officer) -- o novo Leader sai: sobra Member (7303) e Member (7301)
	check("Leader (ex-oficial) sai", officerLeaves.Ok)
	check("sucessão pelo membro mais antigo", roleOf(backend, guildId, 7303) == "Leader")

	-- Guilda vazia some e libera o nome.
	check("ex-líder volta a sair (cooldown ainda ativo para reentrada, mas sair é livre)", leave(server, leader).Ok)
	local lastLeaves = leave(server, member)
	check("último membro sai", lastLeaves.Ok)
	check("guilda vazia some do store", backend.Data["g:" .. guildId] == nil)
	check("reserva do nome liberada", backend.Data["n:fullhouse"] == nil and backend.Data["t:ful"] == nil)
	local gone = call(server, late, "JoinGuild", { GuildId = guildId })
	check("guilda dissolvida não aceita entrada", not gone.Ok)
	local found = call(server, late, "SearchGuilds", { Query = "full" })
	check("guilda dissolvida sai da busca", found.Ok and #found.Data.Guilds == 0)
	profileOf(server, late).Currencies.Gold = 60000
	local recreated = create(server, late, "Full House", "FUL")
	check("o nome pode ser recriado depois", recreated.Ok)
	local noGuildLeave = leave(server, leader)
	check("sair sem guilda é recusado", not noGuildLeave.Ok and noGuildLeave.Error == "InvalidState")
end

-- =====================================================================
-- 6) Cross-server (store compartilhado), releitura e badge
-- =====================================================================
do
	local backend = newBackend()
	local datastore = {}
	local serverA = boot({ Datastore = datastore }, backend)
	local serverB = boot({ Datastore = datastore }, backend)
	local leader = addPlayer(serverA, 7401, "LiderA")
	local joiner = addPlayer(serverB, 7402, "EntraB")
	profileOf(serverA, leader).Currencies.Gold = 60000
	local made = create(serverA, leader, "Cross Realm", "CRS")
	local guildId = made.Data.GuildId
	call(serverA, leader, "SetGuildOpen", { Open = true })

	local seen = call(serverB, joiner, "SearchGuilds", { Query = "cross" })
	check(
		"outro servidor encontra a guilda pelo store",
		seen.Ok and #seen.Data.Guilds == 1 and seen.Data.Guilds[1].GuildId == guildId
	)
	local joined = call(serverB, joiner, "JoinGuild", { GuildId = guildId })
	check("entra pelo servidor B", joined.Ok and joined.Data.MemberCount == 2)
	check("registro único no store", countMembers(backend, guildId) == 2)

	-- Servidor A ainda não sabe; a releitura periódica atualiza o líder sem ação nenhuma.
	local before = #serverA.World.SentTo(leader, "GuildUpdate")
	serverA.World.Step(GuildCatalog.RefreshSeconds + 2)
	local updates = serverA.World.SentTo(leader, "GuildUpdate")
	local latest = updates[#updates]
	check("releitura cross-server envia GuildUpdate", #updates > before and latest ~= nil and latest.MemberCount == 2)

	-- Expulso em outro servidor: o servidor B limpa o perfil sozinho.
	local kick = call(serverA, leader, "KickGuildMember", { UserId = 7402 })
	check("líder expulsa quem está em outro servidor", kick.Ok and roleOf(backend, guildId, 7402) == nil)
	check(
		"perfil de B ainda aponta para a guilda até a releitura",
		profileOf(serverB, joiner).Guild.GuildId == guildId
	)
	serverB.World.Step(GuildCatalog.RefreshSeconds + 2)
	check("releitura em B limpa o vínculo do expulso", profileOf(serverB, joiner).Guild.GuildId == "")
	check("expulso ganhou cooldown de reentrada", profileOf(serverB, joiner).Guild.LeftAt > 0)

	-- Badge JoinGuild via varredura periódica do BadgeAwardService.
	serverA.World.Step(70)
	check("badge JoinGuild concedida", profileOf(serverA, leader).Badges.Awarded["JoinGuild"] ~= nil)
end

print(string.format("a2_guild: %d passaram, %d falharam", passed, failed))
if failed > 0 then
	error("a2_guild falhou")
end
