import os
from pathlib import Path
import subprocess
import textwrap
import unittest


WORKFLOWS = Path(__file__).resolve().parents[1] / "workflows"
ANDROID = (WORKFLOWS / "android-apk.yml").read_text(encoding="utf-8")
DEVICE = (WORKFLOWS / "android-narration-device.yml").read_text(encoding="utf-8")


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
        preflight = textwrap.dedent(DEVICE.split("        run: |\n", 1)[1].split("\n\n", 1)[0])
        # Exercise the actual workflow shell without contacting adb or a device.
        stub = """
adb() {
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
            with self.subTest(devices=devices, api=api, uid=uid):
                result = subprocess.run(
                    ["bash", "-c", stub + preflight],
                    env=dict(os.environ, DEVICES=devices, API=api, TEST_UID=uid),
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
