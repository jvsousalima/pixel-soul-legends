--!strict
--[[
	Testes da lógica pura de Guilda (Agente 5, Wave 3): validação de nome/tag, custo, permissões por papel,
	ordenação de membros, estados de botão (entrar, missão, boss, loja) e filtros.
	Rodar com: lune run tests/a5_guild_logic.spec.luau
]]

local GuildLogic = require("../src/client/UI/GuildLogic")

local passed = 0
local failed = 0

local function check(name: string, actual: any, expected: any)
	if actual == expected then
		passed += 1
	else
		failed += 1
		print(`FALHOU: {name} -> obtido {tostring(actual)}, esperado {tostring(expected)}`)
	end
end

local limits: GuildLogic.Limits = {
	NameMin = 3,
	NameMax = 16,
	TagMin = 2,
	TagMax = 4,
	MaxOfficers = 2,
	GoldPerPoint = 100,
	MinContribution = 100,
	MaxContribution = 1000000,
}

-- Abas
check("abas", #GuildLogic.Tabs, 5)
check("aba conhecida", GuildLogic.IsKnownTab("Boss"), true)
check("aba desconhecida", GuildLogic.IsKnownTab("X"), false)
check("papel", GuildLogic.RoleLabel("Officer"), "Oficial")
check("papel desconhecido", GuildLogic.RoleLabel("Z"), "Z")
check("erro cooldown", string.find(GuildLogic.UnavailableText("Cooldown"), "saiu") ~= nil, true)
check("erro generico", string.find(GuildLogic.UnavailableText("Internal"), "indisponíveis") ~= nil, true)

-- Nome
check("nome ok", GuildLogic.ValidateName("Sol Nascente", limits).Ok, true)
check("nome aparado", GuildLogic.ValidateName("   Sol   Nascente  ", limits).Value, "Sol Nascente")
check("nome curto", GuildLogic.ValidateName("ab", limits).Ok, false)
check("nome longo", GuildLogic.ValidateName("12345678901234567", limits).Ok, false)
check("nome limite 16", GuildLogic.ValidateName("1234567890123456", limits).Ok, true)
check("nome simbolo", GuildLogic.ValidateName("Sol!", limits).Ok, false)
check("nome acento", GuildLogic.ValidateName("Guilda Ação", limits).Ok, false)
check("nome vazio", GuildLogic.ValidateName("", limits).Ok, false)
check("nome so espacos", GuildLogic.ValidateName("     ", limits).Ok, false)

-- Tag
check("tag ok", GuildLogic.ValidateTag("sol", limits).Value, "SOL")
check("tag ok flag", GuildLogic.ValidateTag("sol", limits).Ok, true)
check("tag curta", GuildLogic.ValidateTag("a", limits).Ok, false)
check("tag longa", GuildLogic.ValidateTag("ABCDE", limits).Ok, false)
check("tag espaco interno", GuildLogic.ValidateTag("a b", limits).Value, "AB")
check("tag simbolo", GuildLogic.ValidateTag("a-b", limits).Ok, false)
check("tag numero", GuildLogic.ValidateTag("x9", limits).Ok, true)

-- Busca
check("busca aparada", GuildLogic.NormalizeQuery("  sol  ", 24), "sol")
check("busca cortada", #GuildLogic.NormalizeQuery(string.rep("a", 40), 24), 24)

-- Custo e criação
local rich = GuildLogic.CostState(60000, 50000)
check("custo suficiente", rich.Affordable, true)
check("custo verde", rich.ColorKey, "Good")
check("custo texto", rich.Text, "Custo: 50 mil Ouro")
local poor = GuildLogic.CostState(49999, 50000)
check("custo insuficiente", poor.Affordable, false)
check("custo vermelho", poor.ColorKey, "Bad")
local okName = GuildLogic.ValidateName("Sol", limits)
local okTag = GuildLogic.ValidateTag("SOL", limits)
check("criar ok", GuildLogic.CanCreate(okName, okTag, rich).Enabled, true)
check("criar sem ouro", GuildLogic.CanCreate(okName, okTag, poor).Enabled, false)
check("criar nome ruim", GuildLogic.CanCreate(GuildLogic.ValidateName("a", limits), okTag, rich).Enabled, false)
check("criar tag ruim", GuildLogic.CanCreate(okName, GuildLogic.ValidateTag("a", limits), rich).Enabled, false)

-- Entrar
check(
	"entrar aberta",
	GuildLogic.JoinState({ GuildId = "g", MemberCount = 5, MaxMembers = 30, Open = true }).Text,
	"ENTRAR"
)
check(
	"entrar cheia",
	GuildLogic.JoinState({ GuildId = "g", MemberCount = 30, MaxMembers = 30, Open = true }).Text,
	"CHEIA"
)
check(
	"entrar fechada",
	GuildLogic.JoinState({ GuildId = "g", MemberCount = 5, MaxMembers = 30, Open = false }).Text,
	"FECHADA"
)
check("membros texto", GuildLogic.MembersText(5, 30), "5/30 membros")

-- UserId
check("userid ok", GuildLogic.ParseUserId(" 12345 "), 12345)
check("userid zero", GuildLogic.ParseUserId("0"), nil)
check("userid letra", GuildLogic.ParseUserId("12a"), nil)
check("userid vazio", GuildLogic.ParseUserId(""), nil)
check("userid negativo", GuildLogic.ParseUserId("-5"), nil)
check("userid gigante", GuildLogic.ParseUserId("99999999999999999999"), nil)
check("userid decimal", GuildLogic.ParseUserId("1.5"), nil)

-- Membros
local members: { GuildLogic.MemberInput } = {
	{ UserId = 4, Name = "dora", Role = "Member", WeeklyContribution = 10, Online = false },
	{ UserId = 2, Name = "Bia", Role = "Officer", WeeklyContribution = 5, Online = true },
	{ UserId = 1, Name = "Ana", Role = "Leader", WeeklyContribution = 1, Online = false },
	{ UserId = 3, Name = "Caio", Role = "Member", WeeklyContribution = 50, Online = false },
	{ UserId = 5, Name = "Eli", Role = "Member", WeeklyContribution = 0, Online = true },
	{ UserId = 6, Name = "Fa", Role = "Officer", WeeklyContribution = 9, Online = true },
}
local sorted = GuildLogic.SortMembers(members)
check("ordem lider", sorted[1].UserId, 1)
check("ordem oficial online contribui", sorted[2].UserId, 6)
check("ordem oficial 2", sorted[3].UserId, 2)
check("ordem membro online", sorted[4].UserId, 5)
check("ordem membro contribuicao", sorted[5].UserId, 3)
check("ordem membro 3", sorted[6].UserId, 4)
check("ordem nao muta", members[1].UserId, 4)
check("online", GuildLogic.OnlineCount(members), 3)
check("oficiais", GuildLogic.CountOfficers(members), 2)

local leaderOnMember = GuildLogic.MemberPermissions("Leader", 1, members[4], 1, 2)
check("lider promove membro", leaderOnMember.CanPromote, true)
check("lider expulsa membro", leaderOnMember.CanKick, true)
check("lider nao rebaixa membro", leaderOnMember.CanDemote, false)
local leaderOnMemberFull = GuildLogic.MemberPermissions("Leader", 1, members[4], 2, 2)
check("limite oficiais bloqueia", leaderOnMemberFull.CanPromote, false)
check("limite oficiais motivo", leaderOnMemberFull.Reason ~= "", true)
local leaderOnOfficer = GuildLogic.MemberPermissions("Leader", 1, members[2], 2, 2)
check("lider rebaixa oficial", leaderOnOfficer.CanDemote, true)
check("lider nao promove oficial", leaderOnOfficer.CanPromote, false)
check("lider expulsa oficial", leaderOnOfficer.CanKick, true)
local leaderOnSelf = GuildLogic.MemberPermissions("Leader", 1, members[3], 2, 2)
check("lider em si", leaderOnSelf.CanKick, false)
local officerOnMember = GuildLogic.MemberPermissions("Officer", 2, members[1], 2, 2)
check("oficial expulsa membro", officerOnMember.CanKick, true)
check("oficial nao promove", officerOnMember.CanPromote, false)
local officerOnOfficer = GuildLogic.MemberPermissions("Officer", 2, members[6], 2, 2)
check("oficial nao expulsa oficial", officerOnOfficer.CanKick, false)
local officerOnLeader = GuildLogic.MemberPermissions("Officer", 2, members[3], 2, 2)
check("oficial nao expulsa lider", officerOnLeader.CanKick, false)
local memberOnMember = GuildLogic.MemberPermissions("Member", 4, members[4], 2, 2)
check("membro nao faz nada", memberOnMember.CanKick, false)
check("convidar lider", GuildLogic.CanInvite("Leader"), true)
check("convidar oficial", GuildLogic.CanInvite("Officer"), true)
check("convidar membro", GuildLogic.CanInvite("Member"), false)
check("abrir so lider", GuildLogic.CanToggleOpen("Officer"), false)
check("abrir lider", GuildLogic.CanToggleOpen("Leader"), true)

-- Convidáveis
local players: { GuildLogic.PlayerInput } = {
	{ UserId = 1, Name = "Ana" },
	{ UserId = 9, Name = "zed" },
	{ UserId = 8, Name = "Abel" },
	{ UserId = 4, Name = "dora" },
}
local invitable = GuildLogic.InvitablePlayers(players, members, 1)
check("convidaveis qtd", #invitable, 2)
check("convidaveis ordem 1", invitable[1].UserId, 8)
check("convidaveis ordem 2", invitable[2].UserId, 9)

-- Sair
check("sair membro", string.find(GuildLogic.LeaveWarning("Member", 5, 86400), "24") ~= nil, true)
check("sair lider unico", string.find(GuildLogic.LeaveWarning("Leader", 1, 86400), "desfeita") ~= nil, true)
check("sair lider passa", string.find(GuildLogic.LeaveWarning("Leader", 3, 86400), "liderança") ~= nil, true)

-- Contribuição
check("pontos", GuildLogic.PointsFor(1050, 100), 10)
check("pontos negativo", GuildLogic.PointsFor(-5, 100), 0)
check("pontos nan", GuildLogic.PointsFor(0 / 0, 100), 0)
local options = GuildLogic.ContributeOptions({ 50, 1000, 10000, 2000000 }, 5000, limits)
check("opcoes filtra", #options, 2)
check("opcao habilitada", options[1].Enabled, true)
check("opcao sem ouro", options[2].Enabled, false)
check("opcao pontos", options[2].Points, 100)

-- Missões
local progress = GuildLogic.MissionProgress(50, 200)
check("missao fracao", progress.Fraction, 0.25)
check("missao incompleta", progress.Complete, false)
check("missao texto", progress.Text, "50/200")
check("missao excedida", GuildLogic.MissionProgress(500, 200).Fraction, 1)
check("missao excedida texto", GuildLogic.MissionProgress(500, 200).Text, "200/200")
check("missao alvo zero", GuildLogic.MissionProgress(0, 0).Fraction, 0)
check("missao resgatar", GuildLogic.MissionButton(200, 200, false).Enabled, true)
check("missao andamento", GuildLogic.MissionButton(10, 200, false).Text, "EM ANDAMENTO")
check("missao resgatada", GuildLogic.MissionButton(200, 200, true).Text, "RESGATADO")
check("missao resgatada travada", GuildLogic.MissionButton(200, 200, true).Enabled, false)

-- Boss
check("boss fracao", GuildLogic.BossHpFraction(1000, 4000), 0.25)
check("boss fracao max zero", GuildLogic.BossHpFraction(5, 0), 0)
check("boss fracao negativo", GuildLogic.BossHpFraction(-5, 100), 0)
check("boss hp texto", GuildLogic.BossHpText(-5, 4000000), "0/4 mi")
check("boss entradas", GuildLogic.BossEntriesText(1, 1), "Entradas hoje: 1/1")
check("boss atacar", GuildLogic.BossButton(100, 1).Enabled, true)
check("boss sem entradas", GuildLogic.BossButton(100, 0).Text, "SEM ENTRADAS HOJE")
check("boss derrotado", GuildLogic.BossButton(0, 1).Text, "BOSS DERROTADO")

-- Loja
check("loja comprar", GuildLogic.ShopButton(100, 150, false).Text, "COMPRAR")
check("loja faltam", GuildLogic.ShopButton(100, 40, false).Text, "FALTAM 60")
check("loja faltam desabilitado", GuildLogic.ShopButton(100, 40, false).Enabled, false)
check("loja possuido", GuildLogic.ShopButton(100, 500, true).Text, "POSSUÍDO")
check("loja possuido desabilitado", GuildLogic.ShopButton(100, 500, true).Enabled, false)
check("pontos texto", GuildLogic.PointsText(1500), "1.500 pts")

print(`a5_guild_logic: {passed} passaram, {failed} falharam`)
if failed > 0 then
	error("a5_guild_logic falhou")
end
