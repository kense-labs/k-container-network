namespace cni_dotenv;

import std;
import os;

struct Entry { key: u8[..127] = "", value: u8[..255] = "", layer: i64 = 0, line: i64 = 0 }
struct Config { items: Entry[128] = [Entry { .. }; 128], n: i64 = 0, last: i64 = -1 }
struct Error { line: i64 = 0, key: u8[..127] = "" }
inline fn dotenv_diagnostic(err: Error&) -> u8[>..] { return str("line ", err.line, " key ", err.key); }
inline fn find_key(cfg: Config&, name: const u8[:]) -> i64 {
    for i in cfg.n { if cfg.items[i].key[..] == name { return i; } } return -1;
}
fn valid_name(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 127 { return false; }
    for j in s.len { let c = s[j]; if j == 0 && c >= '0' && c <= '9' { return false; }
        if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') { return false; } }
    return true;
}
fn strip(s: const u8[:]) -> const u8[:] {
    var quote: u8 = 0;
    for i in s.len { let c = s[i];
        if quote != 0 { if c == quote { quote = 0; } }
        else if c == 34 || c == 39 { quote = c; }
        else if c == 35 { return trim(s[..i]); } }
    return trim(s);
}
fn read_env(cfg: Config&, text: const u8[:], layer: i64, err: Error&) -> bool {
    err = Error { .. }; if layer <= cfg.last { return false; }
    var next = cfg; var section: u8[..127] = "";
    for row in split(text, '\n') {
        err.line += 1; err.key = "";
        var line = strip(row); if line.len == 0 { continue; }
        if starts_with(line, "export ") { line = trim(line[7..]); if line.len == 0 { return false; } }
        let k, v, found = split_once(line, '='); let name = trim(k); let raw = trim(v);
        if !found || !valid_name(name) { return false; }
        var path = str(""); if section.len != 0 { format(path, section, "."); } path.append(name);
        if path.len > 127 { return false; } err.key = path[..];
        var value = raw;
        if raw.len > 0 && (raw[0] == 34 || raw[0] == 39) {
            if raw.len < 2 || raw[raw.len - 1] != raw[0] { return false; }
            value = raw[1..raw.len - 1]; if contains(value, raw[0]) { return false; }
        } else {}
        if value.len > 255 { return false; }
        var id = find_key(next, path);
        if id >= 0 && next.items[id].layer == layer { return false; }
        if id < 0 { if next.n == 128 { return false; } id = next.n; next.n += 1; }
        next.items[id] = Entry { path[..], value, layer, err.line };
    }

    next.last = layer; cfg = next; err = Error { .. }; return true;
}

// Reload one complete file. A successful reload drops keys removed by the writer.
fn replace_env(cfg: Config&, text: const u8[:], err: Error&) -> i64 {
    err = Error { .. };
    if text.len > 65536 { return 2; }
    if contains(text, 0) { return 3; }
    var next = Config { .. };
    if !read_env(next, text, 0, err) { return 3; }
    cfg = next;
    return 0;
}
fn load_env(path: const u8[:], cfg: Config&, err: Error&) -> i64 {
    err = Error { .. };
    if path.len == 0 || contains(path, 0) { return 1; }
    var data = str(""); var failed = false;
    let opened = with_read_file(path) {
        while data.len <= 65536 {
            let count = it(data, 65537 - data.len);
            if count < 0 { failed = true; break; }
            if count == 0 { break; }
        }
    };
    if !opened || failed { return 1; }
    return replace_env(cfg, data, err);
}
fn lookup(cfg: Config&, name: const u8[:]) -> const u8[:] {
    let i = find_key(cfg, name);
    if i < 0 { return ""; }
    return cfg.items[i].value[..];
}
