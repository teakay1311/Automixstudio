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
with tempfile.TemporaryDirectory(prefix="automix-native-identity-") as directory:
    output = Path(directory)
    args = shlex.split(row["command"])
    args[args.index("-o") + 1] = str(output / "identity.o")
    args[args.index("-c") + 1] = str(source)
    subprocess.run(args, cwd=row["directory"], check=True)
    args = shlex.split((build / "CMakeFiles/PluginWorker.dir/link.txt").read_text())
    args = [str(output / "identity.o") if arg.endswith("PluginWorker/src/main.cpp.o") else arg for arg in args]
    args[args.index("-o") + 1] = str(output / "identity")
    subprocess.run(args, cwd=build, check=True)
    subprocess.run([str(output / "identity")], check=True)
