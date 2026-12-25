# Este fork (vitrine-off)

Leia antes de mexer. O dono é o João Pedro (`joaopmd16`). Responda em português do Brasil, direto e sem enrolação: ele
testa tudo no próprio iPhone e manda prints. Ele não tem Mac: o PC é Windows 10.

## O que é

O [Vitrine](https://github.com/My-Name-Is-Jeff/vitrine), só com o tema. Ficam **de fora**, e não voltam num merge:

- Premium falso (Spoof Premium) e o bloqueio de anúncios (`Shared/AdBlock/`, menos `Protobuf.{h,m}`, que outras partes usam)
- SponsorBlock e Pixie (o `vendor/` dele também)

Ele já paga o Premium. Também não se distribui o IPA do Spotify, nem o link dele: o repositório é público, então
nada de link do Drive, chave, senha ou Apple ID em arquivo, commit ou log.

## O que é nosso, por cima do Vitrine

| O quê | Onde (`tweak/Sources/`) |
|---|---|
| Segurar numa linha da letra abre a seleção, com aquela já marcada (no lugar do menu do Vitrine) | `Redesigned/Lyrics/SGRKaraokeView.m` (`held:`), `ShareLyrics.m` |
| O card da letra: tamanho, espessura, alinhamento, tradução, fundo do card e fundo do story, Stories, Copiar, Spotify, Mais | `Redesigned/Lyrics/ShareCard.m` |
| Fotos para os fundos (capa, artista, quadro do Canvas) | `Redesigned/Lyrics/ShareBackgrounds.m`, `Shared/SpotifyMetadata/SGArtistPhotos.m` |
| O Canvas em vídeo, atrás do card e dentro dele (com vídeo no card, o story sai pronto, sem figurinha solta) | `Redesigned/Lyrics/ShareCanvas.m` |
| O botão Spotify do card, que abre a central original | `SGRSystemMenuShare` em `Redesigned/ContextMenu/`, `SGRPlayerShare` em `Player/PlayerMenu.m` |
| O seletor de linhas do próprio Spotify ligado (`ios-feature-lyrics.lyrics_edit_enabled`) | `Redesigned/Player/PlayerField.x` |
| O microfone na barra do player, com o slider da voz e o card de mixagem em 2 partes (vocal e melodia), pelo Melhor qualidade | `Redesigned/Player/PlayerMix*`, `Shared/Sing/SGSingMix.*` |
| "Future Beta", no fim do card: as 4 partes. Ligado é o mesmo que ter o modelo Instrumentos escolhido | `SGSingMixBeta` em `SGSingMix.m`, `PlayerMixSheet.m` |
| Só voz, Só melodia e Os dois na Live Activity, na Central de Controle, na Siri e nos Atalhos | `Shared/LiveActivity/`, `extension/LiveActivity/` (`VoiceModes`, `Controls.swift`), `SGSingMixSetMode` |
| Com Instrumentos escolhido, a voz é do modelo Melhor qualidade (se baixado), e a bateria e o baixo saem do que sobra | `SGSingLoaderSetVoice`, `setVoice:` em `SGSingSeparator.m` |
| Trocar de música ou pular com a mixagem ligada espera em silêncio (cerca de 1 s) em vez de tocar a original | `SGSingEngineSetHold` e `SGSingEngineLanded` em `SGSingEngine.m`, `applyHold` em `Sing.x` |

A estrela da tela bloqueada fica como no Vitrine (troca vídeo e letra): não usar para outra coisa.

Decisões do João no card da letra: capa, música, artista e logo ficam sempre à esquerda; o alinhamento mexe só na letra.
As linhas marcadas não passam para a central original do Spotify: ela escolhe as dela, e as classes são Swift sem porta de
entrada em Objective-C.

## Build

Não há Mac: o IPA só sai pelo GitHub Actions, em `.github/workflows/build-ipa.yml` ("Build IPA from your own Spotify IPA"), que
recebe o link direto do IPA em `ipa_url` (escondido no log). Peça o link ao João. Leva de 30 a 55 minutos, quase tudo
instalando ferramentas; o código compila só no fim.

- Antes de subir: `python3 scripts/check-languages.py tweak/Sources`, `sh scripts/check-layers.sh tweak/Sources` e
  `sh scripts/check-traps.sh tweak/Sources`. O código compila com `-Wall -Werror`, sem SDK para testar antes, então releia como
  um compilador.
- Mudou `show(...)` em `LiveActivityBridge.swift`? A declaração dela em Objective-C fica no topo de `LiveActivity.x` e muda junto.
- "The job was not acquired by Runner" é falta de Mac livre no GitHub, não erro do código: rode de novo.
- Baixado o `vitrine.ipa` de Artifacts, apague o artifact.

Instalar: extrair o zip, abrir o `vitrine.ipa` de dentro no Sideloadly e instalar por cima, com o mesmo Apple ID. O zip em si
dá `no_app_root`. Com Apple ID grátis o app vence em 7 dias.

## Atualizar com o Vitrine

A base é a versão em `version.txt` (1.0.0-beta.25, junto em 23/12/2026). O histórico daqui não tem o deles, então o merge é
feito à parte:

1. `git fetch https://github.com/My-Name-Is-Jeff/vitrine 'refs/tags/*:refs/up/tags/*'`
2. Num worktree separado, um commit com a árvore atual e a tag antiga como pai (`git commit-tree HEAD^{tree} -p <tag antiga>`),
   e nele `git merge --no-commit <tag nova>`.
3. Resolver, tirar de novo o que fica de fora (acima), procurar imports e símbolos que só existiam no que saiu, rodar os três
   scripts e gravar a árvore como um commit só em `main`.

## A fazer (pedido pelo João em 25/12/2026)

Ainda não começou: ele disse para fazer junto com o próximo pedido dele. O build 51691912182 foi testado por ele e aprovado.

1. **Nome:** "Future Beta" vira "Feature Beta" (texto e chave das traduções, `PlayerMixSheet.m` e `Core/Languages/`).
2. **Link da música nos Stories:** tocar em "Ouvir no Spotify" abre a tela inicial, e tem que abrir a música do card.
   `openStory:` em `ShareCard.m` não manda link nenhum. Tentar `com.instagram.sharedSticker.contentURL` com o link da faixa
   (`https://open.spotify.com/track/ID`); não está na página pública da Meta, então só o teste no iPhone dele confirma.
3. **Mover e aumentar o card, sempre, com ou sem vídeo:** com vídeo no card, ele vai pintado no vídeo do story e fica fixo no
   Instagram, que só aceita figurinha parada. Ideia: arrastar e pinçar o card na nossa prévia antes de enviar
   (`SGRShareCanvasWrite` já recebe a largura, falta a posição), e uma opção de mandar o card solto, com o quadro parado.
4. **Botão de sincronizar** o vídeo do card com o do fundo, ligado ou desligado. No arquivo enviado os dois já usam o mesmo
   quadro; na prévia são dois players.
5. **BS-RoFormer SW nas 4 partes:** esperando o ok dele para converter e testar num Mac do GitHub, no branch `inspect-share`.
   Em 50 músicas, sozinho contra o de hoje (dB): voz 11,19 e 11,33; bateria 10,21 e 9,27; baixo 7,58 e 7,46; melodia 7,19 e
   6,00. A licença é desconhecida: os pesos não entram neste repositório.
   O João topa, se não esquentar demais nem ocupar muito (uns 350 MB em meia precisão; os dois de hoje somam 232 MB).
6. **Tocar numa linha da letra tem que ser quase instantâneo** com a mixagem ligada. Ele confirmou que já não toca a música
   normal, só espera em silêncio (`SGSingEngineSetHold`), e quer sem a espera. Trecho que já tocou: guardar na memória a voz
   separada da música atual e realinhar por correlação, como o Lossless faz. Trecho novo: encurtar a primeira janela
   depois do pulo (hoje ela espera 2 s de som do Spotify, lidos a até 4x, mais o tempo do modelo).
7. **Armazenamento:** o app dele está com 2 GB. A separação não grava nada no disco hoje. Ele pediu um botão "Otimizar
   armazenamento" que mostre o que ocupa e limpe. Ele pediu também um cache de 50 músicas separadas; a proposta é a memória
   do item 6, sem gravar em disco cópias das músicas do Spotify.
