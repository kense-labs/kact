import std;
import os;
import net;

struct ServerCfg { lid: i64 }

thread_fn echo_server(cfg: ServerCfg) {
    let c = net::accept(cfg.lid, 5000);
    if c > 0 {
        var req: u8[>..] = [];
        let n = net::read(c, req, 1024);
        if n > 0 {
            net::write_all(c, "ECHO:");
            net::write_all(c, req);
        }
        net::close(c);
    }
    net::close(cfg.lid);
}

fn main() {
    var cur: u8[>..] = [];
    assert(cwd(cur));
    var hos: u8[>..] = [];
    var harch: u8[>..] = [];
    var ip: u8[>..] = [];
    host_os(hos);
    host_arch(harch);
    net::outbound_ip(ip);
    print("os=", hos, " arch=", harch, " ip=", ip, " uid=", getuid(), " pid=", getpid());

    // Test proc_spawn_ex with custom env, stdin, stdout/stderr pipes
    var argv: u8[>..] = [];
    argv.append("/bin/sh\0-c\0read line; echo OUT:$FOO:$line; echo ERR:ok >&2\0\0");
    var envb: u8[>..] = [];
    envb.append("FOO=bar123\0\0");
    let pid = proc_spawn_ex(argv, "/tmp", envb, true, "hello-stdin\n", true, true);
    assert(pid > 0);
    var pout: u8[>..] = [];
    var perr: u8[>..] = [];
    var out_done = false;
    var err_done = false;
    while !out_done || !err_done {
        let m = proc_poll(pid, 100);
        if !out_done {
            let r = proc_read_out(pid, pout, 4096);
            if r == 0 || r == -1 { out_done = true; }
        }
        if !err_done {
            let r = proc_read_err(pid, perr, 4096);
            if r == 0 || r == -1 { err_done = true; }
        }
        if (m & 4) != 0 && !out_done && !err_done {
            // drain remaining
        }
    }
    let rc = proc_wait(pid);
    proc_close(pid);
    print("proc rc=", rc, " out=", trim(pout), " err=", trim(perr));
    assert(rc == 0);
    assert(trim(pout) == "OUT:bar123:hello-stdin");
    assert(trim(perr) == "ERR:ok");

    // Test TCP server on background thread_fn + client
    let lid = net::listen_tcp("127.0.0.1", 0);
    assert(lid > 0);
    let port = net::local_port(lid);
    assert(port > 0);
    let tid = thread_spawn(echo_server, ServerCfg { lid: lid });
    let cli = net::connect_tcp("127.0.0.1", port, 3000);
    assert(cli > 0);
    assert(net::write_all(cli, "ping"));
    net::shutdown_write(cli);
    var resp: u8[>..] = [];
    loop {
        let r = net::read(cli, resp, 1024);
        if r <= 0 { break; }
    }
    net::close(cli);
    assert(thread_wait(tid));
    print("tcp=", resp);
    assert(resp == "ECHO:ping");

    // Test real Docker Engine Unix domain socket ping!
    var home: u8[>..] = [];
    assert(env("HOME", home));
    let sock = str(home, "/.orbstack/run/docker.sock");
    let ds = net::connect_unix(sock);
    assert(ds > 0);
    assert(net::write_all(ds, "GET /_ping HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"));
    var dresp: u8[>..] = [];
    loop {
        let r = net::read(ds, dresp, 4096);
        if r <= 0 { break; }
    }
    net::close(ds);
    print("docker ping bytes=", dresp.len, " ok=", find(dresp, "OK") >= 0);
    assert(find(dresp, "200 OK") >= 0);
    assert(find(dresp, "\r\n\r\nOK") >= 0);
    print("ALL OS+NET SMOKE TESTS PASSED");
}
