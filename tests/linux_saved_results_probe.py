"""GTK-Merkliste mit echten Suchen, Dateiaktionen und einem Prozessneustart prüfen."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile

from linux_accessibility_probe import (
    Atspi, activate, click, find, find_window, request, text_contains, view, wait_for, window,
)


def selection_for(name, dialog):
    row = view(name, dialog)
    while row.get_role() != Atspi.Role.LIST_ITEM:
        row = row.get_parent()
        assert row is not None, f"Saved hit has no selectable row: {name}"
    return row, row.get_parent().get_selection_iface()


def select_saved_hit(name, dialog):
    row, selection = selection_for(name, dialog)
    Atspi.Selection.clear_selection(selection)
    assert Atspi.Selection.select_child(selection, row.get_index_in_parent()), name
    wait_for(lambda: row.get_state_set().contains(Atspi.StateType.SELECTED)
             and Atspi.Selection.get_n_selected_children(selection) == 1,
             f"Did not select exactly one saved hit: {name}")


def main():
    launcher = Path(sys.argv[1]).resolve()
    Atspi.init()
    with tempfile.TemporaryDirectory(prefix="favenio-marks-") as directory:
        root = Path(directory)
        fixture = root / "files"
        fixture.mkdir()
        (fixture / "first-mark.txt").write_text("identical file bytes\n")
        (fixture / "second-mark.txt").write_text("identical file bytes\n")
        (fixture / "current-search.txt").write_text("different file bytes\n")
        output = root / "output"
        output.mkdir()
        state = root / "state"
        config = root / "config"
        data = root / "data"
        applications = data / "applications"
        applications.mkdir(parents=True)
        proof = output / "opened"
        opener = root / "open.py"
        opener.write_text(
            "from pathlib import Path\nimport sys\n"
            f"Path({str(proof)!r}).write_text(Path(sys.argv[1]).name)\n"
        )
        (applications / "favenio-test-open.desktop").write_text(
            "[Desktop Entry]\nType=Application\nName=Favenio Test Open\n"
            f'Exec={sys.executable} "{opener}" %f\nMimeType=text/plain;\n'
        )
        for version in ("gtk-3.0", "gtk-4.0"):
            gtk_config = config / version
            gtk_config.mkdir(parents=True)
            (gtk_config / "bookmarks").write_text(f"{output.as_uri()} Fixture Output\n")
        (config / "mimeapps.list").write_text(
            "[Default Applications]\ntext/plain=favenio-test-open.desktop;\n"
        )
        library = state / "Favenio" / "search-library.json"

        def run_session(runtime):
            environment = dict(
                os.environ, GTK_A11Y="atspi", GDK_BACKEND="x11",
                GDK_DEBUG="no-portals", FAVENIO_LANG="en", LC_ALL="C.UTF-8",
                XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=str(config),
                XDG_DATA_HOME=str(data), XDG_STATE_HOME=str(state),
            )
            return subprocess.Popen(
                [str(launcher), "--directory", str(fixture)], env=environment,
            )

        with tempfile.TemporaryDirectory(prefix="fv-", dir="/tmp") as runtime:
            process = run_session(runtime)
            try:
                frame = view("Favenio")
                endpoint = Path(runtime) / "org.favenio.Main.search-control.v1.sock"
                wait_for(endpoint.exists, "Main window control socket missing")
                capabilities = request(endpoint, "capabilities")
                binding = {key: capabilities[key] for key in ("runtimeID", "windowID")}

                def search(name):
                    configured = request(
                        endpoint, "configure", **binding,
                        configuration=dict(pattern=name, root=str(fixture),
                                           options=[dict(name="mode", value="name")]),
                    )
                    assert "error" not in configured, configured
                    started = request(endpoint, "start", **binding)
                    assert "error" not in started, started
                    view(name, frame)

                def mark(name):
                    click(view(name, frame))
                    activate("File Actions", frame)
                    activate("Add to Saved Results", frame)
                    wait_for(
                        lambda: text_contains("added to Saved Results.", frame)
                        or library.exists(),
                        "The bookmark action did not finish",
                    )

                search("first-mark.txt")
                mark("first-mark.txt")
                assert not library.exists(), "Marking a result created a disk library"
                search("second-mark.txt")
                mark("second-mark.txt")
                search("current-search.txt")
                assert not library.exists(), "Searching or marking created a disk library"

                activate("Saved Results", frame)
                marks = window("Saved Results")
                view("first-mark.txt", marks)
                view("second-mark.txt", marks)
                select_saved_hit("first-mark.txt", marks)
                activate("Open", marks)
                wait_for(lambda: proof.exists() and proof.stat().st_size,
                         "Open did not launch the associated fixture application")
                opened = proof.read_text()
                assert opened == "first-mark.txt", f"Open used the wrong saved identity: {opened!r}"

                select_saved_hit("second-mark.txt", marks)
                activate("Export…", marks)
                exporter = window("Export Results")
                activate("Save…", exporter)
                bookmark = view("Fixture Output")
                click(bookmark)
                picker = window("Export Results")
                activate("Save", picker)
                exported = output / "favenio-results.txt"
                wait_for(lambda: exported.exists() and exported.stat().st_size,
                         "Export did not write the chosen destination")
                paths = exported.read_text().splitlines()
                assert paths == [str(fixture / "second-mark.txt")], f"Wrong export selection: {paths!r}"

                # Ohne Auswahl umfasst die Prüfung die Merkliste über beide Suchen.
                activate("Close", marks)
                wait_for(lambda: not find_window("Saved Results"), "Saved Results dialog did not close")
                activate("Saved Results", frame)
                marks = window("Saved Results")
                _, selection = selection_for("first-mark.txt", marks)
                Atspi.Selection.clear_selection(selection)
                wait_for(lambda: Atspi.Selection.get_n_selected_children(selection) == 0,
                         "Saved Results must have no active selection")
                activate("Duplicates…", marks)
                duplicate = window("Duplicate Check")
                wait_for(lambda: text_contains("1 duplicate groups", duplicate)
                         and text_contains("first-mark.txt", duplicate)
                         and text_contains("second-mark.txt", duplicate),
                         "Duplicates did not compare the saved identities across searches")
                activate("Close", duplicate)
                wait_for(lambda: not find("Duplicate Check"), "Duplicate report did not close")
                select_saved_hit("first-mark.txt", marks)
                activate("Remove", marks)
                wait_for(lambda: not find("first-mark.txt", marks), "Removed row is still visible")
                view("second-mark.txt", marks)
                assert not library.exists(), "Removing a result wrote a disk library"
            finally:
                process.terminate()
                process.wait(timeout=6)
        wait_for(lambda: not find("Favenio"), "First Favenio process did not close")

        with tempfile.TemporaryDirectory(prefix="fv-", dir="/tmp") as runtime:
            process = run_session(runtime)
            try:
                frame = view("Favenio")
                activate("Saved Results", frame)
                marks = window("Saved Results")
                view("Use the result context menu to save files.", marks)
                assert not find("second-mark.txt", marks), "Saved results survived the process"
                assert not library.exists(), "The new session wrote a disk library"
            finally:
                process.terminate()
                process.wait(timeout=6)
    print("GTK SAVED RESULTS OK: cross-search identities, open, selection export, list duplicates, removal, no disk state, fresh session")


if __name__ == "__main__":
    main()
