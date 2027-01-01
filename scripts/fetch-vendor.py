import argparse
import hashlib
import logging
import json
import os
import platform
import subprocess
import time


def get_platform():
    # Allow forcing the target platform so we can fetch e.g. an armv7l build
    # while running on an x86_64 host (cross-compilation).
    forced = os.environ.get("PYAV_VENDOR_PLATFORM")
    if forced:
        return forced

    system = platform.system()
    machine = platform.machine().lower()
    is_arm64 = machine in {"arm64", "aarch64"}
    if system == "Linux":
        prefix = "manylinux-" if platform.libc_ver()[0] == "glibc" else "musllinux-"
        return prefix + machine
    elif system == "Darwin":
        return "macos-arm64" if is_arm64 else "macos-x86_64"
    elif system == "Windows":
        return "windows-aarch64" if is_arm64 else "windows-x86_64"
    else:
        return "unknown"


def get_sha256(path):
    with open(path, "rb") as fp:
        return hashlib.file_digest(fp, "sha256").hexdigest()


parser = argparse.ArgumentParser(description="Fetch and extract tarballs")
parser.add_argument("destination_dir")
parser.add_argument("--cache-dir", default="tarballs")
parser.add_argument("--config-file", default=os.path.splitext(__file__)[0] + ".json")
args = parser.parse_args()
logging.basicConfig(level=logging.INFO)

with open(args.config_file) as fp:
    config = json.load(fp)

# ensure destination directory exists
logging.info(f"Creating directory {args.destination_dir}")
if not os.path.exists(args.destination_dir):
    os.makedirs(args.destination_dir)

target = get_platform()
tarball_url = config["url"].replace("{platform}", target)
expected_sha256 = config["sha256"].get(target)
if expected_sha256 is None:
    raise SystemExit(f"{args.config_file} has no SHA-256 for {target}")

# Download the tarball. Its name is the same in every release, so a cached file
# may come from another one.
tarball_name = tarball_url.split("/")[-1]
tarball_file = os.path.join(args.cache_dir, tarball_name)
if not os.path.exists(tarball_file) or get_sha256(tarball_file) != expected_sha256:
    logging.info(f"Downloading {tarball_url}")
    if not os.path.exists(args.cache_dir):
        os.mkdir(args.cache_dir)
    subprocess.check_call(
        [
            "curl",
            "--fail",
            "--location",
            "--output",
            tarball_file,
            "--show-error",
            "--silent",
            tarball_url,
        ]
    )
    actual_sha256 = get_sha256(tarball_file)
    if actual_sha256 != expected_sha256:
        raise SystemExit(
            f"SHA-256 mismatch for {tarball_url}\n"
            f"expected: {expected_sha256}\n"
            f"actual:   {actual_sha256}"
        )

logging.info(f"Extracting {tarball_name}")
subprocess.check_call(["tar", "-C", args.destination_dir, "-xf", tarball_file])

# Some tarball members carry pre-1980 mtimes, which the ZIP format (and thus
# delvewheel's wheel repackaging) cannot represent. Bump any such file to now.
ZIP_EPOCH = 315532800  # 1980-01-01 00:00:00 UTC
now = time.time()
for root, _, files in os.walk(args.destination_dir):
    for name in files:
        path = os.path.join(root, name)
        if os.path.getmtime(path) < ZIP_EPOCH:
            os.utime(path, (now, now))
