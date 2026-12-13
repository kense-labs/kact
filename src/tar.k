namespace tar;

import std;
import os;
import .val;
import .glob;

let TYPE_REG: u8  = '0';
let TYPE_LNK: u8  = '1';
let TYPE_SYM: u8  = '2';
let TYPE_DIR: u8  = '5';
let TYPE_PAX: u8  = 'x';
let TYPE_GPAX: u8 = 'g';
let TYPE_GNU_LONGNAME: u8 = 'L';
let TYPE_GNU_LONGLINK: u8 = 'K';
let MODE_0644: i32 = 420;
let MODE_0755: i32 = 493;
let MODE_0777: i32 = 511;
let MODE_MASK: i32 = 4095;

fn write_octal(hdr: u8[:], off: i64, width: i64, value: u64) {
    // Write width-1 octal digits followed by NUL
    var v = value;
    hdr[off + width - 1] = 0;
    var i = width - 2;
    while i >= 0 {
        hdr[off + i] = ('0' + (v & 7)) as! u8;
        v = v >> 3;
        i -= 1;
    }
}

fn parse_octal(field: const u8[:]) -> u64 {
    if field.len > 0 && (field[0] & 0x80) != 0 {
        // Base-256 GNU/POSIX binary encoding
        var v: u64 = field[0] & 0x7F;
        for i in 1..field.len {
            v = (v << 8) | field[i];
        }
        return v;
    }
    var v: u64 = 0;
    for c in field {
        if c == 0 { break; }
        if c == ' ' { continue; }
        if c >= '0' && c <= '7' {
            v = (v << 3) | (c - '0');
        }
    }
    return v;
}

fn write_str(hdr: u8[:], off: i64, max_len: i64, s: const u8[:]) {
    let n = if s.len < max_len { s.len } else { max_len };
    for i in n { hdr[off + i] = s[i]; }
}

fn append_pax_record(out: u8[>..]&, key: const u8[:], value: const u8[:]) {
    // Format: "<len> <key>=<value>\n" where len includes itself
    let base = 1 + key.len + 1 + value.len + 1;
    var digits: i64 = 1;
    var total = base + digits;
    loop {
        var d: i64 = 0;
        var t = total;
        while t > 0 { d += 1; t /= 10; }
        if d == digits { break; }
        digits = d;
        total = base + digits;
    }
    format(out, total, " ", key, "=", value, "\n");
}

fn append_raw_header(out: u8[>..]&, name: const u8[:], linkname: const u8[:],
                     mode: i32, size: i64, mtime: i64, typeflag: u8) {
    var hdr: u8[512] = [0; 512];
    write_str(hdr[..], 0, 100, name);
    write_octal(hdr[..], 100, 8, (mode & MODE_MASK) as u64);
    write_octal(hdr[..], 108, 8, 0);
    write_octal(hdr[..], 116, 8, 0);
    write_octal(hdr[..], 124, 12, if size > 0 { size as u64 } else { 0 });
    write_octal(hdr[..], 136, 12, if mtime > 0 { mtime as u64 } else { 0 });
    for i in 148..156 { hdr[i] = ' '; }
    hdr[156] = typeflag;
    write_str(hdr[..], 157, 100, linkname);
    write_str(hdr[..], 257, 6, "ustar");
    hdr[262] = 0;
    hdr[263] = '0';
    hdr[264] = '0';
    // Checksum
    var csum: u64 = 0;
    for i in 512 { csum += hdr[i]; }
    write_octal(hdr[..], 148, 7, csum);
    hdr[155] = ' ';
    out.append(hdr[..]);
}

fn append_entry_bytes(out: u8[>..]&, name: const u8[:], linkname: const u8[:],
                      mode: i32, mtime: i64, typeflag: u8, data: const u8[:]) {
    var clean_name = name;
    while clean_name.len > 0 && clean_name[0] == '/' { clean_name = clean_name[1..]; }
    if clean_name.len == 0 { return; }

    let need_pax = clean_name.len > 99 || linkname.len > 99 || data.len > 8589934591;
    if need_pax {
        var pax: u8[>..] = [];
        if clean_name.len > 99 { append_pax_record(pax, "path", clean_name); }
        if linkname.len > 99 { append_pax_record(pax, "linkpath", linkname); }
        if data.len > 8589934591 {
            var sz: u8[>..] = [];
            format(sz, data.len);
            append_pax_record(pax, "size", sz);
        }
        append_raw_header(out, "PaxHeader", "", MODE_0644, pax.len, mtime, TYPE_PAX);
        out.append(pax);
        let rem = pax.len % 512;
        if rem != 0 {
            for i in 512 - rem { out.push(0); }
        }
    }

    let size = if typeflag == TYPE_REG { data.len } else { 0 };
    append_raw_header(out, clean_name, linkname, mode, size, mtime, typeflag);
    if size > 0 {
        out.append(data);
        let rem = size % 512;
        if rem != 0 {
            for i in 512 - rem { out.push(0); }
        }
    }
}

fn append_file_bytes(out: u8[>..]&, name: const u8[:], mode: i32, data: const u8[:]) {
    append_entry_bytes(out, name, "", mode, time_ns() / 1000000000, TYPE_REG, data);
}

fn append_dir_entry(out: u8[>..]&, name: const u8[:], mode: i32) {
    var dname: u8[>..] = [];
    dname.append(name);
    if dname.len > 0 && dname[dname.len - 1] != '/' { dname.push('/'); }
    append_entry_bytes(out, dname, "", mode, time_ns() / 1000000000, TYPE_DIR, "");
}

fn finish(out: u8[>..]&) {
    for i in 1024 { out.push(0); }
}

// Pack a host directory or single file into `out` (appending tar stream + trailer).
// If prefix is non-empty, entries are prefixed with `prefix/`.
// If use_gitignore is true, respects `.gitignore` in root_dir (and skips `.git/` if skip_git is true).
fn pack_dir(root_dir: const u8[:], prefix: const u8[:], use_gitignore: bool, skip_git: bool, out: u8[>..]&) -> bool {
    let rk = stat_kind(root_dir, true);
    if rk == 0 { return false; }
    if rk == 1 {
        var fdata: u8[>..] = [];
        if !read_file(root_dir, fdata) { return false; }
        let mode = stat_mode(root_dir, true);
        let mtime = stat_mtime(root_dir, true);
        let base = if prefix.len > 0 { prefix } else { val::path_base(root_dir) };
        append_entry_bytes(out, base, "", if mode >= 0 { mode } else { MODE_0644 }, mtime, TYPE_REG, fdata);
        finish(out);
        return true;
    }

    var gitignore_text: u8[>..] = [];
    if use_gitignore {
        let gi_path = val::path_join(root_dir, ".gitignore");
        let _ = read_file(gi_path, gitignore_text);
    }

    // Iterative DFS stack of relative paths
    var rel_buf: u8[>..] = [];
    var offs: i64[>..<] = [];
    var lens: i64[>..<] = [];
    offs.push(0);
    lens.push(0); // root ""

    while offs.len > 0 {
        let off = offs.pop();
        let len = lens.pop();
        let rel = rel_buf[off..off + len];
        let full = if rel.len == 0 { str(root_dir) } else { val::path_join(root_dir, rel) };

        var listing: u8[>..] = [];
        if !list_dir(full, listing) { continue; }

        // Push in reverse order so DFS visits sorted order
        var names_start: i64[>..] = [];
        var names_end: i64[>..] = [];
        var pos: i64 = 0;
        while pos < listing.len {
            var nl = pos;
            while nl < listing.len && listing[nl] != '\n' { nl += 1; }
            if nl > pos {
                names_start.push(pos);
                names_end.push(nl);
            }
            pos = nl + 1;
        }

        for idx in names_start.len {
            let name = listing[names_start[idx]..names_end[idx]];
            if skip_git && rel.len == 0 && name == ".git" { continue; }
            let child_rel = if rel.len == 0 { str(name) } else { str(rel, "/", name) };
            let child_full = val::path_join(root_dir, child_rel);
            let kind = stat_kind(child_full, false);
            let is_d = kind == 2;
            if use_gitignore && gitignore_text.len > 0 {
                if glob::gitignore_match_lines(gitignore_text, child_rel, is_d) {
                    continue;
                }
            }
            let tar_path = if prefix.len == 0 {
                str(child_rel)
            } else {
                val::path_join(prefix, child_rel)
            };
            let mode = stat_mode(child_full, false);
            let mtime = stat_mtime(child_full, false);
            if kind == 3 {
                var target: u8[>..] = [];
                if readlink(child_full, target) {
                    append_entry_bytes(out, tar_path, target, MODE_0777, mtime, TYPE_SYM, "");
                }
            } else if kind == 2 {
                var dpath: u8[>..] = [];
                dpath.append(tar_path);
                if dpath.len > 0 && dpath[dpath.len - 1] != '/' { dpath.push('/'); }
                append_entry_bytes(out, dpath, "", if mode >= 0 { mode } else { MODE_0755 }, mtime, TYPE_DIR, "");
                let co = rel_buf.len;
                rel_buf.append(child_rel);
                offs.push(co);
                lens.push(child_rel.len);
            } else if kind == 1 {
                var fdata: u8[>..] = [];
                if read_file(child_full, fdata) {
                    append_entry_bytes(out, tar_path, "", if mode >= 0 { mode } else { MODE_0644 }, mtime, TYPE_REG, fdata);
                }
            }
        }
    }
    finish(out);
    return true;
}

// ---- Tar Reader / Extractor ----

struct TarEntry {
    name: val::Str = val::Str { .. },
    linkname: val::Str = val::Str { .. },
    typeflag: u8 = '0',
    mode: i32 = 420,
    mtime: i64 = 0,
    data_off: i64 = 0,
    data_len: i64 = 0,
}

fn cstr_slice(s: const u8[:]) -> const u8[:] {
    for i in s.len {
        if s[i] == 0 { return s[..i]; }
    }
    return s;
}

fn parse_pax_fields(data: const u8[:], pax_path: u8[>..]&, pax_link: u8[>..]&, pax_size: i64&) {
    var pos: i64 = 0;
    while pos < data.len {
        let sp = find(data[pos..], " ");
        if sp <= 0 { break; }
        let rec_len, ok = parse_int(data[pos..pos + sp]);
        if !ok || rec_len <= sp + 1 || pos + rec_len > data.len { break; }
        let rec = data[pos + sp + 1..pos + rec_len];
        var body = rec;
        if body.len > 0 && body[body.len - 1] == '\n' { body = body[..body.len - 1]; }
        let eq = find(body, "=");
        if eq > 0 {
            let k = body[..eq];
            let v = body[eq + 1..];
            if k == "path" { pax_path.clear(); pax_path.append(v); }
            else if k == "linkpath" { pax_link.clear(); pax_link.append(v); }
            else if k == "size" {
                let sv, sok = parse_int(v);
                if sok { pax_size = sv; }
            }
        }
        pos += rec_len;
    }
}

// Parse tar bytes into entries list (name/linkname stored in pool, data_off/data_len index into archive).
fn parse_entries(archive: const u8[:], pool: val::Pool&, entries: TarEntry[>..]&) -> bool {
    var pos: i64 = 0;
    var pax_path: u8[>..] = [];
    var pax_link: u8[>..] = [];
    var pax_size: i64 = -1;
    var gnu_name: u8[>..] = [];
    var gnu_link: u8[>..] = [];

    while pos + 512 <= archive.len {
        let hdr = archive[pos..pos + 512];
        var all_zero = true;
        for i in 512 { if hdr[i] != 0 { all_zero = false; break; } }
        if all_zero { break; }

        let typeflag = hdr[156];
        let mode = parse_octal(hdr[100..108]) as! i32;
        var size = parse_octal(hdr[124..136]) as! i64;
        let mtime = parse_octal(hdr[136..148]) as! i64;
        pos += 512;
        if pax_size >= 0 && typeflag != TYPE_PAX && typeflag != TYPE_GPAX {
            size = pax_size;
        }
        if size < 0 || size > archive.len - pos { return false; }
        let data_off = pos;
        let blocks = (size + 511) / 512;
        pos += blocks * 512;

        if typeflag == TYPE_PAX {
            parse_pax_fields(archive[data_off..data_off + size], pax_path, pax_link, pax_size);
            continue;
        }
        if typeflag == TYPE_GPAX {
            continue;
        }
        if typeflag == TYPE_GNU_LONGNAME {
            gnu_name.clear();
            gnu_name.append(cstr_slice(archive[data_off..data_off + size]));
            continue;
        }
        if typeflag == TYPE_GNU_LONGLINK {
            gnu_link.clear();
            gnu_link.append(cstr_slice(archive[data_off..data_off + size]));
            continue;
        }

        var full_name: u8[>..] = [];
        if pax_path.len > 0 {
            full_name.append(pax_path);
        } else if gnu_name.len > 0 {
            full_name.append(gnu_name);
        } else {
            let pfx = cstr_slice(hdr[345..500]);
            let nm = cstr_slice(hdr[0..100]);
            if pfx.len > 0 {
                full_name.append(pfx);
                full_name.push('/');
            }
            full_name.append(nm);
        }

        var full_link: u8[>..] = [];
        if pax_link.len > 0 {
            full_link.append(pax_link);
        } else if gnu_link.len > 0 {
            full_link.append(gnu_link);
        } else {
            full_link.append(cstr_slice(hdr[157..257]));
        }

        pax_path.clear();
        pax_link.clear();
        pax_size = -1;
        gnu_name.clear();
        gnu_link.clear();

        let tf = if typeflag == 0 { TYPE_REG } else { typeflag };
        entries.push(TarEntry {
            name: val::intern(pool, full_name),
            linkname: val::intern(pool, full_link),
            typeflag: tf,
            mode: mode,
            mtime: mtime,
            data_off: data_off,
            data_len: size,
        });
    }
    return true;
}

// Extract tar archive safely under dest_dir.
fn extract_to_dir(archive: const u8[:], dest_dir: const u8[:]) -> bool {
    if !val::mkdir_all(dest_dir) { return false; }
    var pool = val::Pool { .. };
    var entries: TarEntry[>..] = [];
    if !parse_entries(archive, pool, entries) { return false; }
    for e in entries {
        let raw = val::sget(pool, e.name);
        // Strip leading slashes and reject path traversal
        var rel = raw;
        while rel.len > 0 && rel[0] == '/' { rel = rel[1..]; }
        if rel.len == 0 || rel == "." || rel == "./" { continue; }
        let cleaned = val::path_clean(rel);
        if cleaned == ".." || starts_with(cleaned, "../") { continue; }
        let dst = val::path_join(dest_dir, cleaned);
        if e.typeflag == TYPE_DIR {
            let _ = val::mkdir_all(dst);
        } else if e.typeflag == TYPE_SYM {
            let ltarget = val::sget(pool, e.linkname);
            if ltarget.len == 0 || ltarget[0] == '/' || ltarget[0] == '\\' { return false; }
            let entry_dir = val::path_dir(cleaned);
            let resolved_rel = if entry_dir == "." || entry_dir.len == 0 {
                val::path_clean(ltarget)
            } else {
                val::path_clean(val::path_join(entry_dir, ltarget))
            };
            if resolved_rel[..] == ".." || starts_with(resolved_rel[..], "../") { return false; }
            let parent = val::path_dir(dst);
            let _ = val::mkdir_all(parent);
            let _ = delete_file(dst);
            let _ = symlink(ltarget, dst);
        } else if e.typeflag == TYPE_REG {
            let parent = val::path_dir(dst);
            let _ = val::mkdir_all(parent);
            let slice = archive[e.data_off..e.data_off + e.data_len];
            if !write_file(dst, slice) { return false; }
            if e.mode > 0 { let _ = chmod(dst, e.mode); }
        }
    }
    return true;
}
