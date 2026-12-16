#!/usr/bin/env python3
"""Package third-party notices into a Reed.app bundle, deterministically.

    python3 scripts/build/package-notices.py <bundle-resources-dir> [--check-only]

Replaces the directory-glob loop this script's mapping supersedes. That loop
copied the first LICENSE-ish filename out of every `.build/checkouts/*/`, which
silently shipped nothing for a package whose licence sat elsewhere, dropped a
package's second required text, and copied directories that were no longer in
Package.resolved at all (all three reproduced on the production path — see
docs/steps/oss-05-verification.md).

Here every packaged file is named explicitly by scripts/build/third-party-notices.json
and validated before and after it is copied. Anything missing, empty, corrupt or
not matching its authority is a nonzero exit naming the component and path; the
managed directory is regenerated from scratch each run, so a file left behind by
an earlier failed run can never be mistaken for success.

The mapping is pinned to Package.resolved by a digest. A pin change means the
selected component set may have changed, so the mapping is stale until a human
re-reviews it: packaging fails rather than guessing.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MAPPING = ROOT / "scripts/build/third-party-notices.json"
RESOLVED = ROOT / "Package.resolved"
MANIFEST = ROOT / "Package.swift"
CHECKOUTS = ROOT / ".build/checkouts"
DIRNAME = "ThirdPartyLicenses"


class NoticeError(Exception):
    """A packaging failure that names its component and path."""


def pin_digest(resolved: Path) -> str:
    """SHA-256 over (identity, revision) for every pin, order-independent.

    Only the pins matter: a formatting change in Package.resolved must not
    invalidate a mapping that is still correct, and a changed revision must.
    """
    data = json.loads(resolved.read_text())
    pins = sorted(
        (p["identity"], (p.get("state") or {}).get("revision", ""))
        for p in data.get("pins", [])
    )
    return hashlib.sha256(json.dumps(pins).encode()).hexdigest()


UPSTREAM_NOTICE_DIRS = ("ThirdPartyLicenses", "THIRD_PARTY_LICENSES", "third-party-licenses", "LICENSES")


def check_lockfile(resolved: Path) -> None:
    """Every pin names its remote repository. A local SwiftPM mirror rewrites
    a pin to localSourceControl, which no other machine can resolve (PR #33
    review: an HTTPS location under kind localSourceControl broke every build)."""
    for pin in json.loads(resolved.read_text()).get("pins", []):
        kind, location = pin.get("kind"), pin.get("location", "")
        if kind != "remoteSourceControl" or not location.startswith("https://"):
            raise NoticeError(
                f"Package.resolved pin {pin.get('identity')!r} is {kind!r} at {location!r}: "
                "commit the remote pin (kind remoteSourceControl, an https location), never a mirror's"
            )


VENDORED_DIRS = {"3rdparty", "third_party", "thirdparty", "third-party", "vendor", "vendored"}


NOTICE_PREFIXES = ("LICENSE", "LICENCE", "COPYING", "COPYRIGHT", "NOTICE", "ACKNOWLEDG")


def _upstream_files(root: Path) -> list[Path]:
    """Notice-bearing files a package declares, at any depth: a licence,
    copying, notice or acknowledgements file (MLX keeps pocketfft's licence in
    mlx/ACKNOWLEDGMENTS.md, PR #33 review), and everything in a licence folder
    (PR #32 review round 2: Sources/NewModule/LICENSE.md and a nested
    ThirdPartyLicenses folder passed). Tests are not shipped."""
    files = []
    for f in root.rglob("*"):
        if not f.is_file() or f.name.startswith("."):
            continue
        rel = f.relative_to(root).parts
        if any(part in ("Tests", "tests", ".build", ".git") for part in rel):
            continue
        if any(part in UPSTREAM_NOTICE_DIRS for part in rel[:-1]) or f.name.upper().startswith(NOTICE_PREFIXES):
            files.append(f)
    return sorted(files)


def _vendored_dirs(root: Path) -> list[Path]:
    """Directories of third-party code vendored inside a package, whose
    licence usually lives in the sources' own headers (pocketfft.h)."""
    return sorted(d for d in root.rglob("*") if d.is_dir() and d.name.lower() in VENDORED_DIRS
                  and not any(part in ("Tests", "tests", ".build") for part in d.relative_to(root).parts))


def reason(entry: dict) -> bool:
    """A written reason: words, not whitespace (PR #32/#33 review round 3)."""
    return bool(re.search(r"[A-Za-z]{3}", entry.get("why") or ""))


def checkout_name(pin: dict) -> str:
    """The .build/checkouts folder SwiftPM gives a pin: its repository's name."""
    name = pin.get("location", "").rstrip("/").rsplit("/", 1)[-1]
    return name[:-4] if name.endswith(".git") else name


def check_pins_covered(mapping: dict, resolved: Path) -> list[str]:
    """Every pin in Package.resolved is the component that names it, at its
    revision, or an excluded package with a reason. The set comes from the
    lockfile, never from the mapping: a component deleted from the mapping
    must not delete its package from the check (round 2), and a component is
    matched by its package's identity, not by a revision another component
    could carry (round 3: two swapped revisions passed). Returns the
    checkout folders of the shipped pins, for the upstream-notice scan."""
    by_identity = {}
    for c in mapping["components"]:
        if c.get("identity"):
            if c["identity"] in by_identity:
                raise NoticeError(f"two components name package {c['identity']!r}")
            by_identity[c["identity"]] = c
    excluded = {}
    for entry in mapping.get("excluded_packages", []):
        if not reason(entry):
            raise NoticeError(f"excluded package {entry.get('identity')!r} has no reason")
        excluded[entry["identity"]] = entry["why"]
    shipped = []
    for pin in json.loads(resolved.read_text()).get("pins", []):
        identity, revision = pin.get("identity"), (pin.get("state") or {}).get("revision")
        if identity in excluded:
            if identity in by_identity:
                raise NoticeError(f"package {identity!r} is both a component and excluded")
            continue
        component = by_identity.get(identity)
        if component is None:
            raise NoticeError(f"Package.resolved pin {identity!r} ({revision}) has no component in the notice mapping "
                              "and is not an excluded package with a reason")
        if component.get("pin") != revision:
            raise NoticeError(f"component {component['id']!r} pins {component.get('pin')} but Package.resolved has "
                              f"{identity!r} at {revision}")
        own = f"checkout:{checkout_name(pin)}/"
        stray = [n["source"] for n in component["notices"] if n["source"].startswith("checkout:") and not n["source"].startswith(own)]
        if stray or not any(n["source"].startswith(own) for n in component["notices"]):
            raise NoticeError(f"component {component['id']!r} for {identity!r} must ship notices from {own} "
                              f"and only from there (found {stray or 'none of its own'})")
        shipped.append(checkout_name(pin))
    return sorted(shipped)


def package_targets(root: Path) -> set[str]:
    """The targets a package declares, from SwiftPM itself."""
    swift = os.environ.get("SWIFT", "swift").split()
    out = subprocess.run([*swift, "package", "dump-package", "--package-path", str(root)],
                         capture_output=True, text=True)
    if out.returncode != 0:
        raise NoticeError(f"could not read the targets of {root}: {out.stderr.strip()[:300]}")
    return {t["name"] for t in json.loads(out.stdout)["targets"]}


def linked_frameworks(executable: Path) -> set[str]:
    """Frameworks and dylibs the executable loads from its own bundle
    (`@rpath/…`), by name: a binary-only package such as Sparkle has no
    objects in the link list (round 4)."""
    out = subprocess.run(["otool", "-L", str(executable)], capture_output=True, text=True)
    if out.returncode != 0:
        raise NoticeError(f"could not read the load commands of {executable}: {out.stderr.strip()[:300]}")
    return bundled_libraries(out.stdout)


def bundled_libraries(otool_output: str) -> set[str]:
    """Names of the `@rpath` frameworks and dylibs in `otool -L` output. The
    Swift runtime's back-deployment dylibs (libswift*, e.g.
    libswiftCompatibilitySpan) come with the toolchain, not a package."""
    names = set()
    for line in otool_output.splitlines()[1:]:
        path = line.strip().split(" (", 1)[0]
        if not path.startswith(("@rpath/", "@executable_path/", "@loader_path/")):
            continue
        framework = re.search(r"([^/]+)\.framework/", path)
        if framework:
            names.add(framework.group(1))
        elif not Path(path).name.startswith("libswift"):
            names.add(Path(path).name.split(".")[0].removeprefix("lib"))
    return names


def link_command_libraries(link_list: Path) -> set[str]:
    """The `-l` and `-framework` names of the command SwiftPM links the app
    with: the one in its build manifest that reads `link_list`. A static
    library from a binary target leaves no object in the link list and no
    load command in the executable; it is named here (round 5)."""
    wanted = f"@{link_list.resolve()}"
    for manifest in sorted((ROOT / ".build").glob("*.yaml")):
        for raw in re.findall(r"^    args: (\[.*\])$", manifest.read_text(), flags=re.M):
            args = json.loads(raw)
            if wanted not in args:
                continue
            names = set()
            for flag, value in zip(args, args[1:]):
                if flag == "-framework":
                    names.add(value)
            names |= {a[2:] for a in args if a.startswith("-l") and len(a) > 2}
            return names
    raise NoticeError(f"no link command in {ROOT / '.build'}/*.yaml reads {link_list}: build before packaging notices")


def artifact_libraries(resolved: Path) -> dict[str, set[str]]:
    """Library name -> every package identity that provides it, for each
    framework or static or dynamic library inside a binary target's
    XCFramework: SwiftPM's downloaded artifacts, and XCFrameworks a pinned
    checkout carries. A name two packages provide maps to both: which one
    the linker took is not in the name (round 6)."""
    roots = [(d.name, d) for d in (ROOT / ".build/artifacts").glob("*") if d.is_dir() and d.name != "extract"]
    roots += [(p["identity"], CHECKOUTS / checkout_name(p)) for p in json.loads(resolved.read_text()).get("pins", [])]
    owners = {}
    for identity, root in roots:
        for xcf in root.rglob("*.xcframework"):
            for item in xcf.rglob("*"):
                if item.suffix == ".framework":
                    owners.setdefault(item.stem, set()).add(identity)
                elif item.name.startswith("lib") and item.suffix in (".a", ".dylib"):
                    owners.setdefault(item.name[3:].split(".")[0], set()).add(identity)
    return owners


def check_linked(mapping: dict, resolved: Path, link_list: Path, executable: Path | None = None) -> None:
    """What the linker was given and what the executable loads decide what
    ships, never the mapping's word for it: every module in the app's link
    list, and every framework it loads from its bundle, belongs to Reed or to
    a mapped component, and no excluded package has one (round 3: excluding
    the linked ONNX Runtime package passed; round 4: so did Sparkle, a
    binary framework with no objects in the link list)."""
    if not link_list.is_file():
        raise NoticeError(f"link list {link_list} is missing: build before packaging notices")
    modules = set(re.findall(r"/([^/\n]+)\.build/", link_list.read_text()))
    if not modules:
        raise NoticeError(f"link list {link_list} names no modules")
    if executable is not None:
        if not executable.is_file():
            raise NoticeError(f"executable {executable} is missing: build before packaging notices")
        modules |= linked_frameworks(executable)
    # Libraries the link command names that a binary target provides; the
    # rest of its -l/-framework names are the SDK's (Foundation, c++).
    artifacts = artifact_libraries(resolved)
    linked_artifacts = {n for n in link_command_libraries(link_list) if n in artifacts}
    owner = {t: "Reed" for t in package_targets(ROOT)}
    for pin in json.loads(resolved.read_text()).get("pins", []):
        for t in package_targets(CHECKOUTS / checkout_name(pin)):
            owner.setdefault(t, pin["identity"])
    excluded = {e["identity"] for e in mapping.get("excluded_packages", [])}
    for name in sorted(linked_artifacts):
        for identity in sorted(artifacts[name] & excluded):
            also = sorted(artifacts[name] - {identity})
            raise NoticeError(f"excluded package {identity!r} may be linked (library {name}"
                              + (f", also provided by {', '.join(also)}" if also else "") + "): map its notices")
    for module in sorted(modules):
        if module not in owner:
            raise NoticeError(f"linked module {module} belongs to no pinned package")
        if owner[module] in excluded:
            raise NoticeError(f"excluded package {owner[module]!r} is linked (module {module}): map its notices")


def check_upstream_notices(mapping: dict, packages: list[str]) -> None:
    """A mapped package's own notice list binds: every notice-bearing file it
    ships, and every vendored third-party directory, is packaged or excluded
    with a reason (PR #32 review: FluidAudio's JapaneseG2P notice; PR #33
    review: pocketfft, vendored by MLX)."""
    mapped = {n["source"] for c in mapping["components"] for n in c["notices"]}
    waived = {}
    for entry in mapping.get("excluded_notices", []):
        if not reason(entry):
            raise NoticeError(f"excluded notice {entry.get('source')!r} has no reason")
        waived[entry["source"]] = entry["why"]
    covered = {}
    for entry in mapping.get("vendored", []):
        by = entry.get("notice") or ""
        if by not in mapped and not reason(entry):
            raise NoticeError(f"vendored {entry.get('path')!r} names no packaged notice and no reason")
        covered[entry["path"]] = by
    for pkg in packages:
        root = CHECKOUTS / pkg
        if not root.is_dir():
            raise NoticeError(f"[{pkg}] checkout {root} is missing: resolve packages before packaging")
        for f in _upstream_files(root):
            spec = f"checkout:{pkg}/{f.relative_to(root).as_posix()}"
            if spec not in mapped and spec not in waived:
                raise NoticeError(f"[{pkg}] upstream notice {spec} is neither packaged nor excluded with a reason")
        for d in _vendored_dirs(root):
            spec = f"checkout:{pkg}/{d.relative_to(root).as_posix()}"
            if spec not in covered:
                raise NoticeError(f"[{pkg}] vendored code {spec} is not mapped to the notice that covers it")


def resolve_source(spec: str) -> Path:
    """`checkout:<path>` under .build/checkouts, `repo:<path>` under the repo."""
    kind, _, rel = spec.partition(":")
    if kind == "checkout":
        return CHECKOUTS / rel
    if kind == "repo":
        return ROOT / rel
    raise NoticeError(f"unknown source kind {kind!r} in {spec!r}")


def flatten(text: str) -> str:
    """Collapse a licence text to its words, ignoring layout.

    Upstream notices arrive wrapped to whatever width their author chose, and
    the ones extracted from source headers carry `//` or ` * ` prefixes, so a
    clause reads `...the above copyright\\n *    notice, this list...`. Matching
    raw substrings would force every assertion down to whatever fragment happens
    to fit on one line, which is how a content check quietly decays into a
    nonempty check. Comparing words instead keeps the assertions whole: the
    complete binary-reproduction sentence stays a required match.
    """
    unprefixed = " ".join(line.lstrip(" \t*#/").strip() for line in text.splitlines())
    return " ".join(unprefixed.split())


def validate(component: str, notice: dict, path: Path, stage: str) -> bytes:
    """Read and check one notice file. Raises NoticeError naming the path.

    The hash is what establishes identity. Phrase matching alone accepted any
    file carrying the right words — a two-line heading, or a title followed by
    padding — which is the same "it looks about right" failure the replaced glob
    had, one level up (review 2026-09-16). Every source here has byte-stable
    authority: a `repo:` text is committed, a `checkout:` file is fixed by its
    pin. So the bytes must match exactly, and `must_contain` stays only to say
    WHY a file is required, in terms a reader can check.
    """
    where = f"[{component}] {stage} {path}"
    if not path.is_file():
        raise NoticeError(f"{where}: missing")
    raw = path.read_bytes()
    if not raw.strip():
        raise NoticeError(f"{where}: empty")

    expected = notice.get("sha256")
    if not expected:
        # Absence must not be a way to skip the check.
        raise NoticeError(f"{where}: mapping entry has no sha256; every notice must pin its bytes")
    actual = hashlib.sha256(raw).hexdigest()
    if actual != expected:
        raise NoticeError(
            f"{where}: content does not match its authority "
            f"(expected {expected[:16]}…, got {actual[:16]}…, {len(raw)} bytes). "
            "If the upstream text legitimately changed, re-review it and update "
            "sha256 in scripts/build/third-party-notices.json."
        )

    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise NoticeError(f"{where}: not valid UTF-8 ({exc})") from exc
    flat = flatten(text)
    for needle in notice.get("must_contain", []):
        if flatten(needle) not in flat:
            raise NoticeError(f"{where}: missing required text {needle!r}")
    return raw


def manifest_digest(manifest: Path) -> str:
    """SHA-256 of Package.swift.

    An earlier version parsed `.product(name:package:)` out of the manifest with
    a regex, and a reviewer added a product carrying a `condition:` argument that
    the pattern did not match — packaging accepted a dependency nobody had
    reviewed (review round 3). Every fix of that shape is a new special case
    waiting for the next declaration form: multi-line, `.byName`, a target
    dependency added elsewhere, a conditional.

    So this does not parse the manifest at all. Any edit to Package.swift makes
    the reviewed mapping stale, and packaging stops until a human looks at the
    change and updates the digest. That is stricter than necessary — a comment
    edit also trips it — and that is the correct trade for deciding what licence
    material ships.
    """
    return hashlib.sha256(manifest.read_bytes()).hexdigest()


def package(resources: Path, check_only: bool = False, link_list: Path | None = None,
            executable: Path | None = None) -> list[str]:
    mapping = json.loads(MAPPING.read_text())
    check_lockfile(RESOLVED)

    expected = mapping.get("pin_digest") or ""
    actual = pin_digest(RESOLVED)
    if expected != actual:
        raise NoticeError(
            "Package.resolved does not match the reviewed notice mapping "
            f"(mapping {expected or '<unset>'}, resolved {actual}). A pin or "
            "dependency changed: re-review scripts/build/third-party-notices.json, "
            "update pin_digest, and re-run."
        )

    reviewed_manifest = mapping.get("manifest_digest") or ""
    current_manifest = manifest_digest(MANIFEST)
    if reviewed_manifest != current_manifest:
        raise NoticeError(
            "Package.swift has changed since the notice mapping was reviewed "
            f"(mapping {reviewed_manifest[:16] or '<unset>'}…, manifest "
            f"{current_manifest[:16]}…). What licence material ships depends on "
            "what the manifest declares, so re-review "
            "scripts/build/third-party-notices.json, update manifest_digest, and "
            "re-run. `selection` in that file records the products reviewed."
        )

    check_upstream_notices(mapping, check_pins_covered(mapping, RESOLVED))
    if link_list is not None:
        check_linked(mapping, RESOLVED, link_list, executable)

    out = resources / DIRNAME
    planned: dict[str, bytes] = {}
    for component in mapping["components"]:
        cid = component["id"]
        for notice in component["notices"]:
            src = resolve_source(notice["source"])
            raw = validate(cid, notice, src, "source")
            dest = notice["dest"]
            if dest in planned:
                raise NoticeError(f"[{cid}] duplicate destination {dest}")
            planned[dest] = raw

    if check_only:
        return sorted(planned)

    # Regenerate: an entry from a previous (possibly failed) run must never
    # survive into a successful one.
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    for dest, raw in planned.items():
        (out / dest).write_bytes(raw)

    # Validate the destination set and content after copying, not just before.
    for component in mapping["components"]:
        cid = component["id"]
        for notice in component["notices"]:
            written = validate(cid, notice, out / notice["dest"], "packaged")
            if written != planned[notice["dest"]]:
                raise NoticeError(f"[{cid}] {notice['dest']}: content changed while copying")
    actual_files = {p.name for p in out.iterdir()}
    if actual_files != set(planned):
        unexpected = sorted(actual_files - set(planned))
        missing = sorted(set(planned) - actual_files)
        raise NoticeError(f"packaged set wrong: unexpected={unexpected} missing={missing}")
    return sorted(planned)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("resources", type=Path, help="the bundle's Contents/Resources directory")
    ap.add_argument("--check-only", action="store_true", help="validate inputs, write nothing")
    ap.add_argument("--linked", type=Path, help="the app's Objects.LinkFileList: excluded packages must not be in it")
    ap.add_argument("--executable", type=Path, help="the built executable: excluded packages must not be loaded by it")
    args = ap.parse_args()
    try:
        if args.executable and not args.linked:
            raise NoticeError("--executable needs --linked")
        names = package(args.resources, args.check_only, args.linked, args.executable)
    except NoticeError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    verb = "validated" if args.check_only else "packaged"
    print(f"third-party notices: {verb} {len(names)} files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
