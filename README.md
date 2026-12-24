# toca

**Português** · [English](README.en.md) · [Español](README.es.md)

Cliente **nativo** do [Stoat](https://stoat.chat) para Linux: conversa, voz, câmera e
transmissão de tela numa janela desenhada como uma grade de terminal.

A ideia é um cliente leve, que se usa inteiro pelo teclado sem deixar o mouse de fora: cada
botão mostra a tecla que faz a mesma coisa. A aparência é sua — cores, bordas, símbolos,
fonte e layout mudam **dentro** do app, com pré-visualização ao vivo. E o que vem da rede é
tratado como hostil: mídia só é decodificada em processos isolados.

A interface fala português, inglês e espanhol. São cerca de 36 mil linhas de Zig, num binário de 4 MB que usa uns 45 MB de RAM.

![Janela do toca: servidores, canais, conversa e membros](docs/img/toca-pt.png)

## Como funciona

O toca não usa toolkit de interface. Ele mantém uma **grade de células** (caractere, cor,
estilo), como um terminal, e a desenha com SDL2: as bordas e os blocos são traçados à mão
para ficarem contínuos em qualquer fonte, os glifos vêm do FreeType e ficam num atlas de
texturas, e as imagens entram numa camada por cima. Parado, quase não redesenha.

Cada trabalho lento tem a sua thread, e nenhuma mexe no estado da tela:

```
 Bonfire (WebSocket de eventos) ─┐
 worker (REST, uploads)          ├─► fila de eventos ─► thread principal ─► store ─► grade ─► SDL2
 voz (LiveKit, WebRTC, Opus)     ┘                        (teclado, mouse)
 helpers isolados (imagem, vídeo) ◄─ pipe ─► miniaturas e quadros já decodificados
```

Cada evento carrega a própria memória; a thread principal copia o que interessa para o
**store** (o estado do Stoat: usuários, canais, mensagens…) e descarta o resto.

| onde | o que faz |
|---|---|
| `src/app.zig` | estado, laço principal, teclado, mouse e ações |
| `src/store.zig` | cache do que veio do servidor; aplica os eventos |
| `src/worker.zig`, `src/net/` | REST, WebSocket, eventos e tipos do protocolo |
| `src/ui/` | grade, desenho, fonte, markdown e todas as telas |
| `src/i18n.zig`, `src/i18n/` | idiomas: o texto em português é a chave da tradução |
| `src/theme/` | cores, modelo de tema, presets, importar e exportar |
| `src/voice/` | sinalização, áudio, vídeo e medidor de nível |
| `src/media/` | cache e decodificação isolada de imagem e vídeo |
| `src/capture/` | tela (portal/PipeWire ou X11) e webcam (V4L2) |

## O que tem

**Chat**
- login com e-mail/senha e 2FA (TOTP ou código de recuperação); sessão salva em `0600`
- servidores, categorias, canais de texto e voz, DMs, grupos e notas salvas
- histórico com rolagem infinita, mensagens agrupadas, respostas, edição, exclusão,
  reações (unicode e emoji do servidor; clique numa para pôr ou tirar a sua, `+` escolhe
  outra; as que um bot deixa prontas aparecem mesmo com zero), anexos (envio e abertura), embeds
- markdown do Stoat em mensagens, embeds e bios de perfil:
  **negrito**, *itálico*, `código`, blocos ```, citações (aninhadas), ~~riscado~~,
  ||spoiler|| (`s` revela), títulos (`#`…`######` e sublinhados), listas, linha horizontal, **tabelas**,
  datas `<t:…>` no fuso local (formatos t T d D f F R), `<url>`, `$$fórmula$$` (crua),
  menções de usuário/canal/cargo, links
- cores de cargo — inclusive **gradientes** (`linear-gradient(...)`, desenhados com uma
  cor por caractere) — nos nomes, nas menções de cargo e na lista de membros, apelidos,
  máscaras (masquerade), bots, indicador "digitando…", não lidos e contador de menções,
  status (online/ausente/ocupado/foco/invisível)
- editar o próprio perfil (nome de exibição, bio, avatar) e gerenciar sessões
- amigos (pedidos, aceitar, recusar, desfazer), bloquear/desbloquear (também no menu do
  membro) e criar grupo com amigos; pedidos recebidos contam no badge de Mensagens
- busca de mensagens e mensagens fixadas; moderadores (gerenciar mensagens) também apagam
  mensagens dos outros com `d`
- separador **novas mensagens** antes da primeira não lida ao abrir o canal
- autocompletar no campo: `@` membros, `%` cargos, `#` canais e `:` emojis (unicode e do
  servidor), a partir do 2º caractere. O campo mostra `@Ana` e o envio troca pelo formato do Stoat (`<@id>`, `<%id>`, `<#id>`, `:id:`)
- **seletor de emoji** para reagir e para escrever: recentes, emojis dos servidores (o
  aberto primeiro) e as seções unicode. A busca é pelo nome, em português ou nos termos
  comuns em inglês, sem ligar para acento (`coração`, `coracao`, `heart`), ou por um emoji
  colado. Os compostos (🧑‍🚀, 👩‍👧) só aparecem na busca, e bandeiras aparecem como as duas
  letras do país: a grade desenha um símbolo por vez. No envio saem normais
- lista de membros agrupada: um grupo por cargo com *hoist* (ordem do
  rank, com a cor do cargo no cabeçalho), depois online e offline; quem não veio no
  Ready (ex.: offline) é buscado sob demanda quando aparece no chat, para ter cor
- perfil (clique no membro ou `p` numa mensagem): avatar, status, cargos, bio e
  `Enter` para abrir a DM
- **Discover** nativo (`/discover` ou `Ctrl+P` → Discover): servidores, bots e temas do
  stt.gg com busca por nome/tag/descrição; `Enter` mostra o convite e entra no servidor,
  adiciona o bot ao servidor selecionado ou instala o tema (higienizado)
  nos seus presets. Entrar por convite: `/convite stt.gg/CODIGO` (aceita link ou código)
- emoji colorido, CJK e símbolos via fallback automático de fontes (fontconfig)
- **imagens**: avatares 2×1 nas mensagens e na lista de membros, ícones dos servidores
  (sem ícone: iniciais), anexos de imagem inline (altura máxima no tema, proporção
  mantida) e emojis do servidor — decodificados num processo isolado (ver Segurança)
- **enviar arquivos**: `Ctrl+O` (com `Tab` completando o caminho; aceita caminho absoluto,
  `file://` e aspas colados depois do `~/`), arrastar para a janela ou `Ctrl+V` com uma
  imagem (PNG, JPEG, WebP, GIF) ou um arquivo copiado no gerenciador de arquivos
  (`wl-paste` no Wayland, `xclip` no X11); o arquivo fica **anexado acima do campo**
  (prévia, nome, tamanho e ✕); dá para juntar **até 5 anexos** (o limite do Stoat), você
  escreve o texto e o `Enter` envia tudo numa mensagem só; `Backspace` com o campo vazio
  tira o último anexo e o ✕ tira aquele; a barra de status mostra o progresso
- **selecionar texto**: arraste com o mouse sobre as mensagens (pode passar de uma
  mensagem para outra; na borda do chat ele rola). Ao soltar, o trecho vai para a área de
  transferência e para a seleção do botão do meio; linhas quebradas pela largura da janela
  voltam a ser uma só. `Ctrl+C`/`y` copiam de novo, `Esc` ou um clique desfaz

**Servidor**
- **menu do servidor** (botão direito no ícone do servidor), só com o que você pode usar:
  marcar como lido, criar convite (copiado para a área de transferência), configurações, copiar ID e **sair do servidor** (com "não avisar os
  outros"; o dono não sai: passa a posse ou apaga o servidor)
- **pastas de servidores**, guardadas na sua conta (valem em todos os lugares onde você a
  usa): no menu do servidor, "Mover para pasta…" (nome existente junta, nome novo cria), "Tirar da pasta" e
  subir/descer; `/pasta nome` move o servidor aberto. Clique na pasta recolhe/expande;
  botão direito nela renomeia, move, marca tudo como lido ou apaga (os servidores ficam).
  A cor da pasta aparece no nome; recolhida, ela soma as menções
- **configurações do servidor** (botão direito no ícone → Configurações, ou `/servidor`):
  visão geral editável (`n` nome, `d` descrição, `i` ícone, `b` banner; o dono pode
  apagar o servidor com `X` — digita o nome e depois a senha da conta ou o código 2FA),
  **canais** (criar texto/voz, renomear, descrição, apagar; **categorias** com `c`;
  `J`/`K` movem o canal ou a categoria da linha, gravando na hora; `g` num canal abre
  a lista de categorias e o põe direto na escolhida; um canal novo nasce na categoria
  da linha selecionada; `p` numa **categoria** abre a **configuração própria dela** —
  regras por cargo, maduro e modo lento —, que começa vazia e fica guardada no toca
  (`~/.config/toca/categorias.json`); `a` pergunta e **grava essa configuração em
  todos os canais da categoria** (só o que estiver diferente; cargo sem regra na
  categoria fica sem regra no canal), e um canal que entra na categoria (`g`, `J`/`K`
  ou criado nela) a recebe sozinho; `m` marca como
  maduro, `t` modo lento; `p` abre as **regras do canal por cargo**, mostrando quem tem
  regra; `w` abre os **webhooks do canal** — `n` cria e já copia a URL, `c` copia a URL,
  Enter renomeia, `x` apaga; a URL nunca aparece na tela), **cargos** (criar, renomear, cor — inclusive gradiente —, destaque, apagar;
  `J`/`K` mudam a ordem; `p` edita as permissões num **rascunho**: Espaço passa por
  herda → permite → nega, `s` salva tudo de uma vez e Esc avisa antes de descartar;
  cargos iguais ou acima do seu e permissões que você não tem aparecem travados),
  **membros** (contador, `/` busca, `f` filtra por cargo, Enter cargos, `a` apelido,
  `k` expulsa, `b` bane, `t` castigo; o dono passa a posse com `o`, que pede a senha), **emojis** (enviar, renomear, apagar),
  convites e banimentos; no menu do membro, **Cargos…** dá/tira cargos
- nas mesmas configurações: visão geral (nome, dono, membros, descrição e o que você
  pode fazer), **convites** (quem criou, canal, usos e validade; `n` cria um com validade
  e limite de usos, ex. `7d 10`; `Enter` duas vezes revoga, `c` copia o link — precisa de
  "Gerenciar servidor"), **banimentos** (com o motivo; `/` busca por nome ou motivo;
  `Enter` duas vezes desbane — precisa de "Banir membros") e **auditoria** (quem fez o
  quê e quando, com o motivo; `/` busca, `m` carrega mais antigas, `r` recarrega — precisa
  de "Ver registro de auditoria"; o servidor guarda 30 dias)
- **moderação** (no menu do participante ou membro, só quando o servidor vai aceitar: permissão do cargo e
  cargo acima do da pessoa; nunca no dono nem em si): castigar (60 s a 1 semana) ou tirar
  o castigo, expulsar, banir (motivo opcional e apagar as mensagens da última hora até 7
  dias). Quem é expulso/banido sai da call e volta para as mensagens diretas, com aviso

**Voz e vídeo** (LiveKit)
- entra nos canais de voz do Stoat, publica o microfone e ouve os outros (Opus 48 kHz)
- canal de voz abre o **chat dele**, com um painel de chamada no topo:
  estado, botão entrar/sair (`Alt+J` / `Alt+L`, clique, ou `Tab` até o painel + `Enter`)
  e os participantes, com quem está falando em destaque
- mutar / ensurdecer / sair, indicador de quem está falando
- **tela de áudio** (`F3`, `/audio` ou na paleta): microfone e saída, ganho do microfone
  (até 200%) com medidor ao vivo — também fora de call, para testar —, volume geral,
  **aperte para falar** (push-to-talk) com tecla configurável e "entrar mudo". Tudo vale
  na hora, inclusive no meio da call, e fica no `config.json`
- **tela da call** (`Tab` duas vezes no canal de voz, ou o botão "Ver call"): um cartão
  por participante (avatar, nome na cor do cargo, quem fala, volume) e uma barra com
  mutar, ensurdecer, áudio, entrar/sair e voltar ao chat; `←→↑↓` escolhe, `Esc` volta
- **menu do participante** (botão direito num cartão, num nome do painel ou da barra
  lateral, num membro; ou `Enter` na tela da call): volume (0–200%, `←→`, roda ou clique
  na barra), silenciar só para mim, ver perfil, mandar mensagem, mencionar, copiar ID.
  O volume fica salvo para as próximas calls; `+`/`-`/`0` também valem no cartão escolhido
- **vídeo na call**: a tela da call é uma grade de cartões — um por pessoa (com a
  **câmera dela dentro do cartão**) e um **separado para cada tela transmitida** —, e
  todos os vídeos aparecem ao mesmo tempo (até 8). `M` ou duplo clique **maximiza** um
  cartão (os outros vão para uma faixa embaixo, ainda com vídeo); `F` põe em **foco** (só
  ele, na área toda, sem as colunas); `X`/`Esc` voltam à grade. Só VP8 por enquanto; cada cartão pede ao servidor um tamanho de acordo com o
  espaço que ocupa (270p na grade, até 1080p maximizado) e cada vídeo é decodificado num
  processo isolado. Fora da tela da call nada é assinado nem decodificado
- **câmera** (`Alt+C` ou "◉ Câmera" na tela da call): webcam V4L2 em 720p30 (MJPEG; sem
  MJPEG, YUYV 640×480), VP8 a 1,7 Mbps; pode ficar
  ligada junto com a tela. A prévia aparece como a da tela (`P` desliga). `toca
  --camera-check` testa a captura sem entrar em call
- **transmitir a tela** (`Alt+T` ou "▣ Transmitir tela" na tela da call): 720p30 VP8,
  sem aumentar telas menores. No Wayland pelo portal
  ScreenCast + PipeWire (o compositor mostra o seletor), no X11 com MIT-SHM. `Alt+T` de
  novo para; se o compositor parar de compartilhar, o toca percebe e avisa. A prévia do
  que os outros veem abre sozinha na tela da call; X fecha só a prévia, a transmissão continua; `P` (ou o botão "Prévia") desliga
  a prévia de vez (`"screen_preview": false` no `config.json`)
- envia o nível do áudio no RTP (extensão `ssrc-audio-level`, RFC 6464), então os
  outros participantes te veem falando
- escolhe o nó de voz mais rápido (tempo de conexão) quando a instância tem vários
- o canal mostra `conectando…` enquanto entra; se falhar, o motivo fica na barra de
  status (`✗ voz: …`) e o canal marca `falhou` até a próxima tentativa
- WebRTC (DTLS-SRTP), áudio via SDL2 (funciona com PipeWire, PulseAudio e ALSA)
- entra **mutado por padrão** (`"join_muted": false` na config muda isso)

**Temas** (veja [docs/temas.md](docs/temas.md))
- 26 cores gerais e 16 só da grade (bordas, seleção, horário, links…), 7 estilos de borda
  (`single rounded double heavy ascii dashed none`), 24 glifos (aceita Nerd Font),
  20 opções de layout e a fonte (família, tamanho, altura de linha)
- **editor embutido** (F2) com pré-visualização ao vivo, sliders H/S/L/A, desfazer
- presets: salvar, renomear, apagar, importar (arquivo ou área de transferência) e
  exportar, no formato do toca ou no JSON de temas do Revite
- 9 presets embutidos: Toca Dark/Light, Opencode, Tokyo Night,
  Catppuccin Mocha, Gruvbox, Nord, Arasaka, Phosphor
- também pela linha de comando (bom para dotfiles):
  `toca --list-themes`, `--theme NOME`, `--import-theme ARQ`,
  `--export-theme NOME ARQ`, `--export-revite NOME ARQ`, `--export-presets DIR`

## Segurança

- build padrão em **ReleaseSafe**: checagem de limites e overflow continuam ativas em
  produção, e o allocator do std detecta double free / uso após liberar
- TLS do próprio std do Zig com verificação de certificado e hostname pelas CAs do
  sistema; **não existe opção para desligar a verificação**. `http://`/`ws://` só são
  aceitos para `localhost` (instância local de desenvolvimento). Para Stoat self-hosted
  com CA própria use `"ca_file": "/caminho/ca.pem"`
- o token de sessão nunca vai em URL do Stoat (vai no corpo do `Authenticate` e no
  cabeçalho), fica em `~/.local/share/toca/session.json` com permissão `0600` (o toca
  recusa o arquivo se ele estiver legível por outros) e é apagado da memória ao sair;
  a senha nunca é gravada e é zerada da memória depois do login. (Exceção imposta pelo
  protocolo do LiveKit: o token de voz, de curta duração, vai na URL da sinalização de
  voz.)
- redirecionamentos HTTP desligados — o token não vaza para outro host
- o Discover (stt.gg) usa um cliente HTTP separado, **sem** o token; entrar num servidor
  ou adicionar um bot sempre pede confirmação mostrando nome e membros
- conteúdo remoto é higienizado antes de desenhar: caracteres de controle e de
  direção bidi (ataques tipo *Trojan Source*/RTLO) são descartados
- links mascarados (`[texto](url)`) sempre mostram o domínio real ao lado, e abrir
  qualquer link pede confirmação mostrando a URL completa; só `http(s)` é aceito e o
  navegador é chamado com `xdg-open` sem shell
- **imagens** (avatares, ícones, anexos, emojis): sempre o *preview* WebP que o Autumn já
  reduz no servidor (128 px para avatares/ícones, até 1280 px para anexos), nunca o
  original; baixado **sem o token de sessão**, sem redirecionamentos (GIF animado vira
  placeholder) e com limite de 4 MB. A decodificação roda num **processo separado**
  (`toca --decode-helper`), sem ambiente e sem fds herdados, com seccomp estrito: só
  `read`/`write`/memória sem `PROT_EXEC`/saída — abrir arquivo, rede, `exec` ou `fork`
  mata o processo na hora — além de limites de memória (512 MB) e CPU (20 s). O app
  confere as dimensões e o tamanho da resposta e recria o helper se ele morrer (até 3
  vezes por minuto). Cache em `~/.cache/toca/media/` (0700, LRU, `media_cache_mb`)
- **vídeo da call** (transmissões de tela): VP8 decodificado com a libvpx num processo
  próprio por transmissão (`toca --video-helper`), no mesmo seccomp das imagens, com
  1 thread, 768 MB de memória e quadros de até 4 MB / 3840×2160. O app valida cada
  resposta e recria o helper se ele morrer
- respostas e mensagens têm tamanho máximo (8 MB REST, 16 MB WebSocket); JSON é
  parseado com tipos estritos e campos desconhecidos ignorados
- importação de tema é estrita: só chaves conhecidas, cores validadas, glifos sem
  controle/bidi, números com limites, arquivo até 256 KB — e o arquivo importado é
  sempre regravado sanitizado, nunca copiado cru
- sem plugins nem execução de código de terceiros
- tudo que o toca grava fica em diretórios `0700` / arquivos `0600`, gravados de forma
  atômica

## Compilar

Dependências: Zig **0.17.x**, SDL2, FreeType, fontconfig, Opus, libdatachannel **0.25+**, libwebp,
libpng, libjpeg-turbo, libvpx, libX11, libXext, D-Bus e PipeWire (e uma fonte
monoespaçada; para emoji colorido, Noto Color Emoji).

### Gentoo

```sh
emerge -av media-libs/libsdl2 media-libs/freetype media-libs/fontconfig \
           media-libs/opus media-libs/libwebp media-libs/libpng \
           media-libs/libjpeg-turbo media-libs/libvpx x11-libs/libX11 \
           x11-libs/libXext sys-apps/dbus media-video/pipewire media-fonts/noto-emoji
# opcional, para colar imagens: gui-apps/wl-clipboard (Wayland) ou x11-misc/xclip (X11)
# Zig 0.17: tarball oficial em https://ziglang.org/download/
# libdatachannel não está no ::gentoo: compile a 0.25 e instale em /opt/libdatachannel
# (https://github.com/paullouisageneau/libdatachannel)
zig build -Drelease=true -Dlibdatachannel-prefix=/opt/libdatachannel --prefix ~/.local
~/.local/bin/toca --install-desktop   # uma vez: entrada no menu de aplicativos
toca
```

O `--prefix ~/.local` instala o binário em `~/.local/bin` e o ícone. O
`--install-desktop` grava `~/.local/share/applications/toca.desktop` com o caminho
completo do binário (o menu do gerenciador de janelas costuma não ter `~/.local/bin` no
`PATH`; só precisa repetir se o binário mudar de lugar). Aberto de um terminal, o toca
**solta o terminal** (o prompt volta na hora e fechar o terminal não fecha a janela); o
log vai para `~/.local/share/toca/toca.log`. `toca --foreground` (ou `-f`) fica
preso ao terminal, com o log no stderr.

Há um ebuild live em `packaging/gentoo/net-im/toca/` (use `ZIG=/caminho/zig` se o Zig
não estiver no PATH).

### Outras distribuições

Testado em contêineres limpos (compilação, testes unitários e decodificação isolada) no
Debian 13, Ubuntu 24.04 e 26.04, Fedora 45, Arch e openSUSE Tumbleweed, em x86_64. A janela
não foi testada nessas distribuições.

**1. Pacotes**

Debian e Ubuntu:

```sh
sudo apt install git curl xz-utils cmake g++ pkg-config libssl-dev \
  libsdl2-dev libfreetype-dev libfontconfig-dev libopus-dev libwebp-dev libpng-dev \
  libturbojpeg0-dev libvpx-dev libx11-dev libxext-dev libdbus-1-dev libpipewire-0.3-dev \
  xdg-utils fonts-dejavu-core fonts-noto-color-emoji
```

Fedora:

```sh
sudo dnf install git curl xz cmake gcc-c++ pkgconf-pkg-config openssl-devel \
  SDL2-devel freetype-devel fontconfig-devel opus-devel libwebp-devel libpng-devel \
  turbojpeg-devel libvpx-devel libX11-devel libXext-devel dbus-devel pipewire-devel \
  xdg-utils dejavu-sans-mono-fonts google-noto-color-emoji-fonts
```

Arch:

```sh
sudo pacman -Syu --needed git curl xz cmake gcc make pkgconf openssl \
  sdl2-compat freetype2 fontconfig opus libwebp libpng \
  libjpeg-turbo libvpx libx11 libxext dbus libpipewire \
  xdg-utils ttf-dejavu noto-fonts-emoji
```

openSUSE Tumbleweed (já tem a libdatachannel 0.25: pule o passo 3):

```sh
sudo zypper install git curl xz pkgconf-pkg-config glibc-devel libdatachannel-devel \
  SDL2-devel freetype2-devel fontconfig-devel libopus-devel libwebp-devel libpng16-devel \
  libjpeg8-devel libvpx-devel libX11-devel libXext-devel dbus-1-devel pipewire-devel \
  xdg-utils dejavu-fonts google-noto-coloremoji-fonts
```

Opcional, para colar imagens: `wl-clipboard` (Wayland) ou `xclip` (X11), com esse nome em
todas.

**2. Zig 0.17.1**, o tarball oficial (o pacote `zig` do Arch é da mesma versão):

```sh
curl -LO https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz
echo "3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a  zig-x86_64-linux-0.17.1.tar.xz" | sha256sum -c
tar xf zig-x86_64-linux-0.17.1.tar.xz
export PATH="$PWD/zig-x86_64-linux-0.17.1:$PATH"
```

**3. libdatachannel 0.25.** Debian e Ubuntu não têm o pacote, e o do Fedora e o do Arch são
antigos demais para o vídeo:

```sh
git clone --recursive --shallow-submodules --depth 1 -b v0.25.0 \
  https://github.com/paullouisageneau/libdatachannel
cmake -S libdatachannel -B libdatachannel/build -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/opt/libdatachannel -DCMAKE_INSTALL_LIBDIR=lib \
  -DNO_EXAMPLES=ON -DNO_TESTS=ON
cmake --build libdatachannel/build -j"$(nproc)"
sudo cmake --install libdatachannel/build
```

**4. toca**

```sh
git clone https://github.com/GhisoOF/toca
cd toca
zig build -Drelease=true -Dlibdatachannel-prefix=/opt/libdatachannel --prefix ~/.local
~/.local/bin/toca --install-desktop   # uma vez: entrada no menu de aplicativos
~/.local/bin/toca
```

No openSUSE, tire o `-Dlibdatachannel-prefix=…`. Transmitir a tela no Wayland também precisa
do `xdg-desktop-portal` com o backend do seu ambiente (GNOME, KDE, wlroots…), que os
ambientes completos já trazem. Fora de x86_64 o toca não mostra imagens nem vídeos: o
isolamento dos decodificadores só existe para essa arquitetura.

### Opções de build

| opção | efeito |
|---|---|
| `-Drelease=true` | ReleaseSafe (padrão recomendado) |
| `-Dlean-alloc=true` | usa o malloc da libc: menos RAM, menos verificação |
| `-Dstrip=false` | mantém símbolos (para o portage fazer o strip) |
| `-Dlibdatachannel-prefix=DIR` | onde a libdatachannel está, se não for a do sistema |

### Windows

Não há versão nativa para Windows. O caminho é o WSL 2, que roda programas gráficos do Linux
(**ainda não testado com o toca**). No PowerShell, `wsl --install -d Ubuntu-24.04`; depois,
dentro do Ubuntu, os passos do Debian/Ubuntu acima. Não espere que funcionem ali a câmera, a
transmissão de tela e as notificações, que dependem de serviços que o WSL não traz.

## Usar

Na primeira execução aparece o login. A instância padrão é `https://stoat.chat/api`
(mude o campo "Instância" para um Stoat self-hosted).

### Idioma

Português, inglês ou espanhol, em `F4` → Idioma (vale na hora). Em "automático" segue o
sistema (`LC_ALL`, `LC_MESSAGES`, `LANG`); o que não for português nem espanhol fica em
inglês. Os comandos de barra aceitam o nome nos três idiomas (`/buscar`, `/search`), e a
busca de emoji também.

### Várias contas

`Alt+A` (ou clique no seu nome na barra de status) abre a lista de contas. Até 4
contas ficam conectadas ao mesmo tempo; a janela mostra uma por vez:

- `Enter` troca de conta nesta janela (rascunho, canal aberto e rolagem de cada conta
  ficam guardados). Trocar sai da call, que é da conta anterior.
- `j` abre a conta escolhida **noutra janela** (`toca --conta N`): o gerenciador de
  janelas põe as duas lado a lado, cada uma com a sua conta.
- `a` adiciona uma conta (pode ser de outra instância); `Esc` no login desiste.
- `x` remove uma conta extra (faz logout dela e apaga a sessão salva).

Menções e não lidas das outras contas aparecem na barra de status (`⇄ fulano @2`), e
uma menção nelas também pisca a janela. O título da janela diz qual conta está nela.

| atalho | ação |
|---|---|
| `Ctrl+K` | ir para canal/DM/servidor (busca difusa) |
| `Ctrl+P` | paleta de comandos (status, densidade, logout…) |
| `Alt+A` | contas: trocar, adicionar, abrir noutra janela |
| `F2` / `Ctrl+T` | editor de temas |
| `F1` / `?` | todos os atalhos (`↑↓` rola se não couber) |
| `Alt+↑/↓`, `J`/`K` | canal anterior/próximo |
| `Alt+Shift+↑/↓`, `[`/`]`, `Alt+1…9` | servidor anterior/próximo, n-ésimo (na ordem da coluna, contando os de dentro das pastas) |
| `Alt+0..9` | DMs / servidor N |
| `Tab` / `Esc` | alterna INSERT (digitar) e NORMAL (navegar) |
| `Enter` / `Shift+Enter` | enviar / nova linha |
| `@nome` `%cargo` `#canal` `:emoji:` | lista para completar (`↑↓`, `Tab`/`Enter` escolhe, `Esc` fecha) |
| `↑` com input vazio | editar sua última mensagem |
| NORMAL: `j k g G` | mover seleção |
| NORMAL: `r e d + y o` | responder, editar, apagar, reagir, copiar, abrir links/anexos |
| `Alt+E` / `/emoji` / botão 🙂 no campo | escolher um emoji para a mensagem (`Shift+Enter` põe e continua escolhendo) |
| seletor de emoji | digitar busca; `↑↓←→` anda, `Tab`/`Shift+Tab` troca de seção (ou clique no ícone), `PgUp/PgDn`, `Enter`/clique escolhe, `Esc` fecha |
| clique numa reação | põe ou tira a sua; o `+` do fim abre o seletor |
| `/` no campo | lista de comandos com descrição e atalho: `Enter` executa, `Tab` completa (para os que recebem argumento, ex. `/buscar texto`) |
| botão direito na mensagem / NORMAL: `m` | menu da mensagem com o atalho de cada ação |
| barra de status, à direita | o único lugar dos atalhos gerais, todos clicáveis: chaves `▣ servidores` `▣ canais` `▣ membros` (recolhem/mostram cada painel), `^K ir para`, `^P menu` (todos os comandos, com o atalho de cada um) e `F1 ajuda` |
| `Ctrl+F` / `/buscar texto` | buscar no canal (Enter no resultado vai até a mensagem) |
| `/de @membro [texto]` / botão direito no membro → "Mensagens no servidor" | mensagens de um membro em todos os canais do servidor, com texto opcional; o servidor não filtra por autor, então o toca percorre os canais (até as 1000 mais recentes de cada um; com texto, usa a busca do canal) e mostra o progresso; Enter abre o canal na mensagem |
| `/conta` | minha conta: nome de exibição, bio, avatar, status; sessões (renomear, encerrar uma ou todas as outras — pede a senha) |
| rodapé das janelas (configurações, servidor, bots, amigos, conta, moderação…) | cada ação é um botão com a tecla e o que ela faz: **clicar no botão é o mesmo que apertar a tecla**. Os botões quebram em várias linhas quando a janela é estreita (nada é cortado), só aparecem os que você pode usar, e a roda do mouse anda na lista. Abas e setas `◂ ▸` também são clicáveis; duplo clique numa linha vale Enter |
| `/menu-servidor`, `/membro @nome`, `/menu-pasta` | pelo teclado, os menus do botão direito (ícone do servidor, membro, pasta) |
| `/bots` | meus bots (os que eu criei): `n` cria; Enter abre a ficha — nome de usuário, nome de exibição, bio, avatar, público/privado, URL de interações; token escondido (`c` copia, `r` mostra/esconde, "Gerar token novo" pede Enter duas vezes); `l` copia o link de convite, `i` o ID, `a` adiciona a um servidor onde posso gerenciar ou a um grupo, `x` apaga (pede a senha da conta, ou o código 2FA) |
| `/amigos` | amigos, pedidos e bloqueados: Enter DM/aceita, `x` desfaz/recusa/desbloqueia, `b` bloqueia, `n` pedido (nome#1234), Espaço + `g` cria grupo |
| `/fixadas` | mensagens fixadas do canal; NORMAL: `P` fixa/desafixa (com permissão) |
| clique na imagem / NORMAL: `v` | ver a imagem grande: `←`/`→` (ou roda do mouse, clique nas metades) passam pelas imagens do canal, `o`/`Enter` abre o original no navegador, `Esc` fecha |
| NORMAL: `s`, `u` | revelar/esconder spoiler, ir até a mensagem respondida (busca no histórico) |
| `Ctrl+O` ou `/anexar caminho` | anexar arquivo (`Tab` completa o caminho); `Enter` envia com o texto do campo |
| arrastar um arquivo para a janela | anexar arquivo |
| `Backspace` com o campo vazio | tirar o último anexo (até 5 por mensagem) |
| arrastar o mouse sobre as mensagens | selecionar e copiar texto (`Ctrl+C`/`y` copiam de novo) |
| `Ctrl+V` | colar: imagem ou arquivo copiado vira anexo; senão, texto |
| `Ctrl+Shift+V` | colar só o texto |
| `Alt+J`, `Alt+L` | entrar na chamada do canal de voz aberto, sair da voz |
| `Ctrl+M`/`Alt+M`, `Alt+D` | mutar, ensurdecer |
| `F3` / `/audio` | configurações de áudio (dispositivos, ganho, push-to-talk) |
| `F4` / `/config` | configurações: notificações, digitando, hora, avatares, densidade, imagens, janela |
| tela da call: `←→↑↓` `Enter` `+` `-` `0` `Esc` | escolher, menu, volume, silenciar, voltar ao chat |
| tela da call: `M` / duplo clique, `F`, `X` | maximizar o cartão escolhido, foco só nele, voltar à grade |
| `Alt+C` | liga/desliga a câmera (na call) |
| tela da call transmitindo: `P` | liga/desliga a prévia do que você transmite, nos seus cartões (lembrada no `config.json`) |
| botão direito num participante ou membro | menu (volume, silenciar, perfil, mensagem, mencionar, copiar ID; castigar/expulsar/banir com permissão) |
| `Alt+S` / `Alt+H` / `Alt+B` | recolher/mostrar servidores / canais / membros (fica salvo no tema) |
| `Alt+Z` | só o chat: recolhe todos os painéis; de novo, traz de volta os de antes |
| `AltGr` (Alt direito) | é do layout do teclado (`AltGr+,` = ç no us-intl); os atalhos `Alt+…` usam o Alt **esquerdo** |
| mouse | clique em servidores/canais/mensagens, roda rola, duplo clique responde |

Arquivos:

```
~/.config/toca/config.json     instância, ca_file, renderer, voz…
~/.config/toca/theme.json      tema ativo
~/.config/toca/themes/*.json   seus presets
~/.local/share/toca/session.json   sessão (0600)
~/.local/share/toca/contas/N/      outras contas: session.json + conta.json (instância, último canal)
~/.cache/toca/media/           cache de previews de imagem (0700, LRU)
```

`config.json` (todas as chaves são opcionais; as mais comuns também mudam pela tela
`F4`, que grava aqui):

```json
{
  "language": "auto",
  "instance": "https://stoat.chat/api",
  "ca_file": null,
  "renderer": "software",
  "video": "auto",
  "join_muted": true,
  "flash_on_mention": true,
  "notifications": true,
  "notify_sound": true,
  "send_typing": true,
  "cedilha": true,
  "mic_gain": 100,
  "out_volume": 100,
  "mic_device": null,
  "out_device": null,
  "mic_mode": "open",
  "ptt_key": "Right Ctrl",
  "user_volumes": {},
  "media": "on",
  "media_cache_mb": 200,
  "discover_url": "https://stt.gg"
}
```

`language`: `"auto"`, `"pt"`, `"en"` ou `"es"`.

`cedilha`: a tecla morta `'` + `c` escreve "ç" (fora de locale `pt_*` o X entregaria
"ć"); `false` deixa como o sistema manda.

`notifications`: notificações do sistema (D-Bus, `org.freedesktop.Notifications`). Por
padrão, em servidor só menções e em DM/grupo todas;
nada do canal aberto com a janela em foco, das suas mensagens, de bloqueados ou das notas;
em **Ocupado** nada e em **Foco** só menções. O nível (todas, só menções, nada, padrão) e
o silêncio (15 min, 1 h, 3 h, 8 h, 24 h ou até reativar) ficam no menu do servidor
(botão direito → Notificações…), no botão direito do canal ou na paleta (`Ctrl+P` →
Notificações…). Eles ficam nas configurações da sua conta, então valem em
todos os lugares onde você a usa. Canal ou servidor
silenciado fica apagado e sem contador. `notify_sound` pede o som de mensagem ao servidor de
notificações (dica `sound-name`; quem toca é ele, conforme o tema de sons do sistema). Clicar na notificação abre o canal (e troca de
conta, se for de outra).

`recent_emojis`: os últimos 36 emojis usados (seção "recentes" do seletor), gravados ao
sair. Ficam só neste computador.

`media`: `"on"` mostra imagens, `"click"` mostra avatares/ícones/emojis mas deixa os
anexos ocultos até você clicar ou selecionar a mensagem e apertar `v` (que também abre a imagem grande), `"off"` não baixa nada. `media_cache_mb` é o teto do cache de previews (`~/.cache/toca/media/`).

Voz: `mic_gain`/`out_volume` em % (0–200); `mic_device`/`out_device` pelo nome que o
SDL lista (`null` = padrão do sistema; se o dispositivo sumir, volta ao padrão);
`mic_mode` `"open"` (sempre aberto, `M` muta) ou `"ptt"` (aperte para falar, segurando
`ptt_key` — nome de tecla do SDL, como `"Right Ctrl"` ou `"F12"`); `user_volumes` guarda o
volume local de cada usuário (id → %). O push-to-talk só funciona com a janela do toca em
foco: o SDL não vê teclas de outras janelas (atalho global no Wayland exigiria o portal
GlobalShortcuts).

`renderer: "software"` (padrão) não carrega OpenGL — para uma grade de texto é rápido
e economiza ~100 MB. Use `"gpu"` se preferir aceleração.

`video: "auto"` (padrão) escolhe o driver pela sessão: Wayland nativo quando há
`WAYLAND_DISPLAY`, X11 nos outros casos. Use `"x11"` para forçar o
XWayland ou `"wayland"` para forçar o Wayland; a variável `SDL_VIDEODRIVER` vence os dois.
No Wayland o SDL2 só mostra o quadro feito em software através de uma textura GL, então
ali o `"software"` também carrega a pilha OpenGL. Pelo XWayland, um arquivo
arrastado pode chegar sem o caminho; no Wayland nativo funciona.

## Testes

```sh
zig build test                          # unitários (temas, JSON, store, markdown, ws, protobuf…)
python3 tests/mock_server.py &          # Stoat falso (REST + Bonfire) em :14702
tests/run_ui.sh                         # abre o toca contra o servidor falso (num HOME temporário)
zig build voice-probe && ./zig-out/bin/rtc-loopback   # WebRTC local: Opus via DTLS-SRTP
./zig-out/bin/rtc-loopback renegociar                 # idem, com o áudio chegando numa renegociação (como no LiveKit)
LK_URL=ws://127.0.0.1:7880 tests/voice_test.sh        # voz ponta a ponta contra um LiveKit local (Docker)
PYTHONPATH=<protoc out> python3 tests/proto_check.py ./zig-out/bin/proto-check
toca --decode-file foto.jpg             # decodifica no processo isolado (confere o sandbox)
toca --media-check avatars <id>         # baixa um preview do Autumn + cache + decodificação
toca --discover-check                   # lê as três abas do Discover do stt.gg (sem token)
toca --members-check [servidor]         # baixa a lista de membros (padrão: servidor do último canal) e confere a leitura
toca --video-check                      # decodifica vídeo VP8 de teste no processo isolado e mede o tempo
toca --screen-check                     # captura a tela (portal no Wayland, XShm no X11) e codifica 720p30 por 5 s
```

### Stoat de verdade, local (sem tocar no stoat.chat)

Para testar de ponta a ponta (voz, transmissão, moderação, menu do servidor) com várias
contas, sobe-se o [Stoat self-hosted](https://github.com/stoatchat/self-hosted) em Docker
**só em localhost** (o toca aceita `http`/`ws` apenas para localhost):

- compose do self-hosted sem `web`/`pushd`/`gifbox`, portas presas a `127.0.0.1`
  (Caddy em `:8880`, LiveKit `7881` e `50000-50100/udp`), `restart: on-failure` (não sobe
  sozinho no boot); `Revolt.toml` com hosts `http://localhost:8880/…` e
  `ws://localhost:8880/{ws,livekit}`; `livekit.yml` com `node_ip: 127.0.0.1`
- `python3 tests/stoat_local.py setup` cria as contas `dono`, `mod` (cargo Moderação com
  expulsar/banir/castigar), `alvo` e `visita`, o servidor "Toca Local" (texto, voz, cargo,
  convite) e um servidor da `visita` (para testar "Sair"); cada conta ganha um HOME de teste
  já logado: `HOME=~/stoat-local/toca/home-dono XDG_CONFIG_HOME= XDG_DATA_HOME= toca`
- `python3 tests/stoat_local.py readmitir alvo` desbane e põe a conta de volta
- dois tocas em Xvfb diferentes (`:99`, `:98`) com `SDL_AUDIODRIVER=dummy` fazem call,
  transmissão e moderação entre si; `toca --voice-check "Sala de voz"` com o HOME de uma
  conta usa tom sintético (não abre o áudio do PC)

## Testar a voz (sem servidor próprio)

Não precisa de Stoat self-hosted — dá para testar no stoat.chat normal:

1. **Diagnóstico automático.** Faça login no toca uma vez (a sessão fica salva) e rode:

   ```sh
   toca --voice-check                 # lista os canais de voz dos seus servidores
   toca --voice-check "Sala de voz"   # entra e confere cada etapa
   toca --voice-check "Sala de voz" --mic   # idem, usando o seu microfone de verdade
   toca --voice-check "Sala de voz" --watch # espera alguém transmitir a tela e assiste ~15 s
   ```

   Ele confere: token de voz do Stoat → sinalização LiveKit → conexão de mídia
   (ICE + DTLS-SRTP) → microfone publicado → **o servidor te marcando como "falando"**
   (prova de que o seu áudio chegou e foi decodificado lá) → áudio chegando dos outros.
   Sem `--mic` ele manda um tom de 440 Hz por até 25 s, então use um canal vazio ou
   avise quem estiver nele.

   No fim ele imprime estatísticas (quadros Opus enviados, pacotes RTP recebidos,
   quadros decodificáveis, pico do microfone), se o servidor aceitou a extensão de
   nível de áudio e a qualidade da conexão que o servidor vê. Com o build debug
   (`zig build`) aparecem também os logs `debug(voz)` de cada etapa da sinalização
   — nunca com o token.

2. **Recepção:** entre no mesmo canal em outro aparelho, com outra conta,
   e fale — o diagnóstico mostra "chegando áudio dos outros participantes", e no toca
   aberto o nome de quem fala acende na lista de canais.

3. **Na janela:** em chamada, a barra de status mostra o medidor do microfone (`mic ▅`)
   e `◉ te ouvindo` quando o servidor detecta a sua voz.

Sem conta nenhuma, dá para usar um LiveKit local via Docker:

```sh
docker run --rm --network host livekit/livekit-server --dev   # chaves devkey/secret
LK_URL=ws://127.0.0.1:7880 tests/voice_test.sh               # dois clientes, A → B
```

## Limitações conhecidas

- som da transmissão de tela ainda não vai junto (só a imagem)
- a call é de uma conta só: trocar de conta na mesma janela sai dela (numa segunda
  janela, `j` no `Alt+A`, cada conta pode ficar numa call)
- GIFs e imagens animadas não são exibidos (o Autumn só faz preview estático de
  avatares/ícones; o resto viraria baixar o original) — `o` abre no navegador
- gestão de servidor sem canais de mensagens de sistema e ícone de cargo/canal;
  renomear/apagar webhook só funciona em instâncias com
  webhooks ativados
- CSS personalizado em temas importados é ignorado (não existe CSS numa grade)
- o log (`toca.log`) e os comentários do código estão só em português

## Licença

[WTFPL 2](LICENSE): faça o que quiser.
