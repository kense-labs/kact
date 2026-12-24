import std;
import os;
import src.krun_rt;
import src.interfaces.cli_router;

extern fn c_exit(code: i32) = "exit";

fn main() {
    let argv = args();
    let code = cli_router::run_main(argv);
    krun_rt::shutdown_managed();
    flush_stdout();
    flush_stderr();
    if code != 0 {
        c_exit(code);
    }
}
