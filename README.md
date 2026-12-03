# nix-hermetic

Sandboxed test derivations for Nix flakes. Each test is its own build, filtered to the files it names, so an unrelated edit does not change its hash. A hit comes from the local store or a binary cache, including CI.

Supported tests: a generic script, pytest, Node's built-in runner, Go, Rust, in-sandbox integration (start a service, then run the check), headless Chromium through Playwright's nixpkgs browsers, and NixOS VM tests.

## Quickstart

```nix
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  inputs.nix-hermetic.url = "github:zach-source/nix-hermetic";
  inputs.flake-parts.url = "github:hercules-ci/flake-parts";
  inputs.flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";

  outputs = inputs: inputs.flake-parts.lib.mkFlake { inherit inputs; } {
    imports = [ inputs.nix-hermetic.flakeModule ];
    systems = [ "x86_64-linux" "aarch64-linux" ];
    perSystem = { ... }: {
      hermetic.src = ./.;
      hermetic.tests.hello = {
        type = "script";
        files = [ "hello.sh" ];
        command = "bash hello.sh";
      };
    };
  };
}
```

`nix flake check` builds every test (and, by default, each test's SBOM). One test, a tag, or an SBOM:

```bash
nix build .#checks.x86_64-linux.hello
nix run .#hermetic -- run hello
nix run .#hermetic -- run --tag unit
nix run .#hermetic -- list
nix run .#hermetic -- sbom hello
nix run .#hermetic -- sbom --aggregate
```

Tags and groups are the same list. Runners add a few tags of their own (`unit`, `e2e`, `python`, …). Tags you set are added to those.

Without flake-parts:

```nix
outputs = { self, nixpkgs, nix-hermetic }:
  let
    systems = [ "x86_64-linux" "aarch64-linux" ];
  in {
    checks = nixpkgs.lib.genAttrs systems (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        hermetic = nix-hermetic.lib.mkHermetic { inherit pkgs; };
      in
      (hermetic.mkChecks {
        src = ./.;
        tests.hello = {
          type = "script";
          files = [ "hello.sh" ];
          command = "bash hello.sh";
        };
        sbom = {
          enable = true;
          flakeLock = ./flake.lock;
        };
      }).checks
    );
  };
```

`examples/` is a consumer flake wired the first way. This repo's own `nix flake check` runs those same tests.

Builds need `sandbox = true` (the default on NixOS, and what CI sets). The harness opens a socket to a public address before the test and fails the build if that connect succeeds.

## API

`nix-hermetic.lib.mkHermetic { pkgs }` returns the functions below. The flake-parts module calls the same code: `hermetic.tests.<name>.type` picks the function, and the other fields are its arguments. `src` falls back to `hermetic.src`.

`files` is a list of paths relative to `src`. Those paths, and nothing else, are copied with `lib.fileset`. `files = null` keeps the whole tree, which reruns on every edit under `src`.

### `mkTest` / `type = "script"`

The core helper. `mkScriptTest` is `mkTest` with the same arguments.

| Argument | Meaning |
| --- | --- |
| `name` | Store name and JUnit test name. `[A-Za-z0-9][A-Za-z0-9._-]*`. |
| `src` | Project root. |
| `files` | Paths under `src` that enter the hash. |
| `command` | Shell run from that filtered tree. |
| `runtimeInputs` | Packages put on `PATH`. |
| `env` | Exported variables. Strings, paths, or packages. |
| `timeoutSec` | Wall clock limit. Default 300. |

On success, `$out` contains `result` (`passed`), `log.txt`, and `junit.xml`. If the command already wrote `$TMPDIR/junit.xml` (pytest and `node --test` do), that file is kept. On failure the build is non-zero and the log is printed; Nix does not register `$out`.

### `mkPytest` / `type = "pytest"`

Adds `pytest` to `python` (`pkgs.python3` by default). `pythonPackages` is `ps: [ ps.requests ]`. `directory` is where pytest runs (default `.`). `pytestArgs` is appended after `-q`.

### `mkNodeTest` / `type = "node"`

`node --test` with the JUnit reporter. `testArgs` is the file list. `nodejs` defaults to `pkgs.nodejs`.

### `mkGoTest` / `type = "go"`

`go test -count=1` with `GOPROXY=off`, `GOSUMDB=off`, and `CGO_ENABLED=0`. The module's dependencies have to already be in the filtered source (vendor or a module with no third-party requirements). `directory` is the folder with `go.mod`.

### `mkRustTest` / `type = "rust"`

`cargo test --offline --locked`. Commit `Cargo.lock`. Crates must be vendored or absent; the sandbox cannot reach crates.io. `directory` holds `Cargo.toml`.

### `mkIntegrationTest` / `type = "integration"`

Starts `services` in the same sandbox, waits until each `ready` command succeeds, runs `command`, then tears the processes down.

```nix
services = [{
  name = "web";
  command = "${pkgs.python3}/bin/python3 -m http.server 8765 --directory site";
  ready = "${pkgs.curl}/bin/curl -sf -o /dev/null http://127.0.0.1:8765/";
  timeoutSec = 30; # optional
}];
```

`curl` is on `PATH`. This is the in-sandbox end-to-end shape: the service and the client share a network namespace that cannot route off the machine.

### `mkPlaywrightTest` / `type = "playwright"`

Headless Chromium from `pkgs.playwright-driver.browsers` (Chromium and the headless shell only; Firefox and WebKit are left out). `PLAYWRIGHT_BROWSERS_PATH` points at that store path and downloads are skipped. Fontconfig is pointed at DejaVu from nixpkgs. The runner links `playwright-core` into `node_modules` because Node's ESM loader ignores `NODE_PATH`.

Import `playwright-core` and launch with `--no-sandbox`. Chromium's own sandbox wants user namespaces, which do not nest inside the Nix sandbox. The Nix sandbox is the isolation boundary. See `examples/playwright/test.mjs`.

### `mkNixOSTest` / `type = "nixos"`

`pkgs.testers.runNixOSTest` with small defaults: documentation off, 768 MB RAM, 2 cores, 2 GB disk, graphics off, KVM required. Override with `defaults`, `nodeDefaults`, `extra` (any other test-module settings), or `enableKvm = false` to allow TCG. `nodes`, `containers`, and `testScript` are the usual NixOS test fields.

The VM closure is the hash. `files` does not apply: a NixOS module is not a filtered source tree. The check output adds `junit.xml` and keeps the driver result under `nixos/`. `passthru.nixosTest` is the raw test derivation.

### `mkE2ETest` / `type = "e2e"`

`nodes` or `containers` selects `mkNixOSTest`. Otherwise it runs `mkIntegrationTest`.

### `mkChecks`

```nix
hermetic.mkChecks { src = ./.; tests = { /* specs */ }; }
# => { checks = { <name> = derivation; }; manifest = { tests = { ... }; }; }
```

The manifest is also `packages.<system>.hermetic-manifest` when you use the flake-parts module. `hermetic run` reads it.

## Only rerun when something changed

`scripts/prove-rerun.sh` builds `checks.<system>.rerun-needed`, appends a line to `examples/rerun/unrelated.txt`, and checks that the out path is unchanged and that `--dry-run` plans zero builds. It then appends a line to `examples/rerun/needed.txt`, which the test lists in `files`, and checks that the out path moves. The script restores both files on the way out.

`checks.<system>.rerun-fileset-proof` is the eval-time half: the filtered source contains `needed.txt` and `check.sh` and does not contain `unrelated.txt`.

What actually has to change for a rebuild:

- A file named in `files`, or anything under a directory you named.
- The test's `command`, `env`, or `runtimeInputs`.
- A nixpkgs input those packages come from. Bumping the flake lock reruns tests whose toolchain changed.
- For a NixOS test, the evaluated machine config, which is much wider than a file list.

What does not:

- A file outside `files`, including this README.
- A cache hit. The derivation is input-addressed, so a matching store path or binary cache is the result. Nothing inside the test runs again.

Limits:

- `files = null`, or a directory that is broader than the test, defeats the filter.
- The prove script has to run `nix` on the host. It is not itself a sandboxed derivation.
- `--rebuild` ignores the cache on purpose.
- Fixed-output dependencies (the pinned Playwright browser archives, for example) may use the network while they are fetched. The test derivation is not fixed-output and is refused if it can open a public socket.
- Go and Rust tests cannot fetch dependencies at test time. Vendor them, or depend only on the standard library.
- The purity linter is a text scan, not a Nix parser. `''` strings can confuse the brace matcher around `fetch*`.

## SBOMs

Each test can get a separate SBOM derivation that describes what it ran against. The flake-parts module turns this on by default (`hermetic.sbom.enable = true`). Turn it off with `hermetic.sbom.enable = false`. For `lib.mkHermetic` / `mkChecks`, pass `sbom.enable = true` yourself.

What goes into the SBOM:

- Runtime/build closure of what the test actually used (`exportReferencesGraph` on the test output, filtered source, sandbox toolchain, and declared `runtimeInputs`): store path, nar hash, name/version (from derivation meta when known, otherwise parsed from the store path), license when meta is available, and reference edges.
- For NixOS VM / e2e guest tests, each node's `system.build.toplevel` (and the test driver) is an extra graph root, so the guest system closure is covered even though the `vm-test-run-*` output itself has empty references.
- Filtered source files the test saw, each with a SHA-256 content hash.
- Locked flake inputs from `hermetic.sbom.flakeLock` (nixpkgs rev, narHash, …).
- The test result (`passed`) and a SHA-256 of `junit.xml`, so the document says which exact dependencies a passing run validated.

Formats: CycloneDX 1.6 JSON (`bom.cdx.json`) always; SPDX 2.3 JSON (`bom.spdx.json`) when `hermetic.sbom.spdx = true` (the default). Generation uses Nix's `exportReferencesGraph` inside the sandbox plus a bombon-style eval-time package catalog for licenses/versions, then a small Python writer. No network. Catalog metadata never invents components outside the closure graph.

### Rerun trade-off

SBOMs are **not** folded into the test derivation. Each SBOM is `packages.sbom-<name>` / a validated `checks.sbom-<name>` that *depends on* the test output. Running a test does not require building its SBOM, and enabling SBOMs does not change existing test hashes. The cost is a second derivation per test (and a schema-validation check) when you ask for SBOMs or run `nix flake check` with them enabled.

### Outputs

| Attribute | Meaning |
| --- | --- |
| `packages.sbom-<name>` | SBOM directory for one test |
| `checks.sbom-<name>` | Builds that SBOM and validates it against vendored CycloneDX/SPDX schemas |
| `packages.hermetic-sboms` | Aggregate tree: `tests/<name>/…`, `index.json`, combined `bom.cdx.json` |

```bash
nix build .#sbom-script-hello
cat result/bom.cdx.json
nix build .#hermetic-sboms
nix run .#hermetic -- sbom --tag e2e
```

Set `hermetic.sbom.flakeLock = ./flake.lock;` so input pins show up. Schema files live under `lib/sbom/schemas/` and are checked with `check-jsonschema` offline.

## Purity linter

`nix run .#purity-lint -- .` or `nix run .#hermetic -- lint .`

It scans `*.nix` and `flake.lock` and reports `file:line`, a rule id, and a suggestion. Exit status is 1 when it finds anything.

| Rule | What it flags |
| --- | --- |
| `unlocked-input` | A `flake.nix` input URL that is not a `path:`/`file:` input and is not pinned by `flake.lock` (`locked.narHash`, and for git, github, gitlab, and sourcehut a `locked.rev` of 40 hex characters). Lock nodes missing `narHash`, missing that rev, or carrying a shorter or non-hex rev are flagged too. |
| `fetch-unhashed` | `builtins.fetchurl`, `fetchTarball`, and `fetchzip` (with or without the `builtins.` prefix) without `sha256` or `hash`. `fetchGit` and `fetchTree` without `rev` or a hash. |
| `current-system` | `builtins.currentSystem`. |
| `get-env` | `builtins.getEnv`. |
| `impure-builtin` | `builtins.currentTime`, `builtins.getFlake`, `builtins.nixPath`, and `--impure`. |
| `nix-path` | `<nixpkgs>` and `<nixpkgs/...>` lookups. |
| `host-path` | Absolute `/home`, `/Users`, `/etc`, and `/nix/var` paths. |

`checks.purity-self` lints this repo except `purity/fixtures/impure`, which is supposed to trip every rule. `checks.purity-fixtures` requires a clean fixture to pass and the impure fixture to mention each rule. Relative `path:` and `file:` inputs are treated as locked because Nix hashes that tree at evaluation. An absolute `path:/…` URL is still a host path.

## CI

`.github/workflows/ci.yml` builds checks on `ubuntu-latest` and `ubuntu-24.04-arm`. Both jobs turn the sandbox on and ask `cachix/install-nix-action` for KVM (`enable_kvm: true`, `system-features` includes `kvm`). The x86 job requires `/dev/kvm`. The ARM job builds every check when `/dev/kvm` is usable; when it is not, NixOS VM checks are skipped (they need the `kvm` system feature) while the flake is still evaluated and the other checks build.

### Binary cache (warm CI)

Warm runs use a real Nix binary cache instead of packing the whole store into a GitHub Actions tarball:

1. **[Hestia](https://github.com/Mic92/hestia)** — free, no account, no secret. CI pins the action to commit `dfed9ced335d28978ba74e513939a10db1f71025` (`v3.1.0`) and installs a release binary whose SHA-256 is checked in `scripts/fetch-hestia.sh` before the action runs. It stores build results in the GitHub Actions cache and exposes them to Nix as a local substituter. `upstream-cache-filter` is on so paths already signed by `cache.nixos.org` are not re-uploaded. A daily `hestia-gc.yml` workflow keeps the repo inside GitHub’s ~10 GB cache quota.
2. **`nix-fast-build --skip-cached`** (`scripts/ci-checks.sh`) — evaluates checks with `nix-eval-jobs --check-cache-status` and only builds attributes whose outputs are missing from every configured substituter. Skipping a cached check avoids downloading its output.
3. **`cache.nixos.org`** stays as the upstream substituter.
4. **Optional Cachix** — when `CACHIX_AUTH_TOKEN` is set, `cachix/cachix-action` also pushes/pulls. Create a free public cache at [cachix.org](https://www.cachix.org) (name `nix-hermetic`, or set repository variable `CACHIX_CACHE_NAME`), then add a write token as the `CACHIX_AUTH_TOKEN` repository secret. Without that secret, CI still warms via hestia alone; Cachix is useful if you want the same cache on developer machines outside Actions.

The SBOM step still realises `.#hermetic-sboms` so the workflow can upload the tree as an artifact. On a warm run those paths come from hestia (or Cachix) instead of a rebuild; schema validation remains part of each `checks.sbom-*` derivation.

## Examples

| Check | Kind |
| --- | --- |
| `script-hello` | shell |
| `pytest-math` | pytest |
| `node-math` | `node --test` |
| `go-add` | `go test`, standard library only |
| `rust-add` | `cargo test --offline` |
| `integration-http` | Python `http.server` plus curl, inside the sandbox |
| `playwright-title` | headless Chromium, local page, title assertion |
| `e2e-nginx` | NixOS VM, nginx returns `nixos-ok` |
| `rerun-needed` | script whose `files` omit `unrelated.txt` |

From a checkout of this repo, `cd examples && nix flake check` evaluates the consumer flake (`path:..` plus `follows`) and builds the same checks. Run it from that directory so Nix treats the repo as a git flake. `nix flake check path:examples` copies only `examples/` into the store, and `path:..` then points outside that copy.
