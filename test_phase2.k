import std;
import os;
import src.val;
import src.crypto;
import src.glob;
import src.yaml;
import src.tar;

fn test_val_and_json() {
    var p = val::Pool { .. };
    let root, err = val::parse_json(p, "{\"b\": [1, 2.5, true, null, \"hi\\n\\u0041\"], \"a\": {\"x\": 42}}");
    assert(err.len == 0);
    assert(root >= 0);
    let b = val::obj_get(p, root, "b");
    assert(val::arr_len(p, b) == 5);
    assert(val::as_str(p, val::arr_get(p, b, 4)) == "hi\nA");
    assert(val::obj_get_int(p, val::obj_get(p, root, "a"), "x", -1) == 42);
    assert(val::obj_get_int(p, val::obj_get_ci(p, root, "A"), "X", -1) == -1); // case-sensitive inner
    assert(val::obj_get_ci(p, val::obj_get_ci(p, root, "A"), "X") >= 0);

    var jout: u8[>..] = [];
    val::to_json(p, root, jout, 0, true);
    assert(jout == "{\"a\":{\"x\":42},\"b\":[1,2.5,true,null,\"hi\\nA\"]}");
    let cloned = val::clone(p, root);
    assert(val::deep_equal(p, root, cloned));
    print("  [ok] val & json");
}

fn test_crypto() {
    assert(kact_crypto::sha256_hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
    assert(kact_crypto::sha256_hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    assert(kact_crypto::sha256_hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") ==
           "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1");
    // RFC 4231 Test Case 2: key = "Jefe", data = "what do ya want for nothing?"
    let mac = kact_crypto::hmac_sha256("Jefe", "what do ya want for nothing?");
    var mhex: u8[>..] = [];
    kact_crypto::hex_encode(mac[..], mhex);
    assert(mhex == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");

    let tok = kact_crypto::jwt_sign_hs256("{\"sub\":\"act\",\"exp\":9999999999}", "super-secret-key-32-bytes-long!!");
    var pay: u8[>..] = [];
    assert(kact_crypto::jwt_verify_hs256(tok, "super-secret-key-32-bytes-long!!", pay));
    assert(pay == "{\"sub\":\"act\",\"exp\":9999999999}");
    var bad: u8[>..] = [];
    assert(!kact_crypto::jwt_verify_hs256(tok, "wrong-key", bad));
    print("  [ok] crypto (sha256, hmac-sha256, jwt hs256)");
}

fn test_glob() {
    assert(glob::match_path("*.yml", "push.yml"));
    assert(!glob::match_path("*.yml", "a/push.yml"));
    assert(glob::match_path("**/*.yml", "push.yml"));
    assert(glob::match_path("**/*.yml", "a/b/push.yml"));
    assert(glob::match_path("src/**/test_[0-9].k", "src/a/b/test_7.k"));
    assert(glob::gitignore_match_lines("*.log\n!important.log\nbuild/\n", "foo.log", false));
    assert(!glob::gitignore_match_lines("*.log\n!important.log\nbuild/\n", "important.log", false));
    assert(glob::gitignore_match_lines("*.log\n!important.log\nbuild/\n", "build", true));
    assert(!glob::gitignore_match_lines("*.log\n!important.log\nbuild/\n", "build", false));
    print("  [ok] glob & gitignore");
}

fn test_yaml() {
    var p = val::Pool { .. };
    let sample = "name: Test WF\non:\n  push:\n  pull_request:\nenv:\n  FOO: bar\n  NUM: '123'\njobs:\n  build:\n    runs-on: ubuntu-latest\n    steps:\n    - name: first\n      run: |\n        echo line1\n        echo line2\n    - name: second\n      run: >-\n        hello\n        world\n      with:\n        arr: [1, 2, {k: v}]\n";
    let root, err = yaml::parse(p, sample);
    if err.len > 0 { print("yaml err: ", err); }
    assert(err.len == 0);
    assert(val::obj_get_str(p, root, "name") == "Test WF");
    let on_node = val::obj_get(p, root, "on");
    assert(on_node >= 0 && p.vals[on_node].kind == val::KIND_OBJ);
    assert(val::obj_has(p, on_node, "push"));
    let env_node = val::obj_get(p, root, "env");
    let num_node = val::obj_get(p, env_node, "NUM");
    assert(p.vals[num_node].kind == val::KIND_STR && val::as_str(p, num_node) == "123");

    let jobs = val::obj_get(p, root, "jobs");
    let build = val::obj_get(p, jobs, "build");
    let steps = val::obj_get(p, build, "steps");
    assert(val::arr_len(p, steps) == 2);
    let s0 = val::arr_get(p, steps, 0);
    assert(val::obj_get_str(p, s0, "run") == "echo line1\necho line2\n");
    let s1 = val::arr_get(p, steps, 1);
    assert(val::obj_get_str(p, s1, "run") == "hello world");

    // Test anchors, aliases, merge keys, and recursive/circular rejection
    let anchor_ok = "base: &b\n  x: 1\n  y: 2\nchild:\n  <<: *b\n  y: 99\n  z: 3\n";
    let ar, aerr = yaml::parse(p, anchor_ok);
    assert(aerr.len == 0);
    let child = val::obj_get(p, ar, "child");
    assert(val::obj_get_int(p, child, "x", -1) == 1);
    assert(val::obj_get_int(p, child, "y", -1) == 99);
    assert(val::obj_get_int(p, child, "z", -1) == 3);

    let self_ref = "a: &a\n  ref: *a\n";
    let _, serr = yaml::parse(p, self_ref);
    assert(serr.len > 0);

    let circ = "a: &b\n  ref: *c\nb: &c\n  ref: *b\n";
    let _, cerr = yaml::parse(p, circ);
    assert(cerr.len > 0);

    // Parse every real workflow YAML file listed in command args!
    let a = args();
    var parsed: i64 = 0;
    var failed: i64 = 0;
    for i in 1..a.len {
        var content: u8[>..] = [];
        if !read_file(a[i], content) { continue; }
        var fp = val::Pool { .. };
        let _, ferr = yaml::parse(fp, content);
        if ferr.len > 0 {
            print("  YAML FAIL ", a[i], " -> ", ferr);
            failed += 1;
        } else {
            parsed += 1;
        }
    }
    print("  [ok] yaml (parsed ", parsed, " YAML files, failed=", failed, ")");
    assert(failed == 0);
}

fn test_tar() {
    var archive: u8[>..] = [];
    tar::append_file_bytes(archive, "hello.txt", tar::MODE_0644, "Hello from K tar!\n");
    let long_name = "a/very/long/nested/directory/structure/that/exceeds/one/hundred/characters/in/total/length/to/exercise/pax/headers/file.txt";
    tar::append_file_bytes(archive, long_name, tar::MODE_0755, "PAX payload");
    tar::finish(archive);

    let tmp_dir = "/tmp/kact_test_tar_out";
    let _ = val::remove_all(tmp_dir);
    assert(tar::extract_to_dir(archive, tmp_dir));
    var f1: u8[>..] = [];
    assert(read_file(val::path_join(tmp_dir, "hello.txt"), f1));
    assert(f1 == "Hello from K tar!\n");
    var f2: u8[>..] = [];
    assert(read_file(val::path_join(tmp_dir, long_name), f2));
    assert(f2 == "PAX payload");
    assert((stat_mode(val::path_join(tmp_dir, long_name), false) & tar::MODE_0777) == tar::MODE_0755);

    // Pack directory round-trip
    var archive2: u8[>..] = [];
    assert(tar::pack_dir(tmp_dir, "", false, true, archive2));
    let tmp_dir2 = "/tmp/kact_test_tar_out2";
    let _ = val::remove_all(tmp_dir2);
    assert(tar::extract_to_dir(archive2, tmp_dir2));
    var f3: u8[>..] = [];
    assert(read_file(val::path_join(tmp_dir2, long_name), f3));
    assert(f3 == "PAX payload");
    let _ = val::remove_all(tmp_dir);
    let _ = val::remove_all(tmp_dir2);
    print("  [ok] tar (USTAR + PAX + pack_dir/extract_to_dir)");
}

fn main() {
    print("Running Phase 2 tests...");
    test_val_and_json();
    test_crypto();
    test_glob();
    test_yaml();
    test_tar();
    print("PHASE 2 ALL PASSED");
}
