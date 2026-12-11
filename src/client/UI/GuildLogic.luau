--!strict
--[[
	GuildLogic.luau — Lógica pura da UI de Guilda (Agente 5, Wave 3).

	Sem Instances e sem require de catálogo (só Format, puro): roda no Lune. Cobre validação de nome/tag,
	custo de criação, permissões por papel, ordenação de membros, estado dos botões (missão, boss, loja,
	entrar) e filtros. Nada aqui decide regra: permissão, custo e recompensa vêm validados do servidor; a
	UI só evita pedidos que ela já sabe que serão recusados. Veja tests/a5_guild_logic.spec.luau.
]]

local Format = require("./Format")

export type TabSpec = {
	Id: string,
	Text: string,
}

export type Limits = {
	NameMin: number,
	NameMax: number,
	TagMin: number,
	TagMax: number,
	MaxOfficers: number,
	GoldPerPoint: number,
	MinContribution: number,
	MaxContribution: number,
}

export type MemberInput = {
	UserId: number,
	Name: string,
	Role: string, -- "Leader" | "Officer" | "Member"
	WeeklyContribution: number,
	Online: boolean,
}

export type MemberPermissions = {
	CanPromote: boolean,
	CanDemote: boolean,
	CanKick: boolean,
	Reason: string, -- por que promover está bloqueado (limite de oficiais), "" caso contrário
}

export type ValidationResult = {
	Ok: boolean,
	Value: string, -- texto normalizado (espaços aparados, tag em maiúsculas)
	Message: string, -- "" quando Ok
}

export type CostState = {
	Affordable: boolean,
	Text: string,
	ColorKey: string, -- "Good" (verde) | "Bad" (vermelho)
}

export type ProgressState = {
	Fraction: number,
	Text: string,
	Complete: boolean,
}

export type ButtonState = {
	Enabled: boolean,
	Text: string,
	Reason: string,
}

export type SummaryInput = {
	GuildId: string,
	MemberCount: number,
	MaxMembers: number,
	Open: boolean,
}

export type PlayerInput = {
	UserId: number,
	Name: string,
}

local GuildLogic = {}

GuildLogic.Tabs = table.freeze({
	{ Id = "Overview", Text = "GERAL" },
	{ Id = "Members", Text = "MEMBROS" },
	{ Id = "Missions", Text = "MISSÕES" },
	{ Id = "Boss", Text = "BOSS" },
	{ Id = "Shop", Text = "LOJA" },
} :: { TabSpec })

local ROLE_LABELS: { [string]: string } = {
	Leader = "Líder",
	Officer = "Oficial",
	Member = "Membro",
}

local ROLE_RANK: { [string]: number } = {
	Leader = 1,
	Officer = 2,
	Member = 3,
}

local MAX_USER_ID = 9007199254740991

function GuildLogic.IsKnownTab(id: string): boolean
	for _, tab in GuildLogic.Tabs do
		if tab.Id == id then
			return true
		end
	end
	return false
end

function GuildLogic.RoleLabel(role: string): string
	return ROLE_LABELS[role] or role
end

-- Mensagem amigável por código de erro do servidor (a UI nunca mostra o código cru).
function GuildLogic.UnavailableText(code: string): string
	if code == "RequirementNotMet" or code == "Locked" then
		return "Guildas ainda estão bloqueadas para você."
	elseif code == "PolicyRestricted" then
		return "Indisponível na sua região."
	elseif code == "Cooldown" then
		return "Você saiu de uma guilda há pouco tempo. Aguarde para entrar em outra."
	elseif code == "InsufficientFunds" then
		return "Ouro insuficiente."
	end
	return "Guildas indisponíveis no momento. Tente novamente em instantes."
end

-- =====================================================================
-- Nome e tag
-- =====================================================================

local function trim(text: string): string
	local collapsed = string.gsub(text, "%s+", " ")
	local stripped = string.gsub(collapsed, "^ ", "")
	stripped = string.gsub(stripped, " $", "")
	return stripped
end

-- Nome: 3-16 caracteres, letras/números/espaço (ASCII; o servidor também filtra o texto).
function GuildLogic.ValidateName(raw: string, limits: Limits): ValidationResult
	local name = trim(raw)
	if #name < limits.NameMin then
		return { Ok = false, Value = name, Message = `O nome precisa de ao menos {limits.NameMin} caracteres.` }
	end
	if #name > limits.NameMax then
		return { Ok = false, Value = name, Message = `O nome pode ter no máximo {limits.NameMax} caracteres.` }
	end
	if string.match(name, "^[%w ]+$") == nil then
		return { Ok = false, Value = name, Message = "Use só letras e números no nome (sem acentos ou símbolos)." }
	end
	return { Ok = true, Value = name, Message = "" }
end

-- Tag: 2-4 letras/números, sempre maiúsculas.
function GuildLogic.ValidateTag(raw: string, limits: Limits): ValidationResult
	local stripped = string.gsub(raw, "%s+", "")
	local tag = string.upper(stripped)
	if #tag < limits.TagMin then
		return { Ok = false, Value = tag, Message = `A tag precisa de ao menos {limits.TagMin} caracteres.` }
	end
	if #tag > limits.TagMax then
		return { Ok = false, Value = tag, Message = `A tag pode ter no máximo {limits.TagMax} caracteres.` }
	end
	if string.match(tag, "^[%w]+$") == nil then
		return { Ok = false, Value = tag, Message = "Use só letras e números na tag." }
	end
	return { Ok = true, Value = tag, Message = "" }
end

-- Busca: espaços aparados e no máximo `maxLength` caracteres (o schema aceita 24).
function GuildLogic.NormalizeQuery(raw: string, maxLength: number): string
	local text = trim(raw)
	if #text > maxLength then
		text = string.sub(text, 1, maxLength)
	end
	return text
end

function GuildLogic.CostState(gold: number, cost: number): CostState
	local affordable = gold >= cost
	return {
		Affordable = affordable,
		Text = `Custo: {Format.Number(cost)} Ouro`,
		ColorKey = if affordable then "Good" else "Bad",
	}
end

-- Pode pedir a criação? (formato válido e ouro suficiente)
function GuildLogic.CanCreate(name: ValidationResult, tag: ValidationResult, cost: CostState): ButtonState
	if not name.Ok then
		return { Enabled = false, Text = "CRIAR GUILDA", Reason = name.Message }
	end
	if not tag.Ok then
		return { Enabled = false, Text = "CRIAR GUILDA", Reason = tag.Message }
	end
	if not cost.Affordable then
		return { Enabled = false, Text = "CRIAR GUILDA", Reason = "Ouro insuficiente para criar a guilda." }
	end
	return { Enabled = true, Text = "CRIAR GUILDA", Reason = "" }
end

-- =====================================================================
-- Entrar / convites
-- =====================================================================

function GuildLogic.JoinState(summary: SummaryInput): ButtonState
	if summary.MemberCount >= summary.MaxMembers then
		return { Enabled = false, Text = "CHEIA", Reason = "A guilda está cheia." }
	end
	if not summary.Open then
		return { Enabled = false, Text = "FECHADA", Reason = "Só entra com convite." }
	end
	return { Enabled = true, Text = "ENTRAR", Reason = "" }
end

function GuildLogic.MembersText(count: number, max: number): string
	return `{count}/{max} membros`
end

-- Convite por UserId digitado: só dígitos, 1..2^53-1.
function GuildLogic.ParseUserId(raw: string): number?
	local text = string.gsub(raw, "%s+", "")
	if text == "" or #text > 16 or string.match(text, "^%d+$") == nil then
		return nil
	end
	local value = tonumber(text)
	if value == nil or value < 1 or value > MAX_USER_ID then
		return nil
	end
	return math.floor(value)
end

-- Jogadores do servidor que podem receber convite: nem eu, nem quem já é membro. Ordem por nome.
function GuildLogic.InvitablePlayers(
	players: { PlayerInput },
	members: { MemberInput },
	myUserId: number
): { PlayerInput }
	local memberIds: { [number]: boolean } = {}
	for _, member in members do
		memberIds[member.UserId] = true
	end
	local result: { PlayerInput } = {}
	for _, player in players do
		if player.UserId ~= myUserId and not memberIds[player.UserId] then
			table.insert(result, player)
		end
	end
	table.sort(result, function(a: PlayerInput, b: PlayerInput): boolean
		local nameA = string.lower(a.Name)
		local nameB = string.lower(b.Name)
		if nameA ~= nameB then
			return nameA < nameB
		end
		return a.UserId < b.UserId
	end)
	return result
end

-- =====================================================================
-- Membros e permissões
-- =====================================================================

function GuildLogic.CanInvite(myRole: string): boolean
	return myRole == "Leader" or myRole == "Officer"
end

function GuildLogic.CanToggleOpen(myRole: string): boolean
	return myRole == "Leader"
end

function GuildLogic.CountOfficers(members: { MemberInput }): number
	local count = 0
	for _, member in members do
		if member.Role == "Officer" then
			count += 1
		end
	end
	return count
end

-- Ações disponíveis sobre `target`. Líder: promove/rebaixa/expulsa qualquer um (menos a si). Oficial:
-- só expulsa Membros. Membro: nada. Promover respeita o limite de oficiais.
function GuildLogic.MemberPermissions(
	myRole: string,
	myUserId: number,
	target: MemberInput,
	officerCount: number,
	maxOfficers: number
): MemberPermissions
	local none: MemberPermissions = { CanPromote = false, CanDemote = false, CanKick = false, Reason = "" }
	if target.UserId == myUserId or target.Role == "Leader" then
		return none
	end
	if myRole == "Leader" then
		local canPromote = target.Role == "Member" and officerCount < maxOfficers
		local reason = ""
		if target.Role == "Member" and officerCount >= maxOfficers then
			reason = `Limite de {maxOfficers} oficiais atingido.`
		end
		return {
			CanPromote = canPromote,
			CanDemote = target.Role == "Officer",
			CanKick = true,
			Reason = reason,
		}
	end
	if myRole == "Officer" then
		return { CanPromote = false, CanDemote = false, CanKick = target.Role == "Member", Reason = "" }
	end
	return none
end

-- Líder, Oficiais, Membros; dentro do papel: online primeiro, mais contribuição, nome, id (estável).
function GuildLogic.SortMembers(members: { MemberInput }): { MemberInput }
	local sorted: { MemberInput } = table.clone(members)
	table.sort(sorted, function(a: MemberInput, b: MemberInput): boolean
		local rankA = ROLE_RANK[a.Role] or 9
		local rankB = ROLE_RANK[b.Role] or 9
		if rankA ~= rankB then
			return rankA < rankB
		end
		if a.Online ~= b.Online then
			return a.Online
		end
		if a.WeeklyContribution ~= b.WeeklyContribution then
			return a.WeeklyContribution > b.WeeklyContribution
		end
		local nameA = string.lower(a.Name)
		local nameB = string.lower(b.Name)
		if nameA ~= nameB then
			return nameA < nameB
		end
		return a.UserId < b.UserId
	end)
	return sorted
end

function GuildLogic.OnlineCount(members: { MemberInput }): number
	local count = 0
	for _, member in members do
		if member.Online then
			count += 1
		end
	end
	return count
end

function GuildLogic.LeaveWarning(myRole: string, memberCount: number, cooldownSeconds: number): string
	local text =
		`Você perde o acesso à guilda e só poderá entrar em outra depois de {Format.Duration(cooldownSeconds)}.`
	if myRole == "Leader" then
		if memberCount > 1 then
			text ..= " Como líder, a liderança passa para outro membro."
		else
			text ..= " Você é o único membro: a guilda será desfeita."
		end
	end
	return text
end

-- =====================================================================
-- Contribuição
-- =====================================================================

function GuildLogic.PointsFor(gold: number, goldPerPoint: number): number
	if goldPerPoint <= 0 or gold ~= gold or gold < 0 then
		return 0
	end
	return math.floor(gold / goldPerPoint)
end

-- Valores rápidos de doação: só os que o jogador paga e que o servidor aceita; sempre em múltiplos de
-- GoldPerPoint. Retorna estado por valor para habilitar/desabilitar o botão.
export type ContributeOption = {
	Gold: number,
	Points: number,
	Text: string,
	Enabled: boolean,
}

function GuildLogic.ContributeOptions(amounts: { number }, haveGold: number, limits: Limits): { ContributeOption }
	local options: { ContributeOption } = {}
	for _, amount in amounts do
		if amount >= limits.MinContribution and amount <= limits.MaxContribution then
			table.insert(options, {
				Gold = amount,
				Points = GuildLogic.PointsFor(amount, limits.GoldPerPoint),
				Text = `{Format.Number(amount)}`,
				Enabled = haveGold >= amount,
			})
		end
	end
	return options
end

-- =====================================================================
-- Missões, boss, loja
-- =====================================================================

function GuildLogic.MissionProgress(progress: number, target: number): ProgressState
	local safeTarget = math.max(1, target)
	local clamped = math.clamp(progress, 0, safeTarget)
	return {
		Fraction = clamped / safeTarget,
		Text = `{Format.Number(clamped)}/{Format.Number(safeTarget)}`,
		Complete = progress >= safeTarget,
	}
end

function GuildLogic.MissionButton(progress: number, target: number, claimed: boolean): ButtonState
	if claimed then
		return { Enabled = false, Text = "RESGATADO", Reason = "" }
	end
	if progress < target then
		return { Enabled = false, Text = "EM ANDAMENTO", Reason = "A guilda ainda não completou a missão." }
	end
	return { Enabled = true, Text = "RESGATAR", Reason = "" }
end

function GuildLogic.BossHpFraction(hp: number, maxHp: number): number
	if maxHp <= 0 then
		return 0
	end
	return math.clamp(hp / maxHp, 0, 1)
end

function GuildLogic.BossHpText(hp: number, maxHp: number): string
	return `{Format.Number(math.max(0, hp))}/{Format.Number(math.max(0, maxHp))}`
end

function GuildLogic.BossEntriesText(left: number, perDay: number): string
	return `Entradas hoje: {math.max(0, left)}/{math.max(0, perDay)}`
end

function GuildLogic.BossButton(hp: number, entriesLeft: number): ButtonState
	if hp <= 0 then
		return { Enabled = false, Text = "BOSS DERROTADO", Reason = "O boss de hoje já caiu. Volte amanhã." }
	end
	if entriesLeft <= 0 then
		return { Enabled = false, Text = "SEM ENTRADAS HOJE", Reason = "Suas entradas de hoje acabaram." }
	end
	return { Enabled = true, Text = "ATACAR", Reason = "" }
end

function GuildLogic.ShopButton(cost: number, points: number, owned: boolean): ButtonState
	if owned then
		return { Enabled = false, Text = "POSSUÍDO", Reason = "" }
	end
	if points < cost then
		return {
			Enabled = false,
			Text = `FALTAM {Format.Number(cost - points)}`,
			Reason = "Pontos de guilda insuficientes.",
		}
	end
	return { Enabled = true, Text = "COMPRAR", Reason = "" }
end

function GuildLogic.PointsText(points: number): string
	return `{Format.Number(points)} pts`
end

return GuildLogic
