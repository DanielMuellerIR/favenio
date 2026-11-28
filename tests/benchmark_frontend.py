"""Measure a built main app through its normal local search controller."""

import argparse
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import threading
import time
import uuid


class Controller:
    def __init__(self, program, runtime):
        self.program = program
        self.mac = program.suffix == ".app"
        self.runtime = runtime
        self.binding = {}

    def command(self, fixture):
        if self.mac:
            return [self.program / "Contents/MacOS/Favenio", "--control-test-host"]
        return [self.program, "--directory", fixture]

    def request(self, operation, **fields):
        data = json.dumps({
            "version": 1, "id": str(uuid.uuid4()), "deadline": time.time() + 5,
            "operation": operation, **self.binding, **fields,
        }).encode()
        if self.mac:
            reply = subprocess.run(
                [self.program / "Contents/Helpers/favenio-control", "--no-launch", "--request", "-"],
                input=data, capture_output=True, timeout=6,
            ).stdout
        else:
            with socket.socket(socket.AF_UNIX) as stream:
                stream.settimeout(6)
                stream.connect(str(self.runtime / "org.favenio.Main.search-control.v1.sock"))
                stream.sendall(struct.pack("!I", len(data)) + data)
                with stream.makefile("rb") as source:
                    size, = struct.unpack("!I", source.read(4))
                    if size > 1_048_576:
                        raise RuntimeError("Steuerungsantwort überschreitet 1 MiB.")
                    reply = source.read(size)
        result = json.loads(reply)
        if error := result.get("error"):
            raise RuntimeError(error)
        return result


def rss_mib(pid, mac):
    if mac:
        output = subprocess.check_output(["/bin/ps", "-o", "rss=", "-p", str(pid)], text=True)
        return int(output.strip()) / 1024
    with Path(f"/proc/{pid}/status").open() as status:
        return next(int(line.split()[1]) / 1024 for line in status if line.startswith("VmHWM:"))


def measure(program, scratch, fixture, hits):
    with tempfile.TemporaryDirectory(prefix="fv-", dir=scratch) as run:
        runtime = Path(run)
        controller = Controller(program, runtime)
        peak = []
        stop = threading.Event()
        with (runtime / "app.log").open("wb") as log:
            started = time.perf_counter()
            app = subprocess.Popen(
                controller.command(fixture), stdout=log, stderr=subprocess.STDOUT,
                env={**os.environ, "XDG_RUNTIME_DIR": run, "GTK_A11Y": "none"},
            )

        def sample_rss():
            while not stop.is_set():
                try:
                    peak.append(rss_mib(app.pid, controller.mac))
                except (OSError, subprocess.CalledProcessError, ValueError):
                    break
                stop.wait(0.05)

        sampler = threading.Thread(target=sample_rss)
        sampler.start()
        try:
            deadline = started + 15
            while True:
                try:
                    capabilities = controller.request("capabilities")
                    break
                except (OSError, ValueError, RuntimeError) as error:
                    if time.perf_counter() >= deadline or app.poll() is not None:
                        raise RuntimeError((runtime / "app.log").read_text()) from error
                    time.sleep(0.015)
            ready = time.perf_counter()
            controller.binding = {key: capabilities[key] for key in ("runtimeID", "windowID")}
            controller.request("configure", configuration={
                "pattern": "favenio-bench-", "root": str(fixture), "options": [],
            })
            begin = time.perf_counter()
            run_id = controller.request("start")["status"]["runID"]
            first = None
            while True:
                status = controller.request("status")["status"]
                now = time.perf_counter()
                if status["runID"] != run_id:
                    raise RuntimeError("Ein anderer Suchlauf hat übernommen.")
                if first is None and status["count"] > 0:
                    first = now
                if status["state"] != "running":
                    break
                if now - begin > 120:
                    raise TimeoutError(status)
                time.sleep(0.015)
            if status["state"] != "completed" or status["count"] != hits or first is None:
                raise RuntimeError(status)
            stop.set()
            sampler.join()
            peak.append(rss_mib(app.pid, controller.mac))
            return {
                "hits": hits,
                "ready_ms": (ready - started) * 1000,
                "first_ms": (first - begin) * 1000,
                "search_seconds": now - begin,
                "hits_per_second": hits / (now - begin),
                "app_peak_mib": max(peak),
                "rss": "sampled 50 ms" if controller.mac else "VmHWM",
            }
        finally:
            stop.set()
            sampler.join()
            if app.poll() is None:
                app.terminate()
                try:
                    app.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    app.kill()
                    app.wait()


def measure_engine(script, fixture, hits):
    command = ["/usr/bin/python3", "-u", script, "--json", "--search-report",
               "--json-path-bytes", "--progress", "--no-archives",
               "--", "favenio-bench-", fixture]
    start = time.perf_counter()
    first = None
    count = 0
    with subprocess.Popen(command, stdout=subprocess.PIPE) as child:
        for line in child.stdout:
            if b'"type":"hitV2"' in line or b'"type": "hitV2"' in line:
                if first is None:
                    first = time.perf_counter()
                count += 1
        child.wait(timeout=30)
    elapsed = time.perf_counter() - start
    if count != hits or child.returncode != 0 or first is None:
        raise RuntimeError(f"Suchkern lieferte {count} Treffer (Exit {child.returncode}).")
    return {"hits": count, "first_ms": (first - start) * 1000,
            "search_seconds": elapsed, "hits_per_second": count / elapsed}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("program", type=Path, help="macOS Favenio.app or Linux launch")
    parser.add_argument("--scratch", type=Path, required=True)
    parser.add_argument("--hits", type=int, default=100_000)
    parser.add_argument("--repetitions", type=int, default=3)
    parser.add_argument("--engine-only", action="store_true", help="Measure favenio.py directly")
    parser.add_argument("--compare", type=Path, help="Second version, alternating on the same fixture")
    args = parser.parse_args()
    if args.hits < 1 or args.repetitions < 1:
        parser.error("hits and repetitions must be positive")
    program, scratch = args.program.resolve(), args.scratch.resolve()
    with tempfile.TemporaryDirectory(prefix="fv-data-", dir=scratch) as data:
        fixture = Path(data)
        for index in range(args.hits):
            (fixture / f"favenio-bench-{index:06}.txt").touch()
        versions = [("baseline", program), ("candidate", args.compare.resolve())] if args.compare else [(None, program)]
        for repeat in range(args.repetitions):
            for label, executable in (versions if repeat % 2 == 0 else reversed(versions)):
                result = (measure_engine(executable, fixture, args.hits) if args.engine_only
                          else measure(executable, scratch, fixture, args.hits))
                if label is not None:
                    result["version"] = label
                print(json.dumps({"repeat": repeat + 1, **result}), flush=True)


if __name__ == "__main__":
    main()
