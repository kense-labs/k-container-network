namespace cni_atomic;

import std;
import os;

inline fn atomic_diagnostic(path: const u8[:], data: const u8[:], limit: i64) -> const u8[:] {
    if path.len == 0 || contains(path, 0) { return "invalid path"; }
    if data.len > limit { return "byte limit exceeded"; }
    if stat_kind(path, false) > 1 { return "not a regular file"; }
    return "";
}
fn replace_file(path: const u8[:], data: const u8[:], limit: i64) -> bool {
    if atomic_diagnostic(path, data, limit).len != 0 { return false; }
    return write_file_atomic(path, data);
}

// POSIX, trusted parent, serialized writers. Apply the requested mode before
// publishing. K's atomic writer copies permissions from its existing target.
fn replace_mode(path: const u8[:], data: const u8[:], limit: i64, mode: i64, preserve: bool) -> bool {
    if mode < 0 || mode > 511 || atomic_diagnostic(path, data, limit).len != 0 { return false; }
    var selected = mode;
    if preserve && stat_kind(path, false) == 1 {
        let old = stat_mode(path, false);
        if old < 0 { return false; }
        selected = (old as i64) & 511;
    }
    var nonce: u8[16] = [0; 16]; if !random_bytes(nonce) { return false; }
    var stage = str(path, ".stage-");
    for b in nonce { format_int(stage, b, 16, 2, 48); }
    if stat_kind(stage, false) != 0 || !write_file_atomic(stage, "") { return false; }
    var published = false;
    defer { if !published { delete_file(stage); } }
    if !chmod(stage, selected as i32) || !write_file_atomic(stage, data) { return false; }
    if stat_mode(stage, false) != selected || stat_kind(path, false) > 1 { return false; }
    published = rename_file(stage, path);
    return published;
}
