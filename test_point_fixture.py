#!/usr/bin/env python3
"""Exercise the authored container against the real NX18 reader."""
import argparse
import importlib
from pathlib import Path
import struct
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import point_fixture as fixture


class PointFixtureTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scratch = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.scratch.cleanup)
        cls.output = Path(cls.scratch.name) / "result"
        cls.output.mkdir()
        cls.bnsh = fixture.make_bnsh()
        cls.keys = fixture.split(nx18, cls.output, cls.bnsh)
        cls.reader = importlib.import_module("shader_split")

    def test_repeat_container_and_keys(self):
        self.assertEqual(self.bnsh, fixture.make_bnsh())
        self.assertEqual(fixture.sha256(self.bnsh), "d0cb97921c19dcce17fe3aaabef3202d5d387135f935484ade85fd9ca4eb67df")
        self.assertEqual(self.keys, ["acb631ada375d9d3", "34599b523de8a9e0"])
        self.assertEqual((self.output / "shader_pairs.tsv").read_bytes(), b"acb631ada375d9d3\t34599b523de8a9e0\n")

    def test_package_records_round_trip(self):
        for stage, key in zip(("vs", "ps"), self.keys, strict=True):
            with self.subTest(stage=stage):
                control, code = fixture.stage_bytes(stage)
                package = (self.output / "packages" / f"{stage}_diagnostic.bin").read_bytes()
                self.assertEqual(package[:16], b"BTCDBTCD" + bytes.fromhex(key))
                self.assertEqual(struct.unpack_from("<II", package, 0x28), (len(control), len(code)))
                self.assertEqual(package[0x38:], code + control)
                self.assertEqual((self.output / f"{key}.bin").read_bytes(), code[0x30:])

    def test_truncated_code_is_refused(self):
        with self.assertRaisesRegex(SystemExit, "code area"):
            self.reader.bnsh_shaders(self.bnsh[:-1], 0, fixture.CONTAINER_NAME)

    def test_bad_control_size_is_refused(self):
        malformed = bytearray(self.bnsh)
        control_offset = struct.unpack_from("<Q", malformed, 0x198)[0]
        struct.pack_into("<I", malformed, control_offset + 0x704, 8)
        with self.assertRaisesRegex(SystemExit, "does not match the code area length"):
            self.reader.scan_blob(bytes(malformed), fixture.CONTAINER_NAME, [])

    def test_changed_input_has_different_key(self):
        changed = bytearray(self.bnsh)
        vertex_code = struct.unpack_from("<Q", changed, 0x1A0)[0]
        changed[vertex_code + 0x80 + 9] ^= 0x80
        shaders = self.reader.bnsh_shaders(bytes(changed), 0, fixture.CONTAINER_NAME)
        keys = [self.reader.skey(control, code) for _, _, control, code in shaders]
        self.assertNotEqual(keys[0], self.keys[0])
        self.assertEqual(keys[1], self.keys[1])

    def test_ampere_fragment_extraction_and_key_normalization(self):
        data = fixture.make_ampere_fragment()
        records = []
        self.reader.scan_blob(data, fixture.AMPERE_CONTAINER, records)
        self.assertEqual([stage for _, stage, _, _ in records], ["ps"])
        _, _, control, code = records[0]
        self.assertTrue(self.reader.nvn2_ctl(control))
        self.assertEqual(len(code), 0x80 + 5 * 16)
        key = self.reader.skey(control, code)
        changed = bytearray(control)
        struct.pack_into("<I", changed, 0x30, 0)
        self.assertEqual(key, self.reader.skey(changed, code))
        with self.assertRaisesRegex(SystemExit, "code area"):
            self.reader.bnsh_shaders(data[:-1], 0, fixture.AMPERE_CONTAINER)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--nx18", required=True, type=Path)
    args = parser.parse_args()
    nx18 = args.nx18.resolve()
    unittest.main(argv=[__file__], verbosity=2)
