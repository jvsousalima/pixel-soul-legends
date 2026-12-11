# Pivot Visual — Anime Shonen 2D (contrato único para Agentes 3, 4 e 5)

Decisão do usuário (2026-12-10): trocar o tema "Arcanepunk Celestial" por **Anime Shonen** (IP 100% original),
trocar a arena 3D por um **palco 2D em tela cheia sempre vivo atrás de HUD e painéis**, usar a arte 32-bit real de
`assets/processed/` e repaginar HUD/painéis em estilo JRPG retrô (dourado + índigo).
**Backend, `NetworkSchema`, `Types` e todos os `Id` ficam intactos.** Só mudam textos visíveis (Name/Title/Description).

Regras gerais: `--!strict`, sem `...`/TODO, sem `rbxassetid://` inventado, `ImageLabel.ResampleMode = Enum.ResamplerMode.Pixelated`
(a propriedade se chama `ResampleMode`), nada de commit, só edite os SEUS arquivos (se precisar de mudança em arquivo de
outro dono, descreva no relatório). Validação: `stylua src tests`, `selene src tests`, `luau-lsp analyze` (ver
`tests/` + CLAUDE.md §0.4) e `lune run tests/<spec>.luau` para todas as specs.

## 1. Artes já enviadas ao Roblox (ids reais, todos carregam com Success)

| Chave | Arquivo | Id |
|---|---|---|
| hero_flame_alchemist | hero_flame_alchemist.png (384x384) | rbxassetid://76991444117612 |
| hero_thunder_ronin | hero_thunder_ronin.png (384x384) | rbxassetid://106461062842845 |
| hero_spirit_warden | hero_spirit_warden.png (384x384) | rbxassetid://80340113679329 |
| hero_eclipse_sovereign | hero_eclipse_sovereign.png (384x384) | rbxassetid://89139303623295 |
| boss_crimson_oni | boss_crimson_oni.png (480x480) | rbxassetid://95798382488220 |
| bg_lantern_fortress | bg_lantern_fortress.png (1440x810, 16:9) | rbxassetid://105891726422074 |
| banner_eclipse_rivals | banner_eclipse_rivals.png (1440x810, 16:9) | rbxassetid://84920138723379 |
| vfx_anime_slash | vfx_anime_slash.png (384x384, arco azul, curva aberta para a esquerda) | rbxassetid://86715172416736 |
| minion_shadow_rogue | minion_shadow_rogue.png (coluna Minion, olha para a esquerda) | rbxassetid://86057440059717 |
| minion_cursed_oni | minion_cursed_oni.png (coluna Brute, olha para a esquerda) | rbxassetid://84335909004455 |
| vfx_fire_pillar | vfx_fire_pillar.png (384x384, coluna de fogo vertical) -> `Vfx.fire_pillar` | rbxassetid://91863295028483 |
| vfx_lightning_strike | vfx_lightning_strike.png (384x384, raio + explosão no chão) -> `Vfx.lightning_strike` | rbxassetid://109324116347517 |
| vfx_eclipse_burst | vfx_eclipse_burst.png (384x384, esfera escura com X vermelho) -> `Vfx.eclipse_burst` | rbxassetid://75212527269656 |

Heróis e chefe: sprites de corpo inteiro com fundo transparente, heróis olham para a **direita**, chefe para a **esquerda**.
Os minions `minion_shadow_rogue` (coluna Minion) e `minion_cursed_oni` (coluna Brute) foram enviados na Fase 3.5 e já estão
no registro (os stand-ins abaixo só valem se uma dessas chaves voltar a ficar vazia).

## 2. Mapeamento de sprites (aprovado)

Sprites próprios (override com id real): `cinder_apprentice` = flame (Blaze Snap); `lumen_cadet` = thunder (Volt Ronin);
`aurum_sentinel` = spirit (Aura Paladin); `void_chronarch` = eclipse (Abyss Blade, destaque do banner, **sprite exclusivo
dele**); `boss_slag_colossus` = boss (Crimson Shogun).

Stand-ins (alias para sprite real, nunca Pixel Grid para heróis/inimigos que tenham alias):
- Pool de stand-in de heróis = {flame, thunder, spirit}. Regra: Tank -> spirit; Support -> thunder; DPS -> flame se o
  elemento for Fire/Water/Nature, thunder se Light/Dark. **Os 3 iniciais precisam ter sprites distintos**:
  `cinder_apprentice` = flame, `brine_guardian` (Tank) = spirit, `gear_sprout` (Support) = thunder (a regra acima já fecha isso).
- Awakened = sprite do herói base + efeito visual de awakening (aura dourada).
- Chefes (todos) = boss; diferencie por tinta do elemento (ImageColor3 suave) e escala.
- Minions (`minion_*`) usam a chave `minion_shadow_rogue`, brutes (`brute_*`) a chave `minion_cursed_oni`. Enquanto vazias:
  minion = sprite de herói espelhado com tinta sombria (silhueta de "soldado sombrio") e brute = boss em ~75% da escala,
  ambos com tinta/anel do elemento. Quando o usuário avisar, basta preencher as duas chaves no registro.
- Pets (8): ainda sem arte, ficam no Pixel Grid atual.
- Hit flash: **vermelho/tinteado** (ImageColor3), sem silhuetas brancas.

## 3. Contrato de camadas e layout (Agente 4 <-> Agente 5)

- Palco: `ScreenGui` "PSL_Stage", `DisplayOrder = 1`, `ScreenInsets = None`, `IgnoreGuiInset = true`, `ResetOnSpawn = false`,
  nunca captura input (`Active = false`, sem botões). HUD 10, Scrim 19, Painéis 20, Modais 40, Avisos 50, Loading 100 (como hoje).
- O palco **nunca é pausado nem escondido** quando um painel abre; o Scrim fica translúcido (~0.45) para o palco aparecer.
- Zonas (fração da altura da tela): HUD topo ocupa até 15%; HUD rodapé (cards dos heróis + SUMMON) ocupa até 28%;
  barra de botões à esquerda ocupa até 12% da largura. A linha dos pés das unidades fica entre 58% e 72% da altura;
  aliados em x 8%–40%, inimigos em x 60%–92% (chefe maior, encostado à direita). Tamanho das unidades proporcional à altura.
- Sem batalha (`StateController.GetBattle() == nil`): o palco mostra a formação ociosa do time (4 heróis + pet) à esquerda.
  Com `Session.PrivateServer.TrainingDummyEnabled`, mostra o boneco de treino à direita.
- Auto-start (Agente 5, no HUD): ao ficar pronto sem batalha, inicia o próximo estágio via `StateController.StartBattle`
  (usando `Progress.NextStageIndex` / `Progress.StageIdFromIndex`), com retry curto e sem spam; depois disso o laço vem do
  `AutoContinue` do servidor. Tudo que existia (Repetir/Próximo, retirar-se, velocidade, Auto, Interrupt) continua acessível.

### API nova em `AssetRegistry` (Agente 4 implementa; Agente 5 consome)

```
AssetRegistry.Backdrops: { [string]: ImageSpec }   -- chaves: "lantern_fortress" (palco), "eclipse_rivals" (banner do Summon)
AssetRegistry.Vfx: { [string]: ImageSpec }         -- chave: "anime_slash"
AssetRegistry.GetBackdrop(key: string): ImageSpec? -- Image == "" => fallback do chamador (cor sólida/gradiente)
AssetRegistry.GetVfx(key: string): ImageSpec?
```
`SpriteRenderer.CreateSprite / CreatePortrait / CreateIcon` mantêm a assinatura; a resolução de alias é interna.
Telegraph e "BREAK!" são desenhados pelo palco; o indicador de Interrupt dos cards continua do HUD.

Mundo 3D (Fase 4): o lobby steampunk e as 5 arenas 3D temáticas foram substituídos por um lobby mínimo e neutro (9 peças:
chão, plaza, `PSLSpawn`, base e ponto `TrainingDummyPoint` do VIP Server, 4 paredes invisíveis) construído por
`ArenaBuilderService`; `ArenaThemeId` segue nos contratos e só escolhe cenário/background do palco 2D.

## 4. Tabela de nomes aprovada (Ids não mudam)

Clãs (`GameConstants.Element.Faction`, dono: Orquestrador): Fire "Clã da Brasa", Water "Dojo da Maré Azul",
Nature "Irmandade da Floresta", Light "Ordem do Alvorecer", Dark "Seita do Eclipse".

Heróis (Name / Title PT / Basic - Ultimate - Passiva; reescreva também as Description mantendo a mecânica idêntica):

| Id | Name | Title | Basic / Ultimate / Passive |
|---|---|---|---|
| cinder_apprentice | Blaze Snap | Estalo Flamejante | Ember Jab / Flare Burst / — |
| forge_warden | Magma Bulwark | Muralha de Magma | Lava Slam / Magma Guard / Scorched Hide |
| solar_smith | Sunfire Striker | Golpe do Sol Nascente | Sun Fang Slash / Supernova Fist / Burning Resolve |
| phoenix_horologist | Ashen Phoenix | Fênix das Cinzas | Cinder Claw / Rebirth Flame / Phoenix Heart |
| brine_guardian | Torrent Guard | Escudo da Torrente | Wave Bash / Tidal Wall / Tide Skin |
| chrono_weaver | Mist Sage | Sábio da Névoa | Mist Thrust / Moonlit Seal / Calm Insight |
| tide_alchemist | Dew Priestess | Sacerdotisa do Orvalho | Dewdrop Splash / Healing Tide / Clear Spring |
| abyssal_distiller | Maelstrom Monk | Monge do Redemoinho | Whirl Palm / Maelstrom Fist / — |
| gear_sprout | Sprout Scout | Broto Explorador | Sprout Pat / Bloom Mend / — |
| rune_tinkerer | Rune Shaman | Xamã das Runas | Rune Tap / Rune Overdrive / Shaman's Tuning |
| thorn_automaton | Bramble Guardian | Guardião dos Espinhos | Thorn Slam / Bramble Storm / Bark Skin |
| verdant_clockmaker | World Tree Oracle | Oráculo da Árvore-Mundo | Vine Lash / Everbloom Rite / Evergreen Chant |
| lumen_cadet | Volt Ronin | Andarilho do Relâmpago | Thunder Slash / Storm Volley / — |
| aurum_sentinel | Aura Paladin | Paladino da Aura | Radiant Strike / Aura Bastion / Guardian Aura |
| star_cartographer | Comet Mystic | Mística do Cometa | Star Mark / Comet Guide / Guiding Light |
| astral_arbiter | Radiant Sovereign | Soberano Radiante | Radiant Arc / Heaven's Verdict / Radiant Crown |
| dusk_pendulum | Shadow Fang | Presa da Sombra | Fang Cut / Fatal Fang / — |
| eclipse_gearwright | Eclipse Duelist | Duelista do Eclipse | Shadow Lash / Eclipse Barrage / — |
| umbral_regulator | Night Bastion | Bastião da Noite | Dark Strike / Night Decree / Steady Guard |
| void_chronarch | Abyss Blade | Lâmina do Abismo | Void Slash / Crimson Eclipse / Abyssal Thirst |

Awakenings (Name; Ultimate do awakening): chrono_weaver_awakened "Mist Sage, Lua Cheia" (Full Moon Seal);
rune_tinkerer_awakened "Rune Shaman, Ancestral" (Ancestral Rune Overdrive); thorn_automaton_awakened "Bramble Guardian, Rei dos
Espinhos" (Thornking Storm); solar_smith_awakened "Sunfire Striker, Sol Pleno" (Sunborn Supernova);
star_cartographer_awakened "Comet Mystic, Chuva de Estrelas" (Starfall Guidance); umbral_regulator_awakened "Night Bastion,
Meia-Noite Eterna" (Midnight Decree); phoenix_horologist_awakened "Ashen Phoenix, Renascimento Dourado" (Golden Rebirth);
astral_arbiter_awakened "Radiant Sovereign, Coroa de Luz" (Crown Judgement).

Inimigos comuns: minion_fire Ember Imp / brute_fire Blaze Ogre; minion_water Mist Spirit / brute_water Tide Brute;
minion_nature Thorn Sprite / brute_nature Moss Golem; minion_light Spark Wisp / brute_light Sun Statue;
minion_dark Night Wraith / brute_dark Eclipse Fiend. `training_dummy` fica como está.

Capítulos e chefes (Chapter Name; Boss Name; Ultimate; Telegraph):
1 Lantern Fortress; Crimson Shogun (boss_slag_colossus); Crimson Flame Rain; Shogun's Final Cut ·
2 Azure Harbor; Azure Sea Dragon (boss_brineglass_leviathan); Crystal Wave; Crushing Deep ·
3 Whispering Bamboo Grove; Elder Treant (boss_rootwork_behemoth); Thorn Barrage; Rooted Smash ·
4 Dawn Temple Summit; Golden Colossus (boss_gilded_orrery_titan); Halo Sweep; Sunbreak Judgement ·
5 Eclipse Shrine; Eclipse Warlord (boss_hourless_warden); Dead Moon; Eclipse Execution ·
6 Magma Dojo; Volcano Tyrant (boss_magma_pendulum); Lava Smash; Eruption Arc ·
7 Sunken Temple; Sunken Admiral (boss_drowned_astrolabe); Whirlpool Slash; Deep Sea Verdict ·
8 Jade Pagoda; Jade Wyrm (boss_verdigris_wyrm); Venom Spores; Coil Crush ·
9 Celestial Gate; Radiant Seraph (boss_meridian_seraph); Zenith Lance; Heaven's Gate ·
10 Midnight Citadel; Eternal Night Emperor (boss_eternal_escapement); Silent Moon; Endless Dusk.

Títulos (só o texto muda): title_brass_baron "Lorde da Brasa"; title_star_cartographer "Caçador de Cometas";
title_gear_pilgrim "Peregrino do Dojo"; title_apprentice_tinker "Novato Promissor"; title_master_artificer "Mestre do Dojo";
title_titan_challenger "Desafiante do Colosso"; title_archivist "Arquivista dos Heróis". Os demais ficam iguais.

Team-Ups: teamup_solar_forge "Clã da Brasa Unido"; teamup_alchemic_tide "Maré do Dojo Azul"; teamup_gear_garden "Floresta Viva";
teamup_golden_observatory "Alvorecer Unido"; teamup_eclipse_clockwork "Eclipse Total"; teamup_clockwork_duet "Dueto de Mestres";
teamup_unbreakable_hearth "Fortaleza Inquebrável"; teamup_alchemists_circle "Círculo dos Curandeiros";
teamup_dawn_and_dusk fica "Aurora e Crepúsculo". Reescreva também as Description sem termos de engrenagem/relojoaria.

Pets: cog_beetle "Jade Beetle"; lumen_moth "Glow Moth"; umbra_gearcat "Shadow Cat"; brass_phoenixling "Phoenix Chick";
chrono_koi "Moon Koi"; orrery_fox "Sun Fox"; ember_wisp e mist_kelpie ficam. Reescreva as Description sem termos de relojoaria.

Meta: não deve sobrar nenhum nome/descrição visível com engrenagem, relógio, latão, alquimia ou "Arcanepunk".
Nomes internos de tokens de cor (ex.: `Brass`) e Ids não precisam mudar.

## 5. Fase 3.5 — Arte pendente e coreografias do palco (Agente 4)

### 5.1 Heróis Secret ainda SEM upload (PENDENTE de upload pelo usuário)

Os PNGs já existem em `assets/processed/`, mas **nenhum foi enviado ao Roblox** e nenhum id foi inventado. Enquanto o
`Image` estiver vazio em `SPRITE_OVERRIDES` (`src/shared/Modules/AssetRegistry.luau`), o registro usa um stand-in
(sprite real do papel/elemento, tinta suave Light `#FFE8A0` / Dark `#9CA2CC`; awakened = base + aura dourada).

| Chave no registro | Arquivo local | Id Roblox | Estado |
|---|---|---|---|
| saint_envoy | hero_saint_jojo.png | (vazio) | PENDENTE de upload pelo usuário |
| saint_envoy_awakened | hero_saint_jojo_awakened.png | (vazio) | PENDENTE de upload pelo usuário |
| shade_tamer | hero_megumi_mahoraga.png | (vazio) | PENDENTE de upload pelo usuário |
| shade_tamer_awakened | hero_megumi_mahoraga_awakened.png | (vazio) | PENDENTE de upload pelo usuário |

Para ligar a arte: enviar pelo Asset Manager, colar `rbxassetid://<n>` no campo `Image` da chave correspondente em
`SPRITE_OVERRIDES` (todos com `Faces = "Right"`) e rodar `lune run tests/a4_sprites.spec.luau`. Se só o base tiver arte, o
awakened continua sendo base + aura.

### 5.2 Coreografias do palco (`BattleStageController` + `StageFx` + `StageFxPlan`)

- Ataque básico por `AttackStyle` (`CombatStyleCatalog`): Melee = avanço rápido + rastros (afterimages) + corte tingido;
  Ranged = pose de disparo + projétil pixelado (Luz usa `lightning_strike` como feixe) + estouro; Heavy = salto + onda de
  choque no pouso + micro tremor; Support = flutuação + pulso/feixe de luz (cura: pilar de luz + faíscas).
- Ultimate por `UltimateStyle`: escurece o fundo + linhas de velocidade + MultiSlash (cortes em X), ElementRain (colunas caem),
  Pillars (sobem dos pés), Dome (casco + pilares de luz), Strike (golpe central), XBurst (esfera com X + cortes cruzados).
  VFX: `fire_pillar` (Fogo), `lightning_strike` (Luz), `eclipse_burst` (Trevas), `anime_slash` (Água/Natureza e cortes).
- `DuoUltimate`: cut-in duplo split-screen (duas faixas na cor de cada elemento, dois retratos, nome da técnica ao centro),
  avanço conjunto e VFX de duas cores/efeitos (`DuoCatalog.VfxKeys`). Um cut-in por evento; evento desconhecido é ignorado.
- Orçamento: `GameConstants.Duo.MaxVfxPerSecond` (24) com essenciais sempre passando; a partir de
  `DisableSecondaryVfxAtSpeed` (3x) descartam-se speedlines, rastros e VFX secundários (cut-in vira versão curta); tela
  pequena (altura < 520) e `ReducedMotionEnabled` usam o perfil Reduced. Tudo via TweenService/`task.delay`, com pool, e
  `StageFx.Reset()` ao fim da batalha.
