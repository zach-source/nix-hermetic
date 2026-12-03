"""Flag Nix expressions that make a build depend on the machine it was evaluated on."""

import argparse
import json
import re
import sys
from pathlib import Path

SUGGESTIONS = {
    "unlocked-input": "Commit flake.lock so this input has locked.narHash and, for git, github, gitlab, and sourcehut, a locked.rev of 40 hex characters. Following an already locked input is also a pin.",
    "fetch-unhashed": 'Add sha256 or hash (fetchurl, fetchTarball, fetchzip) or rev (fetchGit, fetchTree). Example: fetchTarball { url = "..."; sha256 = "..."; }.',
    "current-system": "Pass system in from the flake (perSystem, or an explicit system argument) instead of builtins.currentSystem.",
    "get-env": "Pass the value in as a Nix function argument. Sandboxed builds cannot read the host environment.",
    "impure-builtin": "Drop builtins.currentTime, builtins.getFlake, builtins.nixPath, and --impure. Pure evaluation cannot read the clock, NIX_PATH, or an unlocked flake.",
    "nix-path": "Use a flake input (inputs.nixpkgs) instead of a <nixpkgs> NIX_PATH lookup.",
    "host-path": "Replace the host path with a nixpkgs package path or a path relative to the flake. Do not embed /home, /Users, /etc, or /nix/var.",
}

FETCH_NEEDS_REV = {"fetchGit", "fetchTree"}
FETCH_NEEDS_HASH = {"fetchurl", "fetchTarball", "fetchzip"}
GIT_TYPES = {"github", "git", "gitlab", "sourcehut"}

FETCH_RE = re.compile(
    r"(?<![\w])(?P<full>(?:builtins\.)?(?P<name>fetchurl|fetchTarball|fetchGit|fetchTree|fetchzip))\b"
)
URL_RE = re.compile(
    r'''(?m)^[ \t]*(?:inputs\.)?(?P<name>[A-Za-z_][\w-]*)\.url[ \t]*=[ \t]*"(?P<url>[^"]+)"'''
)
NIX_PATH_RE = re.compile(r"<nixpkgs(?:/[^>\n]*)?>")
CURRENT_SYSTEM_RE = re.compile(r"\bbuiltins\.currentSystem\b")
GET_ENV_RE = re.compile(r"\bbuiltins\.getEnv\b")
IMPURE_BUILTIN_RE = re.compile(r"\bbuiltins\.(?:currentTime|getFlake|nixPath)\b")
IMPURE_FLAG_RE = re.compile(r"(?<![\w-])--impure\b")
HOST_PATH_RE = re.compile(r"(?<![A-Za-z0-9_])(?P<path>/(?:home|Users|etc|nix/var)(?:/|$))")
REV40_RE = re.compile(r"^[0-9a-fA-F]{40}$")

SKIP_DIRS = {".git", "result", "node_modules"}


class Finding:
    def __init__(self, path, line, rule, message):
        self.path = path
        self.line = line
        self.rule = rule
        self.message = message

    def format(self, root):
        try:
            shown = self.path.relative_to(root)
        except ValueError:
            shown = self.path
        suggestion = SUGGESTIONS[self.rule]
        return f"{shown}:{self.line}: {self.rule}: {self.message}\n  suggestion: {suggestion}"


def line_of(text, index):
    return text.count("\n", 0, index) + 1


def read_balanced(text, start, open_ch, close_ch):
    depth = 0
    in_str = None
    i = start
    while i < len(text):
        ch = text[i]
        if in_str:
            if ch == "\\":
                i += 2
                continue
            if ch == in_str:
                in_str = None
            i += 1
            continue
        if ch in ("'", '"'):
            in_str = ch
            i += 1
            continue
        if ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return len(text) - 1


def read_string(text, start):
    quote = text[start]
    i = start + 1
    while i < len(text):
        if text[i] == "\\":
            i += 2
            continue
        if text[i] == quote:
            return i
        i += 1
    return len(text) - 1


def extract_arg(text, end):
    i = end
    while i < len(text) and text[i].isspace():
        i += 1
    if i >= len(text):
        return ""
    if text[i] == "(":
        j = read_balanced(text, i, "(", ")")
        return text[i + 1 : j]
    if text[i] == "{":
        j = read_balanced(text, i, "{", "}")
        return text[i : j + 1]
    if text[i] in ("'", '"'):
        j = read_string(text, i)
        return text[i : j + 1]
    return text[i : i + 120]


def has_attr(arg, name):
    return re.search(rf"\b{name}\s*=", arg) is not None


def scan_fetches(path, text, findings):
    for match in FETCH_RE.finditer(text):
        name = match.group("name")
        arg = extract_arg(text, match.end())
        needs_rev = name in FETCH_NEEDS_REV
        hashed = has_attr(arg, "sha256") or has_attr(arg, "hash") or has_attr(arg, "narHash")
        has_rev = has_attr(arg, "rev")
        ok = (has_rev or hashed) if needs_rev else hashed
        if ok:
            continue
        kind = "rev or narHash" if needs_rev else "sha256 or hash"
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "fetch-unhashed",
                f"{match.group('full')} is missing {kind}",
            )
        )


def scan_simple(path, text, findings):
    for match in CURRENT_SYSTEM_RE.finditer(text):
        findings.append(
            Finding(path, line_of(text, match.start()), "current-system", "builtins.currentSystem reads the host")
        )
    for match in GET_ENV_RE.finditer(text):
        findings.append(
            Finding(path, line_of(text, match.start()), "get-env", "builtins.getEnv reads the host environment")
        )
    for match in IMPURE_BUILTIN_RE.finditer(text):
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "impure-builtin",
                f"{match.group(0)} is only available in impure evaluation",
            )
        )
    for match in IMPURE_FLAG_RE.finditer(text):
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "impure-builtin",
                "--impure disables pure evaluation",
            )
        )
    for match in NIX_PATH_RE.finditer(text):
        findings.append(
            Finding(path, line_of(text, match.start()), "nix-path", f"{match.group(0)} looks up NIX_PATH")
        )
    for match in HOST_PATH_RE.finditer(text):
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "host-path",
                f"absolute host path '{match.group('path')}'",
            )
        )


def load_lock(path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return exc


def is_relative_path_url(url):
    for prefix in ("path:", "file:", "git+file:"):
        if url.startswith(prefix):
            return not url[len(prefix) :].startswith("/")
    return False


def lock_problems(locked):
    """Reasons a lock node is not a content pin.

    Every locked node needs narHash. git, github, gitlab, and sourcehut
    nodes also need a rev of 40 hex characters.
    """
    problems = []
    if "narHash" not in locked:
        problems.append("missing narHash")
    if locked.get("type") in GIT_TYPES:
        rev = locked.get("rev")
        if not isinstance(rev, str):
            problems.append("missing rev")
        elif REV40_RE.fullmatch(rev) is None:
            problems.append("rev is not 40 hex characters")
    return problems


def input_locked(lock, name):
    nodes = lock.get("nodes") or {}
    root_inputs = (nodes.get("root") or {}).get("inputs") or {}
    if name not in root_inputs:
        return False
    node_key = root_inputs[name]
    if not isinstance(node_key, str):
        return False
    locked = (nodes.get(node_key) or {}).get("locked")
    if not isinstance(locked, dict) or lock_problems(locked):
        return False
    return True


def scan_flake_nix(path, text, findings):
    lock_path = path.parent / "flake.lock"
    lock = load_lock(lock_path) if lock_path.is_file() else None
    if isinstance(lock, Exception):
        findings.append(Finding(path, 1, "unlocked-input", f"flake.lock is not valid JSON ({lock})"))
        lock = None
    for match in URL_RE.finditer(text):
        name = match.group("name")
        url = match.group("url")
        if is_relative_path_url(url):
            continue
        if lock is not None and input_locked(lock, name):
            continue
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "unlocked-input",
                f"input '{name}' url {url} is not locked",
            )
        )


def scan_flake_lock(path, findings):
    loaded = load_lock(path)
    if isinstance(loaded, Exception):
        findings.append(Finding(path, 1, "unlocked-input", f"flake.lock is not valid JSON ({loaded})"))
        return
    for name, node in (loaded.get("nodes") or {}).items():
        if name == "root" or not isinstance(node, dict):
            continue
        original = node.get("original") or {}
        if "follows" in original and "locked" not in node:
            continue
        locked = node.get("locked")
        if not isinstance(locked, dict):
            findings.append(Finding(path, 1, "unlocked-input", f"lock node '{name}' has no locked revision"))
            continue
        # Relative path inputs are hashed from the tree at evaluation. An
        # absolute path is a host dependency and is reported by the host-path rule.
        if locked.get("type") in ("path", "file"):
            continue
        problems = lock_problems(locked)
        if problems:
            findings.append(
                Finding(
                    path,
                    1,
                    "unlocked-input",
                    f"lock node '{name}': {'; '.join(problems)}",
                )
            )


def should_skip(path, root, excludes):
    rel = path.relative_to(root).as_posix()
    return any(rel == item or rel.startswith(item.rstrip("/") + "/") for item in excludes)


def iter_files(root):
    if root.is_file():
        yield root
        return
    for path in root.rglob("*"):
        if not path.is_file():
            continue
        if any(part in SKIP_DIRS or part.startswith("result") for part in path.relative_to(root).parts):
            continue
        yield path


def scan(root, excludes):
    findings = []
    for path in iter_files(root):
        if should_skip(path, root if root.is_dir() else root.parent, excludes):
            continue
        name = path.name
        if name != "flake.lock" and path.suffix != ".nix":
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        if name == "flake.lock":
            scan_flake_lock(path, findings)
            for match in HOST_PATH_RE.finditer(text):
                findings.append(
                    Finding(
                        path,
                        line_of(text, match.start()),
                        "host-path",
                        f"absolute host path '{match.group('path')}'",
                    )
                )
        else:
            scan_simple(path, text, findings)
            scan_fetches(path, text, findings)
            if name == "flake.nix":
                scan_flake_nix(path, text, findings)
    findings.sort(key=lambda item: (str(item.path), item.line, item.rule))
    return findings


def main(argv):
    parser = argparse.ArgumentParser(prog="nix-hermetic-lint")
    parser.add_argument("path", nargs="?", default=".", help="file or directory to scan")
    parser.add_argument(
        "--exclude",
        action="append",
        default=[],
        help="relative path to skip (repeatable)",
    )
    args = parser.parse_args(argv)
    root = Path(args.path).resolve()
    if not root.exists():
        sys.stderr.write(f"nix-hermetic-lint: {root} does not exist\n")
        return 2
    findings = scan(root, args.exclude)
    display_root = root if root.is_dir() else root.parent
    for finding in findings:
        sys.stdout.write(finding.format(display_root) + "\n")
    if findings:
        sys.stderr.write(f"nix-hermetic-lint: {len(findings)} finding(s)\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
