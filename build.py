#!/usr/bin/env python3
"""
build.py - Pockimusi Build Script
Packages the pockimusi sources into pockimusi/Pockimusi.love.

Optionally bundles cross-compiled native DSP libraries under libs/<os>-<arch>/
inside the .love archive (extracted on demand to LÖVE's save directory by
src/synth/backend_native.lua):

    python3 build.py --native-libs native/zig-out/libs

--bytecode also packs every module (but conf.lua) precompiled by LuaJIT
under bc/, which src/bytecode.lua loads instead of parsing the source (much
faster on the handheld). The sources stay in, for runtimes that can't read it.

    python3 build.py --native-libs native/zig-out/libs --bytecode
"""
import argparse
import hashlib
import os
import shutil
import subprocess
import tempfile
import zipfile

# Top-level files packed besides every .lua under src/ and everything in assets/
ROOT_FILES = ["main.lua", "conf.lua", "controls.gptk"]
ASSET_DIR = "assets"   # fonts (with their licences)

NATIVE_PLATFORMS = (
    "linux-x86_64",
    "linux-aarch64",
    "windows-x64",
    "macos-x86_64",
    "macos-aarch64",
    "android-aarch64",
)
NATIVE_EXTS = (".so", ".dll", ".dylib")


def collect_files(source_dir):
    """Every top-level runtime file, every .lua file under src/ and every file under assets/, sorted."""
    src_files = []
    for dirpath, _, filenames in os.walk(os.path.join(source_dir, "src")):
        for name in filenames:
            if name.endswith(".lua"):
                full = os.path.join(dirpath, name)
                src_files.append(os.path.relpath(full, source_dir).replace(os.sep, "/"))
    for dirpath, _, filenames in os.walk(os.path.join(source_dir, ASSET_DIR)):
        for name in filenames:
            full = os.path.join(dirpath, name)
            src_files.append(os.path.relpath(full, source_dir).replace(os.sep, "/"))
    return ROOT_FILES + sorted(src_files)


def collect_native_libs(native_libs_dir):
    """Collect (arcname, full_path, sha256_prefix, size) for each supported platform lib."""
    found = []
    if not native_libs_dir or not os.path.isdir(native_libs_dir):
        return found
    for plat in NATIVE_PLATFORMS:
        plat_dir = os.path.join(native_libs_dir, plat)
        if not os.path.isdir(plat_dir):
            continue
        for name in sorted(os.listdir(plat_dir)):
            if not name.endswith(NATIVE_EXTS):
                continue
            full = os.path.join(plat_dir, name)
            if not os.path.isfile(full):
                continue
            with open(full, "rb") as f:
                digest = hashlib.sha256(f.read()).hexdigest()[:16]
            arcname = f"libs/{plat}/{name}"
            found.append((arcname, full, digest, os.path.getsize(full)))
    return found


def compile_bytecode(source_dir, lua_files, luajit):
    """[(arcname, bytes)] for bc/: each file compiled with `luajit -b -g`
    (debug info kept, so errors still name the file and line), plus
    bc/VERSION, the LuaJIT that compiled them."""
    exe = shutil.which(luajit) or luajit
    version = subprocess.run([exe, "-e", "io.write(jit.version)"], check=True,
                             capture_output=True, text=True).stdout.strip()
    out = []
    with tempfile.TemporaryDirectory() as tmp:
        for i, rel_path in enumerate(lua_files):
            dest = os.path.join(tmp, f"{i}.raw")
            # run from source_dir so the chunk name is "@src/...", as LÖVE names it
            subprocess.run([exe, "-b", "-g", "-t", "raw", rel_path, dest], check=True, cwd=source_dir)
            with open(dest, "rb") as f:
                out.append((f"bc/{rel_path}", f.read()))
    out.append(("bc/VERSION", (version + "\n").encode()))
    return out


def build(native_libs_dir=None, luajit=None, output_path=None):
    script_dir = os.path.dirname(os.path.abspath(__file__))
    source_dir = os.path.join(script_dir, "pockimusi")
    output_love = os.path.abspath(output_path) if output_path else os.path.join(source_dir, "Pockimusi.love")
    os.makedirs(os.path.dirname(output_love), exist_ok=True)

    files_to_pack = collect_files(source_dir)
    native_libs = collect_native_libs(native_libs_dir)
    if native_libs_dir and not native_libs:
        raise FileNotFoundError(f"No native DSP libraries found under --native-libs directory: {native_libs_dir}")

    print(f"Building {output_love}...")
    temp_zip = output_love + ".tmp"
    with zipfile.ZipFile(temp_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for rel_path in files_to_pack:
            full_path = os.path.join(source_dir, rel_path)
            if not os.path.exists(full_path):
                raise FileNotFoundError(f"Missing file: {full_path}")
            zf.write(full_path, arcname=rel_path)
            print(f"  + {rel_path} ({os.path.getsize(full_path)} bytes)")

        if luajit:
            lua_files = [p for p in files_to_pack if p.endswith(".lua") and p != "conf.lua"]
            total = 0
            for arcname, data in compile_bytecode(source_dir, lua_files, luajit):
                zf.writestr(arcname, data)
                total += len(data)
            print(f"  + bc/ ({len(lua_files)} modules precompiled, {total} bytes)")

        if native_libs:
            manifest_lines = []
            for arcname, full_path, digest, size in native_libs:
                zf.write(full_path, arcname=arcname)
                manifest_lines.append(f"{arcname}={size}:{digest}")
                print(f"  + {arcname} ({size} bytes, sha256:{digest})")
            manifest_body = "\n".join(manifest_lines) + "\n"
            zf.writestr("libs/manifest.txt", manifest_body)
            print(f"  + libs/manifest.txt ({len(manifest_body)} bytes)")

    os.replace(temp_zip, output_love)
    print(f"Successfully generated Pockimusi.love ({os.path.getsize(output_love)} bytes)")


def main():
    parser = argparse.ArgumentParser(description="Package Pockimusi.love")
    parser.add_argument(
        "--native-libs",
        default=None,
        help="Directory containing <os>-<arch>/ native DSP libraries (e.g. native/zig-out/libs)",
    )
    parser.add_argument(
        "--bytecode",
        nargs="?",
        const="luajit",
        default=None,
        metavar="LUAJIT",
        help="Also pack LuaJIT bytecode under bc/ (compiled with LUAJIT, default: luajit in PATH)",
    )
    parser.add_argument(
        "--output",
        default=None,
        help="Destination path for the .love archive (default: pockimusi/Pockimusi.love)",
    )
    args = parser.parse_args()
    build(native_libs_dir=args.native_libs, luajit=args.bytecode, output_path=args.output)


if __name__ == "__main__":
    main()
