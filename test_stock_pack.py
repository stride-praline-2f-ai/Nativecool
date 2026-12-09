"""Stage genuine fixture records and inspect the runtime image with the pinned reader."""

import json
from pathlib import Path
import shutil
import struct
import sys


KS = {"vs": "acb631ada375d9d3", "ps": "34599b523de8a9e0"}
CHAIN = "d3bd483e954f"


def stage(directory, reference):
    for stage, key in KS.items():
        record = (directory / "packages" / f"{stage}_diagnostic.bin").read_bytes()
        ctl_size, code_size = struct.unpack_from("<II", record, 0x28)
        if len(record) != 0x38 + code_size + ctl_size or record[8:16].hex() != key:
            raise ValueError(f"bad input record {key}")
        (directory / f"{key}.code").write_bytes(record[0x38:0x38 + code_size])
        (directory / f"{key}.ctl").write_bytes(record[0x38 + code_size:])
        for suffix in (".spv", ".res.json"):
            shutil.copyfile(reference / (key + suffix), directory / (key + suffix))


def verify(directory, nx18):
    sys.path.insert(0, str(nx18 / "dm" / "tools"))
    import shader_lib

    image = directory / f"b-{CHAIN}.img"
    raw = image.read_bytes()
    index = shader_lib.romfs.Image(image)
    files = {}
    for name, k in index.children(0):
        offset, size, *_ = index.entry(k)
        if offset % 16:
            raise ValueError(f"{name} is misaligned")
        files[name] = raw[offset:offset + size]
    required = {f"{key}_b.{suffix}" for key in KS.values() for suffix in ("json", "metallib")}
    required.add(f"{KS['ps']}_bx.metallib")
    if set(files) != required or not shader_lib.has_library(image):
        raise ValueError(f"Unexpected stock shader variant set {sorted(files)}")
    for stage, key in KS.items():
        meta = json.loads(files[f"{key}_b.json"])
        if meta["chain"] != CHAIN or meta["dm_ctl"] != key or meta["stage"] != stage:
            raise ValueError(f"Incorrect runtime metadata for {key}")
        if not meta["chain_compiler"].startswith("ibuilder-air:") or "xcrun" in meta["chain_metal"]:
            raise ValueError("Incorrect on-device compiler provenance")
    if any(not data.startswith(b"MTLB") for name, data in files.items() if name.endswith(".metallib")):
        raise ValueError("A required variant is missing its Metal container")
    print("Pinned NX18 pack reader verified", ", ".join(sorted(files)))


def main():
    operation, directory, argument = sys.argv[1:]
    operations = {"stage": stage, "verify": verify}
    operations[operation](Path(directory).resolve(), Path(argument).resolve())


if __name__ == "__main__":
    main()
