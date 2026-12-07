#!/bin/bash
set -euo pipefail

# Construction native macOS uniquement ; aucun client graphique Punktfunk embarqué.
: "${SRCROOT:?SRCROOT doit désigner le dépôt iOS.}"
: "${PUNKTFUNK_SOURCE_DIR:?PUNKTFUNK_SOURCE_DIR doit désigner le source privé épinglé.}"
: "${PLATFORM_NAME:?Plateforme Xcode manquante.}"
: "${ARCHS:?Architectures Xcode manquantes.}"
test "$(uname -s)" = Darwin || { echo 'Xcode sur macOS est requis.' >&2; exit 1; }
source_dir="$(cd "$PUNKTFUNK_SOURCE_DIR" && pwd)"
python3 "$SRCROOT/BuildScripts/Punktfunk/prepare.py" "$source_dir"
case "$PLATFORM_NAME" in
    iphoneos|iphonesimulator) ;;
    *) echo 'Cette construction prend uniquement en charge iOS.' >&2; exit 1 ;;
esac
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export SDKROOT="$(xcrun --sdk "$PLATFORM_NAME" --show-sdk-path)"
export CC="$(xcrun --sdk "$PLATFORM_NAME" --find clang)"
export CARGO_TARGET_DIR="${DERIVED_FILE_DIR:?Dossier de construction Xcode manquant.}/punktfunk-target"
out="$SRCROOT/libs/acciopunktfunk/lib/$PLATFORM_NAME"
mkdir -p "$out"
archives=()
for arch in $ARCHS; do
    case "$PLATFORM_NAME/$arch" in
        iphoneos/arm64) target=aarch64-apple-ios ;;
        iphonesimulator/arm64) target=aarch64-apple-ios-sim ;;
        iphonesimulator/x86_64) target=x86_64-apple-ios ;;
        *) echo "Architecture iOS non prise en charge : $arch" >&2; exit 1 ;;
    esac
    rustup target list --installed --toolchain 1.96.0 | grep -Fxq "$target" || {
        echo "Cible Rust absente du runner : $target" >&2; exit 1;
    }
    cargo +1.96.0 rustc --manifest-path "$source_dir/Cargo.toml" --locked \
        -p punktfunk-ffi --features quic --lib --crate-type staticlib \
        --release --target "$target"
    archives+=("$CARGO_TARGET_DIR/$target/release/libpunktfunk_ffi.a")
done
xcrun lipo -create "${archives[@]}" -output "$out/libpunktfunk_ffi.a"
cp "$source_dir/include/punktfunk_core.h" "$SRCROOT/libs/acciopunktfunk/include/punktfunk_core.h"
