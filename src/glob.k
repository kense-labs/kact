namespace glob;

import std;

// Match a single path segment (no '/') against a glob segment with *, ?, [a-z], [!a-z], \esc.
recursive fn match_seg(pat: const u8[:], pi: i64, text: const u8[:], ti: i64) -> bool {
    var p = pi;
    var t = ti;
    while p < pat.len {
        let c = pat[p];
        if c == '*' {
            while p < pat.len && pat[p] == '*' { p += 1; }
            if p == pat.len { return true; }
            var k = t;
            while k <= text.len {
                if match_seg(pat, p, text, k) { return true; }
                k += 1;
            }
            return false;
        } else if c == '?' {
            if t >= text.len { return false; }
            p += 1;
            t += 1;
        } else if c == '[' {
            if t >= text.len { return false; }
            var q = p + 1;
            var neg = false;
            if q < pat.len && (pat[q] == '!' || pat[q] == '^') {
                neg = true;
                q += 1;
            }
            var matched = false;
            var closed = false;
            let ch = text[t];
            var first = true;
            while q < pat.len {
                if pat[q] == ']' && !first {
                    closed = true;
                    q += 1;
                    break;
                }
                first = false;
                var lo = pat[q];
                if lo == '\\' && q + 1 < pat.len { q += 1; lo = pat[q]; }
                if q + 2 < pat.len && pat[q + 1] == '-' && pat[q + 2] != ']' {
                    var hi = pat[q + 2];
                    var adv = 3;
                    if hi == '\\' && q + 3 < pat.len { hi = pat[q + 3]; adv = 4; }
                    if ch >= lo && ch <= hi { matched = true; }
                    q += adv;
                } else {
                    if ch == lo { matched = true; }
                    q += 1;
                }
            }
            if !closed {
                if ch != '[' { return false; }
                p += 1;
                t += 1;
            } else {
                if neg { matched = !matched; }
                if !matched { return false; }
                p = q;
                t += 1;
            }
        } else if c == '\\' && p + 1 < pat.len {
            if t >= text.len || text[t] != pat[p + 1] { return false; }
            p += 2;
            t += 1;
        } else {
            if t >= text.len || text[t] != c { return false; }
            p += 1;
            t += 1;
        }
    }
    return t == text.len;
}

// Match full slash-separated path against glob pattern supporting ** (0 or more path segments).
recursive fn match_path_rec(pat: const u8[:], p0: i64, path: const u8[:], t0: i64) -> bool {
    var pi = p0;
    var ti = t0;
    while pi < pat.len && pat[pi] == '/' { pi += 1; }
    while ti < path.len && path[ti] == '/' { ti += 1; }
    if pi >= pat.len && ti >= path.len { return true; }
    if pi >= pat.len { return false; }

    var pe = pi;
    while pe < pat.len && pat[pe] != '/' { pe += 1; }
    let pseg = pat[pi..pe];

    if pseg == "**" {
        // Match 0 segments
        if match_path_rec(pat, pe, path, ti) { return true; }
        // Or consume 1 segment of path and stay on **
        if ti < path.len {
            var te = ti;
            while te < path.len && path[te] != '/' { te += 1; }
            return match_path_rec(pat, pi, path, te);
        }
        return false;
    }

    if ti >= path.len { return false; }
    var te = ti;
    while te < path.len && path[te] != '/' { te += 1; }
    let tseg = path[ti..te];

    if !match_seg(pseg, 0, tseg, 0) { return false; }
    return match_path_rec(pat, pe, path, te);
}

fn match_path(pat: const u8[:], path: const u8[:]) -> bool {
    return match_path_rec(pat, 0, path, 0);
}

// Gitignore-style single pattern match against a relative slash-separated path (e.g. "a/b/c.txt").
// Returns: 0 = no match, 1 = positive match, -1 = negative (!pattern) match.
fn gitignore_rule_match(raw_pat: const u8[:], rel_path: const u8[:], is_dir: bool) -> i32 {
    var p = raw_pat;
    // Trim trailing spaces (unless escaped)
    while p.len > 0 && (p[p.len - 1] == '\r' || p[p.len - 1] == '\n') { p = p[..p.len - 1]; }
    if p.len == 0 || p[0] == '#' { return 0; }
    var neg = false;
    if p[0] == '!' {
        neg = true;
        p = p[1..];
    } else if p.len >= 2 && p[0] == '\\' && (p[1] == '#' || p[1] == '!') {
        p = p[1..];
    }
    if p.len == 0 { return 0; }
    var dir_only = false;
    if p[p.len - 1] == '/' {
        dir_only = true;
        p = p[..p.len - 1];
    }
    if p.len == 0 { return 0; }
    if dir_only && !is_dir { return 0; }

    var anchored = false;
    if p[0] == '/' {
        anchored = true;
        p = p[1..];
    } else if find(p, "/") >= 0 {
        anchored = true;
    }

    var matched = false;
    if anchored {
        matched = match_path(p, rel_path);
    } else {
        // Match against basename or any suffix segment
        let slash = rfind(rel_path, "/");
        let base = if slash >= 0 { rel_path[slash + 1..] } else { rel_path };
        matched = match_seg(p, 0, base, 0);
    }
    if !matched { return 0; }
    return if neg { -1 } else { 1 };
}

// Evaluate a list of newline-separated gitignore patterns against rel_path.
// Last matching rule wins.
fn gitignore_match_lines(patterns_text: const u8[:], rel_path: const u8[:], is_dir: bool) -> bool {
    var matched = false;
    var pos = 0;
    while pos < patterns_text.len {
        var nl = pos;
        while nl < patterns_text.len && patterns_text[nl] != '\n' { nl += 1; }
        let line = patterns_text[pos..nl];
        let r = gitignore_rule_match(line, rel_path, is_dir);
        if r > 0 { matched = true; }
        else if r < 0 { matched = false; }
        pos = nl + 1;
    }
    return matched;
}
