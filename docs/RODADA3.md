# Rodada 3 — preview instantâneo (prewarm + primeiros segundos)

O usuário testou no Finder e **funcionou** (preview + thumbnail + proxies reais), mas reclamou do
tempo até o vídeo aparecer: a extensão mostra o primeiro frame com spinner "Gerando proxy H.264…"
e só depois de o proxy inteiro ficar pronto o vídeo toca (~8 s num clipe de 655 frames).

Medições reais (decoder já portado, `decoder/build/brawprobe bench`, clipe 4096×2160):

| escala | resolução | ms/frame decode |
|---|---|---|
| 1 | 4096×2160 | ~25 |
| 2 | 2048×1080 | 13,1 |
| 4 | 1024×540 | 6,7 |
| 8 | 512×270 | 2,7 |

Com encode VideoToolbox o custo total fica ~10–15 ms/frame em 1024×540; o orçamento de um clipe
24 fps é 41 ms/frame. **O gargalo não é o decoder, é esperar o arquivo inteiro.**

## Objetivo

Vídeo tocando em **até ~1 s** na primeira abertura de um clipe, sem perder qualidade de scrub.

## Escopo

1. **Prewarm no caminho do thumbnail.** Quando o Finder pede thumbnail (navegação na pasta), o XPC
   já é chamado. Nesse momento, além do frame, agende a geração do proxy em background
   (QoS `utility`, fila serial por caminho, coalescing já existente), respeitando uma preferência
   ligável/desligável (`CacheSettings`/`UserDefaults`) e um limite de trabalho simultâneo (1).
   Cobrir com testes: agendamento, coalescing, cancelamento ao desligar a preferência.

2. **Primeiros segundos primeiro.** Duas abordagens — tente nesta ordem e registre o que realmente
   funcionou, com comandos e logs:
   a. **fMP4 crescente**: `AVAssetWriter` com `movieFragmentInterval` curto (ex. 0,5 s) gravando
      direto no destino final; o `AVPlayer` da extensão abre o arquivo assim que o primeiro
      fragmento está disponível e segue lendo enquanto o resto é escrito. Medir tempo até o play.
   b. **Duas etapas (fallback determinístico)**: gerar primeiro um proxy curto (primeiros
      N segundos, default 2 s ou duração inteira se menor) escrito atomicamente; a extensão toca
      esse arquivo; quando o proxy completo fica pronto, o XPC notifica e a extensão troca o
      `AVPlayerItem` preservando a posição (`seek` no mesmo instante).
   Requisitos: escrita atômica em qualquer um dos casos; nunca deixar arquivo `.tmp` no cache
   visível para o player; nada de tocar arquivo meio escrito sem validar com `ffprobe`/`AVAsset`
   que as trilhas estão legíveis.

3. **XPC**: expor progresso (`ready(token:)`/callback ou polling de `proxyStatus(path:)`) e garantir
   que a extensão não bloqueie a thread do Quick Look. Timeout e cancelamento corretos quando o
   usuário fecha a janela no meio.

4. **Medir e registrar** em `docs/VALIDACAO.md`, com comandos reais:
   - tempo até o primeiro frame (já existe) e **tempo até o primeiro play** (novo) no clipe de
     262 frames/288 MB e no `profile.braw`;
   - tempo total de geração;
   - segunda abertura (cache hit) — deve continuar < 1 s;
   - `qlmanage -p` sempre com `timeout` e `qlmanage -t -x` com `timeout`.

5. **Regressão:** `./scripts/test.sh`, `./scripts/build.sh` (BUILD SUCCEEDED), `./scripts/ql-test.sh
   --thumbnail-only`, e confirmar que os proxies continuam válidos (`ffprobe` no `.mp4` gerado:
   h264, resolução, `nb_frames`, duração).

## Restrições (do AGENTS.md, valem sempre)

- Sem dependências externas; nada de ffmpeg no produto (ffprobe só para verificação manual).
- Sem `sudo`, sem instalar em `/Applications`, sem commit.
- Não mexer no `decoder/` a menos que falte API para o encode (nesse caso, documentar).
- Relatório final com: o que foi feito, comandos e saídas, o que falhou, próximos passos e decisões
  próprias com custo. Atualizar `docs/PROGRESS.md`, `docs/CONTINUE.md`, `docs/VALIDACAO.md` e
  `docs/DECISOES.md`.

## Fora de escopo desta rodada

Media Extension do AVFoundation (decode on-the-fly sem proxy). Fica anotada em `docs/CONTINUE.md`
como fase seguinte, com o custo estimado.
