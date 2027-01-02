"""Exercise the actual release step without downloading artifacts."""

import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


WORKFLOW = (Path(__file__).resolve().parents[1] / "workflows/release.yml").read_text()


class ReleaseDownloads(unittest.TestCase):
    def test_checkout_keeps_history_and_portable_verification_files(self):
        checkout = WORKFLOW.split("      - name: Check out the publishing tools from the workflow revision\n", 1)[1].split(
            "\n      - ", 1
        )[0]
        self.assertIn("          fetch-depth: 0\n", checkout)
        self.assertIn("          sparse-checkout-cone-mode: false", checkout)
        paths = checkout.split("          sparse-checkout: |\n", 1)[1].split(
            "\n          sparse-checkout-cone-mode:", 1
        )[0]
        self.assertEqual(paths.split(), ["/pubspec.yaml", "/windows/portable/", "/scripts/android_update_metadata.py", "/scripts/publish_release.py", "/test/publish_release_test.py"])

    def test_source_links_follow_each_reused_platform_commit(self):
        fragment = WORKFLOW.split('          # A rolling release can reuse different platform commits.\n', 1)[1]
        script = textwrap.dedent(fragment.split('} > sources.md', 1)[0] + '} > sources.md')
        with tempfile.TemporaryDirectory() as temp:
            subprocess.run(
                ["bash", "-eu", "-c", script], cwd=temp, check=True,
                env=dict(os.environ, GITHUB_SERVER_URL="https://github.com",
                         GITHUB_REPOSITORY="test/app", SHA="a" * 40, ANDROID_SHA="b" * 40,
                         WINDOWS_SHA="c" * 40, LINUX_SHA="d" * 40, pubspec_version="2.3.4+56"),
            )
            notes = (Path(temp) / "sources.md").read_text()
        for label, sha in (("Android", "b"), ("Windows", "c"), ("Linux", "d"), ("发布基准及 iOS", "a")):
            self.assertIn(f"[{label}](https://github.com/test/app/tree/{sha * 40})", notes)
        self.assertIn("https://github.com/ui70/novel-core/tree/core-v2.3.4+56", notes)

    def test_all_downloads_start_and_finish_even_if_one_fails(self):
        step = WORKFLOW.split("      - name: Download build artifacts\n", 1)[1]
        script = textwrap.dedent(step.split("        run: |\n", 1)[1].split("\n      - ", 1)[0])
        platforms = ("android", "windows", "linux")
        for platform in platforms:
            script = script.replace("${{ needs.runs.outputs." + platform + "_id }}", platform)
        # Each download waits for the other two to start. Only a concurrent
        # implementation can pass the barrier, even on a single CPU.
        stub = """gh() {
          [[ "$1 $2" == "run download" && "$4" == --dir && "$5" == "artifacts/$3" ]] || return 2
          touch "$5/started"
          for i in {1..200}; do
            if [[ -f artifacts/android/started && -f artifacts/windows/started && -f artifacts/linux/started ]]; then
              if [[ "$3" == "$FAIL" ]]; then return 1; fi
              sleep 0.05
              touch "$5/finished"
              return 0
            fi
            sleep 0.01
          done
          return 3
        }
        """
        for fail in ("", *platforms):
            with self.subTest(fail=fail), tempfile.TemporaryDirectory() as directory:
                result = subprocess.run(
                    ["bash", "-c", stub + script], cwd=directory,
                    env=dict(os.environ, FAIL=fail), timeout=10,
                )
                self.assertEqual(result.returncode, int(bool(fail)))
                finished = {p.parent.name for p in Path(directory).glob("artifacts/*/finished")}
                self.assertEqual(finished, set(platforms) - {fail})
