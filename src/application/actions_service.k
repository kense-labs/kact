// Application Layer: Bridge preserving 100% of original kact GitHub Actions runner capabilities.

namespace actions_service;

import std;
import src.cli;

fn run_actions_cli(argv: const u8[:][:]) -> i32 {
    return cli::run_cli(argv);
}
