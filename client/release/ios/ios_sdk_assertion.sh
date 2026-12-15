#!/bin/bash
#
# Shared App Store SDK assertion for built iOS release artifacts.
#
# `build_signed_ipa.sh` calls this before it uploads the artifact, and
# `upload_ipa.sh` calls it before it invokes `xcrun altool`, because the shared
# upload path also serves a release artifact it did not build itself. The
# requirement values are owned by `sdk-requirement.txt`; a missing or weaker
# `DTXcode`/`DTSDKName` pair fails with `::error::` so Apple's ITMS-90725 gate
# stops the run instead of a delivery notice.
#
# Usage from a script in this directory:
#   . "$script_dir/ios_sdk_assertion.sh"
#   verify_ios_sdk "$app"
set -euo pipefail

ios_sdk_release_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ios_sdk_requirement_file="${IOS_SDK_REQUIREMENT_FILE:-$ios_sdk_release_dir/sdk-requirement.txt}"

verify_ios_sdk() {
  local app="${1:-}"
  local info="${app}/Info.plist"
  python3 - "$info" "$ios_sdk_requirement_file" <<'PY'
import os
import plistlib
import re
import sys


def fail(message):
    print(f"::error::iOS IPA SDK verification failed: {message}", file=sys.stderr)
    sys.exit(1)


info_path, requirement_path = sys.argv[1:3]

if not os.path.isfile(requirement_path):
    fail(f"missing requirement file {requirement_path}")

requirements = {}
try:
    with open(requirement_path, "r", encoding="utf-8") as handle:
        for raw in handle:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if "=" not in line:
                fail(f"malformed requirement line in {requirement_path}: {line!r}")
            key, value = line.split("=", 1)
            requirements[key.strip()] = value.strip()
except OSError as exc:
    fail(f"cannot read {requirement_path}: {exc}")

try:
    minimum_dtxcode = int(requirements["MIN_DTXCODE"])
    minimum_sdk_major = int(requirements["MIN_IOS_SDK_MAJOR"])
except (KeyError, ValueError):
    fail(f"{requirement_path} must declare integer MIN_DTXCODE and MIN_IOS_SDK_MAJOR")

if not os.path.isfile(info_path):
    fail(f"missing app Info.plist at {info_path}")
try:
    with open(info_path, "rb") as handle:
        info = plistlib.load(handle)
except Exception as exc:
    fail(f"cannot read {info_path}: {exc}")
if not isinstance(info, dict):
    fail(f"{info_path} is not a property-list dictionary")

failures = []

raw_dtxcode = info.get("DTXcode")
if raw_dtxcode is None or str(raw_dtxcode).strip() == "":
    failures.append("DTXcode is missing")
else:
    try:
        dtxcode = int(str(raw_dtxcode).strip())
    except ValueError:
        failures.append(f"DTXcode '{raw_dtxcode}' is not an integer")
    else:
        if dtxcode < minimum_dtxcode:
            failures.append(f"DTXcode {dtxcode} is below required {minimum_dtxcode}")

sdk_name = str(info.get("DTSDKName") or "").strip()
if not sdk_name:
    failures.append("DTSDKName is missing")
else:
    match = re.fullmatch(r"iphoneos([0-9]+)(\.[0-9]+)*", sdk_name)
    if not match:
        failures.append(f"DTSDKName '{sdk_name}' is not an iphoneos SDK name")
    else:
        sdk_major = int(match.group(1))
        if sdk_major < minimum_sdk_major:
            failures.append(
                f"DTSDKName '{sdk_name}' has iOS SDK major {sdk_major}, "
                f"below required {minimum_sdk_major}"
            )

if failures:
    for failure in failures:
        print(
            f"::error::iOS IPA SDK verification failed: {failure}",
            file=sys.stderr,
        )
    sys.exit(1)

print(f"Verified iOS SDK: DTXcode={dtxcode} DTSDKName={sdk_name}")
PY
}
