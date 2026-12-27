#!/usr/bin/env python3
"""Run an isolated native QA process, failing with a stack on a GUI hang."""
import argparse
import subprocess
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--sample", required=True, help="Diagnostic stack output on timeout")
parser.add_argument("--timeout", type=int, default=480)
parser.add_argument("command", nargs=argparse.REMAINDER)
args = parser.parse_args()
if args.command and args.command[0] == "--":
    args.command.pop(0)
if not args.command or args.timeout <= 0:
    parser.error("a command and positive timeout are required")
process = subprocess.Popen(args.command)
try:
    sys.exit(process.wait(timeout=args.timeout))
except subprocess.TimeoutExpired:
    print(f"FAIL: native test exceeded {args.timeout} seconds (pid {process.pid})", flush=True)
    try:
        subprocess.run(["/usr/bin/sample", str(process.pid), "3", "1", "-file", args.sample],
                       timeout=15, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"Unable to collect native stack: {error}", flush=True)
    process.terminate()
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
    sys.exit(124)
