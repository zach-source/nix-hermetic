# nix-hermetic

A standalone Nix flake that other flakes import to run hermetic tests and validation.

It gives a consumer four things:

- sandboxed test derivations that fail when a test reaches the network
- thin NixOS VM test wrappers around `pkgs.testers.runNixOSTest`
- a purity linter, as a `checks` entry and as the `purity-lint` CLI
- a flake-parts module and a plain function, both of which put the results in `checks.<system>`

`examples/consumer` is a working consumer. This repo's own `checks` build that example, so `nix flake check` tests the library with the same API a downstream flake uses.

## Quickstart

### flake-parts

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
    nix-hermetic.url = "github:zach-source/nix-hermetic";
  };

  outputs = inputs@{ flake-parts, nix-hermetic, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ nix-hermetic.flakeModules.default ];
      systems = [ "x86_64-linux" "aarch64-linux" ];

      # Purity-check this flake and install the purity-lint package and app.
      hermetic.enable = true;

      perSystem = { pkgs, ... }: {
        hermetic.tests.hello = {
          nativeBuildInputs = [ pkgs.hello ];
          script = ''
            hello | grep -q "Hello, world"
          '';
        };

        hermetic.vmTests.boot = {
          nodes.machine = { pkgs, ... }: {
            environment.systemPackages = [ pkgs.hello ];
          };
          testScript = ''
            machine.wait_for_unit("multi-user.target")
            machine.succeed("hello | grep -q 'Hello, world'")
          '';
        };
      };
    };
}
```

`nix flake check` then builds `checks.<system>.purity`, `checks.<system>.hello`, and `checks.<system>.boot`.

Run the linter locally with:

```console
nix run .#purity-lint -- .
```

### Without flake-parts

```nix
outputs = { self, nixpkgs, nix-hermetic, ... }:
  let
    systems = [ "x86_64-linux" "aarch64-linux" ];
    each = nixpkgs.lib.genAttrs systems;
  in
  {
    checks = each (system:
      let
        pkgs = import nixpkgs { inherit system; };
        hermetic = nix-hermetic.lib.mkHermetic {
          inherit pkgs;
          roots = [ ./. ];
          tests.hello = {
            nativeBuildInputs = [ pkgs.hello ];
            script = ''
              hello | grep -q "Hello, world"
            '';
          };
          vmTests.boot = {
            nodes.machine = { };
            testScript = ''
              machine.succeed("true")
            '';
          };
        };
      in
      hermetic.checks
    );
  };
```

The individual helpers are also exported, for flakes that want to place the derivations themselves:

```nix
checks.${system} = {
  unit = nix-hermetic.lib.mkHermeticTest {
    inherit pkgs;
    name = "unit";
    script = "true";
  };
  boot = nix-hermetic.lib.mkVmTest {
    inherit pkgs;
    name = "boot";
    nodes.machine = { };
    testScript = "machine.succeed(\"true\")";
  };
  purity = nix-hermetic.lib.mkPurityCheck {
    inherit pkgs;
    roots = [ ./. ];
  };
};
```

See `examples/consumer/flake.nix` for a flake that uses the module against this repository via a path input.

## API

### `lib.mkHermetic { pkgs, roots ? [], exclude ? [], tests ? {}, vmTests ? {} }`

One call that returns:

| Attribute | Contents |
| --- | --- |
| `checks` | `purity` when `roots` is non-empty, plus one check per `tests` and `vmTests` entry |
| `packages.purity-lint` | The linter package |
| `apps.purity-lint` | A flake app whose program is `purity-lint` |

`tests.<name>` and `vmTests.<name>` use the attribute name as the check name and as the derivation name. `purity` is reserved for the linter check. A name cannot be both a test and a VM test.

`exclude` is a list of path prefixes, relative to each root, that the purity check skips.

### `lib.mkHermeticTest { pkgs, name, src ? null, nativeBuildInputs ? [], buildInputs ? [], script }`

Builds a normal (not fixed-output) derivation and runs `script` inside the Nix sandbox.

- The sandbox network namespace is closed. A fixed-output derivation is not used, because those are allowed to talk to the network.
- `curl`, `wget`, and other downloaders on `PATH` are replaced with wrappers that exit 77 and print `nix-hermetic: <tool> tried to use the network.` Calling the real store path of a downloader still fails; the sandbox rejects the socket.
- `NIX_HERMETIC` is set to `1`.
- When `src` is set, it is unpacked and the script runs in that tree. When it is null, the script runs in an empty temporary directory.
- The derivation succeeds only when the script exits 0. It writes `$out/result` containing `ok`.
- `preferLocalBuild` and `allowSubstitutes = false` are set so a cache cannot skip the test.

### `lib.mkVmTest { pkgs, name, nodes, testScript, defaults ? {}, timeout ? 1800, requireKvm ? false }`

A thin wrapper around `pkgs.testers.runNixOSTest`.

- `nodes` and `testScript` are passed through. `testScript` is the Python script from the NixOS test driver (`machine.succeed`, `machine.wait_for_unit`, ...).
- Every node imports `lib/vm-defaults.nix`: documentation, man pages, command-not-found, and fontconfig are turned off with `mkDefault`, and the guest gets 1536 MB of RAM and 2 cores. `defaults` is imported after that, so the caller can override any of it. Node modules can override it too.
- `timeout` sets both `globalTimeout` and `meta.timeout`, in seconds.
- QEMU is started with `accel=kvm:tcg`. When `/dev/kvm` is visible inside the sandbox, the test uses KVM. Otherwise it emulates.
- `requireKvm` defaults to false, so `nix flake check` still runs on a machine with no KVM device. Set it to true to require the `kvm` system feature and to pass `qemu.forceAccel`, which fails the test instead of emulating.

CI on GitHub-hosted Linux runners turns KVM on before Nix starts. See [Continuous integration](#continuous-integration).

### `lib.mkPurityCheck { pkgs, roots, exclude ? [], name ? "purity" }`

A derivation that runs `purity-lint` on `roots` and fails the build when the linter reports anything. The same flags and exit behavior as the CLI.

### `purity-lint` CLI

```console
purity-lint [--exclude PREFIX]... PATH [PATH...]
```

Exit 0 when every file is clean, 1 when there is at least one finding, 2 when a path does not exist.

Each finding is two lines:

```text
path/to/file.nix:12: fetch-unpinned: builtins.fetchTarball is called without a content hash or a 40-character rev.
  fix: Add sha256, hash, or narHash ...
```

The scanner is line-oriented. It understands Nix comments, strings, and `${...}` / `''${...}` interpolation well enough to avoid flagging mentions that are commented out. It does not evaluate Nix.

### Flake module

Import `nix-hermetic.flakeModules.default` (also exported as `flakeModule`).

Top-level options:

| Option | Default | Meaning |
| --- | --- | --- |
| `hermetic.enable` | `false` | Add `checks.<system>.purity` for the flake root, and export `packages.purity-lint` and `apps.purity-lint` |
| `hermetic.roots` | the flake root | Directories to scan when `enable` is true |
| `hermetic.exclude` | `[]` | Prefixes, relative to each root, to skip |

Per-system options:

| Option | Meaning |
| --- | --- |
| `hermetic.tests.<name>.{script, src, nativeBuildInputs, buildInputs, name}` | Passed to `mkHermeticTest`. `script` is required |
| `hermetic.vmTests.<name>.{nodes, testScript, defaults, timeout, requireKvm, name}` | Passed to `mkVmTest`. `nodes` and `testScript` are required |

Tests are added to `checks` even when `hermetic.enable` is false. `enable` only turns on the purity check and the linter package.

## Impurity rules

| Rule | Flags | Fix |
| --- | --- | --- |
| `unlocked-input` | A `url = "..."` in `flake.nix` with no `flake.lock`, or no matching lock node. `path:` inputs are local and are not flagged | Run `nix flake lock` and commit `flake.lock` |
| `unpinned-input` | A non-path lock node missing `narHash`, or a git/github/gitlab/sourcehut node whose `rev` is not 40 hex characters | Re-lock the input so the node has `narHash` and a full rev. A branch name in the URL is fine once the lock pins the revision |
| `fetch-unpinned` | `builtins.fetchurl`, `fetchTarball`, `fetchGit`, `fetchTree`, `fetchzip`, and the same names without the `builtins.` prefix, when the call is a string, attrset, or parenthesized attrset and shows neither a hash (`sha256`, `sha512`, `hash`, `narHash`) nor a 40-character `rev` | Pin the fetch. `rev = "main"` is not a pin. `rev = someVariable` is left alone |
| `current-system` | `builtins.currentSystem` | Take `system` from the flake's `perSystem` or outputs arguments |
| `get-env` | `builtins.getEnv` | Pass the value in as an argument. `getEnv` only works with `--impure` |
| `impure-builtin` | `builtins.currentTime`, `builtins.getFlake`, `builtins.nixPath`, and the `--impure` flag | Remove them. Pure evaluation cannot read the clock, `NIX_PATH`, or an unlocked flake |
| `host-path` | Absolute paths under `/home`, `/Users`, `/etc`, and `/nix/var`, including Nix path literals and strings. A URL that merely contains those segments (for example `https://example.com/etc/passwd`) is not flagged, and neither is `environment.etc` | Use a flake-relative path, a store path, or a NixOS option |
| `channel-lookup` | `<nixpkgs>`, `<nixpkgs/...>`, and any other `<identifier>` path lookup | Import a flake input, or take `pkgs` as an argument |

`fixtures/impure` contains one example of each rule. `fixtures/pure` is the same patterns commented out, plus pinned fetchers and a locked input. The `purity-lint` check runs the linter on both.

## Continuous integration

`.github/workflows/ci.yml` runs `nix flake check` on `ubuntu-24.04` (x86_64) and `ubuntu-24.04-arm` (aarch64).

- `cachix/install-nix-action` is called with `enable_kvm: true`, which makes `/dev/kvm` world-accessible before the Nix daemon starts. The Nix config advertises the `kvm` system feature so the sandbox bind-mounts the device. VM tests then use KVM when the runner has it.
- Cachix uses the `nix-hermetic` cache and the `CACHIX_AUTH_TOKEN` secret. When the secret is empty, the workflow prints `CACHIX_AUTH_TOKEN is not set; skipping Cachix push.` and continues with `cache.nixos.org` only. When the secret is set, it runs `cachix authtoken`, `cachix use nix-hermetic`, and `cachix watch-exec` so new store paths are pushed.

Create a public cache named `nix-hermetic` on cachix.org and store a write token in the `CACHIX_AUTH_TOKEN` repository secret to turn pushes on.

## Development

```console
nix flake check
nix run .#purity-lint -- .
nix flake check ./examples/consumer
```

The sandbox stays on. Builds do not use the network. Nix itself may still download substitutes while it is resolving the dependency closure.
