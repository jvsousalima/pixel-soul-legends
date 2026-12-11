--!strict
--[[
	Testes do DuoCatalog e do CombatStyleCatalog (Agente 3, Fase 3.5).
	Rodar com: lune run tests/duo_catalog.spec.luau
]]

local AssetRegistry = require("../src/shared/Modules/AssetRegistry")
local AwakeningCatalog = require("../src/shared/Constants/AwakeningCatalog")
local CombatStyleCatalog = require("../src/shared/Constants/CombatStyleCatalog")
local DuoCatalog = require("../src/shared/Constants/DuoCatalog")
local EnemyCatalog = require("../src/shared/Constants/EnemyCatalog")
local GameConstants = require("../src/shared/Constants/GameConstants")
local HeroCatalog = require("../src/shared/Constants/HeroCatalog")
local PetCatalog = require("../src/shared/Constants/PetCatalog")
local Types = require("../src/shared/Types")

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

local function near(a: number, b: number): boolean
	return math.abs(a - b) < 1e-9
end

local function member(
	slot: number,
	heroId: string,
	energy: number,
	alive: boolean?,
	canAct: boolean?
): DuoCatalog.DuoMember
	return {
		Slot = slot,
		HeroId = heroId,
		Alive = alive ~= false,
		Energy = energy,
		CanAct = canAct ~= false,
	}
end

local function resolveId(clicked: number, members: { DuoCatalog.DuoMember }): string
	local duo, partner = DuoCatalog.Resolve(clicked, members)
	if duo == nil then
		return "none"
	end
	return `{duo.Id}:{tostring(partner)}`
end

-- ---------------------------------------------------------------------
-- Catálogo
-- ---------------------------------------------------------------------

local expectedIds = { "steam_eruption", "plasma_cross", "moonrune_dome", "molten_aegis", "eclipse_judgement" }
check("5 duplas", #DuoCatalog.All == 5)
for index, id in expectedIds do
	check("ordem de prioridade " .. id, DuoCatalog.All[index] ~= nil and DuoCatalog.All[index].Id == id)
end
check("catálogo congelado", table.isfrozen(DuoCatalog) and table.isfrozen(DuoCatalog.All))

local validStyles: { [string]: boolean } =
	{ MultiSlash = true, ElementRain = true, Pillars = true, Dome = true, Strike = true, XBurst = true }
local seenIds: { [string]: boolean } = {}
local seenPairs: { [string]: boolean } = {}
for _, def in DuoCatalog.All do
	check(def.Id .. ": id único", not seenIds[def.Id])
	seenIds[def.Id] = true
	check(def.Id .. ": ById e Get", DuoCatalog.ById[def.Id] == def and DuoCatalog.Get(def.Id) == def)
	check(def.Id .. ": nome e descrição", def.Name ~= "" and def.Description ~= "")
	check(def.Id .. ": 2 heróis distintos", #def.HeroIds == 2 and def.HeroIds[1] ~= def.HeroIds[2])
	for _, heroId in def.HeroIds do
		check(def.Id .. ": herói existe " .. heroId, HeroCatalog.ById[heroId] ~= nil)
	end
	local first, second = def.HeroIds[1], def.HeroIds[2]
	local key = if first < second then first .. "+" .. second else second .. "+" .. first
	check(def.Id .. ": par não repetido", not seenPairs[key])
	seenPairs[key] = true
	check(def.Id .. ": style válido", validStyles[def.Style] == true)
	check(def.Id .. ": VfxKeys não vazio", #def.VfxKeys > 0)
	for _, vfxKey in def.VfxKeys do
		check(def.Id .. ": vfx existe " .. vfxKey, AssetRegistry.GetVfx(vfxKey) ~= nil)
	end
	check(def.Id .. ": multiplicadores >= 0", def.PowerMultiplier >= 0 and def.HealMultiplier >= 0)
	check(def.Id .. ": causa dano ou cura", def.PowerMultiplier > 0 or def.HealMultiplier > 0)
	check(def.Id .. ": tem efeitos extras", #def.Effects > 0)
	for _, effect in def.Effects do
		check(def.Id .. ": efeito válido", effect.Chance > 0 and effect.Chance <= 1 and effect.DurationTicks >= 0)
	end
	check(def.Id .. ": congelada", table.isfrozen(def) and table.isfrozen(def.HeroIds) and table.isfrozen(def.Effects))
end

-- Estilos e alvos pedidos para cada dupla.
local steam = DuoCatalog.ById.steam_eruption
local plasma = DuoCatalog.ById.plasma_cross
local dome = DuoCatalog.ById.moonrune_dome
local aegis = DuoCatalog.ById.molten_aegis
local eclipse = DuoCatalog.ById.eclipse_judgement
check("steam: Pillars + fire_pillar", steam.Style == "Pillars" and steam.VfxKeys[1] == "fire_pillar")
check("steam: starters", steam.HeroIds[1] == "cinder_apprentice" and steam.HeroIds[2] == "brine_guardian")
check("plasma: MultiSlash + 2 vfx", plasma.Style == "MultiSlash" and #plasma.VfxKeys == 2)
check(
	"dome: aliados, cura, sem Interrupt",
	dome.Style == "Dome" and dome.Target == "AllAllies" and dome.HealMultiplier > 0
)
check("dome: sem dano e sem Interrupt", dome.PowerMultiplier == 0 and not dome.CanInterrupt)
check("aegis: Strike com 2 vfx", aegis.Style == "Strike" and #aegis.VfxKeys == 2)
check("eclipse: XBurst + eclipse_burst", eclipse.Style == "XBurst" and eclipse.VfxKeys[1] == "eclipse_burst")
for _, def in { steam, plasma, aegis, eclipse } do
	check(def.Id .. ": ofensiva interrompe", def.CanInterrupt and def.Target == "AllEnemies")
end

-- PowerMultiplier por golpe = (soma das Ultimates) * PowerBonus / 2: o bônus vale no TOTAL (2 golpes).
local bonus = GameConstants.Duo.PowerBonus
local function ultPower(heroId: string): number
	return HeroCatalog.ById[heroId].Ultimate.PowerMultiplier
end
local function sumPower(duo: Types.DuoUltimateDef): number
	return ultPower(duo.HeroIds[1]) + ultPower(duo.HeroIds[2])
end
check("steam: poder = soma * bônus / 2", near(steam.PowerMultiplier, sumPower(steam) * bonus / 2))
check("plasma: poder = soma * bônus / 2", near(plasma.PowerMultiplier, sumPower(plasma) * bonus / 2))
check("eclipse: poder = soma * bônus / 2", near(eclipse.PowerMultiplier, sumPower(eclipse) * bonus / 2))
for _, def in { steam, plasma, eclipse } do
	check(
		def.Id .. ": total dos 2 golpes = bônus * soma das Ultimates",
		near(def.PowerMultiplier * 2, sumPower(def) * bonus)
	)
end
check(
	"aegis: total dos 2 golpes = bônus * soma dos básicos",
	near(
		aegis.PowerMultiplier * 2,
		(HeroCatalog.ById.forge_warden.Basic.PowerMultiplier + HeroCatalog.ById.aurum_sentinel.Basic.PowerMultiplier)
			* bonus
	)
)
check(
	"dome: cura = soma das curas * bônus",
	near(
		dome.HealMultiplier,
		(
			HeroCatalog.ById.rune_tinkerer.Ultimate.HealMultiplier
			+ HeroCatalog.ById.chrono_weaver.Ultimate.HealMultiplier
		) * bonus
	)
)
check("aegis: tanques usam os básicos como base", aegis.PowerMultiplier > 0)

-- ForHero (prioridade = ordem do catálogo; despertado conta como base).
check("ForHero Blaze Snap = 2 duplas", #DuoCatalog.ForHero("cinder_apprentice") == 2)
check(
	"ForHero Blaze Snap: steam antes de plasma",
	DuoCatalog.ForHero("cinder_apprentice")[1].Id == "steam_eruption"
		and DuoCatalog.ForHero("cinder_apprentice")[2].Id == "plasma_cross"
)
check("ForHero herói sem dupla", #DuoCatalog.ForHero("solar_smith") == 0)
check("ForHero desconhecido", #DuoCatalog.ForHero("nao_existe") == 0)
check("ForHero despertado = base", #DuoCatalog.ForHero("chrono_weaver_awakened") == 1)
check("Get inexistente", DuoCatalog.Get("nao_existe") == nil)

-- ---------------------------------------------------------------------
-- Resolve: energia, vivo, pode agir
-- ---------------------------------------------------------------------

local function starters(blazeEnergy: number, torrentEnergy: number): { DuoCatalog.DuoMember }
	return { member(1, "cinder_apprentice", blazeEnergy), member(2, "brine_guardian", torrentEnergy) }
end

check("100/100 resolve", resolveId(1, starters(100, 100)) == "steam_eruption:2")
check("100/90 resolve (limite do parceiro)", resolveId(1, starters(100, 90)) == "steam_eruption:2")
check("100/89 não resolve", resolveId(1, starters(100, 89)) == "none")
check("99/100 clicando no 99 não resolve", resolveId(1, starters(99, 100)) == "none")
check("clicar no parceiro cheio resolve (100/90 invertido)", resolveId(2, starters(90, 100)) == "steam_eruption:1")
check("clicar em quem tem 90 não resolve", resolveId(1, starters(90, 100)) == "none")
check("slot inexistente", resolveId(4, starters(100, 100)) == "none")
check("lista vazia", resolveId(1, {}) == "none")

local deadPartner = starters(100, 100)
deadPartner[2] = member(2, "brine_guardian", 100, false, true)
check("parceiro morto", resolveId(1, deadPartner) == "none")
local deadActivator = starters(100, 100)
deadActivator[1] = member(1, "cinder_apprentice", 100, false, true)
check("acionador morto", resolveId(1, deadActivator) == "none")
local silencedPartner = starters(100, 100)
silencedPartner[2] = member(2, "brine_guardian", 100, true, false)
check("parceiro silenciado/atordoado (CanAct=false)", resolveId(1, silencedPartner) == "none")
local silencedActivator = starters(100, 100)
silencedActivator[1] = member(1, "cinder_apprentice", 100, true, false)
check("acionador sem poder agir", resolveId(1, silencedActivator) == "none")

-- Prioridade do Blaze Snap (em 2 duplas): a primeira pronta do catálogo vence.
local blazeTeam: { DuoCatalog.DuoMember } = {
	member(1, "cinder_apprentice", 100),
	member(2, "brine_guardian", 100),
	member(3, "lumen_cadet", 100),
}
check("Blaze Snap: steam vence plasma quando as duas estão prontas", resolveId(1, blazeTeam) == "steam_eruption:2")
blazeTeam[2] = member(2, "brine_guardian", 50)
check("Blaze Snap: plasma quando só ela está pronta", resolveId(1, blazeTeam) == "plasma_cross:3")
blazeTeam[3] = member(3, "lumen_cadet", 89)
check("Blaze Snap: nenhuma pronta", resolveId(1, blazeTeam) == "none")
check(
	"Torrent Guard só tem steam",
	resolveId(2, { member(1, "cinder_apprentice", 95), member(2, "brine_guardian", 100) }) == "steam_eruption:1"
)

-- Forma despertada conta como o herói base.
check(
	"despertado: chrono_weaver_awakened + rune",
	resolveId(1, { member(1, "chrono_weaver_awakened", 100), member(2, "rune_tinkerer", 95) }) == "moonrune_dome:2"
)
check(
	"despertado dos dois lados",
	resolveId(2, { member(1, "astral_arbiter_awakened", 92), member(2, "void_chronarch", 100) })
		== "eclipse_judgement:1"
)
-- Parceiro duplicado na equipe: usa o primeiro que esteja pronto.
check(
	"parceiro duplicado usa o pronto",
	resolveId(
		1,
		{ member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 10), member(3, "brine_guardian", 95) }
	) == "steam_eruption:3"
)

-- ---------------------------------------------------------------------
-- ReadyDuos (HUD)
-- ---------------------------------------------------------------------

local function readyIds(members: { DuoCatalog.DuoMember }): string
	local parts: { string } = {}
	for _, ready in DuoCatalog.ReadyDuos(members) do
		table.insert(parts, `{ready.Duo.Id}:{ready.SlotA}>{ready.SlotB}`)
	end
	return table.concat(parts, ",")
end

check("ready: nada pronto", readyIds(starters(50, 50)) == "")
check("ready: 100/90", readyIds(starters(100, 90)) == "steam_eruption:1>2")
check("ready: 90/100 (qualquer ordem, SlotA = quem aciona)", readyIds(starters(90, 100)) == "steam_eruption:2>1")
check("ready: 100/100 aciona o de menor slot", readyIds(starters(100, 100)) == "steam_eruption:1>2")
check("ready: 100/89", readyIds(starters(100, 89)) == "")
check("ready: 90/90 ninguém com energia cheia", readyIds(starters(90, 90)) == "")
check(
	"ready: herói só em UMA dupla (prioridade do catálogo)",
	readyIds({ member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 100), member(3, "lumen_cadet", 100) })
		== "steam_eruption:1>2"
)
check(
	"ready: sobra o outro par quando o primeiro não está pronto",
	readyIds({ member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 10), member(3, "lumen_cadet", 95) })
		== "plasma_cross:1>3"
)
check("ready: duas duplas independentes", readyIds({
	member(1, "cinder_apprentice", 100),
	member(2, "brine_guardian", 95),
	member(3, "astral_arbiter", 91),
	member(4, "void_chronarch", 100),
}) == "steam_eruption:1>2,eclipse_judgement:4>3")
check(
	"ready: morto/atordoado não conta",
	readyIds({ member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 100, false, true) }) == ""
		and readyIds({ member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 100, true, false) }) == ""
)
check(
	"ready: despertado = base",
	readyIds({ member(1, "rune_tinkerer_awakened", 100), member(2, "chrono_weaver_awakened", 96) })
		== "moonrune_dome:1>2"
)
local unsorted = { member(3, "brine_guardian", 95), member(1, "cinder_apprentice", 100) }
check(
	"ready: entrada fora de ordem não é alterada",
	readyIds(unsorted) == "steam_eruption:1>3" and unsorted[1].Slot == 3
)

-- ---------------------------------------------------------------------
-- CombatStyleCatalog
-- ---------------------------------------------------------------------

local validAttack: { [string]: boolean } = { Melee = true, Ranged = true, Heavy = true, Support = true }
for _, id in HeroCatalog.Order do
	local def = HeroCatalog.ById[id]
	local style = CombatStyleCatalog.GetAttackStyle(id)
	check(id .. ": estilo de ataque válido", validAttack[style] == true)
	check(id .. ": despertado igual ao base", CombatStyleCatalog.GetAttackStyle(id .. "_awakened") == style)
	local ultStyle = CombatStyleCatalog.GetUltimateStyle(def.Ultimate.Id, def.Ultimate)
	check(id .. ": estilo de ultimate válido", validStyles[ultStyle] == true)
end
for _, id in AwakeningCatalog.Order do
	local def = AwakeningCatalog.ById[id]
	check(
		id .. ": estilo de ultimate despertada",
		validStyles[CombatStyleCatalog.GetUltimateStyle(def.Ultimate.Id, def.Ultimate)] == true
	)
end
check("tank = Heavy", CombatStyleCatalog.GetAttackStyle("forge_warden") == "Heavy")
check("support = Support", CombatStyleCatalog.GetAttackStyle("tide_alchemist") == "Support")
check("dps = Melee", CombatStyleCatalog.GetAttackStyle("solar_smith") == "Melee")
check("Volt Ronin = Ranged", CombatStyleCatalog.GetAttackStyle("lumen_cadet") == "Ranged")
check("Rune Shaman = Ranged", CombatStyleCatalog.GetAttackStyle("rune_tinkerer") == "Ranged")
check("Saint Envoy = Ranged", CombatStyleCatalog.GetAttackStyle("saint_envoy") == "Ranged")
check("Shade Tamer = Heavy", CombatStyleCatalog.GetAttackStyle("shade_tamer") == "Heavy")
check("herói desconhecido = Melee", CombatStyleCatalog.GetAttackStyle("nao_existe") == "Melee")

local allEnemies = HeroCatalog.ById.solar_smith.Ultimate
check(
	"ultimate AllEnemies sem exceção = ElementRain",
	CombatStyleCatalog.GetUltimateStyle("x_ult", allEnemies) == "ElementRain"
)
check(
	"ultimate aliados = Dome",
	CombatStyleCatalog.GetUltimateStyle("x_ult", HeroCatalog.ById.forge_warden.Ultimate) == "Dome"
)
check(
	"ultimate inimigo único = MultiSlash",
	CombatStyleCatalog.GetUltimateStyle("x_ult", HeroCatalog.ById.dusk_pendulum.Ultimate) == "MultiSlash"
)
check("ultimate sem def = MultiSlash", CombatStyleCatalog.GetUltimateStyle("x_ult", nil) == "MultiSlash")
check(
	"exceção por SkillId (Abyss Blade = XBurst)",
	CombatStyleCatalog.GetUltimateStyle("void_chronarch_ult", HeroCatalog.ById.void_chronarch.Ultimate) == "XBurst"
)
check(
	"exceção por SkillId (Cinder = Pillars)",
	CombatStyleCatalog.GetUltimateStyle("cinder_apprentice_ult", nil) == "Pillars"
)

for _, id in PetCatalog.Order do
	check(id .. ": pet Ranged", CombatStyleCatalog.GetPetAttackStyle(id) == "Ranged")
end
for _, id in EnemyCatalog.Order do
	local style = CombatStyleCatalog.GetEnemyAttackStyle(id)
	check(id .. ": inimigo estilo válido", validAttack[style] == true)
end
for _, id in EnemyCatalog.Order do
	local style = CombatStyleCatalog.GetEnemyAttackStyle(id)
	if string.sub(id, 1, 7) == "minion_" then
		check(id .. ": minion = Melee", style == "Melee")
	elseif string.sub(id, 1, 6) == "brute_" then
		check(id .. ": brute = Heavy", style == "Heavy")
	end
end
check("chefe = Heavy", CombatStyleCatalog.GetEnemyAttackStyle("boss_slag_colossus") == "Heavy")

-- ---------------------------------------------------------------------
-- Novos heróis Secret (Fase 3.5)
-- ---------------------------------------------------------------------

local envoy = HeroCatalog.ById.saint_envoy
check("saint_envoy: Ultimate cura aliados", envoy.Ultimate.Target == "AllAllies" and envoy.Ultimate.HealMultiplier > 0)
check("saint_envoy: escudo/defesa/regeneração", #envoy.Ultimate.Effects >= 3)
local tamer = HeroCatalog.ById.shade_tamer
check("shade_tamer: AoE com Interrupt", tamer.Ultimate.Target == "AllEnemies" and tamer.Ultimate.CanInterrupt)
check(
	"shade_tamer: buffs de ataque e defesa",
	(function(): boolean
		local attackUp, defenseUp = false, false
		for _, effect in tamer.Ultimate.Effects do
			attackUp = attackUp or effect.Effect == "AttackUp"
			defenseUp = defenseUp or effect.Effect == "DefenseUp"
		end
		return attackUp and defenseUp
	end)()
)
check("novos heróis: sprites por id", envoy.SpriteKey == "saint_envoy" and tamer.SpriteKey == "shade_tamer")
check(
	"novos awakenings: SpriteKey <id>_awakened",
	AwakeningCatalog.ById.saint_envoy_awakened.SpriteKey == "saint_envoy_awakened"
		and AwakeningCatalog.ById.shade_tamer_awakened.SpriteKey == "shade_tamer_awakened"
)

-- ---------------------------------------------------------------------
-- Constantes do Duo
-- ---------------------------------------------------------------------

check("Duo.ActivatorEnergy == Combat.MaxEnergy", GameConstants.Duo.ActivatorEnergy == GameConstants.Combat.MaxEnergy)
check("Duo.InterruptManualOnly ligado ao engine (padrão true)", GameConstants.Duo.InterruptManualOnly == true)
check(
	"Duo.PartnerEnergyFraction em (0, 1]",
	GameConstants.Duo.PartnerEnergyFraction > 0 and GameConstants.Duo.PartnerEnergyFraction <= 1
)

-- ---------------------------------------------------------------------
-- Preview (mesma função do servidor, do HUD e do StateController)
-- ---------------------------------------------------------------------

local function previewId(
	clicked: number,
	members: { DuoCatalog.DuoMember },
	context: DuoCatalog.PreviewContext?
): string
	local duo, activator, partner = DuoCatalog.Preview(clicked, members, context)
	if duo == nil then
		return "none"
	end
	return `{duo.Id}:{tostring(activator)}>{tostring(partner)}`
end

check("preview: clique no acionador", previewId(1, starters(100, 95), nil) == "steam_eruption:1>2")
check("preview: clique no parceiro 95", previewId(2, starters(100, 95), nil) == "steam_eruption:1>2")
check("preview: clique no parceiro 90", previewId(2, starters(100, 90), nil) == "steam_eruption:1>2")
check("preview: parceiro 89 não", previewId(2, starters(100, 89), nil) == "none")
check("preview: 99 e 100 -> o 100 é o acionador", previewId(1, starters(99, 100), nil) == "steam_eruption:2>1")
check("preview: 90/90 ninguém cheio", previewId(1, starters(90, 90), nil) == "none")
check("preview: slot inexistente", previewId(7, starters(100, 100), nil) == "none")
check(
	"preview: clicado morto",
	previewId(2, { member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 100, false, true) }, nil) == "none"
)
check(
	"preview: clicado sem poder agir",
	previewId(2, { member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 100, true, false) }, nil) == "none"
)
check(
	"preview: parceiro sem poder agir",
	previewId(1, { member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 100, true, false) }, nil) == "none"
)
check(
	"preview: acionador (outro) sem poder agir",
	previewId(2, { member(1, "cinder_apprentice", 100, true, false), member(2, "brine_guardian", 95) }, nil) == "none"
)
check(
	"preview: despertado = base",
	previewId(1, { member(1, "rune_tinkerer_awakened", 95), member(2, "chrono_weaver_awakened", 100) }, nil)
		== "moonrune_dome:2>1"
)

-- Prioridade do catálogo (Blaze Snap em 2 duplas), também clicando no parceiro.
local blazeAll: { DuoCatalog.DuoMember } =
	{ member(1, "cinder_apprentice", 100), member(2, "brine_guardian", 95), member(3, "lumen_cadet", 100) }
check("preview: Blaze clica -> steam (prioridade)", previewId(1, blazeAll, nil) == "steam_eruption:1>2")
check("preview: Volt Ronin clica -> plasma com o Blaze", previewId(3, blazeAll, nil) == "plasma_cross:3>1")
check("preview: Torrent clica (parceiro) -> steam", previewId(2, blazeAll, nil) == "steam_eruption:1>2")

-- Regra A2: chefe carregando, dupla que não interrompe não substitui solo que interrompe.
local domeTeam: { DuoCatalog.DuoMember } = { member(1, "rune_tinkerer", 100), member(2, "chrono_weaver", 100) }
local charging: DuoCatalog.PreviewContext = { BossCharging = true, SoloInterrupts = { [1] = false, [2] = true } }
local idle: DuoCatalog.PreviewContext = { BossCharging = false, SoloInterrupts = { [1] = false, [2] = true } }
check("A2: Chrono (solo interrompe) cai na solo com chefe carregando", previewId(2, domeTeam, charging) == "none")
check("A2: Rune (solo não interrompe) mantém a dupla", previewId(1, domeTeam, charging) == "moonrune_dome:1>2")
check("A2: sem chefe carregando, a dupla vale", previewId(2, domeTeam, idle) == "moonrune_dome:2>1")
check("A2: contexto nil não suprime", previewId(2, domeTeam, nil) == "moonrune_dome:2>1")
check("A2: SoloInterrupts ausente não suprime", previewId(2, domeTeam, { BossCharging = true }) == "moonrune_dome:2>1")
local chronoFull: { DuoCatalog.DuoMember } = { member(1, "rune_tinkerer", 95), member(2, "chrono_weaver", 100) }
check("A2: clique no parceiro com acionador de solo que interrompe", previewId(1, chronoFull, charging) == "none")
local aegisTeam: { DuoCatalog.DuoMember } = { member(1, "forge_warden", 100), member(2, "aurum_sentinel", 100) }
check(
	"A2: dupla que interrompe vale com chefe carregando",
	previewId(1, aegisTeam, { BossCharging = true, SoloInterrupts = { [1] = false, [2] = false } })
		== "molten_aegis:1>2"
)
check(
	"A2: dupla que interrompe vale mesmo se a solo também interrompe",
	previewId(1, starters(100, 100), { BossCharging = true, SoloInterrupts = { [1] = true, [2] = false } })
		== "steam_eruption:1>2"
)

-- Preview concorda com Resolve para o clique no acionador (sem contexto) em todas as combinações.
do
	local divergences = 0
	local energyList = { 100, 95, 90, 89, 50, 0 }
	for _, def in DuoCatalog.All do
		for _, energyA in energyList do
			for _, energyB in energyList do
				local members = { member(1, def.HeroIds[1], energyA), member(2, def.HeroIds[2], energyB) }
				for clicked = 1, 2 do
					local resolved, resolvedPartner = DuoCatalog.Resolve(clicked, members)
					local previewed, activator, partner = DuoCatalog.Preview(clicked, members, nil)
					local clickedEnergy = if clicked == 1 then energyA else energyB
					if clickedEnergy >= 100 then
						if resolved ~= previewed or resolvedPartner ~= partner then
							divergences += 1
						end
						if previewed ~= nil and activator ~= clicked then
							divergences += 1
						end
					elseif resolved ~= nil then
						divergences += 1
					end
				end
			end
		end
	end
	check("Preview x Resolve: sem divergência no clique do acionador", divergences == 0)
end

-- ---------------------------------------------------------------------
-- Contrato: efeitos benéficos em habilidade de alvo HOSTIL só em skills explicitamente permitidas
-- (o engine aplica esses efeitos à equipe de quem usou; ver SUPPORTIVE_EFFECTS no CombatEngine)
-- ---------------------------------------------------------------------

do
	local supportive: { [string]: boolean } =
		{ AttackUp = true, DefenseUp = true, SpeedUp = true, Regen = true, Shield = true }
	local hostileRules: { [string]: boolean } =
		{ FrontEnemy = true, LowestHpEnemy = true, RandomEnemy = true, AllEnemies = true }
	local allowed: { [string]: boolean } = { shade_tamer_ult = true, shade_tamer_awakened_ult = true }
	local found: { [string]: boolean } = {}
	local unexpected: { string } = {}
	local function scan(skill: any)
		if skill == nil or hostileRules[skill.Target] ~= true then
			return
		end
		for _, effect in skill.Effects do
			if supportive[effect.Effect] == true then
				found[skill.Id] = true
				if not allowed[skill.Id] then
					table.insert(unexpected, skill.Id)
				end
				return
			end
		end
	end
	for _, id in HeroCatalog.Order do
		local def = HeroCatalog.ById[id]
		scan(def.Basic)
		scan(def.Ultimate)
		scan(def.Passive)
	end
	for _, id in AwakeningCatalog.Order do
		scan(AwakeningCatalog.ById[id].Ultimate)
	end
	for _, id in PetCatalog.Order do
		scan(PetCatalog.ById[id].Skill)
	end
	for _, id in EnemyCatalog.Order do
		local def = EnemyCatalog.ById[id]
		scan(def.Basic)
		scan(def.Ultimate)
		scan(def.TelegraphSkill)
	end
	if #unexpected > 0 then
		print("  skills com buff em alvo hostil fora da whitelist: " .. table.concat(unexpected, ", "))
	end
	check("contrato: nenhuma skill hostil com buff fora da whitelist", #unexpected == 0)
	for id in allowed do
		check("contrato: whitelist não está obsoleta (" .. id .. ")", found[id] == true)
	end
end

print(`duo_catalog: {passed} ok, {failed} falhas`)
if failed > 0 then
	error("testes do DuoCatalog falharam")
end
