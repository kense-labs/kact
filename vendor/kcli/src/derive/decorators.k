// Orthogonal compile-time decorators for kcli structs and fields.
// Every exported decorator here is actively honored by schema derivation and struct binding.
namespace kcli;

import std;

// Struct-level decorator (command path + summary).
decorator Command(path: const u8[:], summary: const u8[:]) on struct;

// Field-level decorators (flag / positional / control metadata).
decorator Skip() on field;
decorator Flag(name: const u8[:], summary: const u8[:]) on field;
decorator FlagAlias(name: const u8[:]) on field;
decorator Short(ch: u8) on field;
decorator ImplicitValue(val: const u8[:]) on field;
decorator ValueName(label: const u8[:]) on field;
decorator Env(var_name: const u8[:]) on field;
decorator ConfigKey(key: const u8[:]) on field;
decorator Choices(pipe_list: const u8[:]) on field;
decorator Required() on field;
decorator Repeatable() on field;
decorator Count() on field;
decorator Sensitive() on field;
decorator Global() on field;
decorator AllowDash() on field;
decorator Conflicts(other_flags: const u8[:]) on field;
decorator Requires(other_flags: const u8[:]) on field;
decorator Deprecated(reason: const u8[:]) on field;
decorator Positional(label: const u8[:], summary: const u8[:]) on field;
decorator Variadic() on field;
