#!/usr/bin/env python3
"""Launch an allowlisted isolated native QA bundle through LaunchServices.

Unlike executing Contents/MacOS directly, open requests a foreground app
session. Its exit status alone never proves that the Swift checks ran.
"""
import argparse
import ctypes
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import time
import uuid

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--app", type=Path, required=True)
p.add_argument("--output", type=Path, required=True)
p.add_argument("--suite", choices=("profile","bottom-map"), required=True)
p.add_argument("--name", required=True)
p.add_argument("--timeout", type=int, default=240)
args = p.parse_args()
if args.timeout <= 0:
    p.error("Timeout must be positive")
app = args.app.resolve(strict=True)
out = args.output.resolve(strict=True)
with (app / "Contents/Info.plist").open("rb") as f:
    info = plistlib.load(f)
suites = {
    "profile": ("io.github.kip0vv.SimpleNotes.settings-redesign-qa", "SettingsRedesign",
                ("profile-seed","profile-cold","profile-photo-probe")),
    "bottom-map": ("io.github.kip0vv.SimpleNotes.bottom-map-acceptance", "BottomMapAcceptance",
                   ("acceptance","restart-seed","restart-check","alert-probe")),
}
domain, expected_exe, modes = suites[args.suite]
if args.name not in modes or info.get("CFBundleIdentifier") != domain or info.get("CFBundleExecutable") != expected_exe:
    p.error("Refusing to launch anything other than the selected dedicated QA application and mode")
exe = (app / "Contents/MacOS" / expected_exe).resolve(strict=True)
fixture_env = {}
if args.suite == "profile":
    fixture = Path(os.environ["KNOTA_SETTINGS_FIXTURE"]).resolve(strict=True)
    if fixture.parent != Path("/tmp").resolve() or not fixture.name.startswith("KnotaSettingsRedesign-"):
        p.error("Refusing non-synthetic profile fixture")
    fixture_env["KNOTA_SETTINGS_FIXTURE"] = str(fixture)
    fixture_env["KNOTA_SETTINGS_SNAPSHOTS"] = os.environ.get("KNOTA_SETTINGS_SNAPSHOTS", str(out / "snapshots"))
else:
    if args.name in ("restart-seed","restart-check"):
        fixture = Path(os.environ["BOTTOM_MAP_RESTART_FIXTURE"]).resolve(strict=True)
        if fixture.parent != Path("/tmp").resolve() or not fixture.name.startswith("knota-bottom-map-restart."):
            p.error("Refusing non-synthetic restart fixture")
        fixture_env["BOTTOM_MAP_RESTART_FIXTURE"] = str(fixture)
    fixture_env["BOTTOM_MAP_SNAPSHOTS"] = os.environ.get("BOTTOM_MAP_SNAPSHOTS", str(out / "snapshots"))
token = uuid.uuid4().hex
prefix = out / f"{args.name}.launch-{token}"
started = Path(str(prefix) + ".started.json")
done = Path(str(prefix) + ".done.json")
log = Path(str(prefix) + ".stdout.log")
err = Path(str(prefix) + ".stderr.log")
lslog = Path(str(prefix) + ".open.log")
sample = out / f"{args.name}.sample.txt"
for path in (log, err, lslog):
    path.touch(exist_ok=False)
envs = {
    **fixture_env,
    "TZ": os.environ.get("TZ", "UTC"),
    "KNOTA_QA_LAUNCH_TOKEN": token,
    "KNOTA_QA_LAUNCH_STARTED": str(started),
    "KNOTA_QA_LAUNCH_DONE": str(done),
}
cmd = ["/usr/bin/open", "-n", "-W", "-F", "--stdout", str(log), "--stderr", str(err)]
for k, v in envs.items():
    cmd.extend(("--env", f"{k}={v}"))
cmd.extend((str(app), "--args", "--" + args.name))
try:
    bootstrap = subprocess.run(["/bin/launchctl", "print", f"gui/{os.getuid()}"],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=4)
    console_uid_matches = os.stat("/dev/console").st_uid == os.getuid()
    print(f"GUI BOOTSTRAP launchctlStatus={bootstrap.returncode} consoleUIDMatches={console_uid_matches}", flush=True)
except (OSError, subprocess.TimeoutExpired) as e:
    print(f"GUI BOOTSTRAP evidence unavailable: {type(e).__name__}", flush=True)
print(f"LAUNCHSERVICES foreground request bundle={app}, mode={args.name}, token={token}", flush=True)
with lslog.open("wb") as launch_output:
    launcher = subprocess.Popen(cmd, stdout=launch_output, stderr=subprocess.STDOUT)

positions = {path: 0 for path in (log, err, lslog)}
def drain():
    for path, offset in positions.items():
        with path.open("rb") as f:
            f.seek(offset)
            data = f.read()
        if data:
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
            positions[path] += len(data)

def marker(path):
    try:
        value = json.loads(path.read_text())
    except (OSError, ValueError):
        return None
    if value.get("token") != token:
        raise RuntimeError("Invalid QA launch marker token")
    return value

# proc_pidpath verifies identity independent of argv or truncated ps output.
libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
libproc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
libproc.proc_pidpath.restype = ctypes.c_int
def exact_qa_pid(pid):
    buf = ctypes.create_string_buffer(4096)
    if isinstance(pid, int) and pid > 0 and libproc.proc_pidpath(pid, buf, len(buf)) > 0:
        return Path(os.fsdecode(buf.value)).resolve() == exe
    return False

def stop_exact_qa(pid):
    if not exact_qa_pid(pid):
        return
    print(f"Collecting stack from isolated QA PID {pid}", flush=True)
    try:
        subprocess.run(["/usr/bin/sample", str(pid), "3", "1", "-file", str(sample)],
                       check=False, timeout=15)
        if sample.is_file():
            print(sample.read_text(errors="replace")[:20000], flush=True)
    except (OSError, subprocess.TimeoutExpired) as e:
        print("Sample unavailable:", e, flush=True)
    if exact_qa_pid(pid):
        os.kill(pid, signal.SIGTERM)
    limit = time.monotonic() + 6
    while exact_qa_pid(pid) and time.monotonic() < limit:
        time.sleep(.1)
    if exact_qa_pid(pid):
        os.kill(pid, signal.SIGKILL)

deadline = time.monotonic() + args.timeout
launch = None
identity_confirmed = False
alert_begin = None
alert_watchdog = False
while launcher.poll() is None and time.monotonic() < deadline:
    drain()
    if launch is None:
        launch = marker(started)
        if launch:
            identity_confirmed = exact_qa_pid(launch["pid"])
            print(f"LAUNCHSERVICES QA started pid={launch['pid']} identityConfirmed={identity_confirmed}", flush=True)
    # The previously sampled hang occurs synchronously in NSAlert.init before
    # even the first acceptance assertion. Do not wait the entire 480-second
    # scenario budget if that precise milestone stalls.
    if args.suite=="bottom-map" and args.name=="acceptance" and alert_begin is not False:
        content=log.read_bytes() if log.is_file() else b""
        if b"ALERT REGRESSION CONSTRUCTED" in content:
            alert_begin=False
        elif b"ALERT REGRESSION BEGIN" in content:
            if alert_begin is None:alert_begin=time.monotonic()
            elif time.monotonic()-alert_begin>90:
                alert_watchdog=True
                break
    time.sleep(.05)
drain()
launch = launch or marker(started)
completed = marker(done)
if launcher.poll() is None:
    reason = "NSAlert.init milestone blocked for >90s" if alert_watchdog else f"QA exceeded {args.timeout}s"
    print(f"FAIL: LaunchServices {reason}; started={launch}, completion={completed}, identityConfirmed={identity_confirmed}", flush=True)
    if launch:
        stop_exact_qa(launch["pid"])
    launcher.terminate()
    try:
        launcher.wait(timeout=5)
    except subprocess.TimeoutExpired:
        launcher.kill()
        launcher.wait()
    drain()
    sys.exit(124)
if launcher.returncode != 0 or not identity_confirmed or not launch or not completed or (
    launch.get("pid") != completed.get("pid") or completed.get("phase") != "passed"
    or not isinstance(completed.get("checks"), int) or completed["checks"] <= 0
):
    print(f"FAIL: LaunchServices exit={launcher.returncode}; started={launch}, completion={completed}, identityConfirmed={identity_confirmed}", flush=True)
    if launch:
        stop_exact_qa(launch["pid"])
    sys.exit(1)
print(f"LAUNCHSERVICES PASS: pid={completed['pid']} checks={completed['checks']} (exact executable identity and completion marker verified, app terminated)", flush=True)
