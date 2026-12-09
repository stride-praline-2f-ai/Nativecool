#!/usr/bin/env bash
set -euo pipefail

src="$(cd "$(dirname "$0")" && pwd)"
nx18="$(cd "$1" && pwd)"
output="$2"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
profile=010000000000F17E
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Payload/NX18PointProbe.app"
mkdir -p "$app" "$scratch/profiles/$profile"

nx18_commit=672d855e36cf182402a01ad20d00730eec1712a0
test "$(git -C "$nx18" rev-parse HEAD)" = "$nx18_commit"
test -z "$(git -C "$nx18" status --porcelain --untracked-files=no)"
xcodebuild -version
if ! xcrun -sdk iphoneos metal --version; then
    xcodebuild -downloadComponent MetalToolchain
    xcrun -sdk iphoneos metal --version
fi

printf 'title_id\t%s\nprogram_id\t%s\nname\tNX18 Point Probe\nmodules\tmain\nromfs_marker\tprobe\nmem_reserve\t0\nmem_alias\t0\nmem_stack\t0\napp_pool\t0\n' "$profile" "$profile" > "$scratch/profiles/$profile/game.tsv"
DM_GAMES_DIR="$scratch/profiles" make -C "$nx18/dm/host" game_profile host_msl GAME="$profile" MSL_SDK=iphoneos
cp "$src/NX18PointRuntime.m" "$nx18/dm/gfx/tests/"
cp "$src/Info.plist" "$app/"
plutil -lint "$app/Info.plist"

cd "$nx18/dm/gfx/tests"
sources=(NX18PointRuntime.m ../../host/crash.c ../../host/hle_bigstack.c t_host_stubs.c)
for file in ../nvn/*.c ../nvn/*.m ../nvn/*.S ../tex/*.c ../tex/*.m; do
    case "$file" in
        ../nvn/hle_nvn.c|../nvn/nvn_mtl.m) continue ;;
    esac
    sources+=("$file")
done
xcrun -sdk iphoneos clang \
    -arch arm64 -mcpu=apple-m3 -miphoneos-version-min=27.2 -O1 -g -fobjc-arc \
    -I../nvn/include -I"../../host/gen/$profile" -I../../host/gen/msl-iphoneos \
    "${sources[@]}" -o "$app/NX18PointProbe" \
    -framework UIKit -framework Foundation -framework Metal -framework MetalFX \
    -framework QuartzCore -framework ImageIO -framework CoreGraphics -framework UniformTypeIdentifiers
xcrun vtool -show-build "$app/NX18PointProbe"
file "$app/NX18PointProbe"
(
    cd "$scratch"
    zip -q -r "$output/NX18PointProbe-template.ipa" Payload
)
(
    cd "$output"
    shasum -a 256 NX18PointProbe-template.ipa > NX18PointProbe-template.ipa.sha256
)
