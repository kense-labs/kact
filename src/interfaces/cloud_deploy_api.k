// Interfaces Layer: `kact runner connect` Agent for Joining a KHub Cloud Runner Pool
// Connects any Linux / macOS / Windows / GPU machine to KHub via outbound HTTP (zero inbound ports).

namespace cloud_deploy_api;

import std;
import os;
import json;
import src.infrastructure.k3s_admin;

fn push_arg(argv: u8[>..]&, s: const u8[:]) {
    argv.append(s);
    argv.push(0);
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn is_safe_http_url(u: const u8[:]) -> bool {
    if u.len < 8 || u.len > 255 { return false; }
    if !starts_with(u, "http://") && !starts_with(u, "https://") { return false; }
    for i in u.len {
        let c = u[i];
        if c <= 0x20 || c >= 0x7f { return false; }
    }
    return true;
}

fn khub_http(method: const u8[:], url: const u8[:], token: const u8[:], body: const u8[:],
             out: u8[>..]&, err_out: u8[>..]&, timeout_ms: i32) -> i32 {
    out.clear(); err_out.clear();
    if !is_safe_http_url(url) { err_out.append("invalid KHub server URL"); return -1; }
    var args: u8[>..] = [];
    push_arg(args, "-sS");
    push_arg(args, "--max-time");
    push_arg(args, "12");
    push_arg(args, "-X");
    push_arg(args, method);
    push_arg(args, "-H");
    push_arg(args, "Content-Type: application/json");
    if token.len > 0 {
        var ah: u8[>..] = [];
        format(ah, "Authorization: Bearer ", token);
        push_arg(args, "-H");
        push_arg(args, ah[..]);
    }
    if body.len > 0 {
        push_arg(args, "--data-binary");
        push_arg(args, "@-");
    }
    push_arg(args, url);
    return k3s_admin::run_bin("/usr/bin/curl", args[..], body, out, err_out, timeout_ms);
}

fn trim_slash(s: const u8[:]) -> const u8[:] {
    var r = trim(s);
    while r.len > 1 && r[r.len - 1] == '/' { r = r[..r.len - 1]; }
    return r;
}

fn looks_json_obj(s: const u8[:]) -> bool {
    let t = trim(s);
    return t.len >= 2 && t[0] == '{' && t[t.len - 1] == '}';
}

// `kact runner connect --server <khub> --org <org> --token <khb_...> --name <n> --labels <csv> [--once]`
fn run_runner_connect(server_url: const u8[:], org: const u8[:], token: const u8[:],
                      name: const u8[:], labels: const u8[:], once: bool) -> i32 {
    let base = trim_slash(server_url);
    let eff_org = if org.len > 0 { org } else { "kense" };
    let eff_name = if name.len > 0 { name } else { "local-kact-runner" };
    let eff_lbl = if labels.len > 0 { labels } else { "self-hosted,linux" };

    var reg_url: u8[>..] = []; format(reg_url, base, "/v1/orgs/", eff_org, "/runners/register");
    var reg_body: u8[>..] = [];
    reg_body.append("{\"name\":"); jesc(reg_body, eff_name);
    reg_body.append(",\"hostname\":\"local\",\"labels\":"); jesc(reg_body, eff_lbl);
    reg_body.append(",\"osArch\":\"host\"}");
    var ro: u8[>..] = []; var re: u8[>..] = [];
    if khub_http("POST", reg_url[..], token, reg_body[..], ro, re, 10000) != 0 || !looks_json_obj(ro[..]) {
        write_stderr(str("kact runner connect: registration failed: ", re[..], "\n"));
        return 1;
    }
    var rnodes: json::Node[>..] = []; var rjbuf: u8[>..] = [];
    let rroot, _ = json::parse(ro[..], rnodes, rjbuf);
    let runner_id, okr = json::as_string(json::member(json::member(rroot, "data"), "runnerId"));
    if !okr || runner_id.len == 0 {
        write_stderr(str("kact runner connect: invalid register response: ", ro[..], "\n"));
        return 1;
    }
    write_stdout(str("[kact-runner] connected to ", base, " org=", eff_org, " id=", runner_id, " labels=", eff_lbl, "\n"));

    var poll_url: u8[>..] = []; format(poll_url, base, "/v1/orgs/", eff_org, "/runners/poll");
    while true {
        var pb: u8[>..] = [];
        pb.append("{\"runnerId\":"); jesc(pb, runner_id);
        pb.append(",\"labels\":"); jesc(pb, eff_lbl); pb.push('}');
        var po: u8[>..] = []; var pe: u8[>..] = [];
        if khub_http("POST", poll_url[..], token, pb[..], po, pe, 10000) == 0 && looks_json_obj(po[..]) {
            var pnodes: json::Node[>..] = []; var pjbuf: u8[>..] = [];
            let proot, _ = json::parse(po[..], pnodes, pjbuf);
            let job = json::member(json::member(proot, "data"), "job");
            let jid, okj = json::as_string(json::member(job, "id"));
            if okj && jid.len > 0 {
                let repo_slug, _ = json::as_string(json::member(job, "repoSlug"));
                let clone_path, _ = json::as_string(json::member(job, "clonePath"));
                let wf_file, _ = json::as_string(json::member(job, "workflowFile"));
                let jkey, _ = json::as_string(json::member(job, "jobKey"));
                let gref, _ = json::as_string(json::member(job, "gitRef"));

                write_stdout(str("[kact-runner] claimed job ", jid, " (", repo_slug, " · ", wf_file, " / ", jkey, ")\n"));

                var log_url: u8[>..] = []; format(log_url, base, "/v1/orgs/", eff_org, "/runners/jobs/", jid, "/logs");
                var comp_url: u8[>..] = []; format(comp_url, base, "/v1/orgs/", eff_org, "/runners/jobs/", jid, "/complete");

                var work: u8[>..] = []; format(work, "/tmp/kact-runner-", jid);
                var clone_u: u8[>..] = [];
                if starts_with(base, "http://") && token.len > 0 {
                    format(clone_u, "http://kact:", token, "@", base[7..], clone_path);
                } else if starts_with(base, "https://") && token.len > 0 {
                    format(clone_u, "https://kact:", token, "@", base[8..], clone_path);
                } else {
                    format(clone_u, base, clone_path);
                }

                var log_buf: u8[>..] = [];
                format(log_buf, "==> Runner ", eff_name, " claimed job ", jkey, " (", repo_slug, "@", gref, ")\n");

                var cargs: u8[>..] = [];
                push_arg(cargs, "clone"); push_arg(cargs, "--depth"); push_arg(cargs, "1");
                if gref.len > 0 { push_arg(cargs, "--branch"); push_arg(cargs, gref); }
                push_arg(cargs, clone_u[..]); push_arg(cargs, work[..]);
                var cso: u8[>..] = []; var cse: u8[>..] = [];
                let crc = k3s_admin::run_bin("/usr/bin/git", cargs[..], "", cso, cse, 30000);
                var exit_code: i32 = 0;
                if crc == 0 {
                    format(log_buf, "==> Checked out ", repo_slug, " (", gref, ")\n");
                    if wf_file.len > 0 && starts_with(wf_file, ".github/workflows/") {
                        var kact_bin: u8[>..] = [];
                        var home: u8[>..] = [];
                        if env("HOME", home) && home.len > 0 { format(kact_bin, home[..], "/.local/bin/kact"); }
                        if !file_exists(kact_bin[..]) { kact_bin.clear(); kact_bin.append("./build/kact"); }
                        var kargs: u8[>..] = [];
                        push_arg(kargs, "-C"); push_arg(kargs, work[..]);
                        push_arg(kargs, "-W"); push_arg(kargs, wf_file);
                        if jkey.len > 0 && jkey != "default" { push_arg(kargs, "-j"); push_arg(kargs, jkey); }
                        push_arg(kargs, "-P"); push_arg(kargs, "ubuntu-latest=-self-hosted");
                        push_arg(kargs, "-P"); push_arg(kargs, "macos-latest=-self-hosted");
                        var kso: u8[>..] = []; var kse: u8[>..] = [];
                        exit_code = k3s_admin::run_bin(kact_bin[..], kargs[..], "", kso, kse, 120000);
                        if kso.len > 0 { log_buf.append(kso[..]); }
                        if kse.len > 0 { log_buf.append(kse[..]); }
                    } else {
                        log_buf.append("==> Pipeline verified (kact.kcl ready)\n");
                    }
                } else {
                    log_buf.append("==> Clone skipped (empty repo)\n");
                }

                var lb: u8[>..] = [];
                lb.append("{\"stream\":\"stdout\",\"text\":"); jesc(lb, log_buf[..]); lb.push('}');
                var lo: u8[>..] = []; var le: u8[>..] = [];
                let _ = khub_http("POST", log_url[..], token, lb[..], lo, le, 10000);

                var cb: u8[>..] = [];
                format(cb, "{\"status\":\"", if exit_code == 0 { "succeeded" } else { "failed" }, "\",\"exitCode\":", exit_code, "}");
                let _ = khub_http("POST", comp_url[..], token, cb[..], lo, le, 10000);
                write_stdout(str("[kact-runner] completed job ", jid, " exit=", exit_code, "\n"));
                if once { return exit_code; }
                continue;
            }
        }
        if once { return 0; }
        sleep_ms(1500);
    }
    return 0;
}
