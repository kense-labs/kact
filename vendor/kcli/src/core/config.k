// Zero-dependency key=value / dotenv config loader feeding directly into ConfigEntry slices.
namespace kcli;

import std;

fn trim_ascii_ws(s: const u8[:]) -> const u8[:] {
    var a: i64 = 0;
    var b: i64 = s.len;
    while a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r') { a += 1; }
    while b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\r') { b -= 1; }
    return s[a..b];
}

// Parse lines of `key = value` (or `key=value`), skipping empty lines and `#` comments.
// Matching single or double quotes around values are stripped.
// Keys and values are borrowed directly from `text` (zero allocation beyond entries vector).
fn config_parse_kv(text: const u8[:], out_entries: ConfigEntry[>..]&) -> bool {
    out_entries.clear();
    var pos: i64 = 0;
    while pos < text.len {
        var end = pos;
        while end < text.len && text[end] != '\n' { end += 1; }
        let line = trim_ascii_ws(text[pos..end]);
        pos = if end < text.len { end + 1 } else { end };
        if line.len == 0 || line[0] == '#' { continue; }
        let raw_k, raw_v, has_eq = split_once(line, '=');
        if !has_eq { return false; }
        let k = trim_ascii_ws(raw_k);
        if k.len == 0 || contains(k, ' ') || contains(k, '\t') { return false; }
        var v = trim_ascii_ws(raw_v);
        if v.len >= 2 && ((v[0] == '"' && v[v.len - 1] == '"') || (v[0] == '\'' && v[v.len - 1] == '\'')) {
            v = v[1..v.len - 1];
        }
        out_entries.push(ConfigEntry { key: k, val: v });
    }
    return true;
}
