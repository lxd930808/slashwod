#!/usr/bin/env python3
"""Exercise the local TestFlight safeguards without Xcode or uploads."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name("testflight.sh")


class TestFlightGuardrailTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="slashwod testflight ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.code = self.root / "code"
        (self.code / "scripts").mkdir(parents=True)
        self.script = self.code / "scripts/testflight.sh"
        shutil.copy2(SCRIPT, self.script)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.executable("xcodegen", 'printf "%s\\n" "$@" > xcodegen.args\n')
        self.executable("xcodebuild", 'printf "%s\\n" "$@" > xcodebuild.args\nexit 42\n')

    def executable(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/bash\n" + body)
        path.chmod(0o755)

    def run_script(self, **overrides):
        return subprocess.run(
            [str(self.script)], cwd=self.root, env={"PATH": f"{self.bin}:/usr/bin:/bin", **overrides},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=10,
        )

    def assert_stops_before_build(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        for directory in (self.root, self.code):
            for artifact in ("xcodegen.args", "xcodebuild.args", "DerivedData", "injected"):
                self.assertFalse((directory / artifact).exists())

    def test_default_requires_explicit_emergency_opt_in(self):
        for overrides in ({}, {"SLASHWOD_EMERGENCY_LOCAL_UPLOAD": "0", "SLASHWOD_BUILD_NUMBER": "19"}):
            with self.subTest(overrides=overrides):
                result = self.run_script(**overrides)
                self.assert_stops_before_build(result)
                self.assertIn("TestFlight 已统一由 Xcode Cloud", result.stdout)
                self.assertIn("SLASHWOD_EMERGENCY_LOCAL_UPLOAD=1", result.stdout)
                self.assertIn("SLASHWOD_BUILD_NUMBER=<构建号>", result.stdout)

    def test_emergency_requires_explicit_build_number(self):
        for overrides in ({}, {"SLASHWOD_BUILD_NUMBER": ""}):
            with self.subTest(overrides=overrides):
                result = self.run_script(SLASHWOD_EMERGENCY_LOCAL_UPLOAD="1", **overrides)
                self.assert_stops_before_build(result)
                self.assertIn("必须显式指定纯数字 SLASHWOD_BUILD_NUMBER", result.stdout)

    def test_emergency_rejects_invalid_build_number_without_printing_it(self):
        for build_number in ("1.2.3", "$(touch injected)", "19\nFOO=1"):
            with self.subTest(build_number=build_number):
                result = self.run_script(SLASHWOD_EMERGENCY_LOCAL_UPLOAD="1",
                                         SLASHWOD_BUILD_NUMBER=build_number)
                self.assert_stops_before_build(result)
                self.assertIn("必须显式指定纯数字 SLASHWOD_BUILD_NUMBER", result.stdout)
                for line in build_number.splitlines():
                    self.assertNotIn(line, result.stdout)

    def test_emergency_passes_explicit_build_number_to_archive(self):
        result = self.run_script(SLASHWOD_EMERGENCY_LOCAL_UPLOAD="1", SLASHWOD_BUILD_NUMBER="19")
        self.assertEqual(result.returncode, 1, result.stdout)  # The archive stand-in stops the flow.
        self.assertEqual((self.code / "xcodegen.args").read_text().splitlines(), ["generate"])
        args = (self.code / "xcodebuild.args").read_text().splitlines()
        self.assertEqual(args[-2:], ["CURRENT_PROJECT_VERSION=19", "archive"])
        self.assertIn("Next Build Number 调高到大于 19", result.stdout)


if __name__ == "__main__":
    unittest.main()
