# toca

[Português](README.md) · [English](README.en.md) · **Español**

Cliente **nativo** de [Stoat](https://stoat.chat) para Linux: chat, voz, cámara y transmisión
de pantalla en una ventana dibujada como una cuadrícula de terminal.

La idea es un cliente ligero, que se usa entero con el teclado sin dejar fuera el ratón: cada
botón muestra la tecla que hace lo mismo. El aspecto es tuyo: colores, bordes, símbolos, fuente
y diseño cambian **dentro** de la app, con vista previa en vivo. Y lo que llega de la red se
trata como hostil: los archivos multimedia solo se decodifican en procesos aislados.

La interfaz habla portugués, inglés y español. Son unas 36 mil líneas de Zig, en un binario de
4 MB que usa unos 45 MB de RAM.

![La ventana de toca: servidores, canales, conversación y miembros](docs/img/toca-es.png)

## Cómo funciona

toca no usa ningún toolkit de interfaz. Mantiene una **cuadrícula de celdas** (carácter, color,
estilo), como un terminal, y la dibuja con SDL2: los bordes y los bloques se trazan a mano para
que queden continuos con cualquier fuente, los glifos vienen de FreeType y viven en un atlas de
texturas, y las imágenes van en una capa por encima. En reposo, casi no redibuja.

Cada trabajo lento tiene su hilo, y ninguno toca el estado de la pantalla:

```
 Bonfire (WebSocket de eventos) ─┐
 worker (REST, subidas)          ├─► cola de eventos ─► hilo principal ─► store ─► cuadrícula ─► SDL2
 voz (LiveKit, WebRTC, Opus)     ┘                      (teclado, ratón)
 helpers aislados (imagen, vídeo) ◄─ pipe ─► miniaturas y fotogramas ya decodificados
```

Cada evento lleva su propia memoria; el hilo principal copia lo que interesa al **store** (el
estado de Stoat: usuarios, canales, mensajes…) y descarta el resto.

| dónde | qué hace |
|---|---|
| `src/app.zig` | estado, bucle principal, teclado, ratón y acciones |
| `src/store.zig` | caché de lo que vino del servidor; aplica los eventos |
| `src/worker.zig`, `src/net/` | REST, WebSocket, eventos y tipos del protocolo |
| `src/ui/` | cuadrícula, dibujo, fuente, markdown y todas las pantallas |
| `src/i18n.zig`, `src/i18n/` | idiomas: el texto en portugués es la clave de la traducción |
| `src/theme/` | colores, modelo de tema, presets, importar y exportar |
| `src/voice/` | señalización, audio, vídeo y medidor de nivel |
| `src/media/` | caché y decodificación aislada de imagen y vídeo |
| `src/capture/` | pantalla (portal/PipeWire o X11) y webcam (V4L2) |

Los comentarios del código están en portugués.

## Qué tiene

**Chat**
- inicio de sesión con correo/contraseña y 2FA (TOTP o código de recuperación); sesión guardada
  en `0600`
- servidores, categorías, canales de texto y voz, MD, grupos y notas guardadas
- historial con desplazamiento infinito, mensajes agrupados, respuestas, edición, borrado,
  reacciones (unicode y emoji del servidor; haz clic en una para poner o quitar la tuya, `+`
  elige otra; las que un bot deja listas aparecen aunque estén a cero), adjuntos (envío y
  apertura), embeds
- markdown de Stoat en mensajes, embeds y bios de perfil: **negrita**, *cursiva*, `código`,
  bloques ```, citas (anidadas), ~~tachado~~, ||spoiler|| (`s` lo muestra), títulos (`#`…`######`
  y subrayados), listas, línea horizontal, **tablas**, fechas `<t:…>` en la zona horaria local
  (formatos t T d D f F R), `<url>`, `$$fórmula$$` (en crudo), menciones de usuario/canal/rol,
  enlaces
- colores de rol —incluidos los **degradados** (`linear-gradient(...)`, dibujados con un color por
  carácter)— en los nombres, en las menciones de rol y en la lista de miembros; apodos, máscaras
  (masquerade), bots, indicador de "escribiendo…", no leídos y contador de menciones, estado (en
  línea/ausente/ocupado/concentrado/invisible)
- editar el propio perfil (nombre visible, bio, avatar) y gestionar sesiones
- amigos (solicitudes, aceptar, rechazar, deshacer), bloquear/desbloquear (también en el menú del
  miembro) y crear un grupo con amigos; las solicitudes recibidas cuentan en el contador de Mensajes
- búsqueda de mensajes y mensajes fijados; los moderadores (gestionar mensajes) también borran
  mensajes ajenos con `d`
- separador de **mensajes nuevos** antes del primero no leído al abrir el canal
- autocompletar en el campo: `@` miembros, `%` roles, `#` canales y `:` emojis (unicode y del
  servidor), a partir del 2.º carácter. El campo muestra `@Ana` y al enviar se cambia al formato de
  Stoat (`<@id>`, `<%id>`, `<#id>`, `:id:`)
- **selector de emoji** para reaccionar y para escribir: recientes, emojis de los servidores (el
  abierto primero) y las secciones unicode. Se busca por nombre, en cualquiera de los tres idiomas y
  sin tener en cuenta los acentos (`corazón`, `corazon`, `heart`), o por un emoji pegado. Los
  compuestos (🧑‍🚀, 👩‍👧) solo aparecen en la búsqueda, y las banderas aparecen como las dos letras del
  país: la cuadrícula dibuja un símbolo cada vez. Se envían normales
- lista de miembros agrupada: un grupo por rol *destacado* (por rango, con el color del rol en la
  cabecera), después en línea y desconectados; quien no vino en el Ready (p. ej. desconectado) se
  busca bajo demanda cuando aparece en el chat, para que tenga color
- perfil (clic en el miembro o `p` en un mensaje): avatar, estado, roles, bio y `Enter` para abrir el
  MD
- **Discover** nativo (`/discover` o `Ctrl+P` → Discover): servidores, bots y temas de stt.gg con
  búsqueda por nombre/etiqueta/descripción; `Enter` muestra la invitación y entra en el servidor,
  añade el bot al servidor seleccionado o instala el tema (saneado) en tus presets. Entrar con
  invitación: `/invitacion stt.gg/CODIGO` (acepta enlace o código)
- emoji en color, CJK y símbolos con fuentes alternativas automáticas (fontconfig)
- **imágenes**: avatares 2×1 en los mensajes y en la lista de miembros, iconos de los servidores (sin
  icono: iniciales), adjuntos de imagen en línea (altura máxima en el tema, proporción mantenida) y
  emojis del servidor, decodificados en un proceso aislado (ver Seguridad)
- **enviar archivos**: `Ctrl+O` (con `Tab` completando la ruta; acepta ruta absoluta, `file://` y
  comillas pegadas después de `~/`), arrastrar a la ventana o `Ctrl+V` con una imagen (PNG, JPEG, WebP,
  GIF) o un archivo copiado en el gestor de archivos (`wl-paste` en Wayland, `xclip` en X11); el archivo
  queda **adjunto encima del campo** (vista previa, nombre, tamaño y ✕); se pueden juntar **hasta 5
  adjuntos** (el límite de Stoat), escribes el texto y `Enter` lo envía todo en un solo mensaje;
  `Retroceso` con el campo vacío quita el último adjunto y ✕ quita ese; la barra de estado muestra el
  progreso
- **seleccionar texto**: arrastra el ratón sobre los mensajes (puede pasar de un mensaje a otro; en el
  borde del chat se desplaza). Al soltar, el texto va al portapapeles y a la selección del botón central;
  las líneas partidas por el ancho de la ventana vuelven a ser una. `Ctrl+C`/`y` copian de nuevo, `Esc` o
  un clic la deshace

**Servidor**
- **menú del servidor** (clic derecho en el icono del servidor), solo con lo que puedes usar: marcar como
  leído, crear invitación (copiada al portapapeles), ajustes, copiar ID y **salir del servidor** (con "no
  avisar a los demás"; el propietario no sale: transfiere la propiedad o borra el servidor)
- **carpetas de servidores**, guardadas en tu cuenta (valen en todos los sitios donde la usas): en el menú
  del servidor, "Mover a carpeta…" (un nombre existente junta, uno nuevo crea), "Sacar de la carpeta" y
  subir/bajar; `/carpeta nombre` mueve el servidor abierto. Un clic en la carpeta la pliega/despliega; clic
  derecho la renombra, mueve, marca todo como leído o la borra (los servidores se quedan). El color de la
  carpeta aparece en el nombre; plegada, suma las menciones
- **ajustes del servidor** (clic derecho en el icono → Ajustes, o `/servidor`): resumen editable (`n`
  nombre, `d` descripción, `i` icono, `b` banner; el propietario puede borrar el servidor con `X`: escribe
  su nombre y luego la contraseña de la cuenta o el código 2FA), **canales** (crear texto/voz, renombrar,
  descripción, borrar; **categorías** con `c`; `J`/`K` mueven el canal o la categoría de la línea, guardando
  al momento; `g` en un canal abre la lista de categorías y lo pone en la elegida; un canal nuevo nace en la
  categoría de la línea seleccionada; `p` en una **categoría** abre **su propia configuración** —reglas por
  rol, para adultos y modo lento—, que empieza vacía y se guarda en toca
  (`~/.config/toca/categorias.json`); `a` pregunta y **guarda esa configuración en todos los canales de la
  categoría** (solo lo que sea diferente; un rol sin regla en la categoría queda sin regla en el canal), y un
  canal que entra en la categoría (`g`, `J`/`K` o creado en ella) la recibe solo; `m` marca para adultos, `t`
  modo lento; `p` abre las **reglas del canal por rol**, mostrando quién tiene regla; `w` abre los **webhooks
  del canal**: `n` crea y ya copia la URL, `c` copia la URL, Enter renombra, `x` borra; la URL nunca aparece
  en pantalla), **roles** (crear, renombrar, color —también degradado—, destacar, borrar; `J`/`K` cambian el
  orden; `p` edita los permisos en un **borrador**: Espacio pasa por hereda → permite → niega, `s` guarda todo
  de una vez y Esc avisa antes de descartar; los roles iguales o superiores al tuyo y los permisos que no
  tienes aparecen bloqueados), **miembros** (contador, `/` busca, `f` filtra por rol, Enter roles, `a` apodo,
  `k` expulsa, `b` banea, `t` aísla; el propietario transfiere la propiedad con `o`, que pide la contraseña),
  **emojis** (enviar, renombrar, borrar), invitaciones y baneos; en el menú del miembro, **Roles…** da/quita
  roles
- en los mismos ajustes: resumen (nombre, propietario, miembros, descripción y lo que puedes hacer),
  **invitaciones** (quién la creó, canal, usos y caducidad; `n` crea una con caducidad y límite de usos, p. ej.
  `7d 10`; `Enter` dos veces la revoca, `c` copia el enlace; requiere "Gestionar servidor"), **baneos** (con el
  motivo; `/` busca por nombre o motivo; `Enter` dos veces desbanea; requiere "Banear miembros") y **auditoría**
  (quién hizo qué y cuándo, con el motivo; `/` busca, `m` carga más antiguos, `r` recarga; requiere "Ver
  registro de auditoría"; el servidor guarda 30 días)
- **moderación** (en el menú del participante o miembro, solo cuando el servidor lo va a aceptar: permiso del
  rol y un rol superior al de la persona; nunca con el propietario ni contigo): aislar (60 s a 1 semana) o quitar
  el aislamiento, expulsar, banear (motivo opcional y borrar los mensajes de la última hora hasta 7 días). Quien
  es expulsado/baneado sale de la llamada y vuelve a los mensajes directos, con un aviso

**Voz y vídeo** (LiveKit)
- entra en los canales de voz de Stoat, publica el micrófono y oye a los demás (Opus 48 kHz)
- un canal de voz abre **su chat**, con un panel de llamada arriba: estado, botón entrar/salir (`Alt+J` /
  `Alt+L`, clic, o `Tab` hasta el panel + `Enter`) y los participantes, destacando a quien habla
- silenciar / ensordecer / salir, indicador de quién habla
- **pantalla de audio** (`F3`, `/audio` o en la paleta): micrófono y salida, ganancia del micrófono (hasta 200%)
  con medidor en vivo —también fuera de una llamada, para probar—, volumen general, **pulsar para hablar** con
  tecla configurable y "entrar en silencio". Todo se aplica al momento, incluso en mitad de la llamada, y queda
  en `config.json`
- **pantalla de la llamada** (`Tab` dos veces en el canal de voz, o el botón "Ver llamada"): una tarjeta por
  participante (avatar, nombre con el color del rol, quién habla, volumen) y una barra con silenciar, ensordecer,
  audio, entrar/salir y volver al chat; `←→↑↓` elige, `Esc` vuelve
- **menú del participante** (clic derecho en una tarjeta, en un nombre del panel o de la barra lateral, en un
  miembro; o `Enter` en la pantalla de la llamada): volumen (0–200%, `←→`, rueda o clic en la barra), silenciar
  solo para mí, ver perfil, enviar mensaje, mencionar, copiar ID. El volumen se guarda para las próximas llamadas;
  `+`/`-`/`0` también valen en la tarjeta elegida
- **vídeo en la llamada**: la pantalla de la llamada es una cuadrícula de tarjetas —una por persona (con **su
  cámara dentro de la tarjeta**) y **otra aparte por cada pantalla transmitida**—, y todos los vídeos aparecen a la
  vez (hasta 8). `M` o doble clic **maximiza** una tarjeta (las otras van a una franja abajo, aún con vídeo); `F` la
  pone en **foco** (solo ella, en toda el área, sin las columnas); `X`/`Esc` vuelven a la cuadrícula. Solo VP8 por
  ahora; cada tarjeta pide al servidor un tamaño acorde al espacio que ocupa (270p en la cuadrícula, hasta 1080p
  maximizada) y cada vídeo se decodifica en un proceso aislado. Fuera de la pantalla de la llamada no se suscribe ni
  decodifica nada
- **cámara** (`Alt+C` o "◉ Cámara" en la pantalla de la llamada): webcam V4L2 a 720p30 (MJPEG; sin MJPEG, YUYV
  640×480), VP8 a 1,7 Mbps; puede estar encendida junto con la pantalla. La vista previa aparece como la de la
  pantalla (`P` la apaga). `toca --camera-check` prueba la captura sin entrar en una llamada
- **transmitir la pantalla** (`Alt+T` o "▣ Transmitir pantalla" en la pantalla de la llamada): 720p30 VP8, sin
  ampliar pantallas menores. En Wayland por el portal ScreenCast + PipeWire (el compositor muestra el selector), en
  X11 con MIT-SHM. `Alt+T` otra vez la para; si el compositor deja de compartir, toca se da cuenta y avisa. La vista
  previa de lo que ven los demás se abre sola en la pantalla de la llamada; X
  cierra solo la vista previa, la transmisión sigue; `P` (o el botón "Vista previa") la apaga del todo
  (`"screen_preview": false` en `config.json`)
- envía el nivel del audio en RTP (extensión `ssrc-audio-level`, RFC 6464), así que los demás participantes te ven
  hablando
- elige el nodo de voz más rápido (tiempo de conexión) cuando la instancia tiene varios
- el canal muestra `conectando…` mientras entra; si falla, el motivo queda en la barra de estado (`✗ voz: …`) y el
  canal marca `falló` hasta el próximo intento
- WebRTC (DTLS-SRTP), audio con SDL2 (funciona con PipeWire, PulseAudio y ALSA)
- entra **en silencio por defecto** (`"join_muted": false` en la config lo cambia)

**Temas** (ver [docs/temas.md](docs/temas.md), en portugués)
- 26 colores generales y 16 solo de la cuadrícula (bordes, selección, hora, enlaces…), 7 estilos de borde (`single
  rounded double heavy ascii dashed none`), 24 glifos (acepta Nerd Font), 20 opciones de diseño y la fuente
  (familia, tamaño, altura de línea)
- **editor incluido** (F2) con vista previa en vivo, deslizadores H/S/L/A, deshacer
- presets: guardar, renombrar, borrar, importar (archivo o portapapeles) y exportar, en el formato de toca o en el
  JSON de temas de Revite
- 9 presets incluidos: Toca Dark/Light, Opencode, Tokyo Night, Catppuccin Mocha, Gruvbox, Nord, Arasaka, Phosphor
- también por línea de comandos (bueno para dotfiles): `toca --list-themes`, `--theme NOMBRE`, `--import-theme
  ARCHIVO`, `--export-theme NOMBRE ARCHIVO`, `--export-revite NOMBRE ARCHIVO`, `--export-presets DIR`

## Seguridad

- la compilación por defecto es **ReleaseSafe**: las comprobaciones de límites y desbordamiento siguen activas en
  producción, y el asignador del std detecta double free / uso tras liberar
- TLS del propio std de Zig, verificando certificado y nombre del host con las CA del sistema; **no hay opción para
  desactivar la verificación**. `http://`/`ws://` solo se aceptan para `localhost` (instancia local de desarrollo).
  Para un Stoat self-hosted con CA propia usa `"ca_file": "/ruta/ca.pem"`
- el token de sesión nunca va en una URL de Stoat (va en el cuerpo de `Authenticate` y en la cabecera), queda en
  `~/.local/share/toca/session.json` con permiso `0600` (toca rechaza el archivo si otros pueden leerlo) y se borra de
  la memoria al salir; la contraseña nunca se guarda y se pone a cero en memoria tras iniciar sesión. (Excepción que
  impone el protocolo de LiveKit: el token de voz, de corta duración, va en la URL de la señalización de voz.)
- redirecciones HTTP desactivadas: el token no se filtra a otro host
- Discover (stt.gg) usa un cliente HTTP aparte, **sin** el token; entrar en un servidor o añadir un bot siempre pide
  confirmación mostrando nombre y miembros
- el contenido remoto se sanea antes de dibujarlo: se descartan los caracteres de control y de dirección bidi (ataques
  tipo *Trojan Source*/RTLO)
- los enlaces enmascarados (`[texto](url)`) siempre muestran al lado el dominio real, y abrir cualquier enlace pide
  confirmación mostrando la URL completa; solo se acepta `http(s)` y el navegador se llama con `xdg-open`, sin shell
- **imágenes** (avatares, iconos, adjuntos, emojis): siempre el *preview* WebP que Autumn ya reduce en el servidor
  (128 px para avatares/iconos, hasta 1280 px para adjuntos), nunca el original; descargado **sin el token de sesión**,
  sin redirecciones (un GIF animado se vuelve un marcador) y con límite de 4 MB. La decodificación corre en un **proceso
  aparte** (`toca --decode-helper`), sin entorno y sin fds heredados, con seccomp estricto: solo `read`/`write`/memoria
  sin `PROT_EXEC`/salida —abrir un archivo, red, `exec` o `fork` mata el proceso al instante—, además de límites de
  memoria (512 MB) y CPU (20 s). La app comprueba las dimensiones y el tamaño de la respuesta y recrea el helper si muere
  (hasta 3 veces por minuto). Caché en `~/.cache/toca/media/` (0700, LRU, `media_cache_mb`)
- **vídeo de la llamada** (pantallas transmitidas): VP8 decodificado con libvpx en un proceso propio por transmisión
  (`toca --video-helper`), con el mismo seccomp de las imágenes, 1 hilo, 768 MB de memoria y fotogramas de hasta 4 MB /
  3840×2160. La app valida cada respuesta y recrea el helper si muere
- respuestas y mensajes tienen tamaño máximo (8 MB REST, 16 MB WebSocket); el JSON se analiza con tipos estrictos e
  ignorando campos desconocidos
- la importación de temas es estricta: solo claves conocidas, colores validados, glifos sin control/bidi, números con
  límites, archivo de hasta 256 KB; y el archivo importado siempre se reescribe saneado, nunca se copia en crudo
- sin plugins ni ejecución de código de terceros
- todo lo que toca guarda queda en directorios `0700` / archivos `0600`, escritos de forma atómica

## Compilar

Dependencias: Zig **0.17.x**, SDL2, FreeType, fontconfig, Opus, libdatachannel **0.25+**, libwebp, libpng, libjpeg-turbo, libvpx,
libX11, libXext, D-Bus y PipeWire (y una fuente monoespaciada; para emoji en color, Noto Color Emoji).

### Gentoo

```sh
emerge -av media-libs/libsdl2 media-libs/freetype media-libs/fontconfig \
           media-libs/opus media-libs/libwebp media-libs/libpng \
           media-libs/libjpeg-turbo media-libs/libvpx x11-libs/libX11 \
           x11-libs/libXext sys-apps/dbus media-video/pipewire media-fonts/noto-emoji
# opcional, para pegar imágenes: gui-apps/wl-clipboard (Wayland) o x11-misc/xclip (X11)
# Zig 0.17: tarball en https://ziglang.org/download/
# libdatachannel no está en ::gentoo: compila la 0.25 e instálala en /opt/libdatachannel
# (https://github.com/paullouisageneau/libdatachannel)
zig build -Drelease=true -Dlibdatachannel-prefix=/opt/libdatachannel --prefix ~/.local
~/.local/bin/toca --install-desktop   # una vez: entrada en el menú de aplicaciones
toca
```

`--prefix ~/.local` instala el binario en `~/.local/bin` y el icono. `--install-desktop` guarda
`~/.local/share/applications/toca.desktop` con la ruta completa del binario (el menú del gestor de ventanas no suele tener
`~/.local/bin` en el `PATH`; solo hay que repetirlo si el binario cambia de sitio). Abierto desde un terminal, toca
**suelta el terminal** (el prompt vuelve al momento y cerrar el terminal no cierra la ventana); el log va a
`~/.local/share/toca/toca.log`. `toca --foreground` (o `-f`) sigue atado al terminal, con el log en stderr.

Hay un ebuild live en `packaging/gentoo/net-im/toca/` (usa `ZIG=/ruta/zig` si Zig no está en el PATH).

### Otras distribuciones

Probado en contenedores limpios (compilación, pruebas unitarias y decodificación aislada) en Debian 13, Ubuntu
24.04 y 26.04, Fedora 45, Arch y openSUSE Tumbleweed, en x86_64. La ventana no se probó en estas distribuciones.

**1. Paquetes**

Debian y Ubuntu:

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

openSUSE Tumbleweed (ya tiene libdatachannel 0.25: salta el paso 3):

```sh
sudo zypper install git curl xz pkgconf-pkg-config glibc-devel libdatachannel-devel \
  SDL2-devel freetype2-devel fontconfig-devel libopus-devel libwebp-devel libpng16-devel \
  libjpeg8-devel libvpx-devel libX11-devel libXext-devel dbus-1-devel pipewire-devel \
  xdg-utils dejavu-fonts google-noto-coloremoji-fonts
```

Opcional, para pegar imágenes: `wl-clipboard` (Wayland) o `xclip` (X11), con ese nombre en todas.

**2. Zig 0.17.1**, el tarball oficial (el paquete `zig` de Arch es de la misma versión):

```sh
curl -LO https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz
echo "3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a  zig-x86_64-linux-0.17.1.tar.xz" | sha256sum -c
tar xf zig-x86_64-linux-0.17.1.tar.xz
export PATH="$PWD/zig-x86_64-linux-0.17.1:$PATH"
```

**3. libdatachannel 0.25.** Debian y Ubuntu no tienen el paquete, y los de Fedora y Arch son demasiado antiguos
para el vídeo:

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
~/.local/bin/toca --install-desktop   # una vez: entrada en el menú de aplicaciones
~/.local/bin/toca
```

En openSUSE, quita `-Dlibdatachannel-prefix=…`. Compartir la pantalla en Wayland también necesita
`xdg-desktop-portal` con el backend de tu entorno (GNOME, KDE, wlroots…), que los escritorios completos ya traen.
Fuera de x86_64 toca no muestra imágenes ni vídeos: el aislamiento de los decodificadores solo existe para esa
arquitectura.

### Opciones de compilación

| opción | efecto |
|---|---|
| `-Drelease=true` | ReleaseSafe (recomendado) |
| `-Dlean-alloc=true` | usa el malloc de la libc: menos RAM, menos comprobaciones |
| `-Dstrip=false` | mantiene los símbolos (para que portage haga el strip) |
| `-Dlibdatachannel-prefix=DIR` | dónde está libdatachannel, si no es la del sistema |

### Windows

No hay versión nativa para Windows. El camino es WSL 2, que ejecuta programas gráficos de Linux (**aún sin probar
con toca**). En PowerShell, `wsl --install -d Ubuntu-24.04`; después, dentro de Ubuntu, los pasos de Debian/Ubuntu
de arriba. No esperes que funcionen ahí la cámara, la transmisión de pantalla ni las notificaciones, que dependen
de servicios que WSL no trae.

## Usar

En la primera ejecución aparece el inicio de sesión. La instancia por defecto es `https://stoat.chat/api` (cambia el campo
"Instancia" para un Stoat self-hosted).

### Idioma

Portugués, inglés o español, en `F4` → Idioma (se aplica al momento). En "automático" sigue al sistema (`LC_ALL`,
`LC_MESSAGES`, `LANG`); lo que no sea portugués ni español queda en inglés. Los comandos de barra aceptan el nombre en los
tres idiomas (`/buscar`, `/search`), y la búsqueda de emoji también.

### Varias cuentas

`Alt+A` (o un clic en tu nombre en la barra de estado) abre la lista de cuentas. Hasta 4 cuentas siguen conectadas a la vez;
la ventana muestra una cada vez:

- `Enter` cambia de cuenta en esta ventana (el borrador, el canal abierto y la posición de cada cuenta se guardan). Cambiar
  sale de la llamada, que es de la cuenta anterior.
- `j` abre la cuenta elegida **en otra ventana** (`toca --cuenta N`): el gestor de ventanas pone las dos lado a lado, cada
  una con su cuenta.
- `a` añade una cuenta (puede ser de otra instancia); `Esc` en el inicio de sesión cancela.
- `x` quita una cuenta extra (cierra su sesión y borra la guardada).

Las menciones y los no leídos de las otras cuentas aparecen en la barra de estado (`⇄ alguien @2`), y una mención en ellas
también hace parpadear la ventana. El título de la ventana dice qué cuenta hay en ella.

| atajo | acción |
|---|---|
| `Ctrl+K` | ir a canal/MD/servidor (búsqueda difusa) |
| `Ctrl+P` | paleta de comandos (estado, densidad, cerrar sesión…) |
| `Alt+A` | cuentas: cambiar, añadir, abrir en otra ventana |
| `F2` / `Ctrl+T` | editor de temas |
| `F1` / `?` | todos los atajos (`↑↓` desplaza si no caben) |
| `Alt+↑/↓`, `J`/`K` | canal anterior/siguiente |
| `Alt+Shift+↑/↓`, `[`/`]`, `Alt+1…9` | servidor anterior/siguiente, n-ésimo (en el orden de la columna, contando los de dentro de las carpetas) |
| `Alt+0..9` | MD / servidor N |
| `Tab` / `Esc` | alterna INSERT (escribir) y NORMAL (navegar) |
| `Enter` / `Shift+Enter` | enviar / nueva línea |
| `@nombre` `%rol` `#canal` `:emoji:` | lista para completar (`↑↓`, `Tab`/`Enter` elige, `Esc` cierra) |
| `↑` con el campo vacío | editar tu último mensaje |
| NORMAL: `j k g G` | mover la selección |
| NORMAL: `r e d + y o` | responder, editar, borrar, reaccionar, copiar, abrir enlaces/adjuntos |
| `Alt+E` / `/emoji` / botón 🙂 en el campo | elegir un emoji para el mensaje (`Shift+Enter` lo pone y sigue eligiendo) |
| selector de emoji | escribir busca; `↑↓←→` mueve, `Tab`/`Shift+Tab` cambia de sección (o clic en el icono), `PgUp/PgDn`, `Enter`/clic elige, `Esc` cierra |
| clic en una reacción | pone o quita la tuya; el `+` del final abre el selector |
| `/` en el campo | lista de comandos con descripción y atajo: `Enter` ejecuta, `Tab` completa (para los que reciben argumento, p. ej. `/buscar texto`) |
| clic derecho en el mensaje / NORMAL: `m` | menú del mensaje con el atajo de cada acción |
| barra de estado, a la derecha | el único sitio de los atajos generales, todos con clic: interruptores `▣ servidores` `▣ canales` `▣ miembros` (pliegan/muestran cada panel), `^K ir a`, `^P menú` (todos los comandos, con el atajo de cada uno) y `F1 ayuda` |
| `Ctrl+F` / `/buscar texto` | buscar en el canal (Enter en el resultado va al mensaje) |
| `/de @miembro [texto]` / clic derecho en el miembro → "Mensajes en el servidor" | mensajes de un miembro en todos los canales del servidor, con texto opcional; el servidor no filtra por autor, así que toca recorre los canales (hasta los 1000 más recientes de cada uno; con texto, usa la búsqueda del canal) y muestra el progreso; Enter abre el canal en el mensaje |
| `/cuenta` | mi cuenta: nombre visible, bio, avatar, estado; sesiones (renombrar, cerrar una o todas las demás; pide la contraseña) |
| pie de las ventanas (ajustes, servidor, bots, amigos, cuenta, moderación…) | cada acción es un botón con la tecla y lo que hace: **hacer clic en el botón es lo mismo que pulsar la tecla**. Los botones se reparten en varias líneas cuando la ventana es estrecha (no se corta nada), solo aparecen los que puedes usar, y la rueda del ratón se mueve por la lista. Las pestañas y las flechas `◂ ▸` también tienen clic; doble clic en una línea equivale a Enter |
| `/menu-servidor`, `/miembro @nombre`, `/menu-carpeta` | con el teclado, los menús del clic derecho (icono del servidor, miembro, carpeta) |
| `/bots` | mis bots (los que creé): `n` crea; Enter abre la ficha —nombre de usuario, nombre visible, bio, avatar, público/privado, URL de interacciones—; token oculto (`c` copia, `r` muestra/oculta, "Generar token nuevo" pide Enter dos veces); `l` copia el enlace de invitación, `i` el ID, `a` lo añade a un servidor que puedo gestionar o a un grupo, `x` lo borra (pide la contraseña de la cuenta, o el código 2FA) |
| `/amigos` | amigos, solicitudes y bloqueados: Enter MD/acepta, `x` deshace/rechaza/desbloquea, `b` bloquea, `n` solicitud (nombre#1234), Espacio + `g` crea un grupo |
| `/fijados` | mensajes fijados del canal; NORMAL: `P` fija/desfija (con permiso) |
| clic en la imagen / NORMAL: `v` | ver la imagen grande: `←`/`→` (o rueda del ratón, clic en las mitades) pasan por las imágenes del canal, `o`/`Enter` abre el original en el navegador, `Esc` cierra |
| NORMAL: `s`, `u` | mostrar/ocultar spoiler, ir al mensaje respondido (busca en el historial) |
| `Ctrl+O` o `/adjuntar ruta` | adjuntar archivo (`Tab` completa la ruta); `Enter` lo envía con el texto del campo |
| arrastrar un archivo a la ventana | adjuntar archivo |
| `Retroceso` con el campo vacío | quitar el último adjunto (hasta 5 por mensaje) |
| arrastrar el ratón sobre los mensajes | seleccionar y copiar texto (`Ctrl+C`/`y` copian de nuevo) |
| `Ctrl+V` | pegar: una imagen o un archivo copiado se adjunta; si no, texto |
| `Ctrl+Shift+V` | pegar solo el texto |
| `Alt+J`, `Alt+L` | entrar en la llamada del canal de voz abierto, salir de la voz |
| `Ctrl+M`/`Alt+M`, `Alt+D` | silenciar, ensordecer |
| `F3` / `/audio` | ajustes de audio (dispositivos, ganancia, pulsar para hablar) |
| `F4` / `/ajustes` | ajustes: idioma, notificaciones, escribiendo, hora, avatares, densidad, imágenes, ventana |
| pantalla de la llamada: `←→↑↓` `Enter` `+` `-` `0` `Esc` | elegir, menú, volumen, silenciar, volver al chat |
| pantalla de la llamada: `M` / doble clic, `F`, `X` | maximizar la tarjeta elegida, foco solo en ella, volver a la cuadrícula |
| `Alt+C` | enciende/apaga la cámara (en la llamada) |
| pantalla de la llamada transmitiendo: `P` | enciende/apaga la vista previa de lo que transmites, en tus tarjetas (se guarda en `config.json`) |
| clic derecho en un participante o miembro | menú (volumen, silenciar, perfil, mensaje, mencionar, copiar ID; aislar/expulsar/banear con permiso) |
| `Alt+S` / `Alt+H` / `Alt+B` | plegar/mostrar servidores / canales / miembros (se guarda en el tema) |
| `Alt+Z` | solo el chat: pliega todos los paneles; otra vez, devuelve los de antes |
| `AltGr` (Alt derecho) | es de la distribución del teclado (`AltGr+,` = ç en us-intl); los atajos `Alt+…` usan el Alt **izquierdo** |
| ratón | clic en servidores/canales/mensajes, la rueda desplaza, doble clic responde |

Archivos:

```
~/.config/toca/config.json     idioma, instancia, ca_file, renderer, voz…
~/.config/toca/theme.json      tema activo
~/.config/toca/themes/*.json   tus presets
~/.local/share/toca/session.json   sesión (0600)
~/.local/share/toca/contas/N/      otras cuentas: session.json + conta.json (instancia, último canal)
~/.cache/toca/media/           caché de previews de imagen (0700, LRU)
```

`config.json` (todas las claves son opcionales; las más comunes también se cambian en la pantalla `F4`, que escribe aquí):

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

`language`: `"auto"`, `"pt"`, `"en"` o `"es"`.

`cedilha`: la tecla muerta `'` + `c` escribe "ç" (fuera de un locale `pt_*` X daría "ć"); `false` lo deja como diga el
sistema.

`notifications`: notificaciones del sistema (D-Bus, `org.freedesktop.Notifications`). Por defecto, en servidores solo
menciones y en MD/grupos todas; nada del canal abierto con la ventana en foco, de tus mensajes, de bloqueados ni de las
notas; en **Ocupado** nada y en **Concentrado** solo menciones. El nivel (todas, solo menciones, nada, predeterminado) y el
silencio (15 min, 1 h, 3 h, 8 h, 24 h o hasta reactivar) están en el menú del servidor (clic derecho → Notificaciones…), en el
clic derecho del canal o en la paleta (`Ctrl+P` → Notificaciones…). Quedan en los ajustes de tu cuenta, así que valen en todos
los sitios donde la usas. Un canal o servidor silenciado aparece atenuado y sin contador. `notify_sound` pide el sonido de
mensaje al servidor de notificaciones (pista `sound-name`; lo reproduce él, según el tema de sonidos del sistema). Hacer clic en
la notificación abre el canal (y cambia de cuenta, si es de otra).

`recent_emojis`: los últimos 36 emojis usados (sección "recientes" del selector), guardados al salir. Quedan solo en este
ordenador.

`media`: `"on"` muestra imágenes, `"click"` muestra avatares/iconos/emojis pero deja los adjuntos ocultos hasta que haces clic o
seleccionas el mensaje y pulsas `v` (que también abre la imagen grande), `"off"` no descarga nada. `media_cache_mb` es el tope de
la caché de previews (`~/.cache/toca/media/`).

Voz: `mic_gain`/`out_volume` en % (0–200); `mic_device`/`out_device` por el nombre que lista SDL (`null` = predeterminado del
sistema; si el dispositivo desaparece, vuelve al predeterminado); `mic_mode` `"open"` (siempre abierto, `M` silencia) o `"ptt"`
(pulsar para hablar, manteniendo `ptt_key`: nombre de tecla de SDL, como `"Right Ctrl"` o `"F12"`); `user_volumes` guarda el
volumen local de cada usuario (id → %). Pulsar para hablar solo funciona con la ventana de toca en foco: SDL no ve las teclas de
otras ventanas (un atajo global en Wayland exigiría el portal GlobalShortcuts).

`renderer: "software"` (por defecto) no carga OpenGL: para una cuadrícula de texto es rápido y ahorra ~100 MB. Usa `"gpu"` si
prefieres aceleración.

`video: "auto"` (por defecto) elige el controlador según la sesión: Wayland nativo cuando hay `WAYLAND_DISPLAY`, X11 en los demás
casos. Usa `"x11"` para forzar XWayland o `"wayland"` para forzar Wayland; la variable `SDL_VIDEODRIVER` gana a los dos. En
Wayland, SDL2 solo muestra el fotograma hecho por software a través de una textura GL, así que ahí `"software"` también carga la
pila OpenGL. Con XWayland, un archivo arrastrado puede llegar sin su ruta; en Wayland nativo funciona.

## Pruebas

```sh
zig build test                          # unitarias (temas, JSON, store, markdown, ws, protobuf…)
python3 tests/mock_server.py &          # Stoat falso (REST + Bonfire) en :14702
tests/run_ui.sh                         # abre toca contra el servidor falso (en un HOME temporal)
zig build voice-probe && ./zig-out/bin/rtc-loopback   # WebRTC local: Opus por DTLS-SRTP
./zig-out/bin/rtc-loopback renegociar                 # ídem, con el audio llegando en una renegociación
LK_URL=ws://127.0.0.1:7880 tests/voice_test.sh        # voz de extremo a extremo contra un LiveKit local (Docker)
PYTHONPATH=<protoc out> python3 tests/proto_check.py ./zig-out/bin/proto-check
toca --decode-file foto.jpg             # decodifica en el proceso aislado (comprueba el sandbox)
toca --media-check avatars <id>         # descarga un preview de Autumn + caché + decodificación
toca --discover-check                   # lee las tres pestañas de Discover de stt.gg (sin token)
toca --members-check [servidor]         # descarga la lista de miembros (por defecto: servidor del último canal) y la comprueba
toca --video-check                      # decodifica un vídeo VP8 de prueba en el proceso aislado y mide el tiempo
toca --screen-check                     # captura la pantalla (portal en Wayland, XShm en X11) y codifica 720p30 durante 5 s
```

### Un Stoat de verdad, en local (sin tocar stoat.chat)

Para probar de extremo a extremo (voz, transmisión, moderación, menú del servidor) con varias cuentas, se levanta el [Stoat
self-hosted](https://github.com/stoatchat/self-hosted) en Docker **solo en localhost** (toca acepta `http`/`ws` solo para
localhost):

- compose del self-hosted sin `web`/`pushd`/`gifbox`, puertos atados a `127.0.0.1` (Caddy en `:8880`, LiveKit `7881` y
  `50000-50100/udp`), `restart: on-failure` (no arranca solo al encender); `Revolt.toml` con hosts `http://localhost:8880/…` y
  `ws://localhost:8880/{ws,livekit}`; `livekit.yml` con `node_ip: 127.0.0.1`
- `python3 tests/stoat_local.py setup` crea las cuentas `dono` (propietario), `mod` (rol de moderación con
  expulsar/banear/aislar), `alvo` (objetivo) y `visita`, el servidor "Toca Local" (texto, voz, rol, invitación) y un servidor de
  `visita` (para probar "Salir"); cada cuenta tiene un HOME de prueba con la sesión iniciada:
  `HOME=~/stoat-local/toca/home-dono XDG_CONFIG_HOME= XDG_DATA_HOME= toca`
- `python3 tests/stoat_local.py readmitir alvo` desbanea la cuenta y la devuelve
- dos tocas en Xvfb distintos (`:99`, `:98`) con `SDL_AUDIODRIVER=dummy` pueden llamarse, transmitir y moderarse entre sí; `toca
  --voice-check "Sala de voz"` con el HOME de una cuenta usa un tono sintético (no abre el audio del PC)

## Probar la voz (sin servidor propio)

No hace falta un Stoat self-hosted: se puede probar en el stoat.chat normal:

1. **Diagnóstico automático.** Inicia sesión en toca una vez (la sesión se guarda) y ejecuta:

   ```sh
   toca --voice-check                 # lista los canales de voz de tus servidores
   toca --voice-check "Sala de voz"   # entra y comprueba cada paso
   toca --voice-check "Sala de voz" --mic   # ídem, con tu micrófono de verdad
   toca --voice-check "Sala de voz" --watch # espera a que alguien transmita la pantalla y la ve ~15 s
   ```

   Comprueba: token de voz de Stoat → señalización LiveKit → conexión de medios (ICE + DTLS-SRTP) → micrófono publicado → **el
   servidor marcándote como "hablando"** (prueba de que tu audio llegó y se decodificó allí) → audio llegando de los demás. Sin
   `--mic` envía un tono de 440 Hz hasta 25 s, así que usa un canal vacío o avisa a quien esté en él.

   Al final imprime estadísticas (tramas Opus enviadas, paquetes RTP recibidos, tramas decodificables, pico del micrófono), si el
   servidor aceptó la extensión de nivel de audio y la calidad de la conexión que ve el servidor. Con la compilación debug (`zig
   build`) aparecen también los logs `debug(voz)` de cada paso de la señalización, nunca con el token.

2. **Recepción:** entra en el mismo canal en otro dispositivo, con otra cuenta, y habla: el diagnóstico muestra que llega audio de
   los demás participantes, y en el toca abierto el nombre de quien habla se ilumina en la lista de canales.

3. **En la ventana:** durante una llamada, la barra de estado muestra el medidor del micrófono (`mic ▅`) y `◉ te oyen` cuando el
   servidor detecta tu voz.

Sin ninguna cuenta, se puede usar un LiveKit local con Docker:

```sh
docker run --rm --network host livekit/livekit-server --dev   # claves devkey/secret
LK_URL=ws://127.0.0.1:7880 tests/voice_test.sh               # dos clientes, A → B
```

## Limitaciones conocidas

- el sonido de la pantalla transmitida aún no se envía (solo la imagen)
- la llamada es de una sola cuenta: cambiar de cuenta en la misma ventana sale de ella (en una segunda ventana, `j` en `Alt+A`,
  cada cuenta puede estar en una llamada)
- los GIF y las imágenes animadas no se muestran (Autumn solo hace un preview estático de avatares/iconos; lo demás sería descargar
  el original): `o` los abre en el navegador
- gestión de servidor sin canales de mensajes del sistema ni icono de rol/canal; renombrar/borrar un webhook solo funciona en
  instancias con webhooks activados
- el CSS personalizado de los temas importados se ignora (no hay CSS en una cuadrícula)
- el log (`toca.log`) y los comentarios del código están solo en portugués

## Licencia

[WTFPL 2](LICENSE): haz lo que quieras.
