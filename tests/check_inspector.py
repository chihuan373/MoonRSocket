"""End-to-end checks on the compiled inspector with binary stdin, files and hex."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests/fixtures"
EXE = Path(sys.argv.pop(1)).resolve()
PACKETS = {
    name: bytes.fromhex(packet)
    for name, body, packet in (
        row.split() for row in (FIXTURES / "frames.txt").read_text().splitlines()
    )
}


class Inspector(unittest.TestCase):
    def invoke(self, *args, data=b"", status=0):
        result = subprocess.run(
            [EXE, *args], input=data, capture_output=True, timeout=15, check=False
        )
        self.assertEqual(result.returncode, status, result.stderr)
        if not status:
            self.assertEqual(result.stderr, b"")
        return result.stdout.decode().splitlines(), result.stderr.decode().strip()

    def test_subscription_from_hex(self):
        data = PACKETS["stream"] + PACKETS["more"] + PACKETS["cancel"]
        lines, _ = self.invoke("--hex", data.hex())
        self.assertEqual(lines, [
            "offset=0 length=11 stream=1 type=REQUEST_STREAM n=2 metadata=- data=1",
            "offset=14 length=10 stream=1 type=REQUEST_N n=2",
            "offset=27 length=6 stream=1 type=CANCEL",
        ])

    def test_binary_file_matches_pipe(self):
        data = b"".join(PACKETS.values())
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "recording 1.bin"
            path.write_bytes(data)
            lines, _ = self.invoke("--file", path)
            self.assertEqual(lines, self.invoke("-", data=data)[0])
        self.assertEqual(len(lines), len(PACKETS))
        named = dict(zip(PACKETS, lines))
        self.assertIn("metadata=0 data=1", named["empty-meta"])
        self.assertIn("metadata=2 data=1", named["binary"])
        self.assertIn("type=METADATA_PUSH metadata=3", named["metadata-push"])

    def test_all_reference_types_across_multiple_reads(self):
        packets = [bytes.fromhex(row) for row in (FIXTURES / "fixed.hex").read_text().splitlines()]
        data = b"".join(packets) * 8
        lines, _ = self.invoke("-", data=data)
        self.assertEqual(len(lines), 8 * len(packets))
        offset = 0
        for line, packet in zip(lines, packets * 8):
            self.assertTrue(line.startswith(f"offset={offset} length={len(packet)-3} "))
            offset += len(packet)
        self.assertIn("follows=true", lines[12])
        self.assertIn("type=RESUME_OK", lines[10])
        self.assertIn("type=EXT", lines[11])
        self.assertEqual(self.invoke("-", "--check", data=data)[0], [])

    def test_private_fields_never_echo(self):
        token = b"PRIVATE-TOKEN"
        secret = b"secret-payload"
        body = (bytes.fromhex("00000000340000010000") + len(token).to_bytes(2, "big")
                + token + bytes(16))
        push = bytes.fromhex("000000003100") + secret
        data = b"".join(len(b).to_bytes(3, "big") + b for b in (body, push))
        lines, _ = self.invoke("-", data=data)
        self.assertEqual(lines, [
            f"offset=0 length={len(body)} stream=0 type=RESUME received=0 first=0",
            f"offset={len(body)+3} length={len(push)} stream=0 type=METADATA_PUSH metadata={len(secret)}"
        ])

    def test_first_bad_field_is_absolute_and_quiet_mode_still_fails(self):
        data = PACKETS["cancel"] + PACKETS["more"][:-4] + bytes(4) + PACKETS["request"]
        lines, err = self.invoke("-", data=data, status=2)
        self.assertEqual(lines, ["offset=0 length=6 stream=1 type=CANCEL"])
        self.assertEqual(err, "offset=18 invalid request_n")
        self.assertEqual(self.invoke("-", "--check", data=data, status=2), ([], err))

    def test_truncation_distinguishes_prefix_body_and_metadata(self):
        for raw, diagnostic in [
            ("", "offset=0 empty input"),
            ("0000", "offset=0 truncated tcp_length"),
            ("000005", "offset=0 invalid tcp_length=5"),
            ("000006ff", "offset=3 truncated tcp_body expected=6"),
            ("00000a00000001110000000261", "offset=12 truncated metadata"),
        ]:
            with self.subTest(raw=raw):
                _, err = self.invoke("-", data=bytes.fromhex(raw), status=2)
                self.assertEqual(err, diagnostic)

    def test_invalid_input_and_io_have_distinct_statuses(self):
        self.assertEqual(self.invoke("--hex", "xyz", status=2)[1], "invalid hex")
        self.assertIn("usage:", self.invoke("--bad", status=2)[1])
        self.assertEqual(self.invoke("--file", FIXTURES / "missing.bin", status=1)[1],
                         "cannot open or read input")


if __name__ == "__main__":
    unittest.main(verbosity=2)
