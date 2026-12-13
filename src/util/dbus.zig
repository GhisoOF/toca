//! Pedaços comuns de libdbus (portal de captura, notificações).
const c = @import("c");

/// DBusError tem bitfields: o translate-c deixa opaco. Mesmo layout do C
/// (name, message, 5 bits num unsigned int, padding1).
pub const Err = extern struct {
    name: [*c]const u8 = null,
    message: [*c]const u8 = null,
    dummy: c_uint = 0,
    padding1: ?*anyopaque = null,

    pub fn init(e: *Err) void {
        c.dbus_error_init(@ptrCast(e));
    }
    pub fn free(e: *Err) void {
        c.dbus_error_free(@ptrCast(e));
    }
    pub fn isSet(e: *Err) bool {
        return c.dbus_error_is_set(@ptrCast(e)) != 0;
    }
    pub fn ptr(e: *Err) *c.DBusError {
        return @ptrCast(e);
    }
};
