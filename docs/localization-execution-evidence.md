<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Localization execution evidence

This document specifies controlled LuaJIT execution evidence for localization coverage.

## Static named locale constants

Named locale expressions may concatenate string literals with a top-level, single-name local initialized by one string literal, or with `name.member` from a top-level local initialized by a table of unique identifier keys and string literal values. Each local name must occur in exactly one declaration, have no use before that declaration and no assignment anywhere. Every use must be an operand in a completely proven named-field concatenation. Table members must exist; bracket indexing, table escapes, aliases, member writes and metatable changes invalidate the whole binding. Unsupported declaration or expression shapes remain blocked.

In a localization unit, `zh-cn` may additionally concatenate one unshadowed `Localize("loc_…")` call with string literals or these proven constants; the key must match `loc_[A-Za-z0-9_]+`. Existing `en` and `zh-tw` Localize rules remain unchanged; this call form does not extend to other keys. Any repeated key except `zh-tw` within the same unit follows Lua's last-value semantics, including `en`, `ru` and non-language keys such as `id`, only when none of its values starts with a table constructor. Every occurrence must independently satisfy its existing literal or expression proof. Repeated `zh-tw`, keys in non-unit constructors, localization entry keys and output keys remain blocked.

Canonical expressions retain the original tokens and constant-dependent fields still require prelude review, including other locales and overwritten English values. Consequently a changed constant in OLD versus NEW continues to trigger `opaque_expression_prelude_changed` and the existing controlled-execution rules; this feature does not substitute evaluated constants for the prelude or survival checks. If controlled execution is triggered in a file with otherwise permitted duplicate unit keys, the driver's collision audit rejects those duplicates with `execution_key_collision`, leaving the workset blocked.

## Native backend localization registration

A named accumulator file may register game-global keys with the localization manager backend only in this exact form: `local native_localization = { ... }` directly followed by the fixed six-statement tail (`Managers.localization`, one `language()` query, `translations[language] or translations.en` for each pair, one `append_backend_localizations`, one `reset_cache`) and then the outer `return`. Each native entry must be an identifier-shaped key mapped to a table of literal strings with unique locale keys and an `en` field. Every tail name (`native_localization`, `Managers`, `localization_manager`, `language`, `backend_localizations`, `key`, `translations`) must have exactly its expected binding references, all inside that span, and `pairs` must be unshadowed. Any other statement, method, fallback, call count, mutation, alias or reuse leaves the tail as `accumulator_statement_unproven` with uncovered language fields.

The proven entries are units in the `backend` container (`<sourceId> :: backend :: <key> :: <n>`), written back in place like other literal language tables. For this shape only, the host appends a modeled language line to the driver packet and runs the usual three executions once with `en` and once with `zh-tw`. The driver then binds a minimal `Managers.localization` model in the main chunk: one `language()` call, one `append_backend_localizations` of a plain table of identifier keys and string values, then one `reset_cache()`, in that order. All other members, writes, repeated or reordered calls and game-module access fail closed. The two runs must agree on every other output field. The recorded `backend/<key>` rows must match the scanned units: `en` from the `en` run, and `zh-tw` from the `zh-tw` run, which must equal the `en` value when the unit has no `zh-tw` field.

## Single accumulator alias

A named accumulator file may contain exactly one alias statement, `<acc>.<NEW> = <acc>.<OLD>`, at the top level between the accumulator's literal table (`local <acc> = { ... }`) and the outer `return <acc>`. `<OLD>` must be the only literal language-table entry with that identifier key in the initial table, unblocked and without nested units. `<NEW>` must be an identifier key that no existing key path uses. The accumulator may have no reference other than its declaration, the two sides of the alias and the return. More than one alias, an alias of an alias, a missing or nested target, an overwritten key, a bracketed or computed key, any other right-hand expression, an alias anywhere else, and a shadowed or otherwise referenced accumulator all leave the statement unproven, so the existing blockers apply.

The alias shares `<OLD>`'s table, so it adds no unit: translations for `<NEW>` come from `<OLD>`, writeback edits only `<OLD>`'s literal table, and the alias line stays byte-identical. The document records `accumulatorAlias` (`key`, `targetKey`, `targetUnitId`), and `$.<NEW>` stays in the key paths, so an OLD translated `<NEW>` entry that becomes an alias is blocked as `localization_key_no_longer_unit` instead of being treated as a deletion. When controlled execution runs, the driver emits rows for both keys. The `return/<NEW>` row is located only through the single target unit, and its final and construction values must equal the `return/<OLD>` rows; a missing, different or generated-write alias row fails as `execution_static_mismatch`, and without a proven alias the row has no static location.

## Another Scoreboard enemy registry

One MOD, Another Scoreboard (Nexus 1203), builds part of its localization from a sideloaded enemy registry. Only that exact shape is accepted. The localization file must start with exactly `local mod = get_mod("AnotherScoreboard")` and `local enemies = mod:io_dofile("AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies")`, directly followed by `local localization = { ... }`. The literal table must be directly followed by exactly this loop, matched token for token, and then by `return localization`:

```lua
for _, category in ipairs({ "specials", "elites" }) do
	for _, enemy in ipairs(enemies[category]) do
		localization[enemy.label] = {
			en = enemy.name.en,
			["zh-cn"] = enemy.name["zh-cn"],
			["zh-tw"] = enemy.name["zh-tw"],
		}
	end
end
```

`mod`, `get_mod`, `enemies`, `_`, `category`, `enemy` and `ipairs` must have exactly their expected binding references, all inside the prelude and the loop; `ipairs` and `get_mod` must be unshadowed; and the accumulator may be referenced only by its declaration, the loop write and the return. Any other MOD name, sideload path, category list, loop body, extra statement, or reference leaves the loop as `accumulator_statement_unproven`.

The proven loop reads its units from the registry file `scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua` in the same MOD folder; the workset loads it only when the MOD folder is `AnotherScoreboard`, from the base tree for OLD and from staging for NEW. Without it the document is blocked as `enemy_registry_source_unavailable`. The registry must pass the LuaJIT syntax check, use uniform newlines, and be exactly `return { ... }` built only from literal strings, unsigned numbers, booleans and nested tables, with unique keys. `specials` and `elites` must hold positional entry tables; each entry must have a literal identifier `label`, unique across both categories and not used by any key of the localization table, and a `name` table of literal strings keyed only by `en`, `zh-cn` and `zh-tw`, with `en` present. Other categories such as `lesser` stay out. Any violation is `enemy_registry_unproven`.

Each label becomes a `$` unit whose expressions and table offsets are located in the registry's `name` table and which records `sideloadPath`. The workset records `old.enemyRegistry` and `new.enemyRegistry` (path, hashes, raw NEW bytes) in its immutable contract. Apply writes only `zh-tw` fields of those `name` tables, as literal strings, records the registry edits under `apply.enemyRegistry`, writes the registry before the localization file, and leaves every other byte of both files unchanged; the receipt verifier checks both files. An OLD registry unit missing from NEW is blocked as `enemy_registry_unit_removed`, never accepted as a deletion. `mod-update.ps1` publishes the registry as a second localization record (`role = enemy-registry`, the main file is `role = main`) in C2/C3 and makes it an evidence target, so C1 never carries it. Before AI review or Apply the runner accepts no NEW file key other than the main file's evidence and `enemyRegistry`, and that registry only at exactly `scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua` in staging with a matching `old.enemyRegistry.path`. The raw worktree registry must equal `new.enemyRegistry.sha256` before C2, and after Apply the staged registry must equal `apply.enemyRegistry.outputSha256` and size before it is frozen into its `merged.lua` artifact. The Candidate Gate accepts two records only when the workset carries the registry, binds them by role, checks the registry record against `new.enemyRegistry` and `apply.enemyRegistry`, requires the F blob to equal its merged indexed bytes, and passes the registry's raw and merged artifacts to the receipt verifier, which re-proves OLD zh-TW survival on the published bytes.

When controlled execution runs, the host binds `get_mod("AnotherScoreboard")` to the executing MOD and supplies the registry as the only sideload, only for this exact shape. Each `return/<label>` row is located through its registry unit, and both its final and construction rows must carry exactly the unit's literal `en` and `zh-tw` values; anything else fails as `execution_static_mismatch`, and without the registry proof the label rows have no static location.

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

For each run with `symbolCount > 0`, the scanner tokenizes the unmodified main
source and each bound side load actually executed by `io_dofile`. Any `==` or
`~=` operator, or a bracketed index or constructor key other than a single
string or number literal, blocks the proof. Quoted strings, long strings and
comments can contain operator-like text. The blocker records the first
offending token and its zero-based character offset after any UTF-8 BOM.
Runs with zero symbolic nodes use native equality and table key semantics.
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
unprovable or mismatched expression blocks execution evidence. English classification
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
pinned-module `require`. The same detail codes may be resolved from
`unproven_localization_units` only when every detail meets those conditions.
`unproven_source_fields`, `mixed_io_dofile_loader`, `ambiguous_key_path`, and
`duplicate_static_key` are never resolved by execution evidence. The workset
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
| `execution_budget_exceeded`, `execution_nondeterministic` | Bounded repeatable output |
| `execution_key_collision`, `execution_unsupported_value` | Unique, representable localization values |
| `execution_symbol_observation_unsupported` | Symbolic runs without equality operators or computed bracket keys in executed sources |
| `execution_static_mismatch`, `execution_unit_without_static_location`, `execution_missing_static_unit` | Agreement between scanner locations and runtime values |
| `execution_survival_failed` | Matching OUTPUT keys, English and preserved Traditional Chinese |
