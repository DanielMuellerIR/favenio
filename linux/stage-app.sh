#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
binary=${1:?Rust-Programmdatei fehlt}
out=${2:?Ausgabeordner fehlt}
content_target=${CARGO_TARGET_DIR:-$repo/.build/content}
cargo build --locked --release --manifest-path "$repo/native/content/Cargo.toml" --target-dir "$content_target"
python3 -B "$repo/linux/extract-icons.py" "$repo/icons" "$out/icons"
mkdir -p "$out/helpers" "$out/update" "$out/integration" "$out/licenses" "$out/fonts"
cp "$binary" "$out/favenio"
cp "$content_target/release/libfavenio_content.so" "$out/"
# Der Updater von 0.72.0 prüft vor dem Selbsttest auf den alten Dateinamen.
cp "$out/libfavenio_content.so" "$out/libfavenio-shared.so"
cp "$repo/favenio.py" "$repo/favenio_native.py" "$repo/linux/launch" "$repo/linux/install.py" "$repo/linux/uninstall.py" "$out/"
cp "$repo/linux/helpers/"* "$out/helpers/"
cp "$repo/linux/update/coordinator.py" "$out/update/"
cp "$repo/common/update-public-key.txt" "$out/update/public-key.txt"
cp "$repo/linux/integration/"* "$out/integration/"
cp "$repo/windows/App/Fonts/"*.otf "$out/fonts/"
cp "$repo/windows/App/Fonts/OFL.txt" "$out/licenses/Geist-OFL.txt"
cp "$repo/windows/App/Fonts/SOURCE.json" "$out/licenses/Geist-SOURCE.json"
cp "$repo/LICENSE" "$out/licenses/Favenio-MIT.txt"
cp "$repo/native/content/Memchr-LICENSE.txt" "$out/licenses/"
python3 -B "$repo/favenio.py" --version | awk '{print $2}' > "$out/VERSION"
