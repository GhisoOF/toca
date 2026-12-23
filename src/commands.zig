//! Registro único dos comandos do toca: cada ação tem rótulo, `/nome` (com
//! apelidos), atalho de teclado e argumento opcional. A paleta (Ctrl+P), o
//! autocompletar de `/` no campo e os menus usam esta lista — assim o mesmo
//! comando aparece igual em todo lugar e cada um usa o jeito que preferir.
const std = @import("std");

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
    /// nome depois da barra (vazio = sem comando /)
    slash: []const u8 = "",
    aliases: []const []const u8 = &.{},
    /// atalho, como aparece para a pessoa
    key: []const u8 = "",
    /// o que vai depois do /nome (null = não recebe nada)
    arg: ?[]const u8 = null,
    /// só aparece no /, não na paleta
    slash_only: bool = false,
};

pub fn info(cmd: Command) Info {
    return switch (cmd) {
        .switcher => .{ .label = "Ir para canal, DM ou servidor…", .slash = "ir", .key = "Ctrl+K" },
        .search => .{ .label = "Buscar mensagens neste canal", .slash = "buscar", .aliases = &.{"search"}, .key = "Ctrl+F", .arg = "texto" },
        .pinned => .{ .label = "Mensagens fixadas deste canal (P fixa uma)", .slash = "fixadas", .aliases = &.{"pins"} },
        .attach => .{ .label = "Anexar arquivo", .slash = "anexar", .aliases = &.{"upload"}, .key = "Ctrl+O", .arg = "caminho" },
        .mark_read => .{ .label = "Marcar canal como lido", .slash = "lido" },
        .notif_channel => .{ .label = "Notificações deste canal (também: botão direito no canal)", .slash = "notificacoes", .aliases = &.{"notificações"} },
        .notif_server => .{ .label = "Notificações deste servidor (também: botão direito nele)", .slash = "notificacoes-servidor" },
        .friends => .{ .label = "Amigos, pedidos e bloqueados", .slash = "amigos", .aliases = &.{"friends"} },
        .account => .{ .label = "Minha conta: perfil, avatar, bio e sessões", .slash = "conta", .aliases = &.{"perfil"} },
        .bots => .{ .label = "Meus bots: criar, token, convite, perfil", .slash = "bots", .aliases = &.{"meus-bots"} },
        .server_settings => .{ .label = "Configurações deste servidor: canais, cargos, membros, convites", .slash = "servidor", .aliases = &.{"server"} },
        .server_menu => .{ .label = "Menu deste servidor: marcar lido, convite, identidade, sair (botão direito no ícone)", .slash = "menu-servidor" },
        .member_menu => .{ .label = "Menu de um membro: perfil, DM, cargos, expulsar… (botão direito no membro)", .slash = "membro", .arg = "@membro" },
        .folder_menu => .{ .label = "Menu da pasta deste servidor: renomear, marcar lido, apagar (botão direito na pasta)", .slash = "menu-pasta" },
        .settings => .{ .label = "Configurações", .slash = "config", .aliases = &.{ "configurações", "configuracoes" }, .key = "F4" },
        .theme_editor => .{ .label = "Tema: editor (ou /tema nome para trocar)", .slash = "tema", .key = "F2", .arg = "nome do tema" },
        .audio_settings => .{ .label = "Áudio: microfone, saída, push-to-talk", .slash = "audio", .aliases = &.{"áudio"}, .key = "F3" },
        .accounts => .{ .label = "Contas: trocar ou abrir noutra janela", .slash = "contas", .key = "Alt+A" },
        .add_account => .{ .label = "Adicionar outra conta", .slash = "nova-conta" },
        .status_online => .{ .label = "Status: online", .slash = "online" },
        .status_idle => .{ .label = "Status: ausente", .slash = "ausente" },
        .status_busy => .{ .label = "Status: ocupado (sem notificações)", .slash = "ocupado" },
        .status_focus => .{ .label = "Status: foco (só menções notificam)", .slash = "foco" },
        .status_invisible => .{ .label = "Status: invisível", .slash = "invisivel", .aliases = &.{"invisível"} },
        .status_text => .{ .label = "Texto de status", .slash = "status", .arg = "texto (vazio limpa)" },
        .join_voice => .{ .label = "Entrar na chamada deste canal", .slash = "entrar", .key = "Alt+J" },
        .leave_voice => .{ .label = "Sair da chamada", .slash = "sair-voz", .key = "Alt+L" },
        .mute => .{ .label = "Mutar/desmutar microfone", .slash = "mutar", .key = "Ctrl+M / Alt+M" },
        .deafen => .{ .label = "Ensurdecer/ouvir", .slash = "surdo", .key = "Alt+D" },
        .screen_share => .{ .label = "Transmitir a tela (na chamada)", .slash = "tela", .key = "Alt+T" },
        .camera => .{ .label = "Ligar/desligar a câmera (na chamada)", .slash = "camera", .aliases = &.{"câmera"}, .key = "Alt+C" },
        .discover => .{ .label = "Discover: servidores, bots e temas", .slash = "discover" },
        .invite => .{ .label = "Entrar por convite (stt.gg/CODIGO)", .slash = "convite", .aliases = &.{"invite"}, .arg = "código ou link" },
        .discover_web => .{ .label = "Abrir o Discover no navegador", .slash = "discover-web" },
        .toggle_members => .{ .label = "Mostrar/ocultar membros", .slash = "membros", .key = "Alt+B" },
        .toggle_servers => .{ .label = "Mostrar/ocultar servidores", .slash = "servidores", .key = "Alt+S" },
        .toggle_channels => .{ .label = "Mostrar/ocultar canais", .slash = "canais", .key = "Alt+H" },
        .zen => .{ .label = "Só o chat: recolher/mostrar todos os painéis", .slash = "zen", .aliases = &.{"so-chat"}, .key = "Alt+Z" },
        .density => .{ .label = "Alternar densidade (compacta/confortável)", .slash = "densidade" },
        .copy_channel_id => .{ .label = "Copiar ID do canal", .slash = "id" },
        .folder => .{ .label = "Mover este servidor para uma pasta (botão direito também)", .slash = "pasta", .aliases = &.{"folder"}, .arg = "nome da pasta" },
        .search_user => .{ .label = "Mensagens de um membro no servidor (botão direito no membro também)", .slash = "de", .aliases = &.{"buscar-membro"}, .arg = "@membro [texto]" },
        .emoji => .{ .label = "Escolher um emoji para a mensagem", .slash = "emoji", .key = "Alt+E" },
        .shrug => .{ .label = "Enviar ¯\\_(ツ)_/¯ (depois do texto)", .slash = "shrug", .arg = "texto", .slash_only = true },
        .help => .{ .label = "Atalhos de teclado", .slash = "ajuda", .aliases = &.{"help"}, .key = "F1 / ?" },
        .logout => .{ .label = "Sair da conta (logout)", .slash = "logout" },
        .quit => .{ .label = "Fechar o toca", .slash = "fechar", .key = "Ctrl+Q" },
    };
}

/// Comando por nome de barra (ou apelido).
pub fn fromSlash(name: []const u8) ?Command {
    for (std.enums.values(Command)) |cmd| {
        const i = info(cmd);
        if (i.slash.len > 0 and std.mem.eql(u8, i.slash, name)) return cmd;
        for (i.aliases) |al| if (std.mem.eql(u8, al, name)) return cmd;
    }
    return null;
}

test "comandos de barra" {
    try std.testing.expectEqual(Command.search, fromSlash("buscar").?);
    try std.testing.expectEqual(Command.search, fromSlash("search").?);
    try std.testing.expect(fromSlash("naoexiste") == null);
    // nomes únicos (um /x não pode levar a dois comandos)
    for (std.enums.values(Command)) |a| for (std.enums.values(Command)) |b| {
        if (a == b) continue;
        const ia = info(a);
        const ib = info(b);
        if (ia.slash.len > 0) try std.testing.expect(!std.mem.eql(u8, ia.slash, ib.slash));
    };
}
