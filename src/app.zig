//! Estado da aplicação, loop principal, aplicação de eventos e teclado/mouse.
const std = @import("std");
const i18n = @import("i18n.zig");
const Io = std.Io;
const c = @import("c");

const theme_mod = @import("theme/theme.zig");
const Library = @import("theme/library.zig").Library;
const presets = @import("theme/presets.zig");
const Color = @import("theme/color.zig").Color;
const paths_mod = @import("util/paths.zig");
const clipboard = @import("clipboard.zig");
const Queue = @import("util/queue.zig").Queue;
const sys = @import("util/sys.zig");
const crash = @import("util/crash.zig");
const config = @import("config.zig");
const model = @import("net/model.zig");
const deep = @import("util/deep.zig");
const demovideo = @import("ui/demovideo.zig");
const moderation = @import("ui/moderation.zig");
const VoiceVideoKind = @import("voice/session.zig").VideoKind;
const fake_camera = @import("capture/fake.zig");
const servermenu = @import("ui/servermenu.zig");
const notifmenu = @import("ui/notifmenu.zig");
const msgmenu = @import("ui/msgmenu.zig");
const settings_view = @import("ui/settings_view.zig");
const search_view = @import("ui/search_view.zig");
const emoji = @import("ui/emoji.zig");
const emojipicker = @import("ui/emojipicker.zig");
const imageview = @import("ui/imageview.zig");
const textsel = @import("ui/textsel.zig");
const foldermenu = @import("ui/foldermenu.zig");
const server_search = @import("ui/server_search.zig");
const perms = @import("perms.zig");
const friends_view = @import("ui/friends_view.zig");
const account_view = @import("ui/account_view.zig");
const bots_view = @import("ui/bots_view.zig");
const accounts = @import("accounts.zig");
const accounts_view = @import("ui/accounts_view.zig");
const serversettings = @import("ui/serversettings.zig");
/// "sid" da prévia da própria tela (não é trilha do LiveKit)
/// Trilha de vídeo assinada no SFU e o tamanho pedido (0..2).
const Watched = struct {
    sid_buf: [64]u8 = undefined,
    sid_len: u8 = 0,
    tier: u8 = 0,
    /// pedida neste frame (senão é desassinada depois do desenho)
    keep: bool = false,

    fn sid(w: *const Watched) []const u8 {
        return w.sid_buf[0..w.sid_len];
    }
};

/// Vídeo de um cartão da call, para a tela desenhar (ver `App.tileVideo`).
pub const TileVideo = struct {
    state: enum { none, off, need_join, unsupported, limit, loading, failed, ready } = .none,
    key: []const u8 = "",
    w: u16 = 0,
    h: u16 = 0,
    fps: u32 = 0,
};
const capture = @import("capture/capture.zig");
const ev = @import("events.zig");
const Store = @import("store.zig").Store;
const Worker = @import("worker.zig").Worker;
const worker_mod = @import("worker.zig");
const Bonfire = @import("net/bonfire.zig").Bonfire;
const Sink = @import("net/bonfire.zig").Sink;
const grid_mod = @import("ui/grid.zig");
const Font = @import("ui/font.zig").Font;
const video = @import("ui/video.zig");
const audio_settings = @import("ui/audio_settings.zig");
const callview = @import("ui/callview.zig");
const Renderer = @import("ui/render.zig").Renderer;
const Input = @import("ui/input.zig").Input;
const markdown = @import("ui/markdown.zig");
const views = @import("ui/views.zig");
const editor = @import("ui/editor.zig");
const voice = @import("voice/session.zig");
const media_mod = @import("ui/media.zig");
const width = @import("ui/width.zig");
const complete = @import("ui/complete.zig");
const notify = @import("notify.zig");
const commands = @import("commands.zig");
const notif_prefs = @import("notif_prefs.zig");
const discover = @import("net/discover.zig");

pub const Theme = theme_mod.Theme;
pub const Rect = grid_mod.Rect;

pub const Screen = enum { boot, login, main };
/// `voice_panel`: painel de chamada no topo do chat de um canal de voz.
pub const Focus = enum { servers, channels, messages, input, members, voice_panel };
pub const Mode = enum { normal, insert };

/// Tecla que um botão da interface "aperta" ao ser clicado: assim tudo que o
/// teclado faz o mouse também faz, pelo mesmo caminho de código.
pub const Press = union(enum) { code: c.SDL_Keycode, char: u8 };

pub const HitAction = union(enum) {
    /// botão de ação (views.drawActs): vale o mesmo que a tecla
    key: Press,
    /// aba das configurações do servidor
    server_tab: u8,
    server: ?usize,
    channel: []const u8,
    message: usize,
    input: void,
    /// botão do painel de voz: entra/sai da chamada do canal aberto
    voice_toggle: void,
    member: []const u8,
    list_item: usize,
    editor_tab: u8,
    login_field: u8,
    /// linha da tela de áudio
    audio_row: u8,
    /// cartão da tela da call (índice do participante)
    voice_tile: usize,
    /// participante (chip do painel, barra lateral): direito abre o menu
    participant: []const u8,
    /// botão da barra da call
    call_button: callview.Button,
    /// nome da conta na barra de status: abre o seletor de contas
    accounts: void,
    /// item do menu do participante
    menu_item: u8,
    /// item da lista do autocompletar
    completion: usize,
    /// linha da tela de configurações (F4)
    settings_row: u8,
    /// botão que roda um comando do registro (barra do chat, barra de status)
    command: commands.Command,
    /// botão que abre a paleta de comandos (Ctrl+P)
    open_palette: void,
    /// chave de painel na barra de status (recolhe/mostra)
    panel: App.Panel,
    /// botão "/ comandos": começa um / no campo (abre a lista)
    insert_slash: void,
    /// imagem inline: abre o visualizador (mensagem como msg_sel, n-ésima imagem)
    image: struct { msg: usize, n: u16 },
    /// pasta de servidores (índice em store.sidebar.folders): recolhe/expande
    folder: usize,
    /// "✕" de um anexo pendente acima do campo: tira esse anexo
    unstage: usize,
    // os textos dos três abaixo vivem no arena do frame: valem até o próximo
    // desenho, mesmo que um evento mude a mensagem antes do clique
    /// reação embaixo da mensagem (`msg` como msg_sel): põe/tira a minha
    reaction: struct { msg: usize, id: []const u8, e: []const u8 },
    /// "+" depois das reações: abre o seletor para esta mensagem
    react_add: struct { msg: usize, id: []const u8 },
    /// emoji na grade do seletor
    emoji: struct { idx: usize, e: []const u8 },
    /// ícone de uma seção do seletor
    emoji_section: usize,
};
pub const Hit = struct { rect: Rect, action: HitAction };

pub const OverlayKind = enum { none, switcher, palette, editor, confirm, prompt, links, help, profile, discover, audio, user_menu, moderate, server_menu, server_settings, accounts, notif_menu, settings, search, friends, account, bots, msg_menu, image_view, folder_menu, server_search, emoji_picker };

pub const ConfirmAction = union(enum) {
    open_url: []u8,
    delete_message: struct { channel: []u8, id: []u8 },
    logout: void,
    delete_preset: usize,
    join_invite: []u8,
    add_bot: struct { bot: []u8, server: []u8 },
    /// gravar a configuração da categoria aberta em todos os canais dela
    category_apply: void,
    /// tema do Discover (índice na lista da aba Temas)
    install_theme: usize,
    /// tirar uma conta extra deste toca (slot em accounts.zig)
    remove_account: u8,
};

/// Arquivo pronto para enviar, esperando confirmação (bytes já lidos).
pub const Staged = struct {
    name: []u8,
    data: []u8,
    channel: []u8,
    /// id da prévia local ("local-<id>" no Media)
    id: [16]u8,
    image: bool,

    pub fn idSlice(s: *const Staged) []const u8 {
        return std.mem.sliceTo(&s.id, 0);
    }
};

/// limite de upload (o Autumn do stoat.chat aceita 20 MB em anexos)
pub const max_upload = 20 * 1024 * 1024;
/// anexos por mensagem (limite do servidor)
pub const max_attachments = worker_mod.max_attachments;

pub const PromptAction = union(enum) {
    attach_file: void,
    invite_code: void,
    search: void,
    add_friend: void,
    group_name: void,
    display_name: void,
    bio: void,
    avatar_path: void,
    session_name: void,
    session_password: void,
    bot_field: bots_view.Field,
    /// senha/código para apagar um bot (mascarado, como session_password)
    bot_password: void,
    server_field: serversettings.Field,
    /// "/membro" sem argumento: de quem é o menu
    member_menu: void,
    /// senha/código para apagar o servidor ou passar a posse (mascarado)
    server_password: void,
    status_text: void,
    preset_save: void,
    preset_rename: void,
    export_toca: void,
    export_revite: void,
    import_file: void,
    glyph: theme_mod.Glyph,
    font_family: void,
    color_hex: editor.ColorRef,
    /// "Mover para pasta…" (servidor em fmenu) e renomear pasta
    folder_move: void,
    folder_rename: void,
    /// "/de" sem argumento: @membro [texto]
    server_search: void,
};

pub const Notice = struct { text: [200]u8 = undefined, len: usize = 0, err: bool = false, at: i64 = 0 };

pub const App = struct {
    gpa: std.mem.Allocator,
    io: Io,
    paths: paths_mod.Paths,
    env: *const std.process.Environ.Map,

    window: *c.SDL_Window,
    ren: *c.SDL_Renderer,
    /// imagens (previews do Autumn decodificados no processo isolado)
    media: media_mod.Media = undefined,
    font: Font,
    renderer: Renderer,
    grid: grid_mod.Grid,
    frame: std.heap.ArenaAllocator,
    hits: std.ArrayList(Hit) = .empty,
    /// seleção de texto com o mouse nas mensagens (ui/textsel.zig)
    tsel: textsel.State = .{},
    /// linhas de mensagem visíveis no último frame e a área do texto
    msg_rows: std.ArrayList(textsel.MsgRow) = .empty,
    msg_area: Rect = .{},
    /// cursor do mouse em "I" sobre o texto das mensagens
    cursor_ibeam: ?*c.SDL_Cursor = null,
    cursor_arrow: ?*c.SDL_Cursor = null,
    ibeam_on: bool = false,
    user_event: u32,

    theme: Theme,
    saved_theme: Theme,
    undo: std.ArrayList(Theme) = .empty,
    library: Library,
    cfg_arena: std.heap.ArenaAllocator,
    cfg: config.Config,

    store: Store,
    /// workers da conta na tela (moram na `accounts.Conta`)
    worker: *Worker,
    /// fila só para pedidos lentos (lista de membros: segundos em servidor
    /// grande), para não segurar histórico, envio etc. Cliente e token próprios.
    bulk: *Worker,
    bonfire: ?*Bonfire = null,
    events: Queue(*ev.Event),

    // conexão / sessão
    root_ws: ?[]u8 = null,
    autumn_url: ?[]u8 = null,
    /// nós de voz (nome + public_url, strings próprias); o worker escolhe o mais rápido
    voice_nodes: std.ArrayList(model.VoiceNode) = .empty,
    session: ?config.StoredSession = null,
    conn_state: ev.ConnState = .offline,
    conn_info: [96]u8 = undefined,
    conn_info_len: usize = 0,

    screen: Screen = .boot,
    running: bool = true,
    /// por que o laço terminou (vai para o log: separa "fechei" de crash)
    quit_reason: []const u8 = "",
    dirty: bool = true,
    focused_window: bool = true,

    // login
    login_fields: [4]Input,
    login_sel: u8 = 1,
    login_ticket: ?[]u8 = null,
    login_busy: bool = false,
    login_error: [200]u8 = undefined,
    login_error_len: usize = 0,

    // principal
    sel_server: ?usize = null, // null = DMs
    sel_channel: ?[]u8 = null,
    focus: Focus = .input,
    mode: Mode = .insert,
    input: Input,
    reply_to: ?[]u8 = null,
    reply_mention: bool = true,
    editing: ?[]u8 = null,
    /// mensagens com spoiler revelado (`s`), por id
    revealed: std.StringHashMapUnmanaged(void) = .empty,
    /// último lido do canal ao abrir (separador "novas mensagens")
    unread_mark: ?[]u8 = null,
    unread_mark_ch: ?[]u8 = null,
    /// pular para esta mensagem quando ela aparecer no histórico (resposta,
    /// busca, fixadas); `jump_pages` limita quantas páginas antigas puxar
    jump_to: ?[]u8 = null,
    jump_pages: u8 = 0,
    /// textos inseridos pelo autocompletar → formato do fio (por conta)
    comp_maps: std.ArrayList(complete.Mapping) = .empty,
    msg_sel: ?usize = null,
    /// participante escolhido no painel de voz (←→), para o volume local
    voice_sel: ?usize = null,
    /// menu de um participante (botão direito / Enter na tela da call)
    umenu: callview.Menu = .{},
    /// painéis que estavam à mostra antes do "só o chat" (Alt+Z)
    zen_saved: [3]bool = @splat(true),
    /// colunas da grade de cartões no último desenho (↑↓ pulam uma linha)
    call_cols: i32 = 1,
    /// canto do cartão escolhido no último desenho (âncora do menu pelo teclado)
    call_anchor: [2]i32 = .{ 0, 0 },
    /// tecla do push-to-talk segurada agora
    voice_ptt_held: bool = false,
    ptt_sym: c.SDL_Keycode = c.SDLK_RCTRL,
    asettings: audio_settings.State = .{},
    /// A seleção mudou pelo teclado: o próximo frame rola até ela. Só nesse
    /// caso — se fosse em todo frame, a roda do mouse nunca saía da mensagem.
    reveal_sel: bool = false,
    scroll: i32 = 0,
    max_scroll: i32 = 0,
    list_sel: usize = 0,
    member_scroll: i32 = 0,
    chan_scroll: i32 = 0,
    last_typing_sent: i64 = 0,
    typing_channel: ?[]u8 = null,
    last_ack: ?[]u8 = null,
    notice: Notice = .{},
    /// timestamp do último Alt+tecla: o TEXTINPUT gerado junto é ignorado
    swallow_ts: u32 = 0,
    blink_on: bool = true,
    last_blink: i64 = 0,
    nonce_counter: u64 = 0,
    members_requested: std.StringHashMapUnmanaged(void) = .empty,
    /// membros pedidos um a um ("server\x00user"); nunca repete o pedido
    members_wanted: std.StringHashMapUnmanaged(void) = .empty,
    members_inflight: u32 = 0,
    /// perfil aberto (overlay .profile)
    profile_user: ?[]u8 = null,
    profile_bio: ?[]u8 = null,
    profile_loading: bool = false,
    // ---- Discover: dados de cada aba ficam no próprio evento (arena dele)
    disc_tab: discover.Kind = .servers,
    disc_data: [3]?*ev.Event = .{ null, null, null },
    disc_loading: [3]bool = .{ false, false, false },
    disc_error: [3]?[]u8 = .{ null, null, null },
    disc_sel: usize = 0,
    /// servidor recém-entrado por convite: seleciona quando chegar
    pending_server: ?[]u8 = null,

    /// notificações do sistema (D-Bus, thread própria; da janela, não da conta)
    notifier: notify.Notifier = undefined,

    // autocompletar do campo (ui/complete.zig); recalculado por hash do campo
    comp_arena: std.heap.ArenaAllocator,
    comp_items: []complete.Item = &.{},
    comp_sel: usize = 0,
    comp_tok: ?complete.Token = null,
    comp_key: u64 = 0,
    /// início do token cuja lista o Esc fechou
    comp_dismissed: ?usize = null,

    // overlays
    overlay: OverlayKind = .none,
    overlay_input: Input,
    overlay_sel: usize = 0,
    /// seletor de emoji (overlay .emoji_picker) e o que `cfg.recent_emojis` aponta
    epick: emojipicker.State = .{},
    recent_emojis: [emojipicker.max_recent][]const u8 = undefined,
    confirm: ?ConfirmAction = null,
    /// anexos pendentes acima do campo (todos do mesmo canal)
    staged: std.ArrayList(Staged) = .empty,
    /// upload em andamento (para o progresso na barra de status)
    upload_nonce: [32]u8 = undefined,
    upload_nonce_len: usize = 0,
    upload_name: [64]u8 = undefined,
    upload_name_len: usize = 0,
    confirm_text: [512]u8 = undefined,
    confirm_len: usize = 0,
    prompt: ?PromptAction = null,
    prompt_title: [160]u8 = undefined,
    prompt_title_len: usize = 0,
    links: std.ArrayList([]u8) = .empty,
    ed: editor.State = .{},

    // voz
    voice: ?*voice.Session = null,
    voice_channel: ?[]u8 = null,
    voice_muted: bool = true,
    voice_deafened: bool = false,
    voice_connected: bool = false,
    /// último motivo de falha da voz (fica visível até a próxima tentativa)
    voice_error: ?[]u8 = null,
    voice_error_channel: ?[]u8 = null,
    voice_speaking: std.StringHashMapUnmanaged(void) = .empty,
    /// trilhas de vídeo de cada pessoa na call (identidade do LiveKit = id do usuário)
    voice_videos: std.StringHashMapUnmanaged([]model.VideoTrack) = .empty,
    /// trilhas assinadas agora (uma por cartão com vídeo na tela da call)
    watched: [voice.max_watch]Watched = @splat(.{}),
    /// prévias próprias pedidas no frame / ligadas (índice = VideoKind)
    preview_keep: [2]bool = @splat(false),
    preview_on: [2]bool = @splat(false),
    /// cartão maximizado na tela da call (len 0 = grade normal)
    call_max_buf: [32]u8 = undefined,
    call_max_len: u8 = 0,
    call_max_screen: bool = false,
    /// foco: só o cartão maximizado, na área toda
    call_focus: bool = false,
    /// diálogo de moderação / sair do servidor (ui/moderation.zig)
    moder: moderation.State = .{},
    /// menu do servidor e configurações (ui/servermenu.zig, ui/serversettings.zig)
    smenu: servermenu.Menu = .{},
    /// menu da pasta de servidores e alvo dos prompts de pasta
    fmenu: foldermenu.Menu = .{},
    nmenu: notifmenu.Menu = .{},
    mmenu: msgmenu.Menu = .{},
    settings: settings_view.State = .{},
    search: search_view.State = .{},
    /// visualizador de imagem (overlay .image_view)
    viewer: imageview.State = .{},
    /// busca das mensagens de um membro no servidor (overlay .server_search)
    ssearch: server_search.State = .{},
    friends: friends_view.State = .{},
    account: account_view.State = .{},
    bots: bots_view.State = .{},
    /// endereço do cliente web da instância e limite de bots (GET /)
    app_url: ?[]u8 = null,
    bot_limit: u32 = 0,
    sset: serversettings.State = .{},
    /// abrindo a captura da tela (portal esperando a pessoa escolher)
    screen_thread: ?std.Thread = null,
    screen_cancel: std.atomic.Value(bool) = .init(false),
    /// só no debug (TOCA_DEMO_VIDEO=1): transmissão falsa para testar a tela
    demos: [demovideo.sids.len]?*demovideo.Demo = @splat(null),
    demo_keep: [demovideo.sids.len]bool = @splat(false),
    /// contas abertas (accounts.zig); `cur` é a da tela
    contas: [accounts.max]?*accounts.Conta = @splat(null),
    cur: *accounts.Conta = undefined,
    /// a anterior (volta para ela ao desistir de adicionar uma conta)
    prev: ?*accounts.Conta = null,
    /// aplicando evento de uma conta que não está na tela (accounts.zig)
    bg: bool = false,
    /// seletor de contas: linha escolhida
    acc_sel: u8 = 0,

    pub fn sink(self: *App) Sink {
        return .{ .ctx = self, .postFn = postEvent };
    }

    fn postEvent(ctx: *anyopaque, e: *ev.Event) void {
        const self: *App = @ptrCast(@alignCast(ctx));
        self.events.push(e) catch {
            e.destroy(self.gpa);
            return;
        };
        var sdl_ev: c.SDL_Event = std.mem.zeroes(c.SDL_Event);
        sdl_ev.type = self.user_event;
        _ = c.SDL_PushEvent(&sdl_ev);
    }

    // ================================================================ init

    pub fn create(gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map, p: paths_mod.Paths) !*App {
        // a config precisa ser lida antes do SDL_Init (escolha do renderizador)
        var loaded = config.load(gpa, io, &p);
        // o arena da config passa para o App em `self.* = …`; antes disso, um
        // erro (ex.: sem renderer) precisa liberá-lo
        var cfg_owned = true;
        errdefer if (cfg_owned) loaded.arena.deinit();
        const use_gpu = std.mem.eql(u8, loaded.cfg.renderer, "gpu");
        if (video.pick(loaded.cfg.video, env.get("SDL_VIDEODRIVER"), env.get("WAYLAND_DISPLAY"))) |hint|
            _ = c.SDL_SetHint(c.SDL_HINT_VIDEODRIVER, hint.ptr);
        // SIGINT/SIGTERM ficam com util/crash.zig (o SDL os viraria SDL_QUIT
        // e o log não saberia dizer por que o toca fechou)
        _ = c.SDL_SetHint(c.SDL_HINT_NO_SIGNAL_HANDLERS, "1");
        if (c.SDL_Init(c.SDL_INIT_VIDEO | c.SDL_INIT_EVENTS) != 0) {
            std.log.err("SDL_Init: {s}", .{c.SDL_GetError()});
            return error.SdlInit;
        }
        // Software sem a pilha GL só existe onde o driver tem framebuffer
        // próprio (X11). No Wayland do SDL2 o quadro feito em software só chega
        // à tela por uma textura acelerada; com a dica em "0" não há renderer.
        // O SDL lê a dica uma vez, no primeiro renderer: decidir aqui.
        const driver: []const u8 = if (c.SDL_GetCurrentVideoDriver()) |d| std.mem.span(d) else "?";
        const on_wayland = std.mem.eql(u8, driver, "wayland");
        std.log.info("vídeo: {s}, renderer {s}", .{ driver, loaded.cfg.renderer });
        if (!use_gpu and !on_wayland) _ = c.SDL_SetHint(c.SDL_HINT_FRAMEBUFFER_ACCELERATION, "0");
        _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_X11_NET_WM_BYPASS_COMPOSITOR, "0");
        _ = c.SDL_SetHint(c.SDL_HINT_IME_SHOW_UI, "1");
        _ = c.SDL_SetHint(c.SDL_HINT_RENDER_SCALE_QUALITY, "0");

        const self = try gpa.create(App);
        errdefer gpa.destroy(self);
        const th = config.loadTheme(gpa, io, &p);

        const window = c.SDL_CreateWindow("toca", c.SDL_WINDOWPOS_UNDEFINED, c.SDL_WINDOWPOS_UNDEFINED, 1280, 800, c.SDL_WINDOW_RESIZABLE | c.SDL_WINDOW_ALLOW_HIGHDPI) orelse {
            std.log.err("SDL_CreateWindow: {s}", .{c.SDL_GetError()});
            return error.SdlWindow;
        };
        errdefer c.SDL_DestroyWindow(window);
        c.SDL_SetWindowMinimumSize(window, 480, 320);
        setWindowIcon(window);
        // Renderização por software é o padrão: para uma grade de texto é rápida
        // o bastante e evita carregar a pilha OpenGL inteira (~100 MB de RAM).
        const ren = (if (use_gpu) c.SDL_CreateRenderer(window, -1, c.SDL_RENDERER_ACCELERATED | c.SDL_RENDERER_PRESENTVSYNC) else null) orelse
            c.SDL_CreateRenderer(window, -1, c.SDL_RENDERER_SOFTWARE) orelse {
            std.log.err("SDL_CreateRenderer: {s}", .{c.SDL_GetError()});
            return error.SdlRenderer;
        };

        const user_event = c.SDL_RegisterEvents(1);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .paths = p,
            .env = env,
            .window = window,
            .ren = ren,
            .font = undefined,
            .renderer = undefined,
            .grid = .init(gpa),
            .frame = .init(gpa),
            .user_event = user_event,
            .theme = th,
            .saved_theme = th,
            .library = .init(gpa, io, p.themes),
            .cfg_arena = loaded.arena,
            .cfg = loaded.cfg,
            .store = .init(gpa),
            .worker = undefined,
            .bulk = undefined,
            .cur = undefined,
            .events = .init(gpa, io),
            .login_fields = .{ .init(gpa), .init(gpa), .init(gpa), .init(gpa) },
            .input = .init(gpa),
            .overlay_input = .init(gpa),
            .comp_arena = .init(gpa),
        };
        _ = &loaded;
        cfg_owned = false;
        self.ptt_sym = keyFromName(self.cfg.ptt_key);
        self.login_fields[2].mask = true;
        self.login_fields[0].set(self.cfg.instance);
        if (self.cfg.email) |e| self.login_fields[1].set(e);
        self.input.max_bytes = 2000 * 4;
        self.library.reload() catch {};
        try self.loadFont();
        self.renderer = .{ .ren = ren, .font = &self.font };
        self.media = .init(gpa, io, ren, media_mod.Mode.parse(self.cfg.media), p.media, self.cfg.media_cache_mb);
        self.media.ca_file = self.cfg.ca_file;
        self.applyOpacity();

        // conta principal: o estado novo do App já é o dela; o `saved` dela
        // fica como o "vazio" que circula nas trocas (accounts.exchange)
        const main_acc = try accounts.create(self, 0, self.cfg.instance);
        self.contas[0] = main_acc;
        self.cur = main_acc;
        self.worker = &main_acc.worker;
        self.bulk = &main_acc.bulk;
        self.session = config.loadSession(gpa, io, main_acc.dir);
        self.submitSimple(.{ .root_config = {} });
        accounts.loadExtras(self);
        self.notifier.init(gpa, io, self.sink());
        if (self.cfg.notifications) self.notifier.start();
        c.SDL_StartTextInput();
        return self;
    }

    pub fn destroy(self: *App) void {
        const g = self.gpa;
        self.sset.deinit();
        self.leaveVoice();
        if (self.screen_thread) |t| t.join(); // leaveVoice já pediu para desistir
        self.screen_thread = null;
        self.saveState();
        // para todas as contas (Bonfire, workers) e libera os stores
        accounts.destroyAll(self);
        self.notifier.deinit();
        self.dropStaged();
        self.staged.deinit(g);
        self.media.deinit(); // antes do renderer: destrói texturas
        while (self.events.tryPop()) |e| e.destroy(g);
        self.events.deinit();
        self.library.deinit();
        self.undo.deinit(g);
        self.font.deinit();
        self.grid.deinit();
        self.frame.deinit();
        self.hits.deinit(g);
        self.msg_rows.deinit(g);
        if (self.cursor_ibeam) |cu| c.SDL_FreeCursor(cu);
        if (self.cursor_arrow) |cu| c.SDL_FreeCursor(cu);
        self.overlay_input.deinit();
        self.comp_arena.deinit();
        search_view.free(self);
        server_search.free(self);
        account_view.free(self);
        bots_view.free(self);
        if (self.app_url) |x| self.gpa.free(x);
        var rit = self.revealed.keyIterator();
        while (rit.next()) |k| g.free(k.*);
        self.revealed.deinit(g);
        inline for (.{ "unread_mark", "unread_mark_ch", "jump_to" }) |f| if (@field(self, f)) |x| g.free(x);
        self.clearLinks();
        self.links.deinit(g);
        // o estado por conta já foi liberado em accounts.destroyAll; o que
        // ficou no App é o "vazio" (não tem nada alocado)
        inline for (.{ "voice_channel", "voice_error", "voice_error_channel" }) |f| {
            if (@field(self, f)) |x| g.free(x);
        }
        for (&self.disc_data) |*d| if (d.*) |e| {
            e.destroy(g);
            d.* = null;
        };
        for (&self.disc_error) |*d| if (d.*) |x| {
            g.free(x);
            d.* = null;
        };
        self.clearSpeaking();
        self.voice_speaking.deinit(g);
        self.voice_videos.deinit(g); // esvaziado em leaveVoice
        self.freeConfirm();
        self.epick.deinit();
        self.cfg_arena.deinit();
        c.SDL_DestroyRenderer(self.ren);
        c.SDL_DestroyWindow(self.window);
        c.SDL_Quit();
        g.destroy(self);
    }

    fn saveState(self: *App) void {
        config.saveTheme(self.gpa, self.io, &self.paths, &self.theme) catch |e| std.log.warn("salvar tema: {s}", .{@errorName(e)});
        const a = self.cfg_arena.allocator();
        // último canal de cada conta: a principal no config.json, as outras no conta.json
        for (self.contas) |maybe| if (maybe) |ct| {
            const sel = if (ct == self.cur) self.sel_channel else ct.saved.sel_channel;
            const ch = sel orelse continue;
            if (ct.slot == 0) {
                self.cfg.last_channel = a.dupe(u8, ch) catch null;
            } else {
                if (ct.last_channel) |x| self.gpa.free(x);
                ct.last_channel = self.gpa.dupe(u8, ch) catch null;
                accounts.saveArquivo(self, ct);
            }
        };
        config.save(self.gpa, self.io, &self.paths, self.cfg) catch |e| std.log.warn("salvar config: {s}", .{@errorName(e)});
    }

    pub fn loadFont(self: *App) !void {
        var ww: c_int = 0;
        var wh: c_int = 0;
        var ow: c_int = 0;
        var oh: c_int = 0;
        c.SDL_GetWindowSize(self.window, &ww, &wh);
        _ = c.SDL_GetRendererOutputSize(self.ren, &ow, &oh);
        const scale: f32 = if (ww > 0) @as(f32, @floatFromInt(ow)) / @as(f32, @floatFromInt(ww)) else 1;
        const px: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(self.theme.font.size)) * scale));
        self.font = Font.init(self.gpa, self.ren, self.theme.font.family.slice(), px, self.theme.font.line_height) catch |err| blk: {
            std.log.warn("fonte '{s}' falhou ({s}); usando monospace", .{ self.theme.font.family.slice(), @errorName(err) });
            break :blk try Font.init(self.gpa, self.ren, "monospace", px, self.theme.font.line_height);
        };
    }

    pub fn reloadFont(self: *App) void {
        self.font.deinit();
        self.loadFont() catch @panic("nenhuma fonte monoespaçada disponível");
        self.renderer.font = &self.font;
        self.dirty = true;
    }

    pub fn applyOpacity(self: *App) void {
        _ = c.SDL_SetWindowOpacity(self.window, @as(f32, @floatFromInt(self.theme.layout.opacity)) / 100.0);
    }

    // ================================================================ loop

    pub fn run(self: *App) void {
        var e: c.SDL_Event = undefined;
        while (self.running) {
            // em chamada, redesenha mais vezes para o medidor do microfone
            // call aberta ou tela de áudio: medidores precisam de redesenho contínuo
            const live = self.voice != null or self.overlay == .audio;
            const timeout: c_int = if (live) 120 else if (self.theme.layout.cursor_blink and self.screen != .boot) 530 else 1000;
            if (c.SDL_WaitEventTimeout(&e, timeout) != 0) {
                self.handleSdl(&e);
                while (c.SDL_PollEvent(&e) != 0) self.handleSdl(&e);
            }
            if (crash.quitSignalName()) |why| {
                self.running = false;
                self.quit_reason = why;
                break;
            }
            while (self.events.tryPop()) |ne| {
                // alguns eventos (dados do Discover) ficam com o app
                if (!self.applyEvent(ne)) ne.destroy(self.gpa);
                self.dirty = true;
            }
            const t = sys.monoMs();
            if (self.theme.layout.cursor_blink and t - self.last_blink >= 530) {
                self.blink_on = !self.blink_on;
                self.last_blink = t;
                self.dirty = true;
            }
            if (live) self.dirty = true;
            // expiração de "digitando…"
            if (self.screen == .main and @mod(t, 1000) < 600) self.dirty = true;
            if (self.dirty) {
                self.render();
                self.dirty = false;
            }
        }
        std.log.info("saindo: {s}", .{if (self.quit_reason.len > 0) self.quit_reason else "?"});
    }

    fn render(self: *App) void {
        _ = self.frame.reset(.retain_capacity);
        self.hits.clearRetainingCapacity();
        self.msg_rows.clearRetainingCapacity();
        var ow: c_int = 0;
        var oh: c_int = 0;
        _ = c.SDL_GetRendererOutputSize(self.ren, &ow, &oh);
        const cols = @divTrunc(ow, self.font.cell_w);
        const rows = @divTrunc(oh, self.font.cell_h);
        self.renderer.pad_x = @divTrunc(ow - cols * self.font.cell_w, 2);
        self.renderer.pad_y = @divTrunc(oh - rows * self.font.cell_h, 2);
        self.grid.resize(cols, rows) catch return;
        const bg = self.theme.get(.background);
        self.grid.clear(bg);
        self.checkScreen();
        views.draw(self);
        self.finishVideos();
        const show_cursor = self.blink_on or !self.theme.layout.cursor_blink;
        self.renderer.draw(&self.grid, bg, show_cursor, self.theme.layout.cursor, self.theme.tuiColor(.cursor), self.media.textureSource());
    }

    pub fn addHit(self: *App, r: Rect, a: HitAction) void {
        self.hits.append(self.gpa, .{ .rect = r, .action = a }) catch {};
    }

    pub fn fa(self: *App) std.mem.Allocator {
        return self.frame.allocator();
    }

    pub fn setNotice(self: *App, comptime fmt: []const u8, args: anytype, err: bool) void {
        // aviso de uma conta fora da tela: diz de qual
        var pre: usize = 0;
        if (self.bg) {
            const who = if (self.store.me()) |u| u.username else i18n.tr("outra conta");
            const p = std.fmt.bufPrint(&self.notice.text, "[{s}] ", .{who[0..@min(who.len, 40)]}) catch self.notice.text[0..0];
            pre = p.len;
        }
        const s = i18n.bufPrint(self.notice.text[pre..], fmt, args) catch self.notice.text[pre..pre];
        self.notice.len = pre + s.len;
        self.notice.err = err;
        self.notice.at = sys.monoMs();
        self.dirty = true;
    }

    pub fn noticeText(self: *const App) ?[]const u8 {
        if (self.notice.len == 0) return null;
        if (sys.monoMs() - self.notice.at > 8000) return null;
        return self.notice.text[0..self.notice.len];
    }

    // ================================================================ jobs

    fn submitSimple(self: *App, k: @import("worker.zig").Job.Kind) void {
        const j = self.worker.newJob() catch return;
        j.kind = k;
        self.worker.submit(j);
    }

    fn submitWith(self: *App, comptime f: fn (*@import("worker.zig").Job, anytype) anyerror!void, args: anytype) void {
        const j = self.worker.newJob() catch return;
        f(j, args) catch {
            j.arena.deinit();
            self.gpa.destroy(j);
            return;
        };
        self.worker.submit(j);
    }

    pub fn requestHistory(self: *App, channel: []const u8, before: ?[]const u8) void {
        const cm = self.store.channelMessages(channel) catch return;
        if (cm.loading) return;
        cm.loading = true;
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .history = .{
            .channel = a.dupe(u8, channel) catch return,
            .before = if (before) |b| a.dupe(u8, b) catch null else null,
        } };
        self.worker.submit(j);
    }

    /// Membro que não veio no Ready nem na lista (offline): busca um a um,
    /// no máximo 6 ao mesmo tempo, cada um uma vez só.
    pub fn requestMember(self: *App, server: []const u8, user: []const u8) void {
        const need_user = self.store.users.get(user) == null;
        if (self.store.member(server, user) != null and !need_user) return;
        if (self.members_inflight >= 6 or self.members_wanted.count() >= 5000) return;
        var kb: [96]u8 = undefined;
        const k = std.fmt.bufPrint(&kb, "{s}\x00{s}", .{ server, user }) catch return;
        if (self.members_wanted.contains(k)) return;
        const owned = self.gpa.dupe(u8, k) catch return;
        self.members_wanted.put(self.gpa, owned, {}) catch return self.gpa.free(owned);
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .member = .{ .server = a.dupe(u8, server) catch return, .user = a.dupe(u8, user) catch return, .want_user = need_user } };
        self.worker.submit(j);
        self.members_inflight += 1;
    }

    // ---------------------------------------------------------------- Discover

    pub fn openDiscover(self: *App) void {
        self.closeOverlay();
        self.overlay = .discover;
        self.disc_sel = 0;
        self.loadDiscoverTab();
        self.dirty = true;
    }

    fn loadDiscoverTab(self: *App) void {
        const i = @backingInt(self.disc_tab);
        if (self.disc_data[i] != null or self.disc_loading[i]) return;
        if (self.disc_error[i]) |x| self.gpa.free(x);
        self.disc_error[i] = null;
        self.disc_loading[i] = true;
        const j = self.worker.newJob() catch return;
        j.kind = .{ .discover = self.disc_tab };
        self.worker.submit(j);
    }

    fn discoverSwitch(self: *App, delta: i32) void {
        const n: i32 = 3;
        self.disc_tab = @fromBackingInt(@intCast(@as(u2, @intCast(@mod(@as(i32, @backingInt(self.disc_tab)) + delta, n)))));
        self.disc_sel = 0;
        self.overlay_input.wipe();
        self.loadDiscoverTab();
    }

    /// Índices dos itens da aba atual que casam com a busca, melhores primeiro.
    pub fn discoverItems(self: *App, a: std.mem.Allocator) []usize {
        const e = self.disc_data[@backingInt(self.disc_tab)] orelse return &.{};
        const d = e.kind.discover_data;
        const q = self.overlay_input.slice();
        const Scored = struct { i: usize, s: u32, pop: u64 };
        var list: std.ArrayList(Scored) = .empty;
        switch (self.disc_tab) {
            .servers => for (d.servers, 0..) |x, i| if (discover.score(q, x.name, x.description, x.tags)) |s| list.append(a, .{ .i = i, .s = s, .pop = x.members }) catch {},
            .bots => for (d.bots, 0..) |x, i| if (discover.score(q, x.username, if (x.profile) |p| p.content else null, x.tags)) |s| list.append(a, .{ .i = i, .s = s, .pop = x.servers }) catch {},
            .themes => for (d.themes, 0..) |x, i| if (discover.score(q, x.name, x.description, x.tags)) |s| list.append(a, .{ .i = i, .s = s, .pop = 0 }) catch {},
        }
        // melhor casamento; empate: mais membros/servidores (os temas ficam na ordem do site)
        std.mem.sort(Scored, list.items, {}, struct {
            fn lt(_: void, x: Scored, y: Scored) bool {
                if (x.s != y.s) return x.s > y.s;
                if (x.pop != y.pop) return x.pop > y.pop;
                return x.i < y.i;
            }
        }.lt);
        const out = a.alloc(usize, list.items.len) catch return &.{};
        for (list.items, out) |x, *o| o.* = x.i;
        return out;
    }

    /// Enter no Discover: entrar no servidor / adicionar bot / instalar tema.
    fn discoverActivate(self: *App) void {
        const e = self.disc_data[@backingInt(self.disc_tab)] orelse return;
        const items = self.discoverItems(self.fa());
        if (items.len == 0) return;
        const idx = items[@min(self.disc_sel, items.len - 1)];
        const d = e.kind.discover_data;
        switch (self.disc_tab) {
            // servidores do Discover aceitam o próprio id como código de convite
            .servers => self.previewInvite(d.servers[idx]._id),
            .bots => {
                const j = self.worker.newJob() catch return;
                j.kind = .{ .bot_preview = j.alloc().dupe(u8, d.bots[idx]._id) catch return };
                self.worker.submit(j);
            },
            .themes => {
                const th = d.themes[idx];
                self.openConfirm(.{ .install_theme = idx }, "Instalar o tema \"{s}\"{s}{s} nos seus presets e aplicar?", .{ th.name, if (th.creator != null) i18n.tr(" de ") else "", th.creator orelse "" });
            },
        }
    }

    /// Convite colado (stt.gg/X, link, código) → prévia → confirmação.
    pub fn previewInvite(self: *App, text: []const u8) void {
        const code = discover.parseInviteCode(text) orelse return self.setNotice("convite inválido: use stt.gg/CODIGO ou só o código", .{}, true);
        const j = self.worker.newJob() catch return;
        j.kind = .{ .invite_preview = j.alloc().dupe(u8, code) catch return };
        self.worker.submit(j);
        self.setNotice("buscando convite…", .{}, false);
    }

    /// Tema do stt.gg → importa (higienizado) e aplica.
    fn installDiscoverTheme(self: *App, idx: usize) void {
        const e = self.disc_data[@backingInt(discover.Kind.themes)] orelse return;
        const list = e.kind.discover_data.themes;
        if (idx >= list.len) return;
        const th = list[idx];
        const vars = th.variables orelse return self.setNotice("tema sem variáveis", .{}, true);
        const json = std.json.Stringify.valueAlloc(self.fa(), vars, .{}) catch return;
        const r = self.library.importText(json, th.name) catch |err| return self.setNotice("não instalou: {s}", .{@errorName(err)}, true);
        self.library.reload() catch {};
        self.applyTheme(r.theme, true);
        config.saveTheme(self.gpa, self.io, &self.paths, &self.theme) catch {};
        self.setNotice("tema \"{s}\" instalado ({d} chaves ignoradas)", .{ th.name, r.skipped }, false);
    }

    fn discoverKey(self: *App, key: c.SDL_Keycode, ctrl: bool, shift: bool) void {
        const n = self.discoverItems(self.fa()).len;
        switch (key) {
            c.SDLK_TAB => self.discoverSwitch(if (shift) -1 else 1),
            c.SDLK_UP => self.disc_sel -|= 1,
            c.SDLK_DOWN => self.disc_sel = @min(self.disc_sel + 1, n -| 1),
            c.SDLK_PAGEUP => self.disc_sel -|= 10,
            c.SDLK_PAGEDOWN => self.disc_sel = @min(self.disc_sel + 10, n -| 1),
            c.SDLK_HOME => self.disc_sel = 0,
            c.SDLK_RETURN, c.SDLK_KP_ENTER => self.discoverActivate(),
            c.SDLK_BACKSPACE => {
                if (ctrl) self.overlay_input.killWord() else self.overlay_input.backspace();
                self.disc_sel = 0;
            },
            c.SDLK_F5 => {
                // recarrega a aba
                const i = @backingInt(self.disc_tab);
                if (self.disc_data[i]) |old| old.destroy(self.gpa);
                self.disc_data[i] = null;
                self.loadDiscoverTab();
            },
            else => if (ctrl and key == c.SDLK_o) {
                var ub: [128]u8 = undefined;
                const url = std.fmt.bufPrint(&ub, "https://stt.gg/discover/{s}", .{@tagName(self.disc_tab)}) catch return;
                sys.openUrl(url) catch |err| self.setNotice("não abriu: {s}", .{@errorName(err)}, true);
            } else if (ctrl and key == c.SDLK_u) {
                self.overlay_input.killToStart();
                self.disc_sel = 0;
            },
        }
    }

    // ---------------------------------------------------------------- perfil

    pub fn openProfile(self: *App, uid: []const u8) void {
        self.closeOverlay();
        self.clearProfile();
        self.profile_user = self.gpa.dupe(u8, uid) catch return;
        self.profile_loading = true;
        if (self.currentServer()) |s| self.requestMember(s._id, uid);
        const j = self.worker.newJob() catch return;
        j.kind = .{ .profile = j.alloc().dupe(u8, uid) catch return };
        self.worker.submit(j);
        self.overlay = .profile;
        self.dirty = true;
    }

    /// Bio própria para a tela Conta (mesmo caminho do perfil).
    pub fn loadOwnProfile(self: *App) void {
        self.clearProfile();
        self.profile_user = self.gpa.dupe(u8, self.store.self_id) catch return;
        self.profile_loading = true;
        const j = self.worker.newJob() catch return;
        j.kind = .{ .profile = j.alloc().dupe(u8, self.store.self_id) catch return };
        self.worker.submit(j);
    }

    pub fn submitEditMe(self: *App, body: []const u8) void {
        const j = self.worker.newJob() catch return;
        j.kind = .{ .edit_me = j.alloc().dupe(u8, body) catch return };
        self.worker.submit(j);
        self.setNotice("salvando…", .{}, false);
    }

    /// Respostas dos prompts da tela Conta.
    fn accountPrompt(self: *App, action: PromptAction, txt: []const u8) void {
        const a = self.fa();
        switch (action) {
            .display_name => {
                if (txt.len == 0) return self.submitEditMe("{\"remove\":[\"DisplayName\"]}");
                if (txt.len < 2 or txt.len > 32) return self.setNotice("o nome precisa de 2 a 32 caracteres", .{}, true);
                self.submitEditMe(std.json.Stringify.valueAlloc(a, .{ .display_name = txt }, .{}) catch return);
            },
            .bio => {
                if (txt.len == 0) return self.submitEditMe("{\"remove\":[\"ProfileContent\"]}");
                // o prompt é de uma linha: \n vira quebra de linha
                const bio = std.mem.replaceOwned(u8, a, txt, "\\n", "\n") catch return;
                if (bio.len > 2000) return self.setNotice("bio com mais de 2000 caracteres", .{}, true);
                self.submitEditMe(std.json.Stringify.valueAlloc(a, .{ .profile = .{ .content = bio } }, .{}) catch return);
                // mostra na hora
                if (self.profile_bio) |x| self.gpa.free(x);
                self.profile_bio = self.gpa.dupe(u8, bio) catch null;
            },
            .avatar_path => {
                const local = (paths_mod.fromFileUri(a, txt) catch null) orelse return self.badPathNotice(txt);
                const path = paths_mod.expandUser(a, self.paths.home, local) catch return self.badPathNotice(txt);
                const j = self.worker.newJob() catch return;
                j.kind = .{ .set_avatar = j.alloc().dupe(u8, path) catch return };
                self.worker.submit(j);
                self.setNotice("enviando o avatar…", .{}, false);
            },
            .session_name => {
                const id = self.account.targetId() orelse return;
                if (txt.len == 0) return;
                const j = self.worker.newJob() catch return;
                const ja = j.alloc();
                j.kind = .{ .session_rename = .{ .id = ja.dupe(u8, id) catch return, .name = ja.dupe(u8, txt[0..@min(txt.len, 64)]) catch return } };
                self.worker.submit(j);
            },
            else => {},
        }
    }

    /// Prompt de senha (mascarado; o texto nunca passa pelo arena do frame).
    pub fn openPasswordPrompt(self: *App, title: []const u8) void {
        self.openPrompt(.session_password, title, "");
        self.overlay_input.mask = true;
    }

    fn clearProfile(self: *App) void {
        if (self.profile_user) |x| self.gpa.free(x);
        if (self.profile_bio) |x| self.gpa.free(x);
        self.profile_user = null;
        self.profile_bio = null;
        self.profile_loading = false;
    }

    /// Enter no perfil: abre (ou cria) a DM com a pessoa.
    fn profileDm(self: *App) void {
        const uid = self.profile_user orelse return;
        if (std.mem.eql(u8, uid, self.store.self_id)) return;
        const j = self.worker.newJob() catch return;
        j.kind = .{ .open_dm = j.alloc().dupe(u8, uid) catch return };
        self.worker.submit(j);
        self.closeOverlay();
    }

    /// Esquece o que já foi pedido: depois de um Ready o store começa do zero
    /// e as listas de membros precisam vir de novo.
    fn forgetMemberRequests(self: *App) void {
        var it = self.members_requested.iterator();
        while (it.next()) |e| self.gpa.free(e.key_ptr.*);
        self.members_requested.clearRetainingCapacity();
        var wit = self.members_wanted.iterator();
        while (wit.next()) |e| self.gpa.free(e.key_ptr.*);
        self.members_wanted.clearRetainingCapacity();
    }

    pub fn requestMembers(self: *App, server: []const u8) void {
        if (self.members_requested.contains(server)) return;
        const key = self.gpa.dupe(u8, server) catch return;
        self.members_requested.put(self.gpa, key, {}) catch {
            self.gpa.free(key);
            return;
        };
        const big = if (self.store.server(server)) |s| s.approximate_member_count > model.large_server_members else false;
        const j = self.bulk.newJob() catch return;
        j.kind = .{ .members = .{ .server = j.alloc().dupe(u8, server) catch return, .online_only = big } };
        self.bulk.submit(j);
    }

    fn ack(self: *App) void {
        const ch_id = self.sel_channel orelse return;
        const cm = self.store.messages.get(ch_id) orelse return;
        if (cm.list.items.len == 0) return;
        const last = cm.list.items[cm.list.items.len - 1];
        if (last.pending) return;
        if (self.last_ack) |la| if (std.mem.eql(u8, la, last._id)) return;
        if (self.last_ack) |la| self.gpa.free(la);
        self.last_ack = self.gpa.dupe(u8, last._id) catch null;
        self.store.markRead(ch_id, last._id) catch {};
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .ack = .{ .channel = a.dupe(u8, ch_id) catch return, .id = a.dupe(u8, last._id) catch return } };
        self.worker.submit(j);
    }

    // ================================================================ eventos

    /// Devolve true se o app ficou com o evento (não destruir).
    fn applyEvent(self: *App, e: *ev.Event) bool {
        // clique numa notificação: vai para a conta dela e abre o canal
        if (e.kind == .notify_open) {
            self.openFromNotification(e.conta orelse self.cur.slot, e.kind.notify_open);
            return false;
        }
        // evento de uma conta que não está na tela (o Discover é da janela)
        if (e.conta) |slot| if (slot != self.cur.slot) switch (e.kind) {
            .discover_data, .discover_failed => {},
            else => {
                const ct = (if (slot < accounts.max) self.contas[slot] else null) orelse return false;
                accounts.applyBackground(self, ct, e);
                return false;
            },
        };
        switch (e.kind) {
            .search_results => return search_view.apply(self, e),
            .server_search_page => return server_search.apply(self, e),
            .sessions_data => return account_view.apply(self, e),
            .bots_data => return bots_view.apply(self, e),
            .discover_data => |d| {
                const i = @backingInt(d.kind);
                if (self.disc_data[i]) |old| old.destroy(self.gpa);
                self.disc_data[i] = e;
                self.disc_loading[i] = false;
                return true;
            },
            else => {},
        }
        self.applyEventInner(e);
        // servidor recém-entrado por convite: abre assim que existir
        if (self.pending_server) |p| if (self.store.serverIndex(p)) |idx| {
            self.gpa.free(p);
            self.pending_server = null;
            self.selectServer(idx);
        };
        return false;
    }

    pub fn applyEventInner(self: *App, e: *ev.Event) void {
        const now = sys.nowMs();
        // conta fora da tela: só o que é dela (nada de call, diálogos ou
        // coisas que a pessoa pediu na outra conta e já deixou para trás)
        if (self.bg) switch (e.kind) {
            .voice_token, .voice_status, .voice_failed, .voice_video, .voice_speaking, .invite_preview, .bot_preview, .dm_opened, .clipboard_image, .clipboard_file, .clipboard_text, .bans_data, .invites_data, .profile, .screen_source, .search_results, .server_search_page, .sessions_data, .emojis_data => return,
            else => {},
        };
        switch (e.kind) {
            .root_config => |rc| {
                if (self.root_ws) |x| self.gpa.free(x);
                self.root_ws = self.gpa.dupe(u8, rc.ws) catch null;
                if (self.autumn_url) |x| self.gpa.free(x);
                self.autumn_url = if (rc.features.autumn.enabled) self.gpa.dupe(u8, rc.features.autumn.url) catch null else null;
                if (self.app_url) |x| self.gpa.free(x);
                self.app_url = if (sys.isSafeUrl(rc.app)) self.gpa.dupe(u8, rc.app) catch null else null;
                self.bot_limit = rc.features.limits.default.bots;
                self.freeVoiceNodes();
                if (rc.features.livekit.enabled) for (rc.features.livekit.nodes[0..@min(rc.features.livekit.nodes.len, 16)]) |n| {
                    const name = self.gpa.dupe(u8, n.name) catch continue;
                    const url = self.gpa.dupe(u8, n.public_url) catch {
                        self.gpa.free(name);
                        continue;
                    };
                    self.voice_nodes.append(self.gpa, .{ .name = name, .public_url = url }) catch {
                        self.gpa.free(name);
                        self.gpa.free(url);
                    };
                };
                // a mídia é da janela: segue o Autumn da conta na tela
                if (!self.bg) if (self.autumn_url) |u| self.media.useAutumn(self.sink(), u);
                if (self.autumn_url) |u| {
                    const j = self.worker.newJob() catch return;
                    j.kind = .{ .set_autumn = j.alloc().dupe(u8, u) catch return };
                    self.worker.submit(j);
                }
                if (self.session) |s| {
                    self.startSession(s.session.token, s.session.user_id);
                } else {
                    self.screen = .login;
                }
            },
            .login_ok => |s| {
                self.login_busy = false;
                config.saveSession(self.gpa, self.io, self.cur.dir, s) catch |err| {
                    self.setNotice("não consegui salvar a sessão: {s}", .{@errorName(err)}, true);
                };
                accounts.saveArquivo(self, self.cur);
                if (self.session) |*old| old.deinit();
                self.session = config.loadSession(self.gpa, self.io, self.cur.dir);
                for (self.login_fields[2..]) |*f| f.wipe();
                if (self.cur.slot == 0) {
                    const a = self.cfg_arena.allocator();
                    self.cfg.email = a.dupe(u8, self.login_fields[1].slice()) catch null;
                }
                self.startSession(s.token, s.user_id);
            },
            .login_mfa => |m| {
                self.login_busy = false;
                if (self.login_ticket) |t| self.gpa.free(t);
                self.login_ticket = self.gpa.dupe(u8, m.ticket) catch null;
                self.login_sel = 3;
                self.setLoginError(i18n.tr("digite o código do app autenticador (ou um código de recuperação)"));
            },
            .login_failed => |msg| {
                self.login_busy = false;
                self.setLoginError(msg);
            },
            .session_invalid => {
                self.setNotice("sessão expirada — faça login de novo", .{}, true);
                self.logoutLocal();
            },
            .conn => |s| {
                self.conn_state = s.state;
                const n = @min(s.info.len, self.conn_info.len);
                @memcpy(self.conn_info[0..n], s.info[0..n]);
                self.conn_info_len = n;
            },
            .ready => {
                self.store.apply(&e.kind, now) catch {};
                // o Ready não traz não lidas/menções por padrão: busca à parte
                inline for (.{ .sync_unreads, .fetch_notif, .fetch_sidebar }) |k| {
                    if (self.worker.newJob()) |j| {
                        j.kind = k;
                        self.worker.submit(j);
                    } else |_| {}
                }
                self.forgetMemberRequests();
                self.screen = .main;
                self.restoreSelection();
            },
            .notice => |n| self.setNotice("{s}", .{n.text}, n.err),
            .send_failed => |f| {
                self.store.apply(&e.kind, now) catch {};
                self.setNotice("falha ao enviar: {s}", .{f.reason}, true);
            },
            .history => |h| {
                self.store.apply(&e.kind, now) catch {};
                if (self.jump_to != null) if (self.sel_channel) |ch| if (std.mem.eql(u8, ch, h.channel)) self.continueJump();
                if (h.before == null) if (self.sel_channel) |ch| if (std.mem.eql(u8, ch, h.channel)) self.pruneUnreadMark();
                if (!self.bg) if (self.sel_channel) |ch| if (std.mem.eql(u8, ch, h.channel) and h.before == null) self.ack();
            },
            .message => |m| {
                const mentioned = blk: {
                    for (m.mentions orelse &.{}) |u| if (std.mem.eql(u8, u, self.store.self_id)) break :blk true;
                    break :blk false;
                };
                self.store.apply(&e.kind, now) catch {};
                // conta fora da tela: nada está "aqui" (não marca como lido)
                const here = !self.bg and if (self.sel_channel) |ch| std.mem.eql(u8, ch, m.channel) else false;
                if (here and self.focused_window) self.ack();
                if (mentioned and (!here or !self.focused_window) and self.cfg.flash_on_mention) {
                    _ = c.SDL_FlashWindow(self.window, c.SDL_FLASH_UNTIL_FOCUSED);
                }
                self.maybeNotify(m, mentioned, here and self.focused_window);
                if (here and self.msg_sel != null) self.msg_sel = self.msg_sel.? + 1;
            },
            .notif_settings => {
                self.store.apply(&e.kind, now) catch {};
            },
            .notify_open, .search_results, .sessions_data => {}, // tratados em applyEvent
            .unreads => {
                self.store.apply(&e.kind, now) catch {};
                // canal aberto antes da lista chegar (último canal ao conectar):
                // agora dá para saber onde parou a leitura
                if (self.unreadMarkFor(self.sel_channel) == null) if (self.currentChannel()) |cc| {
                    self.setUnreadMark(cc);
                    if (self.store.messages.get(cc._id)) |cm| if (cm.loaded) self.pruneUnreadMark();
                };
                // a lista pode ser mais velha que o canal aberto agora: marca
                // de novo (o ack local é deduplicado por `last_ack`)
                if (self.last_ack) |la| self.gpa.free(la);
                self.last_ack = null;
                if (!self.bg and self.focused_window) self.ack();
            },
            .dm_opened => |ch| {
                self.store.apply(&e.kind, now) catch {};
                self.sel_server = null;
                self.openChannel(ch._id);
            },
            .voice_token => |vt| self.startVoice(vt.channel, vt.token.url, vt.token.token),
            .voice_status => |vs| switch (vs.state) {
                .connecting => if (vs.info.len > 0) self.setNotice("voz: {s}", .{vs.info}, false),
                .connected => {
                    self.voice_connected = true;
                    self.setNotice("voz: conectado", .{}, false);
                },
                // só uma falha de verdade encerra a chamada
                .failed => self.voiceFailed(self.voice_channel, vs.info),
            },
            .voice_failed => |vf| {
                const cur = self.voice_channel orelse return;
                if (!std.mem.eql(u8, cur, vf.channel)) return;
                self.voiceFailed(vf.channel, vf.reason);
            },
            .media_ready => |m| self.media.onReady(m.key, m.w, m.h, m.rgba),
            .discover_failed => |df| {
                const i = @backingInt(df.kind);
                self.disc_loading[i] = false;
                if (self.disc_error[i]) |x| self.gpa.free(x);
                self.disc_error[i] = self.gpa.dupe(u8, df.reason) catch null;
            },
            .invite_preview => |p| {
                const code = self.gpa.dupe(u8, p.code) catch return;
                const kind = if (std.mem.eql(u8, p.type, "Server")) i18n.tr("servidor") else i18n.tr("grupo");
                if (p.member_count) |n| {
                    self.openConfirm(.{ .join_invite = code }, "Entrar no {s} \"{s}\"? Convite para #{s} · {d} membros.", .{ kind, p.server_name orelse "?", p.channel_name orelse "?", n });
                } else self.openConfirm(.{ .join_invite = code }, "Entrar no {s} \"{s}\" (#{s})?", .{ kind, p.server_name orelse p.channel_name orelse "?", p.channel_name orelse "?" });
            },
            .invite_joined => |j| {
                self.setNotice("você entrou em {s}", .{j.name}, false);
                if (j.server_id) |sid| {
                    if (self.pending_server) |x| self.gpa.free(x);
                    self.pending_server = self.gpa.dupe(u8, sid) catch null;
                }
            },
            .bot_preview => |b| {
                const s = self.currentServer() orelse return self.setNotice("selecione antes o servidor onde quer o bot", .{}, true);
                const bot = self.gpa.dupe(u8, b._id) catch return;
                const sid = self.gpa.dupe(u8, s._id) catch return self.gpa.free(bot);
                self.openConfirm(.{ .add_bot = .{ .bot = bot, .server = sid } }, "Adicionar o bot \"{s}\" ao servidor \"{s}\"? (precisa de permissão para gerenciar o servidor)", .{ b.username, s.name });
            },
            .member_fetched => |mf| {
                self.members_inflight -|= 1;
                if (mf.member) |m| self.store.putMember(m) catch {};
                if (mf.user_data) |u| self.store.users.put(self.gpa, u._id, u) catch {};
            },
            .profile => |p| if (self.profile_user) |uid| if (std.mem.eql(u8, uid, p.user)) {
                self.profile_loading = false;
                if (p.bio) |b| self.profile_bio = self.gpa.dupe(u8, b) catch null;
            },
            .clipboard_image => |ci| {
                const copy = self.gpa.dupe(u8, ci.data) catch return;
                self.stageBytes(ci.name, copy);
            },
            .clipboard_file => |p| self.attachFile(p),
            .clipboard_text => if (self.screen == .main and self.overlay == .none and self.mode == .insert) self.paste(&self.input),
            .upload_progress => |up| if (std.mem.eql(u8, up.nonce, self.upload_nonce[0..self.upload_nonce_len])) {
                const pct = if (up.total > 0) up.sent * 100 / up.total else 0;
                var sb: [32]u8 = undefined;
                var tb: [32]u8 = undefined;
                self.setNotice("enviando {s}… {d}% ({s} de {s})", .{ self.upload_name[0..self.upload_name_len], pct, sys.fmtSize(&sb, up.sent), sys.fmtSize(&tb, up.total) }, false);
            },
            .media_failed => |m| self.media.onFailed(m.key, m.reason),
            .voice_video => |vv| self.onVoiceVideo(vv.identity, vv.tracks),
            .video_frame => {}, // o render lê o quadro (refreshVideo)
            .screen_source => |ss| self.onScreenSource(ss.src, ss.err),
            .voice_speaking => |sp| {
                if (sp.speaking) {
                    if (!self.voice_speaking.contains(sp.identity)) {
                        const k = self.gpa.dupe(u8, sp.identity) catch return;
                        self.voice_speaking.put(self.gpa, k, {}) catch self.gpa.free(k);
                    }
                } else if (self.voice_speaking.fetchRemove(sp.identity)) |kv| self.gpa.free(kv.key);
            },
            .member_leave => |l| {
                // eu saí/fui tirado: avisa com o nome (antes do store apagar)
                var nb: [64]u8 = undefined;
                var sname: []const u8 = "";
                const me = std.mem.eql(u8, l.user, self.store.self_id);
                if (me) if (self.store.server(l.server)) |sv| {
                    const n = @min(sv.name.len, nb.len);
                    @memcpy(nb[0..n], sv.name[0..n]);
                    sname = nb[0..n];
                };
                self.store.apply(&e.kind, now) catch {};
                self.fixServerSelection();
                if (me and sname.len > 0) {
                    if (std.mem.eql(u8, l.reason, "Kick")) {
                        self.setNotice("você foi expulso(a) de {s}", .{sname}, true);
                    } else if (std.mem.eql(u8, l.reason, "Ban")) {
                        self.setNotice("você foi banido(a) de {s}", .{sname}, true);
                    }
                }
            },
            .bans_data => |d| serversettings.onBans(self, d.server, d.data),
            .invites_data => |d| serversettings.onInvites(self, d.server, d.data),
            .webhooks_data => |d| serversettings.onWebhooks(self, d.channel, d.list),
            .channel_placed => |d| serversettings.onChannelPlaced(self, d.server, d.channel, d.category),
            .audit_data => |d| serversettings.onAudit(self, d.server, d.data, d.more, d.append),
            .webhook_url => |u| {
                // segredo: vai só para a área de transferência (o evento zera a URL)
                if (self.fa().dupeSentinel(u8, u, 0)) |z| {
                    _ = c.SDL_SetClipboardText(z.ptr);
                    std.crypto.secureZero(u8, z);
                    self.setNotice("URL do webhook copiada — quem tiver essa URL publica no canal", .{}, false);
                } else |_| {}
            },
            .emojis_data => |d| serversettings.onEmojis(self, d.server, d.list),
            .channel_perms => |d| serversettings.onChannelPerms(self, d.channel, d.default, d.roles),
            .bots_failed => bots_view.onFailed(self),
            .bot_profile => |d| bots_view.onProfile(self, d.id, d.bio),
            .invite_created => |code| {
                var zb: [64]u8 = undefined;
                if (code.len < zb.len) {
                    @memcpy(zb[0..code.len], code);
                    zb[code.len] = 0;
                    _ = c.SDL_SetClipboardText(&zb);
                }
                // no stoat.chat o link curto é stt.gg/CÓDIGO
                if (std.mem.find(u8, self.cur.instance, "stoat.chat") != null)
                    self.setNotice("convite criado e copiado: stt.gg/{s}", .{code}, false)
                else
                    self.setNotice("convite criado e copiado: {s}", .{code}, false);
            },
            .server_delete, .server_create => {
                self.store.apply(&e.kind, now) catch {};
                self.fixServerSelection();
            },
            else => self.store.apply(&e.kind, now) catch {},
        }
    }

    /// Menu do servidor: marca todos os canais como lidos (local + PUT ack).
    pub fn markServerRead(self: *App, server_id: []const u8) void {
        const sv = self.store.server(server_id) orelse return;
        for (sv.channels) |cid| if (self.store.channels.get(cid)) |ch| {
            if (ch.last_message_id) |last| self.store.markRead(cid, last) catch {};
        };
        const j = self.worker.newJob() catch return;
        j.kind = .{ .ack_server = j.alloc().dupe(u8, server_id) catch return };
        self.worker.submit(j);
        self.setNotice("servidor marcado como lido", .{}, false);
    }

    /// Menu do servidor: convite para o primeiro canal de texto.
    pub fn createServerInvite(self: *App, server_id: []const u8) void {
        const sv = self.store.server(server_id) orelse return;
        var tmp = std.heap.ArenaAllocator.init(self.gpa);
        defer tmp.deinit();
        const rows = self.store.serverChannelRows(tmp.allocator(), sv) catch return;
        for (rows) |r| switch (r) {
            .channel => |ch| if (ch.kind() == .text) {
                const j = self.worker.newJob() catch return;
                j.kind = .{ .create_invite = j.alloc().dupe(u8, ch._id) catch return };
                self.worker.submit(j);
                self.setNotice("criando convite para #{s}…", .{self.store.channelName(ch)}, false);
                return;
            },
            else => {},
        };
        self.setNotice("o servidor não tem canal de texto para o convite", .{}, true);
    }

    /// A lista de servidores mudou (saí, fui expulso/banido, servidor apagado
    /// ou novo): `sel_server` é índice, então recalcula pelo canal aberto. Se
    /// o canal (ou a call) era de um servidor que sumiu, sai dele.
    fn fixServerSelection(self: *App) void {
        const gone = struct {
            fn f(app: *App, ch_id: []const u8) bool {
                const ch = app.store.channels.get(ch_id) orelse return false;
                const sid = ch.server orelse return false;
                return app.store.serverIndex(sid) == null;
            }
        }.f;
        if (self.voice_channel) |vc| if (gone(self, vc)) {
            self.leaveVoice();
            self.setNotice("a call era de um servidor que saiu da sua lista", .{}, true);
        };
        const sel = self.sel_channel orelse {
            self.sel_server = null;
            return;
        };
        if (gone(self, sel)) {
            if (!self.bg) self.restoreStage();
            self.focus = .servers;
            self.selectServer(null);
            // sem DMs para abrir: não deixa o canal órfão na tela
            if (self.sel_channel) |still| if (gone(self, still)) {
                self.gpa.free(still);
                self.sel_channel = null;
            };
            return;
        }
        const ch = self.store.channels.get(sel) orelse return;
        self.sel_server = if (ch.server) |sid| self.store.serverIndex(sid) else null;
    }

    fn setLoginError(self: *App, s: []const u8) void {
        const n = @min(s.len, self.login_error.len);
        @memcpy(self.login_error[0..n], s[0..n]);
        self.login_error_len = n;
    }

    fn startSession(self: *App, token: []const u8, user_id: []const u8) void {
        self.store.setSelf(user_id) catch {};
        for ([_]*Worker{ self.worker, self.bulk }) |w| {
            const j = w.newJob() catch return;
            j.kind = .{ .set_token = j.alloc().dupe(u8, token) catch return };
            w.submit(j);
        }
        if (self.bonfire) |b| {
            b.shutdown();
            self.gpa.destroy(b);
            self.bonfire = null;
        }
        const ws = self.root_ws orelse return;
        const b = self.gpa.create(Bonfire) catch return;
        b.init(self.gpa, self.io, self.cur.sink()) catch {
            self.gpa.destroy(b);
            return;
        };
        b.start(ws, token) catch {
            self.gpa.destroy(b);
            return;
        };
        self.bonfire = b;
        self.screen = .boot;
    }

    fn logoutLocal(self: *App) void {
        if (!self.bg) self.leaveVoice();
        if (self.bonfire) |b| {
            b.shutdown();
            self.gpa.destroy(b);
            self.bonfire = null;
        }
        config.deleteSession(self.io, self.cur.dir);
        if (self.session) |*s| s.deinit();
        self.session = null;
        self.submitSimple(.{ .set_token = null });
        if (self.bulk.newJob()) |j| {
            j.kind = .{ .set_token = null };
            self.bulk.submit(j);
        } else |_| {}
        self.store.clear();
        if (self.sel_channel) |x| self.gpa.free(x);
        self.sel_channel = null;
        self.screen = .login;
        self.conn_state = .offline;
    }

    fn restoreSelection(self: *App) void {
        if (self.sel_channel) |ch| if (self.store.channels.get(ch) != null) {
            const dup = self.gpa.dupe(u8, ch) catch return;
            defer self.gpa.free(dup);
            self.openChannel(dup);
            return;
        };
        if (self.cfg.last_channel) |ch| if (self.store.channels.get(ch)) |chan| {
            if (chan.server) |sid| self.sel_server = self.store.serverIndex(sid);
            self.openChannel(ch);
            return;
        };
        if (self.store.servers.items.len > 0) {
            self.selectServer(0);
        } else self.selectServer(null);
    }

    // ================================================================ navegação

    pub fn currentServer(self: *App) ?*model.StoredServer {
        const i = self.sel_server orelse return null;
        if (i >= self.store.servers.items.len) return null;
        return &self.store.servers.items[i];
    }

    pub fn currentChannel(self: *App) ?*model.Channel {
        const id = self.sel_channel orelse return null;
        return self.store.channels.get(id);
    }

    pub fn selectServer(self: *App, idx: ?usize) void {
        self.sel_server = idx;
        self.chan_scroll = 0;
        self.member_scroll = 0;
        if (idx) |i| {
            if (i >= self.store.servers.items.len) return;
            const s = &self.store.servers.items[i];
            self.requestMembers(s._id);
            // primeiro canal de texto
            var tmp = std.heap.ArenaAllocator.init(self.gpa);
            defer tmp.deinit();
            const rows = self.store.serverChannelRows(tmp.allocator(), s) catch return;
            for (rows) |r| switch (r) {
                .channel => |ch| if (ch.kind() == .text) {
                    self.openChannel(ch._id);
                    return;
                },
                else => {},
            };
        } else {
            var tmp = std.heap.ArenaAllocator.init(self.gpa);
            defer tmp.deinit();
            const dms = self.store.directChannels(tmp.allocator()) catch return;
            if (dms.len > 0) self.openChannel(dms[0]._id);
        }
    }

    pub fn openChannel(self: *App, id: []const u8) void {
        const ch = self.store.channels.get(id) orelse return;
        // canal de voz também abre o chat; entrar na chamada é pelo painel (Alt+J)
        if (self.sel_channel) |old| {
            if (std.mem.eql(u8, old, id)) return;
            self.stopTyping();
            self.gpa.free(old);
        }
        self.sel_channel = self.gpa.dupe(u8, id) catch null;
        if (ch.server) |sid| {
            self.sel_server = self.store.serverIndex(sid);
            // canal aberto sem passar por selectServer (último canal, Ctrl+K, menção…)
            self.requestMembers(sid);
        }
        self.scroll = 0;
        self.msg_sel = null;
        self.cancelReplyEdit();
        self.setUnreadMark(ch);
        if (self.focus == .voice_panel and ch.kind() != .voice) self.focus = .input;
        if (ch.hasChat()) {
            const cm = self.store.channelMessages(id) catch return;
            if (!cm.loaded) self.requestHistory(id, null) else {
                self.pruneUnreadMark();
                if (!self.bg) self.ack();
            }
        }
        if (!self.bg) c.SDL_SetWindowTitle(self.window, self.titleZ());
        self.dirty = true;
    }

    /// Guarda onde parou a leitura (antes do ack) para o separador "novas".
    fn setUnreadMark(self: *App, ch: *const model.Channel) void {
        if (self.unread_mark) |x| self.gpa.free(x);
        if (self.unread_mark_ch) |x| self.gpa.free(x);
        self.unread_mark = null;
        self.unread_mark_ch = null;
        // antes de /sync/unreads não dá para saber (recalcula quando chegar);
        // não usa isUnread: o last_message_id do canal chega atrasado do servidor
        if (!self.store.unreads_synced) return;
        const read: []const u8 = if (self.store.unreads.get(ch._id)) |r| r.* else "0";
        self.unread_mark = self.gpa.dupe(u8, read) catch return;
        self.unread_mark_ch = self.gpa.dupe(u8, ch._id) catch null;
    }

    /// Se nada carregado é mais novo que a marca (canal já estava lido),
    /// tira a marca: mensagem que chega com o canal aberto não ganha separador.
    fn pruneUnreadMark(self: *App) void {
        const mark = self.unreadMarkFor(self.sel_channel) orelse return;
        for (self.currentMessages()) |m| {
            if (!std.mem.eql(u8, m.author, self.store.self_id) and model.ulidLess(mark, m._id)) return;
        }
        if (self.unread_mark) |x| self.gpa.free(x);
        self.unread_mark = null;
    }

    pub fn unreadMarkFor(self: *App, channel: ?[]const u8) ?[]const u8 {
        const ch = channel orelse return null;
        const mc = self.unread_mark_ch orelse return null;
        if (!std.mem.eql(u8, ch, mc)) return null;
        return self.unread_mark;
    }

    /// Pode apagar/fixar mensagens dos outros aqui (ManageMessages; em DM e
    /// grupo, fixar é livre). Só cargos do servidor (sem override de canal).
    fn canManageMessages(self: *App) bool {
        const ch = self.currentChannel() orelse return false;
        const sid = ch.server orelse return false;
        return perms.has(perms.server(&self.store, sid, self.store.self_id, sys.nowMs()), .manage_messages);
    }

    /// Amizade/bloqueio (`target`: id, ou nome#1234 no pedido).
    pub fn relate(self: *App, op: @import("net/api.zig").Client.RelOp, target: []const u8, name: []const u8) void {
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .relate = .{ .op = op, .target = a.dupe(u8, target) catch return, .name = a.dupe(u8, name) catch return } };
        self.worker.submit(j);
    }

    /// `P`: fixa/desafixa a mensagem escolhida.
    fn togglePin(self: *App) void {
        const m = self.selectedMessage() orelse return;
        const ch = self.currentChannel() orelse return;
        if (ch.server != null and !self.canManageMessages()) return self.setNotice("fixar precisa da permissão de gerenciar mensagens", .{}, true);
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .pin = .{ .channel = a.dupe(u8, m.channel) catch return, .id = a.dupe(u8, m._id) catch return, .on = !m.pinned } };
        self.worker.submit(j);
        self.setNotice("{s}…", .{if (m.pinned) i18n.tr("desafixando") else i18n.tr("fixando")}, false);
    }

    /// `m` / tecla Menu: menu da mensagem escolhida, perto dela na tela.
    fn openMessageMenu(self: *App) void {
        const idx = self.msg_sel orelse return;
        var ax: i32 = 40;
        var ay: i32 = 8;
        for (self.hits.items) |h| if (h.action == .message and h.action.message == idx) {
            ax = h.rect.x + 4;
            ay = h.rect.y;
        };
        msgmenu.open(self, idx, ax, ay);
    }

    /// `s`: mostra/esconde os spoilers da mensagem escolhida.
    fn toggleSpoilers(self: *App) void {
        const m = self.selectedMessage() orelse return;
        if (self.revealed.fetchRemove(m._id)) |kv| {
            self.gpa.free(kv.key);
        } else {
            const k = self.gpa.dupe(u8, m._id) catch return;
            self.revealed.put(self.gpa, k, {}) catch self.gpa.free(k);
        }
        self.dirty = true;
    }

    /// `u`: vai até a mensagem respondida (puxa histórico se precisar).
    fn jumpToReply(self: *App) void {
        const m = self.selectedMessage() orelse return;
        const reps = m.replies orelse return self.setNotice("esta mensagem não é resposta", .{}, false);
        if (reps.len == 0) return;
        self.jumpTo(reps[0]);
    }

    /// Seleciona a mensagem `id` do canal aberto; se ainda não carregou,
    /// puxa páginas antigas até achar (no máximo ~20 páginas).
    pub fn jumpTo(self: *App, id: []const u8) void {
        if (self.selectIfLoaded(id)) return;
        if (self.jump_to) |x| self.gpa.free(x);
        self.jump_to = self.gpa.dupe(u8, id) catch return;
        self.jump_pages = 0;
        self.continueJump();
    }

    fn selectIfLoaded(self: *App, id: []const u8) bool {
        const msgs = self.currentMessages();
        for (msgs, 0..) |m, i| if (std.mem.eql(u8, m._id, id)) {
            self.focus = .messages;
            self.mode = .normal;
            self.msg_sel = msgs.len - 1 - i;
            self.reveal_sel = true;
            self.dirty = true;
            return true;
        };
        return false;
    }

    /// Depois de cada página de histórico: achou? senão pede a próxima.
    fn continueJump(self: *App) void {
        const id = self.jump_to orelse return;
        if (self.selectIfLoaded(id)) return self.endJump();
        const ch = self.sel_channel orelse return self.endJump();
        const cm = self.store.messages.get(ch) orelse return self.endJump();
        // canal recém-aberto (busca no servidor): espera a primeira página
        if (cm.loading) return;
        if (!cm.has_more or self.jump_pages >= 20 or cm.list.items.len == 0) {
            self.setNotice("mensagem antiga demais (ou apagada)", .{}, true);
            return self.endJump();
        }
        self.jump_pages += 1;
        self.setNotice("procurando a mensagem no histórico…", .{}, false);
        self.requestHistory(ch, cm.list.items[0]._id);
    }

    fn endJump(self: *App) void {
        if (self.jump_to) |x| self.gpa.free(x);
        self.jump_to = null;
    }

    fn titleZ(self: *App) [*:0]const u8 {
        // com mais de uma conta, o título diz qual (janelas lado a lado)
        const who: ?[]const u8 = if (accounts.count(self) > 1) (if (self.store.me()) |u| u.username else null) else null;
        const ch = self.currentChannel() orelse {
            const w = who orelse return "toca";
            const s = std.fmt.allocPrintSentinel(self.fa(), "toca — {s}", .{w}, 0) catch return "toca";
            return s.ptr;
        };
        const name = self.store.channelName(ch);
        const s = (if (who) |w|
            std.fmt.allocPrintSentinel(self.fa(), "toca — {s} — {s}", .{ name, w }, 0)
        else
            std.fmt.allocPrintSentinel(self.fa(), "toca — {s}", .{name}, 0)) catch return "toca";
        return s.ptr;
    }

    // ================================================================ contas

    /// `toca --conta N`: começa na conta N (se ela existe).
    pub fn startOnAccount(self: *App, slot: u8) void {
        const ct = (if (slot < accounts.max) self.contas[slot] else null) orelse {
            return self.setNotice("a conta {d} não existe (Alt+A lista as contas)", .{slot}, true);
        };
        accounts.switchTo(self, ct);
    }

    /// Antes de trocar de conta: a call, a transmissão assistida e os
    /// diálogos são da conta que sai.
    pub fn beforeAccountSwitch(self: *App) void {
        if (self.voice != null or self.voice_channel != null) {
            self.leaveVoice();
            self.setNotice("saí da call: ela era da outra conta", .{}, false);
        }
        self.dropVideos();
        self.closeOverlay();
        self.dropStaged();
        self.stopTyping();
    }

    pub fn afterAccountSwitch(self: *App) void {
        if (self.autumn_url) |u| self.media.useAutumn(self.sink(), u);
        if (self.screen == .main) self.ack();
        c.SDL_SetWindowTitle(self.window, self.titleZ());
        self.dirty = true;
    }

    /// Lista "plana" de canais navegáveis do contexto atual.
    pub fn channelList(self: *App, a: std.mem.Allocator) []*model.Channel {
        var out: std.ArrayList(*model.Channel) = .empty;
        if (self.currentServer()) |s| {
            const rows = self.store.serverChannelRows(a, s) catch return &.{};
            for (rows) |r| switch (r) {
                .channel => |ch| out.append(a, ch) catch {},
                else => {},
            };
        } else {
            return self.store.directChannels(a) catch &.{};
        }
        return out.items;
    }

    fn moveChannel(self: *App, delta: i32) void {
        var tmp = std.heap.ArenaAllocator.init(self.gpa);
        defer tmp.deinit();
        const list = self.channelList(tmp.allocator());
        if (list.len == 0) return;
        var cur: i32 = 0;
        if (self.sel_channel) |id| for (list, 0..) |ch, i| if (std.mem.eql(u8, ch._id, id)) {
            cur = @intCast(i);
        };
        var next = cur;
        var tries: usize = 0;
        while (tries < list.len) : (tries += 1) {
            next = @mod(next + delta, @as(i32, @intCast(list.len)));
            if (list[@intCast(next)].kind() != .unknown) break;
        }
        self.openChannel(list[@intCast(next)]._id);
    }

    /// Próximo/anterior na ordem da coluna (com pastas; foldermenu.order).
    fn moveServer(self: *App, delta: i32) void {
        const ord = foldermenu.order(self);
        const n: i32 = @intCast(ord.len + 1); // +1 = DMs
        var cur: i32 = 0;
        if (self.sel_server) |s| for (ord, 0..) |x, i| if (x == s) {
            cur = @intCast(i + 1);
        };
        cur = @mod(cur + delta, n);
        self.selectServer(if (cur == 0) null else ord[@intCast(cur - 1)]);
    }

    // ================================================================ mensagens

    pub fn currentMessages(self: *App) []model.Message {
        const id = self.sel_channel orelse return &.{};
        const cm = self.store.messages.get(id) orelse return &.{};
        return cm.list.items;
    }

    /// Mensagem selecionada (msg_sel conta a partir da mais recente).
    pub fn selectedMessage(self: *App) ?*model.Message {
        const s = self.msg_sel orelse return null;
        const list = self.currentMessages();
        if (s >= list.len) return null;
        return &list[list.len - 1 - s];
    }

    fn cancelReplyEdit(self: *App) void {
        if (self.reply_to) |r| self.gpa.free(r);
        self.reply_to = null;
        if (self.editing) |r| {
            self.gpa.free(r);
            self.input.wipe();
        }
        self.editing = null;
    }

    fn stopTyping(self: *App) void {
        if (self.typing_channel) |tc| {
            if (self.bonfire) |b| if (self.cfg.send_typing) b.endTyping(tc);
            self.gpa.free(tc);
            self.typing_channel = null;
        }
    }

    fn noteTyping(self: *App) void {
        if (!self.cfg.send_typing) return;
        const ch = self.sel_channel orelse return;
        const b = self.bonfire orelse return;
        const t = sys.monoMs();
        if (t - self.last_typing_sent < 2500) return;
        self.last_typing_sent = t;
        b.beginTyping(ch);
        if (self.typing_channel == null) self.typing_channel = self.gpa.dupe(u8, ch) catch null;
    }

    fn newNonce(self: *App, buf: []u8) []const u8 {
        var r: [10]u8 = undefined;
        self.io.random(&r);
        self.nonce_counter += 1;
        var hex: [20]u8 = undefined;
        for (r, 0..) |b, i| {
            hex[i * 2] = "0123456789ABCDEF"[b >> 4];
            hex[i * 2 + 1] = "0123456789ABCDEF"[b & 15];
        }
        return std.fmt.bufPrint(buf, "toca{s}", .{hex[0..20]}) catch "toca";
    }

    pub fn sendInput(self: *App) void {
        var tmp = std.heap.ArenaAllocator.init(self.gpa);
        defer tmp.deinit();
        var text = std.mem.trim(u8, self.expandedInput(tmp.allocator()), " \n\t");
        const ch = self.sel_channel orelse return;
        // /shrug texto: manda "texto ¯\_(ツ)_/¯"
        if (std.mem.startsWith(u8, text, "/shrug") and (text.len == 6 or text[6] == ' ')) {
            const rest = std.mem.trim(u8, text[6..], " ");
            text = std.fmt.allocPrint(tmp.allocator(), "{s}{s}¯\\_(ツ)_/¯", .{ rest, if (rest.len > 0) " " else "" }) catch return;
        }
        const with_file = self.editing == null and self.stagedHere().len > 0;
        if (text.len == 0 and !with_file) return;
        if (self.editing) |id| {
            if (text.len == 0) return;
            const j = self.worker.newJob() catch return;
            const a = j.alloc();
            j.kind = .{ .edit = .{ .channel = a.dupe(u8, ch) catch return, .id = a.dupe(u8, id) catch return, .content = a.dupe(u8, text) catch return } };
            self.worker.submit(j);
            self.cancelReplyEdit();
            self.wipeInput();
            return;
        }
        // comandos locais
        if (std.mem.startsWith(u8, text, "/")) {
            if (self.slashCommand(text)) {
                self.wipeInput();
                return;
            }
        }
        if (with_file) return self.sendStaged(text);
        var nb: [32]u8 = undefined;
        const nonce = self.newNonce(&nb);
        // mostra na hora como pendente
        self.store.insertMessage(.{ ._id = nonce, .channel = ch, .author = self.store.self_id, .content = text, .pending = true }) catch {};
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .send = .{
            .channel = a.dupe(u8, ch) catch return,
            .content = a.dupe(u8, text) catch return,
            .nonce = a.dupe(u8, nonce) catch return,
            .reply = if (self.reply_to) |r| .{ .id = a.dupe(u8, r) catch return, .mention = self.reply_mention } else null,
            .file = null,
        } };
        self.worker.submit(j);
        self.wipeInput();
        self.cancelReplyEdit();
        self.stopTyping();
        self.scroll = 0;
        self.msg_sel = null;
    }

    // ============================================================ notificações

    /// Notificação do sistema para uma mensagem nova (regras em
    /// notif_prefs.shouldNotify). `viewing`: canal aberto e janela com foco.
    fn maybeNotify(self: *App, m: model.Message, mentioned: bool, viewing: bool) void {
        if (!self.cfg.notifications or !self.notifier.available.load(.acquire)) return;
        const ch = self.store.channels.get(m.channel) orelse return;
        const now = sys.nowMs();
        const author = self.store.users.get(m.author);
        const presence: notif_prefs.Presence = blk: {
            const me = self.store.me() orelse break :blk .other;
            const st = me.status orelse break :blk .other;
            const p = st.presence orelse break :blk .other;
            break :blk if (std.mem.eql(u8, p, "Busy")) .busy else if (std.mem.eql(u8, p, "Focus")) .focus else .other;
        };
        if (!notif_prefs.shouldNotify(.{
            .own = std.mem.eql(u8, m.author, self.store.self_id),
            .blocked = if (author) |u| u.isBlocked() else false,
            .viewing = viewing and !self.bg,
            .mentioned = mentioned,
            .saved_notes = ch.kind() == .saved,
            .muted = self.store.notif.isMuted(ch, now),
            .level = self.store.notif.levelFor(ch),
            .presence = presence,
        })) return;

        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const sid = ch.server;
        const who = if (m.masquerade) |mq| mq.name orelse self.store.displayName(m.author, sid) else self.store.displayName(m.author, sid);
        const cname = self.store.channelName(ch);
        const base = switch (ch.kind()) {
            .dm => std.fmt.allocPrint(a, "@{s}", .{who}),
            .group => std.fmt.allocPrint(a, "@{s} - {s}", .{ who, cname }),
            else => std.fmt.allocPrint(a, "@{s} (#{s}, {s})", .{ who, cname, if (sid) |s| if (self.store.server(s)) |sv| sv.name else "?" else "?" }),
        } catch return;
        // conta de fundo: diz de qual conta é
        const title = if (self.bg) std.fmt.allocPrint(a, "[{s}] {s}", .{ if (self.store.me()) |u| u.username else "?", base }) catch base else base;
        const body: []const u8 = if (m.content) |ct|
            views.plainInline(self, a, ct, sid)
        else if (m.system) |sy|
            views.systemText(self, a, sy, sid)
        else if (m.attachments) |at|
            (i18n.allocPrint(a, "enviou {d} anexo{s}", .{ at.len, if (at.len == 1) "" else "s" }) catch "")
        else
            "";
        const t_clean = notify.cleanText(a, title, notify.max_title) catch return;
        const b_clean = notify.cleanText(a, body, notify.max_body) catch return;
        self.notifier.show(self.cur.slot, ch._id, t_clean, b_clean, self.cfg.notify_sound);
    }

    fn openFromNotification(self: *App, slot: u8, channel: []const u8) void {
        if (slot != self.cur.slot) {
            const ct = (if (slot < accounts.max) self.contas[slot] else null) orelse return;
            accounts.switchTo(self, ct);
        }
        _ = c.SDL_RestoreWindow(self.window);
        _ = c.SDL_RaiseWindow(self.window);
        if (self.store.channels.get(channel) == null) return;
        const dup = self.gpa.dupe(u8, channel) catch return;
        defer self.gpa.free(dup);
        self.openChannel(dup);
        self.dirty = true;
    }

    /// Muda e grava as preferências (sincroniza com os outros clientes).
    pub fn saveNotifPrefs(self: *App) void {
        const j = self.worker.newJob() catch return;
        const json = self.store.notif.toJson(j.alloc()) catch return;
        j.kind = .{ .save_notif = .{ .json = json, .ts = sys.nowMs() } };
        self.worker.submit(j);
        self.store.version +%= 1;
        self.dirty = true;
    }

    // ============================================================ autocompletar

    /// Texto do campo com as menções/emojis do autocompletar no formato do fio.
    fn expandedInput(self: *App, a: std.mem.Allocator) []const u8 {
        return complete.expand(a, self.input.slice(), self.comp_maps.items) catch self.input.slice();
    }

    /// Limpa o campo e esquece o que o autocompletar inseriu.
    fn wipeInput(self: *App) void {
        self.input.wipe();
        self.clearCompMaps();
    }

    fn clearCompMaps(self: *App) void {
        for (self.comp_maps.items) |m| {
            self.gpa.free(m.display);
            self.gpa.free(m.raw);
        }
        self.comp_maps.clearRetainingCapacity();
    }

    /// Recalcula a lista se o campo mudou (hash do texto + cursor + canal).
    pub fn refreshCompletion(self: *App) void {
        const text = self.input.slice();
        var h = std.hash.Wyhash.init(self.cur.slot);
        h.update(text);
        h.update(std.mem.asBytes(&self.input.cur));
        h.update(self.sel_channel orelse "");
        h.update(&.{ @intFromBool(self.mode == .insert), @intFromBool(self.focus == .input), @intFromBool(self.screen == .main) });
        const key = h.final();
        if (key == self.comp_key) return;
        self.comp_key = key;
        if (text.len == 0) self.clearCompMaps();
        const active = self.screen == .main and self.mode == .insert and self.focus == .input;
        const tok = if (active) complete.findToken(text, self.input.cur) else null;
        const same = if (tok != null and self.comp_tok != null) tok.?.start == self.comp_tok.?.start else false;
        if (!same) self.comp_sel = 0;
        if (self.comp_dismissed) |d| if (tok == null or tok.?.start != d) {
            self.comp_dismissed = null;
        };
        self.comp_tok = tok;
        _ = self.comp_arena.reset(.retain_capacity);
        self.comp_items = &.{};
        const t = tok orelse return;
        const ch = self.currentChannel();
        const sid = if (ch) |cc| cc.server else null;
        self.comp_items = complete.collect(self.comp_arena.allocator(), &self.store, sid, ch, t) catch &.{};
        if (self.comp_sel >= self.comp_items.len) self.comp_sel = 0;
    }

    pub fn completionVisible(self: *App) bool {
        const t = self.comp_tok orelse return false;
        if (self.comp_items.len == 0) return false;
        if (self.comp_dismissed) |d| if (d == t.start) return false;
        return true;
    }

    /// Teclas da lista do autocompletar (↑↓, Ctrl+N/P, Tab/Enter, Esc).
    /// true = a tecla era da lista.
    fn completionKey(self: *App, key: c.SDL_Keycode, ctrl: bool, shift: bool) bool {
        if (self.mode != .insert or self.focus != .input) return false;
        self.refreshCompletion();
        if (!self.completionVisible()) return false;
        const n = self.comp_items.len;
        switch (key) {
            c.SDLK_UP => self.comp_sel = (self.comp_sel + n - 1) % n,
            c.SDLK_DOWN => self.comp_sel = (self.comp_sel + 1) % n,
            c.SDLK_TAB => self.acceptCompletion(self.comp_sel, false),
            c.SDLK_RETURN, c.SDLK_KP_ENTER => {
                if (shift) return false;
                self.acceptCompletion(self.comp_sel, true);
            },
            c.SDLK_ESCAPE => self.comp_dismissed = self.comp_tok.?.start,
            c.SDLK_n => {
                if (!ctrl) return false;
                self.comp_sel = (self.comp_sel + 1) % n;
            },
            c.SDLK_p => {
                if (!ctrl) return false;
                self.comp_sel = (self.comp_sel + n - 1) % n;
            },
            else => return false,
        }
        self.dirty = true;
        return true;
    }

    /// Troca o token pelo item escolhido (mais um espaço).
    /// `run`: Enter num comando sem argumento já executa (Tab só completa).
    pub fn acceptCompletion(self: *App, i: usize, execute: bool) void {
        if (i >= self.comp_items.len) return;
        const it = self.comp_items[i];
        const t = self.comp_tok orelse return;
        if (it.cmd) |cmd| if (execute and commands.info(cmd).arg == null) {
            self.wipeInput();
            self.comp_key = 0;
            self.runCommandArg(cmd, "");
            return;
        };
        const in = &self.input;
        if (t.end > in.buf.items.len or t.start > t.end) return;
        in.buf.replaceRange(self.gpa, t.start, t.end - t.start, &.{}) catch return;
        in.cur = t.start;
        in.insert(it.insert);
        in.insert(" ");
        if (it.raw) |raw| self.addCompMap(it.insert, raw);
        self.comp_key = 0;
        self.dirty = true;
    }

    /// Guarda display → fio. Mesmo texto para outro alvo (dois "@Ana"
    /// diferentes): o último vence — limitação aceita do campo em texto puro.
    fn addCompMap(self: *App, display: []const u8, raw: []const u8) void {
        for (self.comp_maps.items) |*m| if (std.mem.eql(u8, m.display, display)) {
            const nr = self.gpa.dupe(u8, raw) catch return;
            self.gpa.free(m.raw);
            m.raw = nr;
            return;
        };
        const d = self.gpa.dupe(u8, display) catch return;
        const r = self.gpa.dupe(u8, raw) catch {
            self.gpa.free(d);
            return;
        };
        self.comp_maps.append(self.gpa, .{ .display = d, .raw = r }) catch {
            self.gpa.free(d);
            self.gpa.free(r);
        };
    }

    /// `/nome argumento`: comandos do registro (commands.zig). Devolve false
    /// se não é comando (aí a mensagem vai como texto, ex. "/" no começo).
    fn slashCommand(self: *App, text: []const u8) bool {
        var it = std.mem.tokenizeScalar(u8, text[1..], ' ');
        const name = it.next() orelse return false;
        const rest = std.mem.trim(u8, it.rest(), " ");
        const cmd = commands.fromSlash(name) orelse return false;
        self.runCommandArg(cmd, rest);
        return true;
    }

    /// Prompt e `/anexar`: o digitado passa por paths.cleanTyped ("~/" do
    /// prompt antes de caminho absoluto, aspas, "\\ ").
    fn attachTyped(self: *App, raw: []const u8) void {
        const t = paths_mod.cleanTyped(self.fa(), raw) catch return self.badPathNotice(raw);
        self.attachFile(t);
    }

    /// Prompt / `/anexar` / arrastar: lê o arquivo (até 20 MB) e pede confirmação.
    pub fn attachFile(self: *App, raw_path: []const u8) void {
        std.log.debug("anexar: {d} bytes recebidos", .{raw_path.len});
        const local = (paths_mod.fromFileUri(self.fa(), raw_path) catch null) orelse
            return self.badPathNotice(raw_path);
        const path = paths_mod.expandUser(self.fa(), self.paths.home, local) catch
            return self.badPathNotice(raw_path);
        const data = paths_mod.readLimited(self.io, self.gpa, path, max_upload) catch |err| {
            self.setNotice("não li {s}: {s}", .{ std.fs.path.basename(path), switch (err) {
                error.StreamTooLong => i18n.tr("maior que 20 MB"),
                error.FileNotFound => i18n.tr("não existe"),
                error.IsDir => i18n.tr("é um diretório"),
                error.AccessDenied => i18n.tr("sem permissão"),
                else => @errorName(err),
            } }, true);
            return;
        };
        self.stageBytes(std.fs.path.basename(path), data);
    }

    /// Arquivo solto na janela: anexa no canal aberto. Com o prompt de anexo
    /// aberto, ele é fechado; com outra janela por cima, só avisa (antes o
    /// arquivo era ignorado em silêncio).
    fn onDrop(self: *App, path: []const u8) void {
        if (self.screen != .main) return;
        if (self.overlay == .prompt and self.prompt != null and self.prompt.? == .attach_file) self.closeOverlay();
        if (self.overlay != .none) return self.setNotice("feche a janela aberta (Esc) para anexar o arquivo", .{}, true);
        self.attachFile(path);
    }

    /// "caminho inválido" mostrando o que chegou (higienizado e cortado), para
    /// dar para saber o que o arrastar/colar entregou.
    fn badPathNotice(self: *App, raw: []const u8) void {
        const shown = width.sanitizeMax(self.fa(), raw, 80) catch "";
        self.setNotice("caminho inválido ({d} bytes): \"{s}\"", .{ raw.len, shown }, true);
    }

    /// Guarda os bytes (fica dono de `data`) e pede a prévia se for imagem.
    /// O anexo fica pendente acima do campo: dá para
    /// escrever o texto da mensagem e o Enter envia os dois juntos.
    pub fn stageBytes(self: *App, name: []const u8, data: []u8) void {
        const ch_id = self.sel_channel orelse {
            self.gpa.free(data);
            return self.setNotice("abra um canal antes de anexar", .{}, true);
        };
        if (data.len == 0 or data.len > max_upload) {
            self.gpa.free(data);
            return self.setNotice("arquivo vazio ou maior que 20 MB", .{}, true);
        }
        // anexos de outro canal ficam para trás; acima do limite, recusa
        if (self.staged.items.len > 0 and !std.mem.eql(u8, self.staged.items[0].channel, ch_id)) self.dropStaged();
        if (self.staged.items.len >= max_attachments) {
            self.gpa.free(data);
            return self.setNotice("no máximo {d} anexos por mensagem", .{max_attachments}, true);
        }
        // nome sem controle/bidi (aparece na tela e no multipart)
        var nb: [64]u8 = undefined;
        var n: usize = 0;
        var it: width.Iter = .{ .s = name };
        while (it.next()) |cp| {
            if (width.isDangerous(cp)) continue;
            var tmp: [8]u8 = undefined;
            const u = width.encode(cp, &tmp) catch continue;
            if (n + u.len > nb.len) break;
            @memcpy(nb[n..][0..u.len], u);
            n += u.len;
        }
        const safe = if (n > 0) nb[0..n] else "arquivo";
        var st: Staged = .{
            .name = self.gpa.dupe(u8, safe) catch return self.gpa.free(data),
            .data = data,
            .channel = self.gpa.dupe(u8, ch_id) catch return self.gpa.free(data),
            .id = @splat(0),
            .image = media_mod.isImageBytes(data),
        };
        var r: [6]u8 = undefined;
        self.io.random(&r);
        _ = std.fmt.bufPrint(st.id[0..12], "{x}", .{r}) catch {};
        self.staged.append(self.gpa, st) catch {
            self.gpa.free(st.name);
            self.gpa.free(st.data);
            self.gpa.free(st.channel);
            return;
        };
        if (st.image) self.media.previewLocal(st.idSlice(), data);
        var sb: [32]u8 = undefined;
        if (self.screen == .main and self.overlay == .none) self.focusInput();
        self.setNotice("{s} ({s}) anexado ({d}/{d}) — escreva o texto e Enter envia", .{ st.name, sys.fmtSize(&sb, data.len), self.staged.items.len, max_attachments }, false);
    }

    /// Anexos pendentes do canal aberto (vazio se forem de outro canal).
    pub fn stagedHere(self: *App) []Staged {
        const items = self.staged.items;
        const ch = self.sel_channel orelse return &.{};
        if (items.len == 0 or !std.mem.eql(u8, items[0].channel, ch)) return &.{};
        return items;
    }

    /// Tira um anexo pendente: `idx` (✕) ou o último (Backspace com o campo vazio).
    pub fn unstage(self: *App, idx: ?usize) void {
        const here = self.stagedHere();
        if (here.len == 0) return;
        const i = @min(idx orelse here.len - 1, here.len - 1);
        const st = self.staged.orderedRemove(i);
        self.setNotice("anexo {s} removido", .{st.name}, false);
        freeStaged(self.gpa, st);
    }

    fn freeStaged(gpa: std.mem.Allocator, st: Staged) void {
        gpa.free(st.name);
        gpa.free(st.data);
        gpa.free(st.channel);
    }

    fn dropStaged(self: *App) void {
        for (self.staged.items) |st| freeStaged(self.gpa, st);
        self.staged.clearRetainingCapacity();
    }

    /// Enter com anexo pendente: mensagem pendente + upload no worker (com
    /// progresso). `caption` é o texto do campo (pode ser vazio).
    fn sendStaged(self: *App, caption: []const u8) void {
        const list = self.stagedHere();
        if (list.len == 0) return;
        defer self.dropStaged();
        const st = list[0];
        var nb: [32]u8 = undefined;
        const nonce = self.newNonce(&nb);
        var pend: [max_attachments]model.File = undefined;
        for (list[0..@min(list.len, max_attachments)], 0..) |x, i| pend[i] = .{ ._id = "", .filename = x.name };
        self.store.insertMessage(.{ ._id = nonce, .channel = st.channel, .author = self.store.self_id, .content = if (caption.len > 0) caption else null, .pending = true, .attachments = pend[0..@min(list.len, max_attachments)] }) catch {};
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        const ups = a.alloc(worker_mod.Upload, @min(list.len, max_attachments)) catch return;
        for (ups, list[0..ups.len]) |*u, x| u.* = .{
            .name = a.dupe(u8, x.name) catch return,
            .data = a.dupe(u8, x.data) catch return,
        };
        j.kind = .{ .send = .{
            .channel = a.dupe(u8, st.channel) catch return,
            .content = a.dupe(u8, caption) catch return,
            .nonce = a.dupe(u8, nonce) catch return,
            .reply = if (self.reply_to) |r| .{ .id = a.dupe(u8, r) catch return, .mention = self.reply_mention } else null,
            .file = null,
            .uploads = ups,
        } };
        self.worker.submit(j);
        self.wipeInput();
        self.cancelReplyEdit();
        self.stopTyping();
        self.scroll = 0;
        self.msg_sel = null;
        self.upload_nonce_len = @min(nonce.len, self.upload_nonce.len);
        @memcpy(self.upload_nonce[0..self.upload_nonce_len], nonce[0..self.upload_nonce_len]);
        // várias: "foto.png +2" na barra de progresso
        const label = if (ups.len > 1) std.fmt.allocPrint(self.fa(), "{s} +{d}", .{ st.name, ups.len - 1 }) catch st.name else st.name;
        self.upload_name_len = @min(label.len, self.upload_name.len);
        @memcpy(self.upload_name[0..self.upload_name_len], label[0..self.upload_name_len]);
        self.setNotice("enviando {s}…", .{label}, false);
    }

    /// Ctrl+V: a thread de clipboard.zig olha os tipos e devolve imagem,
    /// arquivo copiado ou "cola o texto" (evento clipboard_*).
    fn pasteSmart(self: *App) void {
        if (self.sel_channel == null) return self.paste(&self.input);
        clipboard.pasteAsync(self.gpa, self.sink(), self.env.get("WAYLAND_DISPLAY") != null) catch self.paste(&self.input);
    }

    /// Tab no prompt de anexo: completa o caminho (como num shell).
    fn completeAttachPath(self: *App) void {
        const typed = self.overlay_input.slice();
        const a = self.fa();
        const full = paths_mod.expandUser(a, self.paths.home, if (typed.len > 0) typed else "~/") catch return;
        const ends_slash = typed.len > 0 and typed[typed.len - 1] == '/';
        const dir = if (ends_slash) full else std.fs.path.dirname(full) orelse "/";
        const base = if (ends_slash) "" else std.fs.path.basename(full);
        var d = std.Io.Dir.cwd().openDir(self.io, dir, .{ .iterate = true }) catch return self.setNotice("diretório não existe: {s}", .{dir}, true);
        defer d.close(self.io);
        var names: std.ArrayList([]const u8) = .empty;
        var kinds: std.ArrayList(bool) = .empty; // é diretório?
        var it = d.iterate();
        while (it.next(self.io) catch null) |e| {
            if (names.items.len >= 2000) break;
            names.append(a, a.dupe(u8, e.name) catch break) catch break;
            kinds.append(a, e.kind == .directory) catch break;
        }
        const r = sys.completeName(names.items, base);
        if (r.matches == 0) return self.setNotice("nada começa com \"{s}\"", .{base}, true);
        // mantém o que foi digitado antes do último componente (inclusive "~/")
        const head_len = if (ends_slash) typed.len else (std.mem.findScalarLast(u8, typed, '/') orelse return) + 1;
        const slash: []const u8 = if (r.only) |i| (if (kinds.items[i]) "/" else "") else "";
        const out = std.fmt.allocPrint(a, "{s}{s}{s}", .{ typed[0..head_len], r.common, slash }) catch return;
        self.overlay_input.set(out);
        if (r.matches > 1) self.setNotice("{d} opções começam com \"{s}\"", .{ r.matches, r.common }, false);
    }

    pub fn setStatus(self: *App, presence: []const u8, text: ?[]const u8) void {
        const valid = [_][]const u8{ "Online", "Idle", "Focus", "Busy", "Invisible" };
        var p: []const u8 = "Online";
        for (valid) |v| if (std.ascii.eqlIgnoreCase(v, presence)) {
            p = v;
        };
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .status = .{ .presence = a.dupe(u8, p) catch return, .text = if (text) |t| a.dupe(u8, t) catch null else null } };
        self.worker.submit(j);
    }

    /// Põe ou tira a minha reação `e` (emoji unicode ou id de emoji do servidor).
    /// A tela muda quando o servidor confirma pelo Bonfire.
    pub fn toggleReaction(self: *App, channel: []const u8, id: []const u8, e: []const u8) void {
        const m = self.store.message(channel, id) orelse return self.setNotice("a mensagem não existe mais", .{}, true);
        if (m.pending or m.failed) return self.setNotice("essa mensagem ainda não chegou ao servidor", .{}, true);
        // se já está na mensagem, usa a chave de lá: ❤ e ❤️ são a mesma reação
        // na tela, mas para o servidor só o texto idêntico soma ou tira
        const list = emoji.shown(self.fa(), m) catch m.reactions;
        const there: ?*const model.Reaction = for (list) |*r| {
            if (emoji.same(r.emoji, e)) break r;
        } else null;
        const have = if (there) |r| emoji.hasUser(r.users, self.store.self_id) else false;
        if (there == null and m.reactions.len >= emoji.max_reactions) return self.setNotice("essa mensagem já tem {d} reações diferentes, o máximo do Stoat", .{emoji.max_reactions}, true);
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .react = .{
            .channel = a.dupe(u8, channel) catch return,
            .id = a.dupe(u8, id) catch return,
            .emoji = a.dupe(u8, if (there) |r| r.emoji else e) catch return,
            .add = !have,
        } };
        self.worker.submit(j);
        if (!have) self.noteEmoji(e);
    }

    /// Emoji escolhido no seletor → no cursor do campo.
    pub fn insertEmoji(self: *App, e: []const u8) void {
        const in = &self.input;
        if (self.store.emojis.get(e)) |x| {
            const a = self.fa();
            const display = std.fmt.allocPrint(a, ":{s}:", .{x.name}) catch return;
            const raw = std.fmt.allocPrint(a, ":{s}:", .{e}) catch return;
            // colado numa palavra, o :nome: não seria trocado pelo id no envio
            if (in.cur > 0 and complete.isWordByte(in.buf.items[in.cur - 1])) in.insert(" ");
            in.insert(display);
            self.addCompMap(display, raw);
        } else {
            if (emoji.needsSeparator(e)) in.insert("\u{200C}");
            in.insert(e);
        }
        self.noteEmoji(e);
        self.noteTyping();
        self.comp_key = 0;
        self.dirty = true;
    }

    /// Emoji usado: vai para o começo dos recentes (gravados ao sair).
    fn noteEmoji(self: *App, e: []const u8) void {
        const old = self.cfg.recent_emojis orelse &.{};
        var list: [emojipicker.max_recent][]const u8 = undefined;
        list[0] = for (old) |x| {
            if (std.mem.eql(u8, x, e)) break x;
        } else self.cfg_arena.allocator().dupe(u8, e) catch return;
        var n: usize = 1;
        for (old) |x| {
            if (n == list.len) break;
            if (emoji.same(x, e)) continue;
            list[n] = x;
            n += 1;
        }
        self.recent_emojis = list;
        self.cfg.recent_emojis = self.recent_emojis[0..n];
    }

    fn startEditLast(self: *App) void {
        const list = self.currentMessages();
        var i = list.len;
        while (i > 0) {
            i -= 1;
            const m = list[i];
            if (std.mem.eql(u8, m.author, self.store.self_id) and !m.pending and m.system == null) {
                self.msg_sel = list.len - 1 - i;
                self.reveal_sel = true;
                self.startEdit();
                return;
            }
        }
    }

    fn startEdit(self: *App) void {
        const m = self.selectedMessage() orelse return;
        if (!std.mem.eql(u8, m.author, self.store.self_id) or m.pending) return;
        self.cancelReplyEdit();
        self.editing = self.gpa.dupe(u8, m._id) catch return;
        self.input.set(m.content orelse "");
        self.focusInput();
    }

    fn startReply(self: *App) void {
        const m = self.selectedMessage() orelse return;
        if (m.pending) return;
        self.cancelReplyEdit();
        self.reply_to = self.gpa.dupe(u8, m._id) catch return;
        self.reply_mention = true;
        self.focusInput();
    }

    pub fn focusInput(self: *App) void {
        self.focus = .input;
        self.mode = .insert;
    }

    pub const Panel = enum { servers, channels, members };

    fn panelFlag(self: *App, p: Panel) *bool {
        const L = &self.theme.layout;
        return switch (p) {
            .servers => &L.show_servers,
            .channels => &L.show_channels,
            .members => &L.show_members,
        };
    }

    /// Recolhe ou mostra um painel lateral (Alt+S/H/B, clique na barra de
    /// status). O foco não fica num painel que sumiu. Vai junto no theme.json.
    pub fn togglePanel(self: *App, p: Panel) void {
        const f = self.panelFlag(p);
        f.* = !f.*;
        self.fixPanelFocus();
    }

    /// Alt+Z: só o chat. Com algum painel à mostra, recolhe todos (lembrando
    /// quais eram); com todos recolhidos, traz de volta os de antes.
    pub fn toggleZen(self: *App) void {
        const all = [_]Panel{ .servers, .channels, .members };
        var any = false;
        for (all) |p| any = any or self.panelFlag(p).*;
        if (any) {
            for (all, &self.zen_saved) |p, *sv| {
                sv.* = self.panelFlag(p).*;
                self.panelFlag(p).* = false;
            }
        } else {
            var none = true;
            for (self.zen_saved) |sv| none = none and !sv;
            for (all, self.zen_saved) |p, sv| self.panelFlag(p).* = sv or none;
        }
        self.fixPanelFocus();
    }

    fn fixPanelFocus(self: *App) void {
        const L = &self.theme.layout;
        const gone = switch (self.focus) {
            .servers => !L.show_servers,
            .channels => !L.show_channels,
            .members => !L.show_members,
            else => false,
        };
        if (gone) self.focusInput();
    }

    /// Tela da call no lugar do chat (canal de voz aberto).
    pub fn openStage(self: *App) void {
        if (!self.currentIsVoice()) return;
        self.focus = .voice_panel;
        self.mode = .normal;
        if (self.voice_sel == null and self.voiceParticipants().len > 0) self.voice_sel = 0;
    }

    /// Abre (ou cria) a DM com alguém.
    pub fn openDmWith(self: *App, uid: []const u8) void {
        if (std.mem.eql(u8, uid, self.store.self_id)) return;
        const j = self.worker.newJob() catch return;
        j.kind = .{ .open_dm = j.alloc().dupe(u8, uid) catch return };
        self.worker.submit(j);
    }

    /// Põe a menção no campo de texto do canal aberto.
    pub fn mentionUser(self: *App, uid: []const u8) void {
        const ch = self.currentChannel() orelse return;
        if (!ch.hasChat()) return self.setNotice("este canal não tem chat de texto", .{}, true);
        var b: [48]u8 = undefined;
        const m = std.fmt.bufPrint(&b, "<@{s}> ", .{uid}) catch return;
        self.focusInput();
        self.input.insert(m);
    }

    fn openLinks(self: *App) void {
        const m = self.selectedMessage() orelse return;
        self.clearLinks();
        const a = self.fa();
        if (m.content) |ct| {
            const l = markdown.collectLinks(a, ct) catch &.{};
            for (l) |u| self.links.append(self.gpa, self.gpa.dupe(u8, u) catch continue) catch {};
        }
        if (self.autumn_url) |au| for (m.attachments orelse &.{}) |f| {
            if (f._id.len == 0) continue;
            const u = std.fmt.allocPrint(self.gpa, "{s}/{s}/{s}", .{ std.mem.trimEnd(u8, au, "/"), f.tag, f._id }) catch continue;
            self.links.append(self.gpa, u) catch self.gpa.free(u);
        };
        if (self.links.items.len == 0) {
            self.setNotice("nenhum link ou anexo nessa mensagem", .{}, false);
            return;
        }
        self.openOverlay(.links);
    }

    fn clearLinks(self: *App) void {
        for (self.links.items) |l| self.gpa.free(l);
        self.links.clearRetainingCapacity();
    }

    fn copySelected(self: *App) void {
        const m = self.selectedMessage() orelse return;
        const s = std.fmt.allocPrintSentinel(self.fa(), "{s}", .{m.content orelse ""}, 0) catch return;
        _ = c.SDL_SetClipboardText(s.ptr);
        self.setNotice("mensagem copiada", .{}, false);
    }

    // ================================================================ voz

    pub fn currentIsVoice(self: *App) bool {
        const ch = self.currentChannel() orelse return false;
        return ch.kind() == .voice;
    }

    /// Está na chamada (ou entrando) do canal aberto?
    pub fn inVoiceHere(self: *App) bool {
        const vc = self.voice_channel orelse return false;
        const id = self.sel_channel orelse return false;
        return std.mem.eql(u8, vc, id);
    }

    /// Alt+J: entra na chamada do canal de voz aberto.
    pub fn joinVoiceHere(self: *App) void {
        if (!self.currentIsVoice()) return self.setNotice("abra um canal de voz para entrar na chamada", .{}, false);
        self.joinVoice(self.sel_channel.?);
    }

    /// Botão / Enter no painel: entra ou sai da chamada do canal aberto.
    pub fn toggleVoiceHere(self: *App) void {
        if (self.inVoiceHere()) self.leaveVoice() else self.joinVoiceHere();
    }

    fn joinVoice(self: *App, channel: []const u8) void {
        if (self.voice_channel) |vc| if (std.mem.eql(u8, vc, channel)) return;
        self.leaveVoice();
        self.clearVoiceError();
        self.voice_channel = self.gpa.dupe(u8, channel) catch return;
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        j.kind = .{ .join_call = .{
            .channel = a.dupe(u8, channel) catch return,
            .nodes = blk: {
                const ns = a.alloc(model.VoiceNode, self.voice_nodes.items.len) catch return;
                for (self.voice_nodes.items, ns) |n, *d| d.* = .{
                    .name = a.dupe(u8, n.name) catch return,
                    .public_url = a.dupe(u8, n.public_url) catch return,
                };
                break :blk ns;
            },
        } };
        self.worker.submit(j);
        self.setNotice("voz: pedindo acesso ao canal…", .{}, false);
    }

    /// Encerra a tentativa/chamada e guarda o motivo (mostrado na barra de
    /// status e no canal até a próxima tentativa — o notice some em 8 s).
    fn voiceFailed(self: *App, channel: ?[]const u8, reason: []const u8) void {
        self.clearVoiceError();
        const why = if (reason.len > 0) reason else i18n.tr("falha desconhecida");
        self.voice_error = self.gpa.dupe(u8, why) catch null;
        if (channel) |ch| self.voice_error_channel = self.gpa.dupe(u8, ch) catch null;
        // sem notice: o selo "✗ voz: …" da barra de status já mostra o motivo
        if (self.voice_error == null) self.setNotice("voz: {s}", .{why}, true);
        self.leaveVoice();
    }

    fn freeVoiceNodes(self: *App) void {
        for (self.voice_nodes.items) |n| {
            self.gpa.free(n.name);
            self.gpa.free(n.public_url);
        }
        self.voice_nodes.clearRetainingCapacity();
    }

    pub fn clearVoiceError(self: *App) void {
        if (self.voice_error) |x| self.gpa.free(x);
        if (self.voice_error_channel) |x| self.gpa.free(x);
        self.voice_error = null;
        self.voice_error_channel = null;
    }

    fn startVoice(self: *App, channel: []const u8, url: []const u8, token: []const u8) void {
        const vc = self.voice_channel orelse return;
        if (!std.mem.eql(u8, vc, channel)) return;
        // push-to-talk: começa sempre mudo (abre só com a tecla segurada)
        self.voice_muted = self.cfg.join_muted or self.pttMode();
        self.voice_deafened = false;
        self.voice_ptt_held = false;
        self.voice_sel = null;
        var vols: std.ArrayList(voice.UserVolume) = .empty;
        if (self.cfg.user_volumes) |m| {
            var it = m.map.iterator();
            while (it.next()) |e| vols.append(self.fa(), .{ .id = e.key_ptr.*, .pct = @min(e.value_ptr.*, audio_settings.max_pct) }) catch {};
        }
        self.voice = voice.Session.create(self.gpa, self.io, self.sink(), url, token, .{
            .muted = self.voice_muted,
            .mic_gain = @min(self.cfg.mic_gain, audio_settings.max_pct),
            .out_volume = @min(self.cfg.out_volume, audio_settings.max_pct),
            .mic_device = self.cfg.mic_device,
            .out_device = self.cfg.out_device,
            .user_volumes = vols.items,
        }) catch |err| {
            self.voiceFailed(channel, @errorName(err));
            return;
        };
        self.setNotice("voz: conectando ao servidor de voz…", .{}, false);
    }

    pub fn leaveVoice(self: *App) void {
        self.clearVideos();
        self.screen_cancel.store(true, .release); // portal aberto: desiste
        if (self.voice) |v| v.destroy();
        self.voice = null;
        self.voice_connected = false;
        if (self.voice_channel) |vc| self.gpa.free(vc);
        self.voice_channel = null;
        self.clearSpeaking();
    }

    // ---------------------------------------------------------------- vídeo da call
    //
    // Cada vídeo é um cartão da tela da call (ui/callview.zig): a câmera fica
    // no cartão da pessoa e a tela transmitida num cartão separado. Quem
    // desenha chama `tileVideo` para cada cartão visível; depois do desenho,
    // `finishVideos` desassina o que não apareceu no frame (saiu da tela,
    // trocou de canal, foi para o chat) — nada é decodificado à toa.

    fn clearVideos(self: *App) void {
        self.dropVideos();
        var it = self.voice_videos.iterator();
        while (it.next()) |e| {
            self.gpa.free(e.key_ptr.*);
            deep.free(self.gpa, []model.VideoTrack, e.value_ptr.*);
        }
        self.voice_videos.clearRetainingCapacity();
    }

    /// Solta tudo que está sendo assistido (a sessão de voz pode já ter ido).
    fn dropVideos(self: *App) void {
        for (&self.watched) |*w| {
            if (w.sid_len > 0) if (self.voice) |v| v.unwatch(w.sid());
            w.* = .{};
        }
        for (&self.demos) |*d| if (d.*) |x| {
            x.destroy(self.gpa);
            d.* = null;
        };
        if (self.voice) |v| for ([_]VoiceVideoKind{ .screen, .camera }) |k| {
            _ = v.videoPreview(k, false);
        };
        self.preview_on = @splat(false);
        self.preview_keep = @splat(false);
        self.media.clearVideos();
        self.restoreStage();
    }

    fn onVoiceVideo(self: *App, identity: []const u8, tracks: []const model.VideoTrack) void {
        if (self.voice_videos.fetchRemove(identity)) |kv| {
            self.gpa.free(kv.key);
            deep.free(self.gpa, []model.VideoTrack, kv.value);
        }
        if (tracks.len > 0) put: {
            const k = self.gpa.dupe(u8, identity) catch break :put;
            const v = deep.clone(self.gpa, []model.VideoTrack, @constCast(tracks)) catch {
                self.gpa.free(k);
                break :put;
            };
            self.voice_videos.put(self.gpa, k, v) catch {
                self.gpa.free(k);
                deep.free(self.gpa, []model.VideoTrack, v);
            };
        }
    }

    /// Trilha de câmera ou de tela de alguém da call (a minha: só o tamanho).
    pub fn userTrack(self: *App, uid: []const u8, screen: bool) ?model.VideoTrack {
        if (self.demoTrack(uid, screen)) |t| return t;
        if (std.mem.eql(u8, uid, self.store.self_id)) {
            const v = self.voice orelse return null;
            const st = v.videoStats(if (screen) .screen else .camera) orelse return null;
            return .{ .sid = "", .width = st.w, .height = st.h, .source = if (screen) .screen else .camera };
        }
        const ts = self.voice_videos.get(uid) orelse return null;
        for (ts) |t| if ((t.source == .screen) == screen) return t;
        return null;
    }

    /// Demo (debug, TOCA_DEMO_VIDEO=1): a 1ª pessoa da call do canal aberto
    /// "tem" tela e câmera; a 2ª, câmera.
    fn demoTrack(self: *App, uid: []const u8, screen: bool) ?model.VideoTrack {
        if (!demovideo.enabled or self.env.get("TOCA_DEMO_VIDEO") == null) return null;
        const ps = self.voiceParticipants();
        const idx: usize = for (ps, 0..) |p, i| {
            if (std.mem.eql(u8, p.id, uid)) break i;
        } else return null;
        const k: usize = if (idx == 0) (if (screen) 0 else 1) else if (idx == 1 and !screen) 2 else return null;
        return .{ .sid = demovideo.sids[k], .width = 1280, .height = 720, .source = if (screen) .screen else .camera };
    }

    fn demoNotify(ctx: *anyopaque) void {
        const self: *App = @ptrCast(@alignCast(ctx));
        const e = ev.Event.create(self.gpa) catch return;
        e.kind = .{ .video_frame = {} };
        self.sink().post(e);
    }

    fn slotInfo(self: *App, id: []const u8, failed: bool) TileVideo {
        if (failed) return .{ .state = .failed };
        const sl = self.media.video(id) orelse return .{ .state = .loading };
        if (sl.tex == null) return .{ .state = .loading };
        return .{ .state = .ready, .key = sl.key(), .w = sl.w, .h = sl.h, .fps = sl.fps };
    }

    /// Chamado pelo desenho de cada cartão com vídeo: assina a trilha (se
    /// ainda não), pede ao SFU um tamanho de acordo com o cartão (`px_w`,
    /// largura em pixels) e copia o quadro novo para a textura.
    pub fn tileVideo(self: *App, uid: []const u8, screen: bool, px_w: i32) TileVideo {
        const t = self.userTrack(uid, screen) orelse return .{};
        if (demovideo.enabled) for (demovideo.sids, 0..) |ds, i| if (std.mem.eql(u8, ds, t.sid)) {
            if (self.demos[i] == null) self.demos[i] = demovideo.Demo.create(self.gpa, ds, .{ .ctx = self, .f = demoNotify }) catch return .{ .state = .failed };
            self.demo_keep[i] = true;
            const st = self.demos[i].?.stream;
            self.media.updateVideo(ds, st);
            return self.slotInfo(ds, st.failed.load(.acquire));
        };
        const v = self.voice orelse return .{ .state = .need_join };
        if (std.mem.eql(u8, uid, self.store.self_id)) {
            // a minha: prévia do que os outros veem (o quadro já codificado)
            if (!self.cfg.screen_preview) return .{ .state = .off };
            const kind: VoiceVideoKind = if (screen) .screen else .camera;
            const pv = v.videoPreview(kind, true) orelse return .{};
            const ki: usize = @backingInt(kind);
            self.preview_keep[ki] = true;
            self.preview_on[ki] = true;
            const id = if (screen) "eu:tela" else "eu:camera";
            self.media.updateVideo(id, pv);
            return self.slotInfo(id, false);
        }
        if (!t.vp8) return .{ .state = .unsupported };
        if (t.sid.len == 0 or t.sid.len > 64) return .{};
        // cartão pequeno pede pouco: o SFU manda a camada que couber
        const tier: u8 = if (px_w <= 480) 0 else if (px_w <= 960) 1 else 2;
        const dims = [_][2]u32{ .{ 480, 270 }, .{ 960, 540 }, .{ 1920, 1080 } };
        const w: *Watched = for (&self.watched) |*x| {
            if (x.sid_len > 0 and std.mem.eql(u8, x.sid(), t.sid)) break x;
        } else new: {
            const free = for (&self.watched) |*x| {
                if (x.sid_len == 0) break x;
            } else return .{ .state = .limit };
            v.watch(t.sid, dims[tier][0], dims[tier][1]) catch |e| return .{ .state = if (e == error.TooManyStreams) .limit else .failed };
            @memcpy(free.sid_buf[0..t.sid.len], t.sid);
            free.sid_len = @intCast(t.sid.len);
            free.tier = tier;
            break :new free;
        };
        w.keep = true;
        if (w.tier != tier) {
            w.tier = tier;
            v.setWatchSize(t.sid, dims[tier][0], dims[tier][1]);
        }
        const st = v.stream(t.sid) orelse return .{ .state = .loading };
        self.media.updateVideo(t.sid, st);
        return self.slotInfo(t.sid, st.failed.load(.acquire));
    }

    /// Depois do desenho: para o que nenhum cartão pediu neste frame.
    fn finishVideos(self: *App) void {
        for (&self.watched) |*w| {
            if (w.sid_len > 0 and !w.keep) {
                if (self.voice) |v| v.unwatch(w.sid());
                w.* = .{};
            }
            w.keep = false;
        }
        for (&self.demos, &self.demo_keep) |*d, *keep| {
            if (!keep.*) if (d.*) |x| {
                x.destroy(self.gpa);
                d.* = null;
            };
            keep.* = false;
        }
        for ([_]VoiceVideoKind{ .screen, .camera }) |k| {
            const ki: usize = @backingInt(k);
            if (self.preview_on[ki] and !self.preview_keep[ki]) {
                if (self.voice) |v| _ = v.videoPreview(k, false);
                self.preview_on[ki] = false;
            }
            self.preview_keep[ki] = false;
        }
        self.media.sweepVideos();
    }

    /// O vídeo meu que está ligado: tela antes da câmera.
    pub fn myVideoKind(self: *App) ?VoiceVideoKind {
        const v = self.voice orelse return null;
        if (v.videoOn(.screen)) return .screen;
        if (v.videoOn(.camera)) return .camera;
        return null;
    }

    /// P / botão: liga ou desliga a prévia do que eu transmito (e lembra).
    pub fn toggleScreenPreview(self: *App) void {
        self.cfg.screen_preview = !self.cfg.screen_preview;
        self.saveConfig();
        self.setNotice("prévia da sua transmissão {s}", .{if (self.cfg.screen_preview) i18n.tr("ligada") else i18n.tr("desligada")}, false);
    }

    // ---- maximizar / foco de um cartão

    pub fn callMaxUid(self: *const App) ?[]const u8 {
        return if (self.call_max_len == 0) null else self.call_max_buf[0..self.call_max_len];
    }

    pub fn isMaximized(self: *const App, uid: []const u8, screen: bool) bool {
        const m = self.callMaxUid() orelse return false;
        return self.call_max_screen == screen and std.mem.eql(u8, m, uid);
    }

    fn setCallMax(self: *App, uid: []const u8, screen: bool) void {
        if (uid.len == 0 or uid.len > self.call_max_buf.len) return;
        @memcpy(self.call_max_buf[0..uid.len], uid);
        self.call_max_len = @intCast(uid.len);
        self.call_max_screen = screen;
    }

    /// Volta à grade normal (nada maximizado nem em foco).
    pub fn restoreStage(self: *App) void {
        self.call_max_len = 0;
        self.call_focus = false;
    }

    /// M / duplo clique: o cartão fica grande e os outros numa faixa embaixo.
    pub fn maximizeTile(self: *App, uid: []const u8, screen: bool) void {
        if (self.isMaximized(uid, screen) and !self.call_focus) return self.restoreStage();
        self.setCallMax(uid, screen);
        self.call_focus = false;
        self.openStage();
        callview.selectTile(self, uid, screen);
    }

    /// F: só este cartão, na área toda (F de novo volta para onde estava).
    pub fn focusTile(self: *App, uid: []const u8, screen: bool) void {
        if (self.call_focus and self.isMaximized(uid, screen)) return self.restoreStage();
        self.setCallMax(uid, screen);
        self.call_focus = true;
        self.openStage();
        callview.selectTile(self, uid, screen);
    }

    // ---------------------------------------------------------------- transmitir a tela

    pub fn sharingScreen(self: *App) bool {
        const v = self.voice orelse return false;
        return v.sharingScreen();
    }

    pub fn screenOpening(self: *App) bool {
        return self.screen_thread != null;
    }

    /// Alt+T / botão: começa ou para de transmitir a tela (720p30).
    pub fn toggleScreenShare(self: *App) void {
        const v = self.voice orelse return self.setNotice("entre na call (Alt+J) para transmitir a tela", .{}, true);
        if (v.sharingScreen()) {
            v.stopScreen();
            return self.setNotice("parou de transmitir a tela", .{}, false);
        }
        if (self.screen_thread != null) return self.setNotice("escolha a tela ou janela no seletor do sistema…", .{}, false);
        if (!self.voice_connected) return self.setNotice("espere a call conectar", .{}, false);
        self.screen_cancel.store(false, .release);
        self.screen_thread = std.Thread.spawn(.{}, openCaptureThread, .{self}) catch |e| return self.setNotice("não deu para abrir a captura: {s}", .{@errorName(e)}, true);
        const wl = self.env.get("WAYLAND_DISPLAY") != null;
        self.setNotice("{s}", .{if (wl) i18n.tr("escolha a tela ou janela no seletor do sistema…") else i18n.tr("capturando a tela (X11)…")}, false);
    }

    fn openCaptureThread(self: *App) void {
        const wl = self.env.get("WAYLAND_DISPLAY") != null;
        const e = ev.Event.create(self.gpa) catch return;
        if (capture.open(self.gpa, wl, &self.screen_cancel)) |src| {
            e.kind = .{ .screen_source = .{ .src = src, .err = "" } };
        } else |err| {
            const why = switch (err) {
                error.Cancelled => i18n.tr("cancelado"),
                error.NoBus => i18n.tr("sem D-Bus da sessão"),
                error.Portal => i18n.tr("o portal recusou (xdg-desktop-portal rodando?)"),
                error.NoStream => i18n.tr("o portal não devolveu nenhuma tela"),
                error.PipeWire => i18n.tr("não conectou no PipeWire"),
                error.Timeout => i18n.tr("ninguém escolheu a tela a tempo"),
                error.NoDisplay => i18n.tr("sem DISPLAY do X11"),
                error.NoShm => i18n.tr("o X11 não tem MIT-SHM"),
                else => @errorName(err),
            };
            e.kind = .{ .screen_source = .{ .src = null, .err = why } };
        }
        self.sink().post(e);
    }

    fn onScreenSource(self: *App, src: ?capture.Source, why: []const u8) void {
        if (self.screen_thread) |t| t.join();
        self.screen_thread = null;
        const s = src orelse {
            if (!std.mem.eql(u8, why, i18n.tr("cancelado"))) self.setNotice("não deu para transmitir: {s}", .{why}, true);
            return;
        };
        const v = self.voice orelse return s.deinit(); // saiu da call enquanto escolhia
        v.startScreen(s) catch |e| return self.setNotice("não deu para transmitir: {s}", .{@errorName(e)}, true);
        self.setNotice("transmitindo a tela ({s}) — Alt+T para parar", .{s.name}, false);
    }

    /// A captura acabou sozinha (o compositor parou de compartilhar, etc.).
    fn checkScreen(self: *App) void {
        const v = self.voice orelse return;
        for ([_]VoiceVideoKind{ .screen, .camera }) |k| {
            const st = v.videoStats(k) orelse continue;
            if (!st.failed) continue;
            v.stopVideo(k);
            self.setNotice("{s}", .{if (k == .camera) i18n.tr("a câmera parou (desconectada ou em uso?)") else i18n.tr("a transmissão da tela parou")}, true);
        }
    }

    pub fn cameraOn(self: *App) bool {
        const v = self.voice orelse return false;
        return v.videoOn(.camera);
    }

    /// Alt+C / botão: liga ou desliga a câmera (720p30, V4L2).
    pub fn toggleCamera(self: *App) void {
        const v = self.voice orelse return self.setNotice("entre na call (Alt+J) para ligar a câmera", .{}, true);
        if (v.videoOn(.camera)) {
            v.stopVideo(.camera);
            return self.setNotice("câmera desligada", .{}, false);
        }
        if (!self.voice_connected) return self.setNotice("espere a call conectar", .{}, false);
        // abrir a câmera é rápido (ioctl): na thread principal mesmo
        const src = (if (fake_camera.enabled and self.env.get("TOCA_FAKE_CAMERA") != null)
            fake_camera.Fake.open(self.gpa)
        else
            @import("capture/camera.zig").Camera.open(self.gpa, null)) catch |e| return self.setNotice("não deu para abrir a câmera: {s}", .{switch (e) {
            error.NoCamera => i18n.tr("nenhuma câmera em /dev/video* (ou está em uso)"),
            else => @errorName(e),
        }}, true);
        const sname = src.name;
        v.startVideo(.camera, src) catch |e| return self.setNotice("não deu para ligar a câmera: {s}", .{@errorName(e)}, true);
        self.setNotice("câmera ligada ({s}) — Alt+C para desligar", .{sname}, false);
    }

    fn clearSpeaking(self: *App) void {
        var it = self.voice_speaking.iterator();
        while (it.next()) |e| self.gpa.free(e.key_ptr.*);
        self.voice_speaking.clearRetainingCapacity();
    }

    pub fn toggleMute(self: *App) void {
        if (self.pttMode()) return self.setNotice("aperte para falar: segure {s} (F3 muda o modo)", .{self.cfg.ptt_key}, false);
        self.voice_muted = !self.voice_muted;
        if (self.voice) |v| v.setMuted(self.voice_muted);
        self.setNotice("microfone {s}", .{if (self.voice_muted) i18n.tr("mutado") else i18n.tr("aberto")}, false);
    }

    pub fn toggleDeafen(self: *App) void {
        self.voice_deafened = !self.voice_deafened;
        if (self.voice) |v| v.setDeafened(self.voice_deafened);
        if (self.voice_deafened and !self.voice_muted and !self.pttMode()) self.toggleMute();
        if (self.voice_deafened and self.voice_ptt_held) self.pttRelease();
    }

    // ================================================================ áudio

    pub fn saveConfig(self: *App) void {
        config.save(self.gpa, self.io, &self.paths, self.cfg) catch |e| std.log.warn("salvar config: {s}", .{@errorName(e)});
    }

    pub fn pttMode(self: *const App) bool {
        return std.mem.eql(u8, self.cfg.mic_mode, "ptt");
    }

    pub fn setPtt(self: *App, on: bool) void {
        self.cfg.mic_mode = if (on) "ptt" else "open";
        self.saveConfig();
        if (self.voice) |v| {
            // trocar de modo no meio da call: fica mudo até a tecla (ou M)
            self.voice_ptt_held = false;
            self.voice_muted = true;
            v.setMuted(true);
        }
        self.setNotice("{s}", .{if (on) i18n.tr("aperte para falar ligado") else i18n.tr("microfone sempre aberto (M muta)")}, false);
    }

    pub fn setPttKey(self: *App, name: []const u8) void {
        const sym = keyFromName(name);
        if (sym == c.SDLK_UNKNOWN) return self.setNotice("tecla desconhecida: {s}", .{name}, true);
        self.cfg.ptt_key = self.cfg_arena.allocator().dupe(u8, name) catch return;
        self.ptt_sym = sym;
        self.saveConfig();
        self.setNotice("push-to-talk: {s}", .{name}, false);
    }

    pub fn setAudioDevice(self: *App, mic: bool, name: ?[]const u8) void {
        const dup = if (name) |n| self.cfg_arena.allocator().dupe(u8, n) catch return else null;
        if (mic) self.cfg.mic_device = dup else self.cfg.out_device = dup;
        self.saveConfig();
        if (self.voice) |v| {
            v.setDevices(self.cfg.mic_device, self.cfg.out_device) catch |err|
                return self.setNotice("não abriu o dispositivo: {s}", .{@errorName(err)}, true);
        } else if (mic) {
            const z = if (dup) |d| self.fa().dupeSentinel(u8, d, 0) catch null else null;
            self.asettings.meter.open(z);
        }
    }

    pub fn setMicGain(self: *App, pct: u16) void {
        self.cfg.mic_gain = pct;
        self.asettings.meter.gain_pct.store(pct, .release);
        if (self.voice) |v| v.setGain(pct);
        self.saveConfig();
    }

    pub fn setOutVolume(self: *App, pct: u16) void {
        self.cfg.out_volume = pct;
        if (self.voice) |v| v.setVolume(pct);
        self.saveConfig();
    }

    /// Volume local de um usuário na call (%), guardado no config.json.
    pub fn userVolume(self: *const App, user: []const u8) u16 {
        const m = self.cfg.user_volumes orelse return 100;
        return @min(m.map.get(user) orelse 100, audio_settings.max_pct);
    }

    pub fn setUserVolume(self: *App, user: []const u8, pct: u16) void {
        const a = self.cfg_arena.allocator();
        if (self.cfg.user_volumes == null) self.cfg.user_volumes = .{};
        const m = &self.cfg.user_volumes.?;
        if (pct == 100) {
            _ = m.map.orderedRemove(user);
        } else if (m.map.getPtr(user)) |p| {
            p.* = pct;
        } else {
            const k = a.dupe(u8, user) catch return;
            m.map.put(a, k, pct) catch return;
        }
        if (self.voice) |v| v.setUserVolume(user, pct);
        self.saveConfig();
    }

    /// ←→/+/-/0 no painel de voz: participante escolhido e o volume dele.
    fn voiceParticipants(self: *App) []const model.VoiceParticipant {
        const ch = self.sel_channel orelse return &.{};
        return if (self.store.voice.get(ch)) |ps| ps.* else &.{};
    }

    fn voicePanelVolume(self: *App, op: enum { up, down, mute }) void {
        const tl = callview.selected(self) orelse return self.setNotice("←→ escolhe alguém da chamada; +/- ajusta o volume", .{}, false);
        const uid = tl.uid;
        if (std.mem.eql(u8, uid, self.store.self_id)) return self.setNotice("o seu volume é o ganho do microfone (F3)", .{}, false);
        const cur = self.userVolume(uid);
        const next: u16 = switch (op) {
            .up => audio_settings.stepPct(cur, 1),
            .down => audio_settings.stepPct(cur, -1),
            .mute => if (cur == 0) 100 else 0,
        };
        self.setUserVolume(uid, next);
        const server_id = if (self.currentServer()) |sv| sv._id else null;
        self.setNotice("volume de {s}: {d}%{s}", .{ self.store.displayName(uid, server_id), next, if (next == 0) i18n.tr(" (silenciado só para você)") else "" }, false);
    }

    /// Tecla do push-to-talk apertada/solta (só com a janela em foco: o SDL
    /// não vê teclas de outras janelas).
    fn pttEvent(self: *App, sym: c.SDL_Keycode, down: bool, repeat: bool) void {
        if (!self.pttMode() or self.asettings.capturing or sym != self.ptt_sym) return;
        if (down and repeat) return;
        if (down) {
            const v = self.voice orelse return;
            if (self.voice_deafened) return;
            self.voice_ptt_held = true;
            self.voice_muted = false;
            v.setMuted(false);
            self.dirty = true;
        } else self.pttRelease();
    }

    fn pttRelease(self: *App) void {
        if (!self.voice_ptt_held) return;
        self.voice_ptt_held = false;
        self.voice_muted = true;
        if (self.voice) |v| v.setMuted(true);
        self.dirty = true;
    }

    // ================================================================ temas

    pub fn pushUndo(self: *App) void {
        if (self.undo.items.len >= 32) _ = self.undo.orderedRemove(0);
        self.undo.append(self.gpa, self.theme) catch {};
    }

    pub fn popUndo(self: *App) void {
        const t = self.undo.pop() orelse return;
        self.applyTheme(t, false);
    }

    /// Troca o tema ativo (recarrega a fonte se mudou).
    pub fn applyTheme(self: *App, t: Theme, undoable: bool) void {
        if (undoable) self.pushUndo();
        const font_changed = !std.mem.eql(u8, t.font.family.slice(), self.theme.font.family.slice()) or
            t.font.size != self.theme.font.size or t.font.line_height != self.theme.font.line_height;
        const opacity_changed = t.layout.opacity != self.theme.layout.opacity;
        self.theme = t;
        if (font_changed) self.reloadFont();
        if (opacity_changed) self.applyOpacity();
        self.dirty = true;
    }

    pub fn themeModified(self: *const App) bool {
        return !std.mem.eql(u8, std.mem.asBytes(&self.theme), std.mem.asBytes(&self.saved_theme));
    }

    // ================================================================ overlays

    pub fn openOverlay(self: *App, k: OverlayKind) void {
        self.overlay = k;
        self.overlay_input.wipe();
        self.overlay_sel = 0;
        self.dirty = true;
    }

    pub fn closeOverlay(self: *App) void {
        if (self.overlay == .audio) audio_settings.close(self);
        if (self.overlay == .search) search_view.free(self);
        if (self.overlay == .server_search) server_search.free(self);
        if (self.overlay == .account) account_view.free(self);
        bots_view.free(self);
        self.overlay_input.mask = false;
        if (self.overlay == .editor) {
            config.saveTheme(self.gpa, self.io, &self.paths, &self.theme) catch {};
        }
        self.overlay = .none;
        self.overlay_input.wipe();
        self.freeConfirm();
        self.prompt = null;
        self.clearProfile();
        self.dirty = true;
    }

    pub fn openConfirm(self: *App, action: ConfirmAction, comptime fmt: []const u8, args: anytype) void {
        self.freeConfirm();
        self.confirm = action;
        const s = i18n.bufPrint(&self.confirm_text, fmt, args) catch self.confirm_text[0..0];
        self.confirm_len = s.len;
        self.overlay = .confirm;
        self.dirty = true;
    }

    fn freeConfirm(self: *App) void {
        if (self.confirm) |a| switch (a) {
            .open_url => |u| self.gpa.free(u),
            .delete_message => |d| {
                self.gpa.free(d.channel);
                self.gpa.free(d.id);
            },
            .join_invite => |c2| self.gpa.free(c2),
            .add_bot => |x| {
                self.gpa.free(x.bot);
                self.gpa.free(x.server);
            },
            else => {},
        };
        self.confirm = null;
    }

    pub fn openPrompt(self: *App, action: PromptAction, title: []const u8, initial: []const u8) void {
        // prompts abertos de dentro do editor voltam para ele
        if (self.overlay == .editor) self.ed.return_to_editor = true;
        self.prompt = action;
        const n = @min(title.len, self.prompt_title.len);
        @memcpy(self.prompt_title[0..n], title[0..n]);
        self.prompt_title_len = n;
        self.overlay = .prompt;
        self.overlay_input.set(initial);
        self.dirty = true;
    }

    fn submitPrompt(self: *App) void {
        const action = self.prompt orelse return self.closeOverlay();
        // senha: vai direto para o job (apagado lá) sem cópia no arena do frame
        if (action == .bot_password or action == .server_password) {
            defer {
                self.overlay_input.wipe();
                self.overlay_input.mask = false;
                self.prompt = null;
                self.overlay = if (action == .bot_password) .bots else .server_settings;
            }
            const pw = self.overlay_input.slice();
            return if (action == .bot_password) bots_view.onPassword(self, pw) else serversettings.onPassword(self, pw);
        }
        if (action == .session_password) {
            defer {
                self.overlay_input.wipe();
                self.overlay_input.mask = false;
                self.prompt = null;
                self.overlay = .account;
            }
            const pw = self.overlay_input.slice();
            if (pw.len == 0) return;
            const j = self.worker.newJob() catch return;
            const a = j.alloc();
            const tid = self.account.targetId();
            j.kind = .{ .session_end = .{ .id = if (tid) |x| a.dupe(u8, x) catch return else null, .password = a.dupe(u8, pw) catch return } };
            self.worker.submit(j);
            self.setNotice("encerrando…", .{}, false);
            return;
        }
        const txt_raw = self.overlay_input.slice();
        const txt = self.fa().dupe(u8, std.mem.trim(u8, txt_raw, " \t\n")) catch return;
        const back = self.ed.return_to_editor;
        self.ed.return_to_editor = false;
        self.prompt = null;
        self.overlay = .none;
        self.overlay_input.wipe();
        switch (action) {
            .attach_file => if (txt.len > 0) self.attachTyped(txt),
            .invite_code => self.previewInvite(txt),
            .search => search_view.start(self, txt, false),
            .add_friend => if (txt.len > 0) self.relate(.request, txt, ""),
            .display_name, .bio, .avatar_path, .session_name => {
                self.accountPrompt(action, txt);
                self.overlay = .account;
            },
            .session_password, .bot_password, .server_password => {},
            .bot_field => |f| bots_view.onPrompt(self, f, txt),
            .server_field => |f| serversettings.onPrompt(self, f, txt),
            .member_menu => if (txt.len > 0) self.openMemberMenu(txt),
            .group_name => if (txt.len > 0) {
                const j = self.worker.newJob() catch return;
                const a = j.alloc();
                j.kind = .{ .create_group = .{ .name = a.dupe(u8, txt[0..@min(txt.len, 32)]) catch return, .users = friends_view.markedIds(self, a) } };
                self.worker.submit(j);
                self.friends.marked_n = 0;
                self.setNotice("criando o grupo…", .{}, false);
            },
            .folder_move => foldermenu.onPrompt(self, false, txt),
            .folder_rename => foldermenu.onPrompt(self, true, txt),
            .server_search => server_search.command(self, txt),
            .status_text => {
                const pres = if (self.store.me()) |u| (if (u.status) |s| s.presence orelse "Online" else "Online") else "Online";
                self.setStatus(pres, if (txt.len > 0) txt else null);
            },
            else => editor.onPrompt(self, action, txt),
        }
        if (back) self.overlay = .editor;
        self.dirty = true;
    }

    fn runConfirm(self: *App) void {
        const a = self.confirm orelse return;
        switch (a) {
            .open_url => |u| sys.openUrl(u) catch |err| self.setNotice("não abriu: {s}", .{@errorName(err)}, true),
            .delete_message => |d| {
                const j = self.worker.newJob() catch return;
                const al = j.alloc();
                j.kind = .{ .delete = .{ .channel = al.dupe(u8, d.channel) catch return, .id = al.dupe(u8, d.id) catch return } };
                self.worker.submit(j);
            },
            .logout => {
                self.submitSimple(.{ .logout = {} });
                self.logoutLocal();
            },
            .remove_account => |slot| {
                self.closeOverlay();
                if (slot < accounts.max) if (self.contas[slot]) |ct| accounts.remove(self, ct);
                return;
            },
            .delete_preset => |i| {
                self.library.delete(i) catch |err| self.setNotice("não apagou: {s}", .{@errorName(err)}, true);
                self.closeOverlay();
                self.overlay = .editor;
                return;
            },
            .join_invite => |code| {
                const j = self.worker.newJob() catch return;
                j.kind = .{ .invite_join = j.alloc().dupe(u8, code) catch return };
                self.worker.submit(j);
                self.setNotice("entrando…", .{}, false);
            },
            .add_bot => |x| {
                const j = self.worker.newJob() catch return;
                const al = j.alloc();
                j.kind = .{ .bot_add = .{ .bot = al.dupe(u8, x.bot) catch return, .server = al.dupe(u8, x.server) catch return } };
                self.worker.submit(j);
            },
            .install_theme => |i| self.installDiscoverTheme(i),
            .category_apply => {
                // volta para as configurações do servidor, que seguem abertas
                self.freeConfirm();
                self.overlay = .server_settings;
                serversettings.applyCategory(self);
                self.dirty = true;
                return;
            },
        }
        self.closeOverlay();
    }

    // ================================================================ entrada

    fn handleSdl(self: *App, e: *const c.SDL_Event) void {
        switch (e.type) {
            c.SDL_QUIT => {
                self.running = false;
                if (self.quit_reason.len == 0) self.quit_reason = "SDL_QUIT (pedido de saída sem janela fechada)";
            },
            c.SDL_WINDOWEVENT => {
                switch (e.window.event) {
                    c.SDL_WINDOWEVENT_CLOSE => self.quit_reason = "janela fechada pelo compositor (botão/atalho de fechar)",
                    c.SDL_WINDOWEVENT_FOCUS_GAINED => {
                        self.focused_window = true;
                        if (self.screen == .main and self.scroll == 0) self.ack();
                    },
                    c.SDL_WINDOWEVENT_FOCUS_LOST => {
                        self.focused_window = false;
                        // a tecla solta fora da janela não chega: fecha o microfone
                        self.pttRelease();
                    },
                    else => {},
                }
                self.dirty = true;
            },
            c.SDL_DROPFILE => {
                // arrastar e soltar um arquivo na janela: confirmação de envio
                const f = e.drop.file orelse return;
                defer c.SDL_free(f);
                self.onDrop(std.mem.span(f));
                self.dirty = true;
            },
            c.SDL_DROPTEXT => {
                // alguns gerenciadores mandam a URI como texto (file:///…)
                const f = e.drop.file orelse return;
                defer c.SDL_free(f);
                const s = std.mem.span(f);
                if (clipboard.firstFile(self.fa(), s) catch null) |p| self.onDrop(p) else if (self.screen == .main and self.overlay == .none) self.input.insert(s);
                self.dirty = true;
            },
            c.SDL_KEYUP => self.pttEvent(e.key.keysym.sym, false, false),
            c.SDL_KEYDOWN => {
                self.pttEvent(e.key.keysym.sym, true, e.key.repeat != 0);
                self.blink_on = true;
                self.last_blink = sys.monoMs();
                // Alt+tecla pode gerar um TEXTINPUT no mesmo instante; Ctrl não gera.
                // Só o Alt ESQUERDO é atalho: o direito é o AltGr nos layouts
                // us-intl/abnt2 (AltGr+, = ç) e o texto dele tem que passar.
                const mod = altOnlyLeft(e.key.keysym.mod);
                if ((mod & c.KMOD_ALT) != 0) self.swallow_ts = @max(1, e.key.timestamp);
                self.onKey(e.key.keysym.sym, mod);
                self.dirty = true;
            },
            c.SDL_TEXTINPUT => {
                if (self.swallow_ts != 0 and e.text.timestamp -% self.swallow_ts <= 2) {
                    self.swallow_ts = 0;
                    return;
                }
                const txt = std.mem.sliceTo(&e.text.text, 0);
                self.onText(if (self.cfg.cedilha) @import("ui/input.zig").cedilha(txt) else txt);
                self.dirty = true;
            },
            c.SDL_MOUSEBUTTONDOWN => {
                self.onClick(e.button.x, e.button.y, e.button.button, e.button.clicks);
                self.dirty = true;
            },
            c.SDL_MOUSEMOTION => self.onMotion(e.motion.x, e.motion.y, e.motion.state),
            c.SDL_MOUSEBUTTONUP => if (e.button.button == c.SDL_BUTTON_LEFT and self.tsel.dragging) {
                // soltou: com trecho selecionado, o próximo frame copia
                self.tsel.dragging = false;
                if (self.tsel.active) self.tsel.copy_pending = true;
                self.dirty = true;
            },
            c.SDL_MOUSEWHEEL => {
                var mx: c_int = 0;
                var my: c_int = 0;
                _ = c.SDL_GetMouseState(&mx, &my);
                self.onWheel(mx, my, e.wheel.y);
                self.dirty = true;
            },
            else => if (e.type == self.user_event) {
                self.dirty = true;
            },
        }
    }

    fn cellAt(self: *App, wx: c_int, wy: c_int) struct { x: i32, y: i32 } {
        var ww: c_int = 0;
        var wh: c_int = 0;
        var ow: c_int = 0;
        var oh: c_int = 0;
        c.SDL_GetWindowSize(self.window, &ww, &wh);
        _ = c.SDL_GetRendererOutputSize(self.ren, &ow, &oh);
        const sx: f32 = if (ww > 0) @as(f32, @floatFromInt(ow)) / @as(f32, @floatFromInt(ww)) else 1;
        const px: i32 = @intFromFloat(@as(f32, @floatFromInt(wx)) * sx);
        const py: i32 = @intFromFloat(@as(f32, @floatFromInt(wy)) * sx);
        return .{
            .x = @divFloor(px - self.renderer.pad_x, self.font.cell_w),
            .y = @divFloor(py - self.renderer.pad_y, self.font.cell_h),
        };
    }

    pub fn hitAt(self: *App, x: i32, y: i32) ?HitAction {
        var i = self.hits.items.len;
        while (i > 0) {
            i -= 1;
            if (self.hits.items[i].rect.contains(x, y)) return self.hits.items[i].action;
        }
        return null;
    }

    /// Ponto de texto sob a célula (x, y), pelas linhas do último frame.
    /// Acima/abaixo das mensagens prende na primeira/última linha visível
    /// (arrastar para fora do chat seleciona até a borda).
    fn textPointAt(self: *App, x: i32, y: i32) ?textsel.Point {
        const rows = self.msg_rows.items;
        if (rows.len == 0) return null;
        var col = x - self.msg_area.x;
        var hit: ?textsel.MsgRow = null;
        for (rows) |mr| if (mr.y == y) {
            hit = mr;
            break;
        };
        if (hit == null) {
            var top = rows[0];
            var bot = rows[0];
            for (rows) |mr| {
                if (mr.y < top.y) top = mr;
                if (mr.y > bot.y) bot = mr;
            }
            if (y < top.y) {
                hit = top;
                col = 0;
            } else if (y > bot.y) {
                hit = bot;
                col = self.msg_area.w;
            } else return null; // linha sem texto (não deve acontecer)
        }
        const msgs = self.currentMessages();
        const mr = hit.?;
        if (mr.msg >= msgs.len) return null;
        return textsel.Point.init(msgs[mr.msg]._id, mr.row, std.math.clamp(col, 0, self.msg_area.w));
    }

    /// Movimento do mouse: arrasta a seleção (rolando na borda) e troca o
    /// cursor para "I" em cima do texto das mensagens.
    fn onMotion(self: *App, wx: c_int, wy: c_int, state: u32) void {
        const cell = self.cellAt(wx, wy);
        if (self.tsel.dragging) {
            // o botão foi solto fora da janela e o BUTTONUP não chegou
            if ((state & 1) == 0) { // SDL_BUTTON_LMASK
                self.tsel.dragging = false;
                if (self.tsel.active) self.tsel.copy_pending = true;
                self.dirty = true;
                return;
            }
            const area = self.msg_area;
            if (cell.y < area.y and self.scroll < self.max_scroll) self.scroll += 1;
            if (cell.y >= area.y + area.h and self.scroll > 0) self.scroll -= 1;
            if (self.textPointAt(cell.x, cell.y)) |p| {
                self.tsel.head = p;
                self.tsel.active = !p.eql(self.tsel.anchor);
            }
            self.dirty = true;
        }
        if (self.overlay == .emoji_picker) emojipicker.hover(self, cell.x, cell.y);
        const over_text = self.tsel.dragging or (self.overlay == .none and blk: {
            const h = self.hitAt(cell.x, cell.y) orelse break :blk false;
            break :blk h == .message;
        });
        if (over_text != self.ibeam_on) {
            self.ibeam_on = over_text;
            if (self.cursor_ibeam == null) self.cursor_ibeam = c.SDL_CreateSystemCursor(c.SDL_SYSTEM_CURSOR_IBEAM);
            if (self.cursor_arrow == null) self.cursor_arrow = c.SDL_CreateSystemCursor(c.SDL_SYSTEM_CURSOR_ARROW);
            if (if (over_text) self.cursor_ibeam else self.cursor_arrow) |cu| c.SDL_SetCursor(cu);
        }
    }

    fn onClick(self: *App, wx: c_int, wy: c_int, button: u8, clicks: u8) void {
        const cell = self.cellAt(wx, wy);
        const right = button == c.SDL_BUTTON_RIGHT;
        // clique esquerdo desfaz a seleção de texto anterior
        if (button == c.SDL_BUTTON_LEFT) self.tsel.clear();
        // botões de ação e abas: antes das regras de "clicar fora fecha"
        if (button == c.SDL_BUTTON_LEFT) if (self.hitAt(cell.x, cell.y)) |h| switch (h) {
            .key => |p| return self.press(p),
            .server_tab => |t| return serversettings.clickTab(self, t),
            else => {},
        };
        // clique fora do menu do participante só fecha o menu
        if (self.overlay == .user_menu) {
            const h = self.hitAt(cell.x, cell.y);
            if (h != null and h.? == .menu_item) return callview.click(self, h.?.menu_item, cell.x);
            return self.closeOverlay();
        }
        if (self.overlay == .server_menu) {
            const h = self.hitAt(cell.x, cell.y);
            if (h != null and h.? == .menu_item) return servermenu.click(self, h.?.menu_item);
            return self.closeOverlay();
        }
        if (self.overlay == .folder_menu) {
            const h = self.hitAt(cell.x, cell.y);
            if (h != null and h.? == .menu_item) return foldermenu.click(self, h.?.menu_item);
            return self.closeOverlay();
        }
        if (self.overlay == .msg_menu) {
            const h = self.hitAt(cell.x, cell.y);
            if (h != null and h.? == .menu_item) return msgmenu.click(self, h.?.menu_item);
            return self.closeOverlay();
        }
        if (self.overlay == .notif_menu) {
            const h = self.hitAt(cell.x, cell.y);
            if (h != null and h.? == .menu_item) return notifmenu.click(self, h.?.menu_item);
            return self.closeOverlay();
        }
        if (self.overlay == .accounts) {
            const h = self.hitAt(cell.x, cell.y);
            if (h != null and h.? == .menu_item) return accounts_view.click(self, h.?.menu_item);
            return self.closeOverlay();
        }
        if (self.overlay == .image_view) return imageview.click(self, cell.x, cell.y);
        if (self.overlay == .emoji_picker) return if (!right) emojipicker.click(self, cell.x, cell.y);
        if (self.overlay == .server_settings) {
            const h = self.hitAt(cell.x, cell.y) orelse return;
            if (h == .list_item) {
                serversettings.click(self, h.list_item);
                // duplo clique = Enter na linha
                if (clicks >= 2) self.overlayKey(c.SDLK_RETURN, false, false, false);
            }
            return;
        }
        const hit = self.hitAt(cell.x, cell.y) orelse return;
        if (self.overlay == .friends and hit == .list_item) return friends_view.click(self, hit.list_item, clicks >= 2);
        if (self.overlay == .bots and hit == .list_item) return bots_view.click(self, hit.list_item, clicks >= 2);
        if (self.overlay == .account and hit == .list_item) return account_view.click(self, hit.list_item, clicks >= 2);
        switch (hit) {
            .key, .server_tab => {}, // tratados no começo (só botão esquerdo)
            .server => |s| {
                // botão direito no ícone: menu do servidor
                if (right) if (s) |i| if (i < self.store.servers.items.len) {
                    return servermenu.open(self, self.store.servers.items[i]._id, cell.x + 1, cell.y);
                };
                self.focus = .servers;
                self.selectServer(s);
            },
            .channel => |id| {
                // botão direito: notificações do canal
                if (right) return notifmenu.open(self, .channel, id, cell.x + 1, cell.y);
                const dup = self.gpa.dupe(u8, id) catch return;
                defer self.gpa.free(dup);
                self.openChannel(dup);
            },
            .message => |idx| {
                self.focus = .messages;
                self.mode = .normal;
                self.msg_sel = idx;
                // botão esquerdo: pode virar seleção de texto se arrastar
                if (button == c.SDL_BUTTON_LEFT and clicks == 1) if (self.sel_channel) |ch| if (self.textPointAt(cell.x, cell.y)) |p| self.tsel.begin(ch, p);
                // botão direito: menu da mensagem (com os atalhos); duplo clique responde
                if (button == c.SDL_BUTTON_RIGHT) return msgmenu.open(self, idx, cell.x + 1, cell.y);
                if (clicks >= 2) self.startReply();
            },
            .folder => |fi| {
                if (right) return foldermenu.open(self, fi, cell.x + 1, cell.y);
                self.focus = .servers;
                foldermenu.toggle(self, fi);
            },
            .image => |im| {
                self.focus = .messages;
                self.mode = .normal;
                self.msg_sel = im.msg;
                if (right) return msgmenu.open(self, im.msg, cell.x + 1, cell.y);
                imageview.openAt(self, im.msg, im.n);
            },
            .reaction => |r| {
                if (right) return msgmenu.open(self, r.msg, cell.x + 1, cell.y);
                if (self.sel_channel) |ch| self.toggleReaction(ch, r.id, r.e);
            },
            .react_add => |r| {
                if (right) return msgmenu.open(self, r.msg, cell.x + 1, cell.y);
                emojipicker.openReact(self, r.id);
            },
            .emoji, .emoji_section => {}, // tratados em emojipicker.click
            .input => self.focusInput(),
            .completion => |i| {
                self.focusInput();
                self.acceptCompletion(i, true);
            },
            .voice_toggle => self.toggleVoiceHere(),
            .unstage => |i| self.unstage(i),
            .member => |uid| {
                if (right) return callview.open(self, uid, cell.x, cell.y + 1);
                if (clicks >= 2 and !std.mem.eql(u8, uid, self.store.self_id)) {
                    const j = self.worker.newJob() catch return;
                    j.kind = .{ .open_dm = j.alloc().dupe(u8, uid) catch return };
                    self.worker.submit(j);
                } else {
                    const dup = self.gpa.dupe(u8, uid) catch return;
                    defer self.gpa.free(dup);
                    self.openProfile(dup);
                }
            },
            .list_item => |i| {
                self.overlay_sel = i;
                if (clicks >= 2) self.onKey(c.SDLK_RETURN, 0);
            },
            .editor_tab => |t| editor.setTab(self, t),
            .login_field => |f| self.login_sel = f,
            .settings_row => |i| settings_view.click(self, i, clicks >= 2),
            .command => |cmd| self.runCommand(cmd),
            .open_palette => self.openOverlay(.palette),
            .panel => |p| self.togglePanel(p),
            .insert_slash => {
                self.focusInput();
                if (self.input.isEmpty()) self.input.insert("/");
                self.comp_key = 0;
            },
            .audio_row => |i| {
                self.asettings.sel = i;
                if (clicks >= 2) audio_settings.onKey(self, c.SDLK_RIGHT);
            },
            .voice_tile => |i| {
                self.openStage();
                self.voice_sel = i;
                const tl = callview.selected(self) orelse return;
                // direito: menu da pessoa; duplo clique: maximiza / restaura
                if (right) return callview.open(self, tl.uid, cell.x, cell.y + 1);
                if (clicks >= 2) {
                    if (self.call_focus) self.restoreStage() else self.maximizeTile(tl.uid, tl.screen);
                }
            },
            .participant => |uid| {
                if (right) return callview.open(self, uid, cell.x, cell.y + 1);
                // esquerdo: abre a tela da call com a pessoa escolhida
                for (self.voiceParticipants()) |p| if (std.mem.eql(u8, p.id, uid)) {
                    self.openStage();
                    callview.selectTile(self, uid, false);
                    return;
                };
                const dup = self.gpa.dupe(u8, uid) catch return;
                defer self.gpa.free(dup);
                self.openProfile(dup);
            },
            .call_button => |b| callview.press(self, b),
            .accounts => accounts_view.open(self),
            .menu_item => {},
        }
    }

    /// Menu de um membro pelo teclado ("/membro @nome"): o mesmo do botão direito.
    fn openMemberMenu(self: *App, who: []const u8) void {
        const sv = self.currentServer() orelse return self.setNotice("abra um servidor primeiro", .{}, true);
        const uid = server_search.resolveMember(self, sv._id, who) orelse
            return self.setNotice("não achei o membro \"{s}\" neste servidor (use @ e Tab para completar)", .{who}, true);
        var ub: [32]u8 = undefined;
        if (uid.len > ub.len) return;
        @memcpy(ub[0..uid.len], uid);
        callview.open(self, ub[0..uid.len], 30, 6);
    }

    /// Clique num botão de ação: segue o caminho da tecla.
    pub fn press(self: *App, p: Press) void {
        switch (p) {
            .code => |k| if (self.overlay != .none) self.overlayKey(k, false, false, false) else self.onKey(k, 0),
            .char => |ch| self.onText(&[1]u8{ch}),
        }
        self.dirty = true;
    }

    fn onWheel(self: *App, wx: c_int, wy: c_int, dy: i32) void {
        if (self.overlay == .editor) {
            editor.scroll(self, -dy * 3);
            return;
        }
        if (self.overlay == .user_menu) return callview.onWheel(self, dy);
        if (self.overlay == .image_view) return imageview.wheel(self, dy);
        if (self.overlay == .emoji_picker) return emojipicker.wheel(self, dy);
        // listas em janelas (configurações, bots, amigos…): a roda anda na
        // seleção, em vez de rolar o chat que está atrás
        if (self.overlay != .none) {
            var n: i32 = @intCast(@min(@abs(dy), 5));
            while (n > 0) : (n -= 1) self.overlayKey(if (dy > 0) c.SDLK_UP else c.SDLK_DOWN, false, false, false);
            return;
        }
        const cell = self.cellAt(wx, wy);
        if (self.hitAt(cell.x, cell.y)) |h| switch (h) {
            .server, .channel => {
                self.chan_scroll = @max(0, self.chan_scroll - dy * 3);
                return;
            },
            .member => {
                self.member_scroll = @max(0, self.member_scroll - dy * 3);
                return;
            },
            else => {},
        };
        self.scrollMessages(dy * 3);
    }

    pub fn scrollMessages(self: *App, d: i32) void {
        self.scroll = std.math.clamp(self.scroll + d, 0, @max(0, self.max_scroll));
        if (self.scroll >= self.max_scroll and d > 0) {
            // chegou no topo: pede mais histórico
            if (self.sel_channel) |ch| if (self.store.messages.get(ch)) |cm| if (cm.has_more and cm.list.items.len > 0) {
                const oldest = cm.list.items[0]._id;
                if (!cm.list.items[0].pending) self.requestHistory(ch, oldest);
            };
        }
    }

    /// Ícone da janela (barra de tarefas/alt-tab): o mesmo "T" do toca.svg,
    /// desenhado com retângulos — sem arquivo nem decodificador de imagem.
    fn setWindowIcon(window: *c.SDL_Window) void {
        const s = c.SDL_CreateRGBSurfaceWithFormat(0, 64, 64, 32, c.SDL_PIXELFORMAT_ARGB8888) orelse return;
        defer c.SDL_FreeSurface(s);
        const bg = c.SDL_MapRGBA(s.*.format, 0x0d, 0x0d, 0x0d, 0xff);
        const fg = c.SDL_MapRGBA(s.*.format, 0xff, 0xb0, 0x88, 0xff);
        _ = c.SDL_FillRect(s, null, fg);
        _ = c.SDL_FillRect(s, &c.SDL_Rect{ .x = 2, .y = 2, .w = 60, .h = 60 }, bg);
        _ = c.SDL_FillRect(s, &c.SDL_Rect{ .x = 14, .y = 16, .w = 36, .h = 9 }, fg);
        _ = c.SDL_FillRect(s, &c.SDL_Rect{ .x = 27, .y = 16, .w = 10, .h = 34 }, fg);
        c.SDL_SetWindowIcon(window, s);
    }

    /// Tira o Alt direito (AltGr) dos modificadores; ver SDL_KEYDOWN.
    pub fn altOnlyLeft(mod: u16) u16 {
        return mod & ~@as(u16, c.KMOD_RALT);
    }

    const KMOD_CTRL = c.KMOD_CTRL;
    const KMOD_ALT = c.KMOD_ALT;
    const KMOD_SHIFT = c.KMOD_SHIFT;

    fn onKey(self: *App, key: c.SDL_Keycode, mod: u16) void {
        const ctrl = (mod & KMOD_CTRL) != 0;
        const alt = (mod & KMOD_ALT) != 0;
        const shift = (mod & KMOD_SHIFT) != 0;

        if (ctrl and key == c.SDLK_q) {
            self.running = false;
            self.quit_reason = "Ctrl+Q";
            return;
        }
        // Alt+A: contas (no boot/login, sem a lista por cima, só alterna)
        if (alt and !ctrl and key == c.SDLK_a) {
            if (self.screen == .main and self.overlay != .accounts) {
                self.closeOverlay();
                return accounts_view.open(self);
            }
            if (self.screen != .main) return accounts.cycle(self);
        }
        switch (self.screen) {
            .boot => return,
            .login => return self.loginKey(key, ctrl, shift),
            .main => {},
        }
        if (self.overlay != .none) return self.overlayKey(key, ctrl, alt, shift);
        if (!alt and self.completionKey(key, ctrl, shift)) return;

        // atalhos globais
        if (ctrl) switch (key) {
            c.SDLK_k => return self.openOverlay(.switcher),
            c.SDLK_f => return if (self.sel_channel != null) self.openPrompt(.search, i18n.tr("Buscar neste canal"), "") else {},
            c.SDLK_p => return self.openOverlay(.palette),
            c.SDLK_t => return editor.open(self),
            c.SDLK_o => return self.openPrompt(.attach_file, i18n.tr("Anexar arquivo (caminho)"), "~/"),
            c.SDLK_m => return self.toggleMute(),
            else => {},
        };
        if (key == c.SDLK_F1) return self.openOverlay(.help);
        if (key == c.SDLK_F2) return editor.open(self);
        if (key == c.SDLK_F3) return audio_settings.open(self);
        if (key == c.SDLK_F4) return settings_view.open(self);
        if (alt) switch (key) {
            c.SDLK_UP => return if (shift) self.moveServer(-1) else self.moveChannel(-1),
            c.SDLK_DOWN => return if (shift) self.moveServer(1) else self.moveChannel(1),
            c.SDLK_0 => return self.selectServer(null),
            c.SDLK_1...c.SDLK_9 => {
                const i: usize = @intCast(key - c.SDLK_1);
                const ord = foldermenu.order(self);
                if (i < ord.len) self.selectServer(ord[i]);
                return;
            },
            c.SDLK_m => return self.toggleMute(),
            c.SDLK_d => return self.toggleDeafen(),
            c.SDLK_t => return self.toggleScreenShare(),
            c.SDLK_c => return self.toggleCamera(),
            c.SDLK_l => return self.leaveVoice(),
            c.SDLK_j => return self.joinVoiceHere(),
            c.SDLK_s => return self.togglePanel(.servers),
            c.SDLK_h => return self.togglePanel(.channels),
            c.SDLK_b => return self.togglePanel(.members),
            c.SDLK_z => return self.toggleZen(),
            c.SDLK_e => return emojipicker.openInsert(self),
            else => {},
        };
        switch (key) {
            c.SDLK_PAGEUP => return self.scrollMessages(10),
            c.SDLK_PAGEDOWN => return self.scrollMessages(-10),
            c.SDLK_TAB => {
                // input → mensagens → painel de voz (só em canal de voz) → input
                if (self.focus == .input and self.mode == .insert) {
                    self.focus = .messages;
                    self.mode = .normal;
                    if (self.msg_sel == null and self.currentMessages().len > 0) self.msg_sel = 0;
                    self.reveal_sel = true;
                } else if (self.focus == .messages and self.currentIsVoice()) {
                    self.openStage();
                } else self.focusInput();
                return;
            },
            else => {},
        }

        // Ctrl+C com texto selecionado: copia de novo (também no modo de inserção)
        if (ctrl and !alt and key == c.SDLK_c and self.tsel.active) {
            self.tsel.copy_pending = true;
            return;
        }
        if (self.mode == .insert) return self.insertKey(key, ctrl, alt, shift);
        // modo normal
        switch (key) {
            c.SDLK_ESCAPE => {
                if (self.tsel.active) return self.tsel.clear();
                if (self.focus == .voice_panel and self.call_focus) return self.restoreStage();
                if (self.focus == .voice_panel) return self.focusInput();
                if (self.reply_to != null or self.editing != null) {
                    self.cancelReplyEdit();
                } else self.msg_sel = null;
            },
            c.SDLK_RETURN, c.SDLK_KP_ENTER => if (self.focus == .voice_panel) {
                if (self.voiceParticipants().len > 0) callview.openSelected(self) else self.toggleVoiceHere();
            } else self.focusInput(),
            c.SDLK_APPLICATION => if (self.focus == .voice_panel) callview.openSelected(self) else self.openMessageMenu(),
            c.SDLK_F10 => if (shift and self.focus == .voice_panel) callview.openSelected(self) else if (shift) self.openMessageMenu(),
            c.SDLK_LEFT => if (self.focus == .voice_panel) callview.move(self, -1),
            c.SDLK_RIGHT => if (self.focus == .voice_panel) callview.move(self, 1),
            c.SDLK_UP => if (self.focus == .voice_panel) callview.move(self, -self.call_cols) else self.moveSel(1),
            c.SDLK_DOWN => if (self.focus == .voice_panel) callview.move(self, self.call_cols) else self.moveSel(-1),
            c.SDLK_HOME => self.moveSel(1_000_000),
            c.SDLK_END => {
                self.msg_sel = 0;
                self.scroll = 0;
            },
            else => {},
        }
    }

    fn moveSel(self: *App, d: i32) void {
        const n = self.currentMessages().len;
        if (n == 0) return;
        const cur: i64 = if (self.msg_sel) |s| @intCast(s) else -1;
        const next = std.math.clamp(cur + d, 0, @as(i64, @intCast(n - 1)));
        self.msg_sel = @intCast(next);
        self.reveal_sel = true;
        if (next == n - 1 and d > 0) self.scrollMessages(10);
    }

    pub fn onText(self: *App, txt: []const u8) void {
        switch (self.screen) {
            .boot => return,
            .login => {
                if (self.login_busy) return;
                self.login_fields[self.login_sel].insert(txt);
                return;
            },
            .main => {},
        }
        if (self.overlay != .none) {
            switch (self.overlay) {
                .switcher, .palette, .prompt => {
                    self.overlay_input.insert(txt);
                    self.overlay_sel = 0;
                },
                .discover => {
                    self.overlay_input.insert(txt);
                    self.disc_sel = 0;
                },
                .editor => editor.onText(self, txt),
                .confirm => {
                    if (std.mem.eql(u8, txt, "s") or std.mem.eql(u8, txt, "y")) self.runConfirm();
                    if (std.mem.eql(u8, txt, "n")) {
                        if (self.confirm != null and self.confirm.? == .category_apply) {
                            self.freeConfirm();
                            self.overlay = .server_settings;
                        } else self.closeOverlay();
                    }
                },
                .help => self.closeOverlay(),
                .user_menu => callview.onText(self, txt),
                .moderate => moderation.onText(self, txt),
                .server_settings => serversettings.onText(self, txt),
                .accounts => accounts_view.onText(self, txt),
                .friends => friends_view.onText(self, txt),
                .msg_menu => msgmenu.onText(self, txt),
                .account => account_view.onText(self, txt),
                .bots => bots_view.onText(self, txt),
                .emoji_picker => emojipicker.onText(self, txt),
                else => {},
            }
            return;
        }
        if (self.mode == .insert) {
            const ch = self.currentChannel() orelse return;
            if (!ch.hasChat()) return;
            self.input.insert(txt);
            self.noteTyping();
            return;
        }
        // comandos do modo normal (por caractere, respeita o layout do teclado)
        if (txt.len != 1) return;
        if (self.focus == .voice_panel) switch (txt[0]) {
            'f', 'F' => return callview.press(self, .focus),
            'm', 'M' => return callview.press(self, .maximize),
            'x', 'X' => return self.restoreStage(),
            'p', 'P' => if (self.myVideoKind() != null) return self.toggleScreenPreview(),
            '+', '=' => return self.voicePanelVolume(.up),
            '-' => return self.voicePanelVolume(.down),
            '0' => return self.voicePanelVolume(.mute),
            'c' => return audio_settings.open(self),
            else => {},
        };
        switch (txt[0]) {
            'j' => self.moveSel(-1),
            'k' => self.moveSel(1),
            'G' => {
                self.msg_sel = 0;
                self.scroll = 0;
            },
            'g' => self.moveSel(1_000_000),
            'i', 'a' => self.focusInput(),
            'r' => self.startReply(),
            'e' => self.startEdit(),
            'P' => self.togglePin(),
            'd' => if (self.selectedMessage()) |m| {
                if (std.mem.eql(u8, m.author, self.store.self_id) or self.canManageMessages()) {
                    const ch = self.gpa.dupe(u8, m.channel) catch return;
                    const id = self.gpa.dupe(u8, m._id) catch return;
                    self.openConfirm(.{ .delete_message = .{ .channel = ch, .id = id } }, "Apagar esta mensagem?", .{});
                }
            },
            '+' => if (self.selectedMessage()) |m| emojipicker.openReact(self, m._id) else self.setNotice("escolha a mensagem (↑↓) para reagir", .{}, false),
            'y' => if (self.tsel.active) {
                self.tsel.copy_pending = true;
            } else self.copySelected(),
            'o' => self.openLinks(),
            // abre a imagem grande (no modo "click" também libera as do chat)
            'v' => if (self.selectedMessage()) |m| {
                self.media.reveal(m.attachments orelse &.{});
                imageview.openAt(self, self.msg_sel.?, 0);
            },
            's' => self.toggleSpoilers(),
            'm' => self.openMessageMenu(),
            'u' => self.jumpToReply(),
            'p' => if (self.selectedMessage()) |m| {
                const uid = self.gpa.dupe(u8, m.author) catch return;
                defer self.gpa.free(uid);
                self.openProfile(uid);
            },
            '?' => self.openOverlay(.help),
            'J' => self.moveChannel(1),
            'K' => self.moveChannel(-1),
            ']' => self.moveServer(1),
            '[' => self.moveServer(-1),
            else => {},
        }
    }

    fn insertKey(self: *App, key: c.SDL_Keycode, ctrl: bool, alt: bool, shift: bool) void {
        const in = &self.input;
        _ = alt;
        switch (key) {
            c.SDLK_ESCAPE => {
                if (self.reply_to != null or self.editing != null) {
                    self.cancelReplyEdit();
                } else {
                    self.mode = .normal;
                    self.focus = .messages;
                    if (self.currentMessages().len > 0) self.msg_sel = 0;
                    self.reveal_sel = true;
                }
            },
            c.SDLK_RETURN, c.SDLK_KP_ENTER => {
                if (shift) in.insert("\n") else self.sendInput();
            },
            // campo vazio: Backspace tira o anexo pendente
            c.SDLK_BACKSPACE => if (in.isEmpty() and self.stagedHere().len > 0) self.unstage(null) else if (ctrl) in.killWord() else in.backspace(),
            c.SDLK_DELETE => in.delete(),
            c.SDLK_LEFT => if (ctrl) in.wordLeft() else in.left(),
            c.SDLK_RIGHT => if (ctrl) in.wordRight() else in.right(),
            c.SDLK_HOME => in.home(),
            c.SDLK_END => in.end(),
            c.SDLK_UP => if (in.isEmpty()) self.startEditLast(),
            else => if (ctrl) switch (key) {
                c.SDLK_a => in.home(),
                c.SDLK_e => in.end(),
                c.SDLK_u => in.killToStart(),
                c.SDLK_w => in.killWord(),
                // Ctrl+Shift+V: só texto; Ctrl+V: imagem/arquivo copiado/texto
                c.SDLK_v => if (shift) self.paste(in) else self.pasteSmart(),
                c.SDLK_l => {
                    self.wipeInput();
                    self.cancelReplyEdit();
                    if (self.stagedHere().len > 0) self.dropStaged();
                },
                else => {},
            },
        }
    }

    pub fn paste(self: *App, in: *Input) void {
        _ = self;
        const t = c.SDL_GetClipboardText() orelse return;
        defer c.SDL_free(t);
        in.insert(std.mem.span(t));
    }

    fn loginKey(self: *App, key: c.SDL_Keycode, ctrl: bool, shift: bool) void {
        const f = &self.login_fields[self.login_sel];
        const max_field: u8 = if (self.login_ticket != null) 3 else 2;
        switch (key) {
            c.SDLK_TAB, c.SDLK_DOWN => {
                if (shift) {
                    self.login_sel = if (self.login_sel == 0) max_field else self.login_sel - 1;
                } else self.login_sel = if (self.login_sel >= max_field) 0 else self.login_sel + 1;
            },
            c.SDLK_UP => self.login_sel = if (self.login_sel == 0) max_field else self.login_sel - 1,
            c.SDLK_RETURN, c.SDLK_KP_ENTER => self.submitLogin(),
            c.SDLK_BACKSPACE => if (ctrl) f.killWord() else f.backspace(),
            c.SDLK_LEFT => f.left(),
            c.SDLK_RIGHT => f.right(),
            c.SDLK_HOME => f.home(),
            c.SDLK_END => f.end(),
            c.SDLK_ESCAPE => if (self.login_ticket) |t| {
                self.gpa.free(t);
                self.login_ticket = null;
                self.login_fields[3].wipe();
                self.login_sel = 2;
                self.login_error_len = 0;
            } else if (self.cur.slot != 0 and self.session == null and !self.login_busy) {
                // desistiu de adicionar a conta
                accounts.remove(self, self.cur);
                self.setNotice("desisti de adicionar a conta", .{}, false);
            },
            else => if (ctrl and key == c.SDLK_v) self.paste(f) else if (ctrl and key == c.SDLK_u) f.killToStart(),
        }
    }

    fn submitLogin(self: *App) void {
        if (self.login_busy) return;
        const instance = std.mem.trim(u8, self.login_fields[0].slice(), " ");
        if (!std.mem.eql(u8, instance, std.mem.trimEnd(u8, self.cur.instance, "/"))) {
            // outra instância: os clientes HTTP da conta são recriados para ela
            if (instance.len == 0 or instance.len > 512) return self.setLoginError(i18n.tr("URL da instância inválida"));
            accounts.setInstance(self, self.cur, instance) catch |err| {
                var eb: [96]u8 = undefined;
                return self.setLoginError(i18n.bufPrint(&eb, "não troquei de instância: {s}", .{@errorName(err)}) catch i18n.tr("erro"));
            };
        }
        const j = self.worker.newJob() catch return;
        const a = j.alloc();
        if (self.login_ticket) |t| {
            const code = std.mem.trim(u8, self.login_fields[3].slice(), " ");
            if (code.len == 0) return;
            const recovery = code.len > 8 or std.mem.findScalar(u8, code, '-') != null;
            j.kind = .{ .login_mfa = .{ .ticket = a.dupe(u8, t) catch return, .code = a.dupe(u8, code) catch return, .recovery = recovery } };
        } else {
            const email = std.mem.trim(u8, self.login_fields[1].slice(), " ");
            const pass = self.login_fields[2].slice();
            if (email.len == 0 or pass.len == 0) {
                self.setLoginError(i18n.tr("preencha e-mail e senha"));
                return;
            }
            j.kind = .{ .login = .{ .email = a.dupe(u8, email) catch return, .password = a.dupe(u8, pass) catch return } };
        }
        self.login_busy = true;
        self.login_error_len = 0;
        self.worker.submit(j);
    }

    fn overlayKey(self: *App, key: c.SDL_Keycode, ctrl: bool, alt: bool, shift: bool) void {
        if (self.overlay == .editor) return editor.onKey(self, key, ctrl, alt, shift);
        // capturando a tecla do push-to-talk: até o Esc vai para a tela de áudio
        if (self.overlay == .audio and self.asettings.capturing) return audio_settings.onKey(self, key);
        // configurações do servidor: Esc sai das permissões / desarma antes de fechar
        if (key == c.SDLK_ESCAPE and self.overlay == .server_settings and serversettings.back(self)) return;
        // "não" na confirmação de aplicar a categoria: volta para a tela dela
        if (key == c.SDLK_ESCAPE and self.overlay == .confirm and self.confirm != null and self.confirm.? == .category_apply) {
            self.freeConfirm();
            self.overlay = .server_settings;
            return;
        }
        // Esc num prompt aberto pelas configurações do servidor volta para elas
        if (key == c.SDLK_ESCAPE and self.overlay == .prompt) if (self.prompt) |p| if (p == .server_field or p == .server_password) {
            self.overlay_input.wipe();
            self.overlay_input.mask = false;
            self.prompt = null;
            self.overlay = .server_settings;
            return;
        };
        // meus bots: Esc volta um nível (ficha → lista) e cancela um prompt da tela
        if (key == c.SDLK_ESCAPE and self.overlay == .bots and bots_view.back(self)) return;
        if (key == c.SDLK_ESCAPE and self.overlay == .prompt) if (self.prompt) |p| if (p == .bot_field or p == .bot_password) {
            self.overlay_input.wipe();
            self.overlay_input.mask = false;
            self.prompt = null;
            self.overlay = .bots;
            return;
        };
        if (key == c.SDLK_ESCAPE) {
            const back = self.ed.return_to_editor;
            self.ed.return_to_editor = false;
            self.closeOverlay();
            if (back) self.overlay = .editor;
            return;
        }
        switch (self.overlay) {
            .discover => self.discoverKey(key, ctrl, shift),
            .profile => switch (key) {
                c.SDLK_RETURN, c.SDLK_KP_ENTER => self.profileDm(),
                else => {},
            },
            .confirm => switch (key) {
                c.SDLK_RETURN, c.SDLK_KP_ENTER => self.runConfirm(),
                else => {},
            },
            .help => switch (key) {
                c.SDLK_UP => self.overlay_sel -|= 1,
                c.SDLK_DOWN => self.overlay_sel += 1,
                c.SDLK_PAGEUP => self.overlay_sel -|= 10,
                c.SDLK_PAGEDOWN => self.overlay_sel += 10,
                else => self.closeOverlay(),
            },
            .audio => audio_settings.onKey(self, key),
            .user_menu => callview.onKey(self, key),
            .moderate => moderation.onKey(self, key, ctrl),
            .server_menu => servermenu.onKey(self, key),
            .notif_menu => notifmenu.onKey(self, key),
            .msg_menu => msgmenu.onKey(self, key),
            .settings => settings_view.onKey(self, key),
            .search => search_view.onKey(self, key),
            .image_view => imageview.onKey(self, key),
            .emoji_picker => emojipicker.onKey(self, key, ctrl, shift),
            .folder_menu => foldermenu.onKey(self, key),
            .server_search => server_search.onKey(self, key),
            .account => account_view.onKey(self, key),
            .bots => bots_view.onKey(self, key),
            .friends => friends_view.onKey(self, key),
            .server_settings => serversettings.onKey(self, key),
            .accounts => accounts_view.onKey(self, key),
            .prompt => switch (key) {
                c.SDLK_RETURN, c.SDLK_KP_ENTER => self.submitPrompt(),
                c.SDLK_TAB => if (self.prompt != null and self.prompt.? == .attach_file) self.completeAttachPath(),
                c.SDLK_BACKSPACE => if (ctrl) self.overlay_input.killWord() else self.overlay_input.backspace(),
                c.SDLK_LEFT => self.overlay_input.left(),
                c.SDLK_RIGHT => self.overlay_input.right(),
                c.SDLK_HOME => self.overlay_input.home(),
                c.SDLK_END => self.overlay_input.end(),
                else => if (ctrl and key == c.SDLK_v) self.paste(&self.overlay_input) else if (ctrl and key == c.SDLK_u) self.overlay_input.killToStart(),
            },
            .switcher, .palette, .links => switch (key) {
                c.SDLK_UP => self.overlay_sel -|= 1,
                c.SDLK_DOWN => self.overlay_sel += 1,
                c.SDLK_RETURN, c.SDLK_KP_ENTER => views.activatePicker(self),
                c.SDLK_BACKSPACE => {
                    self.overlay_input.backspace();
                    self.overlay_sel = 0;
                },
                else => if (ctrl and key == c.SDLK_n) {
                    self.overlay_sel += 1;
                } else if (ctrl and key == c.SDLK_p) {
                    self.overlay_sel -|= 1;
                },
            },
            else => {},
        }
    }

    // ---------------------------------------------------------------- comandos da paleta

    pub const Command = commands.Command;

    pub fn runCommand(self: *App, cmd: Command) void {
        self.runCommandArg(cmd, "");
    }

    /// Executa um comando (paleta, /comando, menus). `arg`: o que veio depois
    /// do /nome (vazio = abre o prompt quando o comando precisa de algo).
    pub fn runCommandArg(self: *App, cmd: Command, arg: []const u8) void {
        self.closeOverlay();
        switch (cmd) {
            .switcher => self.openOverlay(.switcher),
            .theme_editor => if (arg.len > 0) {
                if (self.library.find(arg)) |i| self.applyTheme(self.library.entries.items[i].theme, true) else self.setNotice("tema \"{s}\" não existe (F2 lista os temas)", .{arg}, true);
            } else editor.open(self),
            .audio_settings => audio_settings.open(self),
            .toggle_members => self.togglePanel(.members),
            .toggle_servers => self.togglePanel(.servers),
            .toggle_channels => self.togglePanel(.channels),
            .zen => self.toggleZen(),
            .density => self.theme.layout.density = if (self.theme.layout.density == .cozy) .compact else .cozy,
            .status_online => self.setStatus("Online", null),
            .status_idle => self.setStatus("Idle", null),
            .status_busy => self.setStatus("Busy", null),
            .status_focus => self.setStatus("Focus", null),
            .status_invisible => self.setStatus("Invisible", null),
            .status_text => if (arg.len > 0) {
                const pres = if (self.store.me()) |u| (if (u.status) |st| st.presence orelse "Online" else "Online") else "Online";
                self.setStatus(pres, arg);
            } else self.openPrompt(.status_text, i18n.tr("Texto de status (vazio = limpar)"), ""),
            .attach => if (arg.len > 0) self.attachTyped(arg) else self.openPrompt(.attach_file, i18n.tr("Anexar arquivo (caminho)"), "~/"),
            .discover => self.openDiscover(),
            .invite => if (arg.len > 0) self.previewInvite(arg) else self.openPrompt(.invite_code, i18n.tr("Convite (stt.gg/CODIGO, link ou código)"), ""),
            .discover_web => sys.openUrl("https://stt.gg/discover") catch |err| self.setNotice("não abriu: {s}", .{@errorName(err)}, true),
            .join_voice => self.joinVoiceHere(),
            .leave_voice => self.leaveVoice(),
            .mute => self.toggleMute(),
            .deafen => self.toggleDeafen(),
            .screen_share => self.toggleScreenShare(),
            .camera => self.toggleCamera(),
            .folder => foldermenu.command(self, arg),
            .search_user => server_search.command(self, arg),
            .copy_channel_id => if (self.sel_channel) |ch| {
                const z = self.fa().dupeSentinel(u8, ch, 0) catch return;
                _ = c.SDL_SetClipboardText(z.ptr);
                self.setNotice("ID do canal copiado", .{}, false);
            },
            .mark_read => self.ack(),
            .settings => settings_view.open(self),
            .search => if (self.sel_channel == null) self.setNotice("abra um canal primeiro", .{}, true) else if (arg.len > 0) search_view.start(self, arg, false) else self.openPrompt(.search, i18n.tr("Buscar neste canal"), ""),
            .pinned => search_view.start(self, "", true),
            .friends => friends_view.open(self),
            .account => account_view.open(self),
            .bots => bots_view.open(self),
            .server_menu => if (self.currentServer()) |sv| servermenu.open(self, sv._id, 30, 6) else self.setNotice("abra um servidor primeiro", .{}, true),
            .member_menu => if (arg.len > 0) self.openMemberMenu(arg) else self.openPrompt(.member_menu, i18n.tr("Menu de qual membro? (@membro)"), "@"),
            .folder_menu => if (self.currentServer()) |sv| {
                if (self.store.sidebar.folderOf(sv._id)) |fi| foldermenu.open(self, fi, 30, 6) else self.setNotice("este servidor não está numa pasta (/pasta nome põe numa)", .{}, true);
            } else self.setNotice("abra um servidor primeiro", .{}, true),
            .server_settings => if (self.currentServer()) |sv| serversettings.open(self, sv._id) else self.setNotice("abra um servidor primeiro", .{}, true),
            .notif_channel => if (self.sel_channel) |ch| notifmenu.open(self, .channel, ch, 30, 6),
            .notif_server => if (self.currentServer()) |sv| notifmenu.open(self, .server, sv._id, 30, 6) else self.setNotice("abra um servidor primeiro", .{}, true),
            .emoji => emojipicker.openInsert(self),
            .shrug => {}, // tratado no envio (sendInput)
            .help => self.openOverlay(.help),
            .accounts => accounts_view.open(self),
            .add_account => accounts.add(self),
            .logout => self.openConfirm(.{ .logout = {} }, "Sair da conta? A sessão salva será apagada.", .{}),
            .quit => {
                self.running = false;
                self.quit_reason = "comando Fechar o toca";
            },
        }
        self.dirty = true;
    }

    pub fn confirmOpenUrl(self: *App, url: []const u8) void {
        if (!sys.isSafeUrl(url)) {
            self.setNotice("link recusado (esquema ou caracteres inválidos)", .{}, true);
            return;
        }
        const u = self.gpa.dupe(u8, url) catch return;
        const host = markdown.urlHost(url);
        self.openConfirm(.{ .open_url = u }, "Abrir no navegador?\n\n{s}\n\ndomínio: {s}", .{ url, host });
    }
};

/// Nome de tecla do SDL ("Right Ctrl", "F12", "`") → código.
fn keyFromName(name: []const u8) c.SDL_Keycode {
    var buf: [64]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{name}, 0) catch return c.SDLK_UNKNOWN;
    return c.SDL_GetKeyFromName(z.ptr);
}
