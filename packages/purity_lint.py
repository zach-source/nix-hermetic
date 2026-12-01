#!/usr/bin/env python3
"""Line-oriented purity linter for Nix flakes.

Prints one finding per impurity. Each finding names the file, the line,
a rule id, and a concrete fix. Exits 0 when the tree is clean, 1 when it
is not, and 2 when the invocation itself is wrong.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

RULES = {
    "unpinned-input": (
        "This flake input is not pinned to a content hash and a git revision.",
        "Run `nix flake lock` and commit flake.lock. A github/gitlab/sourcehut/git "
        "node needs both narHash and a 40-character rev.",
    ),
    "unlocked-input": (
        "This flake input has no lock entry.",
        "Run `nix flake lock` and commit the flake.lock next to flake.nix. "
        "An input that is missing from the lock file is unlocked.",
    ),
    "fetch-unpinned": (
        "This fetcher call has no content hash and no 40-character rev.",
        "Add sha256, hash, or narHash (fetchurl, fetchTarball, fetchTree), "
        "or a 40-character rev (fetchGit). "
        'Example: builtins.fetchTarball { url = "..."; sha256 = "..."; }',
    ),
    "current-system": (
        "builtins.currentSystem depends on the machine running the evaluation.",
        "Take system from the flake outputs arguments "
        "(outputs = { self, nixpkgs, ... } @ inputs: let system = ... in) "
        "instead of calling builtins.currentSystem.",
    ),
    "get-env": (
        "builtins.getEnv reads the process environment and only works with --impure.",
        "Pass the value in as a function argument or a flake input.",
    ),
    "impure-builtin": (
        "This only works in impure evaluation.",
        "Drop builtins.currentTime, builtins.getFlake, builtins.nixPath, and --impure. "
        "Pure flakes cannot read the clock, NIX_PATH, or an unlocked flake.",
    ),
    "host-path": (
        "This absolute host path is not available on other machines.",
        "Use a path relative to the flake, a Nix store path, or a NixOS option. "
        "Do not embed /home, /Users, /etc, or /nix/var.",
    ),
    "channel-lookup": (
        "Angle-bracket lookups read NIX_PATH and require --impure.",
        "Import a flake input instead, for example inputs.nixpkgs, "
        "or take pkgs as a function argument. Replace <nixpkgs> with that input.",
    ),
}

FETCH_RE = re.compile(
    r"\b(?P<name>(?:builtins\.)?fetch(?:url|Tarball|Git|Tree|zip))\b"
)
CURRENT_SYSTEM_RE = re.compile(r"\bbuiltins\.currentSystem\b")
GET_ENV_RE = re.compile(r"\bbuiltins\.getEnv\b")
IMPURE_BUILTIN_RE = re.compile(r"\bbuiltins\.(?:currentTime|getFlake|nixPath)\b")
IMPURE_FLAG_RE = re.compile(r"(?<![\w-])--impure\b")
HOST_PATH_RE = re.compile(
    r"(?:^|(?<=[\s\"'`(={\[:]))(?P<path>/home(?:/|\b)|/Users(?:/|\b)|/etc(?:/|\b)|/nix/var(?:/|\b))"
)
CHANNEL_RE = re.compile(r"<(?P<name>nixpkgs|[A-Za-z_][\w.+-]*)(?:/[^>\n]*)?>")
URL_RE = re.compile(r'\burl\s*=\s*"([^"]+)"')
HASH_RE = re.compile(r"\b(?:sha256|sha512|hash|narHash)\s*=")
REV_STRING_RE = re.compile(r'\brev\s*=\s*"([^"]*)"')
REV_VAR_RE = re.compile(r"\brev\s*=\s*[A-Za-z_][\w']*")
GITHUB_RE = re.compile(r"^github:(?P<owner>[^/]+)/(?P<repo>[^/]+?)(?:/(?P<ref>.+))?$")
GITLAB_RE = re.compile(r"^gitlab:(?P<owner>[^/]+)/(?P<repo>[^/]+?)(?:/(?P<ref>.+))?$")
SOURCEHUT_RE = re.compile(r"^sourcehut:~(?P<owner>[^/]+)/(?P<repo>[^/]+?)(?:/(?P<ref>.+))?$")
REV40_RE = re.compile(r"^[0-9a-fA-F]{40}$")

SKIP_DIRS = {".git", ".direnv", "node_modules"}


class Finding:
    def __init__(self, path: Path, line: int, rule: str, detail: str):
        self.path = path
        self.line = line
        self.rule = rule
        self.detail = detail

    def render(self, display: str) -> str:
        summary, fix = RULES[self.rule]
        message = self.detail or summary
        return f"{display}:{self.line}: {self.rule}: {message}\n  fix: {fix}"


def masks(src: str) -> tuple[str, str]:
    """Return (comments blanked, code only).

    Both results keep the indexes of src, so a match index is a source index.
    The code view also blanks string contents, but keeps interpolations.
    """
    comment_view = list(src)
    code_view = list(src)
    n = len(src)
    i = 0
    stack: list[str] = ["code"]
    interp_depth: list[int] = []

    def blank_comment(index: int) -> None:
        if comment_view[index] != "\n":
            comment_view[index] = " "
        if code_view[index] != "\n":
            code_view[index] = " "

    def blank_string(index: int) -> None:
        if code_view[index] != "\n":
            code_view[index] = " "

    while i < n:
        state = stack[-1]
        if state in ("code", "interp"):
            if src.startswith("''", i):
                stack.append("istr")
                i += 2
                continue
            if src[i] == '"':
                stack.append("dstr")
                i += 1
                continue
            if src[i] == "#":
                while i < n and src[i] != "\n":
                    blank_comment(i)
                    i += 1
                continue
            if state == "interp" and src[i] == "{":
                interp_depth[-1] += 1
                i += 1
                continue
            if state == "interp" and src[i] == "}":
                if interp_depth[-1] == 0:
                    stack.pop()
                    interp_depth.pop()
                else:
                    interp_depth[-1] -= 1
                i += 1
                continue
            i += 1
            continue
        if state == "dstr":
            if src[i] == "\\":
                blank_string(i)
                i += 1
                if i < n:
                    blank_string(i)
                    i += 1
                continue
            if src.startswith("${", i):
                i += 2
                stack.append("interp")
                interp_depth.append(0)
                continue
            if src[i] == '"':
                stack.pop()
                i += 1
                continue
            blank_string(i)
            i += 1
            continue
        # indented string
        if src.startswith("''${", i):
            i += 4
            stack.append("interp")
            interp_depth.append(0)
            continue
        if src.startswith("'''", i) or src.startswith("''$", i):
            for offset in range(3):
                blank_string(i + offset)
            i += 3
            continue
        if src.startswith("''", i):
            stack.pop()
            i += 2
            continue
        blank_string(i)
        i += 1
    return "".join(comment_view), "".join(code_view)


def line_of(text: str, index: int) -> int:
    return text.count("\n", 0, index) + 1


def display_path(path: Path) -> str:
    try:
        return str(path.resolve().relative_to(Path.cwd().resolve()))
    except ValueError:
        return str(path)


def extract_arg(code: str, start: int) -> tuple[int, int] | None:
    """Return the [start, end) span of a call argument, if this is a call."""
    i = start
    n = len(code)
    while i < n and code[i] in " \t\r\n":
        i += 1
    if i >= n:
        return None
    if code.startswith("''", i) or code[i] == '"':
        return i, _end_of_string(code, i)
    if code[i] not in "{(":
        return None
    opener = code[i]
    close = "}" if opener == "{" else ")"
    begin = i
    depth = 0
    in_str: str | None = None
    while i < n:
        if in_str == '"':
            if code[i] == "\\":
                i += 2
                continue
            if code[i] == '"':
                in_str = None
            i += 1
            continue
        if in_str == "''":
            if code.startswith("''", i):
                in_str = None
                i += 2
                continue
            i += 1
            continue
        if code[i] == '"':
            in_str = '"'
            i += 1
            continue
        if code.startswith("''", i):
            in_str = "''"
            i += 2
            continue
        if code[i] == opener:
            depth += 1
        elif code[i] == close:
            depth -= 1
            if depth == 0:
                return begin, i + 1
        i += 1
    return begin, n


def _end_of_string(code: str, i: int) -> int:
    if code.startswith("''", i):
        i += 2
        while i < len(code):
            if code.startswith("''", i) and not code.startswith("'''", i) and not code.startswith("''$", i):
                return i + 2
            i += 1
        return len(code)
    i += 1
    while i < len(code):
        if code[i] == "\\":
            i += 2
            continue
        if code[i] == '"':
            return i + 1
        i += 1
    return len(code)


def arg_is_pinned(arg: str) -> bool:
    if HASH_RE.search(arg):
        return True
    rev = REV_STRING_RE.search(arg)
    if rev and REV40_RE.fullmatch(rev.group(1)):
        return True
    if rev:
        return False
    if REV_VAR_RE.search(arg):
        return True
    return False


def scan_nix(path: Path, text: str, findings: list[Finding]) -> None:
    comment_view, code_view = masks(text)

    for match in FETCH_RE.finditer(code_view):
        span = extract_arg(code_view, match.end())
        if span is None:
            continue
        arg = comment_view[span[0] : span[1]]
        if arg_is_pinned(arg):
            continue
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "fetch-unpinned",
                f"{match.group('name')} is called without a content hash or a 40-character rev.",
            )
        )

    for match in CURRENT_SYSTEM_RE.finditer(code_view):
        findings.append(Finding(path, line_of(text, match.start()), "current-system", ""))

    for match in GET_ENV_RE.finditer(code_view):
        findings.append(Finding(path, line_of(text, match.start()), "get-env", ""))

    for match in IMPURE_BUILTIN_RE.finditer(code_view):
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "impure-builtin",
                f"{match.group(0)} is only available when evaluation is impure.",
            )
        )

    for match in IMPURE_FLAG_RE.finditer(comment_view):
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "impure-builtin",
                "`--impure` turns off the purity guarantees hermetic checks rely on.",
            )
        )

    for match in HOST_PATH_RE.finditer(comment_view):
        findings.append(
            Finding(
                path,
                line_of(text, match.start()),
                "host-path",
                f"Absolute host path `{match.group('path').rstrip('/')}` is not hermetic.",
            )
        )

    for match in CHANNEL_RE.finditer(code_view):
        name = match.group("name")
        shown = match.group(0)
        detail = f"NIX_PATH lookup `{shown}` is not hermetic."
        if name == "nixpkgs":
            detail = f"`{shown}` reads the ambient NIX_PATH channel."
        findings.append(Finding(path, line_of(text, match.start()), "channel-lookup", detail))

    if path.name == "flake.nix":
        scan_flake_inputs(path, text, comment_view, findings)


def parse_flake_url(url: str) -> dict[str, str] | None:
    if url.startswith(("path:", "./", "/", "file:", "git+file:")):
        return {"kind": "path", "url": url}
    for kind, pattern in (
        ("github", GITHUB_RE),
        ("gitlab", GITLAB_RE),
        ("sourcehut", SOURCEHUT_RE),
    ):
        match = pattern.fullmatch(url)
        if match:
            info = {"kind": kind, "url": url}
            info.update({key: value for key, value in match.groupdict().items() if value})
            return info
    if url.startswith(("git+", "http://", "https://", "tarball+", "file+")):
        return {"kind": "remote", "url": url}
    if url.startswith("flake:") or re.fullmatch(r"[A-Za-z0-9._-]+", url):
        return {"kind": "indirect", "url": url, "id": url.removeprefix("flake:")}
    return {"kind": "remote", "url": url}


def load_lock(path: Path) -> tuple[dict | None, str | None]:
    try:
        return json.loads(path.read_text(encoding="utf-8")), None
    except json.JSONDecodeError as err:
        return None, str(err)


def node_problem(node: dict) -> str | None:
    locked = node.get("locked")
    if not isinstance(locked, dict):
        return "unlocked"
    typ = locked.get("type")
    if typ == "path":
        return None
    if typ in {"github", "gitlab", "sourcehut", "git"}:
        rev = locked.get("rev", "")
        if "narHash" not in locked or not REV40_RE.fullmatch(str(rev)):
            return "unpinned"
        return None
    if "narHash" not in locked:
        return "unpinned"
    return None


def matching_node(info: dict[str, str], nodes: dict) -> dict | None:
    for name, node in nodes.items():
        if name == "root" or not isinstance(node, dict):
            continue
        original = node.get("original") or {}
        locked = node.get("locked") or {}
        if info["kind"] in {"github", "gitlab", "sourcehut"}:
            owner = original.get("owner") or locked.get("owner")
            repo = original.get("repo") or locked.get("repo")
            if info["kind"] == "sourcehut" and isinstance(owner, str):
                owner = owner.removeprefix("~")
            if owner == info.get("owner") and repo == info.get("repo"):
                return node
            continue
        if info["kind"] == "indirect":
            if original.get("id") == info.get("id") or original.get("type") == "indirect":
                return node
            continue
        original_url = original.get("url") or locked.get("url")
        if original_url == info["url"]:
            return node
    return None


def lock_line(text: str, node_name: str) -> int:
    match = re.search(rf'"{re.escape(node_name)}"\s*:', text)
    if not match:
        return 1
    return line_of(text, match.start())


def scan_flake_inputs(path: Path, text: str, comment_view: str, findings: list[Finding]) -> None:
    lock_path = path.parent / "flake.lock"
    nodes: dict | None = None
    if lock_path.is_file():
        loaded, error = load_lock(lock_path)
        if error is not None:
            findings.append(
                Finding(
                    lock_path,
                    1,
                    "unlocked-input",
                    f"flake.lock is not valid JSON ({error}).",
                )
            )
        elif isinstance(loaded, dict):
            nodes = loaded.get("nodes") or {}
            lock_text = lock_path.read_text(encoding="utf-8")
            for name, node in nodes.items():
                if name == "root" or not isinstance(node, dict):
                    continue
                problem = node_problem(node)
                if problem == "unpinned":
                    findings.append(
                        Finding(
                            lock_path,
                            lock_line(lock_text, name),
                            "unpinned-input",
                            f"Lock node `{name}` has no narHash and 40-character rev.",
                        )
                    )
                elif problem == "unlocked":
                    findings.append(
                        Finding(
                            lock_path,
                            lock_line(lock_text, name),
                            "unlocked-input",
                            f"Lock node `{name}` has no `locked` field.",
                        )
                    )

    for match in URL_RE.finditer(comment_view):
        info = parse_flake_url(match.group(1))
        if info is None or info["kind"] == "path":
            continue
        line = line_of(text, match.start())
        if nodes is None and not lock_path.is_file():
            findings.append(
                Finding(
                    path,
                    line,
                    "unlocked-input",
                    f"Input URL `{match.group(1)}` is not locked (no flake.lock).",
                )
            )
            continue
        if nodes is None:
            continue
        node = matching_node(info, nodes)
        if node is None:
            findings.append(
                Finding(
                    path,
                    line,
                    "unlocked-input",
                    f"Input URL `{match.group(1)}` has no matching flake.lock node.",
                )
            )


def excluded(relative: Path, prefixes: list[str]) -> bool:
    text = relative.as_posix()
    return any(text == prefix or text.startswith(prefix.rstrip("/") + "/") for prefix in prefixes)


def iter_files(root: Path, prefixes: list[str]) -> list[Path]:
    if root.is_file():
        return [root]
    found: list[Path] = []
    for path in root.rglob("*"):
        if not path.is_file():
            continue
        if any(part in SKIP_DIRS or part == "result" or part.startswith("result-") for part in path.parts):
            continue
        relative = path.relative_to(root)
        if excluded(relative, prefixes):
            continue
        if path.name == "flake.lock" or path.suffix == ".nix":
            found.append(path)
    return found


def scan_path(root: Path, prefixes: list[str], findings: list[Finding]) -> None:
    if not root.exists():
        raise FileNotFoundError(root)
    for path in iter_files(root, prefixes):
        text = path.read_text(encoding="utf-8", errors="replace")
        if path.name == "flake.lock":
            continue
        scan_nix(path, text, findings)
        if path.name == "flake.nix":
            # scan_nix already checks the sibling lock when the file is named flake.nix.
            pass


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="purity-lint",
        description="Flag unpinned inputs and other impurities in Nix flakes.",
    )
    parser.add_argument("paths", nargs="+", type=Path, help="Files or directories to scan")
    parser.add_argument(
        "--exclude",
        action="append",
        default=[],
        metavar="PREFIX",
        help="Skip paths relative to a scanned directory (repeatable)",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    findings: list[Finding] = []
    missing: list[Path] = []
    for root in args.paths:
        if not root.exists():
            missing.append(root)
            continue
        scan_path(root, args.exclude, findings)
    if missing:
        for path in missing:
            print(f"purity-lint: path does not exist: {path}", file=sys.stderr)
        return 2
    findings.sort(key=lambda item: (str(item.path), item.line, item.rule))
    for item in findings:
        print(item.render(display_path(item.path)))
    if findings:
        print(f"purity-lint: {len(findings)} finding(s)", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
