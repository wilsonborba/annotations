#!/usr/bin/env python3
"""Ensure Dart native-asset frameworks in Annotations.app support macOS 12.0 Monterey.

Upstream Flutter hardcodes targetMacOSVersion = 13 for Dart native hooks
(flutter/flutter#145104), causing objective_c.framework and sqlite3.framework
to tag LC_BUILD_VERSION minos = 13.0 even when MACOSX_DEPLOYMENT_TARGET = 12.0.
This script genuinely recompiles objective_c from source with -mmacos-version-min=12.0
and lowers the pure-POSIX sqlite3 prebuilt dylib header after verifying it only
links libSystem.B.dylib and contains no macOS 13+ objc_msgSend$ stubs.
"""
from __future__ import annotations

from pathlib import Path
import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.parse


MIN_VERSION = "12.0"
MIN_TUPLE = (12, 0, 0)


def run(cmd: list[str], cwd: Path | None = None) -> str:
    proc = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(
            f"Command failed ({proc.returncode}): {' '.join(cmd)}\n"
            f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"
        )
    return proc.stdout


def parse_version(raw: str) -> tuple[int, ...]:
    parts = [int(p) for p in raw.split(".")]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts[:3])


def find_package_root(repo_root: Path, package_name: str) -> Path:
    candidates = [
        repo_root / ".dart_tool" / "package_config.json",
        repo_root / "apps" / "local" / ".dart_tool" / "package_config.json",
    ]
    for cfg_path in candidates:
        if not cfg_path.is_file():
            continue
        cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
        for entry in cfg.get("packages", []):
            if entry.get("name") == package_name:
                root_uri = entry["rootUri"]
                if root_uri.startswith("file://"):
                    return Path(urllib.parse.unquote(urllib.parse.urlparse(root_uri).path))
                return (cfg_path.parent / root_uri).resolve()
    raise RuntimeError(f"Package '{package_name}' not found in package_config.json")


def normalize_framework_plists(framework_dir: Path) -> None:
    for plist_path in framework_dir.rglob("Info.plist"):
        if plist_path.is_symlink() or not plist_path.is_file():
            continue
        data = plistlib.loads(plist_path.read_bytes())
        changed = False
        for key in ("LSMinimumSystemVersion", "MinimumOSVersion"):
            val = data.get(key)
            if isinstance(val, str) and parse_version(val) > MIN_TUPLE:
                data[key] = MIN_VERSION
                changed = True
        if changed:
            plist_path.write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_XML))


def rebuild_objective_c(app: Path, repo_root: Path) -> None:
    fw_dir = app / "Contents" / "Frameworks" / "objective_c.framework"
    target_bin = fw_dir / "Versions" / "A" / "objective_c"
    if not target_bin.is_file():
        return

    pkg_root = find_package_root(repo_root, "objective_c")
    src_dir = pkg_root / "src"
    c_files = sorted(src_dir.rglob("*.c"))
    m_files = sorted(src_dir.rglob("*.m"))
    if not c_files and not m_files:
        raise RuntimeError(f"No source files found under {src_dir}")

    sdk_path = run(["xcrun", "--show-sdk-path", "--sdk", "macosx"]).strip()
    clang = run(["xcrun", "--find", "clang"]).strip()

    with tempfile.TemporaryDirectory(prefix="asodya_objc_monterey_") as tmp_str:
        tmp = Path(tmp_str)
        slices: list[Path] = []
        for arch, triple in (("arm64", "arm64-apple-darwin"), ("x86_64", "x86_64-apple-darwin")):
            arch_dir = tmp / arch
            arch_dir.mkdir(parents=True, exist_ok=True)
            objs: list[str] = []
            base_flags = [
                "-isysroot",
                sdk_path,
                "-target",
                triple,
                f"-mmacos-version-min={MIN_VERSION}",
                "-c",
                "-fpic",
                "-gline-tables-only",
                "-I",
                str(src_dir),
            ]
            for src in c_files:
                obj = arch_dir / f"{src.stem}.c.o"
                run([clang, *base_flags, str(src), "-o", str(obj)])
                objs.append(str(obj))
            for src in m_files:
                obj = arch_dir / f"{src.stem}.m.o"
                run(
                    [
                        clang,
                        *base_flags,
                        "-x",
                        "objective-c",
                        "-fobjc-arc",
                        str(src),
                        "-o",
                        str(obj),
                    ]
                )
                objs.append(str(obj))
            slice_out = arch_dir / "objective_c"
            run(
                [
                    clang,
                    "-shared",
                    "-Wl,-encryptable",
                    "-undefined",
                    "dynamic_lookup",
                    "-isysroot",
                    sdk_path,
                    "-target",
                    triple,
                    f"-mmacos-version-min={MIN_VERSION}",
                    "-install_name",
                    "@rpath/objective_c.framework/objective_c",
                    *objs,
                    "-o",
                    str(slice_out),
                ]
            )
            slices.append(slice_out)

        fat_out = tmp / "objective_c.universal"
        run(["lipo", "-create", *(str(s) for s in slices), "-output", str(fat_out)])
        shutil.copy2(fat_out, target_bin)

    normalize_framework_plists(fw_dir)
    run(["codesign", "--force", "--sign", "-", str(fw_dir)])


def lower_sqlite3_minos(app: Path) -> None:
    fw_dir = app / "Contents" / "Frameworks" / "sqlite3.framework"
    target_bin = fw_dir / "Versions" / "A" / "sqlite3"
    if not target_bin.is_file():
        return

    deps = run(["otool", "-L", str(target_bin)]).splitlines()[1:]
    for line in deps:
        dep = line.strip().split(" ", 1)[0]
        if dep and not dep.startswith("@rpath/") and dep != "/usr/lib/libSystem.B.dylib":
            raise RuntimeError(f"Unexpected sqlite3 dependency for Monterey downgrade: {dep}")

    arches = run(["lipo", "-archs", str(target_bin)]).strip().split()
    for arch in arches:
        syms = run(["nm", "-u", "-arch", arch, str(target_bin)]).splitlines()
        bad = [s.strip() for s in syms if "msgSend$" in s]
        if bad:
            raise RuntimeError(f"sqlite3 ({arch}) contains macOS 13+ stubs: {bad[:5]}")

    with tempfile.TemporaryDirectory(prefix="asodya_sqlite_monterey_") as tmp_str:
        tmp = Path(tmp_str)
        slices: list[Path] = []
        for arch in arches:
            thin = tmp / f"sqlite3.{arch}"
            if len(arches) > 1:
                run(["lipo", str(target_bin), "-thin", arch, "-output", str(thin)])
            else:
                shutil.copy2(target_bin, thin)

            otool_out = run(["otool", "-l", str(thin)])
            minos_m = re.search(r"\bminos\s+([0-9.]+)", otool_out)
            sdk_m = re.search(r"\bsdk\s+([0-9.]+)", otool_out)
            if minos_m and parse_version(minos_m.group(1)) > MIN_TUPLE:
                sdk_ver = sdk_m.group(1) if sdk_m else "15.0"
                patched = tmp / f"sqlite3.{arch}.patched"
                run(
                    [
                        "vtool",
                        "-set-build-version",
                        "macos",
                        MIN_VERSION,
                        sdk_ver,
                        "-replace",
                        "-output",
                        str(patched),
                        str(thin),
                    ]
                )
                slices.append(patched)
            else:
                slices.append(thin)

        fat_out = tmp / "sqlite3.universal"
        if len(slices) > 1:
            run(["lipo", "-create", *(str(s) for s in slices), "-output", str(fat_out)])
        else:
            shutil.copy2(slices[0], fat_out)
        shutil.copy2(fat_out, target_bin)

    normalize_framework_plists(fw_dir)
    run(["codesign", "--force", "--sign", "-", str(fw_dir)])


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit("Usage: ensure_macos_monterey_compat.py <Annotations.app> <repo_root>")
    app = Path(sys.argv[1]).resolve()
    repo_root = Path(sys.argv[2]).resolve()
    rebuild_objective_c(app, repo_root)
    lower_sqlite3_minos(app)
    run(["codesign", "--force", "--deep", "--sign", "-", str(app)])
    print("Monterey 12.0 native-asset framework normalization complete.")


if __name__ == "__main__":
    main()
