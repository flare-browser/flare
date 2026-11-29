#!/usr/bin/env python3
"""Symbolicate a macOS .ips crash report.

Usage: Tools/symbolize-crash.py CRASH.ips [--symbols DIR ...] [--cef-root PATH]

Symbol files (*.dSYM or Mach-O) are matched to the report's images by UUID.
Defaults: build/app/symbols and build/releases/symbols-* in the repo; the
unstripped CEF framework comes from --cef-root or $CEF_ROOT.
"""
import argparse, glob, json, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CEF_BIN = "Release/Chromium Embedded Framework.framework/Chromium Embedded Framework"


def norm(u):
    return str(u).replace("-", "").lower()


def uuids(path):
    r = subprocess.run(["dwarfdump", "--uuid", path], capture_output=True, text=True)
    out = {}
    for line in r.stdout.splitlines():
        p = line.split()
        if len(p) >= 4 and p[0] == "UUID:":
            out.setdefault(norm(p[1]), path)
    return out


def find_symbols(dirs, cef_root):
    found = {}
    for d in dirs:
        for dp, dn, fn in os.walk(d):
            for n in list(dn):
                if n.endswith(".dSYM"):
                    dn.remove(n)
                    for f in glob.glob(os.path.join(dp, n, "Contents/Resources/DWARF/*")):
                        found.update(uuids(f))
            for n in fn:
                p = os.path.join(dp, n)
                if os.access(p, os.R_OK) and not n.startswith("."):
                    found.update(uuids(p))
    if cef_root:
        p = os.path.join(cef_root, CEF_BIN)
        if os.path.isfile(p):
            found.update(uuids(p))
    return found


def load(path):
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().split("\n", 1)
        header = json.loads(lines[0])
        body = json.loads(lines[1])
        if not isinstance(body, dict) or "threads" not in body:
            raise ValueError("no threads")
        return header, body
    except (OSError, ValueError, IndexError) as e:
        sys.exit(f"error: {path} is not a macOS .ips crash report ({e})")


def main():
    ap = argparse.ArgumentParser(description="Symbolicate a macOS .ips crash report.")
    ap.add_argument("ips")
    ap.add_argument("--symbols", action="append", default=[])
    ap.add_argument("--cef-root", default=os.environ.get("CEF_ROOT"))
    a = ap.parse_args()
    header, body = load(a.ips)
    dirs = a.symbols or [os.path.join(ROOT, "build/app/symbols")] + sorted(glob.glob(os.path.join(ROOT, "build/releases/symbols-*")))
    syms = find_symbols([d for d in dirs if os.path.isdir(d)], a.cef_root)
    images = body.get("usedImages") or []
    threads = body.get("threads") or []

    # Gather addresses per image, then one atos call per matched image.
    want = {}
    for t in threads:
        for f in t.get("frames") or []:
            i = f.get("imageIndex")
            if isinstance(i, int) and 0 <= i < len(images) and "imageOffset" in f:
                want.setdefault(i, set()).add(images[i].get("base", 0) + f["imageOffset"])
    resolved = {}
    for i, addrs in want.items():
        img = images[i]
        sf = syms.get(norm(img.get("uuid", "")))
        if not sf:
            continue
        addrs = sorted(addrs)
        r = subprocess.run(["atos", "-o", sf, "-arch", "arm64", "-l", hex(img.get("base", 0))] + [hex(x) for x in addrs],
                           capture_output=True, text=True)
        res = r.stdout.splitlines()
        if len(res) == len(addrs):
            resolved[i] = dict(zip(addrs, res))

    exc = body.get("exception") or {}
    term = body.get("termination") or {}
    print("%s %s  %s %s  %s" % (body.get("procName") or header.get("app_name", "?"),
          header.get("app_version", "?"), exc.get("type", "?"), exc.get("signal", ""),
          term.get("indicator") or term.get("reason") or ""))
    warned = set()
    order = sorted(range(len(threads)), key=lambda k: not threads[k].get("triggered"))
    for k in order:
        t = threads[k]
        label = " ".join(x for x in ["Thread %d" % k, t.get("name") and "'%s'" % t["name"],
                                     t.get("queue") and "(%s)" % t["queue"],
                                     "CRASHED" if t.get("triggered") else ""] if x)
        print("\n" + label)
        for n, f in enumerate(t.get("frames") or []):
            i = f.get("imageIndex")
            img = images[i] if isinstance(i, int) and 0 <= i < len(images) else {}
            name = img.get("name", "?")
            text = f.get("symbol", "")
            if i in resolved and "imageOffset" in f:
                text = resolved[i].get(img.get("base", 0) + f["imageOffset"], text)
            elif i not in warned and img and "imageOffset" in f:
                warned.add(i)
                print("  (no symbols for %s %s)" % (name, img.get("uuid", "?")))
            print("%-4d %-28s %s" % (n, name, text or hex(f.get("imageOffset", 0))))


main()
