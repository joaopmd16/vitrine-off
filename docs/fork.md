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
| Segurar um slider do card: só aquela parte toca enquanto o dedo está nele, e depois volta tudo (os 2 toques continuam, e ficam) | `part:held:` em `PlayerMixSheet.m` |
| O slider horizontal: só voz, tudo, só melodia. Ao lado do microfone da letra, e entre o título e o check sem a letra | `PlayerMixSlider.m`, `placeMix` em `SGRKaraokeView.m` e em `PlayerLyrics.x` |
| O olhinho ao lado do ⋯: some tudo menos a capa, os nomes e a letra, para tirar print; um toque traz de volta | `placeEye` em `PlayerHeader.x`, `SGRPlayerSetClean` em `PlayerLyrics.x` |
| Pular para um trecho que já tocou, sem esperar o modelo: o que foi separado da música atual fica na memória (até 64 MB) e é achado pelo próprio som | `SGSingMemory.{h,m}`, `followMemory` em `SGSingEngine.m` |
| Mover e aumentar o card na prévia, sincronizar os vídeos, mandar o card solto, link da música no story | `ShareCard.m`, `ShareCanvas.m` |
| Mashup (beta), o botão dos dois círculos ao lado da seta: 8 compassos da música sem voz viram a base, e as próximas tocam só a voz por cima, na mesma batida | `SGSingMashup.m`, `SGSingBeat.m`, `addBase` em `SGSingEngine.m`, `PlayerMashup.m` |
| A tela do mashup: as duas capas na diagonal, e no toque do meio as 4 partes, cada uma de uma das músicas (toque ou arraste troca no próximo compasso, segurar é solo) | `PlayerMashupSheet.m`, `mashGains` em `SGSingEngine.m` |
| Sobre > Armazenamento, com o botão "Otimizar armazenamento" | `App/About/Storage.m` |
| "Feature Beta", no fim do card: as 4 partes. Ligado é o mesmo que ter o modelo Instrumentos escolhido | `SGSingMixBeta` em `SGSingMix.m`, `PlayerMixSheet.m` |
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

## A fazer

- **Conferir com ele no iPhone** (feito em 25/12/2026, só compilado e simulado aqui): tudo o que a tabela acima ganhou nesse dia.
  O link do story usa `com.instagram.sharedSticker.contentURL`, que não está na página pública da Meta.
- **Dois modelos para escolher:** o de hoje (uns 230 MB com o Instrumentos) e o BS-RoFormer SW (uns 350 MB em meia precisão), que
  faz as 4 partes sozinho. Ele topa se não esquentar demais. Em 50 músicas, sozinho contra o de hoje (dB): voz 11,19 e 11,33;
  bateria 10,21 e 9,27; baixo 7,58 e 7,46; melodia 7,19 e 6,00. Testar no branch `inspect-share`. A licença é desconhecida: os
  pesos não entram neste repositório.
- **Mashup:** o beta usa só o que já passou pelo motor do Karaokê, na memória. O ícone é nosso: ele pediu a cruz de pontos do
  stem.fm, que é o logo deles. As 4 partes precisam do Feature Beta ligado antes de pegar a base. Ideia para depois: escolher a segunda música sem mexer na fila.
- **Mashup, o que ele achou no iPhone (25/12/2026, 05:13):** gostou da ideia, mas a sincronia não está boa. Ainda não começou, ele
  quer mostrar antes, talvez na segunda (28/12):
  - Não abrir em janela: as duas bolinhas ficam no lugar da capa do player, e as 4 abrem ali mesmo.
  - Escolher a música do mashup pondo algo na fila.
  - Batida melhor: ele diz que o StemFM usa uma IA. Avaliar um modelo de batida aberto, no lugar do `SGSingBeat.m`.
  - Ele quer entrar na conta dele do StemFM no navegador, para ver como os mashups se comportam. A senha é ele quem digita.
