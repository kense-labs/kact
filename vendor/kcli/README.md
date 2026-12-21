# kcli (`v1.0.0`, `API_VERSION = 1`)

100% Pure-K declarative compile-time CLI framework — zero custom C/FFI, zero external dependencies.

## Highlights

- **Frozen Contract**: `kcli::API_VERSION = 1`.
- **Compile-time declarative derive**: Define options and subcommands once using orthogonal K decorators (`@Command`, `@Skip`, `@Flag`, `@Short`, `@ValueName`, `@Env`, `@ConfigKey`, `@Choices`, `@Required`, `@Repeatable`, `@Count`, `@Sensitive`, `@Global`, `@AllowDash`, `@Conflicts`, `@Requires`, `@Deprecated`, `@Positional`, `@Variadic`). Types (`bool`, `i64`, `i32`, `f64`, `u8[..N]`, `u8[>..]`, `i64[>..]`, `(u8[..63])[>..]`, `(u8[..255])[>..]`) and defaults are inferred directly from your `struct` / `root struct` via `fields<T>` and compile-time overloading.
- **Four-layer configuration precedence**: `CLI > Env > Config > Default` with distinct `present` vs `active` switch semantics (`--tls=false --insecure` allowed, `--tls --insecure` rejected), per-flag source tracking, and zero-dependency `config_parse_kv`.
- **Human & machine parity**: Injectable `Context` (`ctx_init_stdio` / `ctx_init_memory`) handles `is_tty`, `tty_cols`, `NO_COLOR`, `CLICOLOR_FORCE`, `TERM=dumb`, signal cancellation (`EXIT_CANCELED = 130`), `@Deprecated` stderr warnings, and zero-subprocess unit testing.
- **Safety by default**: `@Sensitive` flags are redacted (`<redacted>`) in help defaults, overflow diagnostics, and source reports; `validate_app` rejects typos in `conflicts_with`/`requires_flag` and invalid positional ordering.
- **Built-in help & shell completions**: Adaptive column-wrapped help (TTY ANSI color vs plain pipe), `bash` / `zsh` / `fish` scripts (`completion <shell>`), built-in `help`/`completion` completions, and dynamic runtime completion provider (`complete_words_with`).
- **Optional lightweight UI**: `style`, UTF-8 display-width aligned `Table`, TTY/pipe-aware `ProgressBar`, and `prompt` (`ask`, `ask_secret`, `confirm`).

## Verification Matrix

| Target | Suite | Result |
| --- | --- | --- |
| macOS arm64 | `k test` + `tests/e2e_verify.py` (31 E2E + PTY secret + `SIGINT -> 130`) | **17/17 unit, 31/31 E2E, 1,641/1,641 (100.00%) LLVM line coverage** |
| Linux aarch64 (OrbStack Ubuntu / GCC 15.2) | Native ELF + `tests/cross_platform_e2e.py` (incl. PTY secret + `SIGINT -> 130` + `bash -n`) | **39/39 PASS** |
| Windows AMD64 (4090 / Clang + MSVC SDK) | Native PE `.exe` + `tests/cross_platform_e2e.py` (incl. Win32 ConPTY `enable_vt` color, `NO_COLOR`, `read_line_noecho`, Ctrl-C -> `130`) | **39/39 PASS** |
| TLA+ TLC (`specs/tla/MergePrecedence.tla`) | 5 invariants, 2 sizes (up to 51M states / 16.8M distinct), 5/5 mutants | **VERDICT: PASS**, `escape hatches: 0` |
| CBMC 6.11.0 (`bmc/*.c`) | `strict_parse_i64` (6/6), `close_spelling` (7/7), `utf8_display_width` (8/8), 3/3 mutants | **VERIFIED**, `0 new escape hatches` |

## Quick Start

```sh
k test
python3 tests/e2e_verify.py
python3 verification/verify.py
```
