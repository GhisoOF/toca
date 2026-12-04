//! Captura no Wayland pelo portal (xdg-desktop-portal ScreenCast) + PipeWire.
//!
//! CreateSession → SelectSources (tela ou janela, cursor junto) → Start (o
//! compositor mostra o seletor; no Hyprland é o hyprland-share-picker) →
//! OpenPipeWireRemote (fd) → PipeWire (capture/pw_shim.c) no node do stream.
//! Cada chamada devolve um "Request" e a resposta chega como sinal
//! org.freedesktop.portal.Request.Response nesse caminho.
//!
//! Bloqueia até a pessoa escolher (até 2 min): rode numa thread própria.
const std = @import("std");
const c = @import("c");
const capture = @import("capture.zig");
const sys = @import("../util/sys.zig");

const log = std.log.scoped(.tela);

const bus = "org.freedesktop.portal.Desktop";
const obj = "/org/freedesktop/portal/desktop";
const iface = "org.freedesktop.portal.ScreenCast";

/// DBusError tem bitfields: o translate-c deixa opaco. Mesmo layout do C
/// (name, message, 5 bits num unsigned int, padding1).
const DBusErr = extern struct {
    name: [*c]const u8 = null,
    message: [*c]const u8 = null,
    dummy: c_uint = 0,
    padding1: ?*anyopaque = null,

    fn init(e: *DBusErr) void {
        c.dbus_error_init(@ptrCast(e));
    }
    fn free(e: *DBusErr) void {
        c.dbus_error_free(@ptrCast(e));
    }
    fn isSet(e: *DBusErr) bool {
        return c.dbus_error_is_set(@ptrCast(e)) != 0;
    }
    fn ptr(e: *DBusErr) *c.DBusError {
        return @ptrCast(e);
    }
};

pub const Error = error{ NoBus, Portal, Cancelled, Timeout, NoStream, PipeWire, OutOfMemory, NoSpaceLeft };

pub const Portal = struct {
    gpa: std.mem.Allocator,
    conn: *c.DBusConnection,
    session: [256]u8 = undefined,
    session_len: usize = 0,
    pw: ?*c.struct_toca_pw = null,

    /// Pergunta ao portal e abre o stream. `cancel` (opcional) aborta a espera.
    pub fn open(gpa: std.mem.Allocator, cancel: ?*const std.atomic.Value(bool)) Error!capture.Source {
        _ = c.dbus_threads_init_default();
        var err: DBusErr = .{};
        err.init();
        // conexão privada: não mexe na do SDL (que usa a compartilhada)
        const conn = c.dbus_bus_get_private(c.DBUS_BUS_SESSION, err.ptr()) orelse {
            err.free();
            return error.NoBus;
        };
        c.dbus_connection_set_exit_on_disconnect(conn, 0);
        const self = gpa.create(Portal) catch {
            closeConn(conn);
            return error.OutOfMemory;
        };
        self.* = .{ .gpa = gpa, .conn = conn };
        errdefer self.close();
        try self.negotiate(cancel);
        return .{ .ctx = self, .grabFn = grab, .deinitFn = deinit, .name = "Wayland (portal)" };
    }

    fn closeConn(conn: *c.DBusConnection) void {
        c.dbus_connection_close(conn);
        c.dbus_connection_unref(conn);
    }

    fn close(self: *Portal) void {
        if (self.pw) |p| c.toca_pw_close(p);
        if (self.session_len > 0) {
            // encerra a sessão no portal (o compositor tira o aviso de "compartilhando")
            var sb: [257]u8 = undefined;
            if (zstr(&sb, self.session[0..self.session_len])) |path| {
                if (c.dbus_message_new_method_call(bus, path.ptr, "org.freedesktop.portal.Session", "Close")) |m| {
                    _ = c.dbus_connection_send(self.conn, m, null);
                    c.dbus_connection_flush(self.conn);
                    c.dbus_message_unref(m);
                }
            } else |_| {}
        }
        closeConn(self.conn);
        self.gpa.destroy(self);
    }

    fn zstr(buf: []u8, s: []const u8) ![:0]const u8 {
        if (s.len + 1 > buf.len) return error.NoSpaceLeft;
        @memcpy(buf[0..s.len], s);
        buf[s.len] = 0;
        return buf[0..s.len :0];
    }

    fn negotiate(self: *Portal, cancel: ?*const std.atomic.Value(bool)) Error!void {
        // 1) CreateSession
        {
            var tok: [32]u8 = undefined;
            const t = token(&tok, "s");
            var stok: [32]u8 = undefined;
            const st = token(&stok, "ss");
            var r = try self.request("CreateSession", null, &.{ .{ .k = "handle_token", .s = t }, .{ .k = "session_handle_token", .s = st } }, t, cancel, 10_000);
            defer r.deinit();
            const h = r.string("session_handle") orelse return error.Portal;
            if (h.len > self.session.len) return error.Portal;
            @memcpy(self.session[0..h.len], h);
            self.session_len = h.len;
        }
        // 2) SelectSources: monitor (1) ou janela (2), cursor embutido (2), uma fonte só
        {
            var tok: [32]u8 = undefined;
            const t = token(&tok, "sel");
            var r = try self.request("SelectSources", self.session[0..self.session_len], &.{
                .{ .k = "handle_token", .s = t },
                .{ .k = "types", .u = 1 | 2 },
                .{ .k = "cursor_mode", .u = 2 },
                .{ .k = "multiple", .b = false },
            }, t, cancel, 10_000);
            r.deinit();
        }
        // 3) Start: a pessoa escolhe o que compartilhar
        var node: u32 = 0;
        {
            var tok: [32]u8 = undefined;
            const t = token(&tok, "st");
            var r = try self.request("Start", self.session[0..self.session_len], &.{.{ .k = "handle_token", .s = t }}, t, cancel, 120_000);
            defer r.deinit();
            node = r.firstNode() orelse return error.NoStream;
        }
        // 4) OpenPipeWireRemote → fd
        const fd = try self.openRemote();
        log.debug("portal: stream no node {d}", .{node});
        self.pw = c.toca_pw_open(fd, node) orelse return error.PipeWire;
    }

    /// handle_token: único por chamada (o caminho do Request sai dele)
    fn token(buf: *[32]u8, prefix: []const u8) [:0]const u8 {
        var rnd: [4]u8 = undefined;
        _ = std.os.linux.getrandom(&rnd, rnd.len, 0);
        return std.fmt.bufPrintSentinel(buf, "toca_{s}_{x}", .{ prefix, std.mem.readInt(u32, &rnd, .little) }, 0) catch "toca";
    }

    const Opt = struct { k: [:0]const u8, s: ?[:0]const u8 = null, u: ?u32 = null, b: ?bool = null };

    /// Caminho do Request que vai responder: /org/freedesktop/portal/desktop/request/<sender sem ':' e com '_'>/<token>
    fn requestPath(self: *Portal, buf: []u8, tok: []const u8) ![:0]const u8 {
        const uniq = std.mem.span(c.dbus_bus_get_unique_name(self.conn) orelse return error.Portal);
        var sender: [128]u8 = undefined;
        if (uniq.len < 2 or uniq.len - 1 > sender.len) return error.Portal;
        for (uniq[1..], 0..) |ch, i| sender[i] = if (ch == '.') '_' else ch;
        return std.fmt.bufPrintSentinel(buf, obj ++ "/request/{s}/{s}", .{ sender[0 .. uniq.len - 1], tok }, 0) catch error.Portal;
    }

    /// Chama um método do ScreenCast (com a sessão, se houver) e espera o Response.
    fn request(self: *Portal, method: [:0]const u8, session: ?[]const u8, opts: []const Opt, tok: []const u8, cancel: ?*const std.atomic.Value(bool), timeout_ms: i64) Error!Results {
        var pb: [512]u8 = undefined;
        const path = try self.requestPath(&pb, tok);
        // assina o sinal antes de chamar (a resposta pode vir antes do retorno)
        var rb: [700]u8 = undefined;
        const rule = std.fmt.bufPrintSentinel(&rb, "type='signal',interface='org.freedesktop.portal.Request',member='Response',path='{s}'", .{path}, 0) catch return error.Portal;
        var err: DBusErr = .{};
        err.init();
        c.dbus_bus_add_match(self.conn, rule.ptr, err.ptr());
        if (err.isSet()) {
            err.free();
            return error.Portal;
        }
        const m = c.dbus_message_new_method_call(bus, obj, iface, method.ptr) orelse return error.OutOfMemory;
        defer c.dbus_message_unref(m);
        var it: c.DBusMessageIter = undefined;
        c.dbus_message_iter_init_append(m, &it);
        if (session) |sh| {
            var sb: [257]u8 = undefined;
            const z = zstr(&sb, sh) catch return error.Portal;
            var p: [*c]const u8 = z.ptr;
            _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_OBJECT_PATH, @ptrCast(&p));
        }
        if (std.mem.eql(u8, method, "Start")) {
            var parent: [*c]const u8 = "";
            _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_STRING, @ptrCast(&parent));
        }
        try appendOpts(&it, opts);
        const reply = c.dbus_connection_send_with_reply_and_block(self.conn, m, 10_000, err.ptr()) orelse {
            if (err.isSet()) log.warn("portal {s}: {s}", .{ method, if (err.message) |mm| std.mem.span(mm) else "?" });
            err.free();
            return error.Portal;
        };
        c.dbus_message_unref(reply);
        return self.waitResponse(path, cancel, timeout_ms);
    }

    fn appendOpts(it: *c.DBusMessageIter, opts: []const Opt) Error!void {
        var arr: c.DBusMessageIter = undefined;
        if (c.dbus_message_iter_open_container(it, c.DBUS_TYPE_ARRAY, "{sv}", &arr) == 0) return error.OutOfMemory;
        for (opts) |o| {
            var ent: c.DBusMessageIter = undefined;
            _ = c.dbus_message_iter_open_container(&arr, c.DBUS_TYPE_DICT_ENTRY, null, &ent);
            var k: [*c]const u8 = o.k.ptr;
            _ = c.dbus_message_iter_append_basic(&ent, c.DBUS_TYPE_STRING, @ptrCast(&k));
            var v: c.DBusMessageIter = undefined;
            if (o.s) |s| {
                _ = c.dbus_message_iter_open_container(&ent, c.DBUS_TYPE_VARIANT, "s", &v);
                var sp: [*c]const u8 = s.ptr;
                _ = c.dbus_message_iter_append_basic(&v, c.DBUS_TYPE_STRING, @ptrCast(&sp));
            } else if (o.u) |u| {
                _ = c.dbus_message_iter_open_container(&ent, c.DBUS_TYPE_VARIANT, "u", &v);
                var uv: u32 = u;
                _ = c.dbus_message_iter_append_basic(&v, c.DBUS_TYPE_UINT32, @ptrCast(&uv));
            } else {
                _ = c.dbus_message_iter_open_container(&ent, c.DBUS_TYPE_VARIANT, "b", &v);
                var bv: c.dbus_bool_t = if (o.b orelse false) 1 else 0;
                _ = c.dbus_message_iter_append_basic(&v, c.DBUS_TYPE_BOOLEAN, @ptrCast(&bv));
            }
            _ = c.dbus_message_iter_close_container(&ent, &v);
            _ = c.dbus_message_iter_close_container(&arr, &ent);
        }
        _ = c.dbus_message_iter_close_container(it, &arr);
    }

    fn waitResponse(self: *Portal, path: [:0]const u8, cancel: ?*const std.atomic.Value(bool), timeout_ms: i64) Error!Results {
        const t0 = sys.monoMs();
        while (sys.monoMs() - t0 < timeout_ms) {
            if (cancel) |cv| if (cv.load(.acquire)) return error.Cancelled;
            _ = c.dbus_connection_read_write(self.conn, 100);
            while (c.dbus_connection_pop_message(self.conn)) |m| {
                const is = c.dbus_message_is_signal(m, "org.freedesktop.portal.Request", "Response") != 0;
                const mp = c.dbus_message_get_path(m);
                if (!is or mp == null or !std.mem.eql(u8, std.mem.span(mp), path)) {
                    c.dbus_message_unref(m);
                    continue;
                }
                var it: c.DBusMessageIter = undefined;
                if (c.dbus_message_iter_init(m, &it) == 0 or c.dbus_message_iter_get_arg_type(&it) != c.DBUS_TYPE_UINT32) {
                    c.dbus_message_unref(m);
                    return error.Portal;
                }
                var code: u32 = 2;
                c.dbus_message_iter_get_basic(&it, @ptrCast(&code));
                if (code != 0) {
                    c.dbus_message_unref(m);
                    return if (code == 1) error.Cancelled else error.Portal;
                }
                _ = c.dbus_message_iter_next(&it);
                return .{ .msg = m, .it = it };
            }
        }
        return error.Timeout;
    }

    fn openRemote(self: *Portal) Error!c_int {
        const m = c.dbus_message_new_method_call(bus, obj, iface, "OpenPipeWireRemote") orelse return error.OutOfMemory;
        defer c.dbus_message_unref(m);
        var it: c.DBusMessageIter = undefined;
        c.dbus_message_iter_init_append(m, &it);
        var sb: [257]u8 = undefined;
        const z = zstr(&sb, self.session[0..self.session_len]) catch return error.Portal;
        var p: [*c]const u8 = z.ptr;
        _ = c.dbus_message_iter_append_basic(&it, c.DBUS_TYPE_OBJECT_PATH, @ptrCast(&p));
        try appendOpts(&it, &.{});
        var err: DBusErr = .{};
        err.init();
        const reply = c.dbus_connection_send_with_reply_and_block(self.conn, m, 10_000, err.ptr()) orelse {
            err.free();
            return error.Portal;
        };
        defer c.dbus_message_unref(reply);
        var ri: c.DBusMessageIter = undefined;
        if (c.dbus_message_iter_init(reply, &ri) == 0 or c.dbus_message_iter_get_arg_type(&ri) != c.DBUS_TYPE_UNIX_FD) return error.Portal;
        var fd: c_int = -1;
        c.dbus_message_iter_get_basic(&ri, @ptrCast(&fd));
        if (fd < 0) return error.Portal;
        return fd;
    }

    fn grab(ctx: *anyopaque, gpa: std.mem.Allocator, out: *capture.Owned) anyerror!bool {
        const self: *Portal = @ptrCast(@alignCast(ctx));
        const pw = self.pw orelse return error.PipeWire;
        var need: usize = 0;
        var w: u32 = 0;
        var h: u32 = 0;
        var stride: u32 = 0;
        var rgb: c_int = 0;
        // garante espaço para o quadro atual (o tamanho pode mudar no meio)
        const size = c.toca_pw_frame_size(pw);
        if (size > 0 and out.buf.capacity < size) try out.buf.ensureTotalCapacity(gpa, size);
        out.buf.items.len = out.buf.capacity;
        const r = c.toca_pw_grab(pw, out.buf.items.ptr, out.buf.items.len, &need, &w, &h, &stride, &rgb);
        switch (r) {
            1 => {
                _ = try out.set(gpa, w, h, stride);
                out.rgb = rgb != 0;
                return true;
            },
            0 => {
                out.buf.items.len = @as(usize, out.stride) * out.h;
                return false;
            },
            -2 => {
                try out.buf.ensureTotalCapacity(gpa, need);
                out.buf.items.len = @as(usize, out.stride) * out.h;
                return false;
            },
            else => return error.StreamEnded,
        }
    }

    fn deinit(ctx: *anyopaque) void {
        const self: *Portal = @ptrCast(@alignCast(ctx));
        self.close();
    }
};

/// Resultado a{sv} de um Response (dono da mensagem).
const Results = struct {
    msg: *c.DBusMessage,
    it: c.DBusMessageIter,

    fn deinit(r: *Results) void {
        c.dbus_message_unref(r.msg);
    }

    /// Valor (iterador do variant) de uma chave do dicionário.
    fn find(r: *Results, key: []const u8) ?c.DBusMessageIter {
        if (c.dbus_message_iter_get_arg_type(&r.it) != c.DBUS_TYPE_ARRAY) return null;
        var arr: c.DBusMessageIter = undefined;
        c.dbus_message_iter_recurse(&r.it, &arr);
        while (c.dbus_message_iter_get_arg_type(&arr) == c.DBUS_TYPE_DICT_ENTRY) : (_ = c.dbus_message_iter_next(&arr)) {
            var ent: c.DBusMessageIter = undefined;
            c.dbus_message_iter_recurse(&arr, &ent);
            if (c.dbus_message_iter_get_arg_type(&ent) != c.DBUS_TYPE_STRING) continue;
            var k: [*c]const u8 = null;
            c.dbus_message_iter_get_basic(&ent, @ptrCast(&k));
            if (k == null or !std.mem.eql(u8, std.mem.span(k), key)) continue;
            _ = c.dbus_message_iter_next(&ent);
            if (c.dbus_message_iter_get_arg_type(&ent) != c.DBUS_TYPE_VARIANT) return null;
            var v: c.DBusMessageIter = undefined;
            c.dbus_message_iter_recurse(&ent, &v);
            return v;
        }
        return null;
    }

    fn string(r: *Results, key: []const u8) ?[]const u8 {
        var v = r.find(key) orelse return null;
        const t = c.dbus_message_iter_get_arg_type(&v);
        if (t != c.DBUS_TYPE_STRING and t != c.DBUS_TYPE_OBJECT_PATH) return null;
        var s: [*c]const u8 = null;
        c.dbus_message_iter_get_basic(&v, @ptrCast(&s));
        return if (s) |p| std.mem.span(p) else null;
    }

    /// streams: a(ua{sv}) → node_id do primeiro
    fn firstNode(r: *Results) ?u32 {
        var v = r.find("streams") orelse return null;
        if (c.dbus_message_iter_get_arg_type(&v) != c.DBUS_TYPE_ARRAY) return null;
        var arr: c.DBusMessageIter = undefined;
        c.dbus_message_iter_recurse(&v, &arr);
        if (c.dbus_message_iter_get_arg_type(&arr) != c.DBUS_TYPE_STRUCT) return null;
        var st: c.DBusMessageIter = undefined;
        c.dbus_message_iter_recurse(&arr, &st);
        if (c.dbus_message_iter_get_arg_type(&st) != c.DBUS_TYPE_UINT32) return null;
        var node: u32 = 0;
        c.dbus_message_iter_get_basic(&st, @ptrCast(&node));
        return node;
    }
};
