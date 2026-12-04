//! Módulo para ferramentas de teste (tests/*.zig).
pub const voice = @import("voice/session.zig");
pub const proto = @import("voice/proto.zig");
pub const audio = @import("voice/audio.zig");
pub const c = @import("c");
pub const rtp = @import("voice/rtp.zig");
pub const video = @import("voice/video.zig");
pub const vp8 = @import("media/vp8.zig");
pub const media_video = @import("media/video.zig");
pub const screen = @import("voice/screen.zig");
pub const capture = @import("capture/capture.zig");
pub const x11 = @import("capture/x11.zig");
