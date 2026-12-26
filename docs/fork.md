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
| "Tela limpa" no ⋯ do player: some tudo menos a capa, os nomes e a letra, para tirar print; um toque traz de volta | `playerItems` em `PlayerMenu.m`, `SGRPlayerSetClean` em `PlayerLyrics.x` |
| Pular para um trecho que já tocou, sem esperar o modelo: o que foi separado da música atual fica na memória (até 64 MB) e é achado pelo próprio som | `SGSingMemory.{h,m}`, `followMemory` em `SGSingEngine.m` |
| Mover e aumentar o card na prévia, sincronizar os vídeos, mandar o card solto, link da música no story | `ShareCard.m`, `ShareCanvas.m` |
| Modo stem, o botão dos dois círculos no alto do player: um player próprio, só com o disco, os nomes, 5 ícones, a barra e os botões de tocar. O fundo vira o de cores em movimento. A barra é de um trecho da música, com a capa da próxima na marca em que ela entra e um aviso nos 6 s antes; no fim da barra a nova fica sozinha. Tipos: curta, equilibrada, inteira e sem transição. Botão do disco: o mashup manual (abaixo). Segurar um disco: só aquela música | `PlayerStems.m`, `PlayerStemBar.m`, `PlayerMashup.m`, `SGRPlayerStemsFade` em `PlayerLyrics.x`, `SGSingMashup.m`, `playTail` e `mashGains` em `SGSingEngine.m` |
| Regras do João no Modo stem (25/12/2026): um toque em passar vai direto; segurar força a transição, com um anel no botão; voltar ou passar com o dedo fecha as 4 partes; a marca da próxima não muda de lugar na tela; sem letra; Feature Beta liga e desliga junto com o modo; fundo com as cores da capa, pulsando na batida; a voz da antiga não muda de tom na transição sozinha | `PlayerStems.m` (`skip:`, `nextHeld:`, `openParts:`, `pulse`), `sg_shown` e `onBar` em `SGSingMashup.m`, `SGRPlayerStemsTurn` |
| Com uma música só tocando inteira o som nunca espera a separação (`SGSingMashupHolds`). O Spotify entrega o som em blocos de 1,6 s e depois só zeros, sem aviso, até uns 1,2 s: os zeros são tirados de onde estiverem, então só junta uns 0,3 s à frente por segundo. Por isso a primeira transição leva cerca de 1 min, e segurar passar ou tocar no botão do disco antes disso espera, com o anel mostrando quanto falta (`SGSingMashupNear`) | `applyHold` em `Sing.x`, `takeAhead` em `SGSingEngine.m` |
| Ritmo compartilhado: a próxima entra no ritmo da atual e as duas vão juntas até o dela, sem mudar o tom (como no vídeo do StemFM que ele mandou: 133 a 148 BPM em 18 s) | `SGSingGlide.{h,m}`, `SGSingEngineSetGlide`, `meet` em `SGSingMashup.m` |
| Mashup manual (`SGSingStemOver`), pelas regras do João e os vídeos do StemFM de 25/12/2026: a voz da principal com a base de uma da fila, em duas bolinhas na diagonal; passar o dedo ou tocar na da direita troca de música; outro toque volta para a principal inteira. (No fim ela vai para a do mashup: abaixo.) A base vem do trecho de 30 s que o Spotify publica (ou o do Deezer, pelo ISRC), separado nos intervalos do motor, 4 ou 8 compassos em loop | `SGSingClip*.m`, `under` e `loopOf` em `SGSingMashup.m`, `SGSingEngineSetAside`, `overWith:` em `PlayerStems.m` |
| Regras da transição (João, 26/12/2026, 13:15): os instrumentos da próxima entram aos poucos do começo da bolinha ao fim da barra, e **o beat dela cai no fim da barra**. Na bolinha a melodia dela sobe em até 3 compassos, saindo do agudo, enquanto a da principal sai; a 35% do caminho o baixo troca, no compasso; os chimbais dela vêm antes, e na metade a bateria troca; daí em diante só a voz é da principal. O último compasso fica sem grave (`breaks`), cada vez mais fino, sem nenhuma batida no último meio tempo, e a música de verdade entra inteira no 1 seguinte. Nos últimos até 7 s o BPM desliza até o da próxima, com a voz junto (`makeRide`) até 20% de diferença. Com 0,5 semitom ou mais de mudança, ela volta ao tom dela nesse último compasso, quando a voz já saiu com um eco. Tudo é montado antes (`SGSingBed`), 22 ms antes da batida. A 8,5 s do fim (10,3 com pulo) o Spotify recebe o pedido da próxima; se atrasar, os 4 últimos compassos dão a volta | `SGSingBedTurns` e `SGSingBedMake` em `SGSingBed.m`, `goOver`, `makeRide`, `restOfBoth` e `meet` em `SGSingMashup.m`, `turns` em `mashGains` e `giveRoom` (`SGSingEngine.m`) |
| Encaixe de tom: as notas das duas são ouvidas sem a bateria, com a afinação de cada uma em centésimos, e a outra música vai para o tom mais perto que combina no relógio Camelot e com a voz da principal (até 4 semitons). A principal nunca muda | `SGSingTones.{h,m}`, `shiftOf` em `SGSingMashup.m` |
| A próxima entra onde o beat dela cai: o compasso em que ela fica bem mais alta, pela análise do próprio Spotify (`audio-attributes/v1/audio-analysis`, nunca testado no iPhone), perto do refrão da letra; sem análise, 2 tempos antes do refrão; sem nada, no 0:00. Um toque em passar e o tipo "inteira" começam no 0:00 | `SGSingDrop.{h,m}`, `SGSingStart.{h,m}`, `sg_startAt` em `cross`, `SGSingEngineKeepTail` |
| Mashup manual (João, 26/12/2026): na bolinha, ou 8 s depois de começar, ele vira a transição para a música do mashup, que passa a ser a principal. O som segue do mesmo ponto do loop. Segurar passar força isso antes, e um toque vai direto para ela. Tocar no botão do meio perto da bolinha cancela, e a principal ganha outro trecho | `mashed`, `sg_aim` e `sg_goesTo` em `SGSingMashup.m`, `carries` em `addBase`, `SGSingMashupGoTo` |
| Opções do Modo stem, no botão dos controles: duração, onde a próxima começa, tom (Camelot, mesmo, original, com a velocidade), encaixar na batida e a grade, volta na hora, de qual música vem cada parte do mashup, e como a outra troca | `PlayerStemOptions.m`, as chaves `SGKeyStem…` em `Sing.h`, `SGSingMashupSettingsChanged`, `onGrid` e `over` em `SGSingEngine.m` |
| Com o painel das 4 partes aberto, a transição não o fecha mais: a capa de cada bolinha troca quando aquela parte troca, e os nomes somem até o fim | `showSong:in:` em `PlayerStems.m`, `SGSingMashupIsNext` |
| A transição nunca pode falhar calada: se o trecho da próxima ainda está vindo na marca, ela começa assim que ele chega; sem trecho nenhum, vale a receita antiga, com a própria música; e se nada disso der, no fim da barra a próxima começa assim mesmo. Segurar passar tem no máximo 14 s | `until` e `why` em `keepTime`, `kForceMost` em `PlayerStems.m` |
| O que está impedindo aparece embaixo do artista (preparando os stems, bateria e baixo a caminho, quente demais), e o menu do tipo de mix mostra números e onde cada modelo roda, para um print contar a causa | `SGSingMashupNote` e `SGSingMashupReport` em `Sing.x` |
| Bateria e baixo no Modo stem: não param mais no calor "Serious" (só no "Critical"), voltam 45 s depois de um corte, e com pouca memória saem primeiro os trechos das outras músicas da fila | `readHeat`, `partsOut` em `Sing.x`, `SGSingMashupShed` |
| Esticar sem estragar: voz, melodia e baixo por um vocoder de fase, e cada batida da bateria copiada inteira para o lugar novo. Veio do Passable (MIT, Nikolaus Marek), com o crédito em Licenças. O plugin/skill pronto que ele pediu não existe para isso | `SGSingStretch.m` |
| Medido no vídeo do StemFM de 26/12/2026: na marca troca a bolinha de baixo (bateria), a 1/4 a da esquerda (baixo), entre a metade e 70% a da direita (melodia, uns 4 s), e a de cima (voz) no fim do compasso; de 13 a 29 s juntas, com o BPM deslizando. Sem trecho da próxima vale a receita antiga. Não é mais a ordem daqui (acima) | `SGSingBedTurns`; `kDrops` e `kWays` em `SGSingMashup.m`, `kLeast` em `PlayerStems.m` |
| O modelo de batida roda fora da fila do modo stem, e o trecho do mashup é ouvido sem ele: na fila, travava a barra e as transições por mais de 20 s. O relógio da barra é ancorado uma vez por música, para ela não voltar | `hearByModel`, `SGSingMashupClock` em `SGSingMashup.m` |
| As 4 partes: o modelo da bateria e do baixo carrega junto com o da voz e fica carregado com o Modo stem disponível, mesmo com o Feature Beta desligado. O painel só acende bateria e baixo quando estão mesmo separados (antes, um toque neles diz onde cada modelo está), e o que foi separado à frente sem eles é refeito. Se o iPhone não aguentar, tentam de novo a cada música | `partsURL` em `Sing.x`, `SGSingEngineTellsParts`, `SGSingMashupHasPart` |
| No painel das 4 partes: segurar 1, 2 ou 3 bolinhas toca só elas juntas, e ao soltar volta tudo; um toque desliga a parte e outro liga de novo | `solo:down:` e `turn:` em `PlayerStems.m`, `SGSingMashupSolo` |
| O trecho da próxima: separado nas 4 partes, o 1 do compasso pelo modelo de batida (fora da fila), e girado até bumbo e caixa caírem onde os da principal caem. O volume é o da música inteira contra a música inteira, 20% acima; bateria nunca muda de tom; com duas músicas tudo baixa 22% (o StemFM deixa folga e nunca estoura) e a soma é arredondada acima de 0,8, sem cortar | `SGSingClip.m`, `turnOf` e `loopOf` em `SGSingMashup.m`, `rounded` e `curve` em `SGSingEngine.m` |
| Segurar passar não espera a marca nem a música à frente: a mistura começa no compasso seguinte, assim que a música da próxima está na mão, e ela é preparada antes de qualquer coisa | `SGSingMashupHurry`, `pushOn` em `PlayerStems.m` |
| Borda do disco em raios com as cores da capa, por cima de um fundo quase preto; capa sempre na de 640 | `raysOf` em `PlayerStems.m`, `SGRTrackArtwork` |
| As partes passam em fade, a capa junto com o som, e o baixo troca de uma vez num compasso. 3 jeitos, pelo tom das duas | `kWays` em `SGSingMashup.m`, `SGSingEngineSetMashFade` |
| "Modo stem" no ⋯ liga e desliga tudo isso de uma vez: botão, microfones, sliders e o Karaokê | `SGRPlayerSetStemMode` em `PlayerMixButton.m`, `SGKeyStemMode` |
| Batida e compasso por um modelo aberto (Beat This!, MIT, 21 MB dentro do app), acertados nos ataques do som. O build baixa e converte; não fica no repositório. BPM e tom ficam guardados por música, e a mistura feita à mão, por par | `scripts/beat-model.py`, `SGSingBeatModel.m`, `SGSingBeat.m`, `harness/sing/stems/` |
| Modelo da voz sempre o principal, no Neural Engine primeiro; o Instrumentos só acrescenta bateria e baixo, e é o que sai quando pesa. "Roda em" no card, com onde cada modelo está | `SGSingLoader.m`, `partsURL` em `Sing.x`, `showRuns` em `PlayerMixSheet.m` |
| Menos chimbal na voz: o agudo que é da base sai da voz | `cleanHighs` em `SGSingSeparator.m` |
| Sobre > Armazenamento, com o botão "Otimizar armazenamento" | `App/About/Storage.m` |
| "Feature Beta", no fim do card: as 4 partes. Ligado é o mesmo que ter o modelo Instrumentos escolhido | `SGSingMixBeta` em `SGSingMix.m`, `PlayerMixSheet.m` |
| Só voz, Só melodia e Os dois na Live Activity, na Central de Controle, na Siri e nos Atalhos | `Shared/LiveActivity/`, `extension/LiveActivity/` (`VoiceModes`, `Controls.swift`), `SGSingMixSetMode` |
| Trocar de música ou pular com a mixagem ligada espera em silêncio (cerca de 1 s) em vez de tocar a original | `SGSingEngineSetHold` e `SGSingEngineLanded` em `SGSingEngine.m`, `applyHold` em `Sing.x` |

A estrela da tela bloqueada fica como no Vitrine (troca vídeo e letra): não usar para outra coisa.

Decisões do João no card da letra: capa, música, artista e logo ficam sempre à esquerda; o alinhamento mexe só na letra.
As linhas marcadas não passam para a central original do Spotify: ela escolhe as dela, e as classes são Swift sem porta de
entrada em Objective-C.

## Build

Não há Mac: o IPA só sai pelo GitHub Actions, em `.github/workflows/build-ipa.yml` ("Build IPA from your own Spotify IPA"), que
recebe o link direto do IPA em `ipa_url` (escondido no log). Peça o link ao João. Roda em Mac Intel, com o `ldid` que
vem no cyan, sem compilar nada no brew. O código compila só no fim.

- Antes de subir: `python3 scripts/check-languages.py tweak/Sources`, `sh scripts/check-layers.sh tweak/Sources` e
  `sh scripts/check-traps.sh tweak/Sources`. O código compila com `-Wall -Werror`, sem SDK para testar antes, então releia como
  um compilador.
- Mudou `show(...)` em `LiveActivityBridge.swift`? A declaração dela em Objective-C fica no topo de `LiveActivity.x` e muda junto.
- "The job was not acquired by Runner" é falta de Mac livre no GitHub, não erro do código: rode de novo.
- Baixado o `vitrine.ipa` de Artifacts, apague o artifact.

Instalar: extrair o zip, abrir o `vitrine.ipa` de dentro no Sideloadly e instalar por cima, com o mesmo Apple ID. O zip em si
dá `no_app_root`. Com Apple ID grátis o app vence em 7 dias.

## Atualizar com o Vitrine

**Antes de cada IPA, olhe se saiu beta nova** (passo 1) e, se saiu, junte antes de mexer em qualquer coisa: o João pediu isso em
25/12/2026.

A base é a versão em `version.txt` (1.0.0-beta.29, junto em 26/12/2026). O histórico daqui não tem o deles, então o merge é
feito à parte:

1. `git fetch https://github.com/My-Name-Is-Jeff/vitrine 'refs/tags/*:refs/up/tags/*'`
2. Num worktree separado, um commit com a árvore atual e a tag antiga como pai (`git commit-tree HEAD^{tree} -p <tag antiga>`),
   e nele `git merge --no-commit <tag nova>`.
3. Resolver, tirar de novo o que fica de fora (acima; e `HomePreviews.m`, que só vale com o bloqueio de anúncios), procurar imports e símbolos que só existiam no que saiu, rodar os três
   scripts e gravar a árvore como um commit só em `main`.

Do Karaokê deles ficaram de fora, de propósito, o cache em disco das músicas já cantadas (`SGSingCache`, `SGSingMasks`) e o modelo
"Combined": o motor daqui é outro (memória, modo stem) e já junta os dois modelos quando o Instrumentos está escolhido. O polonês
tem as linhas só nossas em inglês. "Privacidade" e "Podcasts" nos ajustes são páginas nossas, em `App/Pages.m`.

## A fazer

- **Conferir com ele no iPhone** (feito em 25/12/2026, só compilado e simulado aqui): o Neural Engine, os cortes na troca, o chimbal
  e o Modo stem inteiro. A virada foi testada num Mac com músicas inventadas (`harness/sing/stems/`), nunca com o Spotify de verdade.
  Olhar no log quanto o modelo de batida leva no iPhone ("beat: the model took").
  O link do story usa `com.instagram.sharedSticker.contentURL`, que não está na página pública da Meta.
- **Dois modelos para escolher:** o de hoje (uns 230 MB com o Instrumentos) e o BS-RoFormer SW (uns 350 MB em meia precisão), que
  faz as 4 partes sozinho. Ele topa se não esquentar demais. Em 50 músicas, sozinho contra o de hoje (dB): voz 11,19 e 11,33;
  bateria 10,21 e 9,27; baixo 7,58 e 7,46; melodia 7,19 e 6,00. Testar no branch `inspect-share`. A licença é desconhecida: os
  pesos não entram neste repositório.
- **Mashup manual e transições novas (26/12/2026):** só testados num Mac, com músicas inventadas, um modelo lento, sem trecho e com o modelo chegando tarde; ele testa no iPhone. Conferir se o Spotify dá o trecho ("stems: ... s of the next song in hand") e quanto demora.
- **Transição no estilo do StemFM (26/12/2026):** ordem das partes, tom, refrão e painel aberto só testados num Mac. No log: "the next song is come into at", "semitones" e "Spotify did not go to".
- **Modo stem:** o ícone é nosso: ele pediu a cruz de pontos do stem.fm, que é o logo deles. As 4 partes precisam do Feature Beta.
  Nada de copiar código, ícone ou modelo do StemFM. O Spotify só entrega o som de uma música por vez, então a música atual é lida e
  separada até uns 28 s à frente e segue dali enquanto a próxima carrega. É por isso que a tela bloqueada mostra a próxima alguns segundos antes.
- **Cache das músicas já separadas** (o do Vitrine): juntar com o nosso motor, para o modo stem não separar de novo.
