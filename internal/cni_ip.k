namespace cni_ip;

import std;

fn parse(s: const u8[:], out: u8[:]) -> i64 {
    if s.len == 0 || out.len < 16 { return 0; }
    if !contains(s, ':') {
        if ends_with(s, ".") { return 0; } var n = 0;
        for part in split(s, '.') { if part.len == 0 || part.len > 3 || n >= 4 || (part.len > 1 && part[0] == '0') { return 0; }
            var x = 0; for c in part { if c < '0' || c > '9' { return 0; } x = x * 10 + c - 48; } if x > 255 { return 0; } out[n] = x as u8; n += 1; }
        return if n == 4 { 4 } else { 0 }; }
    let left, right, gap = split_once(s, "::"); var count = 0;
    for i in 16 { out[i] = 0; }
    for side in 2 { let text = if side == 0 { left } else { right };
        if text.len == 0 { continue; } if ends_with(text, ":") { return 0; }
        var part_count = 1; for c in text { if c == ':' { part_count += 1; } }
        if count + part_count > 8 { return 0; }
        var j = if side == 0 { 0 } else { 8 - part_count };
        for part in split(text, ':') { if part.len == 0 || part.len > 4 { return 0; } var x = 0;
            for c in part { let d = ascii::hex_value(c); if d < 0 { return 0; } x = x * 16 + d; }
            out[2 * j] = (x >> 8) as u8; out[2 * j + 1] = x as! u8; j += 1; count += 1; } }
    if (gap && count < 8) || (!gap && count == 8) { return 16; } return 0;
}
