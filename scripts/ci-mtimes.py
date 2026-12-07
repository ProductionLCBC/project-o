#!/usr/bin/env python3
"""Project O — source timestamps carried across a cached .build, for CI.

A fresh checkout stamps every file with the moment of the checkout, so
Swift's incremental build sees every source as changed and compiles the
whole package again, whatever the cache holds. This script lets the cache
work: after a build it records each tracked file's blob id and timestamp,
and after the next checkout and the cache's restore it gives every file
whose blob id is unchanged its recorded timestamp back. Only the files that
really changed are then newer than the build, and only they, and what
depends on them, compile again.

  python3 -I scripts/ci-mtimes.py save [manifest]
      Records every tracked file's blob id and timestamp (nanoseconds) in
      the manifest, .build/ci-mtimes.json by default. Run after the build,
      before the cache is saved.

  python3 -I scripts/ci-mtimes.py restore [manifest]
      Gives every tracked file whose blob id matches the manifest its
      recorded timestamp. Without a manifest (no cache restored) it says so
      and does nothing. Run after the checkout and the cache's restore,
      before the build.

Run from the repository's root. Only the standard library; the manifest is
JSON with sorted keys, two-space indent, LF.
"""

import json
import os
import subprocess
import sys

DEFAULT_MANIFEST = os.path.join(".build", "ci-mtimes.json")


def tracked():
    """Yields (path, blob id) for every tracked file, as the index has them."""
    out = subprocess.run(
        ["git", "ls-files", "--stage", "-z"], check=True, capture_output=True
    ).stdout
    for entry in out.split(b"\0"):
        if not entry:
            continue
        meta, path = entry.split(b"\t", 1)
        mode, blob, _stage = meta.split()
        if mode == b"160000":  # a submodule has no file of its own
            continue
        yield os.fsdecode(path), blob.decode("ascii")


def save(manifest):
    files = {}
    for path, blob in tracked():
        try:
            files[path] = [blob, os.lstat(path).st_mtime_ns]
        except FileNotFoundError:  # deleted in the working tree
            continue
    os.makedirs(os.path.dirname(manifest) or ".", exist_ok=True)
    with open(manifest, "w", encoding="utf-8", newline="\n") as f:
        json.dump({"files": files}, f, indent=2, sort_keys=True)
        f.write("\n")
    print(f"ci-mtimes: recorded {len(files)} timestamps in {manifest}")


def restore(manifest):
    try:
        with open(manifest, encoding="utf-8") as f:
            recorded = json.load(f).get("files", {})
    except FileNotFoundError:
        print(f"ci-mtimes: no {manifest}, so no cached build; nothing restored")
        return
    except (OSError, ValueError) as error:
        print(f"ci-mtimes: {manifest} unreadable ({error}); nothing restored")
        return
    kept = changed = 0
    for path, blob in tracked():
        entry = recorded.get(path)
        if not (isinstance(entry, list) and len(entry) == 2 and entry[0] == blob):
            changed += 1
            continue
        try:
            os.utime(path, ns=(entry[1], entry[1]), follow_symlinks=False)
            kept += 1
        except (OSError, TypeError, ValueError):
            changed += 1
    print(
        f"ci-mtimes: {kept} files keep the cached build's timestamps; "
        f"{changed} changed or new since it"
    )


def main(argv):
    if len(argv) not in (2, 3) or argv[1] not in ("save", "restore"):
        print(__doc__, file=sys.stderr)
        return 2
    manifest = argv[2] if len(argv) == 3 else DEFAULT_MANIFEST
    (save if argv[1] == "save" else restore)(manifest)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
