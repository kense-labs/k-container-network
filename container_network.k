namespace container_network;
import std;
import .internal.network_val;
import .internal.cni_ip;
struct Attachment { index: i64 = -1, ipv4: u8[..64] = "", ipv6: u8[..64] = "", gateway4: u8[..64] = "", gateway6: u8[..64] = "" }
fn network_diagnostic(rc: i64) -> const u8[:] {
    if rc == 6 { return "stale snapshot"; } if rc == 7 { return "route capacity"; } if rc == 8 { return "invalid route scope"; } if rc == 9 { return "invalid peer lease"; } if rc == 10 { return "conflicting peer lease"; }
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

// A full host-gw snapshot is scoped to one cluster range and one L2 link.
// Callers serialize publication and use a new table when either scope changes.
struct Lease { node: u8[..253] = "", subnet: u8[..64] = "", via: u8[..39] = "" }
struct Prefix { bytes: u8[16] = [0; 16], size: i64 = 0, bits: i64 = 0 }
struct GatewayTable {
    serial:   i64        = 0, count: i64 = 0, cluster: u8[..64] = "", link: u8[..64] = "", local: Lease = Lease { .. },
    rows:     Lease[64]  = [Lease { .. }; 64],
    networks: Prefix[64] = [Prefix { .. }; 64],
}
fn bit(addr: const u8[:], i: i64) -> bool {
    return (addr[i / 8] & ((128 >> (i % 8)) as u8)) != 0;
}
fn prefix(text: const u8[:], out: Prefix&) -> bool {
    if text.len > 64 || family(text, "") == 0 { return false; }
    let base, mask, has = split_once(text, 47);
    let n, ok = parse_int(mask);
    var p = Prefix { .. };
    p.size = cni_ip::parse(base, p.bytes);
    if !has || !ok || n < 1 || n > p.size * 8 - 2 { return false; }
    p.bits = n;
    for i in n..p.size * 8 { if bit(p.bytes, i) { return false; } }
    out = p;
    return true;
}
fn covers(p: const Prefix&, addr: const u8[:], size: i64) -> bool {
    if size != p.size || size < 1 || size > 16 || addr.len < size || p.bits < 1 || p.bits > size * 8 { return false; }
    for i in p.bits { if bit(p.bytes, i) != bit(addr, i) { return false; } }
    return true;
}
fn usable(p: const Prefix&, addr: const u8[:], size: i64) -> bool {
    if !covers(p, addr, size) { return false; }
    if size == 4 && (addr[0] == 0 || addr[0] == 127 || addr[0] >= 224) { return false; }
    if size == 16 && (addr[0] == 255 || (addr[0] == 254 && (addr[1] & 192) == 128)) { return false; }
    var one = false; var zero = false;
    for i in p.bits..size * 8 { if bit(addr, i) { one = true; } else { zero = true; } }
    return one && (size == 16 || zero);
}
fn overlaps(a: const Prefix&, b: const Prefix&) -> bool {
    return covers(a, b.bytes, b.size) || covers(b, a.bytes, a.size);
}
fn lease_name(name: const u8[:]) -> bool {
    if name.len == 0 || ends_with(name, ".") { return false; }
    for label in split(name, 46) {
        if label.len == 0 || label.len > 63 || label[0] == 45 || label[label.len - 1] == 45 { return false; }
        for c in label { if !ascii::is_digit(c) && (c < 97 || c > 122) && c != 45 { return false; } }
    }
    return true;
}
fn lease_valid(row: const Lease&, cluster: const Prefix&, link: const Prefix&, net: Prefix&, addr: u8[:]) -> bool {
    if !lease_name(row.node) || !prefix(row.subnet, net) || net.bits <= cluster.bits || !covers(cluster, net.bytes, net.size) { return false; }
    let size = cni_ip::parse(row.via, addr);
    return usable(link, addr, size);
}
fn replace_gateways(serial: i64, cluster: const u8[:], link: const u8[:], local: const Lease&, rows: const Lease[:], out: GatewayTable&) -> i64 {
    if serial <= out.serial || serial < 1 { return 6; }
    if rows.len > 64 { return 7; }
    if out.serial > 0 && (out.cluster[..] != cluster || out.link[..] != link || out.local.node[..] != local.node[..]) { return 8; }
    var pool = Prefix { .. }; var lan = Prefix { .. }; var own = Prefix { .. };
    var me: u8[16] = [0; 16];
    if !prefix(cluster, pool) || !prefix(link, lan) || pool.size != lan.size || overlaps(pool, lan) || !lease_valid(local, pool, lan, own, me) { return 8; }
    var next = GatewayTable { serial, rows.len, cluster, link, local, .. };
    var hops: u8[16][64] = [[0; 16]; 64];
    for i in rows.len {
        let row = rows[i];
        if !lease_valid(row, pool, lan, next.networks[i], hops[i]) { return 9; }
        if row.node[..] == local.node[..] || hops[i][..] == me[..] || overlaps(own, next.networks[i]) { return 10; }
        for j in i {
            if row.node[..] == rows[j].node[..] || hops[i][..] == hops[j][..] || overlaps(next.networks[i], next.networks[j]) { return 10; }
        }
        next.rows[i] = row;
    }
    out = next;
    return 0;
}
fn gateway_for(table: const GatewayTable&, destination: const u8[:], out: Lease&) -> bool {
    if table.serial < 1 || table.count < 1 || table.count > 64 || destination.len > 39 { return false; }
    var addr: u8[16] = [0; 16];
    let size = cni_ip::parse(destination, addr);
    for i in table.count {
        if usable(table.networks[i], addr, size) { out = table.rows[i]; return true; }
    }
    return false;
}
