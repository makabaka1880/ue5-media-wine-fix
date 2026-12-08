#!/usr/bin/env python3
"""Resolve GameHub bindings, game executables and prefixes from GameHub's own
manifests (read-only).

  discover.py list
  discover.py resolve [--game NAME | --exe PATH]

`resolve` prints shell-quoted assignments (GAME, EXE, PREFIX, CONTAINER) for
`eval` in the wrapper scripts. GameHub stores a binding per library title;
steam titles map through appmanifest_<AppID>.acf to their installdir, and the
binding's virtual container carries the prefix.
"""
import json
import os
import re
import shlex
import sys
from pathlib import Path

DATA = Path.home() / "Library/Application Support/com.gamemac.www"
ENGINE = DATA / "wine-engine/container"
STORE = DATA / "gamehub/game_container_store.json"
VCS = ENGINE / "wine_virtual_containers.json"
CS = ENGINE / "wine_containers.json"
REGISTRY = DATA / "steam-client/steam-library-registry.v1.json"


def fail(msg, code=2):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(code)


def load(path):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        fail(f"missing GameHub manifest: {path}")
    except json.JSONDecodeError as e:
        fail(f"unreadable GameHub manifest {path}: {e}")


def store():
    return load(STORE).get("bindings") or []


def acf_fields(path):
    text = path.read_text(errors="ignore")
    app = re.search(r'"appid"\s+"(\d+)"', text, re.I)
    inst = re.search(r'"installdir"\s+"([^"]+)"', text, re.I)
    return (app.group(1) if app else None,
            inst.group(1) if inst else None)


def library_roots():
    roots = set()
    for b in store():
        if b.get("platform") == "steam" and b.get("game_path"):
            roots.add(Path(b["game_path"]))
    try:
        for lib in load(REGISTRY).get("libraries", []):
            if lib.get("canonicalRoot"):
                roots.add(Path(lib["canonicalRoot"]))
    except SystemExit:
        pass
    return sorted(roots)


def find_manifest(app_id=None, installdir=None, steamapps_hint=None):
    dirs = []
    if steamapps_hint:
        dirs.append(Path(steamapps_hint))
    for root in library_roots():
        dirs.append(root / "steamapps")
    for sa in dirs:
        if not sa.is_dir():
            continue
        for acf in sorted(sa.glob("appmanifest_*.acf")):
            got_app, got_dir = acf_fields(acf)
            if app_id and got_app == str(app_id):
                return got_app, got_dir
            if installdir and got_dir and got_dir.lower() == installdir.lower():
                return got_app, got_dir
    return None, None


def find_exe(base):
    base = Path(base)
    if base.is_file():
        return base if base.suffix.lower() == ".exe" else None
    best = []
    for dirpath, dirnames, files in os.walk(base):
        rel = Path(dirpath).relative_to(base)
        if "Engine" in rel.parts or len(rel.parts) > 6:
            dirnames[:] = []
            continue
        for f in files:
            if f.endswith("-Win64-Shipping.exe"):
                best.append(Path(dirpath) / f)
    best.sort(key=lambda p: (len(p.parts), str(p)))
    return best[0] if best else None


def exe_for_binding(b):
    if b.get("platform") == "steam":
        app, inst = find_manifest(app_id=b.get("platform_app_id"))
        if not inst:
            return None
        return find_exe(Path(b["game_path"]) / "steamapps/common" / inst)
    path = Path(b.get("game_path") or "")
    return find_exe(path) if str(path) else None


def steam_parts(exe):
    """(installdir, steamapps path) when exe sits under steamapps/common/."""
    parts = exe.parts
    for i, p in enumerate(parts[:-1]):
        if p == "steamapps" and parts[i + 1:i + 2] == ("common",) and len(parts) > i + 2:
            return parts[i + 2], Path(*parts[:i + 2])
    return None, None


def binding_for_exe(exe):
    exe = Path(exe).resolve()
    installdir, hint = steam_parts(exe)
    if installdir:
        app, _ = find_manifest(installdir=installdir,
                               steamapps_hint=hint)
        if app:
            for b in store():
                if b.get("platform") == "steam" and str(b.get("platform_app_id")) == app:
                    return b
    for b in store():
        gp = Path(b.get("game_path") or "")
        if not str(gp):
            continue
        try:
            gp = gp.resolve()
        except OSError:
            continue
        if gp == exe or (gp.is_dir() and gp in exe.parents):
            return b
    return None


def binding_for_name(query):
    q = query.lower()
    matches = [b for b in store() if q in (b.get("game_name") or "").lower()]
    if len(matches) == 1:
        return matches[0]
    if not matches:
        fail(f"no GameHub title matches '{query}'")
    names = "\n  ".join(f"{b.get('game_name')} ({b.get('platform')})" for b in matches)
    fail(f"'{query}' is ambiguous:\n  {names}", 3)


def prefix_for(b):
    name = b.get("game_name")
    vc_id = str(b.get("virtual_container_id") or "0")
    vcs = load(VCS).get("virtual_containers") or {}
    vc = vcs.get(vc_id)
    if vc and vc.get("prefix_path") and (Path(vc["prefix_path"]) / "drive_c").is_dir():
        return Path(vc["prefix_path"]), b.get("virtual_container_id")
    cs = load(CS).get("containers") or {}
    base = cs.get(str(b.get("base_container_id")))
    if base and base.get("prefix_path") and (Path(base["prefix_path"]) / "drive_c").is_dir():
        return Path(base["prefix_path"]), b.get("base_container_id")
    if vc_id in ("0", "None"):
        fail(f"GameHub has no container for '{name}' yet "
             f"(virtual_container_id=0: reset or never launched).\n"
             f"       Launch the game once from GameHub, quit it, then rerun this command.")
    fail(f"no usable prefix for '{name}' "
         f"(virtual_container_id={vc_id}; container deleted or moved)")


def emit(**kw):
    for key, value in kw.items():
        if value is not None:
            print(f"{key}={shlex.quote(str(value))}")


def cmd_list():
    for b in store():
        exe = exe_for_binding(b) if b.get("game_name") else None
        print("\t".join([
            b.get("game_name") or "?",
            b.get("platform") or "?",
            str(b.get("platform_app_id") or "-"),
            str(b.get("virtual_container_id") or "-"),
            str(exe) if exe else "(exe not found: game moved or uninstalled)",
        ]))


def cmd_resolve(argv):
    game = exe = None
    i = 0
    while i < len(argv):
        if argv[i] == "--game" and i + 1 < len(argv):
            game = argv[i + 1]
            i += 2
        elif argv[i] == "--exe" and i + 1 < len(argv):
            exe = argv[i + 1]
            i += 2
        else:
            fail(f"unknown argument: {argv[i]}")
    if exe:
        path = Path(exe).expanduser().resolve()
        if not path.is_file():
            fail(f"no such exe: {path}")
        b = binding_for_exe(path)
        if not b:
            fail(f"{path} is not inside a GameHub-bound title; pass --game instead")
        found = path
    elif game:
        b = binding_for_name(game)
        found = exe_for_binding(b)
        if not found:
            fail(f"could not find a *-Win64-Shipping.exe for '{b.get('game_name')}'")
    else:
        bindings = store()
        if len(bindings) != 1:
            names = "\n  ".join(f"{x.get('game_name')} ({x.get('platform')})" for x in bindings)
            fail("pass --game or --exe; installed titles:\n  " + names)
        b = bindings[0]
        found = exe_for_binding(b)
        if not found:
            fail(f"could not find a *-Win64-Shipping.exe for '{b.get('game_name')}'")
    prefix, container = prefix_for(b)
    emit(GAME=b.get("game_name"), EXE=found, PREFIX=prefix, CONTAINER=container)


def main():
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print("usage: discover.py list | resolve [--game NAME] [--exe PATH]")
        sys.exit(0)
    if sys.argv[1] == "list":
        cmd_list()
    elif sys.argv[1] == "resolve":
        cmd_resolve(sys.argv[2:])
    else:
        fail(f"unknown command: {sys.argv[1]}")


if __name__ == "__main__":
    main()
