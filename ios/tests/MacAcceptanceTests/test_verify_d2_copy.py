import hashlib
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location(
    "verify_d2_copy", Path(__file__).with_name("verify-d2-copy.py")
)
verifier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verifier)


class VerificationTests(unittest.TestCase):
    def test_destination_rewritten_during_final_source_check_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary) / "source"
            destination = Path(temporary) / "destination"
            expected = b"good"
            for folder in (source, destination):
                folder.mkdir()
                (folder / "A.bin").write_bytes(expected)
            entry = {"bytes": len(expected), "sha256": hashlib.sha256(expected).hexdigest()}
            inventory = verifier.inventory
            source_checks = 0

            def rewrite_destination_on_third_source_inventory(path, excluded):
                nonlocal source_checks
                if path == source:
                    source_checks += 1
                    if source_checks == 3:
                        (destination / "A.bin").write_bytes(b"evil")
                return inventory(path, excluded)

            with patch.object(verifier, "inventory", rewrite_destination_on_third_source_inventory):
                with self.assertRaisesRegex(ValueError, f"File inventory changed.*{destination}"):
                    verifier.verify_pair(source, destination, {"A.bin": entry}, set())

    def test_equal_size_rewrites_after_hashing_are_rejected(self):
        for restore_mtime in (False, True):
            with self.subTest(restore_mtime=restore_mtime), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                item = root / "A.bin"
                item.write_bytes(b"good")
                entry = {"bytes": 4, "sha256": hashlib.sha256(b"good").hexdigest()}
                before = item.stat()
                calls = 0
                inventory = verifier.inventory

                def inventory_with_rewrite(path, excluded):
                    nonlocal calls
                    calls += 1
                    if calls == 2:
                        item.write_bytes(b"evil")
                        if restore_mtime:
                            os.utime(item, ns=(before.st_atime_ns, before.st_mtime_ns))
                    return inventory(path, excluded)

                with patch.object(verifier, "inventory", inventory_with_rewrite):
                    with self.assertRaisesRegex(ValueError, "File inventory changed"):
                        verifier.verify(root, {"A.bin": entry}, set())


if __name__ == "__main__":
    unittest.main()
