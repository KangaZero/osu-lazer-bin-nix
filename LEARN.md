# LEARN.md — The whole codebase, explained for a dev learning Nix

This document teaches **every file, every line, and every concept** in this
repository, top to bottom. It assumes you can program (variables, functions,
JSON-ish data) but have **never written Nix**. By the end you'll understand not
just *what* this flake does, but *why* each piece of syntax exists.

> **What this repo is:** a [Nix flake](#part-2--what-is-a-flake) that adds a
> `programs.osu` option to **home-manager** and **NixOS**, letting you list
> beatmaps and skins declaratively and have them imported into osu!lazer.

**Read it in order.** Each part builds on the previous one. Code is quoted with
the real line numbers so you can open the file alongside.

---

## Table of contents

1. [The mental model: why Nix is weird (and good)](#part-1--the-mental-model)
2. [What is a flake?](#part-2--what-is-a-flake)
3. [Nix language crash course](#part-3--nix-language-crash-course)
4. [`flake.nix` line by line](#part-4--flakenix-line-by-line)
5. [The NixOS / home-manager module system](#part-5--the-module-system)
6. [`modules/lib.nix` line by line](#part-6--moduleslibnix-line-by-line)
7. [`modules/home-manager.nix` and `modules/nixos.nix`](#part-7--the-two-thin-modules)
8. [`modules/osu-launch.sh` — the runtime script](#part-8--osu-launchsh)
9. [`tests/launcher-test.sh` — the unit test](#part-9--the-unit-test)
10. [The `checks` and CI](#part-10--checks-and-ci)
11. [Eval time vs build time vs runtime](#part-11--the-three-times)
12. [How a real install flows end to end](#part-12--end-to-end)
13. [Glossary & cheat sheet](#part-13--glossary)
14. [Exercises](#part-14--exercises)
15. [Further reading & references](#part-15--further-reading--references)

> **Accuracy note.** The Nix claims in this doc were fact-checked against the
> official Nix/Nixpkgs/NixOS manuals, the osu! wiki, and the `ppy/osu` source.
> Each part ends with a **📚 Learn more** link to the canonical reference, and
> [Part 15](#part-15--further-reading--references) collects them all.

---

## Part 1 — The mental model

Three ideas explain almost everything strange about Nix.

**1. The Nix language is a pure, lazy, functional configuration language.**
- *Pure*: by default an expression has no side effects. It can't print, mutate a
  variable, or read the clock. It just **evaluates to a value**, and the same
  input always gives the same output. (There are deliberate escape hatches —
  `--impure`, `builtins.getEnv`, `builtins.currentTime`, import-from-derivation —
  but purity is the default *and* the convention.)
- *Lazy*: nothing is computed until it's actually needed. You can describe a
  100 GB build and, if no one asks for its result, Nix never runs it.
- *Functional*: functions are values, there are no statements, no loops — you
  transform data with functions like `map` and `filter`.

**2. The Nix store caches build results, addressed by their inputs.**
Everything Nix builds lands in `/nix/store/<hash>-<name>`. By default that
`<hash>` is **input-addressed**: it's computed from the build recipe and *all of
its inputs* — *before* the output even exists — **not** from the output's bytes.
Change any input → different hash → different path; identical inputs → one shared
path. (Truly *content*-addressed outputs, where the hash comes from the produced
bytes, are an opt-in experimental feature — `ca-derivations`.) This input
addressing is why Nix builds are reproducible and cacheable.

📚 Learn more: [nix.dev — Nix language tutorial](https://nix.dev/tutorials/nix-language) ·
[Nix manual — store object content-address](https://nix.dev/manual/nix/stable/store/store-object/content-address)

**3. A *derivation* is a recipe for one build step.**
The Nix language doesn't build anything. It **evaluates** to a data structure
describing builds — derivations. Then Nix the tool *realises* (runs) them. So
there are two distinct phases: **evaluation** (run the `.nix` code → produce
derivations) and **build/realisation** (run those derivations → produce store
paths). Keeping these separate in your head is the single most important skill.
We dedicate [Part 11](#part-11--the-three-times) to it.

---

## Part 2 — What is a flake?

A **flake** is a directory with a `flake.nix` file that exposes a *standard,
discoverable* set of outputs (packages, modules, dev shells, tests…) and pins
its dependencies in a lockfile (`flake.lock`).

Before flakes, Nix code relied on ambient global state (`<nixpkgs>` channels)
that differed per machine, so "works on my machine" was rampant. A flake instead
**declares its inputs explicitly** and **locks them to exact git revisions**, so
everyone who builds it gets byte-for-byte the same dependencies.

A `flake.nix` is, at its core, an attribute set (a key/value map) with two keys:

```nix
{
  inputs  = { ... };   # what this flake depends on (other flakes)
  outputs = inputs: { ... };  # a FUNCTION producing what this flake provides
}
```

- `inputs` says *"I depend on nixpkgs at this revision."*
- `outputs` is a **function**. Nix fetches+locks your inputs, then *calls*
  `outputs` with the resolved inputs, and whatever attribute set you return
  becomes the flake's public API.

Consumers reach those outputs by path: `nixpkgs#hello`,
`github:you/repo#packages.x86_64-linux.default`,
`yourflake.nixosModules.osu`, etc.

Some output names are **conventions the `nix` CLI knows about**:

| Output | Consumed by | Meaning |
|---|---|---|
| `packages.<system>.<name>` | `nix build .#name` | buildable things |
| `checks.<system>.<name>` | `nix flake check` | tests/lints that must pass |
| `formatter.<system>` | `nix fmt` | the code formatter |
| `devShells.<system>.<name>` | `nix develop` | dev environments |
| `nixosModules.<name>` | a NixOS config's `imports` | NixOS modules |
| `homeManagerModules.<name>` | a home-manager config's `imports` | HM modules |

Note the `<system>` level (e.g. `x86_64-linux`, `aarch64-darwin`): a built
package is specific to a CPU+OS, so those outputs are organized per system.
Modules are just code (system-agnostic), so they are **not** nested per system.

📚 Learn more: [nix.dev — Flakes concept](https://nix.dev/concepts/flakes) ·
[Nix manual — `nix flake` (outputs schema & lock files)](https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-flake) ·
[NixOS wiki — Flakes](https://wiki.nixos.org/wiki/Flakes)

---

## Part 3 — Nix language crash course

Everything below appears in this repo. Skim it, then refer back as you read the
files. Every value in Nix is one of: **int, float, string, path, bool, null,
list, attribute set, or function.**

### 3.1 Attribute sets (the workhorse)

A map from string keys to values, written with `{ }` and **semicolons**:

```nix
{ name = "osu"; count = 2; nested = { a = 1; }; }
```

Access with a dot: `config.programs.osu`. Nested keys can be written flat with
dots: `inputs.nixpkgs.url = "...";` is sugar for `inputs = { nixpkgs = { url = "..."; }; };`.

- **Merge / update** with `//`: `{ a = 1; } // { a = 2; b = 3; }` → `{ a = 2; b = 3; }`
  (right side wins). You'll see this in `fetch` in `lib.nix`.
- **Has-attribute / fallback** with `or`: `x.meta or { }` means "`x.meta` if it
  exists, otherwise `{ }`". Used for `realPkg.meta or { }`.

### 3.2 `rec` — recursive attribute sets

Normally keys in `{ }` can't see each other. `rec { }` lets them:

```nix
rec {
  osu = import ./modules/nixos.nix;
  default = osu;   # only legal because of `rec`
}
```

Without `rec`, `default = osu` would error ("undefined variable `osu`").

### 3.3 `let … in` — local bindings

Introduces names usable in the expression after `in`:

```nix
let
  base = baseNameOf config.url;
in
if lib.hasSuffix ext base then base else "${base}${ext}"
```

`let` bindings are also mutually recursive and lazy — order doesn't matter and
unused bindings are never evaluated.

### 3.4 `inherit` — shorthand for "same name"

`inherit x;` inside a set means `x = x;` (pull `x` from the surrounding scope).
`inherit (obj) a b;` means `a = obj.a; b = obj.b;`. Two real examples:

```nix
inherit (nixpkgs) lib;          # lib = nixpkgs.lib;
inherit (spec) url name;        # url = spec.url; name = spec.name;
```

It's purely sugar, but it keeps code DRY and statix nudges you toward it.

### 3.5 Functions

Nix functions take **exactly one argument** and are written `arg: body`:

```nix
ext: types.submodule ( ... )       # a function taking `ext`
```

Multiple "arguments" are really functions returning functions (currying):
`a: b: a + b` is "a function that returns a function". You call it `(f 1) 2`,
usually written `f 1 2`.

The argument is often an **attribute set destructured by pattern**:

```nix
{ pkgs }: { ... }                  # requires exactly the key `pkgs`
{ config, lib, pkgs, ... }: { ... } # requires these, `...` allows extras
{ a ? 5 }: ...                     # `a` defaults to 5 if not passed
```

The `...` is important in module functions: NixOS passes *many* arguments and
your module only names the ones it uses.

### 3.6 Strings & interpolation

- Normal string: `"hello"`.
- **Interpolation**: `"${expr}"` splices a value into a string. `"${base}${ext}"`.
- **Indented (multi-line) strings**: `''  …  ''`. Nix strips common leading
  indentation — perfect for embedding shell scripts. Inside `''…''`:
  - `${…}` still interpolates Nix values.
  - To write a **literal** `${` (so the shell, not Nix, expands it) you escape
    it as `''${`. That's why the launcher has `''${XDG_DATA_HOME:-…}`.
  - A bare `$` not followed by `{` is already literal, so `$out`, `$@`, `$f`
    need no escaping.

This `${}`-vs-`''${}` distinction is the #1 confusion when embedding bash in
Nix. We'll see it resolved cleanly in this repo by moving bash into a real
`.sh` file.

### 3.7 Lists

Space-separated, in brackets, **no commas**:

```nix
[ "x86_64-linux" "aarch64-linux" ]
[ pkgs.bash pkgs.coreutils ]
```

### 3.8 Paths

A bareword with a slash is a **path literal**, resolved relative to the file it's
written in: `./modules/nixos.nix`, `./.` (the current directory). Paths are a
distinct type from strings.

Crucially: when a path is **interpolated into a string or used where a string is
expected, Nix copies that file/dir into the store** and substitutes the store
path. So `${./osu-launch.sh}` in `lib.nix` literally copies the script into
`/nix/store/…-osu-launch.sh` and inserts that path. This is how source files get
into builds.

### 3.9 `if / then / else` and conditionals

`if` is an **expression** (it returns a value), not a statement:

```nix
if spec.hash != "" then { inherit (spec) hash; } else { inherit (spec) sha256; }
```

There's no `if` without `else` — both branches must exist because the whole
thing must evaluate to a value.

### 3.10 `import`

`import ./file.nix` reads the file, evaluates it, and returns its value. If the
file is a function (most are), you then call it with arguments:

```nix
import ./lib.nix { inherit lib; }   # load lib.nix (a function) and call it
```

### 3.11 Builtins and `lib`

- **`builtins.*`** are primitive functions baked into the evaluator:
  `builtins.filter`, `map` (also available unqualified), `toString`,
  `baseNameOf`, `readFile`.
- **`lib`** is the nixpkgs standard library (`nixpkgs.lib`): hundreds of helpers
  built *on top of* builtins. This repo uses `lib.genAttrs`,
  `lib.concatStringsSep`, `lib.concatMapStringsSep`, `lib.hasSuffix`,
  `lib.escapeShellArg`, `lib.fileset.*`, `lib.optionalString`, `lib.warnIf`,
  `lib.head`, `lib.evalModules`, `lib.mkOption`, `lib.mkEnableOption`,
  `lib.types`, `lib.literalExpression`, `lib.literalMD`.

You'll meet each where it's used.

📚 Learn more: [Nix manual — language](https://nix.dev/manual/nix/stable/language/) ·
[Nix manual — string literals & escaping](https://nix.dev/manual/nix/stable/language/string-literals) ·
[noogle.dev — search any `lib`/`builtins` function](https://noogle.dev)

---

## Part 4 — `flake.nix` line by line

This is the entry point. Open `flake.nix`.

```nix
1  {
2    description = "Declarative osu!lazer beatmaps & skins via Nix (programs.osu)";
3
4    inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
```

- Line 1: the whole file is **one attribute set** (`{ … }`).
- `description`: human-readable, shown by `nix flake show`/`metadata`.
- `inputs.nixpkgs.url = …`: our single dependency. The flat-dotted form means
  `inputs = { nixpkgs = { url = "github:NixOS/nixpkgs/nixos-26.05"; }; };`. The
  ref `github:NixOS/nixpkgs/nixos-26.05` points at the `nixos-26.05` branch. The
  first build writes a `flake.lock` pinning it to an exact commit; later builds
  reuse that pin until you `nix flake update`.

```nix
6    outputs =
7      { nixpkgs, ... }:
```

- `outputs` is a **function**. Its single argument is an attribute set of the
  resolved inputs. We destructure out `nixpkgs` and `...` ignores the rest (Nix
  also injects `self`, which we don't use — and deadnix flagged it earlier, so
  it's gone).

```nix
8      let
9        inherit (nixpkgs) lib;
```

- `let` starts local bindings for the function body.
- `inherit (nixpkgs) lib;` binds `lib = nixpkgs.lib;` — the standard library.
  We use it constantly, so giving it a short name pays off.

```nix
11       systems = [
12         "x86_64-linux"
13         "aarch64-linux"
14         "x86_64-darwin"
15         "aarch64-darwin"
16       ];
17       forAllSystems = lib.genAttrs systems;
```

- `systems`: a list of the four platforms we support.
- `lib.genAttrs systems` returns a **function**. `genAttrs keys f` builds the
  attribute set `{ key = f key; }` for every key. So `forAllSystems (system: X)`
  produces `{ "x86_64-linux" = X; "aarch64-linux" = X; … }`. This is the idiom
  for filling in the per-`<system>` level of `packages`/`checks`/`formatter`
  without writing each system out four times.

```nix
19       # Exactly the files we lint/test, so the check derivations have a stable
20       # input hash (no .git, result symlinks, .direnv, etc).
21       src = lib.fileset.toSource {
22         root = ./.;
23         fileset = lib.fileset.unions [
24           ./flake.nix
25           ./modules
26           ./tests
27         ];
28       };
```

- `lib.fileset` is a typed way to select a *subset* of files. `unions` combines
  several paths; `toSource { root; fileset; }` produces a store path containing
  **only** those files (relative to `root`).
- **Why bother?** If we used `./.` directly, the store copy would include `.git`,
  `result` symlinks, `.direnv`, editor temp files… Any change to those would
  change the hash and needlessly rebuild the checks. `fileset` makes the check
  inputs *deterministic and minimal*. `src` is used by every check below.

```nix
29     in
30     {
```

- End of `let`; the attribute set after `in` is the function's return value —
  i.e. the **flake outputs**.

```nix
31       homeManagerModules = rec {
32         osu = import ./modules/home-manager.nix;
33         default = osu;
34       };
35
36       nixosModules = rec {
37         osu = import ./modules/nixos.nix;
38         default = osu;
39       };
```

- Two module outputs. `import ./modules/…nix` loads the module **function**
  (we do *not* call it — the module system will, later, with the right args).
- `rec` lets `default = osu;` reference the sibling `osu`. Exposing both a named
  `osu` and a `default` is convention: users can write
  `imports = [ flake.nixosModules.osu ];` or rely on `.default`.
- These are **not** nested per system — modules are plain code.

```nix
41       packages = forAllSystems (
42         system:
43         let
44           pkgs = nixpkgs.legacyPackages.${system};
45         in
46         {
47           default = pkgs.osu-lazer-bin;
48           inherit (pkgs) osu-lazer-bin;
49         }
50       );
```

- `forAllSystems (system: …)` fills in all four systems.
- `nixpkgs.legacyPackages.${system}` is the giant attribute set of all nixpkgs
  packages **for that system**. (`${system}` is dynamic attribute access — the
  key comes from a variable.) Why *legacy*? The standard `packages.<system>`
  output must be a **flat** attribute set of derivations, but nixpkgs's top level
  is huge and **deeply nested**; fully traversing it for commands like
  `nix flake show`/`check` would be prohibitively slow. `legacyPackages` is the
  conventional escape hatch the CLI treats specially (it skips that deep
  evaluation), letting nixpkgs expose its nested set anyway. Think of `pkgs` as
  "all of nixpkgs".
- We re-export the upstream `osu-lazer-bin` as both `default` and its own name,
  so `nix build .#osu-lazer-bin` works. `inherit (pkgs) osu-lazer-bin;` =
  `osu-lazer-bin = pkgs.osu-lazer-bin;` (statix prefers the `inherit` form).

```nix
52       checks = forAllSystems (
53         system:
54         let
55           pkgs = nixpkgs.legacyPackages.${system};
56         in
57         {
```

- `checks.<system>.<name>` are derivations that **must build successfully** for
  `nix flake check` to pass. Each one below is a tiny build that runs a tool and
  `touch`es its output on success (a failing tool makes the build fail).

```nix
58           # `nixfmt --check` over every tracked .nix file.
59           formatting = pkgs.runCommand "check-formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
60             cd ${src}
61             nixfmt --check flake.nix modules/*.nix
62             touch $out
63           '';
```

- **`pkgs.runCommand name env script`** is a *trivial builder*: it creates a
  derivation that just runs `script` in a sandbox. It's the simplest way to "run
  a command and capture the result".
- `nativeBuildInputs = [ pkgs.nixfmt ]` puts the `nixfmt` binary on `$PATH`
  during the build. The precise distinction (it only matters under
  cross-compilation) is about **platform**, not "tools vs libraries":
  `nativeBuildInputs` are deps that **run on the build machine**
  (`depsBuildHost`), whereas `buildInputs` are deps that run on the **host**
  machine where the output executes (`depsHostTarget`). For an ordinary native
  build the tools-vs-libraries heuristic happens to coincide, but the platform
  offset is the actual rule.
- The script is an indented string. `cd ${src}` enters the store copy of our
  source (recall `src` is a path → copied to the store → interpolates to
  `/nix/store/…`). `nixfmt --check` exits non-zero if any file isn't formatted,
  which fails the build. `touch $out` creates the required output (every
  derivation must produce `$out`); reaching it means success.

```nix
65           # Dead/unused code.
66           deadnix = pkgs.runCommand "check-deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
67             cd ${src}
68             deadnix --fail flake.nix modules/*.nix
69             touch $out
70           '';
71
72           # Static analysis / anti-pattern lints.
73           statix = pkgs.runCommand "check-statix" { nativeBuildInputs = [ pkgs.statix ]; } ''
74             statix check ${src}
75             touch $out
76           '';
```

- Same pattern with different tools. `deadnix --fail` errors on unused bindings;
  `statix check` errors on anti-patterns (e.g. `x = y.x` that should be
  `inherit (y) x`). These are the linters you ran while building the repo.

```nix
78           # Unit test for the import/dedup/passthrough logic in osu-launch.sh.
79           launcher =
80             pkgs.runCommand "check-launcher"
81               {
82                 nativeBuildInputs = [
83                   pkgs.bash
84                   pkgs.coreutils
85                   pkgs.gnugrep
86                   pkgs.gnused
87                 ];
88               }
89               ''
90                 bash ${src}/tests/launcher-test.sh
91                 touch $out
92               '';
```

- Runs our shell unit test **inside the Nix sandbox**. The `nativeBuildInputs`
  list provides the exact tools the test needs (`bash`, plus coreutils for
  `mktemp`/`wc`/`tr`, `grep`, `sed`) — the sandbox has *no* ambient tools, so you
  declare them. If the test script exits non-zero, the build fails.
- This is the payoff of moving the logic into `osu-launch.sh`: the **same script
  the real wrapper runs** is exercised here.

```nix
94           # Force a full evaluation of the module graph (options + fetch + the
95           # symlinkJoin wrapper) using a free stub package, so eval regressions
96           # fail CI. Only evaluates — does not build the wrapper or fetch files.
97           module-eval =
98             let
99               eval = lib.evalModules {
100                modules = [
101                  (import ./modules/nixos.nix)
102                  { _module.args.pkgs = pkgs; }
103                  {
104                    options.environment.systemPackages = lib.mkOption {
105                      type = lib.types.listOf lib.types.package;
106                      default = [ ];
107                    };
108                    options.assertions = lib.mkOption {
109                      type = lib.types.listOf lib.types.unspecified;
110                      default = [ ];
111                    };
112                  }
113                  {
114                    programs.osu = {
115                      enable = true;
116                      package = pkgs.hello; # free stand-in for the unfree osu-lazer-bin
117                      maps = [
118                        {
119                          url = "https://example.com/x";
120                          sha256 = lib.fakeSha256;
121                          name = "x.osz";
122                        }
123                      ];
124                    };
125                  }
126                ];
127              };
128              wrapped = lib.head eval.config.environment.systemPackages;
129            in
130            pkgs.runCommand "check-module-eval" { } ''
131              echo "evaluated: ${wrapped.drvPath}" > $out
132            '';
```

- This check exercises the **module system itself** (Part 5). `lib.evalModules`
  is exactly what NixOS/home-manager use under the hood: give it a list of
  modules, it merges their options and config and returns `eval.config`.
- The modules list is:
  1. `(import ./modules/nixos.nix)` — our actual module.
  2. `{ _module.args.pkgs = pkgs; }` — supplies the `pkgs` argument the module
     expects (outside real NixOS we must provide it ourselves).
  3. A module **declaring** the two options our module *writes to*
     (`environment.systemPackages`, `assertions`) — because bare `evalModules`
     doesn't know about NixOS options, we stub just enough.
  4. A module **setting** `programs.osu` with a free `package = pkgs.hello`
     (avoids the unfree license gate of `osu-lazer-bin`) and one map using
     `lib.fakeSha256` (a valid-looking dummy hash).
- `wrapped = lib.head …systemPackages` grabs the package our module installed.
- The `runCommand` only does `echo "${wrapped.drvPath}"`. Reading **`.drvPath`**
  forces Nix to *evaluate* the entire derivation graph (options → `fetchurl` →
  `writeShellScript` → `symlinkJoin`) **without building it**. So this check is a
  cheap, network-free guard that the module still evaluates after any change.

```nix
136      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);
137    };
138  }
```

- `formatter.<system>` tells `nix fmt` which formatter to run. We point it at
  `nixfmt`. Now `nix fmt` formats the repo.

That's the entire public surface: **modules** (the feature), **packages**
(convenience re-exports), **checks** (CI gates), **formatter** (`nix fmt`).

📚 Learn more: [`nix flake check` reference](https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-flake-check) ·
[Nixpkgs manual — `legacyPackages` rationale](https://github.com/NixOS/nixpkgs/blob/master/flake.nix) ·
[Nixpkgs manual — trivial builders (`runCommand`/`writeText`)](https://nixos.org/manual/nixpkgs/stable/#chap-trivial-builders) ·
[`lib.fileset` tutorial](https://nix.dev/tutorials/working-with-local-files)

---

## Part 5 — The module system

Both `home-manager.nix` and `nixos.nix` are **modules**, so you need the model
before reading them.

A **module** is a function `{ config, lib, pkgs, ... }: { options = …; config = …; }`:

- **`options`** *declares* settings: their type, default, description. Declaring
  `options.programs.osu.maps` says "a setting called `programs.osu.maps` exists,
  it's a list of …".
- **`config`** *sets* values — both for your own options and for options
  declared by other modules (e.g. `environment.systemPackages`).

You write many small modules; the **module system merges them all** with
`lib.evalModules`. Merging is type-aware: lists concatenate, attrsets merge,
booleans OR together via `mkEnableOption`, conflicts error. The merged result is
`config`, which the whole system then reads.

The function arguments are injected by the evaluator:
- `config` — the *fully merged* settings (so one module can read what another
  set). This is lazy, which is why a module can reference `config.programs.osu`
  that it itself partly defines.
- `lib`, `pkgs` — the standard library and package set.
- `...` — there are many more args (`options`, `specialArgs`, …); `...` lets you
  ignore them.

Two helpers you'll see:
- **`lib.mkOption { type; default; description; … }`** declares one option.
- **`lib.mkIf cond { … }`** makes a whole config block conditional. It's not a
  plain `if` because the module system needs to see the structure even when
  `cond` is false (for merging/laziness). A plain `if` would force the condition
  *before* option values are known, which causes infinite recursion in the
  module fixpoint; `mkIf` defers it. `mkIf false { … }` contributes nothing.

📚 Learn more: [nix.dev — module system tutorial](https://nix.dev/tutorials/module-system/) ·
[NixOS manual — writing modules](https://nixos.org/manual/nixos/stable/#sec-writing-modules) ·
[NixOS manual — option types](https://nixos.org/manual/nixos/stable/#sec-option-types)

---

## Part 6 — `modules/lib.nix` line by line

This file is **not itself a module**. It's a plain function returning a set of
helpers (`mkOptions`, `mkAssertions`, `mkPackage`) that *both* modules reuse, so
the real logic lives in one place. Open `modules/lib.nix`.

```nix
12  { lib }:
13  let
14    inherit (lib) types mkOption mkEnableOption;
```

- The file is a function taking `{ lib }`. The two thin modules call it with
  `import ./lib.nix { inherit lib; }`.
- `inherit (lib) types mkOption mkEnableOption;` pulls three names out of `lib`
  so we can write `mkOption` instead of `lib.mkOption` below.

### 6.1 The content submodule (lines 16–63)

```nix
16    # A single downloadable beatmap set (.osz) or skin (.osk).
17    contentSubmodule =
18      ext:
19      types.submodule (
20        { config, ... }: {
21          options = {
```

- `contentSubmodule` is a **function of `ext`** (`".osz"` or `".osk"`). It
  returns a **type**. We'll use it as the element type of the `maps`/`skins`
  lists, so each list element is itself a small structured record.
- `types.submodule` creates a "nested module" type — an option whose value is an
  attribute set with its *own* declared options. The argument is a module, here
  `{ config, ... }: { options = { … }; }`. The inner `config` refers to **this
  element's** values (used to compute the default `name`).

```nix
22            url = mkOption {
23              type = types.str;
24              description = "Direct download URL to the ${ext} file.";
25              example =
26                if ext == ".osz" then "https://catboy.best/d/1234567" else "https://example.com/skins/my-skin.osk";
27            };
```

- `url`: a required string option (`types.str`). No `default`, so the user
  *must* set it. `example` and `description` feed documentation. Note `${ext}` is
  Nix interpolation into the description, and the `example` is chosen with an
  `if`/`else` expression based on which extension this submodule is for.

```nix
29            hash = mkOption {
30              type = types.str;
31              default = "";
32              description = ''
33                SRI hash of the file, e.g. "sha256-AAAA...". Recommended.
34                Set exactly one of {option}`hash` or {option}`sha256`.
35                Get it with: `nix store prefetch-file --name <name>${ext} <url>`.
36              '';
37            };
38
39            sha256 = mkOption {
40              type = types.str;
41              default = "";
42              description = ''
43                sha256 hash (base32 or hex). Alternative to {option}`hash`.
44              '';
45            };
```

- Two optional hash fields, both defaulting to `""` (empty = "not set"). The
  user provides exactly one. Descriptions use `''…''` multi-line strings;
  `{option}\`hash\`` is documentation markup. `${ext}` again interpolates.
- *Why two?* `hash` is the modern SRI form (`sha256-…`); `sha256` is the older
  bare form. Supporting both is a kindness; `mkPackage` picks whichever is set.

```nix
47            name = mkOption {
48              type = types.str;
49              default =
50                let
51                  base = baseNameOf config.url;
52                in
53                if lib.hasSuffix ext base then base else "${base}${ext}";
54              defaultText = lib.literalMD "derived from the URL, ending in `${ext}`";
55              description = ''…'';
56            };
```

- `name` is the store filename for the downloaded file. Its **default is
  computed** from this element's own `config.url`:
  - `baseNameOf config.url` takes the last path segment of the URL
    (`https://…/1234567` → `"1234567"`).
  - `lib.hasSuffix ext base` checks whether it already ends in `.osz`/`.osk`. If
    not, append `ext`. Result: a filename osu! will recognize by extension.
- `defaultText` is documentation-only: the *real* default is a computed
  expression that wouldn't render nicely, so `lib.literalMD` supplies a prose
  description instead. (`lib.literalExpression` does the same for code snippets.)

```nix
64  in
65  rec {
```

- End of the `let`; we now return a `rec` set of helpers. It's `rec` here mostly
  for forward-compatibility (helpers could reference each other); none currently
  do, but the pattern is harmless.

### 6.2 `mkOptions` — the option declarations (lines 66–107)

```nix
67    mkOptions = { pkgs }: {
68      enable = mkEnableOption "osu!lazer with declaratively managed beatmaps and skins";
```

- `mkOptions` is a function of `{ pkgs }` (it needs `pkgs` for the default
  package). It returns the attribute set that each module mounts at
  `options.programs.osu`.
- **`mkEnableOption "…"`** is sugar that declares a boolean option defaulting to
  `false`, with a standard description ("Whether to enable …"). It's the
  conventional on/off switch.

```nix
70      package = mkOption {
71        type = types.package;
72        default = pkgs.osu-lazer-bin;
73        defaultText = lib.literalExpression "pkgs.osu-lazer-bin";
74        description = ''… `pkgs.osu-lazer-bin.override { nativeWayland = true; }`. '';
75      };
```

- `package`: which osu! derivation to wrap. `types.package` accepts a
  derivation. Default is upstream `pkgs.osu-lazer-bin`. `defaultText` shows
  `pkgs.osu-lazer-bin` in docs instead of a giant evaluated derivation.

```nix
80      maps = mkOption {
81        type = types.listOf (contentSubmodule ".osz");
82        default = [ ];
83        description = ''…'';
84        example = lib.literalExpression ''
85          [
86            { url = "https://catboy.best/d/1234567"; sha256 = "..."; name = "blue-zenith.osz"; }
87          ]
88        '';
89      };
```

- `maps`: **`types.listOf (contentSubmodule ".osz")`** = a list whose every
  element is validated against the `.osz` submodule from §6.1. Default `[ ]`.
- `example` uses `lib.literalExpression` so the docs show the literal Nix code
  rather than an evaluated value.
- `skins` (lines 94–106) is identical but with `".osk"`.

### 6.3 `mkAssertions` — friendly validation (lines 109–122)

```nix
110   mkAssertions =
111     cfg:
112     let
113       missingHash = builtins.filter (e: e.hash == "" && e.sha256 == "") (cfg.maps ++ cfg.skins);
114     in
115     [
116       {
117         assertion = missingHash == [ ];
118         message =
119           "programs.osu: every map/skin needs a `hash` or `sha256`. Missing for: "
120           + lib.concatMapStringsSep ", " (e: e.url) missingHash;
121       }
122     ];
```

- A function of `cfg` (the user's `programs.osu` settings) returning a list of
  **assertions** — the NixOS/home-manager mechanism for "fail the build with a
  clear message if a condition is false".
- `cfg.maps ++ cfg.skins` concatenates the two lists (`++` is list
  concatenation).
- `builtins.filter pred list` keeps elements where `pred` is true. The predicate
  `(e: e.hash == "" && e.sha256 == "")` selects entries with *no* hash at all.
- An assertion is `{ assertion = <bool>; message = <string>; }`. Here it passes
  iff `missingHash == [ ]` (nothing missing). If some are missing, the message
  lists their URLs via **`lib.concatMapStringsSep sep f list`** — maps `f` over
  the list and joins with `sep` (here `", "`). `e: e.url` extracts each URL.
- Net effect: instead of a cryptic `fetchurl` error, the user sees exactly which
  entries lack a hash.

### 6.4 `mkPackage` — building the wrapped osu! (lines 124–185)

This is the heart of the repo. It turns the config into the derivation the
modules install.

```nix
125   mkPackage =
126     { pkgs, cfg }:
127     let
128       fetch =
129         spec:
130         pkgs.fetchurl (
131           {
132             inherit (spec) url name;
133           }
134           // (if spec.hash != "" then { inherit (spec) hash; } else { inherit (spec) sha256; })
135         );
```

- `fetch` turns one map/skin spec into a **fixed-output derivation** that
  downloads the file. **`pkgs.fetchurl`** takes `{ url; name; hash | sha256; }`.
- We build its argument by merging two sets with `//`:
  - `{ inherit (spec) url name; }` → `{ url = spec.url; name = spec.name; }`.
  - then `//` a set choosing the hash field: if `spec.hash` is non-empty use
    `{ hash = spec.hash; }`, else `{ sha256 = spec.sha256; }`.
- **Why a hash is mandatory:** `fetchurl` is a *fixed-output derivation* — its
  output hash is declared up front. That's the only kind of derivation allowed
  to access the network (purity: the hash guarantees you got the expected
  bytes). No hash → no download.

```nix
137       allFiles = map fetch (cfg.maps ++ cfg.skins);
```

- `map f list` applies `f` to each element. So `allFiles` is the list of
  fetch-derivations for every map and skin. (`map` is lazy: a fetch only runs if
  its store path is actually demanded.)

```nix
139       # One store path per line; consumed by the launcher at runtime.
140       importList = pkgs.writeText "osu-nix-import-list" (
141         lib.concatStringsSep "\n" (map toString allFiles)
142       );
```

- **`pkgs.writeText name contents`** creates a derivation whose output is a file
  containing `contents`. A trivial builder, like a "constant file in the store".
- `map toString allFiles` converts each fetch-derivation to its **store path
  string** (`toString drv` = its `outPath`, e.g. `/nix/store/…-blue-zenith.osz`).
- `lib.concatStringsSep "\n" …` joins them with newlines.
- Result: a store file listing one beatmap/skin store path per line. The runtime
  launcher reads this to know what to import. Referencing each file's `outPath`
  here also makes the launcher **depend on** those files, so they're guaranteed
  present in the store before osu! runs.

```nix
144       realPkg = cfg.package;
```

- Shorthand for the package we're wrapping.

```nix
146       # The import logic lives in osu-launch.sh (single source of truth, shared
147       # with tests/launcher-test.sh). We just inject the two inputs and run it.
148       launcher = pkgs.writeShellScript "osu-launch" ''
149         export OSU_IMPORT_LIST=${importList}
150         export OSU_REAL_BIN=${lib.escapeShellArg "${realPkg}/bin/osu!"}
151         exec ${pkgs.runtimeShell} ${./osu-launch.sh} "$@"
152       '';
```

- **`pkgs.writeShellScript name text`** writes an executable script (with a bash
  shebang) into the store and returns its path.
- This tiny wrapper just sets two environment variables and execs the real logic:
  - `OSU_IMPORT_LIST=${importList}` → the store path of the list file from above.
  - `OSU_REAL_BIN=${lib.escapeShellArg "${realPkg}/bin/osu!"}` → the path to the
    actual osu! binary. **`lib.escapeShellArg`** safely single-quotes it; needed
    because the filename literally contains `!` and we don't want the shell to
    misinterpret anything.
  - `exec ${pkgs.runtimeShell} ${./osu-launch.sh} "$@"`:
    - `${./osu-launch.sh}` is a **path interpolation** — it copies our script
      into the store and inserts that path. This is what makes the `.sh` file the
      single source of truth shared with the test.
    - `${pkgs.runtimeShell}` is the system bash; we run the script through it
      explicitly so we don't depend on the script's own executable bit.
    - `exec` *replaces* this process with the script (no extra shell lingering),
      and `"$@"` forwards any CLI args the user passed.
- **Notice there is no `''${…}` escaping here**, because all `${…}` on these
  lines are genuine *Nix* interpolations (store paths). The shell-level `${…}`
  lives in the separate `.sh` file, sidestepping the escaping headache entirely.

```nix
154       wrapped = pkgs.symlinkJoin {
155         name = "${realPkg.name or "osu-lazer-bin"}-with-content";
156         paths = [ realPkg ];
157         postBuild = ''
158           # Route every launch (CLI and .desktop) through the import launcher.
159           rm -f "$out/bin/osu!"
160           ln -s ${launcher} "$out/bin/osu!"
161
162           # Rewrite desktop entries so launching from the app menu also imports.
163           if [ -d "$out/share/applications" ]; then
164             for d in "$out/share/applications"/*.desktop; do
165               [ -e "$d" ] || continue
166               real=$(readlink -f "$d")
167               rm -f "$d"
168               sed -E "s|^Exec=.*|Exec=$out/bin/osu! %U|" "$real" > "$d"
169             done
170           fi
171         '';
172         meta = realPkg.meta or { };
173       };
```

- **`pkgs.symlinkJoin { name; paths; postBuild; }`** builds a new package whose
  output is a tree of **symlinks** into each input in `paths`. Here `paths =
  [ realPkg ]`, so initially `$out` mirrors the real osu! package (its `bin/`,
  `share/`, etc. all symlinked through). It's a cheap way to "take a package and
  tweak a couple of files".
- `name`: `"${realPkg.name or "osu-lazer-bin"}-with-content"`. The `or` provides
  a fallback if `realPkg.name` is missing. So you get e.g.
  `osu-lazer-bin-2026.518.0-with-content`.
- `postBuild` runs *after* the symlinks are created, and is where we override:
  - `rm -f "$out/bin/osu!"` removes the symlink to the real binary. (`-f` so it's
    fine if absent.)
  - `ln -s ${launcher} "$out/bin/osu!"` points `osu!` at our launcher instead.
    Now anything invoking `osu!` from this package gets the import wrapper.
  - The `if`/`for` block rewrites every `.desktop` file's `Exec=` line to call
    our launcher (`$out/bin/osu! %U`), so launching from the **app menu** imports
    too — not just the terminal. Notes on the bash:
    - `[ -d … ]` tests "directory exists"; `[ -e "$d" ] || continue` skips if the
      glob matched nothing.
    - `readlink -f "$d"` resolves the symlink to the real desktop file (we can't
      edit a symlink in place), then `sed -E "s|^Exec=.*|…|"` replaces the line
      and writes a fresh file. `%U` is a desktop-entry placeholder for file args.
  - Everything inside `postBuild` is *shell at build time*; `$out`, `$d`, `$real`
    are shell variables (bare `$`, no Nix escaping), while `${launcher}` is a Nix
    interpolation.
- `meta = realPkg.meta or { }` carries over upstream metadata (license,
  description) so tooling still sees it.

```nix
174     in
175     # The wrapper assumes the Linux $out/bin/osu! layout. On Darwin the package
176     # ships an .app bundle instead, so fall back to the unmodified package.
177     if !pkgs.stdenv.isLinux then
178       lib.warnIf (cfg.maps != [ ] || cfg.skins != [ ])
179         "programs.osu: automatic map/skin import is only wired up on Linux; installing osu! without it on this platform."
180         realPkg
181     else if cfg.maps == [ ] && cfg.skins == [ ] then
182       realPkg
183     else
184       wrapped;
185 }
```

- The `let` ends; this final `if`/`else` chain decides **what `mkPackage`
  actually returns**:
  1. `if !pkgs.stdenv.isLinux` → not Linux. The wrapper assumes a `bin/osu!`
     layout that only exists on Linux (macOS ships an `.app`). So we return the
     unmodified `realPkg`. **`lib.warnIf cond msg value`** prints `msg` (only if
     `cond` is true — i.e. the user *did* list content that won't be imported)
     and returns `value` unchanged. A gentle heads-up, not a failure.
  2. `else if cfg.maps == [ ] && cfg.skins == [ ]` → nothing to import, so skip
     the wrapper entirely and return `realPkg` (no needless build).
  3. `else` → the real case: return the `wrapped` package with the import
     launcher.
- `pkgs.stdenv` is the standard build environment; `.isLinux` / `.isDarwin` are
  booleans for the target platform.

That's the whole engine. Everything else just calls `mkPackage`.

📚 Learn more:
[option types — `submodule`](https://nixos.org/manual/nixos/stable/#section-option-types-submodule) ·
[`mkEnableOption`](https://noogle.dev/f/lib/options/mkEnableOption) ·
[fetchers — `fetchurl` & fixed-output derivations](https://nixos.org/manual/nixpkgs/stable/#chap-pkgs-fetchers) ·
[Nix manual — advanced attributes (`outputHash*`)](https://nix.dev/manual/nix/stable/language/advanced-attributes) ·
[`symlinkJoin` & trivial builders](https://nixos.org/manual/nixpkgs/stable/#chap-trivial-builders) ·
[`lib.escapeShellArg`](https://noogle.dev/f/lib/strings/escapeShellArg) ·
[path string-interpolation copies to the store](https://nix.dev/manual/nix/stable/language/string-interpolation)

---

## Part 7 — the two thin modules

These adapt the shared logic to each ecosystem. They're almost identical.

`modules/nixos.nix`:

```nix
{ config, lib, pkgs, ... }:
let
  osu = import ./lib.nix { inherit lib; };
  cfg = config.programs.osu;
in
{
  options.programs.osu = osu.mkOptions { inherit pkgs; };

  config = lib.mkIf cfg.enable {
    assertions = osu.mkAssertions cfg;
    environment.systemPackages = [ (osu.mkPackage { inherit pkgs cfg; }) ];
  };
}
```

Line by line:
- `{ config, lib, pkgs, ... }:` — the standard module signature (Part 5).
- `osu = import ./lib.nix { inherit lib; };` — load the helpers, passing `lib`.
- `cfg = config.programs.osu;` — a shorthand for our slice of the merged config.
  Because `config` is lazy and fully merged, this sees the user's settings.
- `options.programs.osu = osu.mkOptions { inherit pkgs; };` — **declare** the
  options by delegating to `mkOptions`.
- `config = lib.mkIf cfg.enable { … }` — only contribute config **when enabled**.
  - `assertions = osu.mkAssertions cfg;` — register the hash-presence checks.
  - `environment.systemPackages = [ (osu.mkPackage { inherit pkgs cfg; }) ];` —
    install the wrapped package **system-wide** (this is the NixOS option for
    "packages available to all users"). `inherit pkgs cfg;` passes both along.

`modules/home-manager.nix` is the same except the last line installs into the
*user* profile:

```nix
  config = lib.mkIf cfg.enable {
    assertions = osu.mkAssertions cfg;
    home.packages = [ (osu.mkPackage { inherit pkgs cfg; }) ];
  };
```

- `home.packages` is home-manager's per-user equivalent of
  `environment.systemPackages`. That single line is the only real difference,
  which is exactly why the heavy lifting lives in `lib.nix`.

> **Why split at all?** NixOS and home-manager use different option names
> (`environment.systemPackages` vs `home.packages`). The shared `lib.nix` holds
> the 95% that's identical; each module supplies the 5% that differs.

---

## Part 8 — `osu-launch.sh`

This is plain bash — the script that actually runs when you launch osu!. It's
referenced from `lib.nix` (production) and from the test. Open
`modules/osu-launch.sh`.

```bash
#!/usr/bin/env bash
set -euo pipefail
```

- The shebang. (In production it's invoked as `bash <script>`, so the shebang is
  belt-and-suspenders.)
- `set -e` exit on any error; `-u` error on use of an unset variable; `-o
  pipefail` a pipeline fails if *any* stage fails. Together: fail fast and loud.

```bash
: "${OSU_IMPORT_LIST:?OSU_IMPORT_LIST is not set}"
: "${OSU_REAL_BIN:?OSU_REAL_BIN is not set}"
```

- `:` is the no-op command (evaluates its args, does nothing). `${VAR:?msg}` is
  parameter expansion meaning "use `$VAR`, but if it's unset/empty, print `msg`
  and exit". So these two lines **assert the wrapper passed both inputs**. This
  is also what makes the script testable: the test sets these env vars to point
  at a stub binary and a fake list.

```bash
data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/osu"
state="$data_dir/.nix-imported"
mkdir -p "$data_dir"
touch "$state"
```

- `${XDG_DATA_HOME:-$HOME/.local/share}` = "use `$XDG_DATA_HOME` if set, else
  default to `$HOME/.local/share`" — the standard osu! data location.
- `state` is a file recording which store paths we've already imported.
- `mkdir -p` (create if missing, no error if present) and `touch` (ensure the
  state file exists so the read loop below doesn't choke).

```bash
to_import=()
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if ! grep -qxF -- "$f" "$state"; then
    to_import+=("$f")
    printf '%s\n' "$f" >> "$state"
  fi
done < "$OSU_IMPORT_LIST"
```

- `to_import=()` initializes an empty array.
- The `while … read` loop reads `OSU_IMPORT_LIST` **line by line**. `IFS= read
  -r f` reads one raw line into `f` (clearing `IFS` preserves leading/trailing
  spaces; `-r` disables backslash mangling).
- `[ -n "$f" ] || continue` skips blank lines.
- `grep -qxF -- "$f" "$state"` checks whether this exact path is already in the
  state file: `-q` quiet, `-x` whole-line match, `-F` fixed string (not regex),
  `--` ends options so a path starting with `-` isn't mistaken for a flag.
- If **not** already imported (`! grep …`), add it to `to_import` and append it
  to the state file. So each path is handed to osu! exactly once, ever.
- `done < "$OSU_IMPORT_LIST"` feeds the file into the loop's stdin.

```bash
exec "$OSU_REAL_BIN" ${to_import[@]+"${to_import[@]}"} "$@"
```

- `exec` replaces this process with osu! (no leftover shell).
- `${to_import[@]+"${to_import[@]}"}` is the safe way to expand a possibly-empty
  array under `set -u`. It means "if the array is set, expand all elements as
  separate quoted words; otherwise expand to nothing". Without this guard, a bare
  empty `"${to_import[@]}"` raised an "unbound variable" error under `nounset` on
  bash before **4.4** (fixed in 4.4); the `+`-expansion idiom is portable
  regardless of version.
- `"$@"` forwards the user's own arguments.
- Net behavior: osu! launches, importing any new beatmaps/skins as leading file
  arguments (osu! treats file args as imports), then proceeds to the menu. With
  nothing new, it's just a normal launch. (In osu!'s source this is
  `OsuGame.handleStartupImport()`, which runs the import as a non-blocking task
  so the game still reaches the menu; a second launch forwards its file args to
  the already-running instance over `ArchiveImportIPCChannel`.)

📚 Learn more:
[osu! wiki — file storage (Realm DB + content-addressed `files/`)](https://osu.ppy.sh/wiki/en/Client/Release_stream/Lazer/File_storage) ·
[`ppy/osu` — `OsuGame.cs` `handleStartupImport`](https://github.com/ppy/osu/blob/master/osu.Game/OsuGame.cs) ·
[BashFAQ 112 — empty arrays under `set -u`](https://mywiki.wooledge.org/BashFAQ/112)

---

## Part 9 — the unit test

`tests/launcher-test.sh` proves the logic above without needing osu! or Nix.
Open it.

```bash
here=$(cd "$(dirname "$0")" && pwd)
launcher="$here/../modules/osu-launch.sh"
```

- `$(dirname "$0")` is the directory of the test script; `cd … && pwd` turns it
  into an absolute path. `launcher` then points at the **real**
  `osu-launch.sh` — we test the actual production script, not a copy.

```bash
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
```

- `mktemp -d` makes a fresh temp directory. `trap '…' EXIT` registers cleanup to
  run when the script exits (success or failure) — no leftover temp files.

```bash
stub="$workdir/osu-stub"
arglog="$workdir/args.log"
cat > "$stub" <<EOF
#!$(command -v bash)
: > "$arglog"
for a in "\$@"; do printf '%s\n' "\$a" >> "$arglog"; done
EOF
chmod +x "$stub"
```

- We write a **stub "osu!"** that just records the arguments it was called with,
  one per line, into `arglog`. This lets us assert *what the launcher passed*.
- `<<EOF … EOF` is a heredoc (multi-line string). Inside it, `$(command -v bash)`
  is expanded **now** (by the test's shell) to the absolute path of bash — this
  is the sandbox-safe shebang fix: in the Nix build sandbox there's no
  `/usr/bin/env`, so we bake in the real bash path. `\$@` and `\$a` are escaped
  so they're written *literally* into the stub (to be expanded later, when the
  stub runs).
- `chmod +x` makes the stub executable (the launcher will `exec` it).

```bash
list="$workdir/import-list"
printf '%s\n' /nix/store/aaa-one.osz /nix/store/bbb-two.osz /nix/store/ccc-skin.osk > "$list"
```

- A fake import list with three pretend store paths.

```bash
run() {
  HOME="$workdir/home" XDG_DATA_HOME="" \
    OSU_IMPORT_LIST="$list" OSU_REAL_BIN="$stub" \
    bash "$launcher" "$@"
}
```

- `run` invokes the launcher with a clean, isolated environment:
  - `HOME` points inside the temp dir (so the state file is sandboxed).
  - `XDG_DATA_HOME=""` (empty → the launcher falls back to `$HOME/.local/share`).
  - `OSU_IMPORT_LIST`/`OSU_REAL_BIN` are the two inputs the script asserts.
  - `bash "$launcher" "$@"` runs the real script, forwarding any extra args.
- Setting `VAR=value cmd` prefixes apply only to that one command — clean and
  side-effect-free.

```bash
check() { # description expected-count [grep-pattern]
  local desc=$1 want=$2 pat=${3:-}
  local got; got=$(wc -l < "$arglog" | tr -d ' ')
  if [ "$got" = "$want" ] && { [ -z "$pat" ] || grep -qxF -- "$pat" "$arglog"; }; then
    echo "  ok   - $desc"; pass=$((pass+1))
  else
    echo "  FAIL - $desc (got $got args, wanted $want)"; …; fail=$((fail+1))
  fi
}
```

- A helper to assert "the stub received `want` arguments, and (optionally) one of
  them was `pat`". `wc -l < file` counts lines; `tr -d ' '` strips spaces from
  the count. `${3:-}` defaults the optional third arg to empty. The `grep -qxF
  --` here is the same fixed-string whole-line match (the `--` is the fix from
  the earlier bug where `--no-update` was parsed as a grep flag).

The four tests then assert the contract from Part 8:
1. First run imports all three files.
2. Second run imports nothing (dedup via the state file).
3. After appending a new path, only that one is imported.
4. A user arg (`--no-update`) is forwarded alongside a new import.

```bash
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
```

- Prints a summary and **exits with the status of `[ "$fail" -eq 0 ]`** — zero
  (success) only if nothing failed. That exit code is what the `launcher` check
  and CI rely on.

---

## Part 10 — checks and CI

You already read the `checks` in [Part 4](#part-4--flakenix-line-by-line). The
key insight worth repeating: **a "test" in Nix is just a derivation that builds
iff the test passes.** `nix flake check` builds every `checks.<system>.*`; any
non-zero exit becomes a failed build becomes a failed check. No test runner
framework needed.

`.github/workflows/ci.yml` runs that on GitHub:

```yaml
on:
  push:
    branches: [main]
  pull_request:
  workflow_dispatch:
```

- Triggers: pushes to `main`, any pull request, and a manual button
  (`workflow_dispatch`).

```yaml
concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true
```

- If you push twice quickly, the older run is cancelled — saves CI minutes.

```yaml
jobs:
  checks:
    strategy:
      fail-fast: false
      matrix:
        os: [ubuntu-latest, macos-latest]
    runs-on: ${{ matrix.os }}
```

- A **matrix** runs the job once per OS — Linux *and* macOS, so both code paths
  of `mkPackage` (the wrapper branch and the Darwin passthrough branch) get
  evaluated. `fail-fast: false` lets one finish even if the other fails.

```yaml
    env:
      NIXPKGS_ALLOW_UNFREE: "1"
```

- `osu-lazer-bin` has an unfree license. `nix flake check` only *evaluates* the
  `packages` outputs (doesn't build them), but this env var keeps that
  evaluation from tripping the license gate.

```yaml
    steps:
      - uses: actions/checkout@v4
      - uses: cachix/install-nix-action@v30
        with:
          extra_nix_config: |
            experimental-features = nix-command flakes
            accept-flake-config = true
      - name: nix flake check
        run: nix flake check -L --impure
```

- `checkout` fetches the repo; `install-nix-action` installs Nix with flakes
  enabled. `nix flake check -L --impure` runs everything: `-L` streams full
  build logs; `--impure` lets the `NIXPKGS_ALLOW_UNFREE` env var through (pure
  evaluation normally ignores the ambient environment).

---

## Part 11 — the three times

The deepest source of Nix confusion is mixing up *when* things happen. There are
three distinct moments:

| Phase | What runs | Examples in this repo |
|---|---|---|
| **Eval time** | The `.nix` code runs in the evaluator, producing derivations. No files are built. | `if`/`else` in `mkPackage`, building the `fetchurl`/`symlinkJoin` *descriptions*, reading `.drvPath` in the `module-eval` check. |
| **Build time** | Nix *realises* a derivation: runs its builder in a sandbox to produce a store path. | The `postBuild` shell in `symlinkJoin`, the `runCommand` scripts in `checks`, `fetchurl` downloading a file. |
| **Runtime** | The built artifacts execute on the user's machine, later. | `osu-launch.sh` reading the import list, importing maps, exec-ing osu!. |

Why it matters:
- The launcher's `${importList}` and `${./osu-launch.sh}` are resolved at **eval
  time** to store paths, baked into the script at **build time**, and read at
  **runtime**. Three different moments, one line of code.
- The `module-eval` check forces **eval** of the whole graph but never triggers a
  **build** (it only `echo`s `.drvPath`), which is why it needs no network and no
  real beatmap.
- `fetchurl` needs a hash because the network is only allowed at **build time**
  inside a fixed-output derivation — eval can't and won't download anything.

If you can place any given expression on this table, you understand it.

📚 Learn more: [Nix manual — the store](https://nix.dev/manual/nix/stable/store/) ·
[Nix manual — derivations](https://nix.dev/manual/nix/stable/language/derivations) ·
[import-from-derivation (when eval *does* build)](https://nix.dev/manual/nix/stable/language/import-from-derivation)

---

## Part 12 — end to end

Putting it together, here's what happens when a Linux user enables the module:

1. **They add** `imports = [ osu-flake.nixosModules.osu ];` and set
   `programs.osu.enable = true; programs.osu.maps = [ … ];`.
2. **Eval:** NixOS calls `lib.evalModules` over all modules. Our module's
   `options.programs.osu` is declared via `mkOptions`; the user's values merge
   in. Because `enable` is true, `mkIf` lets our `config` block contribute:
   - `assertions` from `mkAssertions cfg` (build fails early if a hash is
     missing).
   - `environment.systemPackages` gets `mkPackage { pkgs; cfg; }`.
3. Inside `mkPackage` (still eval): each map/skin becomes a `fetchurl`
   derivation; their store paths are written into an `importList` file
   derivation; a `launcher` script derivation is created pointing at
   `osu-launch.sh` and the real binary; a `symlinkJoin` derivation wraps it all.
   Since it's Linux with non-empty content, `mkPackage` returns `wrapped`.
4. **Build:** `nixos-rebuild` realises these derivations — downloads the
   beatmaps (verifying hashes), writes the import list, builds the symlink tree,
   and runs `postBuild` to point `bin/osu!` and the desktop entry at the
   launcher.
5. **Runtime:** the user launches osu!. The launcher reads `importList`, sees
   files not yet in `.nix-imported`, hands them to osu! as arguments (which
   imports them into the Realm DB), records them, and starts the game. Next
   launch, nothing new → normal start.

One declarative list of URLs becomes a reproducible, auto-importing osu!
install. That's the whole point.

---

## Part 13 — glossary

| Term | Meaning |
|---|---|
| **Attribute set** | `{ k = v; }` map; the basic structure of Nix data. |
| **Derivation** | A build recipe; evaluates from Nix code, realises to a store path. |
| **Fixed-output derivation** | A derivation with a declared output hash (e.g. `fetchurl`); the only kind allowed network access. |
| **Flake** | A directory with `flake.nix` exposing standard `inputs`/`outputs` and a lockfile. |
| **Module** | `{ config, lib, pkgs, ... }: { options; config; }`; merged with others by the module system. |
| **`mkOption`** | Declares one configurable option (type, default, docs). |
| **`mkIf`** | Conditionally include a config block (module-system-aware `if`). |
| **`mkEnableOption`** | Declares a boolean `enable`-style switch. |
| **Trivial builders** | `runCommand`, `writeText`, `writeShellScript`, `symlinkJoin` — quick derivation constructors. |
| **`symlinkJoin`** | Builds a package of symlinks into other packages, with a `postBuild` hook to tweak. |
| **Store path** | `/nix/store/<hash>-<name>`; an immutable, content-addressed build result. |
| **`legacyPackages`** | The full nixpkgs package set for a system (what we call `pkgs`). |
| **`inherit (x) a;`** | Sugar for `a = x.a;`. |
| **`//`** | Attribute-set merge (right wins). |
| **`or`** | Attribute fallback: `x.y or default`. |
| **`''…''`** | Indented multi-line string; `''${` escapes shell `${`. |
| **`genAttrs`** | `genAttrs keys f` → `{ key = f key; }`. |
| **Assertion** | `{ assertion = bool; message = str; }`; fails the build with a message. |

### Quick command reference

```sh
nix flake check -L        # run all checks (lints + tests + eval)
nix fmt                   # format all .nix files (uses the `formatter` output)
nix build .#osu-lazer-bin # build a package output
nix flake show            # list this flake's outputs
nix flake update          # update flake.lock to newer inputs
./tests/launcher-test.sh  # run the shell unit test directly (no Nix needed)
nix store prefetch-file --name foo.osz <url>   # get a hash for a map/skin
```

---

## Part 14 — exercises

Try these to cement the concepts (each maps to a part above):

1. **Options:** add a `programs.osu.importOnLaunch` boolean (default `true`)
   in `mkOptions`. When `false`, make `mkPackage` return `realPkg` even with
   content. *(Touches Parts 5–6.)*
2. **Submodule field:** add an optional `enabled` boolean to the content
   submodule and filter disabled entries out in `mkPackage`'s `allFiles`.
   *(Part 6.1 + `builtins.filter`.)*
3. **A new check:** add `checks.<system>.shellcheck` that runs `shellcheck` on
   `modules/osu-launch.sh` and `tests/launcher-test.sh`. *(Part 4 + `runCommand`.)*
4. **Eval vs build:** predict whether adding a bad URL with a *correct-looking*
   fake hash breaks `nix flake check` (which only evaluates `module-eval`) vs
   `nix build` of the wrapper. Verify. *(Part 11.)*
5. **Reuse:** factor the duplicated `config` block out of the two thin modules
   into a `lib.nix` helper `mkConfig { cfg; pkgs; installAttr; }`. *(Part 7.)*

When you can do all five without looking things up, you know this codebase — and
a solid slice of practical Nix.

---

## Part 15 — Further reading & references

Curated, mostly-official sources. These are the references this document was
checked against; start with **nix.dev** (the official learning portal) and reach
for the manuals when you want the exact rule.

### Nix language
- [nix.dev — Nix language tutorial](https://nix.dev/tutorials/nix-language) — the best hands-on first read.
- [Nix reference manual — Language](https://nix.dev/manual/nix/stable/language/) — syntax, [string literals/escaping](https://nix.dev/manual/nix/stable/language/string-literals), [string interpolation](https://nix.dev/manual/nix/stable/language/string-interpolation), [builtins](https://nix.dev/manual/nix/stable/language/builtins).
- [noogle.dev](https://noogle.dev) — searchable index of every `lib.*` and `builtins.*` function (great for `genAttrs`, `concatMapStringsSep`, `escapeShellArg`, …).

### Flakes
- [nix.dev — Flakes concept](https://nix.dev/concepts/flakes) — what/why.
- [Nix manual — `nix flake`](https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-flake) — outputs schema, `flake.lock` format, input pinning.
- [`nix flake check`](https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-flake-check) — what it builds vs only evaluates.
- [NixOS wiki — Flakes](https://wiki.nixos.org/wiki/Flakes) — practical recipes.

### Derivations & the store
- [Nix manual — Store](https://nix.dev/manual/nix/stable/store/) — store objects and **input- vs content-addressing** (the correction to Part 1).
- [Nix manual — Derivations](https://nix.dev/manual/nix/stable/language/derivations) and [advanced attributes](https://nix.dev/manual/nix/stable/language/advanced-attributes) — `outputHash*` / fixed-output derivations (why `fetchurl` needs a hash).
- [RFC 0062 — content-addressed paths](https://github.com/NixOS/rfcs/blob/master/rfcs/0062-content-addressed-paths.md) — the opt-in CA-derivations feature.

### Module system / NixOS options
- [nix.dev — Module system tutorial](https://nix.dev/tutorials/module-system/) — `mkIf`, the fixpoint, merging.
- [NixOS manual — Writing modules](https://nixos.org/manual/nixos/stable/#sec-writing-modules) and [Option types](https://nixos.org/manual/nixos/stable/#sec-option-types) (incl. [`submodule`](https://nixos.org/manual/nixos/stable/#section-option-types-submodule)).

### Nixpkgs builders & dependencies
- [Trivial builders](https://nixos.org/manual/nixpkgs/stable/#chap-trivial-builders) — `runCommand`, `writeText`, `writeShellScript`, `symlinkJoin`.
- [Fetchers](https://nixos.org/manual/nixpkgs/stable/#chap-pkgs-fetchers) — `fetchurl` & friends.
- [Cross-compilation — dependency categorization](https://nixos.org/manual/nixpkgs/stable/#ssec-cross-dependency-categorization) — the real `nativeBuildInputs` vs `buildInputs` rule (the correction to Part 4).
- [Working with local files (`lib.fileset`)](https://nix.dev/tutorials/working-with-local-files) — what `src` in `flake.nix` is doing.

### home-manager
- [home-manager manual](https://nix-community.github.io/home-manager/) and [options search](https://nix-community.github.io/home-manager/options.xhtml) (e.g. `home.packages`).

### osu!lazer
- [osu! wiki — File storage (lazer)](https://osu.ppy.sh/wiki/en/Client/Release_stream/Lazer/File_storage) — Realm DB, SHA-256 content-addressed `files/`, no Songs/Skins folders, `~/.local/share/osu`.
- [`ppy/osu` source](https://github.com/ppy/osu) — [`osu.Game/OsuGame.cs`](https://github.com/ppy/osu/blob/master/osu.Game/OsuGame.cs) (`handleStartupImport`) and [`osu.Desktop/OsuGameDesktop.cs`](https://github.com/ppy/osu/blob/master/osu.Desktop/OsuGameDesktop.cs) (import IPC channels).
- [`osu-lazer-bin` in nixpkgs](https://github.com/NixOS/nixpkgs/tree/nixos-26.05/pkgs/by-name/os/osu-lazer-bin) — the package this flake wraps.
