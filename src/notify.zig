//! Notificações do sistema pelo D-Bus (org.freedesktop.Notifications), numa
//! thread própria com conexão privada (as chamadas bloqueiam um pouco e não
//! podem segurar o loop do SDL).
//!
//! - Uma notificação por canal: a nova substitui a anterior (`replaces_id`).
//! - Clicar ("default") manda `notify_open` para o app abrir o canal.
//! - Texto remoto: sem controle/bidi e com `& < >` escapados (o servidor de
//!   notificações pode interpretar markup no corpo).
//! - Sem sessão D-Bus (ou sem servidor de notificações): fica desligado e
//!   avisa uma vez no log.
const std = @import("std");
const i18n = @import("i18n.zig");
const c = @import("c");
const ev = @import("events.zig");
const width = @import("ui/width.zig");
const Queue = @import("util/queue.zig").Queue;
const Sink = @import("net/bonfire.zig").Sink;
const DBusErr = @import("util/dbus.zig").Err;

const log = std.log.scoped(.notificar);

const bus = "org.freedesktop.Notifications";
const obj = "/org/freedesktop/Notifications";
const iface = "org.freedesktop.Notifications";

pub const max_title = 160;
pub const max_body = 300;

pub const Request = struct {
    slot: u8,
    channel: []u8,
    title: []u8,
    body: []u8,
    /// pede o som "message-new-instant" (tema de sons freedesktop)
    sound: bool = false,

    fn destroy(r: *Request, gpa: std.mem.Allocator) void {
        gpa.free(r.channel);
        gpa.free(r.title);
        gpa.free(r.body);
        gpa.destroy(r);
    }
};

/// id do servidor de notificações ↔ canal (para substituir e para o clique)
const Shown = struct { id: u32, slot: u8, channel: [32]u8, len: u8 };

pub const Notifier = struct {
    gpa: std.mem.Allocator,
    sink: Sink,
    queue: Queue(*Request),
    stop: std.atomic.Value(bool) = .init(false),
    /// false depois que a conexão falhou (aí nem enfileira)
    available: std.atomic.Value(bool) = .init(true),
    thread: ?std.Thread = null,
    shown: [32]Shown = undefined,
    shown_n: usize = 0,

    pub fn init(n: *Notifier, gpa: std.mem.Allocator, io: std.Io, sink: Sink) void {
        n.* = .{ .gpa = gpa, .sink = sink, .queue = .init(gpa, io) };
        n.queue.max = 64;
    }

    pub fn start(n: *Notifier) void {
        n.thread = std.Thread.spawn(.{}, run, .{n}) catch |err| {
            log.warn("sem thread de notificações: {s}", .{@errorName(err)});
            n.available.store(false, .release);
            return;
        };
    }

    pub fn deinit(n: *Notifier) void {
        n.stop.store(true, .release);
        n.queue.close();
        if (n.thread) |t| t.join();
        n.thread = null;
        while (n.queue.tryPop()) |r| r.destroy(n.gpa);
        n.queue.deinit();
    }

    /// Enfileira (copia tudo). Texto já limpo por `cleanText`.
    pub fn show(n: *Notifier, slot: u8, channel: []const u8, title: []const u8, body: []const u8, sound: bool) void {
        if (!n.available.load(.acquire) or channel.len > 32) return;
        const r = n.gpa.create(Request) catch return;
        r.* = .{
            .slot = slot,
            .channel = n.gpa.dupe(u8, channel) catch return n.gpa.destroy(r),
            .title = n.gpa.dupe(u8, title) catch {
                n.gpa.free(r.channel);
                return n.gpa.destroy(r);
            },
            .body = n.gpa.dupe(u8, body) catch {
                n.gpa.free(r.channel);
                n.gpa.free(r.title);
                return n.gpa.destroy(r);
            },
        };
        r.sound = sound;
        n.queue.push(r) catch r.destroy(n.gpa);
    }

    fn run(n: *Notifier) void {
        _ = c.dbus_threads_init_default();
        var err: DBusErr = .{};
        err.init();
        defer err.free();
        const conn = c.dbus_bus_get_private(c.DBUS_BUS_SESSION, err.ptr()) orelse {
            log.info("sem sessão D-Bus: notificações do sistema desligadas", .{});
            n.available.store(false, .release);
            return;
        };
        defer {
            c.dbus_connection_close(conn);
            c.dbus_connection_unref(conn);
        }
        c.dbus_connection_set_exit_on_disconnect(conn, 0);
        c.dbus_bus_add_match(conn, "type='signal',interface='org.freedesktop.Notifications'", err.ptr());
        if (err.isSet()) {
            err.free();
            err.init();
        }
        while (!n.stop.load(.acquire)) {
            while (n.queue.tryPop()) |r| {
                defer r.destroy(n.gpa);
                n.send(conn, r);
            }
            _ = c.dbus_connection_read_write(conn, 200);
            while (c.dbus_connection_pop_message(conn)) |m| {
                defer c.dbus_message_unref(m);
                n.signal(m);
            }
        }
    }

    fn findShown(n: *Notifier, slot: u8, channel: []const u8) ?*Shown {
        for (n.shown[0..n.shown_n]) |*s| if (s.slot == slot and std.mem.eql(u8, s.channel[0..s.len], channel)) return s;
        return null;
    }

    fn send(n: *Notifier, conn: *c.DBusConnection, r: *Request) void {
        const prev = n.findShown(r.slot, r.channel);
        const m = c.dbus_message_new_method_call(bus, obj, iface, "Notify") orelse return;
        defer c.dbus_message_unref(m);
        var it: c.DBusMessageIter = undefined;
        c.dbus_message_iter_init_append(m, &it);
        const app_name: [*:0]const u8 = "toca";
        var replaces: u32 = if (prev) |p| p.id else 0;
        const icon: [*:0]const u8 = "toca";
        var tz: [max_title + 1]u8 = undefined;
        var bz: [max_body * 2 + 1]u8 = undefined;
        const title = std.fmt.bufPrintSentinel(&tz, "{s}", .{r.title[0..@min(r.title.len, max_title)]}, 0) catch return;
        const body = std.fmt.bufPrintSentinel(&bz, "{s}", .{r.body[0..@min(r.body.len, max_body * 2)]}, 0) catch return;
        var p_app = app_name;
        var p_icon = icon;
        var p_title: [*:0]const u8 = title.ptr;
        var p_body: [*:0]const u8 = body.ptr;
        _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_STRING, @ptrCast(&p_app));
        _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_UINT32, @ptrCast(&replaces));
        _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_STRING, @ptrCast(&p_icon));
        _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_STRING, @ptrCast(&p_title));
        _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_STRING, @ptrCast(&p_body));
        // ações: clicar na notificação abre o canal
        var acts: c.DBusMessageIter = undefined;
        _ = c.dbus_message_iter_open_container(&it, c.DBUS_TYPE_ARRAY, "s", &acts);
        var ob: [32]u8 = undefined;
        const open_label = std.fmt.bufPrintSentinel(&ob, "{s}", .{i18n.tr("Abrir")}, 0) catch "toca";
        for ([_][*:0]const u8{ "default", open_label.ptr }) |s| {
            var sp = s;
            _ = c.dbus_message_iter_append_basic(&acts, c.DBUS_TYPE_STRING, @ptrCast(&sp));
        }
        _ = c.dbus_message_iter_close_container(&it, &acts);
        // dicas: o .desktop do toca e a categoria de mensagem recebida
        var hints: c.DBusMessageIter = undefined;
        _ = c.dbus_message_iter_open_container(&it, c.DBUS_TYPE_ARRAY, "{sv}", &hints);
        const with_sound = [_][2][*:0]const u8{ .{ "desktop-entry", "toca" }, .{ "category", "im.received" }, .{ "sound-name", "message-new-instant" } };
        for (if (r.sound) with_sound[0..] else with_sound[0..2]) |kv| {
            var ent: c.DBusMessageIter = undefined;
            var v: c.DBusMessageIter = undefined;
            _ = c.dbus_message_iter_open_container(&hints, c.DBUS_TYPE_DICT_ENTRY, null, &ent);
            var k = kv[0];
            _ = c.dbus_message_iter_append_basic(&ent, c.DBUS_TYPE_STRING, @ptrCast(&k));
            _ = c.dbus_message_iter_open_container(&ent, c.DBUS_TYPE_VARIANT, "s", &v);
            var val = kv[1];
            _ = c.dbus_message_iter_append_basic(&v, c.DBUS_TYPE_STRING, @ptrCast(&val));
            _ = c.dbus_message_iter_close_container(&ent, &v);
            _ = c.dbus_message_iter_close_container(&hints, &ent);
        }
        _ = c.dbus_message_iter_close_container(&it, &hints);
        var timeout: i32 = -1;
        _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_INT32, @ptrCast(&timeout));

        var err: DBusErr = .{};
        err.init();
        defer err.free();
        const reply = c.dbus_connection_send_with_reply_and_block(conn, m, 2000, err.ptr()) orelse {
            log.info("servidor de notificações não respondeu: {s}", .{if (err.message) |msg| std.mem.span(msg) else "?"});
            return;
        };
        defer c.dbus_message_unref(reply);
        var rit: c.DBusMessageIter = undefined;
        if (c.dbus_message_iter_init(reply, &rit) == 0 or c.dbus_message_iter_get_arg_type(&rit) != c.DBUS_TYPE_UINT32) return;
        var id: u32 = 0;
        c.dbus_message_iter_get_basic(&rit, @ptrCast(&id));
        if (prev) |p| {
            p.id = id;
            return;
        }
        // guarda (a tabela é pequena: descarta a mais antiga)
        if (n.shown_n == n.shown.len) {
            std.mem.copyForwards(Shown, n.shown[0 .. n.shown.len - 1], n.shown[1..]);
            n.shown_n -= 1;
        }
        var s: Shown = .{ .id = id, .slot = r.slot, .channel = undefined, .len = @intCast(r.channel.len) };
        @memcpy(s.channel[0..r.channel.len], r.channel);
        n.shown[n.shown_n] = s;
        n.shown_n += 1;
    }

    fn signal(n: *Notifier, m: *c.DBusMessage) void {
        const clicked = c.dbus_message_is_signal(m, iface, "ActionInvoked") != 0;
        const closed = c.dbus_message_is_signal(m, iface, "NotificationClosed") != 0;
        if (!clicked and !closed) return;
        var it: c.DBusMessageIter = undefined;
        if (c.dbus_message_iter_init(m, &it) == 0 or c.dbus_message_iter_get_arg_type(&it) != c.DBUS_TYPE_UINT32) return;
        var id: u32 = 0;
        c.dbus_message_iter_get_basic(&it, @ptrCast(&id));
        var idx: ?usize = null;
        for (n.shown[0..n.shown_n], 0..) |s, i| if (s.id == id) {
            idx = i;
        };
        const i = idx orelse return;
        const s = n.shown[i];
        // tira da tabela (fechou ou foi clicada)
        std.mem.copyForwards(Shown, n.shown[i .. n.shown_n - 1], n.shown[i + 1 .. n.shown_n]);
        n.shown_n -= 1;
        if (!clicked) return;
        const e = ev.Event.create(n.gpa) catch return;
        e.kind = .{ .notify_open = e.alloc().dupe(u8, s.channel[0..s.len]) catch {
            e.destroy(n.gpa);
            return;
        } };
        e.conta = s.slot;
        n.sink.post(e);
    }
};

/// Texto remoto pronto para a notificação: sem controle/bidi, uma linha,
/// com `& < >` escapados (o corpo pode ser lido como markup) e cortado.
pub fn cleanText(a: std.mem.Allocator, s: []const u8, max: usize) ![]const u8 {
    const safe = try width.sanitizeMax(a, s, max);
    // cortou? (o tamanho pode mudar só pela troca de controle/bidi por "?")
    const cut = (try width.sanitizeMax(a, s, max + 4)).len > safe.len;
    var out: std.ArrayList(u8) = .empty;
    for (safe) |b| switch (b) {
        '&' => try out.appendSlice(a, "&amp;"),
        '<' => try out.appendSlice(a, "&lt;"),
        '>' => try out.appendSlice(a, "&gt;"),
        else => try out.append(a, b),
    };
    if (cut) try out.appendSlice(a, "…");
    return out.items;
}

test "texto da notificação" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("a &lt;b&gt; &amp; c", try cleanText(a, "a <b> & c", 100));
    try std.testing.expectEqualStrings("x?y", try cleanText(a, "x\u{202E}y", 100));
    try std.testing.expectEqualStrings("abc…", try cleanText(a, "abcdef", 3));
}
