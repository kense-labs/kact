import std;
import os;
import src.interfaces.cli_router;

extern fn c_exit(code: i32) = "exit";

fn main() {
    let argv = args();
    let code = cli_router::run_main(argv);
    flush_stdout();
    flush_stderr();
    if code != 0 {
        c_exit(code);
    }
}
