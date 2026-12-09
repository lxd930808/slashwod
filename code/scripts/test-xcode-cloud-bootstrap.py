#!/usr/bin/env python3
"""Exercise cloud bootstrap with fake build tools; no network, signing, or Apple build."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "ci_scripts/ci_post_clone.sh"
SYNTHETIC_PROXY_URL = "https://ai.example.test/slashwod"
SYNTHETIC_LEGACY_KEY = "sk-synthetic-cloud-fixture"
XCODEGEN = """#!/bin/bash
set -eu
if [[ "$*" == "--version" ]]; then
    echo "Version: fixture"
    exit 0
fi
[[ "$*" == "generate --spec project.yml" ]]
[[ -f project.yml && -f Config/Signing.local.xcconfig && -f Config/Proxy.local.xcconfig ]]
if [[ "${FIXTURE_SKIP_PROJECT:-}" != "1" ]]; then
    mkdir -p SlashWOD.xcodeproj
    touch SlashWOD.xcodeproj/project.pbxproj
fi
"""
BREW = """#!/bin/bash
set -eu
[[ "$*" == "install xcodegen" ]]
[[ "$HOMEBREW_NO_AUTO_UPDATE" == "1" ]]
if [[ "${FIXTURE_BREW_FAIL:-}" == "1" ]]; then exit 2; fi
cp "$FIXTURE_XCODEGEN" "$FIXTURE_BIN/xcodegen"
"""


class CloudBootstrapTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="slashwod cloud ")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.code = self.root / "code"
        (self.code / "ci_scripts").mkdir(parents=True)
        (self.code / "Config").mkdir()
        (self.code / "project.yml").write_text("name: Fixture\n")
        self.script = self.code / "ci_scripts/ci_post_clone.sh"
        shutil.copyfile(SCRIPT, self.script)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.fixture_generator = self.root / "fixture-xcodegen"
        self.executable(self.fixture_generator, XCODEGEN)
        self.executable(self.bin / "xcodegen", XCODEGEN)
        self.env = {
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "CI_XCODE_CLOUD": "TRUE",
            "CI_TEAM_ID": "TESTTEAM01",
            "CI_XCODEBUILD_ACTION": "archive",
            "SLASHWOD_AI_PROXY_URL": SYNTHETIC_PROXY_URL,
            "FIXTURE_XCODEGEN": str(self.fixture_generator),
            "FIXTURE_BIN": str(self.bin),
        }

    @staticmethod
    def executable(path, content):
        path.write_text(content)
        path.chmod(0o755)

    def run_script(self, **overrides):
        env = self.env | overrides
        result = subprocess.run(
            ["/bin/bash", str(self.script)], cwd=self.root, env=env,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=10,
        )
        self.assertNotIn(SYNTHETIC_LEGACY_KEY, result.stdout)
        return result

    def test_archive_generates_project_and_proxy_configuration_without_secrets(self):
        result = self.run_script(CI_BUILD_NUMBER="17")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertTrue((self.code / "SlashWOD.xcodeproj/project.pbxproj").is_file())
        signing = self.code / "Config/Signing.local.xcconfig"
        self.assertEqual(signing.read_text(),
                         "DEVELOPMENT_TEAM = TESTTEAM01\nCURRENT_PROJECT_VERSION = 17\n")
        self.assertIn("Xcode Cloud build number: 17", result.stdout)
        self.assertEqual(signing.stat().st_mode & 0o777, 0o600)
        proxy_cfg = self.code / "Config/Proxy.local.xcconfig"
        self.assertEqual(
            proxy_cfg.read_text(),
            "SLASHWOD_AI_PROXY_URL = https:/$()/ai.example.test/slashwod\nSLASHWOD_BOX_SERVER_URL =\n",
        )
        self.assertEqual(proxy_cfg.stat().st_mode & 0o777, 0o600)
        self.assertFalse((self.code / "Config/Secrets.xcconfig").exists())

    def test_optional_box_server_url_is_escaped_into_proxy_config(self):
        result = self.run_script(SLASHWOD_BOX_SERVER_URL="https://api.example.test")
        self.assertEqual(result.returncode, 0, result.stdout)
        proxy_cfg = self.code / "Config/Proxy.local.xcconfig"
        self.assertEqual(
            proxy_cfg.read_text(),
            "SLASHWOD_AI_PROXY_URL = https:/$()/ai.example.test/slashwod\n"
            "SLASHWOD_BOX_SERVER_URL = https:/$()/api.example.test\n",
        )

    def test_legacy_deepseek_key_is_ignored_and_never_written_to_disk(self):
        result = self.run_script(SLASHWOD_DEEPSEEK_API_KEY=SYNTHETIC_LEGACY_KEY)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("Ignoring SLASHWOD_DEEPSEEK_API_KEY", result.stdout)
        self.assertFalse((self.code / "Config/Secrets.xcconfig").exists())

    def test_missing_or_empty_cloud_build_number_leaves_project_default(self):
        for overrides in ({}, {"CI_BUILD_NUMBER": ""}):
            with self.subTest(overrides=overrides):
                result = self.run_script(**overrides)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual((self.code / "Config/Signing.local.xcconfig").read_text(),
                                 "DEVELOPMENT_TEAM = TESTTEAM01\n")
                self.assertTrue((self.code / "SlashWOD.xcodeproj/project.pbxproj").is_file())

    def test_legacy_build_number_is_ignored_without_printing_value(self):
        for overrides, expected_version in (
            ({"SLASHWOD_BUILD_NUMBER": "202611091234"}, ""),
            ({"SLASHWOD_BUILD_NUMBER": "legacy-override", "CI_BUILD_NUMBER": "17"},
             "CURRENT_PROJECT_VERSION = 17\n"),
        ):
            with self.subTest(overrides=overrides):
                result = self.run_script(**overrides)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertIn("Ignoring SLASHWOD_BUILD_NUMBER", result.stdout)
                self.assertNotIn(overrides["SLASHWOD_BUILD_NUMBER"], result.stdout)
                self.assertEqual((self.code / "Config/Signing.local.xcconfig").read_text(),
                                 "DEVELOPMENT_TEAM = TESTTEAM01\n" + expected_version)

    def test_rejects_invalid_build_number_without_printing_value(self):
        for build_number in ["1.2.3", "$(touch injected)", "123\nOTHER_SETTING=1"]:
            with self.subTest(build_number=build_number):
                result = self.run_script(CI_BUILD_NUMBER=build_number)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Invalid CI_BUILD_NUMBER format", result.stdout)
                for line in build_number.splitlines():
                    self.assertNotIn(line, result.stdout)
                self.assertFalse((self.code / "Config/Signing.local.xcconfig").exists())
                self.assertFalse((self.code / "Config/Proxy.local.xcconfig").exists())
                self.assertFalse((self.code / "SlashWOD.xcodeproj").exists())
                self.assertFalse((self.code / "injected").exists())
                self.assertFalse((self.root / "injected").exists())

    def test_installs_missing_generator(self):
        (self.bin / "xcodegen").unlink()
        self.executable(self.bin / "brew", BREW)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertTrue((self.code / "SlashWOD.xcodeproj/project.pbxproj").is_file())

    def test_install_failure_stops_bootstrap(self):
        (self.bin / "xcodegen").unlink()
        self.executable(self.bin / "brew", BREW)
        result = self.run_script(FIXTURE_BREW_FAIL="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.code / "Config/Proxy.local.xcconfig").exists())

    def test_missing_proxy_url_only_allowed_for_non_archive(self):
        result = self.run_script(SLASHWOD_AI_PROXY_URL="")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Archive requires SLASHWOD_AI_PROXY_URL", result.stdout)
        for action in ["build", "test"]:
            with self.subTest(action=action):
                result = self.run_script(SLASHWOD_AI_PROXY_URL="", CI_XCODEBUILD_ACTION=action)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertIn("AI will be unavailable", result.stdout)

    def test_rejects_invalid_configuration_without_printing_value(self):
        for overrides in [
            {"CI_TEAM_ID": ""},
            {"CI_TEAM_ID": "TEAM\nOTHER_SETTING=1"},
            {"SLASHWOD_AI_PROXY_URL": "http://insecure.example.test"},
            {"SLASHWOD_AI_PROXY_URL": "https://ai.example.test?token=1"},
            {"SLASHWOD_AI_PROXY_URL": "https://ai.example.test//bad"},
            {"SLASHWOD_AI_PROXY_URL": SYNTHETIC_PROXY_URL + "\nOTHER_SETTING=1"},
            {"SLASHWOD_BOX_SERVER_URL": "http://insecure-box.example.test"},
            {"SLASHWOD_BOX_SERVER_URL": "https://box.example.test?x=1"},
            {"SLASHWOD_BOX_SERVER_URL": "https://box.example.test//bad"},
        ]:
            with self.subTest(overrides=list(overrides)):
                result = self.run_script(**overrides)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((self.code / "Config/Proxy.local.xcconfig").exists())

    def test_detects_missing_generated_project(self):
        result = self.run_script(FIXTURE_SKIP_PROJECT="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("did not create", result.stdout)

    def test_local_invocation_does_not_touch_configuration(self):
        for cloud in ["", "FALSE"]:
            with self.subTest(cloud=cloud):
                result = self.run_script(CI_XCODE_CLOUD=cloud, CI_TEAM_ID="",
                                         SLASHWOD_BUILD_NUMBER="invalid-local-value")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("This script is for Xcode Cloud only", result.stdout)
                self.assertFalse((self.code / "Config/Signing.local.xcconfig").exists())
                self.assertFalse((self.code / "Config/Proxy.local.xcconfig").exists())
                self.assertFalse((self.code / "SlashWOD.xcodeproj").exists())


if __name__ == "__main__":
    unittest.main()
