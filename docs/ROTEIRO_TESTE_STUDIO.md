# Roteiro de teste manual no Studio (2 jogadores)

Objetivo: confirmar em ~15 minutos o que o Lune nao cobre (Players/amigos reais, replicacao, UI). O resto ja e
verificado por `lune run tests/a1_two_players.spec.luau` (servicos reais em mundo falso: isolamento de batalha,
Friend Bonus, VIP Server dono x convidado, Training Dummy, cooldowns no perfil, limpeza no PlayerRemoving).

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

## Criterios de sucesso

- Nenhum erro/stack no Output (servidor e clientes) alem dos avisos esperados acima.
- Batalhas independentes; recompensa so de quem venceu; saida de um jogador nao afeta o outro.
- Convidado nunca consegue acao de dono; tentativa gera sinal de risco, sem punicao.
- Ao fechar um cliente: `ActiveBattles` cai, `Locked = false`, perfil salvo (reentrar mantem ouro e campanha).
- Reentrar apos sair: sem risco herdado e sem batalha fantasma.
