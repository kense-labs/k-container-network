import os;
import std;
import container_network from "..";
fn law(index: i64, expected: bool, actual: bool, post: bool) {
    print(index, " ", if expected { 1 } else { 0 }, " ", if actual { 1 } else { 0 }, " ", if post { 1 } else { 0 });
}
fn main() {
    let ips = ["10.42.0.2", "fd00::2", "10.42.0.256", "ff::1::2"];
    let widths = [0, 24, 32, 33, 64, 128, 129]; let gws = ["10.42.0.1", "fd00::1", "invalid"];
    var n = 0;
    for i in 4 { for w in 7 { for g in 3 { for issue in 4 {
        let id = if issue == 1 { 0 } else { if issue == 2 { 2 } else { 1 } };
        let addr = str(ips[i], "/", widths[w]);
        let row = str("{\"interface\":", id, ",\"address\":\"", addr, "\",\"gateway\":\"", gws[g], "\"}");
        var doc = str("{\"cniVersion\":\"1.0.0\",\"interfaces\":[{\"name\":\"cni0\"},{\"name\":\"eth0\",\"sandbox\":\"/ns\"}],\"ips\":[", row);
        if issue == 3 { doc.push(44); doc.append(row); } doc.append("]}");
        let ok = issue == 0 && ((i == 0 && w <= 2 && g == 0) || (i == 1 && w <= 5 && g == 1));
        var out = container_network::Attachment { .. }; out.index = 77;
        let rc = container_network::connect_network(doc, "/ns", "eth0", out);
        let post = if ok { out.index == 1 && (if i == 0 { out.ipv4[..] == addr[..] && out.gateway4[..] == gws[g] } else { out.ipv6[..] == addr[..] && out.gateway6[..] == gws[g] }) } else { out.index == 77 && out.ipv4.len == 0 && out.ipv6.len == 0 };
        law(n, ok, rc == 0, post); n += 1;
    } } } }
    let local = container_network::Lease { "self", "10.42.1.0/24", "192.0.2.1" };
    let current = container_network::Lease { "old", "10.42.5.0/24", "192.0.2.5" };
    let seed = [current];
    var prior = container_network::GatewayTable { .. };
    assert(container_network::replace_gateways(2, "10.42.0.0/16", "192.0.2.0/24", local, seed, prior) == 0);
    let subnets = ["10.42.2.0/24", "10.42.3.128/25", "10.42.1.0/25", "10.42.0.0/23", "10.42.2.1/24", "10.43.2.0/24", "10.42.0.0/16", "fd42::/64"];
    let hops = ["192.0.2.2", "192.0.2.254", "192.0.2.1", "192.0.2.0", "192.0.2.255", "192.0.3.2", "fd00::1", "bad"];
    let names = ["worker", "self", "bad..name", "-x"];
    for i in 768 {
        let s = i % 8;
        let h = i / 8 % 8;
        let m = i / 64 % 4;
        let serial = i / 256 + 1;
        let rows = [container_network::Lease { names[m], subnets[s], hops[h] }];
        var table = prior;
        let rc = container_network::replace_gateways(serial, "10.42.0.0/16", "192.0.2.0/24", local, rows, table);
        let ok = s < 2 && h < 2 && m == 0 && serial == 3;
        let old = table.count == 1 && table.serial == 2 && table.rows[0].node[..] == "old" && table.rows[0].via[..] == "192.0.2.5";
        let updated = table.count == 1 && table.serial == 3 && table.rows[0].node[..] == "worker" && table.rows[0].via[..] == hops[h] && table.rows[0].subnet[..] == subnets[s];
        law(336 + i, ok, rc == 0, (if ok { updated } else { old }) && (serial == 3 || rc == 6));
    }
    for i in 256 {
        var dest = container_network::Lease { "old-value", .. };
        let actual = container_network::gateway_for(prior, str("10.42.5.", i), dest);
        let expected = i > 0 && i < 255;
        law(1104 + i, expected, actual, if expected { dest.via[..] == "192.0.2.5" } else { dest.node[..] == "old-value" });
    }

    for i in 32 {
        let a = container_network::Lease { "east", "10.42.2.0/24", "192.0.2.2" };
        var b = container_network::Lease { "west", "10.42.3.0/24", "192.0.2.3" };
        if (i & 1) != 0 { b.node = "east"; }
        if (i & 2) != 0 { b.via = "192.0.2.2"; }
        if (i & 4) != 0 { b.subnet = "10.42.2.128/25"; }
        let rows = [a, b];
        var state = prior;
        let rc = container_network::replace_gateways(3, if (i & 8) == 0 { "10.42.0.0/16" } else { "10.42.0.0/17" }, if (i & 16) == 0 { "192.0.2.0/24" } else { "192.0.2.0/25" }, local, rows, state);
        let post = if i == 0 { state.count == 2 && state.rows[1].node[..] == "west" } else { state.count == 1 && state.serial == 2 && state.rows[0].node[..] == "old" };
        law(1360 + i, i == 0, rc == 0, post && rc == (if i == 0 { 0 } else if i < 8 { 10 } else { 8 }));
    }
    stream_cases();
    receipt_cases();
    overlay_cases();
    dual_cases();
    recovery_cases();
}
fn node(name: const u8[:], uid: const u8[:], subnet: const u8[:], via: const u8[:], backend: const u8[:]) -> u8[>..] {
    return str("{\"kind\":\"Node\",\"apiVersion\":\"v1\",\"metadata\":{\"name\":\"", name, "\",\"uid\":\"", uid, "\",\"resourceVersion\":\"rv-b\",\"annotations\":{\"flannel.alpha.coreos.com/kube-subnet-manager\":\"true\",\"flannel.alpha.coreos.com/backend-type\":\"", backend, "\",\"flannel.alpha.coreos.com/public-ip\":\"", via, "\"}},\"spec\":{\"podCIDR\":\"", subnet, "\"}}");
}
fn stream_cases() {
    let a = node("local", "id-a", "10.42.1.0/24", "192.0.2.1", "host-gw");
    let b = node("peer", "id-b", "10.42.2.0/24", "192.0.2.2", "host-gw");
    var doc = str("{\"kind\":\"NodeList\",\"apiVersion\":\"v1\",\"metadata\":{\"resourceVersion\":\"rv-a\"},\"items\":[", a, ",", b, "]}");
    var initial = container_network::RouteStream { .. };
    assert(container_network::list_nodes(doc, "10.42.0.0/16", "192.0.2.0/24", "local", 0, initial) == 0);
    let ops = ["MODIFIED", "DELETED", "ADDED", "UNKNOWN"];
    let ids = ["id-b", "different", "id-a", ""];
    for i in 512 {
        let op = i % 4;
        let id = i / 4 % 4;
        let bad = (i & 16) != 0;
        let off = (i & 32) != 0;
        let stale = (i & 64) != 0;
        let wrong = (i & 128) != 0;
        let expired = (i & 256) != 0;
        let fresh = node("peer", ids[id], "10.42.2.0/24", if bad { "192.0.3.3" } else { "192.0.2.3" }, if off { "vxlan" } else { "host-gw" });
        var line = str("{\"type\":\"", ops[op], "\",\"object\":", fresh, "}\n");
        var state = initial;
        let rc = container_network::watch_nodes(if stale { 0 } else { 1 }, if wrong { "wrong" } else { "rv-a" }, if expired { 410 } else { 200 }, line, state);
        let allowed = !expired && !wrong && !stale && id == 0 && (op == 1 || (op == 0 && (!bad || off)));
        let removed = op == 1 || off;
        var dest = container_network::Lease { .. };
        let found = container_network::gateway_for(state.table, "10.42.2.2", dest);
        var post = state.version[..] == "rv-a" && state.table.serial == 1 && state.count == 2 && found && dest.via[..] == "192.0.2.2";
        if allowed { post = state.version[..] == "rv-b" && state.table.serial == 2 && state.count == (if op == 1 { 1 } else { 2 }) && (if removed { !found } else { found && dest.via[..] == "192.0.2.3" }); }
        law(1392 + i, allowed, rc == 0, post && state.expired == (expired && !wrong && !stale));
    }
}

fn receipt_cases() {
    let rows = [container_network::Lease { "v4", "10.42.2.0/24", "192.0.2.2" }, container_network::Lease { "v6", "fd42:2::/64", "fd00::2" }];
    for i in 512 {
        let v = i % 2;
        let add = (i & 2) == 0;
        var request = str("");
        assert(container_network::route_message(rows[v], 2, 7, add, request));
        let error = (i & 4) != 0;
        let capped = (i & 8) != 0;
        var reply = str("\x24\x00\x00\x00\x02\x00\x00\x00\x07\x00\x00\x00\x11\x00\x00\x00");
        if capped { reply[7] = 1; }
        reply.append(if error { "\xef\xff\xff\xff" } else { "\x00\x00\x00\x00" });
        if error && !capped { reply.append(request); } else { reply.append(request[..16]); }
        reply[0] = reply.len as u8;
        if (i & 16) != 0 { reply[8] = 6; }
        if (i & 32) != 0 { reply[24] ^= 1; }
        if (i & 64) != 0 { reply[0] ^= 1; }
        if (i & 128) != 0 { reply[4] = 3; }
        if (i & 256) != 0 { reply[16] = 1; reply[17] = 0; reply[18] = 0; reply[19] = 0; }
        let rc = container_network::route_ack(request, reply);
        let expected = if i >= 16 { 14 } else if error { -17 } else { 0 };
        let format = request.len == (if v == 0 { 60 } else { 84 }) && request[4] == (if add { 24 } else { 25 }) && request[6] == 5 && request[7] == (if add { 6 } else { 0 }) && request[16] == (if v == 0 { 2 } else { 10 }) && request[17] == (if v == 0 { 24 } else { 64 });
        law(1904 + i, expected == 0, rc == 0, format && rc == expected);
    }
}

fn overlay_cases() {
    let ids = [0, 1, 2, 16777215, 16777216];
    let texts = ["02:00:00:00:00:01", "FE:01:02:03:04:aB", "03:00:00:00:00:01", "00:00:00:00:00:00", "02-00:00:00:00:01", "02:00:00:00:00:0g", "02:00:00:00:00:0", ""];
    var index = 2416;
    for i in 5 { for j in 5 { for m in 8 { for kind in 3 {
        var mac: u8[6] = [77; 6];
        let doc = str("{\"VNI\":", ids[j], ",\"VtepMAC\":\"", texts[m], "\"", if kind == 0 { "}" } else if kind == 1 { ",\"VNI\":1}" } else { "" });
        let expected = i > 0 && i < 4 && i == j && m < 2 && kind == 0;
        let ok = container_network::vtep_data(doc, ids[i], mac);
        let post = if expected { mac[..] == (if m == 0 { "\x02\x00\x00\x00\x00\x01" } else { "\xfe\x01\x02\x03\x04\xab" }) } else { mac[..] == "MMMMMM" };
        law(index, expected, ok, post);
        index += 1;
    } } } }
    let own = container_network::Vtep { container_network::Lease { "node-1", "10.42.1.0/24", "192.0.2.1" }, [2, 0, 0, 0, 0, 1] };
    let types = [16, 20, 28, 28, 24];
    for op in 5 { for flags in 64 {
        var cfg = container_network::Overlay { parent: 2, device: 101, local: own, cluster: "10.42.0.0/16", link: "192.0.2.0/24", .. };
        var peer = container_network::Vtep { container_network::Lease { "node-2", "10.42.2.0/24", "192.0.2.2" }, [2, 0, 0, 0, 0, 2] };
        let add = (flags & 1) == 0;
        if (flags & 2) != 0 { cfg.device = cfg.parent; }
        if (flags & 4) != 0 { cfg.port = 65536; }
        if (flags & 8) != 0 { peer.mac = own.mac; }
        if (flags & 16) != 0 { peer.lease.subnet = own.lease.subnet; }
        if (flags & 32) != 0 { peer.lease.via = own.lease.via; }
        let expected = (flags & 6) == 0 && (op < 2 || flags < 8);
        var buf = str("");
        let ok = container_network::overlay_message(cfg, peer, op, add, 42, buf);
        var post = buf.len == 0;
        if ok && buf.len >= 32 {
            post = buf[0] == buf.len && buf[4] == types[op] + (flags & 1) && buf[6] == 5 && buf[7] == (if add { 6 } else { 0 }) && buf[8] == 42;
            if op == 2 || op == 3 {
                post = post && buf.len == 48 && buf[16] == (if op == 2 { 7 } else { 2 }) && buf[32..36] == (if op == 2 { "\xc0\x00\x02\x02" } else { "\x0a\x2a\x02\x00" }) && buf[40..46] == peer.mac[..];
            }
            if op == 4 { post = post && buf.len == 60 && buf[24] == 4 && buf[40..44] == "\x0a\x2a\x02\x00" && buf[48] == 101; }
        }
        law(index, expected, ok, post);
        index += 1;
    } }
}

fn dual_cases() {
    var index = 3336;
    let local = container_network::Vtep { container_network::Lease { "one", "fd42:1::/64", "fd00::1" }, [2, 0, 0, 0, 6, 1] };
    let peer = container_network::Vtep { container_network::Lease { "two", "fd42:2::/64", "fd00::2" }, [2, 0, 0, 0, 6, 2] };
    let types = [16, 20, 28, 28, 24];
    let mac = "\x02\x00\x00\x00\x06\x02";
    let underlay = "\xfd\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02";
    let subnet = "\xfd\x42\x00\x02\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00";
    for op in 5 { for flags in 16 { for mtu in [575, 576, 1279, 1280, 1430, 65465, 65466, 65485] {
        var cfg = container_network::Overlay { parent: 2, device: 102, cluster: "fd42::/16", link: "fd00::/64", mtu: mtu, local: local, .. };
        var other = peer;
        let add = (flags & 1) == 0;
        if (flags & 2) != 0 { cfg.link = "192.0.2.0/24"; }
        if (flags & 4) != 0 { other.lease.via = "192.0.2.2"; }
        if (flags & 8) != 0 { other.lease.subnet = "10.42.2.0/24"; }
        let expected = (mtu == 1280 || mtu == 1430 || mtu == 65465) && (flags & 2) == 0 && (op < 2 || flags < 2);
        var msg = str("");
        let ok = container_network::overlay_message(cfg, other, op, add, 127, msg);
        var post = msg.len == 0;
        if ok && msg.len >= 32 {
            post = msg[0] == msg.len && msg[4] == types[op] + (flags & 1) && msg[8] == 127;
            if op == 0 {
                post = post && find(msg, "flannel-v6.1\x00") >= 0 && (!add || find(msg, "\x14\x00\x11\x00\xfd\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01") >= 0);
            }
            if op == 1 { post = post && msg.len == 64 && msg[16] == 10 && msg[17] == 128 && msg[28..32] == "\xfd\x42\x00\x01" && msg[28..44] == msg[48..64]; }
            if op == 2 || op == 3 { post = post && msg.len == 60 && msg[16] == (if op == 2 { 7 } else { 10 }) && msg[32..48] == (if op == 2 { underlay } else { subnet }) && msg[52..58] == mac; }
            if op == 4 { post = post && msg.len == 84 && msg[16] == 10 && msg[17] == 64 && msg[24] == 4 && msg[32..48] == subnet && msg[52..68] == subnet && msg[72] == 102; }
        }
        law(index, expected, ok, post);
        index += 1;
    } } }
    let aliases = ["fd00::2", "FD00::2", "fd00:0:0:0:0:0:0:2", "fd00::0002", "fd00::3", "fd00::1", "192.0.2.2", "::"];
    for i in 8 { for add in [true, false] {
        var state = container_network::Tunnel { spec: container_network::Overlay { parent: 2, device: 102, cluster: "fd42::/16", link: "fd00::/64", mtu: 1430, local: local, .. }, stage: 2, count: 1, .. };
        state.peers[0] = peer; state.steps[0] = 3;
        let other = container_network::Vtep { container_network::Lease { "three", "fd42:3::/64", aliases[i] }, [2, 0, 0, 0, 6, 3] };
        let rc = container_network::tunnel_peer(0, 100, other, add, state);
        law(index, i < 4, rc == 10, rc == (if i < 4 { 10 } else { 15 }) && state.count == 1 && state.steps[0] == 3 && state.sequence == 0 && !state.uncertain && state.peers[0].lease.node[..] == "two");
        index += 1;
    } }
}

fn recovery_cases() {
    var index = 3992;
    let local4 = container_network::Vtep { container_network::Lease { "one", "10.42.1.0/24", "192.0.2.1" }, [2, 0, 0, 0, 0, 1] };
    let local6 = container_network::Vtep { container_network::Lease { "one", "fd42:1::/64", "fd00::1" }, [2, 0, 0, 0, 6, 1] };
    let peer4 = container_network::Vtep { container_network::Lease { "two", "10.42.2.0/24", "192.0.2.2" }, [2, 0, 0, 0, 0, 2] };
    let peer6 = container_network::Vtep { container_network::Lease { "two", "fd42:2::/64", "fd00::2" }, [2, 0, 0, 0, 6, 2] };
    for v6 in [false, true] {
        let cfg = container_network::Overlay { parent: 2, device: 101, owner: "alpha", cluster: if v6 { "fd42::/16" } else { "10.42.0.0/16" }, link: if v6 { "fd00::/64" } else { "192.0.2.0/24" }, local: if v6 { local6 } else { local4 }, .. };
        let peer = if v6 { peer6 } else { peer4 };
        var link = str("");
        assert(container_network::overlay_message(cfg, peer, 0, true, 1, link));
        for flags in 256 {
            var other = cfg;
            if (flags & 1) != 0 { other.owner = "bravo"; }
            if (flags & 2) != 0 { other.device = 102; }
            if (flags & 4) != 0 { other.parent = 4; }
            if (flags & 8) != 0 { other.mtu = 1430; }
            if (flags & 16) != 0 { other.port = 4789; }
            if (flags & 32) != 0 { other.local.mac[5] = 7; }
            if (flags & 64) != 0 { other.local.lease.via = if v6 { "fd00::3" } else { "192.0.2.3" }; }
            var msg = str("");
            assert(container_network::overlay_message(other, peer, 0, true, 2, msg));
            if (flags & 128) != 0 { msg[24] = 0; }
            let ok = container_network::matches_entry(0, link, msg);
            law(index, flags == 0, ok, link[8] == 1 && msg[8] == 2 && cfg.owner[..] == "alpha");
            index += 1;
        }
        for op in 1..5 {
            var want = str("");
            assert(container_network::overlay_message(cfg, peer, op, true, 1, want));
            for flags in 32 {
                var msg = str(want);
                if (flags & 1) != 0 { msg[4] ^= 1; }
                if (flags & 2) != 0 { msg[0] ^= 1; }
                if (flags & 4) != 0 { msg[16] ^= 1; }
                if (flags & 8) != 0 { msg[if op == 1 { 28 } else { 32 }] ^= 1; }
                if (flags & 16) != 0 { msg[if op == 4 { msg.len - 4 } else { 20 }] ^= 1; }
                law(index, flags == 0, container_network::matches_entry(op, want, msg), want[0] == want.len && want[8] == 1);
                index += 1;
            }
        }
    }
    for flags in 128 {
        let done = (flags & 1) != 0;
        var msg = str("\x14\x00\x00\x00\x03\x00\x02\x00\x05\x00\x00\x00\x12\x00\x00\x00\x00\x00\x00\x00");
        if !done { msg[0] = 32; msg[4] = 16; msg.append("\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"); }
        if (flags & 2) != 0 { msg[0] ^= 1; }
        if (flags & 4) != 0 { msg[4] = 2; }
        if (flags & 8) != 0 { msg[6] = 0; }
        if (flags & 16) != 0 { msg[6] |= 16; }
        if (flags & 32) != 0 { msg[8] = 4; }
        if (flags & 64) != 0 { if done { msg[16] = 1; } else { msg[4] = 28; } }
        let rc = container_network::dump_frame(msg, 5, 16);
        law(index, flags < 2, rc != 14, rc == (if flags == 0 { 1 } else if flags == 1 { 0 } else { 14 }));
        index += 1;
    }
    let nets4 = ["", "10.42.0.0/16"]; let nets6 = ["", "fd42::/48"];
    let hosts4 = ["", "10.42.3.1/24", "10.43.3.1/24", "10.42.3.0/24"];
    let hosts6 = ["", "fd42:0:0:3::1/64", "fd43:0:0:3::1/64", "fd42:0:0:3::2/64"];
    let sizes = ["67", "68", "1279", "1280", "1450", "65535", "65536", "-1"];
    let flags = ["true", "false", "1"];
    for a in 2 { for b in 2 { for x in 4 { for y in 4 { for m in 8 { for flag in 3 {
        let expected = a + b > 0 && x == a && y == b && flag < 2 && m >= 1 + 2 * b && m <= 5;
        var state = container_network::SubnetFile { "before", "v4", "prior", "v6", 42, true };
        let status = container_network::decode_subnets(nets4[a], hosts4[x], nets6[b], hosts6[y], sizes[m], flags[flag], state);
        var post = status == 25 && state.network4[..] == "before" && state.network6[..] == "prior" && state.subnet4[..] == "v4" && state.subnet6[..] == "v6" && state.mtu == 42 && state.ipmasq;
        if expected {
            var text = str("prior"); var want = str("");
            if a == 1 { want.append("FLANNEL_NETWORK=10.42.0.0/16\nFLANNEL_SUBNET=10.42.3.1/24\n"); }
            if b == 1 { want.append("FLANNEL_IPV6_NETWORK=fd42::/48\nFLANNEL_IPV6_SUBNET=fd42:0:0:3::1/64\n"); }
            format(want, "FLANNEL_MTU=", sizes[m], "\nFLANNEL_IPMASQ=", flags[flag], "\n");
            post = container_network::encode_subnets(state, text) == 0 && text[..] == want[..];
        }
        law(index, expected, status == 0, post); index += 1;
    } } } } } }
    // Two owners, two pool sizes, every four-step sequence of ADD/CHECK/DEL.
    for pool in 2 {
        let width = if pool == 0 { 30 } else { 29 };
        var req = str("{\"name\":\"demo\",\"cniVersion\":\"1.0.0\",\"ipam\":{\"type\":\"k-ipam\",\"ranges\":[[{\"subnet\":\"10.1.0.0/", width, "\"}],[{\"subnet\":\"fd00::/126\"}]]}}");
        var spec = container_network::PoolSpec { .. };
        assert(container_network::ipam_spec(req, spec));
        for trace in 1296 {
            var current = str(""); var actual = false; var expected = false; var post = spec.capacity == pool + 1;
            var code = trace; var slots: i64[2] = [-1; 2];
            for step in 4 {
                let owner = code % 2; let op = (code / 2) % 3; code = code / 6;
                let command = if op == 0 { "ADD" } else if op == 1 { "CHECK" } else { "DEL" };
                var want = 0;
                if op == 0 && slots[owner] < 0 {
                    let first = if slots[1 - owner] == 0 { 1 } else { 0 };
                    if first > pool { want = 30; } else { slots[owner] = first; }
                }
                if op == 1 && slots[owner] < 0 { want = 29; }
                if op == 2 { slots[owner] = -1; }
                var next = str("prior"); var reply = str("saved");
                let status = container_network::ipam_change(spec, command, str("id", owner), "eth0", current, next, reply);
                actual = status == 0; expected = want == 0;
                if status != want { post = false; }
                if status == 0 {
                    if op == 0 {
                        let offset = slots[owner] + 2;
                        let result = str("{\"cniVersion\":\"1.0.0\",\"ips\":[{\"address\":\"10.1.0.", offset, "/", width, "\",\"gateway\":\"10.1.0.1\"},{\"address\":\"fd00::", offset, "/126\",\"gateway\":\"fd00::1\"}],\"routes\":[]}");
                        if reply[..] != result[..] { post = false; }
                    } else if reply.len != 0 { post = false; }
                    current.clear(); current.append(next);
                } else if next[..] != "prior" || reply[..] != "saved" { post = false; }
                for who in 2 {
                    let marker = str(" id", who, " eth0\n");
                    if (find(current, marker) >= 0) != (slots[who] >= 0) { post = false; }
                    if slots[who] >= 0 && find(current, str("\n", slots[who], marker)) < 0 { post = false; }
                }
            }
            law(index, expected, actual, post); index += 1;
        }
    }
    // Construct wire records independently, including mismatched attachment identities.
    for flags in 16 { for families in 3 { for masq in 2 { for fault in 8 {
        var text = str("KFL1 cbr0 abc eth0 cni0 ", flags, "\n/run/netns/demo\n");
        if families != 1 { text.append("FLANNEL_NETWORK=10.42.0.0/16\nFLANNEL_SUBNET=10.42.1.1/24\n"); }
        if families != 0 { text.append("FLANNEL_IPV6_NETWORK=fd42::/48\nFLANNEL_IPV6_SUBNET=fd42:0:0:2::1/64\n"); }
        format(text, "FLANNEL_MTU=1450\nFLANNEL_IPMASQ=", if masq == 0 { "false" } else { "true" }, "\n");
        if fault == 4 { text.push(10); }
        if fault == 5 { text[0] = 88; }
        if fault == 6 { text[find(text, "/run/")] = 46; }
        if fault == 7 { text.append("FLANNEL_MTU=1451\n"); }
        var plan = container_network::FlannelPlan { name: "prior", flags: 99, .. };
        let ok = container_network::flannel_restore(text, if fault == 1 { "other" } else { "cbr0" }, if fault == 2 { "replacement" } else { "abc" }, if fault == 3 { "eth1" } else { "eth0" }, plan);
        var post = plan.name[..] == "prior" && plan.flags == 99;
        if ok {
            var wire = str("");
            post = plan.flags == flags && plan.sandbox[..] == "/run/netns/demo" && container_network::bridge_config(plan, wire);
            let fields = ["isGateway", "isDefaultGateway", "hairpinMode", "forceAddress"];
            for j in 4 {
                let expected = if ((flags >> j) & 1) == 1 { "true" } else { "false" };
                if find(wire, str("\"", fields[j], "\":", expected)) < 0 { post = false; }
            }
            if find(wire, if masq == 0 { "\"ipMasq\":true" } else { "\"ipMasq\":false" }) < 0 { post = false; }
            if (find(wire, "10.42.1.0/24") >= 0) != (families != 1) || (find(wire, "fd42:0:0:2::/64") >= 0) != (families != 0) { post = false; }
        }
        law(index, fault == 0, ok, post); index += 1;
    } } } }
    let file = str("subnet-", random_seed());
    for i in 16 {
        let present = i % 2 == 1;
        let mode: i32 = if i % 4 < 2 { 384 } else { 416 };
        if present { assert(write_file(file, "prior") && chmod(file, mode)); }
        var cfg = container_network::SubnetFile { "10.42.0.0/16", "10.42.1.0/24", "", "", 1450, true };
        if i >= 8 { cfg.mtu = 0; }
        if i % 8 >= 4 { cfg.subnet4 = "10.43.1.0/24"; }
        let rc = container_network::save_subnets(file, cfg);
        var content = str("");
        let expect = i < 4;
        var state = stat_kind(file, false) == 0;
        if present || expect {
            state = read_file(file, content) && stat_mode(file, false) == (if present { mode } else { 420 });
            if expect { state = state && starts_with(content, "FLANNEL_NETWORK=10.42.0.0/16"); }
            else { state = state && content[..] == "prior"; }
        }
        law(index, expect, rc == 0, state); index += 1;
        if stat_kind(file, false) == 1 { assert(delete_file(file)); }
    }
}
