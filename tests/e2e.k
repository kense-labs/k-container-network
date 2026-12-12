import std;
import container_network from "..";
fn main() {
    gateway_checks();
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
    print("E2E OK");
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
