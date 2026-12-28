"""Integrationstests für die ausgelieferte Windows-Laufzeit, ohne Drittmodule."""
import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile


REPO = Path(__file__).resolve().parents[2]


def verify_notices(bundle):
    with (bundle / "pdfium.dll").open("rb") as dll:
        dll.seek(60)
        dll.seek(int.from_bytes(dll.read(4), "little"))
        assert dll.read(4) == b"PE\0\0"
        architecture = {0x8664: "x64", 0xAA64: "arm64"}[int.from_bytes(dll.read(2), "little")]
    manifest = json.loads((REPO / "windows/pdfium.json").read_text(encoding="utf-8"))[architecture]
    license_root = bundle / "Licenses/PDFium"
    expected = {name for name in manifest["files"].values() if name.startswith("Licenses/PDFium/")}
    actual = {file.relative_to(bundle).as_posix() for file in license_root.rglob("*") if file.is_file()}
    assert actual == expected, (expected - actual, actual - expected)
    for name in expected:
        assert (bundle / name).stat().st_size, name
    revisions = json.loads((license_root / "revinfo.json").read_text(encoding="utf-8"))
    assert revisions["pdfium"]["rev"] == manifest["source"].rsplit("/", 1)[1]
    assert (bundle / "THIRD-PARTY-NOTICES.txt").read_bytes() == (
        REPO / "windows/THIRD-PARTY-NOTICES.txt"
    ).read_bytes()
    fonts = json.loads((REPO / "windows/App/Fonts/SOURCE.json").read_text(encoding="utf-8"))
    font_license = (bundle / "Licenses/Geist-OFL.txt").read_bytes()
    assert hashlib.sha256(font_license).hexdigest() == fonts["files"]["OFL.txt"]["sha256"]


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
    verify_notices(bundle)
    for item in ("LICENSE", "python/LICENSE.txt", "Licenses/DotNet/LICENSE.TXT"):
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
        for hit in hits:
            replay = dict(hit=hit, queryIndex=0, occurrence=0, context=True)
            result = json.loads(run(python, "-I", "-B", "-X", "utf8", action, "preview", root, "--local-only",
                                    data=json.dumps(replay)))
            assert result["contentPreview"]["snippets"][0]["text"] == "Waterfall", result
            copy = json.loads(run(python, "-I", "-B", "-X", "utf8", action, "thumbnail", root, "--local-only",
                                  data=json.dumps(dict(type="hitV2", schemaVersion=2, hit=hit))))
            leaf = Path(copy["filePath"])
            assert copy["temporary"] and leaf.parent == root and leaf.read_bytes() == b"Waterfall"
            leaf.unlink()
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
            local = json.loads(run(cli, "--local-only", "--json", "--document-text",
                                   *([flag] if flag else []), "--term=" + pattern, "--", fixtures / name))
            for key in ("filesystemPath", "contentEncoding", "documentSourceGeneration"):
                assert local[key] == hit[key], (key, name)
            with tempfile.TemporaryDirectory() as work:
                source = Path(work) / "media.zip"
                with zipfile.ZipFile(source, "w") as archive:
                    archive.write(fixtures / name, name)
                nested = json.loads(run(cli, "--local-only", "--json", "--document-text", *([flag] if flag else []),
                                        "--term=" + pattern, "--", source))
                assert nested["archiveMembers"] == [name] and nested["contentEncoding"] == hit["contentEncoding"]
            print(name, hit["contentEncoding"], "standalone + ZIP")
    print("BUNDLE OK", run(cli, "--version").strip())


if __name__ == "__main__":
    main(*(Path(arg).resolve() for arg in sys.argv[1:]))
