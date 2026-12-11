# Checklist de publicação — Pixel Soul Legends (Fase 4)

Quem faz: **você** (Creator Hub e Studio). Eu preencho os ids no código quando você me passar a tabela do passo 6.
Nada aqui é feito automaticamente pelo projeto; os ids hoje valem `0` e o jogo ignora com aviso limpo.

## 1. Criar e publicar o place
1. No Studio, abra a build do jogo (`lune run tests/studio/build.luau play` gera `build/PixelSoulLegends_Play.rbxl` para testes; **para publicar use o projeto real**: `rojo build default.project.json -o build/PixelSoulLegends.rbxl`).
2. Não publique a build `_Play`/`_LiveTest`: elas contêm o harness de teste (`PSLPlayControl`/`PSLLiveTest`) e um id fictício de produto.
3. `File > Publish to Roblox As...` e crie a experiência (nome provisório: **Pixel Soul Legends**, configurável em `GameConstants`).
4. Em **Game Settings** do Studio: *Max Players* = **24**; *Allow Private Servers* ligado (VIP Servers; defina preço ou grátis conforme decidido no Gate 1); *Enable Studio Access to API Services* ligado (necessário para testar DataStore/MemoryStore no Studio).
5. Em *Security*: **Enable Studio Access to API Services** = ligado; mantenha *Allow HTTP Requests* desligado (o jogo não usa HTTP externo).

## 2. API Services usados pelo jogo (devem funcionar em servidor publicado)
DataStoreService (perfis com Session Lock + stores da Etapa 2), MemoryStoreService (Auction House e World Boss),
PolicyService (Paid Random Items), MarketplaceService (gamepasses/produtos), BadgeService.
`MessagingService` NAO e usado pelo codigo atual: o World Boss global sincroniza so por MemoryStore (HashMap atomico).
Teste: ao entrar, o Output **nao** deve mostrar `[profilestore]: Roblox API services unavailable`.

### 2.1 DataStores (nomes fixos no codigo; nao precisam ser criados no Creator Hub, nascem no primeiro uso)
| DataStore | Dono (arquivo) | Conteudo | Chave |
|---|---|---|---|
| `PlayerProfiles_v1` | `Core/DataService` (ProfileStore) | Perfil completo com Session Lock | `User_<UserId>` |
| `Guilds_v1` | `Systems/GuildService` | Guilda: membros, cargos, missoes semanais, loja, Guild Boss | id da guilda |
| `TradeAudit_v1` | `Systems/TradeService` | Auditoria das ultimas 20 trocas por jogador (so UserIds) + total diario enviado (teto de MarketShards) | `u<UserId>` / `d<UserId>` |
| `AuctionEscrow_v1` | `Systems/AuctionHouseService` (via `MarketStore`) | Escrow duravel do anuncio (item completo ate fechar), historico de vendas por item (mediana da faixa de preco) | `L:<ListingId>` / `H:<Kind>:<ItemId>` |
| `MailInbox_v1` | `Core/EconomyService` | Correio de jogador offline (entregas pendentes, idempotentes por `deliveryId`), drenado no login | `u<UserId>` |

Em producao, se o DataStore estiver indisponivel, Trade/Auction/Guild respondem `NotReady`/`Unavailable` (nunca caem para memoria).
O fallback em memoria existe so no Studio (`RunService:IsStudio()`), com `warn` no Output.

### 2.2 MemoryStore
| Mapa | Dono | Uso |
|---|---|---|
| `AuctionHouse_v1_Price`, `_Time`, `_Due` (SortedMap) e `_ById` (HashMap) | `MarketStore` / `AuctionHouseService` | Indice de busca por preco, por data e fila de vencimento (varredor de expiracao/reserva orfa) |
| `WorldBoss_v1` (HashMap) | `WorldBossService` | HP/dano global do ciclo, atualizado com `UpdateAsync` atomico; teto de dano por sync anti-exploit |

O que e so memoria do servidor (de proposito): salas de Raid, convites/ofertas de Trade em andamento, Training Dummy do VIP Server.
Tudo que dura (entradas diarias de Raid, cooldowns, dano do World Boss no ciclo, PvP diario, cooldown de guilda) fica no perfil.

## 3. Gamepasses (Creator Hub > Monetização > Passes) — 7
| Key (código) | Nome | Preço (Robux) | Descrição |
|---|---|---|---|
| SkipSummonAnimation | Pular Animação de Summon | 99 | Pule a animação dos Summons. |
| InstantCrestRoll | Reroll Instantâneo de Crest | 99 | Reroll de Crest sem tempo de espera. |
| SpeedBoost | Velocidade 3x | 149 | Libera a velocidade de batalha 3x. |
| BiggerBag | Mochila Maior | 149 | Aumenta a capacidade de heróis. |
| MorePetStorage | Mais Espaço de Pets | 149 | Aumenta a capacidade de pets. |
| Vip | VIP | 199 | +25% de gemas, 500 PremiumGems por dia, +6h de offline e tag dourada. |
| DoubleDrops | Drops em Dobro | 399 | Dobra Ouro, XP de conta e MarketShards de batalha. |

## 4. Developer Products (Creator Hub > Monetização > Produtos de desenvolvedor) — 6
| Key | Nome | Preço (Robux) | PremiumGems | Limite |
|---|---|---|---|---|
| gems_small | Punhado de Gemas | 49 | 300 | — |
| gems_medium | Bolsa de Gemas | 99 | 700 | — |
| gems_large | Baú de Gemas | 249 | 1900 | — |
| gems_huge | Cofre de Gemas | 499 | 4200 | — |
| gems_mega | Tesouro de Gemas | 999 | 9000 | — |
| starter_pack | Pacote Inicial | 149 | 1200 | 1 por conta (acima do limite vira 1050 PremiumGems) |

> Os produtos de gemas **não** são itens aleatórios; o Summon que as consome mostra as odds e respeita o `PolicyService` (regra do CLAUDE.md §1.5).

## 5. Badges (Creator Hub > Badges) — 21, ícone 512x512
O catálogo tem 21 badges (o CLAUDE.md fala em 20 como meta de design; o catálogo implementado tem 21). Crie uma badge por linha (nome e descrição abaixo; o ícone segue o template F do CLAUDE.md §4.2). Confira o custo/cota de criação de badges no Creator Hub antes de criar as 21.

| Key | Nome | Descrição |
|---|---|---|
| FirstSummon | Primeira Invocação | Realize seu primeiro Summon. |
| FirstVictory | Primeira Vitória | Vença sua primeira batalha. |
| FullTeam | Time Completo | Monte um time com 4 heróis e 1 pet. |
| FirstPetHatched | Primeiro Pet | Choque seu primeiro pet. |
| Chapter1 | Capítulo 1 Concluído | Conclua o Capítulo 1 da campanha. |
| Chapter5 | Capítulo 5 Concluído | Conclua o Capítulo 5 da campanha. |
| Chapter10 | Capítulo 10 Concluído | Conclua os 10 capítulos da campanha. |
| Level25 | Nível 25 | Alcance o nível de conta 25. |
| Level50 | Nível 50 | Alcance o nível de conta 50. |
| FirstAwakening | Primeiro Despertar | Desperte um herói pela primeira vez. |
| FirstRaid | Primeira Raid | Conclua sua primeira Raid. |
| AbyssRaid | Raid Abyss | Conclua uma Raid na dificuldade Abyss. |
| InfiniteWave50 | Onda 50 | Chegue à onda 50 do Modo Infinito. |
| WorldBossParticipant | Desafiante do Titã | Participe de um World Boss. |
| PvPWins10 | Duelista | Vença 10 duelos PvP. |
| MythicUnit | Lenda Viva | Obtenha uma unidade Mítica. |
| SecretOrDivineUnit | Segredo Revelado | Obtenha uma unidade Secreta ou Divina. |
| ShinyPet | Brilho Raro | Choque um pet Shiny. |
| IndexHalf | Meio Bestiário | Complete 50% do Index. |
| JoinGuild | Companheiro de Guilda | Entre em uma guilda. |
| Login7Days | Semana Fiel | Faça login por 7 dias consecutivos. |

## 6. Ids que voce me passa (eu preencho no codigo)
Envie uma tabela `Key -> id` para cada grupo:
- Gamepasses -> `GamepassId` em `src/shared/Constants/MonetizationCatalog.luau` (7 ids).
- Developer Products -> `ProductId` no mesmo arquivo (6 ids). O id ficticio `900000001` do `starter_pack` existe **so** no build de teste.
- Badges -> `BadgeId` em `src/shared/Constants/BadgeCatalog.luau` (21 ids).
- Artes dos 4 Secret: 4 `rbxassetid://` -> `saint_envoy`, `saint_envoy_awakened`, `shade_tamer`, `shade_tamer_awakened` em `AssetRegistry.luau`.
  Os 4 PNGs em `assets/processed/` sao `hero_saint_jojo.png`, `hero_saint_jojo_awakened.png`, `hero_megumi_mahoraga.png` e
  `hero_megumi_mahoraga_awakened.png`. **Atencao de IP**: os nomes de arquivo (e provavelmente o visual) referenciam personagens existentes.
  Substitua por arte original antes de enviar ao Asset Manager; sem os ids o jogo usa o stand-in procedural (nada quebra).
- Etapa 2 nao exige ids novos de Robux: Trade, Auction, Guilda, Raids, Infinite, World Boss e PvP usam apenas MarketShards/Gold de gameplay.
  Os custos/limites estao em `GameConstants` (`Auction`, `Trade`, `Mailbox`, `Guild`, `Raid`, `WorldBoss`, `PvP`, `Infinite`).

## 7. O que SO pode ser testado no place publicado
O Studio e o Lune nao reproduzem estes pontos; teste-os num servidor real (ou 2) antes de abrir ao publico:
- **VIP Server** (`game.PrivateServerId`/`PrivateServerOwnerId`): painel do dono, Training Dummy, convidado recusado, cooldowns/Raids/entradas diarias preservados ao fechar e reabrir.
- **MemoryStore real** (Auction House): busca/ordenacao/paginacao entre 2 SERVIDORES diferentes, compra concorrente cross-server, varredor de expiracao (24 h) e reserva orfa.
- **MemoryStore real** (World Boss): HP global e ranking de dano consistentes entre servidores e VIP; claim 1x por ciclo (janela de 20 min a cada hora, `os.time()`).
- **DataStore real**: `Guilds_v1`, `TradeAudit_v1`, `AuctionEscrow_v1`, `MailInbox_v1` (entrega a jogador OFFLINE e resgate no proximo login); escrita no Studio exige *Enable Studio Access to API Services*.
- **PolicyService real** por regiao (itens de origem paga e Paid Random Items) e **Friends reais** (Friend Bonus entre contas amigas).
- Gamepasses/Dev Products/Badges com ids reais (compra e `ProcessReceipt` idempotente).
- Carga: 24 jogadores com varias Raids/duelos simultaneos (CPU do `CombatEngine` a 5 Hz).

## 8. Antes de abrir ao publico
- [ ] `bash validate.sh` verde (stylua, selene, luau-lsp, specs, rojo build).
- [ ] Smoke de 2 jogadores e de VIP Server pelo roteiro (docs/ROTEIRO_TESTE_STUDIO.md), incluindo Trade, Leilao, Raid Co-op e Guilda.
- [ ] Todos os `GamepassId`/`ProductId`/`BadgeId` preenchidos (sem os avisos "ainda sem id" no Output).
- [ ] 4 artes Secret originais enviadas e ids colados em `AssetRegistry.luau`.
- [ ] Confirmar que nenhum aviso `... indisponivel em producao` de DataStore/MemoryStore aparece no servidor publicado (Auction/Trade/Guild/Mailbox).
- [ ] Icone, miniaturas e descricao da experiencia; classificacao etaria (questionario de maturidade) respondida.
- [ ] Revisao de IP: artes e nomes originais (ver aviso sobre os 4 PNGs de `assets/processed/` com nomes de personagens existentes).
- [ ] Servidor privado (VIP) testado: cooldowns, Raids e World Boss atrelados ao perfil/relogio global, nao a memoria do servidor.
- [ ] Taxas conferidas: Auction 10% venda + 2% listagem (queimadas), revenda 24 h, Trust Gate (Nivel 25, Cap. 5, 3 h, 14 dias ou caminho alternativo 40/8/10 h).
