# PDFium in the Favenio Windows packages

Favenio uses the unmodified `bin/pdfium.dll` from the x64 and ARM64
archives of [PDFium 161.0.8218.0](https://github.com/bblanchon/pdfium-binaries/releases/tag/chromium/8218).
The release identifies the source branch `chromium/8218` and links its latest
change to the [PDFium commit `5eeb6e4bd09f3bc1823edf9e27b3ef61bfb31025`](https://pdfium.googlesource.com/pdfium/+/5eeb6e4bd09f3bc1823edf9e27b3ef61bfb31025).
The [Favenio manifest](../windows/pdfium.json) records that revision, the
upstream archive SHA-256 for each architecture, and the paths Favenio ships.
Upstream includes the actual dependency revisions reported by
`gclient revinfo --actual` in `revinfo.json`. The Favenio build checks its
`pdfium.rev` against the manifest and copies the original record to
`Licenses/PDFium/revinfo.json`.

## Upstream build recipe

The release tag points to the [pdfium-binaries recipe commit `018c58ea758f39421fddb5cde54adc22e3645a1b`](https://github.com/bblanchon/pdfium-binaries/tree/018c58ea758f39421fddb5cde54adc22e3645a1b).
The release run records both the [x64 job](https://github.com/bblanchon/pdfium-binaries/actions/runs/50631402842/job/156230819586)
and the [ARM64 job](https://github.com/bblanchon/pdfium-binaries/actions/runs/50631402842/job/156230820034).
Build from that recipe checkout with its [Windows workflow](https://github.com/bblanchon/pdfium-binaries/blob/018c58ea758f39421fddb5cde54adc22e3645a1b/.github/workflows/build.yml).
Use `target_os=win`, `target_cpu=x64` or `arm64`, version
`161.0.8218.0`, a shared release build, and disable V8 and XFA.

The recipe installs depot_tools and the Windows SDK, syncs PDFium and its
dependencies with gclient, applies the upstream recipe's Windows and shared
library patches, writes the GN arguments and builds the `pdfium` target with
Ninja. For a rebuild pinned to the original source, replace the branch
revision argument in the [checkout step](https://github.com/bblanchon/pdfium-binaries/blob/018c58ea758f39421fddb5cde54adc22e3645a1b/steps/02-checkout.sh)
with the full PDFium commit above. Use the other steps from the same recipe
revision. The [staging step](https://github.com/bblanchon/pdfium-binaries/blob/018c58ea758f39421fddb5cde54adc22e3645a1b/steps/07-stage.sh)
records the resolved revisions and `args.gn`. The packaging steps include
the upstream license texts. The hosted runner and setup tools can change over
time, so the pinned sources and recipe do not guarantee byte-for-byte identical
rebuilds.
