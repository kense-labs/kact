import std;
import os;
import src.val;
import src.http;
import src.kiri;
import src.git_repo;

fn main() {
    print("Running Phase 4 tests (Kiri API + Git repo)...");

    // 1. Check the current checkout and a deterministic SSH remote.
    let ref_s, rok = git_repo::find_git_ref(".");
    let sha_s, sok = git_repo::find_git_sha(".");
    let slug, gok = git_repo::parse_github_slug("git@github.com:kense-labs/kact.git", "github.com");
    print("  git: ref=", ref_s, " sha=", sha_s, " slug=", slug);
    assert(rok == (ref_s.len > 0) && sok && gok);
    assert(slug == "kense-labs/kact");
    assert(sha_s.len == 40);

    // 2. Docker Engine REST API test
    let ep, ok = kiri::detect_endpoint("");
    assert(ok);
    print("  Kiri endpoint: ", ep.raw_uri);
    assert(kiri::ping(ep));
    let version, err = kiri::engine_version(ep);
    assert(err.len == 0 && version.len > 0);
    print("  Kiri version: ", version);

    var p = val::Pool { .. };
    let inf = kiri::info(ep, p);
    assert(inf >= 0);
    print("  Kiri server: os=", val::obj_get_str(p, inf, "OSType"),
          " arch=", val::obj_get_str(p, inf, "Architecture"),
          " ver=", val::obj_get_str(p, inf, "ServerVersion"));

    // Create container with ubuntu:24.04 (already local)
    let img = "ubuntu:24.04";
    assert(kiri::image_exists(ep, img, ""));

    let cfg = val::new_obj(p);
    val::obj_set_str(p, cfg, "Image", img);
    let cmd = val::new_arr(p);
    val::arr_push(p, cmd, val::new_str(p, "sleep"));
    val::arr_push(p, cmd, val::new_str(p, "60"));
    val::obj_set(p, cfg, "Cmd", cmd);
    var cfg_j: u8[>..] = [];
    val::to_json(p, cfg, cfg_j, 0, false);

    let cid, cerr = kiri::container_create(ep, "", cfg_j, "");
    if cerr.len > 0 { print("create err: ", cerr); }
    assert(cerr.len == 0 && cid.len > 0);
    defer kiri::container_remove(ep, cid, true, true);

    let serr = kiri::container_start(ep, cid);
    assert(serr.len == 0);

    // Put file into container
    let perr = kiri::copy_file_to_container(ep, cid, "/tmp", "kact_hello.txt", 420, "Hello from pure-K Kiri client!\n");
    if perr.len > 0 { print("put archive err: ", perr); }
    assert(perr.len == 0);

    // Exec inside container
    let ecmd = val::new_arr(p);
    val::arr_push(p, ecmd, val::new_str(p, "/bin/sh"));
    val::arr_push(p, ecmd, val::new_str(p, "-c"));
    val::arr_push(p, ecmd, val::new_str(p, "cat /tmp/kact_hello.txt; echo $MY_VAR; echo ERR_MSG >&2"));
    let eenv = val::new_arr(p);
    val::arr_push(p, eenv, val::new_str(p, "MY_VAR=k_works"));

    var sout: u8[>..] = [];
    var serr_out: u8[>..] = [];
    let rc, eerr = kiri::exec_run(ep, cid, ecmd, eenv, p, "/tmp", "", sout, serr_out);
    if eerr.len > 0 { print("exec err: ", eerr); }
    print("  exec rc=", rc, " out=[", trim(sout), "] err=[", trim(serr_out), "]");
    assert(eerr.len == 0 && rc == 0);
    assert(find(sout, "Hello from pure-K Kiri client!") >= 0);
    assert(find(sout, "k_works") >= 0);
    assert(trim(serr_out) == "ERR_MSG");

    // Get archive back from container
    var back: u8[>..] = [];
    assert(kiri::read_file_from_container(ep, cid, "/tmp/kact_hello.txt", back));
    assert(back == "Hello from pure-K Kiri client!\n");

    print("PHASE 4 ALL PASSED");
}
