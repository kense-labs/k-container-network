namespace container_network;
import std;
import net;
import os;
import binary;
import json;
import .internal.network_val;
import .internal.cni_ip;
import .internal.cni_dotenv;
import .internal.cni_atomic;
struct Attachment { index: i64 = -1, ipv4: u8[..64] = "", ipv6: u8[..64] = "", gateway4: u8[..64] = "", gateway6: u8[..64] = "" }
fn network_diagnostic(rc: i64) -> const u8[:] {
    if rc >= 33 && rc <= 39 { let errors = ["invalid flannel request", "attachment already recorded", "attachment record invalid", "bridge invocation failed", "bridge timeout or output limit", "bridge response invalid", "attachment file failure"]; return errors[rc - 33]; }
    if rc >= 27 && rc <= 32 { let errors = ["invalid IPAM request", "lease state or scope mismatch", "lease missing", "pool exhausted", "lease storage failure", "lease lock unavailable"]; return errors[rc - 27]; }
    if rc == 25 { return "invalid subnet file"; } if rc == 26 { return "subnet file write failed"; }
    if rc == 14 { return "uncertain kernel response"; } if rc == 15 { return "invalid kernel request"; }
    if rc >= 20 && rc <= 24 { let labels = ["link mismatch", "address mismatch", "FDB mismatch", "neighbour mismatch", "route mismatch"]; return labels[rc - 20]; }
    if rc == 11 { return "invalid Node record"; } if rc == 12 { return "identity conflict"; } if rc == 13 { return "incomplete list"; } if rc == 410 { return "relist required"; }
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
inline fn disconnect(out: Attachment&) -> bool { if out.index < 0 { return false; } out = Attachment { .. }; return true; }

// A full host-gw snapshot is scoped to one cluster range and one L2 link.
// Callers serialize publication and use a new table when either scope changes.
struct Lease { node: u8[..253] = "", subnet: u8[..64] = "", via: u8[..39] = "" }
struct Prefix { bytes: u8[16] = [0; 16], size: i64 = 0, bits: i64 = 0 }
struct GatewayTable {
    serial:   i64        = 0, count: i64 = 0, cluster: u8[..64] = "", link: u8[..64] = "", local: Lease = Lease { .. },
    rows:     Lease[64]  = [Lease { .. }; 64],
    networks: Prefix[64] = [Prefix { .. }; 64],
}
inline fn bit(addr: const u8[:], i: i64) -> bool {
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

struct RouteNode { lease: Lease = Lease { .. }, uid: u8[..128] = "", active: bool = false, mac: u8[6] = [0; 6] }
struct RouteStream {
    vni:   i64           = 0,
    table: GatewayTable  = GatewayTable { .. }, version: u8[..255] = "", count: i64 = 0,
    nodes: RouteNode[65] = [RouteNode { .. }; 65], expired: bool = false, local_ready: bool = false,
}
fn unique_object(obj: json::Node?) -> bool {
    guard obj else { return false; }
    match obj.val { Obj => {}, _ => { return false; }, }
    var field = obj.first;
    var n = 0;
    while field {
        n += 1;
        if n > 256 { return false; }
        var next = field.next;
        while next { if next.key == field.key { return false; } next .= next.next; }
        field .= field.next;
    }
    return true;
}
inline fn value(obj: json::Node?, key: const u8[:]) -> const u8[:] {
    let s, ok = json::as_string(json::member(obj, key));
    return if ok { s } else { "" };
}
fn identifier(s: const u8[:], limit: i64) -> bool {
    if s.len == 0 || s.len > limit { return false; }
    for c in s { if c < 33 || c > 126 { return false; } }
    return true;
}
fn pod_range(spec: json::Node?, size: i64, lease: Lease&) -> bool {
    if !unique_object(spec) { return false; }
    let one = value(spec, "podCIDR");
    if json::member(spec, "podCIDR") && one.len == 0 { return false; }
    let all = json::member(spec, "podCIDRs");
    if all {
        match all.val { Arr => {}, _ => { return false; }, }
        var item = all.first;
        var prior = 0;
        var count = 0;
        while item {
            let cidr, ok = json::as_string(item);
            let f = family(cidr, "");
            if !ok || f == 0 || f == prior || count >= 2 || (count == 0 && one.len > 0 && one != cidr) { return false; }
            if f == size { lease.subnet = cidr; }
            prior = f;
            count += 1;
            item .= item.next;
        }
        if count != 0 { return lease.subnet.len > 0; }
    }
    if family(one, "") != size { return false; }
    lease.subnet = one;
    return true;
}
fn flannel_node(obj: json::Node?, meta: json::Node?, size: i64, vni: i64, out: RouteNode&) -> bool {
    let annotations = json::member(meta, "annotations");
    if !annotations { return true; }
    if !unique_object(annotations) { return false; }
    let marked = "flannel.alpha.coreos.com/kube-subnet-manager";
    let backend = "flannel.alpha.coreos.com/backend-type";
    for field in [marked, backend] {
        let entry = json::member(annotations, field);
        if entry {
            let text, ok = json::as_string(entry);
            if !ok || text.len == 0 { return false; }
        }
    }
    if value(annotations, marked) != "true" || value(annotations, backend) != (if vni == 0 { "host-gw" } else { "vxlan" }) { return true; }
    if vni != 0 && !vtep_data(value(annotations, if size == 4 { "flannel.alpha.coreos.com/backend-data" } else { "flannel.alpha.coreos.com/backend-v6-data" }), vni, out.mac) { return false; }
    let addr = value(annotations, if size == 4 { "flannel.alpha.coreos.com/public-ip" } else { "flannel.alpha.coreos.com/public-ipv6" });
    if addr.len == 0 || addr.len > 39 || !pod_range(json::member(obj, "spec"), size, out.lease) { return false; }
    out.lease.via = addr;
    out.active = true;
    return true;
}
fn route_record(op: const u8[:], obj: json::Node?, size: i64, state: RouteStream&) -> i64 {
    if !unique_object(obj) { return 11; }
    let meta = json::member(obj, "metadata");
    if !unique_object(meta) || json::member(meta, "namespace") { return 11; }
    let rv = value(meta, "resourceVersion");
    if !identifier(rv, 255) { return 11; }
    if op == "BOOKMARK" {
        if value(obj, "kind") != "Node" || value(obj, "apiVersion") != "v1" { return 11; }
        state.version = rv;
        return 0;
    }
    let name = value(meta, "name");
    let uid = value(meta, "uid");
    if name.len > 253 || !lease_name(name) || !identifier(uid, 128) { return 11; }
    if op != "LIST" && (value(obj, "kind") != "Node" || value(obj, "apiVersion") != "v1") { return 11; }
    if op == "LIST" && ((json::member(obj, "kind") && value(obj, "kind") != "Node") || (json::member(obj, "apiVersion") && value(obj, "apiVersion") != "v1")) { return 11; }
    var index = state.count;
    for i in state.count {
        if state.nodes[i].lease.node[..] == name {
            if state.nodes[i].uid[..] != uid { return 12; }
            index = i;
        } else if state.nodes[i].uid[..] == uid { return 12; }
    }
    if op == "LIST" || op == "ADDED" {
        if index != state.count { return 12; }
        if state.count >= 65 { return 7; }
    } else if op != "MODIFIED" && op != "DELETED" { return 11; }
    else if index == state.count { return 12; }
    if op == "DELETED" {
        state.count -= 1;
        state.nodes[index] = state.nodes[state.count];
        state.nodes[state.count] = RouteNode { .. };
    } else {
        var row = RouteNode { lease: Lease { name, .. }, uid: uid, .. };
        if !flannel_node(obj, meta, size, state.vni, row) { return 11; }
        state.nodes[index] = row;
        if index == state.count { state.count += 1; }
    }
    if op != "LIST" { state.version = rv; }
    return 0;
}
fn publish_nodes(cluster: const u8[:], link: const u8[:], name: const u8[:], next: RouteStream&, out: RouteStream&) -> i64 {
    var local = Lease { .. };
    var rows: Lease[64] = [Lease { .. }; 64];
    var n = 0;
    for i in next.count {
        if !next.nodes[i].active { continue; }
        if next.vni != 0 {
            for j in i { if next.nodes[j].active && next.nodes[j].mac[..] == next.nodes[i].mac[..] { return 10; } }
        }
        let lease = next.nodes[i].lease;
        if lease.node[..] == name { local = lease; }
        else {
            if n >= 64 { return 7; }
            rows[n] = lease; n += 1;
        }
    }
    if next.table.serial == 9223372036854775807 { return 8; }
    next.local_ready = local.node.len > 0;
    if !next.local_ready {
        if next.table.serial == 0 || next.table.local.node[..] != name { return 8; }
        local = next.table.local;
        n = 0;
    }
    let rc = replace_gateways(next.table.serial + 1, cluster, link, local, rows[..n], next.table);
    if rc != 0 { return rc; }
    out = next;
    return 0;
}
fn list_nodes(body: u8[:], cluster: const u8[:], link: const u8[:], local: const u8[:], expected: i64, out: RouteStream&) -> i64 {
    if expected != out.table.serial { return 6; }
    if body.len == 0 || body.len > 1048576 { return 11; }
    var nodes: json::Node[>..] = []; var decoded = str("");
    let root, err = json::parse(body, nodes, decoded);
    if err.len > 0 || !unique_object(root) || value(root, "kind") != "NodeList" || value(root, "apiVersion") != "v1" { return 11; }
    let meta = json::member(root, "metadata");
    if !unique_object(meta) || !identifier(value(meta, "resourceVersion"), 255) { return 11; }
    if json::member(meta, "continue") {
        let token, ok = json::as_string(json::member(meta, "continue"));
        if !ok || token.len > 0 { return 13; }
    }
    let items = json::member(root, "items");
    guard items else { return 11; }
    match items.val { Arr => {}, _ => { return 11; }, }
    var next = RouteStream { vni: out.vni, table: out.table, version: value(meta, "resourceVersion"), .. };
    var item = items.first;
    let size = family(cluster, "");
    while item {
        let rc = route_record("LIST", item, size, next);
        if rc != 0 { return rc; }
        item .= item.next;
    }
    return publish_nodes(cluster, link, local, next, out);
}
fn watch_nodes(expected: i64, cursor: const u8[:], status: i64, body: u8[:], out: RouteStream&) -> i64 {
    if out.expired || expected <= 0 || expected != out.table.serial || out.count < 0 || out.count > 65 || cursor != out.version[..] { return 6; }
    if status == 410 { out.expired = true; return 410; }
    if status != 200 { return if status > 0 { status } else { 11 }; }
    if body.len > 1048576 || (body.len > 0 && body[body.len - 1] != 10) { return 11; }
    if body.len == 0 { return 0; }
    var next = out;
    let size = family(out.table.cluster, "");
    var count = 0;
    for line in split(body, 10) {
        if line.len == 0 { continue; }
        count += 1;
        if count > 128 { return 7; }
        var nodes: json::Node[>..] = []; var decoded = str("");
        let event, err = json::parse(line, nodes, decoded);
        if err.len > 0 || !unique_object(event) { return 11; }
        let op = value(event, "type");
        let obj = json::member(event, "object");
        if op == "ERROR" {
            let code, valid = json::as_i64(json::member(obj, "code"));
            if valid && code == 410 && unique_object(obj) { out.expired = true; return 410; }
            return 11;
        }
        if op == "LIST" { return 11; }
        let rc = route_record(op, obj, size, next);
        if rc != 0 { return rc; }
    }
    if count == 0 { return 11; }
    return publish_nodes(out.table.cluster, out.table.link, out.table.local.node, next, out);
}

// Linux little-endian NETLINK_ROUTE. One owner, dedicated connected socket,
// one outstanding request. Do not adopt or replace an existing kernel route.
struct KernelRoutes {
    serial:  i64      = 0, committed: i64 = 0, sequence: i64 = 0, device: i64 = 0,
    cluster: u8[..64] = "", link: u8[..64] = "", owner: u8[..253] = "",
    count:   i64      = 0, installed: Lease[64] = [Lease { .. }; 64], uncertain: bool = false,
}
fn route_message(row: const Lease&, device: i64, sequence: i64, add: bool, out: u8[>..]&) -> bool {
    if device < 1 || device > 2147483647 || sequence < 1 || sequence > 4294967295 || out.len != 0 { return false; }
    var dst = Prefix { .. };
    var hop: u8[16] = [0; 16];
    if !prefix(row.subnet, dst) || cni_ip::parse(row.via, hop) != dst.size { return false; }
    let n = dst.size;
    binary::write_u32le(out, (52 + 2 * n) as u32);
    binary::write_u16le(out, if add { 24 } else { 25 });
    binary::write_u16le(out, if add { 0x605 } else { 5 });
    binary::write_u32le(out, sequence as u32);
    binary::write_u32le(out, 0);
    out.push(if n == 4 { 2 } else { 10 }); out.push(dst.bits as u8);
    out.append("\x00\x00\xfe\xf2\x00\x01\x00\x00\x00\x00");
    binary::write_u16le(out, (4 + n) as u16); binary::write_u16le(out, 1); out.append(dst.bytes[..n]);
    binary::write_u16le(out, (4 + n) as u16); binary::write_u16le(out, 5); out.append(hop[..n]);
    binary::write_u16le(out, 8); binary::write_u16le(out, 4); binary::write_u32le(out, device as u32);
    binary::write_u16le(out, 8); binary::write_u16le(out, 6); binary::write_u32le(out, 4242);
    return true;
}
// 14 means no reliable acknowledgement. Negative results are Linux errno.
fn route_ack(request: const u8[:], reply: const u8[:]) -> i64 {
    if request.len != 60 && request.len != 84 { return 14; }
    return kernel_ack(request, reply);
}
fn kernel_ack(request: const u8[:], reply: const u8[:]) -> i64 {
    if request.len < 16 || reply.len < 36 || binary::u32le(request, 0) != request.len || binary::u32le(reply, 0) != reply.len || binary::u16le(reply, 4) != 2 { return 14; }
    if reply[8..12] != request[8..12] || reply[20..36] != request[..16] { return 14; }
    let flags = binary::u16le(reply, 6);
    let err, ok = binary::read_i32le(reply, 16);
    if !ok || err > 0 || err < -4095 || (flags != 0 && flags != 256) { return 14; }
    if flags == 256 || err == 0 {
        if reply.len != 36 { return 14; }
    } else if reply[20..] != request { return 14; }
    return err;
}
fn send_route(handle: i64, ms: i32, row: const Lease&, add: bool, state: KernelRoutes&) -> i64 {
    var req = str("");
    if !route_message(row, state.device, state.sequence + 1, add, req) { return 15; }
    state.sequence += 1;
    state.uncertain = true;
    if net::write(handle, req) != req.len || net::poll_read(handle, ms) != 1 { return 14; }
    var reply = str("");
    if net::read(handle, reply, 65536) <= 0 { return 14; }
    let rc = route_ack(req, reply);
    if rc != 14 { state.uncertain = false; }
    return rc;
}
fn includes_route(rows: const Lease[:], target: const Lease&) -> bool {
    for item in rows {
        if item.subnet[..] == target.subnet[..] && item.via[..] == target.via[..] { return true; }
    }
    return false;
}
fn sync_routes(handle: i64, device: i64, ms: i32, table: const GatewayTable&, state: KernelRoutes&) -> i64 {
    if state.uncertain { return 14; }
    if table.serial <= state.serial { return 6; }
    if handle <= 0 || device < 1 || device > 2147483647 || ms < 1 || ms > 60000 || table.count < 0 || table.count > 64 || state.count < 0 || state.count > 64 || state.sequence < 0 || state.sequence > 4294967295 - 128 { return 15; }
    if state.serial != 0 && (state.device != device || state.cluster[..] != table.cluster[..] || state.link[..] != table.link[..] || state.owner[..] != table.local.node[..]) { return 8; }
    var checked = GatewayTable { .. };
    let rows = table.rows[..table.count];
    let valid = replace_gateways(table.serial, table.cluster, table.link, table.local, rows, checked);
    if valid != 0 { return valid; }
    if !net::set_timeout(handle, ms, ms) { return 15; }
    state.device = device;
    state.cluster = table.cluster;
    state.link = table.link;
    state.owner = table.local.node;
    state.serial = table.serial;
    var i = state.count;
    while i > 0 {
        i -= 1;
        let row = state.installed[i];
        if includes_route(rows, row) { continue; }
        let rc = send_route(handle, ms, row, false, state);
        if rc != 0 { return rc; }
        state.count -= 1;
        state.installed[i] = state.installed[state.count];
        state.installed[state.count] = Lease { .. };
    }
    for row in rows {
        if includes_route(state.installed[..state.count], row) { continue; }
        let rc = send_route(handle, ms, row, true, state);
        if rc != 0 { return rc; }
        state.installed[state.count] = row;
        state.count += 1;
    }
    for j in table.count { state.installed[j] = rows[j]; }
    state.committed = table.serial;
    return 0;
}

// Linux IPv4 and IPv6 VXLAN over a dedicated route netlink socket. One interface per owner.
struct Vtep { lease: Lease = Lease { .. }, mac: u8[6] = [0; 6] }
struct Overlay {
    owner:   u8[..128] = "",
    parent:  i64       = 0, device: i64 = 0, vni: i64 = 1, port: i64 = 8472, mtu: i64 = 1450,
    cluster: u8[..64]  = "", link: u8[..64] = "", local: Vtep = Vtep { .. },
}
struct Tunnel {
    serial: i64     = 0, committed: i64 = 0,
    spec:   Overlay = Overlay { .. }, sequence: i64 = 0, uncertain: bool = false,
    stage:  i64     = 0, count: i64 = 0, peers: Vtep[64] = [Vtep { .. }; 64], steps: i64[64] = [0; 64],
}
inline fn unicast_mac(mac: const u8[:]) -> bool {
    return mac.len == 6 && (mac[0] & 1) == 0 && mac != "\x00\x00\x00\x00\x00\x00";
}
fn overlay_valid(cfg: const Overlay&) -> bool {
    if cfg.owner.len > 0 && !identifier(cfg.owner, 128) { return false; }
    if cfg.parent < 1 || cfg.device < 1 || cfg.parent == cfg.device || cfg.parent > 2147483647 || cfg.device > 2147483647 { return false; }
    if cfg.vni < 1 || cfg.vni > 16777215 || cfg.port < 1 || cfg.port > 65535 || cfg.mtu < 576 || cfg.mtu > 65485 { return false; }
    var pool = Prefix { .. }; var lan = Prefix { .. }; var own = Prefix { .. };
    var ip: u8[16] = [0; 16];
    return unicast_mac(cfg.local.mac) && prefix(cfg.cluster, pool) && prefix(cfg.link, lan) && lan.size == pool.size && (pool.size == 4 || (cfg.mtu >= 1280 && cfg.mtu <= 65465)) && !overlaps(pool, lan) && lease_valid(cfg.local.lease, pool, lan, own, ip);
}
fn peer_valid(cfg: const Overlay&, peer: const Vtep&) -> bool {
    if !overlay_valid(cfg) || !unicast_mac(peer.mac) || peer.mac[..] == cfg.local.mac[..] { return false; }
    var table = GatewayTable { .. };
    let rows = [peer.lease];
    return replace_gateways(1, cfg.cluster, cfg.link, cfg.local.lease, rows, table) == 0;
}
fn attribute(buf: u8[>..]&, kind: u16, data: const u8[:]) {
    binary::write_u16le(buf, (data.len + 4) as u16);
    binary::write_u16le(buf, kind);
    buf.append(data);
    while buf.len % 4 != 0 { buf.push(0); }
}
inline fn number_attr(buf: u8[>..]&, kind: u16, n: i64) {
    binary::write_u16le(buf, 8); binary::write_u16le(buf, kind); binary::write_u32le(buf, n as u32);
}
// Operations in install order: link, address, FDB, neighbour, on-link route.
fn overlay_message(cfg: const Overlay&, peer: const Vtep&, op: i64, add: bool, seq: i64, out: u8[>..]&) -> bool {
    if op < 0 || op > 4 || seq < 1 || seq > 4294967295 || out.len != 0 || !overlay_valid(cfg) { return false; }
    if op >= 2 && !peer_valid(cfg, peer) { return false; }
    let endpoint = if op < 2 { cfg.local } else { peer };
    let gateway, mask, has = split_once(endpoint.lease.subnet, 47);
    var subnet = Prefix { .. }; var addr: u8[16] = [0; 16];
    if !has || mask.len == 0 || !prefix(endpoint.lease.subnet, subnet) || cni_ip::parse(endpoint.lease.via, addr) != subnet.size { return false; }
    let n = subnet.size;
    let v6 = n == 16;
    if op == 4 {
        var row = peer.lease;
        row.via = gateway;
        if !route_message(row, cfg.device, seq, add, out) { return false; }
        out[24] = 4; // RTNH_F_ONLINK
        return true;
    }
    var body = str("");
    if op == 0 {
        binary::write_u32le(body, 0); binary::write_u32le(body, cfg.device as u32);
        binary::write_u32le(body, 1); binary::write_u32le(body, 1);
        let name = if v6 { if cfg.vni > 9999 { "vxlan6." } else { "flannel-v6." } } else if cfg.vni > 9999999 { "vxlan." } else { "flannel." };
        attribute(body, 3, str(name, cfg.vni, "\x00"));
        if add {
            if cfg.owner.len > 0 { attribute(body, 20, str("kense:", cfg.owner, "\x00")); }
            attribute(body, 1, cfg.local.mac); number_attr(body, 4, cfg.mtu);
            var data = str(""); var info = str(""); var port = str("");
            number_attr(data, 1, cfg.vni); number_attr(data, 3, cfg.parent);
            attribute(data, if v6 { 17 } else { 4 }, addr[..n]); attribute(data, 7, "\x00");
            binary::write_u16be(port, cfg.port as u16); attribute(data, 15, port);
            attribute(info, 1, "vxlan\x00"); attribute(info, 2, data); attribute(body, 18, info);
        }
    } else if op == 1 {
        body.append(if v6 { "\x0a\x80\x00\x00" } else { "\x02\x20\x00\x00" }); binary::write_u32le(body, cfg.device as u32);
        attribute(body, 2, subnet.bytes[..n]); attribute(body, 1, subnet.bytes[..n]);
    } else {
        body.push(if op == 2 { 7 } else if v6 { 10 } else { 2 }); body.append("\x00\x00\x00");
        binary::write_u32le(body, cfg.device as u32);
        binary::write_u16le(body, if op == 2 { 130 } else { 128 });
        body.push(if op == 2 { 2 } else { 0 }); body.push(1);
        attribute(body, 1, if op == 2 { addr[..n] } else { subnet.bytes[..n] });
        attribute(body, 2, peer.mac);
    }
    let kind = if op == 0 { 16 } else if op == 1 { 20 } else { 28 };
    binary::write_u32le(out, (body.len + 16) as u32);
    binary::write_u16le(out, (if add { kind } else { kind + 1 }) as u16);
    binary::write_u16le(out, if add { 0x605 } else { 5 });
    binary::write_u32le(out, seq as u32); binary::write_u32le(out, 0);
    out.append(body);
    return true;
}
fn overlay_request(fd: i64, ms: i32, t: Tunnel&, peer: const Vtep&, op: i64, add: bool) -> i64 {
    if t.uncertain { return 14; }
    var msg = str("");
    if fd < 1 || fd > 2147483648 || ms < 1 || ms > 60000 || !overlay_message(t.spec, peer, op, add, t.sequence + 1, msg) { return 15; }
    return submit_overlay(fd, ms, t, msg);
}
fn submit_overlay(fd: i64, ms: i32, t: Tunnel&, msg: const u8[:]) -> i64 {
    t.sequence += 1;
    t.uncertain = true;
    if net::write(fd, msg) != msg.len || net::poll_read(fd, ms) != 1 { return 14; }
    var answer = str("");
    if net::read_some(fd, answer, 65536) <= 0 { return 14; }
    let rc = kernel_ack(msg, answer);
    if rc != 14 { t.uncertain = false; }
    return rc;
}
fn label_link(fd: i64, ms: i32, t: Tunnel&) -> i64 {
    var attrs = str("");
    attribute(attrs, 20, str("kense:", t.spec.owner, "\x00"));
    var msg = str("");
    binary::write_u32le(msg, (32 + attrs.len) as u32);
    binary::write_u16le(msg, 16);
    binary::write_u16le(msg, 5);
    binary::write_u32le(msg, (t.sequence + 1) as u32);
    binary::write_u32le(msg, 0);
    binary::write_u32le(msg, 0);
    binary::write_u32le(msg, t.spec.device as u32);
    binary::write_u32le(msg, 0);
    binary::write_u32le(msg, 0);
    msg.append(attrs);
    return submit_overlay(fd, ms, t, msg);
}
fn tunnel_link(fd: i64, ms: i32, cfg: const Overlay&, add: bool, t: Tunnel&) -> i64 {
    if t.uncertain { return 14; }
    if add {
        if t.stage != 0 || !overlay_valid(cfg) || fd < 1 || fd > 2147483648 || ms < 1 || ms > 60000 || t.sequence > (if cfg.owner.len > 0 { 4294967292 } else { 4294967293 }) { return 15; }
        t.spec = cfg;
    } else if t.count != 0 || t.stage == 0 { return 15; }
    let blank = Vtep { .. };
    let target = if add { 2 } else { 0 };
    while t.stage != target {
        let rc = overlay_request(fd, ms, t, blank, if add { t.stage } else { t.stage - 1 }, add);
        if rc != 0 { return rc; }
        t.stage += if add { 1 } else { -1 };
        if add && t.stage == 1 && cfg.owner.len > 0 {
            let label = label_link(fd, ms, t);
            if label != 0 { return label; }
        }
    }
    return 0;
}
fn same_vtep(a: const Vtep&, b: const Vtep&) -> bool {
    return a.mac[..] == b.mac[..] && same_lease(a.lease, b.lease);
}
fn tunnel_peer(fd: i64, ms: i32, peer: const Vtep&, add: bool, t: Tunnel&) -> i64 {
    if t.uncertain { return 14; }
    if t.stage != 2 || t.count < 0 || t.count > 64 || !peer_valid(t.spec, peer) { return 15; }
    var index = t.count;
    var candidate = Prefix { .. };
    if !prefix(peer.lease.subnet, candidate) { return 15; }
    for i in t.count {
        let old = t.peers[i];
        if same_vtep(old, peer) { index = i; break; }
        var existing = Prefix { .. };
        var a: u8[16] = [0; 16]; var b: u8[16] = [0; 16];
        if cni_ip::parse(old.lease.via, a) == 0 || cni_ip::parse(peer.lease.via, b) == 0 || a[..] == b[..] || old.mac[..] == peer.mac[..] || old.lease.node[..] == peer.lease.node[..] || !prefix(old.lease.subnet, existing) || overlaps(existing, candidate) { return 10; }
    }
    if index == t.count && (!add || index == 64) { return 15; }
    let target = if add { 3 } else { 0 };
    if t.steps[index] == target { return 6; }
    while t.steps[index] != target {
        let op = if add { 2 + t.steps[index] } else { 1 + t.steps[index] };
        let rc = overlay_request(fd, ms, t, peer, op, add);
        if rc != 0 { return rc; }
        if index == t.count { t.peers[index] = peer; t.count += 1; }
        t.steps[index] += if add { 1 } else { -1 };
    }
    if !add {
        t.count -= 1;
        t.steps[index] = t.steps[t.count]; t.peers[index] = t.peers[t.count];
        t.steps[t.count] = 0; t.peers[t.count] = Vtep { .. };
    }
    return 0;
}
fn vtep_data(data: const u8[:], vni: i64, out: u8[:]) -> bool {
    if data.len == 0 || data.len > 1024 || vni < 1 || vni > 16777215 || out.len != 6 { return false; }
    var input = str(data); var nodes: json::Node[>..] = []; var decoded = str("");
    let root, err = json::parse(input, nodes, decoded);
    if err.len > 0 || !unique_object(root) { return false; }
    let id, ok = json::as_i64(json::member(root, "VNI"));
    let text = value(root, "VtepMAC");
    if !ok || id != vni || text.len != 17 { return false; }
    var mac: u8[6] = [0; 6];
    for i in 6 {
        if i > 0 && text[3 * i - 1] != ':' { return false; }
        for j in 2 {
            let c = text[3 * i + j];
            var n = 0;
            if c >= '0' && c <= '9' { n = c - 48; }
            else if c >= 'a' && c <= 'f' { n = c - 87; }
            else if c >= 'A' && c <= 'F' { n = c - 55; }
            else { return false; }
            mac[i] = (mac[i] * 16 + n) as u8;
        }
    }
    if !unicast_mac(mac) { return false; }
    for i in 6 { out[i] = mac[i]; }
    return true;
}
fn stream_vtep(s: const RouteStream&, name: const u8[:], out: Vtep&) -> bool {
    if s.vni == 0 || !s.local_ready || s.expired || s.count < 1 || s.count > 65 { return false; }
    for i in s.count {
        let node = s.nodes[i];
        if node.active && node.lease.node[..] == name {
            out = Vtep { node.lease, node.mac };
            return true;
        }
    }
    return false;
}
fn sync_tunnel(fd: i64, ms: i32, s: const RouteStream&, t: Tunnel&) -> i64 {
    if t.uncertain { return 14; }
    let serial = s.table.serial;
    if s.expired || serial < t.serial || serial <= t.committed { return 6; }
    if fd < 1 || fd > 2147483648 || ms < 1 || ms > 60000 || t.stage != 2 || t.count < 0 || t.count > 64 || s.table.count < 0 || s.table.count > 64 { return 15; }
    if t.spec.vni != s.vni || t.spec.cluster[..] != s.table.cluster[..] || t.spec.link[..] != s.table.link[..] || t.spec.local.lease.node[..] != s.table.local.node[..] { return 8; }
    var local = Vtep { .. };
    if s.local_ready && (!stream_vtep(s, s.table.local.node, local) || !same_vtep(local, t.spec.local)) { return 8; }
    var desired: Vtep[64] = [Vtep { .. }; 64];
    for i in s.table.count {
        if !stream_vtep(s, s.table.rows[i].node, desired[i]) || !peer_valid(t.spec, desired[i]) { return 9; }
    }
    t.serial = serial;
    var index = 0;
    while index < t.count {
        let old = t.peers[index];
        var keep = false;
        for j in s.table.count { if same_vtep(old, desired[j]) { keep = true; break; } }
        if keep { index += 1; continue; }
        let rc = tunnel_peer(fd, ms, old, false, t);
        if rc != 0 { return rc; }
    }
    for i in s.table.count {
        let rc = tunnel_peer(fd, ms, desired[i], true, t);
        if rc != 0 && rc != 6 { return rc; }
    }
    t.committed = serial;
    return 0;
}

// A required attribute must be nonempty, unique and contained in a complete
// aligned list. Attribute types in nested link information carry flag bits.
fn route_attr(data: const u8[:], kind: i64) -> const u8[:] {
    var at = 0; var begin = 0; var end = 0;
    while at < data.len {
        if data.len - at < 4 { return ""; }
        let size = binary::u16le(data, at) as i64;
        let aligned = (size + 3) / 4 * 4;
        if size < 4 || aligned > data.len - at { return ""; }
        if (binary::u16le(data, at + 2) & 16383) == kind {
            if begin != 0 { return ""; }
            begin = at + 4; end = at + size;
        }
        at += aligned;
    }
    return data[begin..end];
}
fn equal_attr(want: const u8[:], actual: const u8[:], kind: i64) -> bool {
    let field = route_attr(want, kind);
    return field.len > 0 && field == route_attr(actual, kind);
}
fn owned_link(want: const u8[:], actual: const u8[:]) -> bool {
    if want.len < 32 || actual.len < 32 || want[20..24] != actual[20..24] || (actual[24] & 1) == 0 { return false; }
    let a = want[32..]; let b = actual[32..];
    if !equal_attr(a, b, 20) { return false; }
    for kind in [1, 3, 4] { if !equal_attr(a, b, kind) { return false; } }
    let x = route_attr(a, 18); let y = route_attr(b, 18);
    if !equal_attr(x, y, 1) { return false; }
    let u = route_attr(x, 2); let v = route_attr(y, 2);
    for kind in [1, 3, 7, 15] { if !equal_attr(u, v, kind) { return false; } }
    return equal_attr(u, v, 4) || equal_attr(u, v, 17);
}
fn matches_entry(op: i64, want: const u8[:], actual: const u8[:]) -> bool {
    if op < 0 || op > 4 || want.len < 28 || actual.len < 28 || want[4..6] != actual[4..6] || binary::u32le(actual, 0) != actual.len { return false; }
    if op == 0 { return owned_link(want, actual); }
    if actual[16] != want[16] { return false; }
    if op == 1 {
        let addr = route_attr(want[24..], 1);
        let local = route_attr(actual[24..], 2);
        if (actual[16] == 2 || local.len > 0) && local != addr { return false; }
        return actual[17] == want[17] && actual[20..24] == want[20..24] && addr.len > 0 && route_attr(actual[24..], 1) == addr && (actual[18] & 0x48) == 0;
    }
    let x = want[28..]; let y = actual[28..];
    if op == 4 {
        if want[17..24] != actual[17..24] || (actual[24] & 4) == 0 { return false; }
        for kind in [1, 4, 5, 6] { if !equal_attr(x, y, kind) { return false; } }
        return true;
    }
    if actual[20..24] != want[20..24] || (actual[24] & 128) == 0 { return false; }
    return equal_attr(x, y, 1) && equal_attr(x, y, 2);
}
fn dump_request(op: i64, family: i64, seq: i64, out: u8[>..]&) -> bool {
    if op < 0 || op > 4 || (family != 2 && family != 10) || seq < 1 || seq > 4294967295 || out.len != 0 { return false; }
    let kinds = [18, 22, 30, 30, 26];
    let sizes = [32, 24, 28, 28, 28];
    binary::write_u32le(out, sizes[op] as u32);
    binary::write_u16le(out, kinds[op] as u16);
    binary::write_u16le(out, 0x301);
    binary::write_u32le(out, seq as u32);
    binary::write_u32le(out, 0);
    out.push(if op == 0 { 0 } else if op == 2 { 7 } else { family as u8 });
    while out.len < sizes[op] { out.push(0); }
    return true;
}
// Check one complete multipart record from a dedicated, freshly opened socket.
fn dump_frame(data: const u8[:], seq: i64, kind: i64) -> i64 {
    if data.len < 16 || binary::u32le(data, 0) != data.len || binary::u32le(data, 8) != seq { return 14; }
    let flags = binary::u16le(data, 6);
    if flags != 2 { return 14; }
    let code = binary::u16le(data, 4);
    if code == 3 { return if data.len == 20 && binary::u32le(data, 16) == 0 { 0 } else { 14 }; }
    let minimum = if kind == 16 { 32 } else if kind == 20 { 24 } else { 28 };
    return if code == kind && data.len >= minimum { 1 } else { 14 };
}

fn inspect_dump(fd: i64, ms: i32, op: i64, family: i64, t: Tunnel&) -> i64 {
    var req = str("");
    if !dump_request(op, family, t.sequence + 1, req) { return 15; }
    t.sequence += 1;
    let deadline = clock_ns() / 1000000 + ms;
    if net::write_some(fd, req) != req.len { return 14; }
    let target = if op < 2 { 1 } else { t.count };
    let types = [16, 20, 28, 28, 24];
    var seen: bool[64] = [false; 64];
    var count = 0;
    var expected = str("");
    var start: i64[65] = [0; 65];
    for j in target {
        var msg = str("");
        if !overlay_message(t.spec, t.peers[j], op, true, 1, msg) { return 15; }
        expected.append(msg); start[j + 1] = expected.len;
    }
    var dev = str(""); binary::write_u32le(dev, t.spec.device as u32);
    for packet in 128 {
        let left = deadline - clock_ns() / 1000000;
        if left <= 0 || net::poll_read(fd, left as i32) != 1 { return 14; }
        var buf = str("");
        if net::read_some(fd, buf, 65536) <= 0 || buf.len >= 65536 { return 14; }
        var offset = 0;
        while offset < buf.len {
            if buf.len - offset < 16 { return 14; }
            let n = binary::u32le(buf, offset) as i64;
            if n < 16 || n > buf.len - offset || n % 4 != 0 { return 14; }
            let frame = buf[offset..offset + n]; offset += n;
            let status = dump_frame(frame, t.sequence, types[op]);
            if status == 14 { return 14; }
            if status == 0 {
                if offset != buf.len { return 14; }
                return if count == target { 0 } else { 20 + op };
            }
            if op == 4 {
                if frame.len < 28 { return 14; }
                if frame[16] != family || frame[20] != 254 || route_attr(frame[28..], 4) != dev[..] { continue; }
                if frame[21] == 2 { continue; }
            } else {
                if frame[20..24] != dev[..] { continue; }
                if op == 1 && (frame[16] != family || frame[19] == 253) { continue; }
                if op == 2 || op == 3 {
                    if frame.len < 28 { return 14; }
                    if op == 2 && frame[16] != 7 { continue; }
                    if op == 3 && (frame[16] != family || (frame[24] & 128) == 0) { continue; }
                }
            }
            var found = false;
            for j in target {
                let want = expected[start[j]..start[j + 1]];
                if matches_entry(op, want, frame) {
                    if seen[j] { return 20 + op; }
                    seen[j] = true; count += 1; found = true; break;
                }
            }
            if !found { return 20 + op; }
        }
    }
    return 14;
}
// Rebuild the acknowledged set only after five complete read-only kernel dumps.
// The caller supplies the last committed peer inventory and a stable owner tag.
fn recover_tunnel(fd: i64, ms: i32, cfg: const Overlay&, prior: const RouteStream&, out: Tunnel&) -> i64 {
    if fd < 1 || fd > 2147483648 || ms < 1 || ms > 60000 || cfg.owner.len == 0 || !overlay_valid(cfg) { return 15; }
    if out.stage != 0 || out.count != 0 || out.sequence != 0 || out.uncertain || out.serial != 0 || out.committed != 0 { return 15; }
    if prior.count < 1 || prior.count > 65 || prior.expired || !prior.local_ready { return 8; }
    if prior.table.serial < 1 || prior.table.count < 0 || prior.table.count > 64 || prior.vni != cfg.vni || prior.table.cluster[..] != cfg.cluster[..] || prior.table.link[..] != cfg.link[..] { return 8; }
    var local = Vtep { .. };
    if !stream_vtep(prior, cfg.local.lease.node, local) || !same_vtep(cfg.local, local) || !same_lease(prior.table.local, local.lease) { return 8; }
    var active = 0;
    for i in prior.count { if prior.nodes[i].active { active += 1; } }
    if active != prior.table.count + 1 { return 8; }
    var validated = GatewayTable { .. };
    if replace_gateways(1, cfg.cluster, cfg.link, cfg.local.lease, prior.table.rows[..prior.table.count], validated) != 0 { return 9; }
    var t = Tunnel { spec: cfg, count: prior.table.count, .. };
    for i in t.count {
        let row = prior.table.rows[i];
        if !stream_vtep(prior, row.node, t.peers[i]) || !same_lease(row, t.peers[i].lease) || !peer_valid(cfg, t.peers[i]) { return 9; }
        for j in i { if t.peers[j].mac[..] == t.peers[i].mac[..] { return 9; } }
        t.steps[i] = 3;
    }
    let family_id = if family(cfg.cluster, "") == 4 { 2 } else { 10 };
    for op in 5 {
        let rc = inspect_dump(fd, ms, op, family_id, t);
        if rc != 0 { return rc; }
    }
    t.stage = 2;
    out = t;
    return 0;
}

inline fn same_lease(a: const Lease&, b: const Lease&) -> bool {
    return a.node[..] == b.node[..] && a.subnet[..] == b.subnet[..] && a.via[..] == b.via[..];
}

// Flannel stores the first host on disk but routes use the masked prefix.
struct SubnetFile {
    network4: u8[..64] = "", subnet4: u8[..64] = "",
    network6: u8[..64] = "", subnet6: u8[..64] = "",
    mtu:      i64      = 0, ipmasq: bool = false,
}
fn subnet_text(p: const Prefix&, host: bool) -> u8[>..] {
    if p.size != 4 && p.size != 16 { return str(""); }
    var data = p.bytes;
    if host { data[p.size - 1] |= 1; }
    var text = str("");
    if p.size == 4 {
        format(text, data[0] as i64, ".", data[1] as i64, ".", data[2] as i64, ".", data[3] as i64);
    } else {
        var words: i64[8] = [0; 8]; var begin = -1; var longest = 1; var zeros = 0;
        for i in 8 {
            words[i] = (data[2 * i] as i64) * 256 + data[2 * i + 1];
            if words[i] == 0 {
                zeros += 1;
                if zeros > longest { begin = i + 1 - zeros; longest = zeros; }
            } else { zeros = 0; }
        }
        var i = 0;
        while i < 8 {
            if i == begin { text.append("::"); i += longest; continue; }
            if i > 0 && text[text.len - 1] != 58 { text.push(58); }
            format_int(text, words[i], 16, 0, 48);
            i += 1;
        }
    }
    format(text, "/", p.bits);
    return text;
}
fn subnet_pair(network: const u8[:], subnet: const u8[:], size: i64, reading: bool, cluster: Prefix&, local: Prefix&) -> bool {
    if size != 4 && size != 16 { return false; }
    if !prefix(network, cluster) || cluster.size != size || family(subnet, "") != size { return false; }
    let ip, mask, has = split_once(subnet, 47);
    let bits, ok = parse_int(mask);
    if !has || !ok || bits < cluster.bits || bits > size * 8 - 2 { return false; }
    local.bits = bits;
    local.size = cni_ip::parse(ip, local.bytes);
    if !covers(cluster, local.bytes, local.size) { return false; }
    for i in bits..size * 8 {
        if bit(local.bytes, i) != (reading && i == size * 8 - 1) { return false; }
    }
    local.bytes[size - 1] &= 254;
    return true;
}
inline fn subnet_valid(s: const SubnetFile&) -> bool {
    if s.network4.len == 0 && s.network6.len == 0 { return false; }
    if (s.network4.len == 0) != (s.subnet4.len == 0) || (s.network6.len == 0) != (s.subnet6.len == 0) { return false; }
    return s.mtu >= (if s.network6.len > 0 { 1280 } else { 68 }) && s.mtu <= 65535;
}
fn decode_subnets(network4: const u8[:], host4: const u8[:], network6: const u8[:], host6: const u8[:], mtu: const u8[:], masq: const u8[:], out: SubnetFile&) -> i64 {
    if network4.len > 64 || network6.len > 64 || host4.len > 64 || host6.len > 64 { return 25; }
    if mtu.len == 0 || mtu.len > 5 || (masq != "true" && masq != "false") { return 25; }
    var next = SubnetFile { network4, host4, network6, host6, 0, masq == "true" };
    for c in mtu { if !ascii::is_digit(c) { return 25; } next.mtu = next.mtu * 10 + c - 48; }
    if !subnet_valid(next) { return 25; }
    var cluster = Prefix { .. }; var local = Prefix { .. };
    if network4.len > 0 {
        if !subnet_pair(network4, host4, 4, true, cluster, local) { return 25; }
        next.network4 = subnet_text(cluster, false)[..]; next.subnet4 = subnet_text(local, false)[..];
    }
    if network6.len > 0 {
        if !subnet_pair(network6, host6, 16, true, cluster, local) { return 25; }
        next.network6 = subnet_text(cluster, false)[..]; next.subnet6 = subnet_text(local, false)[..];
    }
    out = next; return 0;
}
fn encode_subnets(s: const SubnetFile&, out: u8[>..]&) -> i64 {
    if !subnet_valid(s) { return 25; }
    var data = str(""); var cluster = Prefix { .. }; var local = Prefix { .. };
    if s.network4.len > 0 {
        if !subnet_pair(s.network4, s.subnet4, 4, false, cluster, local) { return 25; }
        format(data, "FLANNEL_NETWORK=", subnet_text(cluster, false), "\nFLANNEL_SUBNET=", subnet_text(local, true), "\n");
    }
    if s.network6.len > 0 {
        if !subnet_pair(s.network6, s.subnet6, 16, false, cluster, local) { return 25; }
        format(data, "FLANNEL_IPV6_NETWORK=", subnet_text(cluster, false), "\nFLANNEL_IPV6_SUBNET=", subnet_text(local, true), "\n");
    }
    format(data, "FLANNEL_MTU=", s.mtu, "\nFLANNEL_IPMASQ=", if s.ipmasq { "true" } else { "false" }, "\n");
    out.clear(); out.append(data); return 0;
}
fn save_subnets(path: const u8[:], s: const SubnetFile&) -> i64 {
    var data = str("");
    if encode_subnets(s, data) != 0 { return 25; }
    if !cni_atomic::replace_mode(path, data, 65536, 420, true) { return 26; }
    return 0;
}

// A slot belongs to a container/interface pair, shared by all requested families.
// The first two host offsets are reserved for the network and bridge gateway.
struct PoolSpec {
    name:  u8[..128] = "", ranges: Prefix[2] = [Prefix { .. }; 2],
    count: i64       = 0, capacity: i64 = 1024, routes: u8[..4096] = "",
}
fn safe_part(s: const u8[:], limit: i64) -> bool {
    if s.len == 0 || s.len > limit || s[..] == "." || s[..] == ".." { return false; }
    for c in s {
        if !ascii::is_digit(c) && !(c >= 65 && c <= 90) && !(c >= 97 && c <= 122) && c != 95 && c != 45 && c != 46 { return false; }
    }
    return true;
}
fn ipam_spec(body: u8[:], out: PoolSpec&) -> bool {
    if body.len == 0 || body.len > 65536 { return false; }
    var nodes: json::Node[>..] = []; var decoded = str("");
    let root, err = json::parse(body, nodes, decoded);
    if err.len > 0 || !unique_object(root) || value(root, "cniVersion") != "1.0.0" { return false; }
    let name = value(root, "name");
    if !safe_part(name, 128) { return false; }
    let ipam = json::member(root, "ipam");
    guard ipam else { return false; }
    if !unique_object(ipam) || value(ipam, "type") != "k-ipam" { return false; }
    var field = ipam.first;
    while field {
        if field.key != "type" && field.key != "ranges" && field.key != "routes" { return false; }
        field .= field.next;
    }
    let ranges = json::member(ipam, "ranges");
    guard ranges else { return false; }
    match ranges.val { Arr => {}, _ => { return false; }, }
    var spec = PoolSpec { name: name, .. };
    var group = ranges.first;
    while group {
        if spec.count == 2 { return false; }
        match group.val { Arr => {}, _ => { return false; }, }
        let row = group.first;
        guard row else { return false; }
        if row.next || !unique_object(row) { return false; }
        let subnet = row.first;
        guard subnet else { return false; }
        if subnet.next || subnet.key != "subnet" { return false; }
        var p = Prefix { .. };
        if !prefix(value(row, "subnet"), p) || (spec.count > 0 && spec.ranges[0].size == p.size) { return false; }
        let width = p.size * 8 - p.bits;
        if width <= 10 {
            let total = (1 << width) - (if p.size == 4 { 3 } else { 2 });
            if total < spec.capacity { spec.capacity = total; }
        }
        spec.ranges[spec.count] = p;
        spec.count += 1;
        group .= group.next;
    }
    if spec.count == 0 { return false; }
    let routes = json::member(ipam, "routes");
    if routes {
        match routes.val { Arr => {}, _ => { return false; }, }
        var route = routes.first; var text = str("");
        while route {
            if !unique_object(route) { return false; }
            let dst = value(route, "dst"); let size = family(dst, "");
            if size == 0 || (spec.ranges[0].size != size && spec.ranges[1].size != size) { return false; }
            var attr = route.first;
            while attr {
                if attr.key != "dst" && attr.key != "gw" { return false; }
                attr .= attr.next;
            }
            if text.len > 0 { text.push(44); }
            format(text, "{\"dst\":\"", dst, "\"");
            let gw = value(route, "gw");
            if json::member(route, "gw") {
                if gw.len == 0 || family(dst, gw) == 0 { return false; }
                format(text, ",\"gw\":\"", gw, "\"");
            }
            text.push(125);
            if text.len > 4096 { return false; }
            route .= route.next;
        }
        spec.routes = text[..];
    }
    out = spec;
    return true;
}
fn valid_pool(spec: const PoolSpec&) -> bool {
    if spec.count < 1 || spec.count > 2 || spec.capacity < 1 || spec.capacity > 1024 { return false; }
    for i in spec.count {
        let p = spec.ranges[i];
        if (p.size != 4 && p.size != 16) || p.bits < 1 || p.bits > p.size * 8 - 2 { return false; }
        if i > 0 && p.size == spec.ranges[0].size { return false; }
        let width = p.size * 8 - p.bits;
        if width <= 10 && spec.capacity > (1 << width) - (if p.size == 4 { 3 } else { 2 }) { return false; }
        for j in p.bits..p.size * 8 { if bit(p.bytes, j) { return false; } }
    }
    return true;
}
fn ipam_result(spec: const PoolSpec&, slot: i64) -> u8[>..] {
    if slot < 0 || slot >= spec.capacity || !valid_pool(spec) { return str(""); }
    var result = str("{\"cniVersion\":\"1.0.0\",\"ips\":[");
    for i in spec.count {
        if i > 0 { result.push(44); }
        var addr = spec.ranges[i];
        let gw = subnet_text(addr, true);
        let ip, _, _ = split_once(gw, 47);
        addr.bytes[addr.size - 1] |= (slot + 2) as! u8;
        addr.bytes[addr.size - 2] |= ((slot + 2) >> 8) as u8;
        format(result, "{\"address\":\"", subnet_text(addr, false), "\",\"gateway\":\"", ip, "\"}");
    }
    format(result, "],\"routes\":[", spec.routes, "]}");
    return result;
}

// Transaction over an immutable snapshot. The on-disk form is a scope header,
// slot/owner records and a terminator, so a short read cannot free a lease.
fn ipam_change(spec: const PoolSpec&, cmd: const u8[:], id: const u8[:], iface: const u8[:], prior: const u8[:], updated: u8[>..]&, reply: u8[>..]&) -> i64 {
    if cmd != "ADD" && cmd != "DEL" && cmd != "CHECK" { return 27; }
    if !safe_part(id, 128) || !safe_part(iface, 15) || !safe_part(spec.name, 128) { return 27; }
    if !valid_pool(spec) { return 27; }
    var header = str("KIP1 ", spec.name);
    for i in spec.count {
        let p = spec.ranges[i];
        format(header, " ", subnet_text(p, false));
    }
    header.push(10);
    var used:   bool[1024]     = [false; 1024];
    var owners: u8[..144][>..] = [];
    var next = str(header); var slot = -1;
    let owner = str(id, " ", iface);
    if prior.len > 0 {
        if prior.len > 160000 || !starts_with(prior, header) || !ends_with(prior, "END\n") || prior.len < header.len + 4 { return 28; }
        var records = prior[header.len..prior.len - 4];
        while records.len > 0 {
            let line, rest, terminated = split_once(records, 10);
            let raw, who, has = split_once(line, 32);
            let container, dev, pair = split_once(who, 32);
            let n, ok = parse_int(raw);
            if !terminated || !has || !pair || !ok || n < 0 || n >= spec.capacity || raw != str(n) || used[n] { return 28; }
            if !safe_part(container, 128) || !safe_part(dev, 15) { return 28; }
            for existing in owners { if existing[..] == who { return 28; } }
            owners.push(who);
            used[n] = true;
            if who == owner[..] { slot = n; }
            if cmd != "DEL" || who != owner[..] { format(next, line, "\n"); }
            records = rest;
        }
    }
    if cmd == "CHECK" && slot < 0 { return 29; }
    if cmd == "ADD" && slot < 0 {
        for i in spec.capacity { if !used[i] { slot = i; break; } }
        if slot < 0 { return 30; }
        format(next, slot, " ", owner, "\n");
    }
    next.append("END\n");
    updated.clear(); updated.append(next);
    reply.clear();
    if cmd == "ADD" { reply.append(ipam_result(spec, slot)); }
    return 0;
}
fn ipam_run(root: const u8[:], body: u8[:], cmd: const u8[:], id: const u8[:], iface: const u8[:], reply: u8[>..]&, wait_ms: i64 = 3000) -> i64 {
    var spec = PoolSpec { .. };
    if !ipam_spec(body, spec) || wait_ms < 0 || wait_ms > 30000 { return 27; }
    if root.len == 0 || root.len > 3600 || contains(root, 0) || stat_kind(root, false) != 2 { return 31; }
    let path = str(root, "/", spec.name, ".leases"); let lock = str(path, ".lock");
    let until = clock_ns() + wait_ms * 1000000;
    let token = str("pid-", getpid());
    while !symlink(token, lock) {
        if clock_ns() >= until { return 32; }
        sleep_ms(2);
    }
    defer delete_file(lock);
    var data = str(""); var result = str(""); var next = str("");
    let kind = stat_kind(path, false);
    if kind != 0 {
        if kind != 1 || stat_size(path, false) > 160000 || !read_file(path, data) || data.len == 0 { return 31; }
    }
    let status = ipam_change(spec, cmd, id, iface, data, next, result);
    if status != 0 { return status; }
    if cmd != "CHECK" && data[..] != next[..] && (kind != 0 || cmd == "ADD") {
        if !write_file_atomic(path, next) { return 31; }
    }
    reply.clear(); reply.append(result);
    return 0;
}

// CNI meta-plugin for the K3s bridge profile. Only the bridge and K IPAM
// destinations are supported. Configuration never selects an executable path.
struct FlannelPlan {
    name:    u8[..128] = "", bridge: u8[..15] = "cni0", flags: i64 = 1,
    sandbox: u8[..512] = "", ranges: SubnetFile = SubnetFile { .. },
}
fn flannel_input(body: u8[:], cmd: const u8[:], out: FlannelPlan&) -> bool {
    if body.len == 0 || body.len > 65536 || (cmd != "ADD" && cmd != "DEL" && cmd != "CHECK") { return false; }
    var nodes: json::Node[>..] = []; var decoded = str("");
    let root, err = json::parse(body, nodes, decoded);
    if err.len != 0 || !unique_object(root) || value(root, "cniVersion") != "1.0.0" || value(root, "type") != "k-flannel" { return false; }
    let name = value(root, "name"); if !safe_part(name, 128) { return false; }
    var next = FlannelPlan { name: name, .. };
    // DEL and CHECK consume the original plan even if current options changed.
    if cmd != "ADD" { out = next; return true; }
    if json::member(root, "subnetFile") || json::member(root, "dataDir") || json::member(root, "prevResult") { return false; }
    let ipam = json::member(root, "ipam");
    if ipam {
        if !unique_object(ipam) || value(ipam, "type") != "k-ipam" { return false; }
        let entry = ipam.first;
        guard entry else { return false; }
        if entry.next { return false; }
    }
    let delegate = json::member(root, "delegate");
    if delegate {
        if !unique_object(delegate) { return false; }
        var item = delegate.first;
        while item {
            if item.key == "bridge" {
                let br = value(delegate, "bridge");
                if !safe_part(br, 15) { return false; }
                next.bridge = br;
            } else if item.key == "type" {
                if value(delegate, "type") != "bridge" { return false; }
            } else {
                let yes, ok = json::as_bool(item);
                if !ok { return false; }
                if item.key == "isGateway" { if !yes { next.flags -= 1; } }
                else if item.key == "isDefaultGateway" { if yes { next.flags += 2; } }
                else if item.key == "hairpinMode" { if yes { next.flags += 4; } }
                else if item.key == "forceAddress" { if yes { next.flags += 8; } }
                else { return false; }
            }
            item .= item.next;
        }
    }
    out = next; return true;
}
fn flannel_ranges(text: const u8[:], out: SubnetFile&) -> bool {
    var cfg = cni_dotenv::Config { .. }; var err = cni_dotenv::Error { .. };
    if cni_dotenv::replace_env(cfg, text, err) != 0 { return false; }
    return decode_subnets(cni_dotenv::lookup(cfg, "FLANNEL_NETWORK"), cni_dotenv::lookup(cfg, "FLANNEL_SUBNET"),
        cni_dotenv::lookup(cfg, "FLANNEL_IPV6_NETWORK"), cni_dotenv::lookup(cfg, "FLANNEL_IPV6_SUBNET"),
        cni_dotenv::lookup(cfg, "FLANNEL_MTU"), cni_dotenv::lookup(cfg, "FLANNEL_IPMASQ"), out) == 0;
}
fn valid_flannel(plan: const FlannelPlan&, text: u8[>..]&) -> bool {
    if !safe_part(plan.name, 128) || !safe_part(plan.bridge, 15) || plan.flags < 0 || plan.flags > 15 { return false; }
    return encode_subnets(plan.ranges, text) == 0;
}
fn valid_sandbox(ns: const u8[:]) -> bool {
    return ns.len > 1 && ns.len <= 512 && ns[0] == 47 && !contains(ns, 0) && !contains(ns, 10) && !contains(ns, 13);
}
fn flannel_record(plan: const FlannelPlan&, id: const u8[:], iface: const u8[:], out: u8[>..]&) -> bool {
    if !safe_part(id, 128) || !safe_part(iface, 15) || !valid_sandbox(plan.sandbox) { return false; }
    var text = str(""); if !valid_flannel(plan, text) { return false; }
    out.clear();
    format(out, "KFL1 ", plan.name, " ", id, " ", iface, " ", plan.bridge, " ", plan.flags, "\n", plan.sandbox, "\n", text);
    return true;
}
fn flannel_restore(data: const u8[:], name: const u8[:], id: const u8[:], iface: const u8[:], out: FlannelPlan&) -> bool {
    let head, tail, has = split_once(data, 10);
    let ns, body, complete = split_once(tail, 10);
    if !complete || !valid_sandbox(ns) { return false; }
    let tag = str("KFL1 ", name, " ", id, " ", iface, " ");
    if !has || !starts_with(head, tag) || !safe_part(name, 128) { return false; }
    let bridge, raw, pair = split_once(head[tag.len..], 32);
    let flags, ok = parse_int(raw);
    if !pair || !ok || !safe_part(bridge, 15) { return false; }
    var next = FlannelPlan { name: name, bridge: bridge, flags: flags, sandbox: ns, .. };
    var canonical = str("");
    if !flannel_ranges(body, next.ranges) || !flannel_record(next, id, iface, canonical) || data != canonical[..] { return false; }
    out = next; return true;
}
fn bridge_config(plan: const FlannelPlan&, out: u8[>..]&) -> bool {
    var text = str("");
    if !valid_flannel(plan, text) { return false; }
    let s = plan.ranges;
    var data = str("{\"cniVersion\":\"1.0.0\",\"type\":\"bridge\",\"name\":\"", plan.name, "\",\"bridge\":\"", plan.bridge, "\",\"mtu\":", s.mtu);
    format(data, ",\"ipMasq\":", if s.ipmasq { "false" } else { "true" });
    let keys = ["isGateway", "isDefaultGateway", "hairpinMode", "forceAddress"];
    for i in 4 {
        format(data, ",\"", keys[i], "\":", if (plan.flags & (1 << i)) != 0 { "true" } else { "false" });
    }
    data.append(",\"ipam\":{\"type\":\"k-ipam\",\"ranges\":[");
    if s.subnet4.len > 0 { format(data, "[{\"subnet\":\"", s.subnet4, "\"}]"); }
    if s.subnet4.len > 0 && s.subnet6.len > 0 { data.push(44); }
    if s.subnet6.len > 0 { format(data, "[{\"subnet\":\"", s.subnet6, "\"}]"); }
    data.append("],\"routes\":[");
    if s.network4.len > 0 { format(data, "{\"dst\":\"", s.network4, "\"}"); }
    if s.network4.len > 0 && s.network6.len > 0 { data.push(44); }
    if s.network6.len > 0 { format(data, "{\"dst\":\"", s.network6, "\"}"); }
    data.append("]}}");
    out.clear(); out.append(data); return true;
}
fn bridge_address(subnet: const u8[:], addr: const u8[:], gateway: const u8[:]) -> bool {
    if subnet.len == 0 { return addr.len == 0 && gateway.len == 0; }
    var p = Prefix { .. };
    if !prefix(subnet, p) { return false; }
    let host, mask, has = split_once(addr, 47);
    var bytes: u8[16] = [0; 16];
    let n = cni_ip::parse(host, bytes);
    if !has || mask != str(p.bits) || !usable(p, bytes, n) { return false; }
    var gw: u8[16] = [0; 16];
    if cni_ip::parse(gateway, gw) != n { return false; }
    p.bytes[n - 1] |= 1;
    return gw[..n] == p.bytes[..n] && bytes[..n] != gw[..n];
}
fn bridge_result(plan: const FlannelPlan&, result: const u8[:], ns: const u8[:], iface: const u8[:]) -> bool {
    var a = Attachment { .. };
    return ns == plan.sandbox[..] && connect_network(result, ns, iface, a) == 0 && bridge_address(plan.ranges.subnet4, a.ipv4, a.gateway4) && bridge_address(plan.ranges.subnet6, a.ipv6, a.gateway6);
}
fn bridge_check(plan: const FlannelPlan&, body: const u8[:], ns: const u8[:], iface: const u8[:], out: u8[>..]&) -> bool {
    var r = json::reader(body); var prev = str("");
    json::each_member(r) { key =>
        let start = r.pos; json::skip(r);
        if key == "prevResult" { prev.append(body[start..r.pos]); }
    };
    if !json::finish(r) || !bridge_result(plan, prev, ns, iface) { return false; }
    var data = str("");
    if !bridge_config(plan, data) { return false; }
    out.clear(); out.append(data[..data.len - 1]); format(out, ",\"prevResult\":", prev, "}");
    return true;
}
fn bridge_call(data: const u8[:], reply: u8[>..]&) -> i64 {
    let child = proc_spawn_ex("/opt/cni/bin/bridge\0\0", "", "", true, data, true, false);
    if child <= 0 { return 36; }
    defer proc_close(child);
    var result = str(""); let until = clock_ns() + 15000000000;
    loop {
        let flags = proc_poll(child, 25);
        for i in 8 { if proc_read_out(child, result, 8192) <= 0 { break; } }
        if flags < 0 || clock_ns() >= until || result.len > 1048576 {
            proc_kill(child, 9); proc_wait(child); return 37;
        }
        if (flags & 4) != 0 { break; }
    }
    while result.len <= 1048576 && proc_read_out(child, result, 8192) > 0 {}
    let status = proc_wait(child);
    if result.len > 1048576 { return 37; }
    if status != 0 { write_stderr(result); return 36; }
    reply.clear(); reply.append(result); return 0;
}
fn flannel_run(body: u8[:], reply: u8[>..]&) -> i64 {
    var cmd = str(""); var id = str(""); var iface = str(""); var ns = str("");
    env("CNI_COMMAND", cmd); env("CNI_CONTAINERID", id); env("CNI_IFNAME", iface); env("CNI_NETNS", ns);
    var plan = FlannelPlan { .. };
    if !flannel_input(body, cmd, plan) || !safe_part(id, 128) || !safe_part(iface, 15) { return 33; }
    if (cmd[..] != "DEL" || ns.len != 0) && !valid_sandbox(ns) { return 33; }
    let root = "/var/lib/cni/k-flannel";
    let dir = str(root, "/", plan.name);
    if stat_kind(root, false) != 2 || !make_dir(dir) || stat_kind(dir, false) != 2 { return 39; }
    let path = str(dir, "/", id, "@", iface);
    let lock = str(path, ".lock");
    if !symlink(str("pid-", getpid()), lock) { return 32; }
    defer delete_file(lock);
    let kind = stat_kind(path, false);
    var record = str(""); var request = str(""); var result = str("");
    if cmd[..] == "ADD" {
        if kind != 0 { return 34; }
        plan.sandbox = ns[..];
        let file = "/run/flannel/subnet.env"; var text = str("");
        if stat_kind(file, false) != 1 || stat_size(file, false) > 65536 || !read_file(file, text) || !flannel_ranges(text, plan.ranges) { return 25; }
        if !flannel_record(plan, id, iface, record) || !bridge_config(plan, request) { return 33; }
        if !write_file_atomic(path, record) { return 39; }
    } else {
        if kind == 0 && cmd[..] == "DEL" { reply.clear(); return 0; }
        if kind != 1 || stat_size(path, false) > 1024 || !read_file(path, record) || !flannel_restore(record, plan.name, id, iface, plan) { return 35; }
        if ns.len != 0 && ns[..] != plan.sandbox[..] { return 35; }
        if cmd[..] == "CHECK" {
            if !bridge_check(plan, body, ns, iface, request) { return 38; }
        } else if !bridge_config(plan, request) { return 35; }
    }
    let status = bridge_call(request, result);
    if status != 0 { return status; }
    if cmd[..] == "DEL" && !delete_file(path) { return 39; }
    if cmd[..] == "ADD" && !bridge_result(plan, result, ns, iface) { return 38; }
    reply.clear(); reply.append(result); return 0;
}
