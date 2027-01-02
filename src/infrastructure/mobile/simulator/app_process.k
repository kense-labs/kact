// The standard K process API has one-shot stdin. A private POSIX FIFO keeps
// the scaffold's --kact-ipc stream open across requests. Each event is sent
// exactly once, even if the subsequent RENDER fails.
namespace simulator_app_process;

import std;
import os;
import hex;
import .tools;
import src.infrastructure.mobile.host_exec;

struct Process {
    handle: i64 = -1,
    directory: u8[..1024] = "",
}

fn close(app: Process&) {
    if app.handle >= 0 {
        let _ = host_exec::terminate_and_reap(app.handle, 300);
        app.handle = -1;
    }
    if app.directory.len > 0 {
        let _ = delete_file(str(app.directory[..], "/input")[..]);
        let _ = delete_dir(app.directory[..]);
        app.directory.clear();
    }
}

fn start(app: Process&, binary: const u8[:], err: u8[>..]&) -> bool {
    var folder: u8[>..] = [];
    if !create_temp_dir("kmobile-ipc-", folder) { err.append("Cannot create a private IPC directory"); return false; }
    if folder.len > 1024 || !chmod(folder[..], 448) {
        let _ = delete_dir(folder[..]); err.append("Cannot protect IPC directory"); return false;
    }
    app.directory.append(folder[..]);
    let fifo = str(folder[..], "/input");
    var data: u8[>..] = [];
    var mkfifo: u8[>..] = [];
    if !host_exec::find_bin("mkfifo", mkfifo) ||
       !simulator_tools::command(mkfifo[..], ["-m", "600", fifo[..]], 3000, data, err) {
        close(app); return false;
    }
    var args: u8[>..] = [];
    // Paths are positional arguments, never shell syntax. Opening the pipe for
    // read and write keeps EOF from terminating the app between input batches.
    let argv: const u8[:][6] = ["/bin/sh", "-c", "exec \"$1\" --kact-ipc 0<>\"$2\"", "--", binary, fifo[..]];
    for a in argv { host_exec::push_arg(args, a); }
    args.push(0);
    app.handle = proc_spawn_ex(args[..], "", "", true, "", true, true);
    if app.handle < 0 { err.append("Unable to run app.k"); close(app); return false; }
    return true;
}

fn render(app: const Process&, events: const u8[:], kmob: u8[>..]&, err: u8[>..]&) -> bool {
    if app.handle < 0 || (proc_poll(app.handle, 0) & 4) != 0 {
        err.append("The K app exited. Reload to start a fresh process."); return false;
    }
    let fifo = str(app.directory[..], "/input");
    let batch = str(events, "RENDER\n");
    var args: u8[>..] = [];
    host_exec::push_arg(args, "-c"); host_exec::push_arg(args, "exec /bin/cat > \"$1\"");
    host_exec::push_arg(args, "--"); host_exec::push_arg(args, fifo[..]);
    var ignored: u8[>..] = [];
    if host_exec::run_bin("/bin/sh", args[..], batch[..], ignored, err, 3000) != 0 { return false; }
    var raw: u8[>..] = [];
    let start = clock_ns();
    var from: i64 = 0;
    while (clock_ns() - start) / 1000000 < 5000 && raw.len < 2097152 && !is_cancelled() {
        let status = proc_poll(app.handle, 50);
        if status < 0 { break; }
        if (status & 2) != 0 {
            ignored.clear();
            let _ = proc_read_err(app.handle, ignored, 65536);
        }
        let n = proc_read_out(app.handle, raw, 65536);
        if n <= 0 && (status & 4) != 0 { break; }
        if n <= 0 { continue; }
        while from < raw.len {
            let eol = find(raw[from..], "\n");
            if eol < 0 { break; }
            let line = trim(raw[from..from+eol]);
            from += eol + 1;
            if starts_with(line, "FRAME ") {
                if hex::decode(kmob, line[6..]) && kmob.len >= 32 { return true; }
                err.append("Malformed KMOB frame"); return false;
            }
        }
    }
    err.append("The app did not return a complete --kact-ipc frame");
    return false;
}
