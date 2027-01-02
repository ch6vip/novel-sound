import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


WORKFLOWS = Path(__file__).resolve().parents[1] / "workflows"
ANDROID = (WORKFLOWS / "android-apk.yml").read_text(encoding="utf-8")
DEVICE = (WORKFLOWS / "android-narration-device.yml").read_text(encoding="utf-8")
PREFLIGHT = textwrap.dedent(DEVICE.split("        run: |\n", 1)[1].split("\n\n", 1)[0])


class AndroidRuntimeTest(unittest.TestCase):
    def test_runtime_keeps_compilation_and_default_cache_policy(self):
        runtime = ANDROID.split("\n  android-runtime:\n")[1].split("\n  dart-gate:")[0]
        self.assertIn("gradle/actions/setup-gradle@", runtime)
        self.assertNotIn("cache-read-only:", runtime)
        self.assertIn("bash scripts/run_rust_host_tests.sh", runtime)
        self.assertIn("./gradlew :app:testDebugUnitTest :app:compileDebugAndroidTestKotlin", runtime)
        self.assertNotIn("test_native_narration_device.sh", ANDROID.split("\njobs:")[1])
        for workflow in (ANDROID, DEVICE):
            for command in ("system-images;", "avdmanager", "emulator -avd"):
                self.assertNotIn(command, workflow)

    def test_device_requires_manual_dispatch_and_existing_emulator(self):
        self.assertEqual(DEVICE.split("\non:\n")[1].split("\n\n")[0].strip(), "workflow_dispatch:")
        self.assertIn("github.event.repository.default_branch", DEVICE)
        self.assertIn("self-hosted", DEVICE)
        self.assertNotIn("sdkmanager", DEVICE)
        self.assertLess(DEVICE.index("adb devices"), DEVICE.index("bash scripts/test_native_narration_device.sh"))

    def test_preflight_rejects_missing_ambiguous_or_incompatible_devices(self):
        # Exercise the actual workflow shell without contacting adb or a device.
        stub = """
adb() {
  if [[ "$1" != devices && "$ANDROID_SERIAL" != "${DEVICES%%[[:space:]]*}" ]]; then
    return 1
  fi
  case "$*" in
    devices) printf 'List of devices attached\\n%s\\n' "$DEVICES" ;;
    'shell getprop sys.boot_completed') echo 1 ;;
    'shell getprop ro.build.version.sdk') echo "$API" ;;
    'shell getprop ro.product.cpu.abi') echo x86_64 ;;
    'shell getprop ro.build.type') echo userdebug ;;
    'shell su 0 id') echo "uid=$TEST_UID" ;;
    *) return 2 ;;
  esac
}
"""
        online = "emulator-5554\tdevice"
        for devices, api, uid, ok in (
            ("", "35", "0", False),
            ("phone\tdevice", "35", "0", False),
            ("emulator-5554\toffline", "35", "0", False),
            (online + "\nemulator-5556\tdevice", "35", "0", False),
            (online, "34", "0", False),
            (online, "35", "2000", False),
            (online, "35", "0", True),
        ):
            with self.subTest(devices=devices, api=api, uid=uid), tempfile.TemporaryDirectory() as tmp:
                env_file = Path(tmp) / "env"
                result = subprocess.run(
                    ["bash", "-c", stub + PREFLIGHT], cwd=tmp,
                    env=dict(os.environ, DEVICES=devices, API=api, TEST_UID=uid,
                             GITHUB_ENV="env", ANDROID_SERIAL="stale"),
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
                if ok:
                    self.assertEqual(env_file.read_text(), "ANDROID_SERIAL=emulator-5554\n")
                    self.check_device_changes(Path(tmp), env_file.read_text().strip().split("=", 1)[1])
                else:
                    self.assertFalse(env_file.exists())

    def check_device_changes(self, root, serial):
        # Execute the real gate in isolation with stand-ins for adb and Gradle.
        script = WORKFLOWS.parents[1] / "scripts/test_native_narration_device.sh"
        (root / "scripts").mkdir()
        (root / "android").mkdir()
        (root / "scripts/gate.sh").write_text(script.read_text(), newline="\n")
        for name, body in {
            "adb": """echo "adb $ANDROID_SERIAL $*" >> "$TRACE"
[[ " $ONLINE " == *" $ANDROID_SERIAL "* ]] || exit 1
if [[ "$*" == 'shell su 0 id' ]]; then echo 'uid=0'; fi
""",
            "android/gradlew": 'echo "gradle $ANDROID_SERIAL" >> "$TRACE"\n',
        }.items():
            binary = root / name
            binary.write_text("#!/usr/bin/env bash\n" + body, newline="\n")
            binary.chmod(0o755)
        for online, connected in (("emulator-5554 emulator-5556", True), ("emulator-5556", False)):
            with self.subTest(online=online):
                command = 'export PATH="$PWD:$PATH" TRACE="$PWD/trace"; bash scripts/gate.sh'
                result = subprocess.run(
                    ["bash", "-c", command], cwd=root, capture_output=True, text=True,
                    env=dict(os.environ, ONLINE=online, ANDROID_SERIAL=serial),
                )
                trace = root / "trace"
                calls = trace.read_text().splitlines()
                trace.unlink()
                self.assertEqual(result.returncode == 0, connected, result.stderr)
                self.assertTrue(all(call.split()[1] == "emulator-5554" for call in calls), calls)
                if connected:
                    self.assertIn("gradle emulator-5554", calls)
                    self.assertIn("adb emulator-5554 logcat -d", calls)
                else:
                    self.assertEqual(calls, ["adb emulator-5554 shell su 0 id"])
