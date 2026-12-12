namespace container_network;
import std;
import .internal.network_val;
import .internal.cni_ip;
struct Attachment { index: i64 = -1, ipv4: u8[..64] = "", ipv6: u8[..64] = "", gateway4: u8[..64] = "", gateway6: u8[..64] = "" }
fn network_diagnostic(rc: i64) -> const u8[:] {
    if rc == 0 { return "ok"; } if rc == 1 { return "invalid CNI result"; } if rc == 2 { return "missing or ambiguous interface"; } if rc == 3 { return "invalid IP association"; } if rc == 4 { return "invalid CIDR or gateway"; } return "duplicate address family";
}
fn family(cidr: const u8[:], gateway: const u8[:]) -> i64 {
    if cidr.len > 64 || gateway.len > 64 { return 0; }
    let ip, bits, has = split_once(cidr, 47);
    if !has || bits.len == 0 || bits.len > 3 || (bits.len > 1 && bits[0] == 48) { return 0; }
    var width = 0; for c in bits { if c < 48 || c > 57 { return 0; } width = width * 10 + c - 48; }
    var a: u8[16] = [0; 16]; var b: u8[16] = [0; 16];
    let n = cni_ip::parse(ip, a);
    if n == 0 || width > n * 8 || (gateway.len > 0 && cni_ip::parse(gateway, b) != n) { return 0; }
    return n;
}
// Inspect an existing result, without changing the host network namespace.
fn connect_network(result: const u8[:], sandbox: const u8[:], name: const u8[:], out: Attachment&) -> i64 {
    if result.len > 1048576 || sandbox.len == 0 || sandbox[0] != 47 || contains(sandbox, 0) || name.len == 0 || name.len > 15 || contains(name, 0) || contains(name, 47) { return 1; }
    var p = network_val::Pool { .. }; let root, err = network_val::parse_json(p, result);
    if root < 0 || err.len != 0 || network_val::obj_get_str(p, root, "cniVersion") != "1.0.0" { return 1; }
    let interfaces = network_val::obj_get(p, root, "interfaces"); let ips = network_val::obj_get(p, root, "ips");
    if interfaces < 0 || ips < 0 || p.vals[interfaces].kind != network_val::KIND_ARR || p.vals[ips].kind != network_val::KIND_ARR { return 1; }
    let count = network_val::arr_len(p, interfaces); let total = network_val::arr_len(p, ips); if count > 256 || total > 512 { return 1; }
    var next = Attachment { .. };
    for i in count {
        let entry = network_val::arr_get(p, interfaces, i);
        if network_val::obj_get_str(p, entry, "name") == name && network_val::obj_get_str(p, entry, "sandbox") == sandbox {
            if next.index >= 0 { return 2; } next.index = i;
        }
    }
    if next.index < 0 { return 2; }
    for i in total {
        let entry = network_val::arr_get(p, ips, i); let id = network_val::obj_get(p, entry, "interface");
        if id < 0 || p.vals[id].kind != network_val::KIND_INT || p.vals[id].ival < 0 || p.vals[id].ival >= count { return 3; }
        if p.vals[id].ival != next.index { continue; }
        let addr = network_val::obj_get_str(p, entry, "address"); let gw = network_val::obj_get_str(p, entry, "gateway");
        if gw.len == 0 && network_val::obj_has(p, entry, "gateway") { return 4; }
        let n = family(addr, gw); if n == 0 { return 4; }
        if n == 4 {
            if next.ipv4.len != 0 { return 5; } next.ipv4 = addr; next.gateway4 = gw;
        } else {
            if next.ipv6.len != 0 { return 5; } next.ipv6 = addr; next.gateway6 = gw;
        }
    }
    if next.ipv4.len == 0 && next.ipv6.len == 0 { return 3; }
    out = next; return 0;
}
fn disconnect(out: Attachment&) -> bool { if out.index < 0 { return false; } out = Attachment { .. }; return true; }
