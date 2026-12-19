"""Drive two signed upgrades with the real launcher and three disposable readers."""
import hashlib
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import shutil
import subprocess
import sys
import threading
import time

work = Path(sys.argv[1])
root = work / "release1" / "unpacked"
state = root / "state"
name = "fqapp-windows-portable-v1.0.207.zip"
entry = root / "fqapp.exe"
helper = root / "download.exe"
shutil.copyfile(work / "download.exe", helper)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def slot(path):
    return digest(path / "slot.signed")


class Assets(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path not in ("/" + name, "/" + name + ".signed"):
            self.send_error(404)
            return
        manifest = self.path.endswith(".signed")
        if mode == "redirect":
            self.send_response(302)
            self.send_header("Location", "https://example.invalid/asset")
            self.end_headers()
            return
        data = (release / self.path[1:]).read_bytes()
        total = len(data)
        requested = self.headers.get("Range")
        requests.append((manifest, requested))
        if requested and mode != "full":
            start = int(requested.removeprefix("bytes=").removesuffix("-"))
            self.send_response(206)
            first = start + int(mode == "wrong-start")
            last = total - 1 - int(mode == "wrong-end")
            length = total + int(mode == "wrong-total")
            if mode != "no-range":
                self.send_header("Content-Range", f"bytes {first}-{last}/{length}")
            data = data[start:]
        else:
            self.send_response(200)
        self.send_header("Content-Length", str(len(data) + int(mode == "wrong-length" and not manifest)))
        self.end_headers()
        if mode == "signature" and manifest or mode == "corrupt" and not manifest:
            data = data[:-1] + bytes([data[-1] ^ 1])
        if not manifest and mode == "cut":
            data = data[:20]
        if not manifest and mode == "interrupt":
            self.wfile.write(data[:700000])
            waiting.set()
            resume.wait(5)
            return
        if not manifest and mode == "cancel":
            self.wfile.write(data[:16])
            waiting.set()
            time.sleep(1)
            return
        try:
            self.wfile.write(data)
        except (ConnectionResetError, ConnectionAbortedError, BrokenPipeError):
            pass  # Bad headers can be rejected before the payload is sent.


def launch(expected, action=""):
    if action:
        (root / "action").write_text(action)
    subprocess.run([entry], cwd=root, check=True, timeout=18)
    assert (root / "events").read_text().splitlines()[-1] == expected
    assert (state / "active").read_text() == expected[0]
    assert (state / "committed").read_text() == expected[0] + " " + slot(
        root / "versions" / expected[0]
    )


def transfer(target, op, fault=""):
    global release, mode
    mode = fault
    requests.clear()
    waiting.clear()
    previous = set(state.glob("transfer-*"))
    release = work / ("release" + str(target))
    source = "A" if target == 2 else "B"
    archive = release / name
    signed = release / (name + ".signed")
    current = root / "versions" / source
    before = slot(current)
    env = os.environ.copy()
    env.update(
        FQ_PORTABLE_ROOT=str(root),
        FQ_PORTABLE_SLOT=source,
        FQ_PORTABLE_ID=before,
        FQ_TEST_PORT=str(server.server_port),
    )
    args = [helper, op, "preview", str(target - 1) * 40, str(target) * 40,
            "1.0.207", digest(work / f"base{target}.zip"), digest(archive),
            str(archive.stat().st_size), digest(signed)]
    if fault == "moved":
        args[-1] = "0" * 64
    with subprocess.Popen(args, cwd=root, env=env, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True) as process:
        if fault == "interrupt":
            assert waiting.wait(10)
            assert process.stdout.readline().startswith("AVAILABLE ")
            progress = process.stdout.readline().split()
            assert progress[0] == "PROGRESS"
            process.kill()
            process.wait(timeout=10)
            resume.set()
            part = state / (digest(signed) + ".part")
            assert int(progress[1]) <= part.stat().st_size < int(progress[2])
            assert before == slot(current) and (state / "active").read_text() == source
            assert not (state / "request").exists()
            print("PASS interrupted helper, durable bytes", part.stat().st_size)
            return
        if fault == "cancel":
            assert waiting.wait(10)
        output = process.communicate("cancel\n" if fault == "cancel" else "", timeout=20)[0]
        code = process.returncode
    assert before == slot(current) and (state / "active").read_text() == source
    assert not (state / "request").exists() and set(state.glob("transfer-*")) <= previous
    if fault and fault != "full":
        assert code == (20 if fault == "cancel" else 21) and "STAGED" not in output, output
        print("PASS protected current slot on", fault)
    else:
        assert code == 0 and output.startswith("AVAILABLE "), output
        assert ("STAGED" in output) == (op == "--stage"), output
    return output


waiting = threading.Event()
resume = threading.Event()
requests = []
original = digest(entry)
with ThreadingHTTPServer(("127.0.0.1", 0), Assets) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    launch("A1-")
    transfer(2, "--check")
    feed = digest(work / "release2" / (name + ".signed"))
    part = state / (feed + ".part")
    archive = (work / "release2" / name).read_bytes()
    for failure in ("signature", "redirect", "corrupt", "moved", "cancel"):
        transfer(2, "--stage", failure)
        assert not part.exists()
        assert not (root / "versions" / "B").exists()
    for failure in ("wrong-start", "wrong-end", "wrong-total", "wrong-length", "no-range"):
        part.write_bytes(archive[:128])
        output = transfer(2, "--stage", failure)
        assert requests == [(True, None), (False, "bytes=128-")]
        assert not part.exists() and "RESUMED" not in output
    unrelated = work / "untouched.bin"
    unrelated.write_bytes(archive[:128])
    os.link(unrelated, part)
    transfer(2, "--stage", "linked")
    assert unrelated.read_bytes() == archive[:128] and not part.exists()
    part.write_bytes(bytes(128))
    transfer(2, "--stage", "bad-prefix")
    assert not part.exists() and not (root / "versions" / "B").exists()
    transfer(2, "--stage", "cut")
    assert part.read_bytes() == archive[:20]
    transfer(2, "--check")
    assert requests == [(True, None)] and part.stat().st_size == 20
    output = transfer(2, "--stage", "full")
    assert requests == [(True, None), (False, "bytes=20-")]
    assert not part.exists() and "RESUMED" not in output
    print("PASS dropped connection and correct 200 replacement")
    launch("B21", "go-1")
    launch("B21")
    transfer(3, "--check")
    part = state / (digest(work / "release3" / (name + ".signed")) + ".part")
    transfer(3, "--stage", "interrupt")
    offset = part.stat().st_size
    total = (work / "release3" / name).stat().st_size
    output = transfer(3, "--stage")
    assert requests == [(True, None), (False, f"bytes={offset}-")]
    assert f"RESUMED {offset} {total}" in output.splitlines() and not part.exists()
    print("PASS valid HTTP 206 and verified ZIP after helper kill", offset, total)
    launch("A32", "go-2")
    launch("A32")
    assert digest(entry) == original
    print("PASS A -> B -> new A, same entry, same profile, signed ZIP and HTTP")
    (root / "versions" / "A" / "flutter_windows.dll").unlink()
    launch("B22")
    assert digest(entry) == original and (state / "rollback.txt").exists()
    print("PASS new A missing DLL -> previous B")
    transfer(3, "--stage")
    launch("A32", "go-2")
    assert digest(entry) == original
    print("PASS re-download after recovery")
    server.shutdown()
