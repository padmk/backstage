"""Only immutable build products are shared. Each run signs its own copy with its own bundle id."""

import functools, hashlib, os, pathlib, shutil, subprocess, tempfile

HERE = pathlib.Path(__file__).resolve().parent
CACHE = HERE.parent.parent / ".build/trial-cache"


@functools.lru_cache(maxsize=1)
def toolchain():
    return (subprocess.check_output(["swiftc", "-print-target-info"]),
            subprocess.check_output(["xcrun", "--show-sdk-build-version"]),
            os.environ.get("MACOSX_DEPLOYMENT_TARGET"), os.environ.get("TOOLCHAINS"))


def key(*inputs):
    return hashlib.sha256(repr((toolchain(), inputs)).encode()).hexdigest()


def swift(source, destination, *flags):
    path = HERE / source
    contents = path.read_bytes()
    flags = ("-O", *flags)
    cached = CACHE / (path.stem + "-" + key(source, contents, flags, destination.name))
    if not cached.is_file():
        CACHE.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=CACHE) as temporary:
            binary = pathlib.Path(temporary) / destination.name
            snapshot = pathlib.Path(temporary) / source
            snapshot.write_bytes(contents)
            subprocess.run(["swiftc", *flags, "-o", str(binary), str(snapshot)], check=True)
            binary.replace(cached)
    # codesign modifies the executable. Never link it to the cache.
    shutil.copy(cached, destination)
