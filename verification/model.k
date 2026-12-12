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
}
