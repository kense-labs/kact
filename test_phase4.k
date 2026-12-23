import std;
import os;
import src.val;
import src.http;
import src.krun_rt;
import src.infrastructure.krun_builder;
import src.tar;
import src.git_repo;

fn main() {
    print("Running Phase 4 tests (KRun CRI v1 + Git repo)...");

    // 1. Check the current checkout and a deterministic SSH remote.
    let ref_s, rok = git_repo::find_git_ref(".");
    let sha_s, sok = git_repo::find_git_sha(".");
    let slug, gok = git_repo::parse_github_slug("git@github.com:kense-labs/kact.git", "github.com");
    print("  git: ref=", ref_s, " sha=", sha_s, " slug=", slug);
    assert(rok == (ref_s.len > 0) && sok && gok);
    assert(slug == "kense-labs/kact");
    assert(sha_s.len == 40);

    // 2. KRun CRI v1 runtime test (zero-config managed auto-start)
    let ep, ok = krun_rt::detect_endpoint("");
    assert(ok);
    print("  KRun endpoint: ", ep.raw_uri);
    let rerr = krun_rt::ensure_ready(ep);
    if rerr.len > 0 { print("ensure_ready err: ", rerr); }
    assert(rerr.len == 0);
    assert(krun_rt::ping(ep));
    let version, err = krun_rt::engine_version(ep);
    assert(err.len == 0 && version.len > 0);
    print("  KRun version: ", version);

    var p = val::Pool { .. };
    let inf = krun_rt::info(ep, p);
    assert(inf >= 0);
    print("  KRun server: os=", val::obj_get_str(p, inf, "OSType"),
          " arch=", val::obj_get_str(p, inf, "Architecture"),
          " ver=", val::obj_get_str(p, inf, "ServerVersion"));

    // Create container with alpine:3.10 (pulled if needed; ARMv8.0-compatible with zero-HV knix on Apple Silicon)
    let img = "alpine:3.10";
    if !krun_rt::image_exists(ep, img, "") {
        let perr = krun_rt::image_pull(ep, img, "", "");
        assert(perr.len == 0);
    }

    let cfg = val::new_obj(p);
    val::obj_set_str(p, cfg, "Image", img);
    let cmd = val::new_arr(p);
    val::arr_push(p, cmd, val::new_str(p, "sleep"));
    val::arr_push(p, cmd, val::new_str(p, "60"));
    val::obj_set(p, cfg, "Cmd", cmd);
    var cfg_j: u8[>..] = [];
    val::to_json(p, cfg, cfg_j, 0, false);

    let cid, cerr = krun_rt::container_create(ep, "", cfg_j, "");
    if cerr.len > 0 { print("create err: ", cerr); }
    assert(cerr.len == 0 && cid.len > 0);
    defer krun_rt::container_remove(ep, cid, true, true);

    let serr = krun_rt::container_start(ep, cid);
    assert(serr.len == 0);

    // Put file into container
    let perr = krun_rt::copy_file_to_container(ep, cid, "/tmp", "kact_hello.txt", 420, "Hello from pure-K KRun client!\n");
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
    let rc, eerr = krun_rt::exec_run(ep, cid, ecmd, eenv, p, "/tmp", "", sout, serr_out);
    if eerr.len > 0 { print("exec err: ", eerr); }
    print("  exec rc=", rc, " out=[", trim(sout), "] err=[", trim(serr_out), "]");
    assert(eerr.len == 0 && rc == 0);
    assert(find(sout, "Hello from pure-K KRun client!") >= 0);
    assert(find(sout, "k_works") >= 0);
    assert(trim(serr_out) == "ERR_MSG");

    // Read file back from container
    var back: u8[>..] = [];
    assert(krun_rt::read_file_from_container(ep, cid, "/tmp/kact_hello.txt", back));
    assert(back == "Hello from pure-K KRun client!\n");

    // 3. Pure-K KRun-native Dockerfile / OCI builder test (FROM + ARG + ENV + WORKDIR + COPY + RUN + CMD)
    var bctx_dir: u8[>..] = [];
    format(bctx_dir, "/tmp/kact_krun_oci_test_", getpid());
    let _ = val::mkdir_all(bctx_dir[..]);
    defer val::remove_all(bctx_dir[..]);
    assert(write_file(str(bctx_dir[..], "/hello.txt")[..], "oci-copy-ok\n"));
    let df = "FROM alpine:3.10\nARG GREET=krun\nENV APP_GREET=${GREET}\nWORKDIR /app\nCOPY hello.txt /app/hello.txt\nRUN cat /app/hello.txt > /app/built.txt && echo built-$APP_GREET >> /app/built.txt\nCMD [\"/bin/sh\", \"-c\", \"cat /app/built.txt\"]\n";
    assert(write_file(str(bctx_dir[..], "/Dockerfile")[..], df));
    var tar_bytes: u8[>..] = [];
    assert(tar::pack_dir(bctx_dir[..], "", true, true, tar_bytes));
    let built_tag = "kact-test-oci:v1";
    let berr = krun_builder::image_build_oci(ep, tar_bytes[..], built_tag, "Dockerfile", "", false);
    if berr.len > 0 { print("image_build_oci err: ", berr); }
    assert(berr.len == 0);
    assert(krun_rt::image_exists(ep, built_tag, ""));

    // Run a container from the freshly built OCI image and verify its output!
    let bcfg = val::new_obj(p);
    val::obj_set_str(p, bcfg, "Image", built_tag);
    let bcmd = val::new_arr(p);
    val::arr_push(p, bcmd, val::new_str(p, "/bin/sh"));
    val::arr_push(p, bcmd, val::new_str(p, "-c"));
    val::arr_push(p, bcmd, val::new_str(p, "cat /app/built.txt"));
    val::obj_set(p, bcfg, "Cmd", bcmd);
    var bcfg_j: u8[>..] = [];
    val::to_json(p, bcfg, bcfg_j, 0, false);
    let bcid, bcerr = krun_rt::container_create(ep, "", bcfg_j, "");
    if bcerr.len > 0 { print("built container create err: ", bcerr); }
    assert(bcerr.len == 0 && bcid.len > 0);
    defer krun_rt::container_remove(ep, bcid, true, true);
    assert(krun_rt::container_start(ep, bcid).len == 0);
    let brc, bwerr = krun_rt::container_wait(ep, bcid);
    assert(bwerr.len == 0 && brc == 0);
    var blogs: u8[>..] = [];
    var berrs: u8[>..] = [];
    let _ = krun_rt::container_logs(ep, bcid, blogs, berrs);
    print("  built OCI logs=[", trim(blogs[..]), "]");
    assert(find(blogs[..], "oci-copy-ok") >= 0);
    assert(find(blogs[..], "built-krun") >= 0);

    print("PHASE 4 ALL PASSED");
}
