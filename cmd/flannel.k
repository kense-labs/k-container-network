import std;
import os;
import container_network from "..";
fn main() {
    var cmd = str(""); env("CNI_COMMAND", cmd);
    if cmd[..] == "VERSION" {
        print("{\"cniVersion\":\"1.0.0\",\"supportedVersions\":[\"1.0.0\"]}");
        return;
    }
    var data = str(""); var reply = str("");
    while data.len <= 65536 && read_stdin(data, 65537 - data.len) {}
    let rc = container_network::flannel_run(data, reply);
    if rc != 0 {
        print("{\"cniVersion\":\"1.0.0\",\"code\":", 100 + rc, ",\"msg\":\"", container_network::network_diagnostic(rc), "\"}");
        exit(1);
    }
    write_stdout(reply);
}
