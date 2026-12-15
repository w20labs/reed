#!/usr/bin/env bash
# Copy SwiftPM resource bundles into the app — only the reviewed ones.
#
#   scripts/build/copy-resource-bundles.sh <bin-path> <app-resources-dir>
#
# Fail-closed allowlist (PR #32 review): an exclusion matched by NAME let the
# same GPL data through under any other name. Every bundle the build produces
# must be listed below as shipped or excluded; a new or renamed one stops the
# build until its licence is reviewed.
set -euo pipefail
bin=${1:?bin path}
resources=${2:?app Resources dir}

# Reviewed and shipped: each one's licence is in third-party-notices.json.
SHIPPED=(
    "KeyboardShortcuts_KeyboardShortcuts.bundle"
    "swift-crypto_Crypto.bundle"
    "swift-transformers_Hub.bundle"
)
# Reviewed and never shipped. FluidAudio's LuxTTS pronunciation data is
# GPL-3.0-or-later and serves only its text-to-speech, which Reed never calls;
# FluidAudio's own notice says apps that don't use LuxTTS can leave it out.
EXCLUDED=(
    "FluidAudio_LuxTtsG2pResources.bundle"
)

listed() { local name=$1; shift; local x; for x in "$@"; do [[ "$x" == "$name" ]] && return 0; done; return 1; }

shopt -s nullglob
for bundle in "$bin"/*.bundle; do
    name=$(basename "$bundle")
    if listed "$name" "${EXCLUDED[@]}"; then continue; fi
    if ! listed "$name" "${SHIPPED[@]}"; then
        echo "ERROR: unreviewed resource bundle $name: review its licence, then list it in scripts/build/copy-resource-bundles.sh" >&2
        exit 1
    fi
    cp -R "$bundle" "$resources/"
done
# What ships is exactly the reviewed set, whatever else put bundles there.
for bundle in "$resources"/*.bundle; do
    name=$(basename "$bundle")
    if ! listed "$name" "${SHIPPED[@]}"; then
        echo "ERROR: $name is in the app but not a reviewed shipped bundle" >&2
        exit 1
    fi
done
