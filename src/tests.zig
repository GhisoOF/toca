//! Raiz dos testes unitários (`zig build test`).
test {
    _ = @import("theme/color.zig");
    _ = @import("theme/paint.zig");
    _ = @import("theme/theme.zig");
    _ = @import("theme/presets.zig");
    _ = @import("theme/library.zig");
    _ = @import("util/paths.zig");
    _ = @import("util/deep.zig");
    _ = @import("util/queue.zig");
    _ = @import("util/sys.zig");
    _ = @import("net/model.zig");
    _ = @import("net/ws.zig");
    _ = @import("net/api.zig");
    _ = @import("net/discover.zig");
    _ = @import("net/bonfire.zig");
    _ = @import("store.zig");
    _ = @import("ui/width.zig");
    _ = @import("ui/grid.zig");
    _ = @import("ui/input.zig");
    _ = @import("ui/markdown.zig");
    _ = @import("ui/chips.zig");
    _ = @import("ui/members.zig");
    _ = @import("media/image.zig");
    _ = @import("media/sandbox.zig");
    _ = @import("media/helper.zig");
    _ = @import("media/decoder.zig");
    _ = @import("media/cache.zig");
    _ = @import("media/lru.zig");
    _ = @import("media/service.zig");
    _ = @import("ui/media.zig");
    _ = @import("ui/video.zig");
    _ = @import("ui/audio_settings.zig");
    _ = @import("voice/proto.zig");
    _ = @import("voice/rtp.zig");
    _ = @import("voice/audio.zig");
    _ = @import("voice/nodes.zig");
}
