#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-debug}
[[ "$mode" == debug || "$mode" == release || "$mode" == package || "$mode" == check ]] || { echo 'Aufruf: linux/build-container.sh [debug|release|package|check]' >&2; exit 2; }
[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || { echo 'Den Containerbau auf einem Linux-x86-64-Host ausführen.' >&2; exit 2; }
image=favenio-linux-builder:1.99.1
cache=${FAVENIO_BUILD_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/favenio-build}
mkdir -p "$cache/cargo" "$cache/home" "$cache/target"
docker build --platform linux/amd64 -t "$image" -f "$repo/linux/Dockerfile" "$repo/linux"
case "$mode" in
    package) command=(bash linux/package.sh) ;;
    check) command=(bash -e -c '
        core_target="$CARGO_TARGET_DIR/core-tests"
        cargo fmt --manifest-path linux/Cargo.toml --check
        cargo clippy --locked --manifest-path linux/Cargo.toml --all-targets -- -D clippy::all
        cargo fmt --manifest-path core/Cargo.toml --check
        cargo clippy --locked --manifest-path core/Cargo.toml --target-dir "$core_target" --all-targets -- -D warnings
        cargo test --locked --manifest-path core/Cargo.toml --target-dir "$core_target"
        cargo fmt --manifest-path native/content/Cargo.toml --check
        cargo clippy --locked --manifest-path native/content/Cargo.toml --all-targets -- -D warnings
        bash linux/build.sh debug
        export FAVENIO_ENGINE="$PWD/.build/linux/favenio.py"
        cargo build --locked --manifest-path core/Cargo.toml --target-dir "$core_target" --example core_probe
        export FAVENIO_CORE_PROBE="$core_target/debug/examples/core_probe"
        python3 -B tests/linux_core_probe.py
        python3 -B tests/native_content_probe.py .build/linux/favenio.py
        python3 -B -m unittest discover -s tests -p "test_linux_update.py"
        xvfb-run -a -s "-screen 0 1280x960x24" cargo test --locked --manifest-path linux/Cargo.toml criteria::tests::metadata_field_roundtrip -- --exact --test-threads=1
        xvfb-run -a -s "-screen 0 1280x960x24" cargo test --locked --manifest-path linux/Cargo.toml tests::quick_recording_and_scope_apply_preserve_session -- --exact --test-threads=1
        cargo test --locked --manifest-path linux/Cargo.toml tests::installed_start_waits_for_pruning_but_reports_uninstall -- --exact --test-threads=1
        xvfb-run -a -s "-screen 0 1280x960x24" python3 -B tests/linux_interaction_probe.py .build/linux/favenio --quick-restart-only --delayed-quick-cancel
    ') ;;
    *) command=(bash linux/build.sh "$mode") ;;
esac
exec docker run --rm --platform linux/amd64 --user "$(id -u):$(id -g)" \
    -v "$repo:/src" -v "$cache:/cache" -e HOME=/cache/home -e CARGO_HOME=/cache/cargo \
    -e CARGO_TARGET_DIR=/cache/target -w /src "$image" "${command[@]}"
