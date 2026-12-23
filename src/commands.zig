//! Registro único dos comandos do toca: cada ação tem rótulo, `/nome` (com
//! apelidos), atalho de teclado e argumento opcional. A paleta (Ctrl+P), o
//! autocompletar de `/` no campo e os menus usam esta lista — assim o mesmo
//! comando aparece igual em todo lugar e cada um usa o jeito que preferir.
const std = @import("std");
const i18n = @import("i18n.zig");

pub const Command = enum {
    switcher,
    search,
    pinned,
    attach,
    mark_read,
    notif_channel,
    notif_server,
    friends,
    account,
    bots,
    server_settings,
    server_menu,
    member_menu,
    folder_menu,
    settings,
    theme_editor,
    audio_settings,
    accounts,
    add_account,
    status_online,
    status_idle,
    status_busy,
    status_focus,
    status_invisible,
    status_text,
    join_voice,
    leave_voice,
    mute,
    deafen,
    screen_share,
    camera,
    discover,
    invite,
    discover_web,
    toggle_members,
    toggle_servers,
    toggle_channels,
    zen,
    density,
    copy_channel_id,
    folder,
    search_user,
    emoji,
    shrug,
    help,
    logout,
    quit,
};

pub const Info = struct {
    label: []const u8,
    /// nome depois da barra em português, inglês e espanhol (vazio = sem /)
    slash: [3][]const u8 = .{ "", "", "" },
    aliases: []const []const u8 = &.{},
    /// atalho, como aparece para a pessoa
    key: []const u8 = "",
    /// o que vai depois do /nome (null = não recebe nada)
    arg: ?[]const u8 = null,
    /// só aparece no /, não na paleta
    slash_only: bool = false,

    /// Nome depois da barra no idioma da interface.
    pub fn name(i: Info) []const u8 {
        return i.slash[@backingInt(i18n.lang())];
    }
};

pub fn info(cmd: Command) Info {
    return switch (cmd) {
        .switcher => .{ .label = i18n.tr("Ir para canal, DM ou servidor…"), .slash = .{ "ir", "go", "ir" }, .key = "Ctrl+K" },
        .search => .{ .label = i18n.tr("Buscar mensagens neste canal"), .slash = .{ "buscar", "search", "buscar" }, .aliases = &.{"search"}, .key = "Ctrl+F", .arg = i18n.tr("texto") },
        .pinned => .{ .label = i18n.tr("Mensagens fixadas deste canal (P fixa uma)"), .slash = .{ "fixadas", "pinned", "fijados" }, .aliases = &.{"pins"} },
        .attach => .{ .label = i18n.tr("Anexar arquivo"), .slash = .{ "anexar", "attach", "adjuntar" }, .aliases = &.{"upload"}, .key = "Ctrl+O", .arg = i18n.tr("caminho") },
        .mark_read => .{ .label = i18n.tr("Marcar canal como lido"), .slash = .{ "lido", "read", "leido" } },
        .notif_channel => .{ .label = i18n.tr("Notificações deste canal (também: botão direito no canal)"), .slash = .{ "notificacoes", "notifications", "notificaciones" }, .aliases = &.{"notificações"} },
        .notif_server => .{ .label = i18n.tr("Notificações deste servidor (também: botão direito nele)"), .slash = .{ "notificacoes-servidor", "server-notifications", "notificaciones-servidor" } },
        .friends => .{ .label = i18n.tr("Amigos, pedidos e bloqueados"), .slash = .{ "amigos", "friends", "amigos" }, .aliases = &.{"friends"} },
        .account => .{ .label = i18n.tr("Minha conta: perfil, avatar, bio e sessões"), .slash = .{ "conta", "account", "cuenta" }, .aliases = &.{"perfil"} },
        .bots => .{ .label = i18n.tr("Meus bots: criar, token, convite, perfil"), .slash = .{ "bots", "bots", "bots" }, .aliases = &.{"meus-bots"} },
        .server_settings => .{ .label = i18n.tr("Configurações deste servidor: canais, cargos, membros, convites"), .slash = .{ "servidor", "server", "servidor" }, .aliases = &.{"server"} },
        .server_menu => .{ .label = i18n.tr("Menu deste servidor: marcar lido, convite, identidade, sair (botão direito no ícone)"), .slash = .{ "menu-servidor", "server-menu", "menu-servidor" } },
        .member_menu => .{ .label = i18n.tr("Menu de um membro: perfil, DM, cargos, expulsar… (botão direito no membro)"), .slash = .{ "membro", "member", "miembro" }, .arg = i18n.tr("@membro") },
        .folder_menu => .{ .label = i18n.tr("Menu da pasta deste servidor: renomear, marcar lido, apagar (botão direito na pasta)"), .slash = .{ "menu-pasta", "folder-menu", "menu-carpeta" } },
        .settings => .{ .label = i18n.tr("Configurações"), .slash = .{ "config", "settings", "ajustes" }, .aliases = &.{ "configurações", "configuracoes" }, .key = "F4" },
        .theme_editor => .{ .label = i18n.tr("Tema: editor (ou /tema nome para trocar)"), .slash = .{ "tema", "theme", "tema" }, .key = "F2", .arg = i18n.tr("nome do tema") },
        .audio_settings => .{ .label = i18n.tr("Áudio: microfone, saída, push-to-talk"), .slash = .{ "audio", "audio", "audio" }, .aliases = &.{"áudio"}, .key = "F3" },
        .accounts => .{ .label = i18n.tr("Contas: trocar ou abrir noutra janela"), .slash = .{ "contas", "accounts", "cuentas" }, .key = "Alt+A" },
        .add_account => .{ .label = i18n.tr("Adicionar outra conta"), .slash = .{ "nova-conta", "new-account", "nueva-cuenta" } },
        .status_online => .{ .label = i18n.tr("Status: online"), .slash = .{ "online", "online", "en-linea" } },
        .status_idle => .{ .label = i18n.tr("Status: ausente"), .slash = .{ "ausente", "idle", "ausente" } },
        .status_busy => .{ .label = i18n.tr("Status: ocupado (sem notificações)"), .slash = .{ "ocupado", "busy", "ocupado" } },
        .status_focus => .{ .label = i18n.tr("Status: foco (só menções notificam)"), .slash = .{ "foco", "focus", "concentrado" } },
        .status_invisible => .{ .label = i18n.tr("Status: invisível"), .slash = .{ "invisivel", "invisible", "invisible" }, .aliases = &.{"invisível"} },
        .status_text => .{ .label = i18n.tr("Texto de status"), .slash = .{ "status", "status", "estado" }, .arg = i18n.tr("texto (vazio limpa)") },
        .join_voice => .{ .label = i18n.tr("Entrar na chamada deste canal"), .slash = .{ "entrar", "join", "entrar" }, .key = "Alt+J" },
        .leave_voice => .{ .label = i18n.tr("Sair da chamada"), .slash = .{ "sair-voz", "leave", "salir-voz" }, .key = "Alt+L" },
        .mute => .{ .label = i18n.tr("Mutar/desmutar microfone"), .slash = .{ "mutar", "mute", "silenciar" }, .key = "Ctrl+M / Alt+M" },
        .deafen => .{ .label = i18n.tr("Ensurdecer/ouvir"), .slash = .{ "surdo", "deafen", "ensordecer" }, .key = "Alt+D" },
        .screen_share => .{ .label = i18n.tr("Transmitir a tela (na chamada)"), .slash = .{ "tela", "screen", "pantalla" }, .key = "Alt+T" },
        .camera => .{ .label = i18n.tr("Ligar/desligar a câmera (na chamada)"), .slash = .{ "camera", "camera", "camara" }, .aliases = &.{"câmera"}, .key = "Alt+C" },
        .discover => .{ .label = i18n.tr("Discover: servidores, bots e temas"), .slash = .{ "discover", "discover", "discover" } },
        .invite => .{ .label = i18n.tr("Entrar por convite (stt.gg/CODIGO)"), .slash = .{ "convite", "invite", "invitacion" }, .aliases = &.{"invite"}, .arg = i18n.tr("código ou link") },
        .discover_web => .{ .label = i18n.tr("Abrir o Discover no navegador"), .slash = .{ "discover-web", "discover-web", "discover-web" } },
        .toggle_members => .{ .label = i18n.tr("Mostrar/ocultar membros"), .slash = .{ "membros", "members", "miembros" }, .key = "Alt+B" },
        .toggle_servers => .{ .label = i18n.tr("Mostrar/ocultar servidores"), .slash = .{ "servidores", "servers", "servidores" }, .key = "Alt+S" },
        .toggle_channels => .{ .label = i18n.tr("Mostrar/ocultar canais"), .slash = .{ "canais", "channels", "canales" }, .key = "Alt+H" },
        .zen => .{ .label = i18n.tr("Só o chat: recolher/mostrar todos os painéis"), .slash = .{ "zen", "zen", "zen" }, .aliases = &.{"so-chat"}, .key = "Alt+Z" },
        .density => .{ .label = i18n.tr("Alternar densidade (compacta/confortável)"), .slash = .{ "densidade", "density", "densidad" } },
        .copy_channel_id => .{ .label = i18n.tr("Copiar ID do canal"), .slash = .{ "id", "id", "id" } },
        .folder => .{ .label = i18n.tr("Mover este servidor para uma pasta (botão direito também)"), .slash = .{ "pasta", "folder", "carpeta" }, .aliases = &.{"folder"}, .arg = i18n.tr("nome da pasta") },
        .search_user => .{ .label = i18n.tr("Mensagens de um membro no servidor (botão direito no membro também)"), .slash = .{ "de", "from", "de" }, .aliases = &.{"buscar-membro"}, .arg = i18n.tr("@membro [texto]") },
        .emoji => .{ .label = i18n.tr("Escolher um emoji para a mensagem"), .slash = .{ "emoji", "emoji", "emoji" }, .key = "Alt+E" },
        .shrug => .{ .label = i18n.tr("Enviar ¯\\_(ツ)_/¯ (depois do texto)"), .slash = .{ "shrug", "shrug", "shrug" }, .arg = i18n.tr("texto"), .slash_only = true },
        .help => .{ .label = i18n.tr("Atalhos de teclado"), .slash = .{ "ajuda", "help", "ayuda" }, .aliases = &.{"help"}, .key = "F1 / ?" },
        .logout => .{ .label = i18n.tr("Sair da conta (logout)"), .slash = .{ "logout", "logout", "cerrar-sesion" } },
        .quit => .{ .label = i18n.tr("Fechar o toca"), .slash = .{ "fechar", "quit", "cerrar" }, .key = "Ctrl+Q" },
    };
}

/// Comando por nome de barra, em qualquer idioma (ou apelido).
pub fn fromSlash(name: []const u8) ?Command {
    for (std.enums.values(Command)) |cmd| {
        const i = info(cmd);
        for (i.slash) |s| if (s.len > 0 and std.mem.eql(u8, s, name)) return cmd;
        for (i.aliases) |al| if (std.mem.eql(u8, al, name)) return cmd;
    }
    return null;
}

test "comandos de barra" {
    try std.testing.expectEqual(Command.search, fromSlash("buscar").?);
    try std.testing.expectEqual(Command.search, fromSlash("search").?);
    try std.testing.expectEqual(Command.folder, fromSlash("carpeta").?);
    try std.testing.expect(fromSlash("naoexiste") == null);
    // nomes únicos (um /x não pode levar a dois comandos)
    for (std.enums.values(Command)) |a| for (std.enums.values(Command)) |b| {
        if (a == b) continue;
        const ia = info(a);
        const ib = info(b);
        for (ia.slash) |x| {
            for (ib.slash) |y| try std.testing.expect(x.len == 0 or !std.mem.eql(u8, x, y));
            for (ib.aliases) |y| try std.testing.expect(!std.mem.eql(u8, x, y));
        }
    };
}
