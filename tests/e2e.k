import os;
import net;
import std;
import container_network from "..";
import container_network.internal.network_val;
fn main() {
    let av = args();
    if av.len == 3 && (av[1] == "--recover-srv" || av[1] == "--dump-128" || av[1] == "--ack-tunnel") {
        net_child(av[1], av[2]);
        return;
    }
    flannel_checks();
    ipam_checks();
    subnet_checks();
    gateway_checks();
    stream_checks();
    kernel_checks();
    vxlan_checks();
    dual_checks();
    recovery_checks();
    let doc = """
    {"cniVersion":"1.0.0","interfaces":[{"name":"cni0"},{"name":"eth0","sandbox":"/run/netns/a"},{"name":"eth0","sandbox":"/run/netns/b"}],
    "ips":[{"interface":2,"address":"10.42.1.2/24"},{"interface":1,"address":"fd00::2/64","gateway":"fd00::1"},{"interface":1,"address":"10.42.0.2/24","gateway":"10.42.0.1"}]}
    """;
    var a = container_network::Attachment { .. }; var b = container_network::Attachment { .. };
    assert(container_network::connect_network(doc, "/run/netns/a", "eth0", a) == 0 && a.index == 1 && a.ipv6[..] == "fd00::2/64" && a.gateway4[..] == "10.42.0.1");
    assert(container_network::connect_network(doc, "/run/netns/b", "eth0", b) == 0 && b.index == 2 && b.ipv6.len == 0);
    assert(container_network::connect_network(doc, "/run/netns/x", "eth0", a) == 2 && a.index == 1);
    assert(container_network::disconnect(a) && !container_network::disconnect(a) && b.ipv4[..] == "10.42.1.2/24");
    assert(container_network::connect_network(doc, "/run/netns/a", "eth0", a) == 0 && a.gateway6[..] == "fd00::1");
    extra_network_checks(av[0]);
    print("E2E OK");
}
fn net_child(mode: const u8[:], port_s: const u8[:]) {
    let port, ok = parse_int(port_s); assert(ok);
    let l = net::listen_tcp("127.0.0.1", port as i32); assert(l > 0); defer net::close(l);
    write_stderr("READY\n");
    let peer = net::accept(l, 5000); assert(peer > 0); defer net::close(peer);
    let local = container_network::Vtep { container_network::Lease { "me", "10.42.1.0/24", "192.0.2.1" }, [2, 0, 0, 0, 0, 1] };
    let remote = container_network::Vtep { container_network::Lease { "peer", "10.42.2.0/24", "192.0.2.2" }, [2, 0, 0, 0, 0, 2] };
    let cfg = container_network::Overlay { parent: 2, device: 101, owner: "alpha", cluster: "10.42.0.0/16", link: "192.0.2.0/24", local: local, .. };
    if mode == "--ack-tunnel" {
        loop {
            var req = str("");
            while req.len < 16 { let n = net::read(peer, req, 16 - req.len); if n <= 0 { return; } }
            let b0: i64 = req[0]; let b1: i64 = req[1]; let b2: i64 = req[2];
            let total = b0 + b1 * 256 + b2 * 65536;
            while req.len < total { let n = net::read(peer, req, total - req.len); if n <= 0 { return; } }
            let ack = str("\x24\x00\x00\x00\x02\x00\x00\x01", req[8..12], "\x12\x00\x00\x00\x00\x00\x00\x00", req[..16]);
            if !net::write_all(peer, ack) { return; }
        }
    }
    if mode == "--dump-128" {
        var req = str(""); net::read(peer, req, 64);
        var frame = str(""); assert(container_network::overlay_message(cfg, local, 0, true, 1, frame));
        frame[6] = 2; frame[7] = 0; frame[20] = 99;
        for i in 129 {
            if !net::write_all(peer, frame) { break; }
            sleep_ms(2);
        }
        return;
    }
    let req_sizes = [32, 24, 28, 28, 28];
    for op in 5 {
        var req = str("");
        while req.len < req_sizes[op] { let n = net::read(peer, req, req_sizes[op] - req.len); if n <= 0 { return; } }
        var msg = str("");
        let target = if op < 2 { local } else { remote };
        assert(container_network::overlay_message(cfg, target, op, true, op + 1, msg));
        msg[6] = 2; msg[7] = 0;
        var end = str("\x14\x00\x00\x00\x03\x00\x02\x00\x01\x00\x00\x00\x33\x00\x00\x00\x00\x00\x00\x00");
        end[8] = (op + 1) as u8;
        assert(net::write_all(peer, str(msg, end)));
    }
}
fn extra_network_checks(exe: const u8[:]) {
    // 1. Exercise network_val branches.
    var vp = network_val::Pool { .. };
    let rich = "{\"a\":null,\"b\":true,\"c\":false,\"d\":-7,\"e\":1.5,\"f\":1.0,\"g\":[],\"h\":[1,2],\"i\":{},\"s\":\"\\\"\\\\\\/\\b\\f\\n\\r\\t\\u0041\\u00e9\\u4e2d\\uD83D\\uDE00\"}";
    let rid, rerr = network_val::parse_json(vp, rich);
    assert(rid >= 0 && rerr.len == 0);
    let bads = ["", "\"", "\"\\", "\"\\x\"", "\"\\u12\"", "\"\\uGGGG\"", "\"\x01\"", "{1}", "{\"a\"1}", "{\"a\":1", "{\"a\":1 2}", "{\"a\":@}", "[1", "[1 2]", "[@]", "-", "@", "1 2"];
    for b in bads { let bid, berr = network_val::parse_json(vp, b); assert(bid < 0 && berr.len > 0); }
    let dup_id, dup_err = network_val::parse_json(vp, "{\"a\":1,\"a\":2}"); assert(dup_id >= 0 && dup_err.len == 0);
    let empty_sp = network_val::intern(vp, ""); assert(empty_sp.len == 0);
    assert(network_val::as_str(vp, rid).len == 0 && network_val::as_str(vp, -1).len == 0);
    let harr = network_val::obj_get(vp, rid, "h");
    assert(network_val::arr_get(vp, harr, 1) >= 0 && network_val::arr_get(vp, harr, 99) == -1 && network_val::arr_get(vp, -1, 0) == -1);
    // 2. cni_dotenv quoted value, pod_range fallback to podCIDR, publish_nodes missing local, watch_nodes invalid event.
    var fr = container_network::SubnetFile { .. };
    assert(container_network::flannel_ranges("FLANNEL_NETWORK=\"10.42.0.0/16\"\nFLANNEL_SUBNET=10.42.1.1/24\nFLANNEL_MTU=1450\nFLANNEL_IPMASQ=true\n", fr));
    let single_cidr_node = "{\"apiVersion\":\"v1\",\"kind\":\"Node\",\"metadata\":{\"name\":\"me\",\"uid\":\"u1\",\"resourceVersion\":\"1\",\"annotations\":{\"flannel.alpha.coreos.com/kube-subnet-manager\":\"true\",\"flannel.alpha.coreos.com/backend-type\":\"host-gw\",\"flannel.alpha.coreos.com/public-ip\":\"192.0.2.1\"}},\"spec\":{\"podCIDR\":\"10.42.1.0/24\"}}";
    var rs = container_network::RouteStream { .. };
    assert(container_network::list_nodes(str("{\"apiVersion\":\"v1\",\"kind\":\"NodeList\",\"metadata\":{\"resourceVersion\":\"1\"},\"items\":[", single_cidr_node, "]}"), "10.42.0.0/16", "192.0.2.0/24", "me", 0, rs) == 0);
    var rs0 = container_network::RouteStream { .. };
    assert(container_network::list_nodes("{\"apiVersion\":\"v1\",\"kind\":\"NodeList\",\"metadata\":{\"resourceVersion\":\"1\"},\"items\":[]}", "10.42.0.0/16", "192.0.2.0/24", "me", 0, rs0) == 8);
    var rs_del = rs;
    assert(container_network::list_nodes("{\"apiVersion\":\"v1\",\"kind\":\"NodeList\",\"metadata\":{\"resourceVersion\":\"2\"},\"items\":[]}", "10.42.0.0/16", "192.0.2.0/24", "me", 1, rs_del) == 0 && !rs_del.local_ready);
    assert(container_network::watch_nodes(1, "1", 200, "{\"type\":\"ERROR\",\"object\":{\"code\":500}}\n", rs) == 11);
    assert(container_network::watch_nodes(1, "1", 200, "{\"type\":\"LIST\",\"object\":{}}\n", rs) == 11);
    // 3. sync_routes delete, vtep_data hex a-f/A-F/bad, stream_vtep missing, overlay_message op=1, tunnel_peer add+del, sync_tunnel add+del.
    var mac: u8[6] = [0; 6];
    assert(container_network::vtep_data("{\"VNI\":1,\"VtepMAC\":\"02:ab:CD:00:00:02\"}", 1, mac) && mac[1] == 0xab && mac[2] == 0xcd);
    assert(!container_network::vtep_data("{\"VNI\":1,\"VtepMAC\":\"02:zz:00:00:00:02\"}", 1, mac));
    var tmp_v = container_network::Vtep { .. };
    assert(!container_network::stream_vtep(rs, "nobody", tmp_v));
    let local = container_network::Vtep { container_network::Lease { "me", "10.42.1.0/24", "192.0.2.1" }, [2, 0, 0, 0, 0, 1] };
    let remote = container_network::Vtep { container_network::Lease { "peer", "10.42.2.0/24", "192.0.2.2" }, [2, 0, 0, 0, 0, 2] };
    let cfg = container_network::Overlay { parent: 2, device: 101, owner: "alpha", cluster: "10.42.0.0/16", link: "192.0.2.0/24", local: local, .. };
    var om1 = str(""); assert(container_network::overlay_message(cfg, local, 1, true, 1, om1));
    assert(container_network::matches_entry(1, om1, om1));
    var om2 = str(""); assert(container_network::overlay_message(cfg, remote, 2, true, 1, om2));
    assert(container_network::matches_entry(2, om2, om2));
    var om3 = str(""); assert(container_network::overlay_message(cfg, remote, 3, true, 1, om3));
    assert(container_network::matches_entry(3, om3, om3));
    var om4 = str(""); assert(container_network::overlay_message(cfg, remote, 4, true, 1, om4));
    assert(container_network::matches_entry(4, om4, om4));
    let l = net::listen_tcp("127.0.0.1", 0); assert(l > 0); defer net::close(l);
    // sync_routes delete path:
    {
        let fd = net::connect_tcp("127.0.0.1", net::local_port(l), 1000);
        let peer = net::accept(l, 1000); assert(fd > 0 && peer > 0); defer net::close(fd); defer net::close(peer);
        var tab = container_network::GatewayTable { .. };
        let r0 = [remote.lease];
        assert(container_network::replace_gateways(1, cfg.cluster, cfg.link, local.lease, r0, tab) == 0);
        var ks = container_network::KernelRoutes { .. };
        var rm = str(""); assert(container_network::route_message(remote.lease, 2, 1, true, rm));
        let ack1 = str("\x24\x00\x00\x00\x02\x00\x00\x01\x01\x00\x00\x00\x12\x00\x00\x00\x00\x00\x00\x00", rm[..16]);
        assert(net::write_all(peer, ack1));
        assert(container_network::sync_routes(fd, 2, 200, tab, ks) == 0 && ks.count == 1);
        assert(container_network::replace_gateways(2, cfg.cluster, cfg.link, local.lease, r0[..0], tab) == 0);
        var rm2 = str(""); assert(container_network::route_message(remote.lease, 2, 2, false, rm2));
        let ack2 = str("\x24\x00\x00\x00\x02\x00\x00\x01\x02\x00\x00\x00\x12\x00\x00\x00\x00\x00\x00\x00", rm2[..16]);
        assert(net::write_all(peer, ack2));
        assert(container_network::sync_routes(fd, 2, 200, tab, ks) == 0 && ks.count == 0);
    }
    // sync_tunnel add + keep + delete peer via child ACK server:
    {
        let probe = net::listen_tcp("127.0.0.1", 0); assert(probe > 0); let bport = net::local_port(probe); net::close(probe);
        let ch = proc_spawn_ex(str("k\0run\0tests/e2e.k\0--\0--ack-tunnel\0", bport, "\0\0"), "", "", true, "", false, true); assert(ch > 0);
        var rdy = str("");
        for tk in 200 { if (proc_poll(ch, 20) & 2) != 0 { let rn = proc_read_err(ch, rdy, 64); if rn > 0 && find(rdy, "READY") >= 0 { break; } } }
        let fd = net::connect_tcp("127.0.0.1", bport, 1000); assert(fd > 0);
        var st = container_network::RouteStream { vni: 1, local_ready: true, count: 2, .. };
        st.nodes[0] = container_network::RouteNode { local.lease, "u1", true, local.mac };
        st.nodes[1] = container_network::RouteNode { remote.lease, "u2", true, remote.mac };
        let pr = [remote.lease];
        assert(container_network::replace_gateways(1, cfg.cluster, cfg.link, local.lease, pr, st.table) == 0);
        var t = container_network::Tunnel { spec: cfg, stage: 2, .. };
        assert(container_network::sync_tunnel(fd, 1000, st, t) == 0 && t.count == 1);
        assert(!container_network::stream_vtep(st, "nobody", tmp_v));
        let clash = container_network::Vtep { container_network::Lease { "peer2", "10.42.2.0/24", "192.0.2.3" }, [2, 0, 0, 0, 0, 3] };
        assert(container_network::tunnel_peer(fd, 1000, clash, true, t) == 10);
        // keep existing peer on serial 2:
        st.table.serial = 2;
        assert(container_network::sync_tunnel(fd, 1000, st, t) == 0 && t.count == 1);
        assert(!container_network::stream_vtep(st, "nobody", tmp_v));
        let clash = container_network::Vtep { container_network::Lease { "peer2", "10.42.2.0/24", "192.0.2.3" }, [2, 0, 0, 0, 0, 3] };
        assert(container_network::tunnel_peer(fd, 1000, clash, true, t) == 10);
        // remove peer on serial 3:
        assert(container_network::replace_gateways(3, cfg.cluster, cfg.link, local.lease, pr[..0], st.table) == 0);
        assert(container_network::sync_tunnel(fd, 1000, st, t) == 0 && t.count == 0);
        net::close(fd);
        proc_wait(ch); proc_close(ch);
    }
    // Full recover_tunnel success + 128-packet dump exhaustion via child server:
    var prior = container_network::RouteStream { vni: 1, local_ready: true, count: 2, .. };
    prior.nodes[0] = container_network::RouteNode { local.lease, "u1", true, local.mac };
    prior.nodes[1] = container_network::RouteNode { remote.lease, "u2", true, remote.mac };
    let pr2 = [remote.lease];
    assert(container_network::replace_gateways(1, cfg.cluster, cfg.link, local.lease, pr2, prior.table) == 0);
    for mode in ["--recover-srv", "--dump-128"] {
        let probe = net::listen_tcp("127.0.0.1", 0); assert(probe > 0); let bport = net::local_port(probe); net::close(probe);
        let _ = exe;
        let bargv = str("k\0run\0tests/e2e.k\0--\0", mode, "\0", bport, "\0\0");
        let ch = proc_spawn_ex(bargv, "", "", true, "", false, true); assert(ch > 0);
        var rdy = str("");
        for tk in 200 { if (proc_poll(ch, 20) & 2) != 0 { let rn = proc_read_err(ch, rdy, 64); if rn > 0 && find(rdy, "READY") >= 0 { break; } } }
        let fd = net::connect_tcp("127.0.0.1", bport, 1000); assert(fd > 0);
        var rec = container_network::Tunnel { .. };
        let rc = container_network::recover_tunnel(fd, 2000, cfg, prior, rec);
        net::close(fd);
        proc_wait(ch); proc_close(ch);
        if mode == "--recover-srv" { assert(rc == 0 && rec.stage == 2 && rec.count == 1); } else { assert(rc == 14); }
    }
    // ipam_spec gw route, ipam_run lock sleep_ms(2), flannel_input valid ipam + unknown delegate key.
    var spec = container_network::PoolSpec { .. };
    assert(container_network::ipam_spec("{\"name\":\"demo\",\"cniVersion\":\"1.0.0\",\"ipam\":{\"type\":\"k-ipam\",\"ranges\":[[{\"subnet\":\"10.0.0.0/30\"}]],\"routes\":[{\"dst\":\"10.0.0.0/8\",\"gw\":\"10.0.0.1\"}]}}", spec));
    var tmp = str(""); assert(temp_dir(tmp));
    let iroot = str(tmp, "/ipam2-", clock_ns()); assert(make_dir(iroot)); defer delete_dir(iroot);
    let ilock = str(iroot, "/demo.leases.lock");
    assert(symlink("held", ilock)); defer delete_file(ilock);
    var irep = str("");
    assert(container_network::ipam_run(iroot, "{\"name\":\"demo\",\"cniVersion\":\"1.0.0\",\"ipam\":{\"type\":\"k-ipam\",\"ranges\":[[{\"subnet\":\"10.0.0.0/30\"}]]}}", "DEL", "a", "eth0", irep, 5) == 32);
    var fp = container_network::FlannelPlan { .. };
    assert(container_network::flannel_input("{\"name\":\"cbr0\",\"type\":\"k-flannel\",\"cniVersion\":\"1.0.0\",\"ipam\":{\"type\":\"k-ipam\"}}", "ADD", fp));
    assert(!container_network::flannel_input("{\"name\":\"cbr0\",\"type\":\"k-flannel\",\"cniVersion\":\"1.0.0\",\"delegate\":{\"unknownKey\":true}}", "ADD", fp));
}

fn gateway_checks() {
    let local = container_network::Lease { "local", "fd42:1::/64", "fd00::1" };
    let a = container_network::Lease { "east", "fd42:2::/64", "fd00::2" };
    let b = container_network::Lease { "west", "fd42:3::/64", "fd00::3" };
    var table = container_network::GatewayTable { .. };
    let cluster = "fd42::/16";
    let link = "fd00::/64";
    var rows = [a, b];
    assert(container_network::replace_gateways(1, cluster, link, local, rows, table) == 0);
    var selected = container_network::Lease { .. };
    assert(container_network::gateway_for(table, "fd42:2::12", selected) && selected.node[..] == "east");
    rows[0].via = "fd00::4";
    assert(container_network::gateway_for(table, "fd42:2::12", selected) && selected.via[..] == "fd00::2");
    rows[1].via = "fd00:0:0:0:0:0:0:4";
    assert(container_network::replace_gateways(2, cluster, link, local, rows, table) == 10 && table.serial == 1);
    rows[1] = b;
    rows[1].subnet = "fd42:2:0:0:8000::/65";
    assert(container_network::replace_gateways(2, cluster, link, local, rows, table) == 10);
    rows[1] = b;
    assert(container_network::replace_gateways(2, cluster, "fd00::/48", local, rows, table) == 8);
    assert(container_network::replace_gateways(2, cluster, link, local, rows[..1], table) == 0);
    assert(!container_network::gateway_for(table, "fd42:3::1", selected) && selected.node[..] == "east");
    assert(container_network::gateway_for(table, "fd42:2::12", selected) && selected.via[..] == "fd00::4");
    assert(container_network::replace_gateways(2, cluster, link, local, rows, table) == 6 && table.count == 1);
    assert(container_network::replace_gateways(3, cluster, link, local, rows[..0], table) == 0 && table.count == 0);
    assert(!container_network::gateway_for(table, "fd42:2::12", selected));
    var many: container_network::Lease[65] = [container_network::Lease { .. }; 65];
    for i in 65 {
        many[i] = container_network::Lease { str("node-", i), str("10.42.", i + 1, ".0/24"), str("192.0.2.", i + 2) };
    }
    let me = container_network::Lease { "self", "10.42.0.0/24", "192.0.2.1" };
    var v4 = container_network::GatewayTable { .. };
    assert(container_network::replace_gateways(1, "10.42.0.0/16", "192.0.2.0/24", me, many[..64], v4) == 0);
    assert(container_network::replace_gateways(2, "10.42.0.0/16", "192.0.2.0/24", me, many, v4) == 7 && v4.count == 64);
    assert(container_network::gateway_for(v4, "10.42.64.254", selected) && selected.node[..] == "node-63");
    assert(!container_network::gateway_for(v4, "10.42.64.255", selected));
}

fn node_doc(name: const u8[:], uid: const u8[:], ip: const u8[:], rv: const u8[:]) -> u8[>..] {
    return str("{\"apiVersion\":\"v1\",\"kind\":\"Node\",\"metadata\":{\"name\":\"", name, "\",\"uid\":\"", uid, "\",\"resourceVersion\":\"", rv, "\",\"annotations\":{\"flannel.alpha.coreos.com/kube-subnet-manager\":\"true\",\"flannel.alpha.coreos.com/backend-type\":\"host-gw\",\"flannel.alpha.coreos.com/public-ipv6\":\"fd00::", ip, "\"}},\"spec\":{\"podCIDR\":\"10.42.", ip, ".0/24\",\"podCIDRs\":[\"10.42.", ip, ".0/24\",\"fd42:", ip, "::/64\"]}}");
}
fn stream_checks() {
    let mine = node_doc("me", "one", "1", "100");
    let peer = node_doc("peer", "two", "2", "101");
    let new_peer = node_doc("peer", "three", "3", "103");
    let prefix = "{\"apiVersion\":\"v1\",\"kind\":\"NodeList\",\"metadata\":{\"resourceVersion\":\"start+1\"";
    var list = str(prefix, "},\"items\":[", mine, ",", peer, "]}");
    var partial = str(prefix, ",\"continue\":\"later\"},\"items\":[", mine, "]}");
    var state = container_network::RouteStream { .. };
    assert(container_network::list_nodes(partial, "fd42::/16", "fd00::/64", "me", 0, state) == 13 && state.table.serial == 0);
    assert(container_network::list_nodes(list, "fd42::/16", "fd00::/64", "me", 0, state) == 0 && state.local_ready && state.table.count == 1);
    var next = container_network::Lease { .. };
    assert(container_network::gateway_for(state.table, "fd42:2::2", next) && next.via[..] == "fd00::2");
    var del = str("{\"type\":\"DELETED\",\"object\":", peer, "}\n");
    let add = str("{\"type\":\"ADDED\",\"object\":", new_peer, "}\n");
    var damaged = str(del, add, "{}\n");
    assert(container_network::watch_nodes(1, "start+1", 200, damaged, state) == 11 && state.version[..] == "start+1" && state.nodes[1].uid[..] == "two");
    var both = str(del, add);
    for i in both.len {
        if i == 0 || i == del.len { continue; }
        assert(container_network::watch_nodes(1, "start+1", 200, both[..i], state) == 11 && state.table.serial == 1);
    }
    assert(container_network::watch_nodes(1, "start+1", 200, both, state) == 0 && state.version[..] == "103");
    assert(!container_network::gateway_for(state.table, "fd42:2::2", next) && container_network::gateway_for(state.table, "fd42:3::2", next));
    assert(container_network::watch_nodes(2, "103", 200, del, state) == 12 && state.table.count == 1);
    var bookmark = str("{\"type\":\"BOOKMARK\",\"object\":{\"kind\":\"Node\",\"apiVersion\":\"v1\",\"metadata\":{\"resourceVersion\":\"mark\"}}}\n");
    assert(container_network::watch_nodes(2, "103", 200, bookmark, state) == 0 && state.version[..] == "mark");
    var error = str(del[..0], "{\"type\":\"ERROR\",\"object\":{\"code\":410}}\n");
    assert(container_network::watch_nodes(3, "mark", 200, error, state) == 410 && state.expired && state.table.count == 1);
    assert(container_network::watch_nodes(3, "mark", 200, bookmark, state) == 6);
    assert(container_network::list_nodes(partial, "fd42::/16", "fd00::/64", "me", 3, state) == 13 && state.expired);
    assert(container_network::list_nodes(list, "fd42::/16", "fd00::/64", "me", 3, state) == 0 && !state.expired);
    assert(container_network::watch_nodes(4, "start+1", 410, error, state) == 410 && state.expired);
}

fn kernel_checks() {
    let owner = container_network::Lease { "local", "10.42.1.0/24", "192.0.2.1" };
    let routes = [container_network::Lease { "peer", "10.42.2.0/24", "192.0.2.2" }];
    var table = container_network::GatewayTable { .. };
    assert(container_network::replace_gateways(1, "10.42.0.0/16", "192.0.2.0/24", owner, routes, table) == 0);
    let golden = "\x3c\x00\x00\x00\x18\x00\x05\x06\x01\x00\x00\x00\x00\x00\x00\x00\x02\x18\x00\x00\xfe\xf2\x00\x01\x00\x00\x00\x00\x08\x00\x01\x00\x0a\x2a\x02\x00\x08\x00\x05\x00\xc0\x00\x02\x02\x08\x00\x04\x00\x02\x00\x00\x00\x08\x00\x06\x00\x92\x10\x00\x00";
    var wire = str("");
    assert(container_network::route_message(routes[0], 2, 1, true, wire) && wire[..] == golden);
    let ack = str("\x24\x00\x00\x00\x02\x00\x00\x01\x01\x00\x00\x00\x12\x00\x00\x00\x00\x00\x00\x00", golden[..16]);
    let error = str("\x50\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00\x12\x00\x00\x00\xef\xff\xff\xff", golden);
    assert(container_network::route_ack(golden, ack) == 0 && container_network::route_ack(golden, error) == -17);
    for i in error.len { assert(container_network::route_ack(golden, error[..i]) == 14); }
    let l = net::listen_tcp("127.0.0.1", 0); assert(l > 0); defer net::close(l);
    for i in 4 {
        let fd = net::connect_tcp("127.0.0.1", net::local_port(l), 1000);
        let peer = net::accept(l, 1000); assert(fd > 0 && peer > 0);
        defer net::close(fd); defer net::close(peer);
        assert(net::set_timeout(peer, 500, 500));
        if i == 0 { assert(net::write_all(peer, ack)); }
        if i == 1 { assert(net::write_all(peer, error)); }
        if i == 2 { var altered = str(ack); altered[8] = 2; assert(net::write_all(peer, altered)); }
        var state = container_network::KernelRoutes { .. };
        let code = container_network::sync_routes(fd, 2, 100, table, state);
        let expected = if i == 0 { 0 } else if i == 1 { -17 } else { 14 };
        assert(code == expected && state.uncertain == (i >= 2) && state.sequence == 1);
        assert(state.count == (if i == 0 { 1 } else { 0 }) && state.committed == state.count);
        var sent = str("");
        while sent.len < 60 { assert(net::read(peer, sent, 60) > 0); }
        assert(sent[..] == golden);
        var again = table;
        again.serial = 2;
        if i >= 2 { assert(container_network::sync_routes(fd, 2, 100, again, state) == 14); }
        if i == 0 { assert(container_network::sync_routes(fd, 2, 100, again, state) == 0 && state.committed == 2); }
        assert(state.sequence == 1 && net::poll_read(peer, 10) == 0);
    }
}

fn vxlan_checks() {
    let local = container_network::Vtep { container_network::Lease { "node-1", "10.42.1.0/24", "192.0.2.1" }, [2, 0, 0, 0, 0, 1] };
    let cfg = container_network::Overlay { parent: 2, device: 101, local: local, cluster: "10.42.0.0/16", link: "192.0.2.0/24", .. };
    let remote = container_network::Vtep { container_network::Lease { "node-2", "10.42.2.0/24", "192.0.2.2" }, [2, 0, 0, 0, 0, 2] };
    var msg = str("");
    assert(container_network::overlay_message(cfg, remote, 0, true, 1, msg));
    assert(find(msg, "flannel.1\x00") >= 0 && find(msg, "vxlan\x00") >= 0 && find(msg, "\x06\x00\x0f\x00\x21\x18\x00\x00") >= 0);
    var mac: u8[6] = [9; 6];
    assert(!container_network::vtep_data("{\"VNI\":2,\"VtepMAC\":\"02:00:00:00:00:02\"}", 1, mac) && mac[5] == 9);
    let l = net::listen_tcp("127.0.0.1", 0); assert(l > 0); defer net::close(l);
    for step in 3 {
        for missing in 2 {
            let fd = net::connect_tcp("127.0.0.1", net::local_port(l), 1000);
            let peer = net::accept(l, 1000); assert(fd > 0 && peer > 0);
            defer net::close(fd); defer net::close(peer);
            var t = container_network::Tunnel { spec: cfg, stage: 2, .. };
            if step > 0 { t.count = 1; t.peers[0] = remote; t.steps[0] = step; }
            var expected = str("");
            assert(container_network::overlay_message(cfg, remote, step + 2, true, 1, expected));
            if missing == 0 {
                let reply = str("\x24\x00\x00\x00\x02\x00\x00\x01\x01\x00\x00\x00\x12\x00\x00\x00\xef\xff\xff\xff", expected[..16]);
                assert(net::write_all(peer, reply));
            }
            let code = container_network::tunnel_peer(fd, 100, remote, true, t);
            assert(code == (if missing == 0 { -17 } else { 14 }) && t.uncertain == (missing == 1));
            assert(t.count == (if step == 0 { 0 } else { 1 }) && t.steps[0] == step && t.sequence == 1);
            var actual = str("");
            assert(net::set_timeout(peer, 500, 500));
            while actual.len < expected.len { assert(net::read(peer, actual, expected.len) > 0); }
            assert(actual[..] == expected[..]);
            if missing == 1 { assert(container_network::tunnel_peer(fd, 100, remote, false, t) == 14 && t.sequence == 1); }
        }
    }
}

fn dual_checks() {
    let head = """
    {"apiVersion":"v1","kind":"NodeList","metadata":{"resourceVersion":"r1"},"items":[{"metadata":{"resourceVersion":"r1","name":"node-1","uid":"id1","annotations":{"flannel.alpha.coreos.com/kube-subnet-manager":"true","flannel.alpha.coreos.com/backend-type":"vxlan","flannel.alpha.coreos.com/public-ip":"192.0.2.1","flannel.alpha.coreos.com/public-ipv6":"fd00::1","flannel.alpha.coreos.com/backend-data":"{\"VNI\":1,\"VtepMAC\":\"02:00:00:00:04:01\"}"
    """;
    let tail = """
    }},"spec":{"podCIDR":"10.42.1.0/24","podCIDRs":["10.42.1.0/24","fd42:1::/64"]}}]}
    """;
    let field = ",\"flannel.alpha.coreos.com/backend-v6-data\":\"{\\\"VNI\\\":";
    let data = ",\\\"VtepMAC\\\":\\\"02:00:00:00:06:01\\\"}\"";
    var missing = str(head, tail);
    var wrong = str(head, field, "2", data, tail);
    var list = str(head, field, "1", data, tail);
    var four = container_network::RouteStream { vni: 1, .. };
    var six = container_network::RouteStream { vni: 1, .. };
    assert(container_network::list_nodes(missing, "10.42.0.0/16", "192.0.2.0/24", "node-1", 0, four) == 0);
    assert(container_network::list_nodes(missing, "fd42::/16", "fd00::/64", "node-1", 0, six) == 11 && six.table.serial == 0);
    assert(container_network::list_nodes(list, "fd42::/16", "fd00::/64", "node-1", 0, six) == 0);
    assert(container_network::list_nodes(wrong, "fd42::/16", "fd00::/64", "node-1", 1, six) == 11);
    assert(six.table.serial == 1 && six.nodes[0].mac[4] == 6 && six.table.local.subnet[..] == "fd42:1::/64");
    assert(four.table.serial == 1 && four.nodes[0].mac[4] == 4 && four.table.local.subnet[..] == "10.42.1.0/24");
    var local = container_network::Vtep { .. };
    assert(container_network::stream_vtep(six, "node-1", local));
    var t = container_network::Tunnel { stage: 2, spec: container_network::Overlay { local: local, cluster: "fd42::/16", link: "fd00::/64", parent: 2, device: 102, mtu: 1430, .. }, .. };
    assert(container_network::sync_tunnel(1, 100, four, t) == 8 && t.committed == 0 && t.sequence == 0);
    assert(container_network::sync_tunnel(1, 100, six, t) == 0 && t.committed == 1 && t.sequence == 0);
}

fn recovery_checks() {
    let local = container_network::Vtep { container_network::Lease { "me", "10.42.1.0/24", "192.0.2.1" }, [2, 0, 0, 0, 0, 1] };
    let cfg = container_network::Overlay { parent: 2, device: 101, owner: "alpha", cluster: "10.42.0.0/16", link: "192.0.2.0/24", local: local, .. };
    var prior = container_network::RouteStream { vni: 1, local_ready: true, count: 1, .. };
    prior.nodes[0] = container_network::RouteNode { local.lease, "uid", true, local.mac };
    prior.table = container_network::GatewayTable { serial: 1, cluster: cfg.cluster, link: cfg.link, local: local.lease, .. };
    var link = str("");
    assert(container_network::overlay_message(cfg, local, 0, true, 1, link));
    link[6] = 2; link[7] = 0;
    assert(container_network::matches_entry(0, link, link));
    for i in link.len { assert(!container_network::matches_entry(0, link, link[..i])); }
    var duplicate = str(link);
    container_network::attribute(duplicate, 20, "kense:alpha\x00");
    duplicate[0] = duplicate.len as u8;
    assert(!container_network::matches_entry(0, link, duplicate));
    var unlabeled = cfg; unlabeled.owner = "";
    var blocked = container_network::Tunnel { .. };
    assert(container_network::recover_tunnel(1, 100, unlabeled, prior, blocked) == 15);
    let listener = net::listen_tcp("127.0.0.1", 0);
    assert(listener > 0); defer net::close(listener);
    for i in 6 {
        let fd = net::connect_tcp("127.0.0.1", net::local_port(listener), 500);
        let peer = net::accept(listener, 500);
        assert(fd > 0 && peer > 0); defer net::close(fd); defer net::close(peer);
        let end = "\x14\x00\x00\x00\x03\x00\x02\x00\x01\x00\x00\x00\x33\x00\x00\x00\x00\x00\x00\x00";
        var packet = str(link, end);
        if i == 0 { packet[8] = 7; }
        if i == 1 { packet[6] = 18; }
        if i == 2 { packet = str(link, link, end); }
        if i == 3 { packet = str(end); }
        if i == 4 { packet = str(link); }
        if i == 5 { packet = str(link, end, end); }
        assert(net::write_all(peer, packet));
        var out = container_network::Tunnel { .. };
        let result = container_network::recover_tunnel(fd, 100, cfg, prior, out);
        assert(result == (if i == 2 || i == 3 { 20 } else { 14 }));
        assert(out.stage == 0 && out.sequence == 0 && out.count == 0 && out.spec.owner.len == 0);
        var wire = str("");
        assert(net::set_timeout(peer, 500, 500));
        while wire.len < 32 { assert(net::read(peer, wire, 64) > 0); }
        assert(wire.len == 32 && wire[4] == 18 && wire[6] == 1 && wire[7] == 3 && wire[8] == 1);
        assert(net::poll_read(peer, 10) == 0);
    }
}
fn subnet_checks() {
    var s = container_network::SubnetFile { "10.42.0.0/16", "10.42.1.0/24", "2001:cafe:22::/56", "2001:cafe:22:2::/64", 1450, true };
    let want = "FLANNEL_NETWORK=10.42.0.0/16\nFLANNEL_SUBNET=10.42.1.1/24\nFLANNEL_IPV6_NETWORK=2001:cafe:22::/56\nFLANNEL_IPV6_SUBNET=2001:cafe:22:2::1/64\nFLANNEL_MTU=1450\nFLANNEL_IPMASQ=true\n";
    var tmp = str(""); assert(temp_dir(tmp)); let path = str(tmp, "/subnet-", clock_ns());
    assert(container_network::save_subnets(path, s) == 0); defer delete_file(path);
    assert(stat_mode(path, false) == 420 && chmod(path, 384));
    assert(container_network::save_subnets(path, s) == 0 && stat_mode(path, false) == 384);
    s.subnet6 = "2001:cafe:22:100::/64";
    assert(container_network::save_subnets(path, s) == 25);
    var data = str(""); assert(read_file(path, data) && data[..] == want);
    assert(container_network::decode_subnets("", "", "FD00::/48", "fd00:0:0:2:0:0:0:1/64", "1280", "false", s) == 0);
    assert(s.network4.len == 0 && s.subnet6[..] == "fd00:0:0:2::/64" && !s.ipmasq);
    assert(container_network::save_subnets("", s) == 26);
    assert(container_network::encode_subnets(s, data) == 0 && data[..] == "FLANNEL_IPV6_NETWORK=fd00::/48\nFLANNEL_IPV6_SUBNET=fd00:0:0:2::1/64\nFLANNEL_MTU=1280\nFLANNEL_IPMASQ=false\n");
    let invalid = ["fd00::1/127", "fd00::2/64", "fd00::/64", "fd00:::1/64", "fd00::1/32", "fd00::1/64,fd00::2/64", "10.42.1.1/24"];
    for addr in invalid {
        assert(container_network::decode_subnets("", "", "fd00::/48", addr, "1450", "true", s) == 25);
        assert(s.subnet6[..] == "fd00:0:0:2::/64");
    }
    assert(container_network::decode_subnets("10.42.0.0/16", "10.42.1.253/30", "", "", "1500", "true", s) == 0 && s.subnet4[..] == "10.42.1.252/30");
    s.subnet4 = "10.42.0.1/24";
    assert(container_network::encode_subnets(s, data) == 25 && starts_with(data, "FLANNEL_IPV6_NETWORK="));
}
fn ipam_checks() {
    var tmp = str(""); assert(temp_dir(tmp));
    let root = str(tmp, "/ipam-", clock_ns()); assert(make_dir(root)); defer delete_dir(root);
    let file = str(root, "/demo.leases"); let lock = str(file, ".lock");
    var request = str("""
    {"name":"demo","cniVersion":"1.0.0","ipam":{"type":"k-ipam","ranges":[[{"subnet":"10.0.0.0/30"}],[{"subnet":"fd00::/64"}]],"routes":[{"dst":"10.0.0.0/8"},{"dst":"fd00::/8"}]}}
    """);
    var reply = str("prior");
    assert(container_network::ipam_run(root, request, "CHECK", "a", "eth0", reply) == 29 && reply[..] == "prior" && !file_exists(file));
    assert(container_network::ipam_run(root, request, "DEL", "a", "eth0", reply) == 0 && !file_exists(file));
    assert(container_network::ipam_run(root, request, "ADD", "a", "eth0", reply) == 0);
    defer delete_file(file);
    let expected = """
    {"cniVersion":"1.0.0","ips":[{"address":"10.0.0.2/30","gateway":"10.0.0.1"},{"address":"fd00::2/64","gateway":"fd00::1"}],"routes":[{"dst":"10.0.0.0/8"},{"dst":"fd00::/8"}]}
    """;
    assert(reply[..] == expected);
    var before = str(""); assert(read_file(file, before));
    assert(container_network::ipam_run(root, request, "ADD", "a", "eth0", reply) == 0 && reply[..] == expected);
    assert(container_network::ipam_run(root, request, "ADD", "b", "eth0", reply) == 30 && reply[..] == expected);
    assert(container_network::ipam_run(root, request, "ADD", "a", "eth1", reply) == 30);
    assert(container_network::ipam_run(root, request, "DEL", "a", "eth1", reply) == 0);
    assert(container_network::ipam_run(root, request, "CHECK", "a", "eth0", reply) == 0);
    assert(container_network::ipam_run(root, request, "ADD", "a", "../x", reply) == 27);
    assert(symlink("held", lock));
    assert(container_network::ipam_run(root, request, "DEL", "a", "eth0", reply, 0) == 32 && delete_file(lock));
    var after = str(""); assert(read_file(file, after) && after[..] == before[..]);
    for n in before.len {
        assert(write_file_atomic(file, before[..n]));
        assert(container_network::ipam_run(root, request, "ADD", "b", "eth0", reply) != 0);
        after.clear(); assert(read_file(file, after) && after[..] == before[..n]);
    }
    assert(write_file_atomic(file, before));
    assert(container_network::ipam_run(root, request, "DEL", "a", "eth0", reply) == 0);
    assert(container_network::ipam_run(root, request, "DEL", "a", "eth0", reply) == 0);
    assert(container_network::ipam_run(root, request, "ADD", "b", "eth0", reply) == 0 && reply[..] == expected);
    var spec = container_network::PoolSpec { .. };
    assert(container_network::ipam_spec(request, spec) && spec.capacity == 1);
    var invalid = str("{\"name\":\"../x\",\"cniVersion\":\"1.0.0\",\"ipam\":{\"type\":\"k-ipam\",\"ranges\":[[{\"subnet\":\"10.0.0.0/24\"}]]}}");
    assert(!container_network::ipam_spec(invalid, spec) && spec.name[..] == "demo");
}
fn flannel_checks() {
    let request = """
    {"name":"cbr0","type":"k-flannel","cniVersion":"1.0.0","delegate":{"forceAddress":true,"hairpinMode":true,"isDefaultGateway":true}}
    """;
    var plan = container_network::FlannelPlan { .. };
    assert(container_network::flannel_input(request, "ADD", plan) && plan.flags == 15);
    plan.sandbox = "/run/netns/test";
    let subnet = "FLANNEL_NETWORK=10.42.0.0/16\nFLANNEL_SUBNET=10.42.1.1/24\nFLANNEL_MTU=1450\nFLANNEL_IPMASQ=true\n";
    assert(container_network::flannel_ranges(subnet, plan.ranges));
    assert(!container_network::flannel_ranges(str(subnet, "FLANNEL_MTU=1420\n"), plan.ranges) && plan.ranges.mtu == 1450);
    var record = str(""); assert(container_network::flannel_record(plan, "abc", "eth0", record));
    var prior = container_network::FlannelPlan { name: "saved", .. };
    for n in record.len {
        assert(!container_network::flannel_restore(record[..n], "cbr0", "abc", "eth0", prior) && prior.name[..] == "saved");
    }
    assert(container_network::flannel_restore(record, "cbr0", "abc", "eth0", prior) && prior.flags == 15 && prior.sandbox[..] == "/run/netns/test");
    var data = str("");
    assert(container_network::bridge_config(prior, data));
    let want = """
    {"cniVersion":"1.0.0","type":"bridge","name":"cbr0","bridge":"cni0","mtu":1450,"ipMasq":false,"isGateway":true,"isDefaultGateway":true,"hairpinMode":true,"forceAddress":true,"ipam":{"type":"k-ipam","ranges":[[{"subnet":"10.42.1.0/24"}]],"routes":[{"dst":"10.42.0.0/16"}]}}
    """;
    assert(data[..] == want);
    let invalid = ["\"type\":\"other\"", "\"bridge\":\"../bad\"", "\"name\":\"n\"", "\"hairpinMode\":1", "\"ipam\":{}", "\"forceAddress\":true,\"forceAddress\":false"];
    for field in invalid {
        var doc = str("{\"name\":\"cbr0\",\"type\":\"k-flannel\",\"cniVersion\":\"1.0.0\",\"delegate\":{", field, "}}");
        assert(!container_network::flannel_input(doc, "ADD", plan) && plan.flags == 15);
        assert(container_network::flannel_input(doc, "DEL", prior) && prior.name[..] == "cbr0");
    }
    let result = """
    {"cniVersion":"1.0.0","interfaces":[{"name":"eth0","sandbox":"/run/netns/test"}],"ips":[{"interface":0,"address":"10.42.1.2/24","gateway":"10.42.1.1"}]}
    """;
    let check = str("{\"prevResult\":", result, "}");
    assert(!container_network::bridge_check(plan, check, "/bad", "eth0", data) && data[..] == want);
    assert(container_network::bridge_check(plan, check, "/run/netns/test", "eth0", data));
    assert(data[..] == str(want[..want.len - 1], ",\"prevResult\":", result, "}"));
    assert(!container_network::bridge_address("10.42.1.0/24", "10.42.1.1/24", "10.42.1.1"));
    assert(!container_network::bridge_address("10.42.1.0/24", "10.42.1.255/24", "10.42.1.1"));
    assert(!container_network::bridge_address("fd00::/64", "fd00::2/64", "fd00::3"));
}
