# Roteiro de teste manual no Studio (2 jogadores)

Objetivo: confirmar em ~15 minutos o que o Lune nao cobre (Players/amigos reais, replicacao, UI). O resto ja e
verificado por `lune run tests/a1_two_players.spec.luau` (servicos reais em mundo falso: isolamento de batalha,
Friend Bonus, VIP Server dono x convidado, Training Dummy, cooldowns no perfil, limpeza no PlayerRemoving) e, na Etapa 2,
Raid Co-op em dupla (HP do chefe compartilhado), Trade direto (convite, oferta, confirmacao dupla, countdown, atomicidade,
Soulbound) e Leilao (listar, compra concorrente, proventos pelo Mailbox real).

## Preparo

1. `bash validate.sh` verde e `rojo serve` (porta 34872) conectado ao place de teste local. NAO use o place "voxel".
2. Studio: aba **Test > Clients and Servers**, `Players = 2`, **Start**. Abre 1 servidor + 2 clientes.
3. Output (servidor): filtre por `[`. Avisos ESPERADOS (nao sao erro):
   - `[MonetizationService] DevProduct ... ainda sem id ... (0); ignorado` (6 produtos)
   - `[MonetizationService] Gamepass ... ainda sem id ... (0); ignorado` (7 gamepasses)
   - `BadgeId 0` das badges (recompensa interna e concedida; aviso limpo)
   - `[AntiAbuse] {...Signal...}` somente nos passos que provocam sinal de proposito.
   Qualquer `Error`, `stack`, `attempt to` ou `REPARO NECESSARIO` e falha.

## Passo a passo

1. **Entrada**: os dois clientes chegam ao lobby, HUD aparece, sem erro no Output do servidor nem dos clientes.
2. **Batalha simultanea**: em cada cliente, faca Summon (ou use o time inicial) e inicie `Story 1-1`.
   Esperado: cada um ve so a propria arena; HP/ondas independentes; as duas terminam sem travar.
3. **Isolamento**: no Cliente 1 aperte Retreat no meio da batalha. Cliente 2 continua lutando e, ao vencer,
   so o Cliente 2 recebe ouro/XP e avanca a campanha.
4. **Saida no meio da batalha**: Cliente 1 inicia batalha, feche a janela do Cliente 1. Cliente 2 nao pode
   sofrer erro, perder batalha ou receber recompensa extra. Servidor: sem erro de `PlayerRemoving`.
5. **Friend Bonus**: precisa de 2 contas reais que sejam amigas (Studio local usa a conta logada nos dois
   clientes, entao ambos tendem a nao ser amigos entre si). Com amigas: a HUD mostra `+5%` nos dois.
   Sem amizade: `+0%`. Para conferir sem amizade real, rode o spec Lune (teto de +20% incluido).
6. **Offline / Codigos**: abra o painel de Codigos; resgate um codigo valido em um cliente e confirme que o
   outro nao muda. (Opcional.)
7. **VIP Server (simulado)**: o Studio nao permite definir `game.PrivateServerId`. Use o place publicado:
   Roblox Creator Hub > Servidores privados, ou o spec Lune (que simula `PrivateServerId`/dono). No place
   publicado: o dono ve o PrivateServerPanel e liga o Training Dummy; o convidado nao ve as acoes, e se forcar o
   Remote recebe recusa e o Output mostra `Invalid:SetTrainingDummy:NotOwner`. O treino nao paga ouro/XP.
   Fechar e reabrir o servidor privado NAO reseta cooldowns nem recompensas (ficam no perfil).
8. **Sonda opcional (place LiveTest)**: `lune run tests/studio/build.luau` gera
   `build/PixelSoulLegends_LiveTest.rbxl` (sem UI). Em cada cliente chame o RemoteFunction
   `ReplicatedStorage.PSLLiveTest` com `"TwoPlayerProbe"` e confira `PlayersInServer = 2`, `BattleId` distinto,
   `ActiveBattles` igual ao numero de batalhas abertas, `Locked = false` em repouso e `RiskScore = 0`.

## Etapa 2: sistemas novos com 2 clientes

Cobertos por Lune (`a1_two_players`, `a2_trade`, `a2_auction`, `a2_guild*`, `a3c_*`, `a3d_raid`, `a3e_*`, `a1_mailbox`); aqui
voce confere o que depende de Players/UI/replicacao reais. Cliente 1 = A, Cliente 2 = B. No place LiveTest, chame
`ReplicatedStorage.PSLLiveTest` (RemoteFunction) com as acoes abaixo para pular o grind:

- `"PrepareMarket"`: libera o Trust Gate (Nivel 60, Cap. 6, 4 h), +5000 MarketShards e entrega 2 herois negociaveis (`umbral_regulator`, `eclipse_gearwright`). Chame em A e em B.
- `"GrantGearKit"`: kit de Gear/Crests + ouro/shards para a aba GEAR & CRESTS.
- `"Etapa2Probe"`: MarketShards, itens no correio, anuncios ativos, herois, raids concluidas, entradas de Raid, salas ativas, lock. Compare A x B apos cada passo.
- `"JumpTo"` `{Stage=..., HeroLevel=...}` para ter nivel/time fortes antes das Raids (Raid Normal pede Nivel 20 de conta; use `PrepareBoss`/`JumpTo`).

Avisos esperados extras: `[MarketStore]/[AuctionHouse] ... indisponivel no Studio: usando ... em memoria` e o mesmo para Guild/Trade
(fallback so do Studio, e em memoria DO SERVIDOR: A e B no mesmo servidor de teste enxergam o mesmo mercado). `[AntiAbuse] ... Invalid:TradeBlockedItem`
ou `AuctionBlockedItem` so aparecem nos passos que tentam item Soulbound de proposito.

### E2.1 Gear e Crests (1 cliente basta)
1. `GrantGearKit`, abra **BAG > GEAR & CRESTS**. Equipe Gear nos 4 slots de um heroi e um Crest; o Power do time sobe.
2. Reforge ate o limite (custo Ouro+Shards cresce); Crest Reroll com Stat Lock (custo cresce por trava). Gear/Crest equipado nao pode ser vendido.
3. Reentre: tudo persiste. Soulbound/origem aparece no tooltip.

### E2.2 Trade direto (A e B)
1. `PrepareMarket` em A e B. Em A: Trade com B (convite). B recebe o aviso e aceita.
2. A oferece 1 heroi + 100 shards; B oferece 10 shards. Tentar oferecer heroi do time, Locked ou Soulbound: recusado com aviso (e sinal de risco no Output).
3. Ambos confirmam: aparece o **countdown de 5 s**. Mude a oferta no meio: confirmacoes e contagem **zeram**.
4. Reconfirme e espere: troca **atomica** (heroi muda de dono, shards ajustados, `Source = Trade`). `Etapa2Probe` em A e B confere os saldos.
5. Feche o cliente de B durante o countdown: a troca cancela e A mantem tudo.
6. Conta sem requisito (nao rode `PrepareMarket`) nao consegue iniciar Trade (mensagem de Trust Gate).

### E2.3 Auction House (A e B)
1. A: Leilao > listar o heroi `umbral_regulator` por 1000 (faixa 300 a 1500; fora dela recusa). Previa mostra taxa 2% (20, queimada) e imposto 10% (liquido 900).
2. B: buscar/filtrar; o anuncio aparece. B compra: paga 1000. **A e B nao veem o item no inventario na hora**: ele chega pelo **Correio** (aba/painel Mailbox).
3. A resgata o correio (900 shards); B resgata o heroi. O heroi chega com **cooldown de revenda de 24 h**: tentar relistar e recusado.
4. Concorrencia: com um terceiro cliente (ou B repetindo muito rapido), 2 compras do mesmo anuncio: so uma vence, so um pagamento.
5. Cancelar: item volta por correio, taxa de listagem NAO e reembolsada. Item Soulbound nao lista; slots por nivel (3 a 10).
6. Anuncio de 24 h expirado devolve por correio (so verificavel no place publicado: varredor depende do relogio e do MemoryStore).

### E2.4 Raid Co-op (A e B)
1. `JumpTo` + time forte em A e B (Nivel de conta >= 20 para Normal). A: Modos > Raids > criar sala **Public** (Ember Sanctum, Normal).
2. B ve a sala na lista e entra; A ve B no lobby. A tenta iniciar antes do Ready de B: recusado. B marca Ready; A inicia.
3. Ambos entram na MESMA arena logica: **a barra de HP do chefe e unica e compartilhada** (dano de A e de B reduz a mesma barra); a Fase 2 (+ATK/+velocidade) dispara **uma vez** aos 50%.
4. Vitoria: ambos recebem o RaidSummary com ranking (soma dos danos = HP maximo), MVP com bonus de ouro, Gear Epic. `Etapa2Probe`: `RaidEntriesUsed = 1` em cada um e `RaidRooms = 0`.
5. B sai no meio: a raid de A continua; B nao recebe recompensa. Feche o cliente de B: sem erro no servidor.
6. Cooldown da raid/dificuldade e 5 entradas diarias ficam no PERFIL (reentrar nao reseta).

### E2.5 Infinite, World Boss, PvP (1 a 2 clientes)
- **Infinite**: inicie, avance ate um checkpoint (a cada 10 ondas), desista e confirme progresso salvo/recompensa de checkpoint.
- **World Boss**: no Studio ele roda com backend EM MEMORIA (`Synced = false`; a UI avisa). Ciclo de 1 h com janela ativa de 20 min por `os.time()`. Participe, cause dano, espere a janela fechar e resgate 1x (segundo resgate recusado). O HP GLOBAL real entre servidores so no place publicado.
- **PvP Duels**: A desafia um oponente; vitoria paga Ouro/Shards ate 10 vitorias/dia; mesmo oponente so rende a cada 30 min; limite de 120 s.

### E2.6 Guilda (A e B)
1. A cria guilda (custa 50000 ouro: use `GiveCurrency`). Nome 3-16, tag 2-4 (filtro de texto).
2. A convida B (convite expira em 10 min) ou B entra se a guilda for aberta. B aceita: badge JoinGuild.
3. Cargos (Oficial/Membro), expulsar, B sai e **nao pode reentrar em outra guilda por 24 h** (cooldown no perfil).
4. Contribuir ouro gera pontos; Missoes semanais resgatam 1x; Loja de Guilda gasta pontos; **Guild Boss** 1 entrada/dia por jogador (perfil), dano agregado entre membros.
5. Reentre com ambos: estado da guilda persiste (`Guilds_v1`; no Studio sem API Services usa memoria e some ao fechar o servidor).

### O que o Studio NAO cobre (ver docs/PUBLICACAO_FASE4.md secao 7)
VIP Server real, MemoryStore/DataStore reais cross-servidor (Leilao entre 2 servidores, World Boss global, entrega de correio a jogador offline), PolicyService regional e Friends reais.

## Criterios de sucesso

- Nenhum erro/stack no Output (servidor e clientes) alem dos avisos esperados acima.
- Batalhas independentes; recompensa so de quem venceu; saida de um jogador nao afeta o outro.
- Convidado nunca consegue acao de dono; tentativa gera sinal de risco, sem punicao.
- Ao fechar um cliente: `ActiveBattles` cai, `Locked = false`, perfil salvo (reentrar mantem ouro e campanha).
- Reentrar apos sair: sem risco herdado e sem batalha fantasma.
- Etapa 2: nenhum item/shard duplicado ou perdido em Trade/Leilao (soma de `MarketShards` de A+B+correio = inicial menos 20 de taxa e 100 de imposto no exemplo E2.3).
- Raid Co-op: um unico HP de chefe, Fase 2 uma vez, 1 entrada por jogador, sala removida ao fim.
- Soulbound e itens do time/Locked/equipados nunca aparecem como negociaveis.
