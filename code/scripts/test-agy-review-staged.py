"""Exercise the real Git commit hook against a deterministic stand-in for the agy CLI."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

COMMAND = Path(__file__).with_name("agy-review-staged").resolve()
FAKE = '''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
prompt = json.loads(sys.stdin.readline())["message"]["content"]
Path(os.environ["CAPTURE"]).write_text(prompt)
if os.getenv("CAPTURE_ARGS"):
    Path(os.environ["CAPTURE_ARGS"]).write_text(json.dumps(sys.argv[1:]))
if os.getenv("AUTH_REQUIRED"):
    print("authentication required", file=sys.stderr)
    sys.exit(1)
if os.getenv("BAD_RESPONSE"):
    print("{}")
    sys.exit()
items = []
if "return WRONG_VALUE" in prompt:
    items.append(dict(path="sum.py", line=2, trigger="调用函数", impact="返回错误值", evidence="返回常量"))
result = dict(status="SUCCESS", structured_output=dict(incomplete="", findings=items))
print(json.dumps(dict(event="result", result=result)))
'''


class CommitReviewTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.repo = root / "repo"
        self.repo.mkdir()
        fake = root / "agy"
        fake.write_text(FAKE)
        fake.chmod(0o755)
        self.capture = root / "capture"
        self.capture_args = root / "capture_args.json"
        self.env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}", "CAPTURE": str(self.capture),
                    "CAPTURE_ARGS": str(self.capture_args),
                    "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
        for key in ("AGY_REVIEW_MODEL", "AGY_REVIEW_EFFORT", "AGY_MODEL", "AGY_EFFORT"):
            self.env.pop(key, None)
        self.run_cmd("git", "init", "-q")
        self.run_cmd("git", "config", "user.name", "Test")
        self.run_cmd("git", "config", "user.email", "test@example.invalid")
        self.run_cmd(COMMAND, "--install-hook")

    def run_cmd(self, *cmd, status=0):
        result = subprocess.run(cmd, cwd=self.repo, env=self.env, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertEqual(result.returncode, status, result.stdout)
        return result.stdout

    def stage(self, name, contents):
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)
        self.run_cmd("git", "add", "--", name)
        return path

    def test_commit_fix_retry_and_partial_staging(self):
        src = self.stage("sum.py", "def add(a, b):\n    return WRONG_VALUE\n")
        self.assertIn("sum.py:2", self.run_cmd("git", "commit", "-qm", "bad", status=1))
        self.run_cmd("git", "rev-parse", "--verify", "HEAD", status=128)
        self.stage("sum.py", "def add(a, b):\n    return a + b\n")
        src.write_text("UNSTAGED_MARKER\n")
        self.run_cmd("git", "commit", "-qm", "fixed")
        self.assertNotIn("UNSTAGED_MARKER", self.capture.read_text())
        self.assertIn("return a + b", self.run_cmd("git", "show", "HEAD:sum.py"))
        self.assertEqual(src.read_text(), "UNSTAGED_MARKER\n")

    def test_protected_paths_and_secrets_do_not_reach_agy(self):
        policy = self.repo / ".git/info/agy-review.json"
        policy.write_text(json.dumps(dict(guidelines="test", privatePaths=["private/*"])))
        for name, contents in [("private/log.txt", "private"), (".env", "private"),
                               ("config.txt", "TOKEN=" + "sk-" + "a" * 32),
                               ("leak.xcconfig", "SLASHWOD_DEEPSEEK_API_KEY = realSecretValue123456\n"),
                               ("mixed.xcconfig", "SLASHWOD_DEEPSEEK_API_KEY = LOCAL_ONLY_REPLACE_ME\nOTHER_API_KEY = realSecretValue123456\n")]:
            self.stage(name, contents)
            self.run_cmd(COMMAND, status=2)
            self.assertFalse(self.capture.exists())
            self.run_cmd("git", "rm", "--cached", name)

    def test_known_placeholders_pass_secret_precheck(self):
        self.stage("AI.xcconfig", "SLASHWOD_DEEPSEEK_API_KEY = LOCAL_ONLY_REPLACE_ME\n")
        self.stage("test_bootstrap.py", 'env = {"SLASHWOD_DEEPSEEK_API_KEY": SYNTHETIC_KEY}\n')
        self.stage("README.md", "DEEPSEEK_API_KEY=sk-your-real-deepseek-key\n")
        self.run_cmd(COMMAND)
        self.assertTrue(self.capture.exists())

    def test_invalid_result_blocks_commit(self):
        self.stage("sum.py", "pass\n")
        self.env["BAD_RESPONSE"] = "1"
        self.assertIn("审查未完成", self.run_cmd("git", "commit", "-qm", "broken", status=1))
        self.run_cmd("git", "rev-parse", "--verify", "HEAD", status=128)

    def test_ssh_auth_failure_reports_calling_session(self):
        self.stage("sum.py", "pass\n")
        self.env.update(AUTH_REQUIRED="1", SSH_TTY="/dev/test")
        self.assertIn("当前 SSH 会话", self.run_cmd(COMMAND, status=2))

    def test_existing_hook_preserved(self):
        hook = self.repo / ".git/hooks/pre-commit"
        hook.write_text("#!/bin/sh\nexit 1\n")
        self.run_cmd(COMMAND, "--install-hook", status=2)
        self.assertEqual(hook.read_text(), "#!/bin/sh\nexit 1\n")
        hook.unlink()
        self.run_cmd("git", "config", "core.hooksPath", ".githooks")
        self.assertIn("自定义 hooks 目录", self.run_cmd(COMMAND, "--install-hook", status=2))
        self.assertFalse(hook.exists())

    def test_default_neon_medium_and_explicit_overrides(self):
        self.stage("sum.py", "def add(a, b):\n    return a + b\n")

        # 1. 未显式传参时默认使用 gemini-4-neon-medium + medium
        self.run_cmd(COMMAND)
        argv = json.loads(self.capture_args.read_text())
        self.assertEqual(argv[:4], ["--model", "gemini-4-neon-medium", "--effort", "medium"])

        # 2. 命令行显式传完整模型时不强行覆盖 effort
        self.run_cmd(COMMAND, "--model", "gemini-4-carbon-high")
        argv = json.loads(self.capture_args.read_text())
        self.assertEqual(argv[:2], ["--model", "gemini-4-carbon-high"])
        self.assertNotIn("--effort", argv)

        # 3. 命令行仅显式传 effort 时保持 Neon 系列并切换对应档位
        self.run_cmd(COMMAND, "--effort", "high")
        argv = json.loads(self.capture_args.read_text())
        self.assertEqual(argv[:4], ["--model", "gemini-4-neon-high", "--effort", "high"])

        # 4. 环境变量显式传参（用于 git commit 触发 hook 场景）
        self.env["AGY_REVIEW_MODEL"] = "neon"
        self.env["AGY_REVIEW_EFFORT"] = "low"
        self.run_cmd("git", "commit", "-qm", "env-override")
        argv = json.loads(self.capture_args.read_text())
        self.assertEqual(argv[:4], ["--model", "gemini-4-neon-low", "--effort", "low"])

        # 5. 高优先级显式传完整模型时，不被低优先级环境变量 effort 反向覆盖；非法 effort 报错拦截
        self.stage("sum.py", "def add(a, b):\n    return a + b + 0\n")
        self.run_cmd(COMMAND, "--model", "gemini-4-carbon-high")
        argv = json.loads(self.capture_args.read_text())
        self.assertEqual(argv[:2], ["--model", "gemini-4-carbon-high"])
        self.assertNotIn("--effort", argv)
        self.run_cmd(COMMAND, "--effort", "invalid", status=2)


if __name__ == "__main__":
    unittest.main()
