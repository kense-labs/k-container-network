namespace network_val;

import std;
import os;
import json;

let KIND_NULL:  i32 = 0;
let KIND_BOOL:  i32 = 1;
let KIND_INT:   i32 = 2;
let KIND_FLOAT: i32 = 3;
let KIND_STR:   i32 = 4;
let KIND_ARR:   i32 = 5;
let KIND_OBJ:   i32 = 6;

let STYLE_PLAIN:   i32 = 0;
let STYLE_SINGLE:  i32 = 1;
let STYLE_DOUBLE:  i32 = 2;
let STYLE_LITERAL: i32 = 3;
let STYLE_FOLDED:  i32 = 4;
let STYLE_FLOW:    i32 = 5;

struct Str {
    off: i64 = 0,
    len: i64 = 0,
}

struct Val {
    kind:  i32  = 0,
    style: i32  = 0,
    bval:  bool = false,
    ival:  i64  = 0,
    fval:  f64  = 0.0,
    sval:  Str  = Str { .. },
    first: i64  = -1,
    last:  i64  = -1,
    count: i64  = 0,
    line:  i32  = 0,
    col:   i32  = 0,
}

struct Entry {
    key:  Str = Str { .. },
    val:  i64 = -1,
    next: i64 = -1,
}

root struct Pool {
    buf:     u8[>..]    = [],
    vals:    Val[>..]   = [],
    entries: Entry[>..] = [],
}

// ---- ASCII helpers ----

inline fn ascii_lower(c: u8) -> u8 {
    if c >= 'A' && c <= 'Z' { return c + 32; }
    return c;
}

inline fn ascii_upper(c: u8) -> u8 {
    if c >= 'a' && c <= 'z' { return c - 32; }
    return c;
}

fn eq_fold(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for i in a.len {
        if ascii_lower(a[i]) != ascii_lower(b[i]) { return false; }
    }
    return true;
}

fn cmp_fold(a: const u8[:], b: const u8[:]) -> i64 {
    let n = if a.len < b.len { a.len } else { b.len };
    for i in n {
        let ca = ascii_lower(a[i]);
        let cb = ascii_lower(b[i]);
        if ca < cb { return -1; }
        if ca > cb { return 1; }
    }
    if a.len < b.len { return -1; }
    if a.len > b.len { return 1; }
    return 0;
}

fn lower_into(s: const u8[:], out: u8[>..]&) {
    for c in s { out.push(ascii_lower(c)); }
}

fn upper_into(s: const u8[:], out: u8[>..]&) {
    for c in s { out.push(ascii_upper(c)); }
}

fn starts_with_fold(s: const u8[:], p: const u8[:]) -> bool {
    if p.len > s.len { return false; }
    return eq_fold(s[..p.len], p);
}

fn ends_with_fold(s: const u8[:], p: const u8[:]) -> bool {
    if p.len > s.len { return false; }
    return eq_fold(s[s.len - p.len..], p);
}

fn find_fold(s: const u8[:], sub: const u8[:]) -> i64 {
    if sub.len == 0 { return 0; }
    if sub.len > s.len { return -1; }
    let limit = s.len - sub.len;
    let first = ascii_lower(sub[0]);
    for i in 0..limit + 1 {
        if ascii_lower(s[i]) == first {
            var ok = true;
            for j in 1..sub.len {
                if ascii_lower(s[i + j]) != ascii_lower(sub[j]) {
                    ok = false;
                    break;
                }
            }
            if ok { return i; }
        }
    }
    return -1;
}

fn replace_all(s: const u8[:], old: const u8[:], rep: const u8[:], out: u8[>..]&) {
    if old.len == 0 { out.append(s); return; }
    var pos = 0;
    while pos <= s.len {
        let idx = find(s[pos..], old);
        if idx < 0 {
            out.append(s[pos..]);
            break;
        }
        out.append(s[pos..pos + idx]);
        out.append(rep);
        pos = pos + idx + old.len;
    }
}

// ---- Pool string & value operations ----

inline fn intern(p: Pool&, s: const u8[:]) -> Str {
    if s.len == 0 { return Str { off: 0, len: 0 }; }
    let start = p.buf.len;
    p.buf.append(s);
    return Str { off: start, len: s.len };
}

inline fn sget(p: const Pool&, s: Str) -> const u8[:] {
    let off = s.off; let len = s.len; if len <= 0 || off < 0 || off > p.buf.len || len > p.buf.len - off { return ""; }
    let end = off + len; return p.buf[off..end];
}

inline fn new_null(p: Pool&) -> i64 {
    let id = p.vals.len;
    p.vals.push(Val { kind: KIND_NULL, .. });
    return id;
}

inline fn new_bool(p: Pool&, b: bool) -> i64 {
    let id = p.vals.len;
    p.vals.push(Val { kind: KIND_BOOL, bval: b, .. });
    return id;
}

inline fn new_int(p: Pool&, v: i64) -> i64 {
    let id = p.vals.len;
    p.vals.push(Val { kind: KIND_INT, ival: v, fval: v, .. });
    return id;
}

inline fn new_float(p: Pool&, v: f64) -> i64 {
    let id = p.vals.len;
    p.vals.push(Val { kind: KIND_FLOAT, fval: v, .. });
    return id;
}

inline fn new_str_span(p: Pool&, s: Str, style: i32 = 0) -> i64 {
    let id = p.vals.len;
    p.vals.push(Val { kind: KIND_STR, style: style, sval: s, .. });
    return id;
}

fn new_str(p: Pool&, s: const u8[:]) -> i64 {
    let sp = intern(p, s);
    return new_str_span(p, sp, STYLE_PLAIN);
}

fn new_str_styled(p: Pool&, s: const u8[:], style: i32) -> i64 {
    let sp = intern(p, s);
    return new_str_span(p, sp, style);
}

inline fn new_arr(p: Pool&) -> i64 {
    let id = p.vals.len;
    p.vals.push(Val { kind: KIND_ARR, .. });
    return id;
}

inline fn new_obj(p: Pool&) -> i64 {
    let id = p.vals.len;
    p.vals.push(Val { kind: KIND_OBJ, .. });
    return id;
}

inline fn set_pos(p: Pool&, id: i64, line: i32, col: i32) {
    if id >= 0 && id < p.vals.len {
        p.vals[id].line = line;
        p.vals[id].col = col;
    }
}

fn arr_push(p: Pool&, arr_id: i64, elem_id: i64) {
    let eid = p.entries.len;
    p.entries.push(Entry { key: Str { .. }, val: elem_id, next: -1 });
    if p.vals[arr_id].first < 0 {
        p.vals[arr_id].first = eid;
        p.vals[arr_id].last = eid;
    } else {
        let prev = p.vals[arr_id].last;
        p.entries[prev].next = eid;
        p.vals[arr_id].last = eid;
    }
    p.vals[arr_id].count += 1;
}

inline fn arr_len(p: const Pool&, arr_id: i64) -> i64 {
    if arr_id < 0 || arr_id >= p.vals.len || p.vals[arr_id].kind != KIND_ARR { return 0; }
    return p.vals[arr_id].count;
}

fn arr_get(p: const Pool&, arr_id: i64, idx: i64) -> i64 {
    if arr_id < 0 || arr_id >= p.vals.len || p.vals[arr_id].kind != KIND_ARR { return -1; }
    if idx < 0 { return -1; }
    var cur = p.vals[arr_id].first;
    var i = 0;
    while cur >= 0 && cur < p.entries.len {
        if i == idx { return p.entries[cur].val; }
        cur = p.entries[cur].next;
        i += 1;
    }
    return -1;
}

fn obj_set_span(p: Pool&, obj_id: i64, ksp: Str, val_id: i64) {
    var cur = p.vals[obj_id].first;
    while cur >= 0 && cur < p.entries.len {
        let ek = p.entries[cur].key;
        if ek.len == ksp.len && ek.off >= 0 && ksp.off >= 0 && ek.len >= 0 && ek.off <= p.buf.len && ek.len <= p.buf.len - ek.off && ksp.off <= p.buf.len && ksp.len <= p.buf.len - ksp.off && p.buf[ek.off..ek.off + ek.len] == p.buf[ksp.off..ksp.off + ksp.len] {
            p.entries[cur].val = val_id;
            return;
        }
        cur = p.entries[cur].next;
    }
    let eid = p.entries.len;
    p.entries.push(Entry { key: ksp, val: val_id, next: -1 });
    if p.vals[obj_id].first < 0 {
        p.vals[obj_id].first = eid;
        p.vals[obj_id].last = eid;
    } else {
        let prev = p.vals[obj_id].last;
        p.entries[prev].next = eid;
        p.vals[obj_id].last = eid;
    }
    p.vals[obj_id].count += 1;
}

fn obj_set(p: Pool&, obj_id: i64, key: const u8[:], val_id: i64) {
    let ksp = intern(p, key);
    obj_set_span(p, obj_id, ksp, val_id);
}

fn obj_set_ci(p: Pool&, obj_id: i64, key: const u8[:], val_id: i64) {
    let ksp = intern(p, key);
    var cur = p.vals[obj_id].first;
    while cur >= 0 {
        let ek = p.entries[cur].key;
        if eq_fold(p.buf[ek.off..ek.off + ek.len], p.buf[ksp.off..ksp.off + ksp.len]) {
            p.entries[cur].val = val_id;
            return;
        }
        cur = p.entries[cur].next;
    }
    let eid = p.entries.len;
    p.entries.push(Entry { key: ksp, val: val_id, next: -1 });
    if p.vals[obj_id].first < 0 {
        p.vals[obj_id].first = eid;
        p.vals[obj_id].last = eid;
    } else {
        let prev = p.vals[obj_id].last;
        p.entries[prev].next = eid;
        p.vals[obj_id].last = eid;
    }
    p.vals[obj_id].count += 1;
}

fn obj_set_str(p: Pool&, obj_id: i64, key: const u8[:], v: const u8[:]) {
    let vid = new_str(p, v);
    obj_set(p, obj_id, key, vid);
}

fn obj_set_bool(p: Pool&, obj_id: i64, key: const u8[:], b: bool) {
    let vid = new_bool(p, b);
    obj_set(p, obj_id, key, vid);
}

fn obj_set_int(p: Pool&, obj_id: i64, key: const u8[:], n: i64) {
    let vid = new_int(p, n);
    obj_set(p, obj_id, key, vid);
}

fn obj_get(p: const Pool&, obj_id: i64, key: const u8[:]) -> i64 {
    if obj_id < 0 || obj_id >= p.vals.len || p.vals[obj_id].kind != KIND_OBJ { return -1; }
    var cur = p.vals[obj_id].first;
    while cur >= 0 {
        let ek = p.entries[cur].key;
        if sget(p, ek) == key { return p.entries[cur].val; }
        cur = p.entries[cur].next;
    }
    return -1;
}

fn obj_get_ci(p: const Pool&, obj_id: i64, key: const u8[:]) -> i64 {
    if obj_id < 0 || obj_id >= p.vals.len || p.vals[obj_id].kind != KIND_OBJ { return -1; }
    var cur = p.vals[obj_id].first;
    while cur >= 0 {
        let ek = p.entries[cur].key;
        if eq_fold(sget(p, ek), key) { return p.entries[cur].val; }
        cur = p.entries[cur].next;
    }
    return -1;
}

fn obj_has(p: const Pool&, obj_id: i64, key: const u8[:]) -> bool {
    return obj_get(p, obj_id, key) >= 0;
}

fn obj_del(p: Pool&, obj_id: i64, key: const u8[:]) -> bool {
    if obj_id < 0 || obj_id >= p.vals.len || p.vals[obj_id].kind != KIND_OBJ { return false; }
    var prev: i64 = -1;
    var cur = p.vals[obj_id].first;
    while cur >= 0 {
        let ek = p.entries[cur].key;
        if p.buf[ek.off..ek.off + ek.len] == key {
            let nxt = p.entries[cur].next;
            if prev < 0 { p.vals[obj_id].first = nxt; }
            else { p.entries[prev].next = nxt; }
            if p.vals[obj_id].last == cur { p.vals[obj_id].last = prev; }
            p.vals[obj_id].count -= 1;
            return true;
        }
        prev = cur;
        cur = p.entries[cur].next;
    }
    return false;
}

fn as_str(p: const Pool&, id: i64) -> const u8[:] {
    if id < 0 || id >= p.vals.len { return ""; }
    if p.vals[id].kind == KIND_STR { return sget(p, p.vals[id].sval); }
    return "";
}

fn scalar_to_str(p: const Pool&, id: i64, out: u8[>..]&) {
    if id < 0 || id >= p.vals.len { return; }
    let v = p.vals[id];
    if v.kind == KIND_NULL { return; }
    if v.kind == KIND_BOOL { out.append(if v.bval { "true" } else { "false" }); return; }
    if v.kind == KIND_INT { format(out, v.ival); return; }
    if v.kind == KIND_FLOAT { format(out, v.fval); return; }
    if v.kind == KIND_STR { out.append(sget(p, v.sval)); return; }
}

fn obj_get_str(p: const Pool&, obj_id: i64, key: const u8[:]) -> const u8[:] {
    let v = obj_get(p, obj_id, key);
    return as_str(p, v);
}

fn obj_get_bool(p: const Pool&, obj_id: i64, key: const u8[:], fallback: bool) -> bool {
    let id = obj_get(p, obj_id, key);
    if id < 0 { return fallback; }
    let v = p.vals[id];
    if v.kind == KIND_BOOL { return v.bval; }
    if v.kind == KIND_STR {
        let s = sget(p, v.sval);
        if eq_fold(s, "true") { return true; }
        if eq_fold(s, "false") { return false; }
    }
    if v.kind == KIND_INT { return v.ival != 0; }
    return fallback;
}

fn obj_get_int(p: const Pool&, obj_id: i64, key: const u8[:], fallback: i64) -> i64 {
    let id = obj_get(p, obj_id, key);
    if id < 0 { return fallback; }
    let v = p.vals[id];
    if v.kind == KIND_INT { return v.ival; }
    if v.kind == KIND_FLOAT { return v.fval as! i64; }
    if v.kind == KIND_STR {
        let n, ok = parse_int(trim(sget(p, v.sval)));
        if ok { return n; }
    }
    return fallback;
}

recursive fn clone(p: Pool&, id: i64) -> i64 {
    if id < 0 || id >= p.vals.len { return -1; }
    let v = p.vals[id];
    if v.kind == KIND_NULL {
        let r = new_null(p);
        set_pos(p, r, v.line, v.col);
        return r;
    }
    if v.kind == KIND_BOOL {
        let r = new_bool(p, v.bval);
        set_pos(p, r, v.line, v.col);
        return r;
    }
    if v.kind == KIND_INT {
        let r = new_int(p, v.ival);
        set_pos(p, r, v.line, v.col);
        return r;
    }
    if v.kind == KIND_FLOAT {
        let r = new_float(p, v.fval);
        set_pos(p, r, v.line, v.col);
        return r;
    }
    if v.kind == KIND_STR {
        let r = new_str_span(p, v.sval, v.style);
        set_pos(p, r, v.line, v.col);
        return r;
    }
    if v.kind == KIND_ARR {
        let r = new_arr(p);
        set_pos(p, r, v.line, v.col);
        var cur = v.first;
        while cur >= 0 {
            let nxt = p.entries[cur].next;
            let cv = clone(p, p.entries[cur].val);
            arr_push(p, r, cv);
            cur = nxt;
        }
        return r;
    }
    if v.kind == KIND_OBJ {
        let r = new_obj(p);
        set_pos(p, r, v.line, v.col);
        var cur = v.first;
        while cur >= 0 {
            let ksp = p.entries[cur].key;
            let nxt = p.entries[cur].next;
            let cv = clone(p, p.entries[cur].val);
            obj_set_span(p, r, ksp, cv);
            cur = nxt;
        }
        return r;
    }
    return new_null(p);
}

recursive fn deep_equal(p: const Pool&, a: i64, b: i64) -> bool {
    if a == b { return true; }
    if a < 0 || b < 0 || a >= p.vals.len || b >= p.vals.len { return false; }
    let va = p.vals[a];
    let vb = p.vals[b];
    if va.kind != vb.kind {
        if (va.kind == KIND_INT && vb.kind == KIND_FLOAT) || (va.kind == KIND_FLOAT && vb.kind == KIND_INT) {
            return va.fval == vb.fval;
        }
        return false;
    }
    if va.kind == KIND_NULL { return true; }
    if va.kind == KIND_BOOL { return va.bval == vb.bval; }
    if va.kind == KIND_INT { return va.ival == vb.ival; }
    if va.kind == KIND_FLOAT { return va.fval == vb.fval; }
    if va.kind == KIND_STR { return sget(p, va.sval) == sget(p, vb.sval); }
    if va.kind == KIND_ARR {
        if va.count != vb.count { return false; }
        var ca = va.first;
        var cb = vb.first;
        while ca >= 0 && cb >= 0 {
            if !deep_equal(p, p.entries[ca].val, p.entries[cb].val) { return false; }
            ca = p.entries[ca].next;
            cb = p.entries[cb].next;
        }
        return true;
    }
    if va.kind == KIND_OBJ {
        if va.count != vb.count { return false; }
        var ca = va.first;
        while ca >= 0 {
            let k = sget(p, p.entries[ca].key);
            let bv = obj_get(p, b, k);
            if bv < 0 || !deep_equal(p, p.entries[ca].val, bv) { return false; }
            ca = p.entries[ca].next;
        }
        return true;
    }
    return false;
}

// ---- JSON serializer ----

inline fn emit_indent(out: u8[>..]&, spaces: i64) {
    for i in spaces { out.push(' '); }
}

recursive fn to_json_rec(p: const Pool&, id: i64, out: u8[>..]&, indent: i64, depth: i64, sorted_keys: bool) {
    if id < 0 || id >= p.vals.len { out.append("null"); return; }
    let v = p.vals[id];
    if v.kind == KIND_NULL { out.append("null"); return; }
    if v.kind == KIND_BOOL { json::format_bool(out, v.bval); return; }
    if v.kind == KIND_INT { json::format_int(out, v.ival); return; }
    if v.kind == KIND_FLOAT {
        // Format integers stored as float without trailing .0 when exact?
        // Go json.Marshal prints 1.0 as 1, 1.5 as 1.5.
        let iv = v.fval as! i64;
        if iv == v.fval && v.fval > -9007199254740992.0 && v.fval < 9007199254740992.0 {
            json::format_int(out, iv);
        } else {
            json::format_number(out, v.fval);
        }
        return;
    }
    if v.kind == KIND_STR {
        json::format_string(out, sget(p, v.sval));
        return;
    }
    if v.kind == KIND_ARR {
        if v.count == 0 { out.append("[]"); return; }
        out.push('[');
        var cur = v.first;
        var first_elem = true;
        while cur >= 0 {
            if !first_elem { out.push(','); }
            first_elem = false;
            if indent > 0 {
                out.push('\n');
                emit_indent(out, (depth + 1) * indent);
            }
            to_json_rec(p, p.entries[cur].val, out, indent, depth + 1, sorted_keys);
            cur = p.entries[cur].next;
        }
        if indent > 0 {
            out.push('\n');
            emit_indent(out, depth * indent);
        }
        out.push(']');
        return;
    }
    if v.kind == KIND_OBJ {
        if v.count == 0 { out.append("{}"); return; }
        out.push('{');
        if !sorted_keys {
            var cur = v.first;
            var first_elem = true;
            while cur >= 0 {
                if !first_elem { out.push(','); }
                first_elem = false;
                if indent > 0 {
                    out.push('\n');
                    emit_indent(out, (depth + 1) * indent);
                }
                json::format_string(out, sget(p, p.entries[cur].key));
                out.append(if indent > 0 { ": " } else { ":" });
                to_json_rec(p, p.entries[cur].val, out, indent, depth + 1, sorted_keys);
                cur = p.entries[cur].next;
            }
        } else {
            // Selection-emit keys in ascending byte order (matching Go encoding/json)
            // without keeping growable locals across recursive calls.
            var emitted:  i64 = 0;
            var last_eid: i64 = -1;
            while emitted < v.count {
                var best_eid: i64 = -1;
                var cur = v.first;
                while cur >= 0 {
                    let ks = sget(p, p.entries[cur].key);
                    var after_last = true;
                    if last_eid >= 0 {
                        let lks = sget(p, p.entries[last_eid].key);
                        let c = compare(ks, lks);
                        if c < 0 || (c == 0 && cur <= last_eid) { after_last = false; }
                    }
                    if after_last {
                        if best_eid < 0 {
                            best_eid = cur;
                        } else {
                            let bks = sget(p, p.entries[best_eid].key);
                            let c = compare(ks, bks);
                            if c < 0 || (c == 0 && cur < best_eid) { best_eid = cur; }
                        }
                    }
                    cur = p.entries[cur].next;
                }
                if best_eid < 0 { break; }
                if emitted > 0 { out.push(','); }
                if indent > 0 {
                    out.push('\n');
                    emit_indent(out, (depth + 1) * indent);
                }
                json::format_string(out, sget(p, p.entries[best_eid].key));
                out.append(if indent > 0 { ": " } else { ":" });
                to_json_rec(p, p.entries[best_eid].val, out, indent, depth + 1, sorted_keys);
                last_eid = best_eid;
                emitted += 1;
            }
        }
        if indent > 0 {
            out.push('\n');
            emit_indent(out, depth * indent);
        }
        out.push('}');
        return;
    }
}

inline fn to_json(p: const Pool&, id: i64, out: u8[>..]&, indent: i64 = 0, sorted_keys: bool = false) {
    to_json_rec(p, id, out, indent, 0, sorted_keys);
}

// ---- JSON parser directly into ValPool ----

struct JsonState {
    pos:     i64 = 0,
    err_pos: i64 = -1,
    err_msg: Str = Str { .. },
}

fn json_skip_ws(text: const u8[:], pos: i64) -> i64 {
    var i = pos;
    while i < text.len {
        let c = text[i];
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' { i += 1; }
        else { break; }
    }
    return i;
}

fn json_set_err(p: Pool&, st: JsonState&, msg: const u8[:]) -> i64 {
    if st.err_pos < 0 {
        st.err_pos = st.pos;
        st.err_msg = intern(p, msg);
    }
    return -1;
}

fn json_decode_hex4(text: const u8[:], pos: i64) -> i64, bool {
    if pos + 4 > text.len { return 0, false; }
    var v: i64 = 0;
    for i in 4 {
        let c = text[pos + i];
        var d: i64 = -1;
        if c >= '0' && c <= '9' { d = c - '0'; }
        else if c >= 'a' && c <= 'f' { d = c - 'a' + 10; }
        else if c >= 'A' && c <= 'F' { d = c - 'A' + 10; }
        else { return 0, false; }
        v = (v << 4) | d;
    }
    return v, true;
}

fn append_utf8_cp(out: u8[>..]&, cp: i64) {
    if cp < 0x80 {
        out.push(cp as! u8);
    } else if cp < 0x800 {
        out.push((0xC0 | (cp >> 6)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    } else if cp < 0x10000 {
        out.push((0xE0 | (cp >> 12)) as! u8);
        out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    } else {
        out.push((0xF0 | (cp >> 18)) as! u8);
        out.push((0x80 | ((cp >> 12) & 0x3F)) as! u8);
        out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    }
}

fn json_parse_str_span(p: Pool&, text: const u8[:], st: JsonState&) -> Str, bool {
    if st.pos >= text.len || text[st.pos] != '"' {
        json_set_err(p, st, "expected '\"'");
        return Str { .. }, false;
    }
    st.pos += 1;
    let start = p.buf.len;
    while st.pos < text.len {
        let c = text[st.pos];
        if c == '"' {
            st.pos += 1;
            return Str { off: start, len: p.buf.len - start }, true;
        }
        if c == '\\' {
            st.pos += 1;
            if st.pos >= text.len {
                json_set_err(p, st, "unterminated escape");
                return Str { .. }, false;
            }
            let e = text[st.pos];
            st.pos += 1;
            if e == '"' || e == '\\' || e == '/' { p.buf.push(e); }
            else if e == 'b' { p.buf.push(8); }
            else if e == 'f' { p.buf.push(12); }
            else if e == 'n' { p.buf.push('\n'); }
            else if e == 'r' { p.buf.push('\r'); }
            else if e == 't' { p.buf.push('\t'); }
            else if e == 'u' {
                let cp1, ok1 = json_decode_hex4(text, st.pos);
                if !ok1 { json_set_err(p, st, "bad unicode escape"); return Str { .. }, false; }
                st.pos += 4;
                if cp1 >= 0xD800 && cp1 <= 0xDBFF && st.pos + 6 <= text.len && text[st.pos] == '\\' && text[st.pos + 1] == 'u' {
                    let cp2, ok2 = json_decode_hex4(text, st.pos + 2);
                    if ok2 && cp2 >= 0xDC00 && cp2 <= 0xDFFF {
                        st.pos += 6;
                        let full = 0x10000 + ((cp1 - 0xD800) << 10) + (cp2 - 0xDC00);
                        append_utf8_cp(p.buf, full);
                        continue;
                    }
                }
                append_utf8_cp(p.buf, cp1);
            } else {
                json_set_err(p, st, "invalid escape sequence");
                return Str { .. }, false;
            }
        } else if c < 0x20 {
            json_set_err(p, st, "control char in string");
            return Str { .. }, false;
        } else {
            p.buf.push(c);
            st.pos += 1;
        }
    }
    json_set_err(p, st, "unterminated string");
    return Str { .. }, false;
}

recursive fn json_parse_val(p: Pool&, text: const u8[:], st: JsonState&) -> i64 {
    st.pos = json_skip_ws(text, st.pos);
    if st.pos >= text.len { return json_set_err(p, st, "unexpected end of json"); }
    let c = text[st.pos];
    if c == '"' {
        let sp, ok = json_parse_str_span(p, text, st);
        if !ok { return -1; }
        return new_str_span(p, sp, STYLE_DOUBLE);
    }
    if c == '{' {
        st.pos += 1;
        let obj = new_obj(p);
        st.pos = json_skip_ws(text, st.pos);
        if st.pos < text.len && text[st.pos] == '}' {
            st.pos += 1;
            return obj;
        }
        loop {
            st.pos = json_skip_ws(text, st.pos);
            let ksp, ok = json_parse_str_span(p, text, st);
            if !ok { return -1; }
            st.pos = json_skip_ws(text, st.pos);
            if st.pos >= text.len || text[st.pos] != ':' {
                return json_set_err(p, st, "expected ':'");
            }
            st.pos += 1;
            let vid = json_parse_val(p, text, st);
            if vid < 0 { return -1; }
            obj_set_span(p, obj, ksp, vid);
            st.pos = json_skip_ws(text, st.pos);
            if st.pos >= text.len { return json_set_err(p, st, "unterminated object"); }
            if text[st.pos] == '}' { st.pos += 1; return obj; }
            if text[st.pos] != ',' { return json_set_err(p, st, "expected ',' or '}'"); }
            st.pos += 1;
        }
    }
    if c == '[' {
        st.pos += 1;
        let arr = new_arr(p);
        st.pos = json_skip_ws(text, st.pos);
        if st.pos < text.len && text[st.pos] == ']' {
            st.pos += 1;
            return arr;
        }
        loop {
            let vid = json_parse_val(p, text, st);
            if vid < 0 { return -1; }
            arr_push(p, arr, vid);
            st.pos = json_skip_ws(text, st.pos);
            if st.pos >= text.len { return json_set_err(p, st, "unterminated array"); }
            if text[st.pos] == ']' { st.pos += 1; return arr; }
            if text[st.pos] != ',' { return json_set_err(p, st, "expected ',' or ']'"); }
            st.pos += 1;
        }
    }
    if c == 't' && st.pos + 4 <= text.len && text[st.pos..st.pos + 4] == "true" {
        st.pos += 4;
        return new_bool(p, true);
    }
    if c == 'f' && st.pos + 5 <= text.len && text[st.pos..st.pos + 5] == "false" {
        st.pos += 5;
        return new_bool(p, false);
    }
    if c == 'n' && st.pos + 4 <= text.len && text[st.pos..st.pos + 4] == "null" {
        st.pos += 4;
        return new_null(p);
    }
    if c == '-' || (c >= '0' && c <= '9') {
        let num = json::scan_number(text, st.pos);
        if num.end <= st.pos { return json_set_err(p, st, "invalid number"); }
        st.pos = num.end;
        if num.is_int { return new_int(p, num.int); }
        return new_float(p, num.value);
    }
    return json_set_err(p, st, "unexpected character");
}

fn parse_json(p: Pool&, text: const u8[:]) -> i64, u8[>..] {
    var st = JsonState { .. };
    let id = json_parse_val(p, text, st);
    if id < 0 {
        return -1, str("json error at ", st.err_pos, ": ", sget(p, st.err_msg));
    }
    st.pos = json_skip_ws(text, st.pos);
    if st.pos != text.len {
        return -1, str("json trailing content at ", st.pos);
    }
    return id, str("");
}

// ---- Path & Filesystem utilities ----

fn path_join(a: const u8[:], b: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    if b.len > 0 && b[0] == '/' {
        out.append(b);
        return out;
    }
    if a.len == 0 || a == "." {
        out.append(b);
        return out;
    }
    out.append(a);
    if b.len > 0 {
        if out[out.len - 1] != '/' { out.push('/'); }
        out.append(b);
    }
    return out;
}

fn path_dir(path: const u8[:]) -> const u8[:] {
    if path.len == 0 { return "."; }
    var end = path.len;
    while end > 1 && path[end - 1] == '/' { end -= 1; }
    let idx = rfind(path[..end], "/");
    if idx < 0 { return "."; }
    if idx == 0 { return "/"; }
    return path[..idx];
}

fn path_base(path: const u8[:]) -> const u8[:] {
    if path.len == 0 { return "."; }
    var end = path.len;
    while end > 1 && path[end - 1] == '/' { end -= 1; }
    if end == 1 && path[0] == '/' { return "/"; }
    let idx = rfind(path[..end], "/");
    if idx < 0 { return path[..end]; }
    return path[idx + 1..end];
}

fn path_ext(path: const u8[:]) -> const u8[:] {
    let base = path_base(path);
    let idx = rfind(base, ".");
    if idx <= 0 { return ""; }
    return base[idx..];
}

fn path_clean(path: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    if path.len == 0 { out.append("."); return out; }
    let rooted = path[0] == '/';
    var segs: const u8[:][>..<] = [];
    var i = 0;
    while i < path.len {
        while i < path.len && path[i] == '/' { i += 1; }
        let start = i;
        while i < path.len && path[i] != '/' { i += 1; }
        if i > start {
            let seg = path[start..i];
            if seg == "." {
                continue;
            } else if seg == ".." {
                if segs.len > 0 && segs[segs.len - 1] != ".." {
                    segs.pop();
                } else if !rooted {
                    segs.push("..");
                }
            } else {
                segs.push(seg);
            }
        }
    }
    if rooted { out.push('/'); }
    for j in segs.len {
        if j > 0 { out.push('/'); }
        out.append(segs[j]);
    }
    if out.len == 0 { out.append("."); }
    return out;
}

fn path_abs(path: const u8[:]) -> u8[>..] {
    if path.len > 0 && path[0] == '/' {
        return path_clean(path);
    }
    var cur: u8[>..] = [];
    cwd(cur);
    let joined = path_join(cur, path);
    return path_clean(joined);
}

fn mkdir_all(path: const u8[:]) -> bool {
    if path.len == 0 { return false; }
    if is_dir(path) { return true; }
    let clean = path_clean(path);
    var pos = 0;
    if clean[0] == '/' { pos = 1; }
    while pos <= clean.len {
        var next = pos;
        while next < clean.len && clean[next] != '/' { next += 1; }
        if next > 0 {
            let sub = clean[..next];
            if !is_dir(sub) {
                if !make_dir(sub) && !is_dir(sub) { return false; }
            }
        }
        pos = next + 1;
    }
    return is_dir(clean);
}

recursive fn rm_rf(path: const u8[:]) -> bool {
    let k = stat_kind(path, false);
    if k == 0 { return true; }
    if k == 2 {
        // Collect listing first in an inner block so we don't hold growable across recursion?
        // Actually collect into a single buffer, iterate slices cleanly using index loop
        // Wait: K forbids growable locals live across recursive call, so use a non-recursive workstack!
        return false;
    }
    return delete_file(path);
}

// Iterative rm_rf (zero recursion, handles arbitrary directory depths cleanly in K!)
fn remove_all(root_path: const u8[:]) -> bool {
    let rk = stat_kind(root_path, false);
    if rk == 0 { return true; }
    if rk != 2 { return delete_file(root_path); }
    var text:    u8[>..]    = [];
    var starts:  i64[>..<]  = [];
    var lens:    i64[>..<]  = [];
    var visited: bool[>..<] = [];
    let s0 = text.len;
    text.append(root_path);
    starts.push(s0);
    lens.push(root_path.len);
    visited.push(false);
    var ok = true;
    while starts.len > 0 {
        let idx = starts.len - 1;
        let p_off = starts[idx];
        let p_len = lens[idx];
        let vis = visited[idx];
        if vis {
            starts.pop();
            lens.pop();
            visited.pop();
            if !delete_dir(text[p_off..p_off + p_len]) { ok = false; }
        } else {
            visited[idx] = true;
            var listing: u8[>..] = [];
            if list_dir(text[p_off..p_off + p_len], listing) {
                var pos = 0;
                while pos < listing.len {
                    var nl = pos;
                    while nl < listing.len && listing[nl] != '\n' { nl += 1; }
                    if nl > pos {
                        let name = listing[pos..nl];
                        let cs = text.len;
                        text.append(text[p_off..p_off + p_len]);
                        if text.len > cs && text[text.len - 1] != '/' { text.push('/'); }
                        text.append(name);
                        let cl = text.len - cs;
                        let ck = stat_kind(text[cs..cs + cl], false);
                        if ck == 2 {
                            starts.push(cs);
                            lens.push(cl);
                            visited.push(false);
                        } else {
                            if !delete_file(text[cs..cs + cl]) { ok = false; }
                        }
                    }
                    pos = nl + 1;
                }
            }
        }
    }
    return ok;
}
