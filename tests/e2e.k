import std;
import container_network from "..";
fn main() {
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
