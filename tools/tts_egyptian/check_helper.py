#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Manifest and checks for one built Egyptian voice helper folder (`eghelper`).

    check_helper.py manifest --dir DIR --target TARGET --version VERSION
    check_helper.py verify --dir DIR --archive ARCHIVE --target TARGET \
        --version VERSION [--report FILE]

`verify` checks the folder against `manifest.json`, the archive digest and
size, the executable bits (POSIX targets), the lowest macOS version of every
Mach-O binary (macOS targets) and speaks one Egyptian sentence through the
built helper, failing when the sound is silent. Exit 0 only when every check
passes.
"""

import argparse
import array
import base64
import hashlib
import json
import math
import os
import queue
import struct
import subprocess
import sys
import threading
import tarfile

PROTOCOL = 1

# Lowest macOS version each target may carry in any Mach-O binary. onnxruntime
# 1.32.0 ships a macosx_14_0_arm64 wheel only, so arm64 cannot go below 14.0;
# the Intel build pins onnxruntime 1.23.2, whose x86_64 binaries carry minos
# 13.4. espeak-ng and the Python runtime are built for BUILD_FLOOR.
MACOS_FLOOR = {"macos-arm64": (14, 0, 0), "macos-x64": (13, 4, 0)}
BUILD_FLOOR = (12, 0, 0)
ARCH_CPU = {"macos-arm64": 0x0100000C, "macos-x64": 0x01000007}
ENTRY = {"windows-x64": "eghelper.exe"}
EXECUTABLES = {"windows-x64": ()}
DEFAULT_EXECUTABLES = ("eghelper", "_internal/espeak/src/espeak-ng")
# Top-folder files every archive must carry beside manifest.json, plus the
# espeak-ng fork's own licence files in licences/.
REQUIRED_FILES = (
    "LICENSE",
    "NOTICE",
    "licences/COPYING",
    "licences/COPYING.APACHE",
    "licences/COPYING.BSD2",
    "licences/COPYING.UCD",
)

SENTENCE = "\u0625\u0632\u064a\u0643 \u064a\u0627 \u0635\u0627\u062d\u0628\u064a\u060c \u0627\u0644\u0646\u0647\u0627\u0631\u062f\u0629 \u0627\u0644\u062c\u0648 \u062d\u0644\u0648 \u0641\u064a \u0627\u0644\u0642\u0627\u0647\u0631\u0629."
SAMPLE_RATE = 24000
MIN_SECONDS = 0.5
MIN_PEAK = 1000
MIN_RMS = 100


class CheckError(Exception):
    pass


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def target_entry(target):
    return ENTRY.get(target, "eghelper")


def target_executables(target):
    return EXECUTABLES.get(target, DEFAULT_EXECUTABLES)


def is_macos(target):
    return target.startswith("macos-")


def dir_files(root):
    found = {}
    for base, _dirs, names in os.walk(root):
        for name in names:
            full = os.path.join(base, name)
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            found[rel] = full
    return found


def build_manifest(root, target, version):
    files = []
    for rel in sorted(dir_files(root)):
        if rel == "manifest.json":
            continue
        full = os.path.join(root, rel)
        if os.path.islink(full):
            link = os.readlink(full)
            if os.path.isabs(link) or ".." in link.split("/"):
                raise CheckError(f"symlink leaves the package: {rel} -> {link}")
            files.append({"path": rel, "link": link})
            continue
        files.append({
            "path": rel,
            "size": os.path.getsize(full),
            "sha256": sha256_file(full),
        })
    return {
        "name": "eghelper",
        "version": version,
        "protocol": PROTOCOL,
        "target": target,
        "entry": target_entry(target),
        "executables": list(target_executables(target)),
        "files": files,
    }


def cmd_manifest(args):
    manifest = build_manifest(args.dir, args.target, args.version)
    path = os.path.join(args.dir, "manifest.json")
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, separators=(",", ":"), sort_keys=True)
        handle.write("\n")
    print(f"manifest: {len(manifest['files'])} files -> {path}")
    return 0


def decode_version(value):
    return ((value >> 16) & 0xFFFF, (value >> 8) & 0xFF, value & 0xFF)


def show_version(version):
    return f"{version[0]}.{version[1]}"


def _slice_minos(handle, offset):
    handle.seek(offset)
    magic = handle.read(4)
    header = {b"\xcf\xfa\xed\xfe": 32, b"\xce\xfa\xed\xfe": 28}.get(magic)
    if header is None:
        return None
    handle.seek(offset)
    head = handle.read(header)
    ncmds, sizeofcmds = struct.unpack("<II", head[16:24])
    handle.seek(offset + header)
    commands = handle.read(sizeofcmds)
    found = None
    pos = 0
    for _ in range(ncmds):
        if pos + 8 > len(commands):
            break
        cmd, cmdsize = struct.unpack("<II", commands[pos:pos + 8])
        if cmdsize < 8:
            break
        if cmd == 0x32 and pos + 24 <= len(commands):  # LC_BUILD_VERSION
            platform, minos, _sdk = struct.unpack("<III", commands[pos + 8:pos + 20])
            if platform == 1:  # PLATFORM_MACOS
                found = decode_version(minos)
        elif cmd == 0x24 and pos + 16 <= len(commands):  # LC_VERSION_MIN_MACOSX
            candidate = decode_version(struct.unpack("<I", commands[pos + 8:pos + 12])[0])
            if found is None or candidate > found:
                found = candidate
        pos += cmdsize
    return found


def macho_slices(path):
    """[(cputype, minos)] of the Mach-O slices of a file; [] when it is not Mach-O."""
    with open(path, "rb") as handle:
        head = handle.read(8)
        if len(head) < 8:
            return []
        big = struct.unpack(">I", head[:4])[0]
        if big in (0xCAFEBABE, 0xCAFEBABF):
            count = struct.unpack(">I", head[4:8])[0]
            entry = 20 if big == 0xCAFEBABE else 32
            slices = []
            handle.seek(8)
            for _ in range(count):
                raw = handle.read(entry)
                if entry == 20:
                    cpu, _sub, offset, _size, _align = struct.unpack(">iIIII", raw)
                else:
                    cpu, _sub, offset, _size, _align, _res = struct.unpack(">iIQQII", raw)
                slices.append((cpu, offset))
        elif head[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
            slices = [(struct.unpack("<i", head[4:8])[0], 0)]
        else:
            return []
        return [(cpu, _slice_minos(handle, offset)) for cpu, offset in slices]


def scan_macho(root, target):
    wanted = ARCH_CPU.get(target)
    binaries = []
    for rel, full in sorted(dir_files(root).items()):
        slices = macho_slices(full)
        if not slices:
            continue
        matching = [m for cpu, m in slices if cpu == wanted]
        if not matching:
            raise CheckError(f"{rel} has no Mach-O slice for {target}")
        if None in matching:
            raise CheckError(f"{rel} has no macOS minimum version for {target}")
        binaries.append((rel, max(matching)))
    return binaries


def speak(root, entry):
    """Run the helper, speak one sentence, and return its PCM statistics."""
    env = {"PATH": os.environ.get("PATH", ""), "LANG": "en_US.UTF-8"}
    if os.name == "nt":
        env["SYSTEMROOT"] = os.environ.get("SYSTEMROOT", r"C:\Windows")
    proc = subprocess.Popen([os.path.join(root, entry)], cwd=root, env=env,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE)
    lines = queue.Queue()

    def reader():
        try:
            for raw in proc.stdout:
                lines.put(raw)
        finally:
            lines.put(None)

    threading.Thread(target=reader, daemon=True).start()

    def frame(timeout):
        try:
            raw = lines.get(timeout=timeout)
        except queue.Empty:
            raise CheckError("helper stopped answering")
        if raw is None:
            raise CheckError("helper closed stdout: " + proc.stderr.read().decode("utf-8", "replace")[-400:])
        return json.loads(raw.decode("utf-8"))

    try:
        ready = frame(120)
        if ready.get("type") != "ready" or ready.get("protocol") != PROTOCOL:
            raise CheckError(f"unexpected greeting: {ready}")
        request = {"cmd": "speak", "id": 1, "text": SENTENCE, "voice": 0, "speed": 1.0}
        proc.stdin.write((json.dumps(request, ensure_ascii=False) + "\n").encode("utf-8"))
        proc.stdin.flush()
        pcm = bytearray()
        while True:
            message = frame(120)
            kind = message.get("type")
            if kind == "sound":
                pcm.extend(base64.b64decode(message["pcm"]))
            elif kind == "done":
                if message.get("cancelled"):
                    raise CheckError("helper cancelled the sentence")
                break
            elif kind == "error":
                raise CheckError(f"helper error {message.get('code')}: {message.get('message')}")
        proc.stdin.write(b'{"cmd":"quit"}\n')
        proc.stdin.flush()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    samples = array.array("h")
    samples.frombytes(bytes(pcm[: len(pcm) // 2 * 2]))
    if sys.byteorder == "big":
        samples.byteswap()
    if not samples:
        raise CheckError("helper produced no sound")
    peak = max(abs(value) for value in samples)
    rms = int(math.sqrt(sum(value * value for value in samples) / len(samples)))
    seconds = len(samples) / SAMPLE_RATE
    if seconds < MIN_SECONDS:
        raise CheckError(f"spoken sentence too short: {seconds:.2f} s")
    if peak < MIN_PEAK or rms < MIN_RMS:
        raise CheckError(f"spoken sentence is silent: peak {peak}, rms {rms}")
    return {"seconds": round(seconds, 3), "peak": peak, "rms": rms, "samples": len(samples)}


def verify_dir(root, manifest, target):
    files = dir_files(root)
    if "manifest.json" not in files:
        raise CheckError("manifest.json is missing")
    entry = target_entry(target)
    if entry not in files:
        raise CheckError(f"entry {entry} is missing")
    for rel in REQUIRED_FILES:
        if rel not in files:
            raise CheckError(f"required file is missing: {rel}")
    listed, links = {}, {}
    for item in manifest["files"]:
        rel = item["path"]
        listed[rel] = item
        full = files.get(rel)
        if full is None:
            raise CheckError(f"manifest file missing on disk: {rel}")
        if "link" in item:
            if not os.path.islink(full):
                raise CheckError(f"manifest link is not a symlink: {rel}")
            if os.readlink(full) != item["link"]:
                raise CheckError(f"symlink target changed: {rel}")
            resolved = os.path.realpath(full)
            if not resolved.startswith(os.path.realpath(root) + os.sep) or not os.path.exists(resolved):
                raise CheckError(f"symlink leaves the package or dangles: {rel}")
            links[rel] = item["link"]
            continue
        if os.path.islink(full):
            raise CheckError(f"unlisted symlink: {rel}")
        if os.path.getsize(full) != item["size"]:
            raise CheckError(f"size changed: {rel}")
        if sha256_file(full) != item["sha256"]:
            raise CheckError(f"digest changed: {rel}")
    extra = sorted(set(files) - set(listed) - {"manifest.json"})
    if extra:
        raise CheckError(f"files not in manifest: {extra[:3]}")
    modes = {}
    if target != "windows-x64":
        for rel in allowed_executables(target, manifest):
            full = os.path.join(root, rel)
            if not os.path.isfile(full):
                raise CheckError(f"executable missing: {rel}")
            mode = os.stat(full).st_mode & 0o777
            if mode & 0o111 == 0:
                raise CheckError(f"executable bit missing: {rel} ({mode:04o})")
            modes[rel] = f"{mode:04o}"
    return listed, links, modes


def allowed_executables(target, manifest):
    if target == "windows-x64":
        return ()
    return tuple(manifest.get("executables") or target_executables(target))


def verify_archive(archive, listed, links, target, manifest, manifest_digest):
    size = os.path.getsize(archive)
    digest = sha256_file(archive)
    prefix = "eghelper/"
    expected = {prefix + rel: item["sha256"] for rel, item in listed.items() if "link" not in item}
    expected[prefix + "manifest.json"] = manifest_digest
    expected_links = {prefix + rel: link for rel, link in links.items()}
    executable_members = {prefix + rel for rel in allowed_executables(target, manifest)}
    seen = set()
    with tarfile.open(archive, "r:gz") as tar:
        for member in tar.getmembers():
            name = member.name
            if name.startswith("/") or ".." in name.split("/"):
                raise CheckError(f"archive member escapes: {name}")
            if member.isdir():
                continue
            if member.issym():
                if name not in expected_links:
                    raise CheckError(f"archive symlink not in manifest: {name}")
                link = member.linkname
                if link != expected_links[name] or os.path.isabs(link) or ".." in link.split("/"):
                    raise CheckError(f"archive symlink target changed: {name} -> {link}")
                seen.add(name)
                continue
            if not member.isfile():
                raise CheckError(f"unexpected archive member type: {name}")
            if name not in expected:
                raise CheckError(f"archive member not in manifest: {name}")
            handle = tar.extractfile(member)
            digest_hasher = hashlib.sha256()
            for chunk in iter(lambda: handle.read(1 << 20), b""):
                digest_hasher.update(chunk)
            if digest_hasher.hexdigest() != expected[name]:
                raise CheckError(f"archive member digest changed: {name}")
            if name in executable_members and member.mode & 0o111 == 0:
                raise CheckError(f"archive executable bit missing: {name} ({member.mode:04o})")
            seen.add(name)
    missing = sorted((set(expected) | set(expected_links)) - seen)
    if missing:
        raise CheckError(f"archive is missing members: {missing[:3]}")
    return {"name": os.path.basename(archive), "sha256": digest, "size": size,
            "members": len(seen)}


def cmd_verify(args):
    root = os.path.abspath(args.dir)
    manifest_path = os.path.join(root, "manifest.json")
    if not os.path.isfile(manifest_path):
        raise CheckError("manifest.json is missing; run `manifest` first")
    with open(manifest_path, "rb") as handle:
        manifest_bytes = handle.read()
    manifest = json.loads(manifest_bytes)
    if manifest.get("target") != args.target:
        raise CheckError(f"manifest target {manifest.get('target')} is not {args.target}")
    if manifest.get("version") != args.version:
        raise CheckError(f"manifest version {manifest.get('version')} is not {args.version}")
    listed, links, modes = verify_dir(root, manifest, args.target)
    total = sum(item.get("size", 0) for item in listed.values())
    print(f"files: {len(listed) - len(links)} regular + {len(links)} symlinks, {total} bytes, modes {modes or 'n/a'}")
    archive = verify_archive(os.path.abspath(args.archive), listed, links, args.target,
                             manifest, hashlib.sha256(manifest_bytes).hexdigest())
    print(f"archive: {archive['name']} {archive['size']} bytes sha256 {archive['sha256']}")

    report = {"target": args.target, "version": args.version, "files": len(listed),
              "symlinks": len(links), "archive": archive, "modes": modes}
    if is_macos(args.target):
        binaries = scan_macho(root, args.target)
        if not binaries:
            raise CheckError("no Mach-O binary found")
        top_rel, top = max(binaries, key=lambda item: item[1])
        floor = MACOS_FLOOR[args.target]
        if top > floor:
            raise CheckError(f"{top_rel} needs macOS {show_version(top)}, above the {show_version(floor)} floor")
        above = [f"{rel} {show_version(version)}" for rel, version in binaries if version > BUILD_FLOOR]
        print(f"macos floor: {show_version(top)} over {len(binaries)} Mach-O binaries "
              f"(target floor {show_version(floor)}, build floor {show_version(BUILD_FLOOR)}; "
              f"above build floor: {len(above)})")
        for line in above:
            print(f"  above build floor: {line}")
        report["macos"] = {"floor": show_version(top), "binaries": len(binaries),
                           "above_build_floor": above}
    else:
        print("macos floor: n/a (not a macOS target)")

    speech = speak(root, manifest["entry"])
    print(f"speech: {speech['seconds']} s, peak {speech['peak']}, rms {speech['rms']}")
    report["speech"] = speech
    if args.report:
        with open(args.report, "w", encoding="utf-8") as handle:
            json.dump(report, handle, indent=1, sort_keys=True)
            handle.write("\n")
        print(f"report: {args.report}")
    print("OK")
    return 0


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    manifest = sub.add_parser("manifest")
    manifest.add_argument("--dir", required=True)
    manifest.add_argument("--target", required=True)
    manifest.add_argument("--version", required=True)
    manifest.set_defaults(run=cmd_manifest)
    verify = sub.add_parser("verify")
    verify.add_argument("--dir", required=True)
    verify.add_argument("--archive", required=True)
    verify.add_argument("--target", required=True)
    verify.add_argument("--version", required=True)
    verify.add_argument("--report")
    verify.set_defaults(run=cmd_verify)
    args = parser.parse_args(argv)
    try:
        return args.run(args)
    except CheckError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
