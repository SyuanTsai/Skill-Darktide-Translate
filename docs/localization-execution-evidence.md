<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Localization execution evidence

This document specifies controlled LuaJIT execution evidence for localization coverage.

## Static named locale constants

Named locale expressions may concatenate string literals with a top-level, single-name local initialized by one string literal, or with `name.member` from a top-level local initialized by a table of unique identifier keys and string literal values. Each local name must occur in exactly one declaration, have no use before that declaration and no assignment anywhere. Every use must be an operand in a completely proven named-field concatenation. Table members must exist; bracket indexing, table escapes, aliases, member writes and metatable changes invalidate the whole binding. Unsupported declaration or expression shapes remain blocked.

In a localization unit, `zh-cn` may additionally concatenate one unshadowed `Localize("loc_…")` call with string literals or these proven constants; the key must match `loc_[A-Za-z0-9_]+`. Existing `en` and `zh-tw` Localize rules remain unchanged; this call form does not extend to other keys. Any repeated key except `zh-tw` within the same unit follows Lua's last-value semantics, including `en`, `ru` and non-language keys such as `id`, only when none of its values starts with a table constructor. Every occurrence must independently satisfy its existing literal or expression proof. Repeated `zh-tw`, keys in non-unit constructors, localization entry keys and output keys remain blocked.

Canonical expressions retain the original tokens and constant-dependent fields still require prelude review, including other locales and overwritten English values. Consequently a changed constant in OLD versus NEW continues to trigger `opaque_expression_prelude_changed` and the existing controlled-execution rules; this feature does not substitute evaluated constants for the prelude or survival checks. If controlled execution is triggered in a file with otherwise permitted duplicate language keys, the driver's collision audit rejects those duplicates with `execution_key_collision`, leaving the workset blocked. Duplicate unit keys in one table constructor follow the duplicate constructor key rule below.

### Constant string tables in execution comparison

This rule is separate from the static proof above and does not change it. It
lets the controlled-execution comparison resolve a value that is exactly
`name.key` or `name["key"]` (Markers `mod_name["en"]`), or a top-level `..`
concatenation of string literals and such references with at least one
reference and no parentheses (Markers `mod_description`). A reference is
resolved only when all of these hold:
- Every declaration of `name` is at chunk level, as `local name = { … }`.
  A reference binds to the nearest declaration before it, as in Lua lexical
  scope (Markers declares `colours` twice).
- Every key is an identifier or a plain string literal (`["zh-tw"]`) and occurs
  once.
- Every value is one string literal.
- The index is an identifier after `.` or one plain string literal inside
  `[ ]`. A concatenation, variable or call in the index is not resolved.
- The key exists in the bound declaration.
- Every other occurrence of `name` is such a member read of a key of its bound
  declaration,
  and that read is not followed by `=`, `.`, `[`, `:`, `(`, `{` or a string. A
  read followed by `,` must be inside a call, constructor or index. Member
  names after `.`/`:` and constructor field keys do not count as occurrences.
  So an alias, a passed table, a shadowing parameter or local, a member write,
  a computed index or a use before the declaration leaves the table unproven.

The same references may also read a mod string field `mod.<field>` (Markers
OLD `mod_description` ends with `mod.version`). The scanner records `mod` with
the fields it proves, and a read binds to the fields assigned before it. A
field is proven only when all of these hold:
- The file starts with `local mod = get_mod("<literal>")`; there is no other
  `get_mod` and no other `mod` declaration, parameter or loop variable.
- The field is assigned exactly once, as a chunk-level statement
  `mod.<field> = "<literal>"` that is not part of a multiple assignment, with
  only that one string literal as its value. Any other write to the field
  (`mod.<field> =` anywhere, a multiple-assignment target, or
  `function mod.<field>`) leaves it unproven.
- Every other use of `mod` is `mod.<identifier>` or `mod:<identifier>`. A
  computed `mod[...]` access, or `mod` passed, aliased or returned as a value,
  leaves every field unproven.
- The file never names `mod:io_dofile`, `dofile`, `loadstring`, `loadfile`,
  `load`, `require_mod`, `rawset`, `rawget`, `setmetatable`, `getmetatable`,
  `setfenv`, `getfenv`, `_G`, `_ENV` or `debug`, and has no `goto`. So no
  other code can reach `mod` while the chunk runs, and control cannot jump
  back before the assignment.
- The read is exactly `mod.<field>` inside the resolved expression, at a byte
  position after the assignment.

Any other expression keeps the existing comparison. In game-source mode, an
expression without a proven value still raises `execution_static_mismatch`.
The resolved constant must equal the observed value (the construction row in
game-source mode). This cross-check covers `mod_name` and `mod_name_boring`.

### Setting-derived mod_name_pizazz call

`mod_name_pizazz` is accepted only under a proven `toggle_pizazz_v1` or
`toggle_pizazz_v2` template, and only when both its `en` and `zh-tw` values
have the form `mod.f(<constant member>, <args>)`, where:
- `f` is a mod-local function, defined once at chunk level as
  `mod.f = function` or `function mod.f`. There is no other write to `mod.f`,
  no computed `mod[...]` access, and no `rawset`/`setmetatable` on `mod`.
- The text argument resolves as a constant table member (rule above).
- Every other argument is a number, `true`/`false`, or a constructor of
  numbers.

The scanner then marks the unit `settingDerivedCall`. The execution comparison
accepts its observed construction value only when that value is a plain
string. The repeated raw runs and the audit run must still produce identical
output, so the call is deterministic. The row is never a translation unit:
the apply plan rejects any action that would edit or remove its `zh-tw`, and a
`NONE` or preserved action leaves the bytes unchanged. Any other call, an
unmarked unit or a symbolic observed value raises
`execution_static_mismatch:return/mod_name_pizazz`. The existing decisions
still block any overwrite or drop of an OLD `zh-tw`.

## Controlled LuaJIT execution evidence

The workset attempts execution when OLD or raw NEW coverage reports one of
the five reasons a successful execution proof can clear:
`opaque_call_sequence_changed`, `opaque_expression_prelude_changed`,
`document_prelude_unproven`, `uncovered_language_fields`, or
`generated_prerequisite_opaque_expression`. Both files must pass the same
receipt-bound LuaJIT integrity check. Each runs twice as text in fresh processes
with JIT disabled. A third run records constructor fields and subsequent writes
through proxies to detect collisions, including duplicate constructor fields.
All three sorted JSON outputs must agree byte for byte. The process deadline
is 60 seconds per run, the instruction budget is 50 million and the input
and output limits are each 4 MiB. Paths supplied to `mod:io_dofile` select
only in-memory bytes bound to a relative path and a verified SHA-256.
Pass bindings to `Invoke-LuaLocalizationExecution -Sideloads` as records with
a slash-separated relative `path`, a `byte[]` named `bytes`, and lowercase
hexadecimal `sha256`. The engine returns the decoded JSON in `output` on success.
The JSON includes `symbolCount`, the number of private symbolic nodes created
during the run, and `loadedSideloads`, the bound paths actually loaded in order
of first use. The driver retains each symbolic node for the full run and
charges each creation to the output budget.

### Pinned game-source dependencies

The optional `-GameSourceRoot` enables the immutable dependency set in
`skills/auto-update-darktide-mod/assets/game-source-pin.json`. Each pin field
has one defined purpose:

- `schemaVersion` selects the supported pin format.
- `repository`, `commit`, and `gameVersion` identify the authorized source
  repository, revision, and game release recorded in execution evidence.
- `files` maps every allowed repository-relative Lua path to the SHA-256 of its
  raw Git blob. A dependency must be listed here before it can be loaded.
- `preload` lists modules to execute, in order, before the localization chunk.
- `globals` lists names pinned game modules may write; `exportGlobals` lists
  the subset visible to the main chunk.
- `stringExtensions` lists members pinned game modules may add to the sandbox
  `string` table; `exportStringExtensions` lists the subset visible to the main
  chunk.
- `exportSources` maps each exported name (`global.Name` or `string.member`)
  to the pinned file that owns it. It supplies the path used by
  `execution_game_source_unavailable:<path>` when an export cannot be loaded.
- `callTimePureFunctions` declares audited call-time functions by function
  path, pinned source path, and SHA-256. The PowerShell host validates the
  format. If any declared digest differs from its `files` entry, the entire
  list is disabled and all functions use the unlisted-function path.
- `stubGlobals` lists empty engine stand-ins visible only to pinned modules.
- `stubMemberWrites` lists stub members a pinned module may initialize once with
  a function. Each entry is `<stubGlobals name>.<member>`.
- `absentEngineGlobals` is a sorted, unique list of engine-device global names
  that are absent in the controlled execution environment. A pinned module may
  use `rawget(_G, name)` and obtain `nil` while it is loading. A later read
  fails with `execution_absent_engine_global:<name>`. Since `nil` cannot carry
  provenance, the loader conservatively taints tables reachable from a module
  that read an absent name, including closure data and tables obtained from
  other modules. Reads during another module's load propagate the originating
  absent name, including transitively when a nested writer observes the absent
  name only after the reader has finished loading. A main-chunk or post-load
  read fails immediately, or as soon as a later observation establishes that
  its writer was tainted. The executing function's owner determines whether the
  read is load-time even when one module calls another during loading. This also
  covers dynamically created closures: their lexical source determines their
  owner, including when a LuaJIT tail call removes the caller's stack frame.
  Module execution and wrapped game calls save the previous guest reader and
  restore it after the protected call, whether it succeeds or fails. On entry,
  each registered game chunk sets the reader to its own module and function;
  a main or sideload chunk sets it to the main owner and its own function.
  Reader and hook caller walks recognize LuaJIT `main` frames only when the
  exact chunk function is registered as game-owned or main-owned. An
  unregistered `main` frame is not assigned ownership by these walks. `require`
  and `rawget` use guest ownership only while a game module is executing; main
  reads do not inherit a guest reader left by a tail call. A main `require`
  therefore receives the usual read-only proxy, and a main `rawget` follows the
  main-chunk rules.
  Before guest execution, the driver captures the function identities of the
  pinned LuaJIT's Lua-bytecode standard-library builtins in a separate
  `trustedBuiltins` set. Owner resolution and hook reader tracking skip only
  these exact functions; their source names and line numbers do not confer
  trust. Guest callbacks called by a builtin are still resolved normally, and
  every other unknown function source still fails closed. Builtins are not
  registered as driver helpers and retain the ordinary taint traversal and
  proxy-argument checks. Their existing `math`, `string`, and `table` bindings
  remain wrapped; no additional member is exposed. When one of these bindings
  returns to game code after a guest tail call, the binding restores the
  remaining guest caller using registered function identities and the same
  fail-closed owner resolver. Registered module chunks can appear as `main`
  frames in LuaJIT and are recognized by identity. A `table.remove` or
  `table.move` write to a game proxy or a copy of one passed to a game call
  fails immediately as `execution_game_data_mutated`.
  `tests/fixtures/localization-execution/lua-builtins-inventory.json` records
  the reviewed native functions, their guest bindings and debug metadata. The
  LuaJIT runtime test enumerates reachable standard-library tables before any
  guest runs and compares the complete inventory. The LuaJIT pin is a
  source-build contract (version and source commit) with no portable binary
  hash, so a live run accepts only an executable whose SHA-256 matches a
  verified managed-install receipt for that version and commit. CI without
  LuaJIT replays the recorded inventory, which stays bound to the
  receipt-verified SHA-256 recorded at regeneration: the string-library and
  builtin inventories, recordings and host probes must all name that same
  hash. The inventory also requires a normal-use test for every exposed member.
  The driver assigns each game module a unique `@game:` chunk name and records
  its exact name-to-module mapping. Main and sideload chunks use a separate
  driver-assigned name registered as main. An unknown source fails closed as
  `execution_invalid_binding:guest_function_source`; it is never inferred from
  the dynamic call stack. This source-based guest ownership relies on guests
  being unable to create chunks, change environments or access debug. The
  synthetic LuaJIT and fixture tests check `load`, `loadstring`, `loadfile`,
  `dofile`, `string.dump`, `debug`, `debug.getinfo`, `debug.sethook`,
  `setfenv` and `getfenv` through direct, `_G`, `rawget(_G, ...)` and `require`
  access in the main chunk, game loading and game-function execution. Main
  chunks and their closures retain main ownership. The same rule
  applies to scalar or function `require` results, game and exported globals,
  string extensions and initialized stub members. Load-time `rawset` of an
  allowed global, string extension or stub member uses the same checked write
  and owner tracking as assignment; other guest raw writes remain blocked.
  Reading an unlisted function member of a tainted
  table is also blocked immediately, including reads used only to test its
  presence or compare its identity. Members admitted by `callTimePureFunctions`
  remain readable and callable under the audit below; the private evidence mode
  also checks their dependencies and blocks a potential tainted access. Every
  unlisted function exported or written by a module that read an absent name is
  blocked on observation, even if it has no upvalues or appears independent of
  the read. A shared function obtained through a clean alias keeps its identity, but
  calling it is blocked after a tainted module exports it. Reading the alias from
  the tainted table is blocked before an identity comparison can complete.
- `strictMissingMembers` lists exported tables whose unknown keys must fail;
  entries use names such as `global.Color`.

The export lists must be subsets of their corresponding write lists. The
formal pin contains no `globalTables` or `dataFunctions` fields. The driver has
an internal, game-only `settings` data helper; it is not a pin-controlled
export or a main-chunk capability.
Formal workset, Apply, receipt and Candidate Gate entry points always load this
repository pin and do not accept pin or handle parameters. Revalidation compares
the proof's commit and every loaded file hash with the repository pin. Tests set
synthetic pins through private module state. A caller that can run arbitrary
PowerShell in the same process is outside this boundary's threat model.

Before Lua starts, the engine reads each file once as bytes. It first hashes
those bytes; if they do not match the pin, it replaces only CRLF pairs with LF
and hashes that buffer. It loads the exact buffer whose hash matched, without
re-reading the file. A lone CR is preserved and therefore cannot be normalized
away. Missing roots, missing preloads, and missing or mismatched files fail
closed as `execution_game_source_unavailable:<path>` at `execution-proof`.
The sandbox `require` accepts a pinned path (with or without the `.lua` suffix)
and retains the existing `scripts/utilities/ui/text` module; all other paths
still fail as `execution_unsupported_require`. A pinned module executes at
most once per run and its return value is cached.

Game modules and the main chunk have distinct environments. A game module can
write only `globals` and `stringExtensions`. The main chunk can read only
`exportGlobals` and `exportStringExtensions`; an unexported member is not
visible even if a game module wrote it. `_G` exists only while pinned game code
runs as a read-only view whose reads use the same whitelist; writes fail. The
guest environment exposes no usable `rawset`: a fail-only sentinel diagnoses an
attempt on a game-data proxy, while all other uses remain unavailable. After
loading, game-side `rawset` attempts against game data, the global environment,
the string-extension layer, or a stub member report
`execution_game_data_mutated:<path>`.
Game-side writes to declared globals and string extensions after loading are
blocked with the same code. Stub members are writable only
during pinned-module execution, only when listed in `stubMemberWrites`, only
with a function, and only once per run. A previously written member resolves to
that game function only for pinned modules; other member reads fail closed.
An uninitialized member read or call fails as
`execution_unsupported_call:<stub>.<member>`.
The main chunk cannot read the stub, and writes from outside pinned-module
execution fail as `execution_global_write:<stub>.<member>`. In particular, no
native `Color(...)` constructor is provided.

Exported globals, required game modules, function-returned tables and their
nested tables are exposed to the main chunk through read-only proxies. Each
source table has one cached proxy, so aliases preserve identity and reads see
the current source contents. Values are read without executing source-table
metamethods; functions are wrapped. `pairs`, `ipairs`, `next`, `rawget`,
`unpack`, `select`, `table.concat` and the lowered length operator observe the
source data, with the source's iteration order. Writes, including assignment,
`rawset`, table mutators and metatable changes, immediately produce the sticky
`execution_game_data_mutated:<path>` blocker. Proxy arguments to table, string,
and base operations are checked for absent-global taint; observing tainted data
fails closed. The driver records the identities of its own functions in a weak
key table as it creates them. Driver-internal functions are identified only by
this identity table, never by their chunk names. Taint and snapshot walks do not
inspect those functions' internal bookkeeping; a game-function wrapper is instead
followed to its original function. Guest functions are traversed regardless of
their chunk name, including the `@localization` identity-test harness. The
registered chunk names described above are used solely to determine guest
ownership under the tested sandbox constraints. Wrappers still check each
actual proxy argument. Inspecting a proxy's metatable is
unsupported, and a proxy anywhere in localization output is rejected as
`execution_unsupported_value`.

The A4 model records loaded module roots and all globals, string extensions,
and stub members written while a module loads, including unexported members.
It also records reachable table upvalues and their bindings, nested tables,
metatable identities and contents, and newly exposed function results. Stub
member writes after module loading fail as `execution_game_data_mutated:<path>`.
Before and after each main-chunk call to an unlisted game function, the driver
compares the live records for identity and content. While that call or private
evidence mode is traced, every nested game-function call and return is also an
observation boundary, including calls to listed functions. Every run compares
the complete remaining records again at the end, including runs that called only
listed functions. Snapshots do not keep an otherwise unreachable returned table
alive; tables still reachable by the guest or game functions remain checked.
With LuaJIT's instruction-count hook, the driver also enables line events so
that call and return events are delivered; line events themselves do not spend
the instruction budget. The outer call is checked on return by its wrapper.
When `pcall` catches an error during tracing, the driver compares
snapshots before guest execution resumes and restores the prior trace depth and
pure-call state. An error escaping a game wrapper is also compared before it is
reported. Neither pinned modules nor game functions
can obtain `coroutine` through a global, `_G`, `rawget`, or `require`, so no
coroutine resume or yield path is available in this environment.
Any detected difference is sticky as `execution_game_data_mutated:<path>`.
Direct main-chunk calls to listed call-time pure functions skip per-call
comparison in ordinary runs.

This is a snapshot comparison, not a write trap. A same-value overwrite cannot
be detected. A change restored entirely within one call, with no checked
observation boundary in between, is also invisible. An unlisted call that
changes data and returns, or calls another game function
before restoring it, is detected.

Main-chunk
arguments, including proxy sources, are independently copied after validation:
nil, booleans, numbers, strings, and pure data tables are accepted. Functions in
the argument tree are rejected as `execution_game_callback_rejected`; symbolic
localization nodes are rejected as `execution_symbol_to_game_function`.
If a game call leaves a changed argument copy, including a copied game proxy,
the post-call check fails as `execution_game_argument_mutated:<function>`;
the immediate proxy-derived `table.remove` and `table.move` restriction is
described under Known limitations. General writeback cannot yet
preserve aliases, returned arguments and newly inserted nested tables safely.
This includes added or removed keys, changed values, changes to nested tables,
and a changed metatable on a copied table.
A same-value write, or a write restored within the call, leaves the copy
identical and is not detected. This is the same snapshot limitation described
for F4 above. The game function writes the argument copy, and when that copy
matches the original table on return, the main chunk observes the same result
as with the real game function. Apart from the proxy-derived operations noted
below, no write interception is performed for these temporary or same-value writes.
Calls made within game code keep their original arguments and return values.
Function-returned tables use the same proxy mechanism. Since
the main chunk cannot enter a game function with a callback, main-chunk code
does not run while game-module privileges are active. A game function or module
load error is replaced by the sticky
`execution_game_error:<source-path>` blocker; the original Lua error object is
never returned to the localization chunk. Creating a localization symbol from
game-module code fails as `execution_symbol_in_game_module:<source-path>`.
For exports declared in `strictMissingMembers`, a missing indexed key fails as
`execution_game_missing_member:<export-path>.<key>` without calling source
metamethods. The pin currently applies this rule to `global.Color`.

#### Known limitations

Game-data proxies read source tables with `rawget`; argument copies passed to
game functions do not retain the source metatable. If a future pinned module
exports a non-strict table with an `__index` or another behavior-bearing
metatable, a proxy can return `nil` where the game would obtain an inherited
value, and a game function receives an argument copy without that metatable.
Among the current five pinned files, only `Color` creates such a metatable on
an exported table, and its missing-member behavior is handled by the strict
rule above. SYP-792 will address newly encountered metatable-based forms at the
writing-rule layer by treating unknown forms as blockers.

When a game module calls another module's raw exported function during loading,
and that function tail-calls an ordinary C binding such as `string.sub` or
finishes inside a successful game-side `pcall`, the reader can remain attributed
to the already-loaded callee. A subsequent absent-global read by the loading
module can therefore be blocked immediately or attributed to the wrong module.
SYP-792 will treat such unknown forms as blockers at the writing-rule layer.

When a game function receives a copy of a game-data proxy and calls
`table.remove` or `table.move` on that copy, the driver immediately reports
`execution_game_data_mutated` even if the operation changes nothing; the blocker
key identifies the root proxy label. Ordinary argument copies are compared
after the call instead. SYP-792 will treat such unknown forms as blockers at
the writing-rule layer.

#### Call-time pure-function audit

The following audit applies only to the exact file hashes in the formal pin.
The paths and line ranges identify the source; no game source is reproduced.

| Declared function | Pinned file and source lines | Audit |
| --- | --- | --- |
| `Color.<list-member>` | `scripts/foundation/utilities/color.lua:23–2634, 2635–2664` | The rule selects functions indexed by names in the pinned `Color.list`. Their generated bodies read captured color values and construct a result; they do not write existing game data or read absent engine globals. The non-array branch delegates to the Color constructor, which is not provided as a native capability in this sandbox. |
| `InputUtils.apply_color_to_input_text` | `scripts/managers/input/input_utils.lua:220–222` | Reads its text and color arguments and composes a string. It does not write game data or read absent engine globals or the device list. |
| `string.split` | `scripts/foundation/utilities/string.lua:14–23` | Builds and returns a fresh local array using string operations. It does not write existing game data or read absent engine globals. |
| `string.trim` | `scripts/foundation/utilities/string.lua:59–64` | Finds string boundaries and returns a substring. It does not write game data or read absent engine globals. |

Numeric UI's localization source calls all four entries: it iterates
`Color.list`, calls the selected color function, uses `string.split` and
`string.trim` in its readable-name helper, and then calls
`InputUtils.apply_color_to_input_text`. The private SelfTest mode adds the full
before-and-after comparison and dependency check to each listed call and records
call, mutation, and taint-observation counts, including partial counts if a run
blocks. Its evidence applies only to paths actually executed: when a blocker
stops a run, it says nothing about subsequent statements or uncalled functions.
For example, Markers 2.17.4 and Loadout 1.9.7 stop at their first line with the
existing `execution_unsupported_call:get_mod` blocker; their unexecuted paths
are outside the observed scope. A blocked run cannot supply localization units
or an execution proof for those paths. It has a separate 500-million-instruction allowance and a
120-second per-process deadline for this extra diagnostic work. The host rejects
this mode when producing or revalidating workset proofs; ordinary worksets keep
the original 50-million-instruction limit and receive no weaker checks.

Loaded dependency paths and pinned hashes, along with the pin's commit, are
recorded as `gameSource` in each execution proof. Workset creation, Apply,
receipt verification, and Candidate Gate revalidation rerun the proof against
the supplied root and compare this record.

The source is used only as a read-only runtime dependency under the user's
authorization. The repository stores the URL, pinned commit and game version,
allowed paths, and raw-blob SHA-256 values; it does not contain game script
content. See `THIRD_PARTY_NOTICES.md` and `PROVENANCE.md` for the source notice.

The chunk environment exposes `string` excluding `dump`, `table`, `math`
excluding `random` and `randomseed`, and the primitives `pairs`, `ipairs`,
`next`, `select`, `type`, `tostring`, `tonumber`, `unpack`, `rawget`,
`rawequal`, `error`, `assert`, `pcall`, `setmetatable` and `getmetatable`.
The exposed `string`, `table`, and `math` functions are registered driver
wrappers, created once per library member; numeric `math` constants retain
their values. Functions with the same native identity as `string.gmatch`,
including primitive string method lookup, return a registered wrapper for
the native iterator. The pinned LuaJIT has no `string.gfind` or other string
function aliases; tests compare its complete string function identity inventory
with a fixture bound to the executable SHA-256. Iterator steps and
binding arguments check game proxies for absent-engine-global taint before
using or rejecting them; the same check applies to proxy keys and written
values in library and other protected views and to symbolic operations.
Each game-proxy `pairs` and `ipairs` step also rechecks the source table, so
taint introduced after obtaining the step cannot be bypassed by replacing its
state argument. A
tainted proxy therefore reports `execution_absent_engine_global` even when
passed in an ignored or otherwise invalid argument position. These wrappers
do not expose additional library members.
Global writes and unknown global reads fail even inside a guest `pcall`.
`setmetatable` rejects a metatable with a raw `__mode` field, including
`false`, with `execution_unsupported_call:setmetatable:__mode`.
The PowerShell scanner recognizes the main chunk's literal
`local mod = get_mod("name")` binding followed by `if not mod then return end`
and sends the decoded name to the driver. Only this name can return a MOD stub.
Side loads inherit the main chunk's name. Any other name, including any lookup
when the main chunk has no proven guard, records
`execution_unsupported_call:get_mod:<name>`.
DMF load order is an explicit assumption. DMF's `new_mod`
(`dmf/scripts/mods/dmf/modules/dmf_mod_manager.lua`) loads `mod_localization`
before `mod_data` and `mod_script`. A localization file therefore runs before
those files can set MOD fields. A read of a MOD field the guest never wrote
returns `nil` and records `mod:unset_field(<name>)`, but only when the name
matches `^[A-Za-z][A-Za-z0-9_]*$` and is not a DMFMod name. DMFMod names are
every member that the pinned DMF sources attach to `DMFMod`
(`function DMFMod:x`, `function DMFMod.x`, `DMFMod.x = ...`, including aliases
such as `DMFMod.dtf`), plus `set_internal_data` and the game `class()` members
`new`, `delete` and `super`. The DMF sources are pinned in
`assets/dmf-source-pin.json`: DMF 8.0 as vendored in
`SyuanTsai/Warhammer-40-000-DARKTIDE-Mods` at commit
`e70078bef613f3c2f2eab6e21cd521c13e5e5021` (all 57 `.lua` files, SHA-256 over
LF-normalized bytes). `tests/DmfReservedNames.Local.Cases.ps1` re-extracts the
members mechanically from a checkout that matches the pin. It fails on any
other `DMFMod` reference shape and requires the driver list to be equal. A DMFMod name the driver does not
provide fails with `execution_unsupported_call:mod:<name>`. So do names starting
with `_` (DMF instance data) and non-string keys.
The DMF logging methods `info`, `echo`, `warning`, `error`, `debug` and `notify`
are no-ops. Each call is recorded as `mod:<method>()`. They require the exact MOD
stub as receiver and a non-symbolic string message. Any further arguments must
be non-symbolic strings, numbers, booleans or `nil`. Anything else fails with
`execution_unsupported_call:mod:<method>`.
`Localize`, `get_mod(name):localize` and `TextUtils.localize_to_upper` create
private rope nodes that hold the call name and argument. These functions,
`get_mod`, `require`, and `mod:io_dofile` each require exactly one string
argument. `mod:add_global_localize_strings` requires exactly one table.
Each MOD method also requires the exact MOD stub as its receiver, checked with
`rawequal`. Missing arguments, extra arguments (including `nil`), wrong types,
and wrong receivers produce `execution_unsupported_call` with the binding name,
unless an argument is a proxy tainted by an absent engine global.
The sole supported `require` path is `scripts/utilities/ui/text`, providing
`TextUtils.localize_to_upper`. Rope values are truthy, report `string` from
`type`, and preserve the order and structure of their operands under `..`.
String functions, `#`, `tostring`, `table.concat`, `<`, `<=` and arithmetic
fail closed when they observe a rope. If a protected call returns an error
after any symbolic node has been created, the driver records the sticky
`execution_unsupported_value:pcall_error` violation. This includes nodes created
inside the protected call. With zero symbolic nodes at that point, `pcall`
preserves Lua's native return values and error handling. The recorder snapshots
`mod:add_global_localize_strings` calls separately from returned units.

A symbolic value has no game string identity, so it must never decide an
equality or select a table slot. Before the length and recording passes, the
audit run rewrites the original main source and every bound side load:
- Each bracketed index or constructor key other than a single string or number
  literal becomes `[__localization_key(key, "<where>")]`.
- Each `==` or `~=` whose two operands are delimited exactly by the Lua 5.1
  grammar becomes `__localization_eq((left),(right), "<where>")` or
  `__localization_ne(...)`. An operand is a sequence of primaries, unary
  operators and binary operators that bind tighter than comparison. Chained
  comparisons, function-expression operands, unbalanced brackets and unknown
  tokens are left unguarded.
- `<where>` is the original token and its zero-based character offset after any
  UTF-8 BOM, for example `== at main character 12`, or the DMF path of a side load.
  The guard identifiers are reserved; source that uses them is unsupported.
The driver's guards return the native result, but stop the run with
`execution_symbol_observation_unsupported:<where>` when an operand or key is a
symbolic value. Raw runs are unmodified, and raw and audit output must match.
For each run with `symbolCount > 0`, the host also tokenizes the unmodified main
source and each bound side load actually executed by `io_dofile`. Any
unguarded `==` or `~=` operator, or any bracket left unguarded, still blocks
the proof. Quoted strings, long strings and comments can contain operator-like
text. The blocker records the first offending token and its offset.
Runs with zero symbolic nodes use native equality and table key semantics.

A named-accumulator document (one that ends with `return <accumulator>`) can
also register global strings. The scanner reads such a registration as global
units, with the same entry grammar as a prelude global table, only when all
of these hold:
- The file's first statement is `local mod = get_mod("<literal>")`, and every
  other use of `mod` is `mod.<name>` or `mod:<name>`. A rebinding, a parameter
  or `mod` used as a value leaves every call unread.
- The statement is exactly `mod:add_global_localize_strings({ ... })` at chunk
  level. It starts a statement, so its result is not used, and the call has no
  other argument and is not followed by an index or call.
- Every entry has an identifier or plain string key and a literal language
  table value (`Test-LuaLiteralLanguageTable -AllLocales`).

Any other registration reads no unit, and its emitted `global/<key>` row keeps
`execution_unit_without_static_location`. A read unit is compared with the
observed global row like any static unit (Markers
`mod_marker_spillway_path_name`).

An emitted row without a static location normally blocks the proof. One
exception covers game-localized passthrough rows. The scanner must have proven
the exact class-name loop and recorded its `game_class_name_` prefix in
`gameLocalizedPassthroughPrefixes`. The row must be a top-level generated write
whose only field is the bound host locale (never `en`), with no constructor
values. Its value must be the symbol `Localize("loc_class_<class>_name")` for the
row's own `game_class_name_<class>` key. The game supplies that text in the
active language, so these rows enter no workset unit and need no translation.
OUTPUT replay must reproduce the same passthrough rows exactly
(`execution_survival_failed:locale_passthrough_changed`).

A second passthrough covers the Markers game-pickup names. The scanner must
prove all of the following:
- A top-level `local function <helper>(key)` whose tokens equal the Markers
  `game_pickup_name` helper exactly. It reads `Managers.localization:localize`,
  falls back to `Localize`, and rejects nil, `""`, the ID itself and text
  starting with `<`. The helper name has exactly two references: its
  declaration and the loop call.
- A single-use literal local map whose values are string literals matching
  `^loc_[a-z0-9_]+$`, with unique identifier keys. Every mapped key must also be
  a key of the name table.
- A single-use literal local name table of literal language tables.
- The exact loop `for K, V in pairs(<names>) do local game_name =
  <helper>(<map>[K]) ACC["<prefix>" .. K] = game_name and { en = game_name } or
  V end`, where `<prefix>` is an identifier-shaped literal.
- `Managers`, `Localize` and `string` are never declared, assigned or bound as
  parameters, and the file never mentions `_G`, `_ENV`, `setfenv`, `getfenv` or
  `rawset`.

Results:
- Unmapped keys stay ordinary generated translation units (binding
  `game-pickup-fallback`), located in the name table.
- Mapped keys are recorded in `gamePickupPassthrough` (key to ID). They are not
  translation units. Their name-table language fields, and the loop's own `en`
  field, count as covered.
- Mapped keys that some other write could reach stay blocked
  (`generated_pairs_key_collision_unproven`).
- A mapped key with a unit at, under, or possibly at it (a computed root key)
  is not passed through. The document is blocked with
  `game_pickup_passthrough_key_collision`.
- Workset, Apply and Receipt also reject any OLD or NEW unit at or under a
  passthrough key. No OLD `zh-tw` translation can be silently replaced by game
  text.

Execution: the host binds the proven IDs (`gameTextIds`, at most 256).
`Managers.localization:localize(id)` exists only then. It accepts only the exact
receiver and a bound ID, and returns the symbol
`Managers.localization:localize("<id>")`.
This rests on one explicit assumption: the game has an entry for every bound
ID. Under that assumption, a game text never equals `""` or its own ID, and
`string.sub(text, 1, 1)` never equals `"<"`. The audit guards return `false`
for exactly these comparisons. The first-character value supports nothing else:
any other comparison, concatenation, string function or emission fails.
A generated row then passes through only if all of the following hold:
- Its key is in `gamePickupPassthrough`.
- Its only field is `en`.
- Its construction values are absent or identical.
- Its value is exactly that symbol for the key's own ID.

These rows join the replayed passthrough rows.

Game fonts (Markers `insert_fonts`): the game-source pin includes
`scripts/managers/ui/ui_fonts_definitions.lua` from the 1.14.0 commit, verified
by SHA-256. The host never executes it. It checks the file's exact shape:
- the chunkname line;
- `local FONT_TYPES = table.enum("serif", "sans_serif")`;
- a `definitions` table with literal `base_path` and `custom_font`,
  `FontTypes = FONT_TYPES`, and
  `fonts = { <identifier> = FONT_TYPES.serif|sans_serif, ... }` with unique
  names;
- a `locale_specific_fonts` table of literal strings, enum keys and nested
  tables only (no calls or computed values);
- `return definitions`.

Any other shape throws `execution_invalid_binding`. Because `table.enum` maps
each type name to itself, the extracted name/type pairs are exactly the module's
`fonts` table. The pairs are bound only when the game source is enabled and
verified.

A main-chunk
`require("scripts/managers/ui/ui_fonts_definitions")` then returns a sealed
module whose only readable member is `fonts`: a plain table of those pairs.
Reading any other member fails with
`execution_unsupported_call:FontDefinitions.<member>`, and writing to the module
fails. The module is not executed and is not reported as a loaded game file.
Without a game-source root the require fails closed.

Explicit assumption: at MOD load time, the game's `fonts` table equals the
pinned file. A font another MOD adds at runtime is outside this proof.

Markers user settings (`mod:get`) are opaque. Execution never assumes a nil
value or a settings default, because the real value is the user's saved setting.
A setting may reach execution only through the scanner-proven settings
templates (`settingTemplates`).

The scanner proves a template when all of the following hold:
- Its tokens equal the Markers code exactly:
  - `apply_colours`, preceded by the exact top-level `apply_color_to_text`. That
    helper is declared once and is otherwise only called directly.
  - `toggle_pizazz_v1` (2.17.2) or `toggle_pizazz_v2` (2.18). At most one toggle
    may be present.
- `pairs`, `string` and `type` are unshadowed globals, and no environment access
  occurs.
- Each template occurs exactly once. A duplicate proves nothing.

The template proof fixes the setting IDs:
- `apply_colours` uses `key .. "_R"`, `key .. "_G"` and `key .. "_B"`, where
  `key` comes from `pairs(loc)` and the setting need not be declared.
- The toggles use the literal `"mod_name_pizazz_toggle"`.

The template proof also fixes what each settings-dependent branch can write:
- In `apply_colours`, the branch only overwrites the languages that `loc[key]`
  already has, each with a string.
- `toggle_pizazz_v1` overwrites each existing language of `mod_name` with the
  same language of `mod_name_pizazz` or `mod_name_boring`.
- `toggle_pizazz_v2` copies every language of one of those two rows into
  `mod_name`.

The host rewrites the proven templates in both raw and audit sources. Each one
becomes one line, followed by its original newline count. Only these snippets
change:
- In `apply_colours`, the outer `for key, values in pairs(loc) do` becomes
  `for key, values in __localization_setting_pairs(loc) do`.
- Each `mod:get(...)` becomes `__localization_setting(...)`.
- Each setting condition becomes
  `__localization_setting_branch("<op>", ...)`, where `<op>` is
  `all_ne_nil`, `truthy` or `ne_false`.

A source that contains `__localization_setting` is rejected. Every other
`mod:get` stays `execution_unsupported_call:mod:get`.

In the driver:
- A setting is a protected token, and any other use of it fails with
  `execution_setting_value_used`.
- The branch accepts only setting tokens.
- The branch is evaluated in the representative all-unset world: `all_ne_nil`
  and `truthy` give false, and `ne_false` gives true.
- `__localization_setting_pairs(t)` accepts exactly one plain table with no
  metatable that is not a game proxy, symbol, protected value or stub view, and
  whose keys are all plain strings; anything else fails with
  `execution_unsupported_call:setting_pairs`. It iterates a sorted snapshot of
  the keys present when the loop starts, skips a key whose value has become
  `nil`, and does not visit a key added during the loop.

Markers NEW adds border rows to `loc` while `apply_colours` traverses it. Lua
leaves a traversal undefined once a new field is assigned, and LuaJIT's
per-state string hash seed resolves it differently in each process: a key can
be skipped (a tooltip keeps its undecorated text, or a border row is missing)
or visited again. That made two raw runs of the same NEW file differ
(`execution_nondeterministic:raw.units.return/ammo_status_marker_text_enable_tooltip`).
The snapshot visits every key present at the start exactly once. A single
sorted order would prove nothing about the orders the game can take, so the
snapshot is accepted only when the output does not depend on the order:
- When `apply_colours` is a proven template, the two raw runs are `raw`
  (snapshot ascending) and `raw-desc` (snapshot descending) under the same
  pinned LuaJIT; the audit run iterates ascending. Without that template both
  raw runs stay `raw`.
- The raw output hashes must be equal, so every emitted row, every call record,
  the setting reads and every other output field must be identical across the
  two orders. Any difference raises
  `execution_nondeterministic:raw.<first differing path>`, for example
  `raw.units.return/<row>` or `raw.calls[<index>]`.
- The audit run must then match as before.

Only this template loop is rewritten; every other `pairs` keeps the engine
order and the existing determinism checks.

Setting reads are not call records, because `apply_colours` reads them in
`pairs(loc)` order and LuaJIT's string hash seed varies between runs. The
output instead carries `settingReads`, the sorted set of distinct IDs read.
Markers NEW adds `loc` keys (border colour rows) while `apply_colours`
traverses `pairs(loc)`, so LuaJIT may visit a key again and read its settings
again. Only the number of reads may differ; the set of IDs and every row must
match.
- Raw runs must have identical output hashes, so every row, every remaining
  call and this multiset must match.
- The audit run must have the same `settingReads`.

For the same reason the driver outputs all call records (`calls`) as a sorted
multiset. Markers NEW calls `Managers.localization:localize` inside
`pairs(proximity_subtype_names)`, so the record order varies between
processes. Each call's name, argument and count must still match between both
raw runs and the audit run, and every row must match exactly. Only the order
of the records is not compared; no row value depends on it.

The other worlds are covered by key-set proofs. In addition, for `apply_colours`
every top-level row whose key contains `colour` but not
`colour_R`/`colour_G`/`colour_B` must hold only plain strings in both its
construction and final rows. A final `en` or `zh-tw` must also be in the
construction row. The driver records construction values only for `en` and
`zh-tw`, so another final language (such as `ru` in Markers
`ammo_crate_border_colour`) is checked only as a plain string. Otherwise the
run raises `execution_setting_row_unproven:<key>`.
- For `apply_colours`, the template proof shows that a set setting never
  changes the key set. It also shows that the colour decoration wraps the
  construction text with its `{#…}` markup removed.
- For the toggles, `execution_setting_row_unproven:mod_name` is raised unless
  the conditions below hold. They use the final `mod_name`, `mod_name_pizazz`
  and `mod_name_boring` rows and the construction `mod_name` row:
  - **v1:** the final `mod_name` `en`/`zh-tw` languages equal the construction
    ones (the driver records construction values only for `en` and `zh-tw`),
    both sources contain every construction and final language, and each
    final value equals `mod_name_boring`.
  - **v2:** construction ∪ pizazz equals construction ∪ boring, which equals the
    final key set, and each pizazz language is copied exactly.

The border branch of `apply_colours` adds, for each language `L` of
`loc.Gold`, `loc.Silver`, `loc.Steel` or `loc.Tarnished`, the row
`loc[temp][L] = temp` with `temp = apply_color_to_text(<name>, r, g, b)`. Such a
row is decoration, not a translation. It is a passthrough row (never a unit,
never written back, and OUTPUT must keep it identical) only when all of these
hold; otherwise it stays `execution_unit_without_static_location`:
- `apply_colours` is a proven template and the row is a generated write.
- Its key is exactly `{#color(<n>,<n>,<n>)}<name>{#reset()}`, with 1–3 digit
  numbers and `<name>` one of the four names above.
- It has at least one language, no construction values, and the row
  `return/<name>` exists.
- Every language is a language of `return/<name>`, and every value is a string
  equal to the decorated key.

A border row whose value is translated (for example an OLD zh-tw value that
differs from the decorated key) fails the last condition and blocks. In
addition, if the key of a border passthrough row on either side is a static
unit in OLD or NEW, the pair raises
`execution_unit_without_static_location:<row>`, so a passthrough never drops
or overwrites an OLD translation as a removal. The source rows
`Gold`/`Silver`/`Steel`/`Tarnished` stay ordinary units under the existing
decisions; the passthrough never writes them.

These rows are runtime setting-derived. Their final values are never translation
units and are never written back. The static `mod_name` and colour units keep
their construction values, and the existing decisions still block any overwrite
or drop of an OLD `zh-tw`. When a toggle template is proven, the static
`mod_name` unit is therefore matched against its construction row, and that
row is its observed value; a missing construction row raises
`execution_static_mismatch:return/mod_name`. Without a proven toggle the final
row is compared as for any unit.

#### Duplicate constructor keys

Engine assumption: the game runs LuaJIT, and the receipt-verified pinned
LuaJIT resolves a constant-key duplicate inside one table constructor
deterministically. The effective source value of such a key is the value
observed under that LuaJIT. Markers has three such keys in OLD and NEW:
`font_type_tooltip` (the occurrences differ in `en`, `zh-tw`, `ru` and
`zh-cn`), `Investigation` (equal `en` and `zh-tw`; the later one adds `fr` and
`zh-cn`) and `pulse_when_stalled_tooltip` (identical).

A duplicate key is one unit only when all of these hold:
- The scanner records, for the `duplicate_static_key` gap, every occurrence of
  the key in that one constructor. Each occurrence has a constant string key
  (an identifier or `["string"]`) and a value that is exactly one table
  constructor.
- The document units with that container and key are exactly those value
  tables, at least two. None is blocked, and each has an `en` expression and a
  `zh-tw` slot, so every occurrence can receive the zh-TW value.
- The audit run reports the row path in `constructorDuplicates`. The driver
  reports a key only when both values written in the constructor are tables;
  the later table replaces the earlier one, as in the raw run, and the raw and
  audit rows must match. Other duplicates stay blocked: a duplicate language
  field raises `execution_key_collision`, a table-valued field inside a
  language row raises `execution_unsupported_value`, and a row replaced after
  the constructor raises `execution_unit_without_static_location`. An empty
  or missing report contains no path.
- The observed row equals one static occurrence exactly under the existing
  `en` and `zh-tw` checks. The last matching occurrence is the effective unit.
  If none matches, the run raises `execution_static_mismatch:<path>`.

A reported path that is not such a unit raises
`execution_key_collision:<path>`. An unreported duplicate keeps failing with the
existing mismatch or collision errors.

For a proven key, each side keeps only the effective unit. It carries every
occurrence's `zh-tw` slot as `duplicateOccurrences`, and the workset snapshot
includes them. The coverage moves the resolved gaps to
`executionResolvedDuplicateFields`, and the proof records `duplicateGroups`.
Other gaps keep `unproven_source_fields`. The unit's OLD zh-TW is the OLD
effective (observed) one. Survival and the existing decisions compare it as
for any unit, and they still block any overwrite or drop of OLD zh-TW.

Write-back is order-independent:
- Apply writes the identical zh-TW value into the `zh-tw` field of every
  occurrence. It never touches another language and never adds or removes a
  language field.
- A unit that would insert or remove `zh-tw` is rejected.
- The edit for the effective occurrence is the action's edit. An edit to
  another occurrence whose zh-TW differs has operation `NORMALIZE_DUPLICATE`
  and that occurrence's unit ID. Such a duplicate normalisation also follows
  a `NONE` or preserved action. For example, OLD `font_type_tooltip` has a
  dead occurrence with other zh-TW, which is overwritten to match the
  effective one.
- The receipt rebuilds the same plan. OUTPUT replay requires every occurrence
  to carry the identical `zh-tw` text
  (`execution_survival_failed:duplicate_zh_tw_differs:<key>`), and the merged
  OUTPUT units must match NEW's unit IDs.

Numeric values use `%.17g`. An operation whose table semantics cannot be
reproduced by the write recorder blocks the proof.

The static scanner locates global translation spans in literal named-language
registrations on a proven local mod. When the first unproven statement is a
literal `local name = require("path")`, it uses token pairing to include the
closing parenthesis even when the call spans physical lines, then validates the
statement boundary and byte range. Only a path in the pin can resolve it.
Variable registration arguments retain their document blocker. For pinned
game-source runs, static literal fields are compared to their constructor-time
values, before module post-processing. Static units must match runtime paths
and constructor-time English and Traditional Chinese. For either language,
an expression containing `mod:localize` must be reconstructible as a symbolic
value whose key and concatenation structure match the execution result; an
unprovable or mismatched expression blocks execution evidence. One narrow exception
covers a call of a file-local helper with a single literal argument,
`h("text")`. The scanner lists `h` in `localTemplateHelpers` only when it is
declared exactly once by a top-level `local function h(p)` or
`local h = function(p)` with one parameter, and every other occurrence is a
direct call that is not a field, method, declaration or label. Outside pinned
game-source mode, a symbolic constructor-recorded Traditional Chinese value of
such a call is accepted as its static value only when it is a supported value
(literal strings and the three localization calls) and one of its literal
runs, delimited by call nodes, contains the decoded non-empty argument. Any
other unprovable expression still yields `execution_static_mismatch:<key>`. English classification
uses construction-time values. For an otherwise `NONE` unit with an OLD record,
OLD and NEW final `zh-tw` must also match exactly (both absent counts as equal);
a difference keeps the classification and adds the blocker
`execution_translation_postprocess_changed:<key>` at `execution-proof` with a
null human decision. OUTPUT `NONE` units must retain NEW's final `zh-tw`, while
`AI_REQUIRED` output construction `zh-tw` must equal its approved value. A
final translation may be a string or a proven symbolic combination of literal
strings with `Localize`, `mod:localize`, or `TextUtils.localize_to_upper` calls.
The scanner reconstructs the approved constructor value and compares the
normalized result with execution evidence; arbitrary calls and other value
types are not accepted as symbolic translations. Symbolic final values are
compared and recorded through the same postprocessing and receipt checks as
strings. The `localized_source/NONE` exception may have no final `zh-tw` on both
sides, but it cannot bypass the final-value comparison when execution values
are available.
Apply and receipt validation also preserve lookup arguments to `Localize`,
`mod:localize`, and `<identifier>.localize_to_upper`, while allowing literal
translation text outside those calls to change.
In game-source mode a static unit whose row is also a generated write normally
raises `execution_unit_without_static_location:<key>`. The one exception is a
unit the scanner located through a proven literal pairs loop (Markers
`category_toggle_localizations` and the proximity tables). All of these must hold:
- The unit carries a `generatedBinding` of kind `literal-pairs-loop`, or the
  `game-pickup-fallback` binding of the proven pickup loop.
- Its container is the root (`$`), it is not blocked, and its key is exactly
  the binding's string `prefix` followed by its non-empty `sourceKey`.
- The key is one static unit, not a duplicate group.

The loop write is then the unit's own write, and the row is recorded as
loop-located for that side. The game-source generated-pair check, which
otherwise raises `execution_unit_without_static_location:<row>` for every
generated write that is not a generated row, skips exactly the loop-located
rows and the rows accepted as proven passthrough rows (locale or game pickup)
of the same side; any other such generated write still raises it. Outside
game-source mode no row is loop-located. The observed row is still
compared with the static source row under the existing `en` and `zh-tw`
checks, so a row the loop did not copy unchanged (a game name, a replaced
table) raises `execution_static_mismatch:<key>`. Shared source tables keep the
workset decision `generated_shared_translation_span_requires_review` unless
the shared literal restore below holds.

### Shared literal pairs restore

A literal pairs loop can assign one source table to several outputs (Markers
`proximity_<key>` and `proximity_type_<key>`). Restoring OLD zh-tw there is one
write to the shared `zh-tw` field, so `RESTORE_OLD_ZH_TW` is allowed on such a
shared table when all of these hold:
- For each output: the OLD and NEW units are not blocked, both have a zh-tw
  expression, the NEW binding is `literal-pairs-loop` and equals the OLD
  binding, the OLD and NEW source expressions are byte-equal, and the NEW
  zh-tw field lies inside the NEW table braces.
- The OLD zh-tw expression is one plain double-quoted string literal.
- Every parsed NEW unit with the same table open byte is reviewed as
  `RESTORE_OLD_ZH_TW` under the rule above, restores the same OLD raw literal,
  and reads the same zh-tw byte range; the reviewed group has exactly as many
  entries as the parsed table outputs.

Otherwise every output of the group is blocked with
`generated_shared_translation_span_requires_review` when the workset is built,
and apply refuses the plan. Apply writes the shared field once and records the
restored value as the expected zh-tw of every output.

Every remaining runtime unit must be a generated write observed by the audit
recorder, with no collision against a static unit. Raw NEW and OUTPUT use the
same generated-row validator. OLD and NEW must both contain each generated
unit, Lua English values must be strings and match byte-for-byte at construction
and final stages, and neither stage may contain `zh-tw`. Such a unit
is classified as `generated_unchanged_untranslated` with action `NONE`: no
existing Traditional Chinese can be lost, and no new untranslated content is
introduced by the update. A NEW-only generated unit, a generated unit with
`zh-tw` on either side, or a generated/static key collision keeps the blocker
and adds `execution_unit_without_static_location:<key>`.
Apply, receipt and Candidate Gate independently rebuild generated rows from
their execution proofs instead of trusting `generatedExecution`. They verify
the marker, path, values and all outer position fields; those fields must exist
and be null. Generated positions are part of the immutable workset contract,
while the static workset hash projection stays unchanged.

Only after successful execution, verification of every game dependency,
successful symbolic-observation and write-collision audits, and classification
of every output unit as a matching static unit or eligible generated unit can
the proof additionally resolve `unsupported_generated_localization_key`,
`localization_accumulator_reference_unproven`, `uncovered_language_fields`,
and `accumulator_statement_unproven` when the first unproven statement is a
pinned-module `require`. Outside game-source mode,
`accumulator_statement_unproven` is also resolved when the recorded first
unproven statement range is complete and its byte range lies inside the
executed bytes and decodes (strict UTF-8) to the recorded statement text: the
statement ran inside the controlled execution, and every output row was
classified against static units. In game-source mode, after the generated pair
is verified, the same statement rule applies only when no token of the recorded
statement (outside strings) is `require`; a statement naming `require` keeps the
pinned-require rule as its only path, because its effect depends on a game
module (Markers OLD `mod.version = "2.17.2"`, NEW
`local gradient_text = mod:io_dofile(...)`). The same detail codes may be resolved from
`unproven_localization_units` only when every detail meets those conditions.
`ambiguous_key_path` is resolved only for a key listed in
`zhTwSidecarConditionalKeys`: a generated call the scanner proved to sit inside
the zh-tw sidecar branch. The side's host environment must bind that sidecar
path as absent, every remaining unit with that key must itself carry
`conditionalZhTwSidecar`, and no `*_localization_*` side load may have been loaded; the
driver's probe then returns nil, so the branch never runs. Literal keys with
path punctuation keep the blocker.

In game-source mode `unproven_source_fields` is also resolved for root rows
that the execution comparison matched (Markers `mod_name`, `mod_name_boring`,
`mod_name_pizazz` and `mod_description`). All of these must hold:
- At least one gap remains after duplicate groups are removed. Every remaining
  gap is `unproven_source_field` or `unproven_language_expression`, and its key
  path is `$.<key>` or `$.<key>.<language>`, with an identifier key.
- Exactly one root unit has that key. It is not blocked, and the execution
  comparison matched it, so its `en` and `zh-tw` values each had a proven value
  (literal, proven call, constant table or mod field reference, or the
  setting-derived pizazz call) equal to the observed construction row.
- For any other language (such as `ru` or `zh-cn`), which the workset never
  reads or writes, the final row holds a supported value for that language.

Any other gap keeps the blocker.

`ambiguous_key_path` is also resolved for a placeholder name. The scanner
names an unproven accumulator reference by its source context, such as
`b)loc[key]` for a Markers template write. That name only looks like a key path.
All of these must hold:
- The run is in game-source mode and the OLD/NEW generated pair was verified,
  the same conditions under which the proof resolves the reference itself.
- At least one unit carries the name, and every unit that carries it is in the
  `$generated` container and blocked as `localization_accumulator_reference_unproven`
  or `unsupported_generated_localization_key`.

A real key with path punctuation (any other container or reason) keeps the
blocker. The first New, a repeated New and Apply all
drop conditional sidecar units before execution when sidecar evidence exists,
and bind the absence only after re-verifying the staged directory and the
immutable OLD tree; a repeated New stops when either now has a sidecar.
`mixed_io_dofile_loader` is resolved because controlled execution is
deterministic: engine globals, io and unbound side loads fail the run, so every
`io_dofile` that runs in game under the bound environment ran in the proof and
its output was classified. Every loaded side load must be a host-bound
non-localization member (its SHA-256 is recorded and re-verified), and a
document with a sidecar shape must have that sidecar bound as absent.
`unproven_source_fields` is resolved only when every recorded gap has reason
`unproven_source_field` and is either a located unit table (an identifier key
under the returned table) or its `zh-cn` field. The unit's final and
constructor execution rows must both exist. The final row must hold only `en`,
`zh-cn` and `zh-tw` with supported values and contain the gap's field. The
constructor recorder captures only `en` and `zh-tw`; each must be present in
both rows or in neither, with equal values. Such a `zh-cn` value is never a translation unit and is never written.
When that reason is resolved, the coverage reports an empty `unprovenFields`,
which drives the structured blockers, and keeps the gaps for audit under
`executionResolvedUnprovenFields`.
`duplicate_static_key` is resolved only under the duplicate constructor key
rule; every other duplicate stays blocked. The workset
records each side's driver SHA-256, output SHA-256, integrity evidence,
`gameSource` dependency record, and resolved reasons under
`old.coverage.executionProof` and `new.coverage.executionProof`.
Equivalent English preserves OLD Traditional Chinese, including a restoration
edit when raw NEW omits or replaces it. Changed English and new keys enter review,
except fully locale-resolved units with no Traditional Chinese on either side,
which are classified as `localized_source` and need no translation.
The fully locale-resolved expression rule also accepts the UI text module's
uppercase-localization operation when it comes from a top-level local binding to
scripts/utilities/ui/text and that alias stays unshadowed and unmodified
throughout the main file. The binding must end at a statement boundary, and
the decoded module path must occur exactly once among the file's string literals.
Each call must receive one string-literal key; neutral
string concatenation follows the same rule as global game-localization calls.
The binding declaration must precede every use, every `require` call must take
exactly one string literal, and the file must not use package-table or
environment-escape identifiers.
The game implementation resolves the key in the active language before
uppercasing it ([source at commit
293af811](https://github.com/Aussiemon/Darktide-Source-Code/blob/293af811c4b37f6dee21188801624e37d3a2cb68/scripts/utilities/ui/text.lua#L12-L16)).

Apply, idempotent workset generation and the receipt verifier reconstruct this
proof from OLD and raw NEW. The same symbolic observation check applies to
OUTPUT replay. The Candidate Gate invokes the receipt verifier.
OUTPUT must have exactly NEW's unit keys and English. Each surviving unit
with equivalent English must retain its OLD Traditional Chinese value.

Execution blockers use stage `execution-proof` and a null human decision.

| Failure codes | Evidence needed |
| --- | --- |
| `execution_unavailable`, `execution_invalid_binding` | Verified executable and matching bound input bytes |
| `execution_game_source_unavailable` | Supplied root with every pinned file matching its raw-blob SHA-256 |
| `execution_game_error`, `execution_symbol_in_game_module`, `execution_game_data_mutated`, `execution_game_missing_member` | Successful pinned module loading, symbol-free game code, and unchanged pinned data |
| `execution_game_argument_mutated` | A game function left a copied MOD or game-proxy argument changed at return; same-value and restored writes are outside this snapshot check |
| `execution_absent_engine_global` | No runtime read of an absent engine global or conservatively tainted game data |
| `execution_bytecode`, `execution_invalid_source` | Valid text chunk |
| `execution_unbound_global`, `execution_global_write`, `execution_unsupported_call`, `execution_unsupported_require`, `execution_unbound_sideload` | Supported dependencies and operations |
| `execution_budget_exceeded`, `execution_nondeterministic` | Bounded repeatable output; the nondeterminism key names the first differing output, `raw.<field>` between raw runs or `audit.<field>` between raw and audit, followed by `.<row>` or `[<index>]` when one row or list item differs, or `raw` alone when only the hash differs. The key is diagnostic and clears nothing |
| `execution_key_collision`, `execution_unsupported_value` | Unique, representable localization values |
| `execution_symbol_observation_unsupported` | Symbolic runs in which no symbolic value reaches a guarded equality or computed key, and no unguarded equality or bracket appears in executed sources |
| `execution_static_mismatch`, `execution_unit_without_static_location`, `execution_missing_static_unit` | Agreement between scanner locations and runtime values |
| `execution_survival_failed` | Matching OUTPUT keys, English and preserved Traditional Chinese |
