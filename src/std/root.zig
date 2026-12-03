//!
//! the zig part of std, gets built as its own dylib into the std dir
//!

const std = @import("std");

const revo = @import("revo");

const extension = revo.extension;

pub export const revo_std_base64 = extension.bindingsFor(@import("base64.zig").Impl);
pub export const revo_std_compress = extension.bindingsFor(@import("compress.zig").Impl);
pub export const revo_std_re = extension.bindingsFor(@import("re.zig").Impl);
pub export const revo_std_csv = extension.bindingsFor(@import("csv.zig").Impl);
pub export const revo_std_uri = extension.bindingsFor(@import("uri.zig").Impl);
pub export const revo_std_argparse = extension.bindingsFor(@import("argparse.zig").Impl);
pub export const revo_std_stats = extension.bindingsFor(@import("stats.zig").Impl);
pub export const revo_std_dataframe = extension.bindingsFor(@import("dataframe.zig").Impl);

pub fn bindingsOf(name: []const u8) ?[*]const revo.callable.HostBinding {
    inline for (.{ "base64", "compress", "re", "csv", "uri", "argparse", "stats", "dataframe" }) |n| {
        if (std.mem.eql(u8, name, n)) return &@field(@This(), "revo_std_" ++ n);
    }
    return null;
}

test {
    _ = @import("base64.zig");
    _ = @import("compress.zig");
    _ = @import("csv.zig");
    _ = @import("re.zig");
    _ = @import("uri.zig");
    _ = @import("argparse.zig");
    _ = @import("stats.zig");
    _ = @import("dataframe.zig");
}
