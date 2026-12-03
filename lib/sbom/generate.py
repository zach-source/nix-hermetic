"""Build CycloneDX 1.6 (and SPDX 2.3) SBOMs for a hermetic test.

Inputs are local files only. Nothing here talks to the network.
"""

from __future__ import annotations

import hashlib
import json
import re
import sys
import uuid
from pathlib import Path

STORE_NAME_RE = re.compile(r"^/nix/store/[a-z0-9]+-(?P<body>.+)$")
VERSIONED_RE = re.compile(r"^(?P<name>.+?)-(?P<version>\d.*)$")


def die(msg: str) -> None:
    sys.stderr.write(f"hermetic-sbom: {msg}\n")
    sys.exit(1)


def load_json(path: Path):
    with path.open(encoding="utf-8") as handle:
        return json.load(handle)


def dump_json(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2, sort_keys=False)
        handle.write("\n")


def parse_store_path(path: str) -> tuple[str, str | None]:
    match = STORE_NAME_RE.match(path)
    if not match:
        return path, None
    body = match.group("body")
    for suffix in ("-bin", "-lib", "-dev", "-doc", "-man", "-info", "-debug"):
        if body.endswith(suffix):
            body = body[: -len(suffix)]
            break
    versioned = VERSIONED_RE.match(body)
    if versioned:
        return versioned.group("name"), versioned.group("version")
    return body, None


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def walk_sources(root: Path) -> list[dict]:
    files = []
    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(root).as_posix()
        files.append(
            {
                "path": rel,
                "sha256": sha256_file(path),
                "size": path.stat().st_size,
            }
        )
    return files


def deterministic_uuid(seed: str) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, seed))


def license_entries(value):
    # Always emit license.name. CycloneDX's license.id field is an enum of
    # official SPDX IDs; nixpkgs also uses LicenseRef-* and short names that
    # fail schema validation when placed in `id`.
    if value is None:
        return None
    if isinstance(value, list):
        return [{"license": {"name": item}} for item in value]
    return [{"license": {"name": value}}]


def flake_components(flake_inputs: dict) -> list[dict]:
    components = []
    for name, info in sorted((flake_inputs or {}).items()):
        if not isinstance(info, dict):
            continue
        locked = info.get("locked") or {}
        original = info.get("original") or {}
        version = locked.get("rev") or locked.get("narHash") or "unknown"
        if isinstance(version, str) and len(version) > 40:
            version = version[:40]
        bom_ref = f"flake:{name}"
        properties = [
            {"name": "nix:flake:input", "value": name},
            {
                "name": "nix:flake:type",
                "value": str(locked.get("type") or original.get("type") or ""),
            },
        ]
        if locked.get("rev"):
            properties.append({"name": "nix:flake:rev", "value": locked["rev"]})
        if locked.get("narHash"):
            properties.append({"name": "nix:flake:narHash", "value": locked["narHash"]})
        ref = locked.get("ref") or original.get("ref")
        if ref:
            properties.append({"name": "nix:flake:ref", "value": ref})
        component = {
            "type": "library",
            "bom-ref": bom_ref,
            "name": name,
            "version": str(version),
            "purl": f"pkg:generic/nix-flake/{name}@{version}",
            "properties": [item for item in properties if item["value"]],
        }
        components.append(component)
    return components


def source_components(sources: list[dict], test_name: str) -> list[dict]:
    components = []
    for item in sources:
        bom_ref = f"src:{item['path']}"
        components.append(
            {
                "type": "file",
                "bom-ref": bom_ref,
                "name": item["path"],
                "version": item["sha256"][:12],
                "hashes": [{"alg": "SHA-256", "content": item["sha256"]}],
                "properties": [
                    {"name": "nix:hermetic:source-path", "value": item["path"]},
                    {"name": "nix:hermetic:source-size", "value": str(item["size"])},
                    {"name": "nix:hermetic:test", "value": test_name},
                ],
            }
        )
    return components


def package_component(entry: dict, catalog: dict) -> dict:
    path = entry["path"]
    meta = catalog.get(path) or {}
    name = meta.get("pname") or meta.get("name")
    version = meta.get("version")
    parsed_name, parsed_version = parse_store_path(path)
    if not name:
        name = parsed_name
    if not version:
        version = parsed_version or "unknown"
    if meta.get("name") and not meta.get("pname"):
        name = meta["name"]
        if version != "unknown" and name.endswith(f"-{version}"):
            name = name[: -(len(version) + 1)]

    component = {
        "type": "library",
        "bom-ref": path,
        "name": name,
        "version": version,
        "purl": f"pkg:nix/{name}@{version}?path={path}",
        "properties": [{"name": "nix:store_path", "value": path}],
    }
    # Nix narHash is Nix base32, not hex. CycloneDX SHA-256 wants hex.
    nar_hash = entry.get("narHash")
    if isinstance(nar_hash, str) and nar_hash:
        component["properties"].append({"name": "nix:narHash", "value": nar_hash})
    licenses = license_entries(meta.get("license"))
    if licenses:
        component["licenses"] = licenses
    if meta.get("homepage"):
        component["externalReferences"] = [{"type": "website", "url": meta["homepage"]}]
    if meta.get("description"):
        component["description"] = meta["description"]
    return component


def closure_entries(closure: list[dict]) -> list[dict]:
    """Runtime/build store closure only. Catalog enriches metadata, it is not a
    second set of components (walking drvAttrs otherwise dumps the whole
    toolchain into every SBOM)."""
    by_path = {}
    for entry in closure:
        path = entry.get("path")
        if not path or path in by_path:
            continue
        by_path[path] = dict(entry)
    return list(by_path.values())


def build_cyclonedx(
    *,
    test_name: str,
    closure: list[dict],
    catalog: dict,
    sources: list[dict],
    flake_inputs: dict,
    result: dict,
    serial_seed: str,
) -> dict:
    components = []
    seen = set()
    for entry in closure_entries(closure):
        path = entry["path"]
        if path in seen:
            continue
        seen.add(path)
        components.append(package_component(entry, catalog))

    components.extend(source_components(sources, test_name))
    components.extend(flake_components(flake_inputs))

    test_ref = f"test:{test_name}"
    test_deps = {entry["path"] for entry in closure if "path" in entry}
    test_deps.update(f"src:{item['path']}" for item in sources)
    test_deps.update(f"flake:{name}" for name in (flake_inputs or {}))
    dependencies = [
        {
            "ref": test_ref,
            "dependsOn": sorted(test_deps),
        }
    ]
    for entry in closure:
        deps = entry.get("references") or []
        dependencies.append(
            {
                "ref": entry["path"],
                "dependsOn": [dep for dep in deps if dep != entry["path"]],
            }
        )

    properties = [
        {"name": "nix:hermetic:test", "value": test_name},
        {"name": "nix:hermetic:result", "value": result.get("status", "unknown")},
        {"name": "nix:hermetic:test-out", "value": result.get("outPath", "")},
    ]
    if result.get("junit"):
        properties.append({"name": "nix:hermetic:junit", "value": "embedded"})
        properties.append(
            {"name": "nix:hermetic:junit-sha256", "value": result["junitSha256"]}
        )

    annotations = [
        {
            "subjects": [f"test:{test_name}"],
            "annotator": {
                "component": {"type": "application", "name": "nix-hermetic"}
            },
            "timestamp": result.get("timestamp") or "1970-01-01T00:00:00Z",
            "text": f"test {test_name}: {result.get('status')}",
        }
    ]

    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.6",
        "serialNumber": f"urn:uuid:{deterministic_uuid(serial_seed)}",
        "version": 1,
        "metadata": {
            "tools": {
                "components": [
                    {
                        "type": "application",
                        "name": "nix-hermetic-sbom",
                        "version": "1",
                    }
                ]
            },
            "component": {
                "type": "application",
                "bom-ref": f"test:{test_name}",
                "name": test_name,
                "version": result.get("status", "unknown"),
                "purl": (
                    f"pkg:generic/nix-hermetic-test/{test_name}"
                    f"@{result.get('status', 'unknown')}"
                ),
                "properties": properties,
            },
            "properties": properties,
        },
        "components": components,
        "dependencies": dependencies,
        "annotations": annotations,
    }


def build_spdx(
    *,
    test_name: str,
    closure: list[dict],
    catalog: dict,
    sources: list[dict],
    flake_inputs: dict,
    result: dict,
    serial_seed: str,
) -> dict:
    root_id = "SPDXRef-Test"
    spdx_packages = [
        {
            "SPDXID": root_id,
            "name": test_name,
            "versionInfo": result.get("status", "unknown"),
            "downloadLocation": "NOASSERTION",
            "filesAnalyzed": False,
            "comment": f"hermetic test result={result.get('status')}",
        }
    ]
    relationships = [
        {
            "spdxElementId": "SPDXRef-DOCUMENT",
            "relationshipType": "DESCRIBES",
            "relatedSpdxElement": root_id,
        }
    ]

    for index, entry in enumerate(closure_entries(closure)):
        path = entry["path"]
        meta = catalog.get(path) or {}
        name, version = parse_store_path(path)
        name = meta.get("pname") or meta.get("name") or name
        version = meta.get("version") or version or "unknown"
        if meta.get("name") and not meta.get("pname"):
            name = meta["name"]
            if version != "unknown" and name.endswith(f"-{version}"):
                name = name[: -(len(version) + 1)]
        pkg_id = f"SPDXRef-Pkg-{index}"
        license = meta.get("license")
        if isinstance(license, list):
            concluded = " AND ".join(license) if license else "NOASSERTION"
        else:
            concluded = license or "NOASSERTION"
        pkg = {
            "SPDXID": pkg_id,
            "name": name,
            "versionInfo": version,
            "downloadLocation": "NOASSERTION",
            "filesAnalyzed": False,
            "packageFileName": path,
            "licenseConcluded": concluded,
            "licenseDeclared": concluded,
            "externalRefs": [
                {
                    "referenceCategory": "PACKAGE-MANAGER",
                    "referenceType": "purl",
                    "referenceLocator": f"pkg:nix/{name}@{version}?path={path}",
                }
            ],
        }
        nar_hash = entry.get("narHash")
        if isinstance(nar_hash, str) and nar_hash:
            pkg["comment"] = f"nix:narHash={nar_hash}"
        spdx_packages.append(pkg)
        relationships.append(
            {
                "spdxElementId": root_id,
                "relationshipType": "DEPENDS_ON",
                "relatedSpdxElement": pkg_id,
            }
        )

    for index, item in enumerate(sources):
        file_id = f"SPDXRef-Src-{index}"
        spdx_packages.append(
            {
                "SPDXID": file_id,
                "name": item["path"],
                "versionInfo": item["sha256"][:12],
                "downloadLocation": "NOASSERTION",
                "filesAnalyzed": False,
                "checksums": [
                    {"algorithm": "SHA256", "checksumValue": item["sha256"]}
                ],
            }
        )
        relationships.append(
            {
                "spdxElementId": root_id,
                "relationshipType": "CONTAINS",
                "relatedSpdxElement": file_id,
            }
        )

    for name, info in sorted((flake_inputs or {}).items()):
        if not isinstance(info, dict):
            continue
        locked = info.get("locked") or {}
        flake_id = f"SPDXRef-Flake-{name}"
        version = locked.get("rev") or locked.get("narHash") or "unknown"
        if isinstance(version, str) and len(version) > 40:
            version = version[:40]
        spdx_packages.append(
            {
                "SPDXID": flake_id,
                "name": f"flake:{name}",
                "versionInfo": str(version),
                "downloadLocation": "NOASSERTION",
                "filesAnalyzed": False,
            }
        )
        relationships.append(
            {
                "spdxElementId": root_id,
                "relationshipType": "DEPENDS_ON",
                "relatedSpdxElement": flake_id,
            }
        )

    return {
        "spdxVersion": "SPDX-2.3",
        "dataLicense": "CC0-1.0",
        "SPDXID": "SPDXRef-DOCUMENT",
        "name": f"nix-hermetic-{test_name}",
        "documentNamespace": (
            f"http://nix-hermetic.local/spdx/{deterministic_uuid(serial_seed)}"
        ),
        "creationInfo": {
            "created": "1970-01-01T00:00:00Z",
            "creators": ["Tool: nix-hermetic-sbom-1"],
        },
        "packages": spdx_packages,
        "relationships": relationships,
    }


def resolve_input(nodes: dict, target, stack=None):
    """Resolve a flake.lock inputs value to a node with locked metadata."""
    stack = stack or []
    if isinstance(target, list):
        # follows path starting at root: ["a", "b"] means root->a->b
        node = nodes.get("root") or {}
        current = target
        depth = 0
        while isinstance(current, list):
            if depth > 16:
                return None
            cursor = node
            ok = True
            for part in current:
                nxt = (cursor.get("inputs") or {}).get(part)
                if nxt is None:
                    ok = False
                    break
                if isinstance(nxt, list):
                    current = nxt
                    node = nodes.get("root") or {}
                    depth += 1
                    break
                if nxt in stack:
                    return None
                stack = stack + [nxt]
                cursor = nodes.get(nxt) or {}
            else:
                return cursor if ok else None
        return None
    if isinstance(target, str):
        if target in stack:
            return None
        return nodes.get(target)
    return None


def distill_flake_lock(lock: dict) -> dict:
    nodes = lock.get("nodes") or {}
    root = nodes.get("root") or {}
    root_inputs = root.get("inputs") or {}
    out = {}
    for name, target in root_inputs.items():
        node = resolve_input(nodes, target)
        if not node:
            continue
        out[name] = {
            "locked": node.get("locked"),
            "original": node.get("original"),
        }
    return out


def main(argv: list[str]) -> int:
    if len(argv) != 8:
        die(
            "usage: generate.py TEST_NAME CLOSURE_JSON CATALOG_JSON "
            "SOURCE_ROOT FLAKE_LOCK_JSON TEST_OUT OUT_DIR"
        )
    (
        test_name,
        closure_path,
        catalog_path,
        source_root,
        flake_lock_path,
        test_out,
        out_dir,
    ) = argv[1:]
    closure_doc = load_json(Path(closure_path))
    if isinstance(closure_doc, dict) and "closure" in closure_doc:
        closure = closure_doc["closure"]
    elif isinstance(closure_doc, list):
        closure = closure_doc
    else:
        die("closure json must be a list or {closure: [...]}")

    catalog_raw = load_json(Path(catalog_path))
    if isinstance(catalog_raw, list):
        catalog = {
            item["path"]: item
            for item in catalog_raw
            if isinstance(item, dict) and "path" in item
        }
    elif isinstance(catalog_raw, dict):
        catalog = catalog_raw
    else:
        die("catalog must be a list of package objects or a path-keyed object")

    sources = []
    source_path = Path(source_root)
    if source_path.is_dir():
        sources = walk_sources(source_path)

    flake_inputs = {}
    flake_path = Path(flake_lock_path)
    if flake_path.is_file():
        flake_inputs = distill_flake_lock(load_json(flake_path))

    test_path = Path(test_out)
    status = "unknown"
    junit = None
    junit_sha = None
    if (test_path / "result").is_file():
        status = (test_path / "result").read_text(encoding="utf-8").strip()
    if (test_path / "junit.xml").is_file():
        junit_bytes = (test_path / "junit.xml").read_bytes()
        junit = junit_bytes.decode("utf-8", errors="replace")
        junit_sha = hashlib.sha256(junit_bytes).hexdigest()

    result = {
        "status": status,
        "outPath": str(test_path),
        "junit": junit,
        "junitSha256": junit_sha,
        "timestamp": "1970-01-01T00:00:00Z",
    }

    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    serial_seed = f"{test_name}:{test_path}:{len(closure)}:{status}"

    cdx = build_cyclonedx(
        test_name=test_name,
        closure=closure,
        catalog=catalog,
        sources=sources,
        flake_inputs=flake_inputs,
        result=result,
        serial_seed=serial_seed,
    )
    spdx = build_spdx(
        test_name=test_name,
        closure=closure,
        catalog=catalog,
        sources=sources,
        flake_inputs=flake_inputs,
        result=result,
        serial_seed=serial_seed,
    )

    dump_json(out / "bom.cdx.json", cdx)
    dump_json(out / "bom.spdx.json", spdx)
    if junit is not None:
        (out / "junit.xml").write_text(junit, encoding="utf-8")
    dump_json(
        out / "summary.json",
        {
            "test": test_name,
            "result": status,
            "componentCount": len(cdx["components"]),
            "closureCount": len(closure),
            "sourceFileCount": len(sources),
            "flakeInputCount": len(flake_inputs),
            "testOut": str(test_path),
        },
    )
    dump_json(out / "closure.json", closure)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
