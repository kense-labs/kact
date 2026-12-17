import .process_guard;

fn test_session_id_and_ps_matching() {
    assert(process_guard::valid_session_id("12345-1797500000"));
    assert(!process_guard::valid_session_id(""));
    assert(!process_guard::valid_session_id("bad id"));
    assert(!process_guard::valid_session_id("bad;rm"));
    assert(!process_guard::valid_session_id("a/b"));

    var pid: i32 = 0;
    var pgid: i32 = 0;
    let line = "  4321  4321 /opt/bin/python3 worker.py PATH=/usr/bin KACT_SESSION_ID=100-999 HOME=/tmp";
    assert(process_guard::parse_ps_match(line, "100-999", 900, 900, 100, pid, pgid));
    assert(pid == 4321 && pgid == 4321);

    // Prefix substring must NOT match another session id!
    assert(!process_guard::parse_ps_match(line, "100-99", 900, 900, 100, pid, pgid));
    // Must match at end of line too.
    let eol_line = "  5555  5555 /bin/worker KACT_SESSION_ID=100-999";
    assert(process_guard::parse_ps_match(eol_line, "100-999", 900, 900, 100, pid, pgid));
    assert(pid == 5555 && pgid == 5555);
    // Must skip self PID, self PGID, parent PID, and PID 1.
    assert(!process_guard::parse_ps_match(eol_line, "100-999", 5555, 900, 100, pid, pgid));
    assert(!process_guard::parse_ps_match(eol_line, "100-999", 900, 5555, 100, pid, pgid));
    assert(!process_guard::parse_ps_match(eol_line, "100-999", 900, 900, 5555, pid, pgid));
    assert(!process_guard::parse_ps_match("  1  1 /sbin/launchd KACT_SESSION_ID=100-999", "100-999", 900, 900, 100, pid, pgid));
}
