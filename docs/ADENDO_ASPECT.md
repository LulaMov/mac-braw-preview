# Adendo à Rodada 3 — janela do Quick Look sem bordas pretas

Feedback do usuário com o app em uso: o preview funciona, mas a janela do Quick Look mostra
**tarjas pretas** em cima e embaixo do vídeo; ele quer que a janela acompanhe o **aspect ratio real
do clipe**.

Causa provável: o tamanho do painel do Quick Look vem do `preferredContentSize` do
`NSViewController` da extensão; hoje ele é fixo/genérico, então o conteúdo 16:9 é exibido dentro de
uma área de proporção diferente e o resto fica preto.

## O que fazer

1. Na extensão de preview, assim que os metadados chegarem do XPC (`width`, `height` do decode),
   calcular o aspecto real e definir `preferredContentSize` proporcional ao vídeo, por exemplo
   largura alvo 960 px (mín. 640) e altura = largura / (width/height), com clamp para no máximo
   ~70–80% da altura da tela principal; atualizar também ao receber a resolução do proxy.
2. Garantir que a view de vídeo e o `AVPlayerView` fiquem sem barras:
   `videoGravity = .resizeAspect`, `controlsStyle` apropriado, fundo do container não preto
   (preferir o fundo padrão translúcido do Quick Look) e constraints iguais às bordas do vídeo.
   Nada de cor de fundo preta preenchida por padrão: se a janela já tem o aspecto correto, não sobra
   área preta.
3. Cobrir com teste de unidade o cálculo de tamanho (aspecto conhecido → tamanho esperado, clamps,
   aspecto inválido/zero, clipe retrato, e anamórfico se houver metadata de aspecto no SDK).
4. Verificar de verdade: `./scripts/build.sh`, `./scripts/ql-test.sh` e uma abertura real
   (`timeout 20 qlmanage -p`) nos dois clipes; registrar em `docs/VALIDACAO.md` o tamanho de janela
   resultante (dimensões do vídeo → `preferredContentSize` calculado). O usuário confere
   visualmente no Finder depois.

## Fora de escopo

Redimensionar a janela manualmente pelo usuário, LUT/color management (o material sai em log),
áudio (segue mudo por decisão anterior).
