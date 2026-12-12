import std;
import os;
import src.cli;

extern fn c_exit(code: i32) = "exit";

fn main() {
    let argv = args();
    let code = cli::run_cli(argv);
    flush_stdout();
    flush_stderr();
    if code != 0 {
        c_exit(code);
    }
}
