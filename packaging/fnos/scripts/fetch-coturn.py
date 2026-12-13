#!/usr/bin/env python3
"""Fetch a self-contained musl Coturn runtime for building the fnOS package.

The bundle contains turnserver plus the musl loader and every shared library it
needs, so the app does not depend on the NAS distribution's glibc or packages.
"""
import argparse
import io
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request

BASE = "https://dl-cdn.alpinelinux.org/alpine/v3.20"
ARCHES = {"amd64": "x86_64", "arm64": "aarch64"}


def load_index(arch):
    packages, providers = {}, {}
    for repo in ("main", "community"):
        url = "%s/%s/%s/APKINDEX.tar.gz" % (BASE, repo, arch)
        raw = urllib.request.urlopen(url, timeout=120).read()
        with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as tar:
            text = tar.extractfile("APKINDEX").read().decode()
        for block in text.split("\n\n"):
            fields = {}
            for line in block.splitlines():
                if len(line) > 2 and line[1] == ":":
                    fields.setdefault(line[0], []).append(line[2:])
            name = fields.get("P", [""])[0]
            if not name:
                continue
            packages[name] = {
                "name": name,
                "version": fields.get("V", [""])[0],
                "repo": repo,
                "deps": (fields.get("D", [""])[0] or "").split(),
            }
            for line in fields.get("p", []):
                for token in line.split():
                    if token.startswith("so:"):
                        providers[token[3:].split("=")[0]] = name
    return packages, providers


def resolve(packages, providers, root="coturn"):
    chosen, queue = {}, [root]
    while queue:
        name = queue.pop()
        if name in chosen or name not in packages:
            continue
        pkg = packages[name]
        chosen[name] = pkg
        for dep in pkg["deps"]:
            if dep.startswith("so:"):
                target = providers.get(dep[3:].split("=")[0])
            elif dep.startswith(("cmd:", "/")):
                target = None
            else:
                target = re.split(r"[<>=~]", dep)[0]
            if target in packages:
                queue.append(target)
    return chosen


def download(arch, pkg, dest):
    url = "%s/%s/%s/%s-%s.apk" % (BASE, pkg["repo"], arch, pkg["name"], pkg["version"])
    out = os.path.join(dest, os.path.basename(url))
    if not os.path.exists(out):
        with urllib.request.urlopen(url, timeout=180) as src, open(out, "wb") as fh:
            fh.write(src.read())
    return out


def copy_libs(root, lib_dir):
    os.makedirs(lib_dir, exist_ok=True)
    for base, _, files in os.walk(root):
        for name in files:
            if ".so" not in name:
                continue
            src = os.path.join(base, name)
            dst = os.path.join(lib_dir, name)
            if os.path.lexists(dst):
                continue
            if os.path.islink(src):
                os.symlink(os.readlink(src), dst)
            else:
                shutil.copy2(src, dst)
    for name in os.listdir(lib_dir):
        if name.startswith("ld-musl-") and not os.path.islink(os.path.join(lib_dir, name)):
            os.chmod(os.path.join(lib_dir, name), 0o755)


def verify(bin_path, lib_dir):
    loader = None
    for name in os.listdir(lib_dir):
        if name.startswith("ld-musl-"):
            loader = os.path.join(lib_dir, name)
            break
    if not loader:
        raise SystemExit("no musl loader found")
    subprocess.run([loader, "--library-path", lib_dir, bin_path, "--version"], check=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--arch", required=True, choices=sorted(ARCHES))
    parser.add_argument("--dest", required=True)
    args = parser.parse_args()

    alpine_arch = ARCHES[args.arch]
    packages, providers = load_index(alpine_arch)
    chosen = resolve(packages, providers)

    with tempfile.TemporaryDirectory() as tmp:
        for pkg in chosen.values():
            apk = download(alpine_arch, pkg, tmp)
            with tarfile.open(apk, mode="r:gz") as tar:
                tar.extractall(tmp, filter="data")

        os.makedirs(os.path.join(args.dest, "bin"), exist_ok=True)
        lib_dir = os.path.join(args.dest, "lib")
        shutil.copy2(os.path.join(tmp, "usr", "bin", "turnserver"), os.path.join(args.dest, "bin", "turnserver"))
        os.chmod(os.path.join(args.dest, "bin", "turnserver"), 0o755)
        copy_libs(tmp, lib_dir)

    if args.arch == "amd64" and os.uname().machine == "x86_64":
        verify(os.path.join(args.dest, "bin", "turnserver"), os.path.join(args.dest, "lib"))
    if args.arch == "arm64" and os.uname().machine == "aarch64":
        verify(os.path.join(args.dest, "bin", "turnserver"), os.path.join(args.dest, "lib"))
    print("coturn runtime ready: %s" % args.dest)


if __name__ == "__main__":
    sys.exit(main())
