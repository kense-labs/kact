// Infrastructure Layer: Pure-K Workspace File Watcher (snapshot + mtime/size diff + ignore filtering).

namespace file_watcher;

import std;
import os;
import kboot_ddd;
import src.domain.workspace_ctx;
import src.domain.scheduler_ctx;

struct FileStamp {
    rel_path: u8[..255] = "",
    mtime: i64 = 0,
    size: i64 = 0,
}

fn is_default_ignored_dir(name: const u8[:]) -> bool {
    return name == ".git" || name == ".kact" || name == "node_modules" ||
           name == "build" || name == "target" || name == ".venv" || name == "__pycache__";
}

fn scan_dir_iter(root_dir: const u8[:], ws: const workspace_ctx::DevWorkspace&,
                 out: FileStamp[>..]&) {
    out.clear();
    var empty_ign: u8[..255][>..] = [];
    var stack: u8[..255][>..] = [];
    stack.push("");

    var entries_raw: u8[>..] = [];
    while stack.len > 0 && out.len < 8192 {
        let rel_dir = stack[stack.len - 1];
        stack.pop();
        let full_dir = if rel_dir.len == 0 { str(root_dir) } else { str(root_dir, "/", rel_dir[..]) };
        entries_raw.clear();
        if !list_dir(full_dir[..], entries_raw) { continue; }

        var pos: i64 = 0;
        while pos < entries_raw.len {
            var end = pos;
            while end < entries_raw.len && entries_raw[end] != '\n' { end += 1; }
            let name = entries_raw[pos..end];
            pos = end + 1;
            if name.len == 0 { continue; }

            let rel_p = if rel_dir.len == 0 { str(name) } else { str(rel_dir[..], "/", name) };
            if rel_p.len > 255 { continue; }
            if scheduler_ctx::is_path_ignored(ws, empty_ign[..], rel_p[..]) { continue; }

            let full_p = str(root_dir, "/", rel_p[..]);
            let kind = stat_kind(full_p[..], false);
            if kind == 2 {
                // Directory
                if is_default_ignored_dir(name) { continue; }
                stack.push(kboot_ddd::clip(rel_p[..], 255));
            } else if kind == 1 {
                // Regular file
                out.push(FileStamp {
                    rel_path: kboot_ddd::clip(rel_p[..], 255),
                    mtime: stat_mtime(full_p[..], false),
                    size: stat_size(full_p[..], false),
                });
            }
        }
    }
}

fn find_stamp(snaps: const FileStamp[:], rel_path: const u8[:]) -> i64 {
    for i in snaps.len {
        if snaps[i].rel_path[..] == rel_path { return i; }
    }
    return -1;
}

// Compute all created, modified, or deleted relative paths between two snapshots
fn diff_snapshots(prev: const FileStamp[:], curr: const FileStamp[:], changed_out: u8[..255][>..]&) {
    changed_out.clear();
    // Created or modified
    for i in curr.len {
        let p = curr[i].rel_path[..];
        let pi = find_stamp(prev, p);
        if pi < 0 || prev[pi].mtime != curr[i].mtime || prev[pi].size != curr[i].size {
            changed_out.push(curr[i].rel_path);
        }
    }
    // Deleted
    for i in prev.len {
        let p = prev[i].rel_path[..];
        if find_stamp(curr, p) < 0 {
            changed_out.push(prev[i].rel_path);
        }
    }
}
