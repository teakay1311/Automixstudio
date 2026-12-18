"""Run identity boundary fixtures against a CMake Unix Makefiles worker build.
Configure with -DCMAKE_EXPORT_COMPILE_COMMANDS=ON, then build PluginWorker first.
Usage: python3 NativeWorkers/tests/run_identity_selection.py /path/to/native-build
"""
from pathlib import Path
import json
import shlex
import subprocess
import sys
import tempfile

build = Path(sys.argv[1]).resolve()
source = Path(__file__).with_name("identity_selection.cpp").resolve()
row = next(row for row in json.loads((build / "compile_commands.json").read_text())
           if row["file"].endswith("/PluginWorker/src/main.cpp"))
worker_source = source.parent.parent / "PluginWorker/src/main.cpp"
if Path(row["file"]).resolve() != worker_source.resolve():
    raise SystemExit("Compile database does not belong to this source checkout")
with tempfile.TemporaryDirectory(prefix="automix-native-identity-") as directory:
    output = Path(directory)
    args = shlex.split(row["command"])
    args[args.index("-o") + 1] = str(output / "identity.o")
    args[args.index("-c") + 1] = str(source)
    subprocess.run(args, cwd=row["directory"], check=True)
    args = shlex.split((build / "CMakeFiles/PluginWorker.dir/link.txt").read_text())
    if sum(arg.endswith("PluginWorker/src/main.cpp.o") for arg in args) != 1:
        raise SystemExit("Expected exactly one worker main object in link command")
    args = [str(output / "identity.o") if arg.endswith("PluginWorker/src/main.cpp.o") else arg for arg in args]
    args[args.index("-o") + 1] = str(output / "identity")
    subprocess.run(args, cwd=build, check=True)
    negative = subprocess.run([str(output / "identity"), "--negative-control"], capture_output=True, text=True)
    if negative.returncode != 73 or "IDENTITY_CHECK_FAILED: false" not in negative.stderr:
        raise SystemExit(f"Negative control did not fail as expected: {negative.returncode} {negative.stderr}")
    positive = subprocess.run([str(output / "identity")], capture_output=True, text=True)
    if positive.returncode != 0:
        sys.stderr.write(positive.stderr)
        raise SystemExit(positive.returncode)
    if positive.stdout.strip() != "PASS IDENTITY_CHECKS_EXECUTED=11":
        raise SystemExit("Positive control did not execute all 11 checks")
    print("PASS negative control: exit=73")
    print(positive.stdout, end="")
