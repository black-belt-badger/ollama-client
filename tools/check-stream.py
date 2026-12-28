"""Check the bounded stream reader and replay the observable traces."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
from tempfile import TemporaryDirectory
import time

ROOT = Path(__file__).resolve().parents[1]
TOOLS = Path(os.environ.get("QUINT_TOOLS_DIR", ROOT / ".stack-work/stream-tools"))
QUINT = "0.35.1"
APALACHE = "0.62.4"


def asset(work, repo, version, name, digest):
    cached = TOOLS / name
    target = work / name
    if cached.exists():
        shutil.copyfile(cached, target)
    else:
        url = f"https://github.com/{repo}/releases/download/v{version}/{name}"
        subprocess.run(["curl", "-fsSL", "--retry", "2", "--max-time", "120",
                        "-o", target, url], check=True)
    with target.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
            raise RuntimeError(f"Incorrect SHA-256 for {name}")
    if not cached.exists():
        TOOLS.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(target, cached)
    return target


def compile_model(work):
    quint = asset(work, "quint-co/quint", QUINT, "quint-linux-amd64",
                  "f0fd6a0ce630fe581efb36af075d61a33a1d7070645deaca733d94b7860a6ec5")
    bundle = asset(work, "apalache-mc/apalache", APALACHE, "apalache.tgz",
                   "8ac8488422c30d552735bae11b92a2d014d8e02e8608702acc08f9a2d8a9abb2")
    quint.chmod(0o700)
    dist = work / f"apalache-dist-{APALACHE}"
    dist.mkdir()
    subprocess.run(["tar", "-xzf", bundle, "-C", dist], check=True)
    jar = dist / "apalache/lib/apalache.jar"
    env = dict(os.environ, QUINT_HOME=str(work), APALACHE_JAR=str(jar))
    shutil.copyfile(ROOT / "design/stream/Stream.qnt", work / "Stream.qnt")
    # Keep concurrent runs independent of an existing local Apalache server.
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    subprocess.run([quint, "compile", "Stream.qnt", "--target=tlaplus", "--out=Stream.tla",
                    f"--apalache-version={APALACHE}", f"--server-endpoint=localhost:{port}"],
                   cwd=work, env=env, check=True, timeout=90)
    return jar


def check(work, jar, step, invariants, expected=None):
    config = work / "Stream.cfg"
    config.write_text(f"INIT init\nNEXT {step}\nINVARIANTS {invariants}\n")
    trace = f"{invariants.split()[0]}.json"
    print(f"Checking {step} against {invariants}", flush=True)
    result = subprocess.run(
        ["java", "-XX:+UseParallelGC", "-Xmx512m", "-cp", jar, "tlc2.TLC",
         "-workers", "1", "-fp", "0", "-seed", "1", "-dumpTrace", "json", trace, "Stream.tla"],
        cwd=work, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    log = result.stdout
    coverage = re.search(r"^\d+ states generated, ([1-9]\d*) distinct states found, (\d+) states left on queue\.$",
                         log, re.MULTILINE)
    if not coverage or "Finished computing initial states: 1728 distinct states generated" not in log:
        raise RuntimeError(log)
    print("1728 inputs,", coverage.group())
    errors = [line for line in log.splitlines() if line.startswith("Error:")]
    if expected is None:
        if (result.returncode != 0 or errors or coverage.groups() != ("6471", "0")
                or "Model checking completed. No error has been found." not in log):
            raise RuntimeError(log)
        return

    if result.returncode != 12 or errors != [f"Error: Invariant {invariants} is violated.",
                                             "Error: The behavior up to this point is:"]:
        raise RuntimeError(log)
    print(f"Expected violation of {invariants} (TLC exit 12)")
    states = [state["s"] for _, state in json.loads((work / trace).read_text())["counterexample"]["state"]]
    for state in states:
        print(" ", json.dumps(state, sort_keys=True))
    end = states[-1]
    if (end["result"], end["events"]) != expected:
        raise RuntimeError(f"Unexpected result or event history in {trace}")
    if step == "faultyStep":
        before = states[-2]
        if (before["result"] != "Stopped" or before["events"] != ["Read", "Decode", "Stop"]
                or before["buffer"][:1] != ["Terminal"] or before["buffer"][1:] != end["buffer"]
                or before["unread"] != end["unread"]):
            raise RuntimeError("The fault must consume a buffered terminal after Stop")


def main():
    start = time.monotonic()
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    dirty = subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)
    print(f"Revision {revision}{' (modified)' if dirty else ''}")
    if "EXPECTED_SHA" in os.environ and (revision != os.environ["EXPECTED_SHA"] or dirty):
        raise RuntimeError("Expected a clean checkout of the requested revision")
    java = subprocess.check_output(["java", "--version"], text=True).splitlines()[0]
    if not re.match(r"\S+ 21[. ]", java):
        raise RuntimeError(f"Expected Java 21, found {java}")
    print(f"Quint {QUINT}, Apalache {APALACHE} with bundled TLC, {java}", flush=True)
    with TemporaryDirectory() as directory:
        work = Path(directory)
        jar = compile_model(work)
        check(work, jar, "step", "noLaterWork exclusive outcome")
        check(work, jar, "step", "noBufferedStop", ("Stopped", ["Read", "Decode", "Stop"]))
        check(work, jar, "step", "noCompletion", ("Completed", ["Read", "Decode", "Final"]))
        check(work, jar, "step", "noMalformed", ("MalformedResponse", ["Read", "Decode"]))
        check(work, jar, "step", "noIncomplete", ("IncompleteStream", ["Read", "Decode", "Continue", "EOF"]))
        check(work, jar, "step", "noResidual", ("Completed", ["Read", "Decode", "Continue", "EOF", "Decode", "Final"]))
        check(work, jar, "faultyStep", "noLaterWork", ("Completed", ["Read", "Decode", "Stop", "Decode", "Final"]))
    print(f"All stream checks passed in {time.monotonic() - start:.1f} s")


if __name__ == "__main__":
    main()
