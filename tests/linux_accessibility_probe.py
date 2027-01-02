"""GTK-Fenster auf einem privaten X11-Display über AT-SPI und echte Eingaben prüfen."""

import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import time
import uuid
import zipfile

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib  # noqa: E402

def wait_for(predicate, description, seconds=8):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.06)
    raise AssertionError(description)


def descendants(node):
    yield node
    for index in range(min(node.get_child_count(), 160)):
        child = node.get_child_at_index(index)
        if child is not None:
            yield from descendants(child)


def find(name, frame=None):
    try:
        root = frame or Atspi.get_desktop(0)
        return next(
            (
                node for node in descendants(root)
                if node.get_name() == name
                and node.get_state_set().contains(Atspi.StateType.SHOWING)
            ),
            None,
        )
    except GLib.Error:
        return None


def view(name, frame=None):
    return wait_for(lambda: find(name, frame), f"UI element missing: {name}")


def find_window(title):
    try:
        return next((
            node for node in descendants(Atspi.get_desktop(0))
            if node.get_role() in (Atspi.Role.FRAME, Atspi.Role.DIALOG)
            and node.get_name() == title
            and node.get_state_set().contains(Atspi.StateType.SHOWING)
        ), None)
    except GLib.Error:
        return None


def window(title):
    return wait_for(lambda: find_window(title), f"Window missing: {title}")


def x(*args):
    subprocess.run(["xdotool", *args], check=True, timeout=4)


def native_window(title):
    windows = subprocess.check_output(
        ["xdotool", "search", "--onlyvisible", "--name", f"^{title}$"],
        text=True,
        timeout=4,
    ).splitlines()

    def size(window):
        geometry = subprocess.check_output(
            ["xdotool", "getwindowgeometry", "--shell", window], text=True, timeout=4,
        )
        fields = dict(line.split("=", 1) for line in geometry.splitlines() if "=" in line)
        return int(fields["WIDTH"]) * int(fields["HEIGHT"])

    return max(windows, key=size)


def click(node, button="1"):
    area = node.get_component_iface().get_extents(Atspi.CoordType.WINDOW)
    assert area.width > 0 and area.height > 0, (node.get_name(), area)
    frame = node
    while frame.get_role() not in (Atspi.Role.FRAME, Atspi.Role.DIALOG):
        frame = frame.get_parent()
        assert frame is not None, f"No window for {node.get_name()}"
    window = native_window(frame.get_name())
    x("windowfocus", "--sync", window)
    x("mousemove", "--window", window, str(area.x + area.width // 2),
      str(area.y + area.height // 2), "click", button)


def activate(name, frame=None):
    node = view(name, frame)
    action = node.get_action_iface()
    if action is None or Atspi.Action.get_n_actions(action) == 0:
        click(node)
    else:
        assert Atspi.Action.do_action(action, 0), f"Could not activate {name}"
    return node


def replace_text(name, value, frame=None):
    field = view(name, frame)
    click(field)
    x("key", "ctrl+a")
    if value:
        x("type", "--clearmodifiers", "--", value)
    else:
        x("key", "BackSpace")
    interface = field.get_text_iface()
    if interface is not None:
        wait_for(
            lambda: Atspi.Text.get_text(interface, 0, -1) == value,
            f"Keyboard input did not reach {name}",
            seconds=3,
        )


def request(endpoint, operation, **fields):
    with socket.socket(socket.AF_UNIX) as stream:
        stream.settimeout(8)
        stream.connect(str(endpoint))
        data = json.dumps(dict(
            version=1, id=str(uuid.uuid4()), deadline=time.time() + 8,
            operation=operation, **fields,
        )).encode()
        stream.sendall(struct.pack("!I", len(data)) + data)
        with stream.makefile("rb") as reader:
            size, = struct.unpack("!I", reader.read(4))
            assert 0 < size <= 1_048_576, size
            return json.loads(reader.read(size))


def text_contains(fragment, frame):
    try:
        for node in descendants(frame):
            if fragment in (node.get_name() or ""):
                return True
            if node.get_role() == Atspi.Role.TEXT:
                interface = node.get_text_iface()
                if interface is not None and fragment in Atspi.Text.get_text(interface, 0, -1):
                    return True
    except GLib.Error:
        return False
    return False


def screenshot(title, target):
    evidence = os.environ.get("FAVENIO_EVIDENCE_DIR")
    if not evidence:
        return
    window = native_window(title)
    subprocess.run(
        ["import", "-window", window, str(Path(evidence) / target)],
        check=True,
        timeout=4,
    )


def main():
    launcher = Path(sys.argv[1]).resolve()
    Atspi.init()
    with (
        tempfile.TemporaryDirectory(prefix="favenio-accessibility-") as directory,
        tempfile.TemporaryDirectory(prefix="fv-", dir=os.environ.get("XDG_RUNTIME_DIR")) as runtime_dir,
    ):
        root = Path(directory)
        fixture = root / "files"
        fixture.mkdir()
        (fixture / "left").mkdir()
        (fixture / "right").mkdir()
        (fixture / "left" / "needle-alpha.txt").write_text("ordinary text\n")
        (fixture / "right" / "bravo.log").write_text("needle content match\n")
        with zipfile.ZipFile(fixture / "archive.zip", "w") as archive:
            archive.writestr("needle-packed.txt", "archive example\n")
        runtime = Path(runtime_dir)
        config = root / "config"
        config.mkdir()
        data = root / "data"
        data.mkdir()
        state = root / "state"
        state.mkdir()
        environment = dict(
            os.environ, GTK_A11Y="atspi", GDK_BACKEND="x11", FAVENIO_LANG="en",
            XDG_RUNTIME_DIR=str(runtime), XDG_CONFIG_HOME=str(config),
            XDG_DATA_HOME=str(data), XDG_STATE_HOME=str(state),
        )

        def app(*arguments):
            return subprocess.Popen(
                [str(launcher), "--directory", str(fixture), *arguments],
                env=environment,
            )

        quick = app("--quick")
        try:
            frame = view("FavenioQuick")
            screenshot("FavenioQuick", "quick-initial.png")
            for name in ("Name", "Content", "Search Archives", "Search", "More Targets"):
                view(name, frame)
            replace_text("Search Pattern", "needle", frame)
            view("needle-alpha.txt", frame)
            view("needle-packed.txt", frame)
            screenshot("FavenioQuick", "quick-name.png")
            activate("Search Archives", frame)
            wait_for(lambda: not find("needle-packed.txt", frame), "Archives must be switchable directly")
            view("needle-alpha.txt", frame)
            activate("Content", frame)
            try:
                view("bravo.log", frame)
            except AssertionError:
                screenshot("FavenioQuick", "quick-target-error.png")
                raise
            assert not find("needle-alpha.txt", frame)
            view("Match", frame)
            screenshot("FavenioQuick", "quick-content.png")
        finally:
            quick.terminate()
            quick.wait(timeout=6)

        missing_archive = fixture / "second.zip"
        with zipfile.ZipFile(missing_archive, "w") as archive:
            archive.writestr("needle-gone.txt", "unavailable file\n")

        main_process = app()
        try:
            frame = view("Favenio")
            endpoint = runtime / "org.favenio.Main.search-control.v1.sock"
            wait_for(endpoint.exists, "Main window control socket missing")
            capabilities = request(endpoint, "capabilities")
            binding = {key: capabilities[key] for key in ("runtimeID", "windowID")}

            def start(mode, pattern, *options, scope=fixture):
                config = dict(pattern=pattern, root=str(scope), options=[
                    dict(name="mode", value=mode),
                    *[dict(name=k, value=v) for k, v in options],
                ])
                if any(name in ("ocr", "pdf-ocr") for name, _ in options):
                    config["schemaVersion"] = 7 if ("pdf-ocr", "1") in options else 6
                    config["roots"] = [config.pop("root")]
                configured = request(endpoint, "configure", configuration=config, **binding)
                assert "error" not in configured, configured
                started = request(endpoint, "start", **binding)
                assert "error" not in started, started
                return wait_for(
                    lambda: next((s for s in [request(endpoint, "status")["status"]]
                                  if s["state"] in ("completed", "warnings")), None),
                    "Main search did not finish",
                )

            before = start("name", "needle", ("archives", "1"), ("min-size", "1"))
            assert before["count"] == 3, before
            view("Remove: Min Size · 1", frame)
            activate("Remove: Min Size · 1", frame)
            wait_for(lambda: not find("Remove: Min Size · 1", frame), "Remove only the selected filter")
            view("Search changed · results from the previous search", frame)
            replace_text("Filter Result Paths", "left", frame)
            wait_for(lambda: not find("needle-packed.txt", frame), "Path filter must hide the archive result")
            assert request(endpoint, "status")["status"]["runID"] == before["runID"]

            after = start("content", "needle", scope=fixture / "right")
            assert after["count"] == 1, after
            assert Atspi.Text.get_text(view("Filter Result Paths", frame).get_text_iface(), 0, -1) == ""
            view("Match", frame)
            click(view("bravo.log", frame))
            activate("Preview & Details", frame)
            view("Details", frame)
            screenshot("Favenio", "main-preview.png")
            click(view("Below", frame))
            x("key", "Home", "Down", "Return")
            frame_area = frame.get_component_iface().get_extents(Atspi.CoordType.WINDOW)
            wait_for(
                lambda: view("Details", frame).get_component_iface()
                .get_extents(Atspi.CoordType.WINDOW).x > frame_area.width / 2,
                "Side preview must sit beside the results",
            )
            screenshot("Favenio", "main-side.png")
            click(view("List", frame))
            x("key", "End", "Return")
            wait_for(lambda: not find("Columns", frame), "Two-line results are independent of column visibility")
            view("bravo.log", frame)
            screenshot("Favenio", "main-two-line.png")
            click(view("Two-Line List", frame))
            x("key", "Home", "Return")
            view("Columns", frame)
            activate("History", frame)
            history = view("Search History")
            activate("Open Previous Results", history)
            view("Recorded Results", frame)
            view("needle-alpha.txt", frame)
            assert Atspi.Text.get_text(view("Filter Result Paths", frame).get_text_iface(), 0, -1) == "left"
            assert not find("needle-packed.txt", frame)
            replace_text("Filter Result Paths", "", frame)
            view("needle-packed.txt", frame)
            screenshot("Favenio", "main-recorded.png")
            recorded = request(endpoint, "status")["status"]
            page = request(endpoint, "results", runID=recorded["runID"], offset=0, limit=8)
            def select_archive_result(filename):
                packed = next(hit for hit in page["hits"] if filename in json.dumps(hit))
                packed = packed.get("hit", packed)
                identity = {key: packed[key] for key in ("filesystemPath", "filesystemPathBytes", "archiveMembers") if key in packed}
                identity["archiveMemberBytes"] = packed.get("archiveMemberBytes", [])
                selected = request(endpoint, "select", runID=recorded["runID"], identity=identity, **binding)
                assert "error" not in selected, selected

            select_archive_result("needle-packed.txt")
            activate("Preview · Space", frame)
            wait_for(lambda: text_contains("archive example", frame), "Archive content was not rendered")
            missing_archive.unlink()
            select_archive_result("needle-gone.txt")
            wait_for(
                lambda: text_contains(f"path does not exist: {missing_archive}", frame),
                "Selecting a vanished archive must fail during materialization",
            )
            activate("Preview & Details", frame)
            activate("Tools", frame)
            activate("Temporary Archive Storage…", frame)
            storage = view("Temporary Archive Storage")
            activate("Release Unused Files", storage)
            wait_for(lambda: text_contains("1 released", storage), "Archive cache entry was not released")
            screenshot("Temporary Archive Storage", "main-cache.png")
            activate("Close", storage)
            wait_for(lambda: not find("Temporary Archive Storage"), "Archive storage dialog did not close")
            for variable, flag, image_name in [
                ("FAVENIO_OCR_FIXTURE", "ocr", "main-image-ocr.png"),
                ("FAVENIO_PDF_OCR_FIXTURE", "pdf-ocr", "main-pdf-ocr.png"),
            ]:
                if variable in os.environ:
                    image_path = Path(os.environ[variable])
                    image_run = start("document", "München", (flag, "1"), scope=image_path)
                    assert image_run["count"] == 1, image_run
                    activate("Preview & Details", frame)
                    click(view(image_path.name, frame))
                    activate("Preview · Space", frame)
                    view("Approximate OCR Region · Source Verified", frame)
                    screenshot("Favenio", image_name)
                    activate("Preview & Details", frame)
        finally:
            main_process.terminate()
            main_process.wait(timeout=6)
    print("GTK ACCESSIBILITY OK: Quick modes, archive toggle, removable filter, path projection, preview and previous results")


if __name__ == "__main__":
    main()
