================================================================================
BRAW Preview (Beta 0.1.0) — Installation & Setup Guide (English / Português)
================================================================================

[ENGLISH]  Scroll down for [PORTUGUÊS]
--------------------------------------------------------------------------------

1. REQUIREMENTS
- macOS 15.0 (Sequoia) or later (Universal binary: Apple Silicon & Intel).
- Blackmagic RAW runtime installed on your Mac via ANY of these free apps:
  • DaVinci Resolve (/Applications/DaVinci Resolve/DaVinci Resolve.app)
  • Blackmagic RAW Player / Speed Test (/Applications/Blackmagic RAW/)
  • Blackmagic RAW SDK (https://www.blackmagicdesign.com/developer/products/braw)

2. INSTALLATION
1) Drag "BRAW Preview.app" into the "Applications" folder in this disk image.
2) First-launch Gatekeeper note (Beta build is not Apple-notarized yet):
   If macOS blocks opening the app, run this command once in Terminal:
     xattr -cr "/Applications/BRAW Preview.app"
   Or go to System Settings > Privacy & Security and click "Open Anyway".

3. INITIAL SETUP (1 MINUTE)
1) Open "BRAW Preview" from /Applications.
   It runs quietly in the macOS menu bar (top-right icon, no Dock icon).
2) On first launch, Preferences opens on the "Service & Diagnostics" tab:
   a) Click "Install / Update Service" to register the background BRAWD decoder.
   b) Click "Open Extensions Settings" (or open System Settings > General >
      Login Items & Extensions > Quick Look) and enable:
      - BRAW Quick Look Preview
      - BRAW Quick Look Thumbnail
   c) Optional: Click "Test with BRAW File..." to verify decoding works.

4. USAGE & PREFERENCES (Menu Bar Icon -> Preferences... / Cmd+,)
- Menu Bar Icon:
  • Shows when BRAWD is actively rendering previews in the background.
  • "Enable Preview Creation": uncheck to pause all new decoding and save
    CPU/GPU resources (previews already in cache continue opening normally).
- Preview Creation Modes:
  • Only Thumbnails: Finder thumbnails only; Spacebar shows 1 HD frame.
  • Scrubbing Thumbnails: extracts 30 frames across the clip and loops them
    when pressing Spacebar.
  • 5s Video Preview: generates video preview for the first 5 seconds only.
  • Full Video Preview: generates a full-length proxy video for Quick Look.
- Video & Prewarm Options:
  • Max proxy resolution: 960 px (Fastest), 1280 px (Default), 1920 px (Full HD).
  • Include stereo audio in video preview (AAC 16->2 downmix).
  • Prewarm preview in background when Finder requests a thumbnail.
- Cache:
  • Choose a custom Preview Cache Folder (or reset to ~/Library/Caches/com.lulamov.BRAWPreview).
  • Auto Clean Cache: automatically removes unused previews older than N days
    (default: 30 Days).
  • Clean Cache: manually clears cached previews (never deletes other files).

5. UNINSTALL
1) Open Preferences > Service & Diagnostics and click "Remove Service".
2) Quit "BRAW Preview" from the menu bar, then move it from /Applications to Trash.


================================================================================
[PORTUGUÊS]
--------------------------------------------------------------------------------

1. REQUISITOS
- macOS 15.0 (Sequoia) ou superior (binário Universal: Apple Silicon e Intel).
- Runtime do Blackmagic RAW instalado no Mac por QUALQUER um destes apps gratuitos:
  • DaVinci Resolve (/Applications/DaVinci Resolve/DaVinci Resolve.app)
  • Blackmagic RAW Player / Speed Test (/Applications/Blackmagic RAW/)
  • Blackmagic RAW SDK (https://www.blackmagicdesign.com/developer/products/braw)

2. INSTALAÇÃO
1) Arraste "BRAW Preview.app" para a pasta "Applications" desta imagem de disco.
2) Aviso de Gatekeeper na primeira abertura (build Beta ainda sem notarização Apple):
   Se o macOS bloquear a abertura do app, execute este comando uma vez no Terminal:
     xattr -cr "/Applications/BRAW Preview.app"
   Ou abra Ajustes do Sistema > Privacidade e Segurança e clique em "Abrir Mesmo Assim".

3. CONFIGURAÇÃO INICIAL (1 MINUTO)
1) Abra o "BRAW Preview" em /Applications.
   Ele roda em segundo plano na barra de menus do macOS (ícone no canto superior
   direito, sem ocupar espaço no Dock).
2) No primeiro acesso, a janela de Preferências abre na aba "Service & Diagnostics":
   a) Clique em "Install / Update Service" para instalar o serviço de decodificação BRAWD.
   b) Clique em "Open Extensions Settings" (ou abra Ajustes do Sistema > Geral >
      Itens de Início e Extensões > Visualização Rápida / Quick Look) e ative:
      - BRAW Quick Look Preview
      - BRAW Quick Look Thumbnail
   c) Opcional: clique em "Test with BRAW File..." para confirmar a decodificação.

4. USO E PREFERÊNCIAS (Ícone na Barra de Menus -> Preferences... / Cmd+,)
- Ícone da Barra de Menus:
  • Mostra quando o BRAWD está gerando previews em segundo plano.
  • "Enable Preview Creation": desmarque para pausar novas decodificações e
    economizar CPU/GPU (previews já em cache continuam abrindo normalmente).
- Preview Creation (Modos de Criação):
  • Only Thumbnails: só cria a miniatura no Finder; ao apertar Espaço exibe
    apenas 1 frame em alta resolução.
  • Scrubbing Thumbnails: extrai 30 frames ao longo de todo o vídeo e reproduz
    em loop ao apertar Espaço.
  • 5s Video Preview: gera preview em vídeo apenas dos 5 primeiros segundos.
  • Full Video Preview: cria o proxy do vídeo inteiro para o Quick Look.
- Opções de Vídeo e Prewarm:
  • Resolução máxima do proxy: 960 px (Mais rápido), 1280 px (Padrão), 1920 px (Full HD).
  • Áudio estéreo opcional (downmix AAC de até 16->2 canais).
  • Pré-aquecimento em segundo plano ao gerar miniaturas no Finder.
- Cache:
  • Escolha uma pasta customizada para o cache (ou restaure o padrão em
    ~/Library/Caches/com.lulamov.BRAWPreview).
  • Auto Clean Cache: remove automaticamente previews não usados há mais de N dias
    (padrão: 30 dias).
  • Clean Cache: limpa manualmente os previews em cache (nunca apaga outros arquivos).

5. DESINSTALAÇÃO
1) Abra Preferences > Service & Diagnostics e clique em "Remove Service".
2) Encerre o "BRAW Preview" pelo menu da barra e mova o app de /Applications para o Lixo.
================================================================================
