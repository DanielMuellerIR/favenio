"""Integrationstests für die ausgelieferte Windows-Laufzeit, ohne Drittmodule."""
import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile


def run(program, *args, data=None, code=0, lang="en"):
    result = subprocess.run([program, *args], input=data, encoding="utf-8", capture_output=True,
                            timeout=45, env=dict(os.environ, FAVENIO_LANG=lang))
    if result.returncode != code:
        raise RuntimeError(f"{program.name} exited with {result.returncode}: {result.stderr[-1200:]}")
    return result.stdout


def main(bundle, fixtures=None):
    cli = bundle / "favenio-cli.exe"
    python = bundle / "python/python.exe"
    action = bundle / "engine/engine_actions.py"
    assert "Favenio" in run(cli, "--help", lang="de")
    assert "Indexless" in run(cli, "--help")
    for item in ("LICENSE", "python/LICENSE.txt", "Licenses/DotNet/LICENSE.TXT",
                 "Licenses/PDFium/licenses/pdfium.txt", "THIRD-PARTY-NOTICES.txt"):
        assert (bundle / item).stat().st_size
    with tempfile.TemporaryDirectory(prefix="Favenio Test ") as folder:
        root = Path(folder)
        (root / "Größe.txt").write_bytes(b"Waterfall")
        with zipfile.ZipFile(root / "Übung.zip", "w") as archive:
            archive.writestr("a!/Größe.txt", b"Waterfall")
        def roots(*paths):
            return "--search-roots-bytes=" + json.dumps([base64.b64encode(os.fsencode(path)).decode() for path in paths])
        run(cli, "--json", "--term=Waterfall", roots(root / "absent", root), code=2)
        rows = [json.loads(row) for row in run(cli, "--json", "--json-path-bytes", "--progress", "--search-report",
                "--content-preview", "--content", "--term=Waterfall", roots(root)).splitlines()]
        hits = [row["hit"] for row in rows if row["type"] == "hitV2"]
        assert len(hits) == 2 and rows[-1]["coverage"] == "withinRequestedScope", rows
        archived = next(hit for hit in hits if hit["archiveMembers"])
        prepared = json.loads(run(python, "-I", "-B", "-X", "utf8", action, "open", root,
                                  data=json.dumps(archived)))
        assert Path(prepared["filesystemPath"]).read_bytes() == b"Waterfall"
        assert prepared["sourceGuard"]["filesystemPath"] == str(root / "Übung.zip")
        outcome = run(python, "-I", "-B", "-X", "utf8", action, "duplicates", root, data=json.dumps(hits))
        summary = json.loads(outcome.splitlines()[-1])
        assert summary["complete"] and summary["groups"][0]["byteVerified"], summary
        criteria = json.dumps(dict(schemaVersion=1, root=dict(id="size", field="size", operator="equals", value="9")))
        assert json.loads(run(cli, "--criteria-file=-", "--validate-criteria", data=criteria))["valid"]
        run(cli, "--no-archives", "--term=not-present", "--", root, code=1)
        run(cli, "--regex", "--term=[", "--", root, code=2)
    if fixtures:
        for name, flag, pattern in [("probe.pdf", None, "Waterfall"), ("scan.png", "--ocr", "6382"),
                                    ("scan.pdf", "--pdf-ocr", "6382"), ("scan.pptx", "--pptx-ocr", "6382")]:
            result = run(cli, "--json", "--content-preview", "--document-text", *([flag] if flag else []),
                         "--term=" + pattern, "--", fixtures / name)
            hit = json.loads(result)
            assert hit["contentPreview"] and hit["documentSourceGeneration"]
            with tempfile.TemporaryDirectory() as work:
                source = Path(work) / "media.zip"
                with zipfile.ZipFile(source, "w") as archive:
                    archive.write(fixtures / name, name)
                nested = json.loads(run(cli, "--json", "--document-text", *([flag] if flag else []),
                                        "--term=" + pattern, "--", source))
                assert nested["archiveMembers"] == [name] and nested["contentEncoding"] == hit["contentEncoding"]
            print(name, hit["contentEncoding"], "standalone + ZIP")
    print("BUNDLE OK", run(cli, "--version").strip())


if __name__ == "__main__":
    main(*(Path(arg).resolve() for arg in sys.argv[1:]))
