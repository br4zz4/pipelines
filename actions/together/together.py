#!/usr/bin/env python3
"""together — run the deployment and migrate hooks of one module at the same time.

`run` starts both hooks, each with the environment actions/step saved for it, and waits
for both. It exits with the code of the deployment. The migrate output is kept for
`report`, which prints it and exits with the code of the migrate. No process started
here outlives the step.

Usage: together.py run|report

Environment: RUNNER_TEMP, GITHUB_STEP_SUMMARY.
"""

import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HOOKS = ("deployment", "migrate")
RUNNER_PREFIXES = ("GITHUB_", "RUNNER_", "ACTIONS_")
FILE_COMMANDS = ("GITHUB_OUTPUT", "GITHUB_ENV", "GITHUB_PATH", "GITHUB_STATE", "GITHUB_STEP_SUMMARY")
HERE = os.path.dirname(os.path.abspath(__file__))
HOOK = os.path.join(os.path.dirname(HERE), "hook", "hook.sh")
GRACE_SECONDS = 5
SKIPPED = "skipped"


class Cancelled(Exception):
    pass


def folder():
    return os.path.join(os.environ["RUNNER_TEMP"], "pipelines-hooks")


def place(name):
    return os.path.join(folder(), name)


def remove(path):
    try:
        os.remove(path)
    except FileNotFoundError:
        pass


def write_result(value):
    with open(place("migrate.result"), "w", encoding="utf-8") as handle:
        handle.write(f"{value}\n")


def exit_code(returncode):
    return 128 - returncode if returncode < 0 else returncode


def environment(snapshot, scratch):
    """The snapshot of the hook, with the variables of the runner taken from this step."""
    env = {key: value for key, value in snapshot.items() if not key.startswith(RUNNER_PREFIXES)}
    env.update({key: value for key, value in os.environ.items() if key.startswith(RUNNER_PREFIXES)})
    for name in FILE_COMMANDS:
        env[name] = os.path.join(scratch, name)
        open(env[name], "w", encoding="utf-8").close()
    return env


def start(snapshot, scratch, output):
    return subprocess.Popen(
        ["sh", HOOK],
        env=environment(snapshot, scratch),
        stdout=output,
        stderr=output,
        start_new_session=True,
    )


def group_alive(process):
    process.poll()
    try:
        os.killpg(process.pid, 0)
    except (ProcessLookupError, PermissionError):
        return False
    return True


def signal_group(process, number):
    try:
        os.killpg(process.pid, number)
    except (ProcessLookupError, PermissionError):
        pass


def stop(processes):
    """Terminate whatever is left of the process groups, killing what ignores it."""
    alive = [process for process in processes if group_alive(process)]
    for process in alive:
        signal_group(process, signal.SIGTERM)
    deadline = time.monotonic() + GRACE_SECONDS
    while alive and time.monotonic() < deadline:
        time.sleep(0.1)
        alive = [process for process in alive if group_alive(process)]
    for process in alive:
        signal_group(process, signal.SIGKILL)
    for process in processes:
        process.wait()


def append_summaries(scratches):
    target = os.environ.get("GITHUB_STEP_SUMMARY")
    if not target:
        return
    with open(target, "ab") as handle:
        for scratch in scratches:
            path = os.path.join(scratch, "GITHUB_STEP_SUMMARY")
            if os.path.isfile(path):
                with open(path, "rb") as source:
                    shutil.copyfileobj(source, handle)


def cancel(number, frame):
    raise Cancelled()


def run():
    os.makedirs(folder(), mode=0o700, exist_ok=True)
    remove(place("migrate.result"))
    remove(place("migrate.log"))
    processes, scratches = {}, []
    signal.signal(signal.SIGINT, cancel)
    signal.signal(signal.SIGTERM, cancel)
    try:
        snapshots = {}
        for hook in HOOKS:
            if os.path.isfile(place(f"{hook}.json")):
                with open(place(f"{hook}.json"), encoding="utf-8") as handle:
                    snapshots[hook] = json.load(handle)
        if "deployment" not in snapshots:
            print("::error::deployment was not set up: there is no environment to run it with")
            return 1
        if "migrate" not in snapshots:
            write_result(SKIPPED)
        sys.stdout.flush()
        for hook, snapshot in snapshots.items():
            scratch = tempfile.mkdtemp(prefix=f"{hook}-", dir=folder())
            scratches.append(scratch)
            if hook == "migrate":
                descriptor = os.open(place("migrate.log"), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
                with os.fdopen(descriptor, "wb") as log:
                    processes[hook] = start(snapshot, scratch, log)
            else:
                processes[hook] = start(snapshot, scratch, None)
        codes = {hook: exit_code(process.wait()) for hook, process in processes.items()}
    except Cancelled:
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        stop(list(processes.values()))
        if "migrate" in processes:
            write_result(exit_code(processes["migrate"].returncode))
        print("::error::cancelled")
        return 143
    finally:
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        stop(list(processes.values()))
        append_summaries(scratches)
        for scratch in scratches:
            shutil.rmtree(scratch, ignore_errors=True)
        for hook in HOOKS:
            remove(place(f"{hook}.json"))
    if "migrate" in codes:
        write_result(codes["migrate"])
    if codes["deployment"]:
        print(f"::error::deployment failed (exit {codes['deployment']})")
    return codes["deployment"]


def report():
    try:
        with open(place("migrate.result"), encoding="utf-8") as handle:
            result = handle.read().strip()
    except FileNotFoundError:
        print("::error::migrate did not finish")
        return 1
    if result == SKIPPED:
        print("no ci/deploy/migrate.sh: skipping (optional hook)")
        return 0
    with open(place("migrate.log"), "rb") as handle:
        log = handle.read()
    sys.stdout.buffer.write(log)
    if log and not log.endswith(b"\n"):
        sys.stdout.buffer.write(b"\n")
    sys.stdout.flush()
    remove(place("migrate.log"))
    remove(place("migrate.result"))
    code = int(result)
    if code:
        print(f"::error::migrate failed (exit {code})")
    return code


def main():
    commands = {"run": run, "report": report}
    if len(sys.argv) != 2 or sys.argv[1] not in commands:
        print("::error::usage: together.py run|report")
        return 2
    return commands[sys.argv[1]]()


if __name__ == "__main__":
    sys.exit(main())
