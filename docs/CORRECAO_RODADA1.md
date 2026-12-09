Correções e novidades para a Rodada 1 (leia antes de continuar):

1) TESTES: `swift test` puro falha porque o toolchain ativo é o CommandLineTools e o plugin
   `TestingMacros` não é encontrado. Workaround VERIFICADO nesta máquina (22 testes rodaram):

   swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing

   Coloque isso em `scripts/test.sh` e siga o TDD normalmente. Não fique tentando consertar o
   toolchain.

2) SDK macOS JÁ ESTÁ INSTALADO pelo usuário em:
   /Applications/Blackmagic RAW/Blackmagic RAW SDK
   - headers:   Mac/Include/BlackmagicRawAPI.h + Mac/Include/BlackmagicRawAPIDispatch.cpp
   - runtime:   Mac/Libraries/BlackmagicRawAPI.framework (universal x86_64+arm64)
   - samples:   Samples/ (ExtractFrame etc.)
   Portanto execute também o escopo B da rodada: portar o decoder para macOS.

   Fatos do port (verificados por inspeção do header):
   - O header Mac usa CoreFoundation/CFPlugInCOM e assinaturas com `CFStringRef` (33 ocorrências)
     em vez do `BSTR`/com do Linux — `braw.cpp` precisa de conversão CFString <-> std::string.
   - O dispatch Mac carrega o framework via CFBundleCreate + CFBundleGetFunctionPointerForName,
     então é preciso linkar `-framework CoreFoundation` e apontar o bundle (o framework do SDK
     fica em Mac/Libraries/BlackmagicRawAPI.framework).
   - `decoder/src/braw.cpp` hoje assume Linux (`#include` via dispatch Linux); ajuste com
     `#ifdef __APPLE__` quando fizer sentido, mantendo os patches listados em
     `decoder/UPSTREAM.md`.
   - `-ldl`/`-pthread` do Makefile não existem no macOS; use `-framework CoreFoundation`.

   Verificação obrigatória (com saída real): compilar `decoder/build/brawprobe`, rodar `info`
   nos dois clipes de teste e decodificar pelo menos 1 frame, medindo tempo:
   - `/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw`
   - `/path/to/sample-clip.braw`

3) XCODE: `xcodebuild` está bloqueado porque a licença do Xcode nunca foi aceita
   (`sudo xcodebuild -license accept` — ação do usuário, pendente). NÃO tente aceitar,
   não use sudo. Consequência: se o build do `.xcodeproj` falhar por licença, registre isso
   em `docs/VALIDACAO.md` e siga com o que não depende disso (SwiftPM, decoder, scripts,
   Info.plist, estrutura de targets). Se der para gerar o `.xcodeproj` por script sem
   xcodebuild, faça; mas não invente resultados de build.

4) Continue até o fim da rodada e entregue o relatório pedido, atualizando
   `docs/PROGRESS.md`, `docs/CONTINUE.md` e `docs/VALIDACAO.md`.
