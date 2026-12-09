# Rodada 2 — integrar decoder real, XPC e proxy H.264

Contexto novo (verificado por mim, fora do agente — não re-descobrir):

- `sudo xcodebuild -license accept` + `sudo xcodebuild -runFirstLaunch` foram executados pelo usuário.
  `xcodebuild -checkFirstLaunchStatus` → rc=0 e `./scripts/build.sh` → **BUILD SUCCEEDED**.
- O usuário **ativou as extensões** em Ajustes do Sistema → Geral → Itens de Login e Extensões → Quick Look.
- `pluginkit -a` registrou `com.lulamov.BRAWPreview.PreviewExtension` e
  `...ThumbnailExtension`; ambos aparecem em `pluginkit -m -v -i <id>`.
- `qlmanage -t -s 512 -o /tmp/qlout <profile.braw>` **não produziu arquivo nenhum** → o thumbnail
  provider está sendo chamado mas não entrega reply (provavelmente XPC indisponível). Investigar.
- O decoder C++ funciona no macOS: `decoder/build/brawprobe info` no `profile.braw` devolve
  `{"width":4608,"height":2592,"frame_rate":60,"frame_count":4,"scale_divisor":1,"audio_channels":16}`
  e `frame --at 1 --scale 8` gera PNG 576×324 em ~35 ms (open 9,7 ms + decode 4,5 ms).
  No clipe de 288 MB: 4096×2160, 262 frames, 60 fps, 2 canais.

## Bugs de empacotamento encontrados no build atual

`build/DerivedData/Build/Products/Debug/` contém:

```
MacBRAWPreview.app/Contents/PlugIns/BRAWPreviewExtension.appex     ✅
MacBRAWPreview.app/Contents/PlugIns/BRAWThumbnailExtension.appex   ✅
BRAWPreviewExtension.appex        ❌ cópia solta no Products root
BRAWThumbnailExtension.appex      ❌ cópia solta no Products root
BRAWD.xpc                         ❌ solto no Products root
Contents/XPCServices/BRAWD.xpc    ❌ fora do app
```

e **não existe** `MacBRAWPreview.app/Contents/XPCServices/BRAWD.xpc`.

Corrigir no `project.pbxproj`: cada produto deve ser copiado **uma única vez**, com destino
`$(CONTENTS_FOLDER_PATH)/PlugIns` / `$(CONTENTS_FOLDER_PATH)/XPCServices`, `SKIP_INSTALL=YES`
nos targets de appex/XPC e nenhuma fase de cópia duplicada. Verificar o bundle final com `find`.

## Escopo

1. **Empacotamento correto** (acima) e `LSBackgroundOnly`/`Info.plist` do XPC revisados.
2. **Integrar o decoder real** no `BRAWD`:
   - `libbrawdecode.a` + `decoder/include/braw_decode.h` linkados no target XPC
     (build phase de script chamando `make -C decoder` com `SDK_DIR` ou artefato pré-construído documentado);
   - implementar `RealBRAWDecoder` cumprindo o protocolo que hoje é atendido pelo `FakeDecoder`;
   - o appex **não** linka o decoder nem o framework da Blackmagic — só fala XPC.
3. **Proxy H.264**: no XPC, decodificar em `scale` adequado (largura alvo ~960–1280 px) e encodar
   com VideoToolbox/AVAssetWriter para `~/Library/Caches/com.lulamov.BRAWPreview/proxies/<sha256>.mp4`,
   escrita atômica, áudio descartado por padrão (ou downmix 16→2 se decidir incluir — documentar).
   Expor `proxy(path:maxWidth:reply:)` e progresso se possível.
4. **Preview**: `AVPlayerView` tocando o proxy; enquanto o proxy não existe, mostrar o primeiro frame
   (via XPC) + spinner; nunca bloquear a thread do Quick Look.
5. **Thumbnail**: frame real do XPC (~10% da duração, scale 8) em PNG temporário → `QLThumbnailReply(imageFileURL:)`.
6. **Verificação obrigatória com saída real**:
   - `./scripts/build.sh` (BUILD SUCCEEDED);
   - `find MacBRAWPreview.app -name '*.appex' -o -name '*.xpc'` mostrando a árvore correta;
   - `pluginkit -a` + `pluginkit -m -v -i ...` para as duas extensões;
   - `qlmanage -r` e `qlmanage -t -s 512 -o /tmp/qlout "<profile.braw>"` gerando o PNG (listar o arquivo);
   - `qlmanage -p "<profile.braw>"` sem crash (o usuário já liberou a máquina; uma janela aparecer).
     Se não for possível validar visualmente, registrar o comando e o resultado bruto;
   - medir e registrar em `docs/VALIDACAO.md`: tempo até o primeiro frame e tempo do proxy nos dois clipes;
   - confirmar que o arquivo de cache é criado e reusado (segunda chamada < 1 s).
7. **Riscos a testar explicitamente**: o XPC embutido responde a um appex sandboxed?
   Se `NSXPCConnection(serviceName:)` falhar, documente o erro exato e implemente o fallback
   (Mach service via `SMAppService`/LaunchAgent, ou decodificar num helper não-sandboxed dentro do bundle).
   Não deixe isso como "funciona no papel".

Regras: TDD onde der, nada de sudo, nada de instalar em `/Applications`, sem dependências externas,
relatório final + atualização de `docs/PROGRESS.md`, `docs/CONTINUE.md`, `docs/VALIDACAO.md`.
