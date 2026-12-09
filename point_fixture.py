#!/usr/bin/env python3
"""Build an original Maxwell point draw and exercise NX18's BNSH splitter."""

import argparse
import hashlib
import importlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys


PROFILE_ID = "010000000000F17E"
PROFILE = (
    f"title_id\t{PROFILE_ID}\nprogram_id\t{PROFILE_ID}\nname\tMaxwell Point Diagnostic\n"
    "shader_groups\tmaxwell-point.bnsh=diagnostic\nshader_note\tOriginal Maxwell point pair\n"
)
NX18_SOURCE = "985ed295d3e1867b"
CONTAINER_NAME = "maxwell-point.bnsh"
AMPERE_CONTAINER = "ampere-fragment.bnsh"


def move_immediate(register, value):
    bits = struct.unpack("<I", struct.pack("<f", value))[0]
    return 0x010000000007F000 | (bits << 20) | register


def store_attribute(register, address):
    return 0xEFF000000007FF00 | (address << 20) | register


def stage_bytes(stage):
    exit_instruction = 0xE30000000007000F
    header = bytearray(0x50)
    if stage == "vs":
        struct.pack_into("<I", header, 0, 0x0461)
        values = (0.0, 0.0, -0.5, 1.0, 4.0)
        attributes = (0x70, 0x74, 0x78, 0x7C, 0x6C)
        instructions = [move_immediate(reg, value) for reg, value in enumerate(values)]
        instructions.extend(store_attribute(reg, address) for reg, address in enumerate(attributes))
    else:
        struct.pack_into("<I", header, 0, 0x1462)
        struct.pack_into("<I", header, 18 * 4, 0xF)  # RGBA at render target 0
        instructions = [move_immediate(reg, value) for reg, value in enumerate((1.0, 0.0, 1.0, 1.0))]
    instructions.append(exit_instruction)
    code = bytearray(struct.pack("<I", 0x12345678) + bytes(0x2C) + header)
    for offset in range(0, len(instructions), 3):
        block = instructions[offset:offset + 3]
        code += struct.pack("<4Q", 0, *block, *([0] * (3 - len(block))))

    control = bytearray(0x880)
    struct.pack_into("<I", control, 0, 0x98761234)
    struct.pack_into("<I", control, 0x20, len(control))
    struct.pack_into("<II", control, 0x700, len(code), len(code))  # Empty constant segment
    return control, code


def make_bnsh():
    return pack_bnsh(((0, 0x190, *stage_bytes("vs")), (4, 0x1B0, *stage_bytes("ps"))))


def make_ampere_fragment():
    """NVN2 container with an original fragment shader writing magenta."""
    header = bytearray(0x80)
    struct.pack_into("<I", header, 0, 2 | (3 << 5) | (5 << 10))
    struct.pack_into("<I", header, 18 * 4, 0xF)
    instructions = []
    # MOV Rn, float immediate; EXIT, both with the documented Ampere scheduling word.
    scheduling = 0x000FEA0000000000
    for register, value in enumerate((1.0, 0.0, 1.0, 1.0)):
        immediate = struct.unpack("<I", struct.pack("<f", value))[0]
        low = 0x802 | (7 << 12) | (register << 16) | (255 << 24) | (immediate << 32)
        instructions.append(struct.pack("<QQ", low, scheduling | (0xF << 8)))
    instructions.append(struct.pack("<QQ", 0x94D | (7 << 12) | (255 << 16) | (255 << 24),
                                    scheduling | (7 << 23)))
    code = bytes(header) + b"".join(instructions)
    control = bytearray(0xD8)
    struct.pack_into("<II", control, 0, 0x98761234, 0xC9)
    struct.pack_into("<I", control, 0x30, len(control))
    struct.pack_into("<I", control, 0x38, len(code))
    struct.pack_into("<II", control, 0x40, len(code), len(code))
    return pack_bnsh(((4, 0x190, control, code),))


def pack_bnsh(stages):
    # BNSH layout used by NX18's shader_split.py and its independent fuzz fixtures.
    data = bytearray(0x200)
    data[:4] = b"BNSH"
    data[0x60:0x64] = b"grsc"
    struct.pack_into("<IQ", data, 0x7C, 1, 0x100)  # Single variation table
    struct.pack_into("<Q", data, 0x110, 0x140)   # Variation's program pointer
    for slot, descriptor, control, code in stages:
        struct.pack_into("<Q", data, 0x148 + 8 * slot, descriptor)
        struct.pack_into("<QQII", data, descriptor + 8, len(data), len(data) + len(control), len(code), len(control))
        data.extend(control + code)
    struct.pack_into("<I", data, 0x1C, len(data))
    return bytes(data)


def write_tsv(path, rows):
    path.write_text("".join("\t".join(map(str, row)) + "\n" for row in rows), encoding="utf-8", newline="\n")


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def split(nx18, output, fixture):
    profile = output / "profiles"
    (profile / PROFILE_ID).mkdir(parents=True)
    (profile / PROFILE_ID / "game.tsv").write_text(PROFILE, encoding="utf-8", newline="\n")
    # NX18 splits DM_GAMES_DIR on a colon, so pass a relative path on Windows.
    os.environ["DM_GAMES_DIR"] = os.path.relpath(profile)
    os.environ["DM_GAME"] = PROFILE_ID
    sys.path.insert(0, str(nx18 / "dm/gfx/tools"))
    reader = importlib.import_module("shader_split")

    shaders = []
    reader.scan_blob(fixture, CONTAINER_NAME, shaders)
    if [row[1] for row in shaders] != ["vs", "ps"]:
        raise ValueError("expected exactly one vertex shader and one fragment shader")
    keys = [reader.skey(control, code) for _, _, control, code in shaders]
    pairs = reader.var_pairs(shaders)
    if pairs != {tuple(keys)}:
        raise ValueError(f"expected one vertex/fragment pair, got {pairs!r}")

    rows, _, _ = reader.write_packages(str(output / "packages"), reader.uniq_keys(shaders))
    write_tsv(output / "shader_map.tsv", rows)
    write_tsv(output / "shader_pairs.tsv", sorted(pairs))
    jobs = []
    for key, (_, stage, control, code) in zip(keys, shaders, strict=True):
        # Match dmsh_build.job_for for an NVN1 graphics stage with no facts or side inputs.
        start, end = struct.unpack_from("<II", control, 0x700)
        binary = output / f"{key}.bin"
        binary.write_bytes(code[0x30:])
        jobs.append(dict(key=key, stage=stage, code=str(binary), tex={}, img={}, attr={}, fout={},
                         c1=code[start:end].hex(), debug=True, reduced=True, no_facts=True))
    (output / "jobs.json").write_text(json.dumps(jobs, indent=2) + "\n", encoding="utf-8")
    return keys


def split_ampere(output):
    reader = importlib.import_module("shader_split")
    fixture = make_ampere_fragment()
    shaders = []
    reader.scan_blob(fixture, AMPERE_CONTAINER, shaders)
    if len(shaders) != 1 or shaders[0][1] != "ps" or not reader.nvn2_ctl(shaders[0][2]):
        raise ValueError("expected one NVN2 fragment shader")
    _, _, control, code = shaders[0]
    (output / AMPERE_CONTAINER).write_bytes(fixture)
    return dict(container=AMPERE_CONTAINER, sha256=sha256(fixture),
                fragment=reader.skey(control, code), architecture="sm86")


def translate(executable, nx18_translator, upstream_translator, output, keys):
    source = subprocess.check_output([executable, nx18_translator, "--source-sha"], text=True).strip()
    if source != NX18_SOURCE:
        raise ValueError(f"NX18 translator source fingerprint {source!r} does not match {NX18_SOURCE}")

    for label, translator in (("nx18", nx18_translator), ("ibuilder-upstream", upstream_translator)):
        subprocess.run([executable, translator, output / "jobs.json", output / label], check=True)

    comparisons = {}
    for key in keys:
        paths = [output / label / f"{key}.spv" for label in ("nx18", "ibuilder-upstream")]
        nx18_spv, upstream_spv = (path.read_bytes() for path in paths)
        if nx18_spv[:4] != b"\x03\x02\x23\x07" or nx18_spv != upstream_spv:
            raise ValueError(f"{key} SPIR-V did not match")
        reflections = [json.loads(path.with_suffix(".res.json").read_text(encoding="utf-8")) for path in paths]
        if reflections[0] != reflections[1]:
            raise ValueError(f"{key} translator metadata did not match")
        if reflections[0]["notes"]:
            raise ValueError(f"{key} translator reported {reflections[0]['notes']}")
        comparisons[key] = dict(sha256=sha256(nx18_spv), bytes=len(nx18_spv), metadata_equal=True)
    return comparisons


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--nx18", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True, help="a new diagnostic directory")
    parser.add_argument("--dotnet", type=Path)
    parser.add_argument("--nx18-translator", type=Path)
    parser.add_argument("--ibuilder-upstream-translator", type=Path)
    args = parser.parse_args()
    translators = (args.dotnet, args.nx18_translator, args.ibuilder_upstream_translator)
    if any(translators) and not all(translators):
        parser.error("provide all three translator options or none")

    output = args.output.resolve()
    output.mkdir(parents=True)
    fixture = make_bnsh()
    (output / CONTAINER_NAME).write_bytes(fixture)
    keys = split(args.nx18.resolve(), output, fixture)
    manifest = dict(container=CONTAINER_NAME, sha256=sha256(fixture), profile=PROFILE_ID,
                    vertex=keys[0], fragment=keys[1], expected_rgba=[255, 0, 255, 255],
                    vertex_clip_position=[0, 0, -0.5, 1], point_size=4)
    manifest["ampere_extraction"] = split_ampere(output)
    if all(translators):
        manifest["spirv"] = translate(*translators, output, keys)
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
