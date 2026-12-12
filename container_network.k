namespace container_network;
import std;
import net;
import binary;
import json;
import .internal.network_val;
import .internal.cni_ip;
struct Attachment { index: i64 = -1, ipv4: u8[..64] = "", ipv6: u8[..64] = "", gateway4: u8[..64] = "", gateway6: u8[..64] = "" }
fn network_diagnostic(rc: i64) -> const u8[:] {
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

struct RouteNode { lease: Lease = Lease { .. }, uid: u8[..128] = "", active: bool = false }
struct RouteStream {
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
fn value(obj: json::Node?, key: const u8[:]) -> const u8[:] {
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
fn flannel_node(obj: json::Node?, meta: json::Node?, size: i64, out: RouteNode&) -> bool {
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
    if value(annotations, marked) != "true" || value(annotations, backend) != "host-gw" { return true; }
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
        if !flannel_node(obj, meta, size, row) { return 11; }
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
    var next = RouteStream { table: out.table, version: value(meta, "resourceVersion"), .. };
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
    if (request.len != 60 && request.len != 84) || reply.len < 36 || binary::u32le(request, 0) != request.len || binary::u32le(reply, 0) != reply.len || binary::u16le(reply, 4) != 2 { return 14; }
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
