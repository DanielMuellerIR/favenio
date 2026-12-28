# Third-party software

The Favenio macOS apps include
[Sparkle 2.9.4](https://github.com/sparkle-project/Sparkle), an open-source
software update framework with an MIT license and additional
notices for bundled components.

Every built app contains Sparkle's complete upstream license text as
`Contents/Resources/Sparkle-LICENSE.txt`.

The macOS and Linux apps include [memchr](https://crates.io/crates/memchr) in
their optional content matcher. They ship its upstream MIT license in
`Memchr-LICENSE.txt`.

The macOS and Linux apps link the Rust application core. The license texts
and versions of its linked dependencies are in the macOS app's
`Contents/Resources/Rust-Licenses` and the Linux package's `licenses/rust`.

## Windows and Linux fonts

Windows and Linux builds from the current source tree include Geist and Geist
Mono 1.10.0. © 2026 The Geist Project Authors. See
the [SIL Open Font License 1.1](windows/App/Fonts/OFL.txt) and
[font source record](windows/App/Fonts/SOURCE.json). The packages include the
license as `Licenses/Geist-OFL.txt` on Windows and `licenses/Geist-OFL.txt` on Linux.
The Linux archive also includes `licenses/Geist-SOURCE.json`. The package
checks compare the font bytes and license to the recorded checksums.

## Windows

The Windows packages include the unmodified embeddable distribution of
[CPython 3.15.3](https://www.python.org/downloads/release/python-3153/)
with its license and the terms for Microsoft Distributable Code in
`python/LICENSE.txt`. They include .NET 10, Windows Desktop and the two
Windows Runtime projections used for OCR. See the [Windows SDK redistribution
list](https://learn.microsoft.com/en-us/legal/windows-sdk/redist#microsoftwindowssdknetref)
and the runtime notices under `Licenses/DotNet/`.

The [PDFium binaries](https://github.com/bblanchon/pdfium-binaries/releases/tag/chromium/8218)
include the upstream package license and all supplied component licenses
under `Licenses/PDFium/`, alongside the upstream revision record
`revinfo.json`. See the [PDFium sources and build recipe](docs/PDFIUM.md).
Preserve these notices and the
[bilingual redistribution terms](windows/THIRD-PARTY-NOTICES.txt).
Parts of setup, update verification and PDF support are adapted from
[Poor Man’s Text](https://github.com/DanielMuellerIR/poormans_text).
Its [original notice and license](windows/Setup/LICENSE.PoorMansText.txt)
are included in the Windows packages.
