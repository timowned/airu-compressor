#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -f Resources/Encoders/manifest.json ]]; then
  echo "Bundle tools first: python3 Scripts/fetch-tools.py && python3 Scripts/bundle-tools.py --prefix .build/toolchain" >&2
  exit 1
fi
if [[ ! -f Resources/Upscaler/manifest.json || ! -f Resources/Upscaler/models/realesrgan-x4plus.bin ]]; then
  echo "Bundle Real-ESRGAN first: python3 Scripts/bundle-upscaler.py" >&2
  exit 1
fi
if [[ ! -x Resources/HandBrake/bin/HandBrakeCLI ]]; then
  echo "Bundle HandBrake first: python3 Scripts/bundle-handbrake.py" >&2
  exit 1
fi
swift Scripts/generate-icon.swift --generate
swift build -c release --arch arm64
airu_cli_bin="$(swift build -c release --arch arm64 --show-bin-path)"
xcodebuild -project Airu.xcodeproj -scheme Airu -configuration Release -derivedDataPath .build/xcode \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
mkdir -p dist
airu_package_root="$(mktemp -d "$PWD/dist/.airu-package.XXXXXX")"
airu_app_stage="$airu_package_root/Airu.app"
trap 'rm -rf "$airu_package_root"' EXIT
ditto .build/xcode/Build/Products/Release/Airu.app "$airu_app_stage"
ditto Resources/Encoders "$airu_app_stage"/Contents/Resources/Encoders
ditto Resources/Upscaler "$airu_app_stage"/Contents/Resources/Upscaler
ditto Resources/HandBrake "$airu_app_stage"/Contents/Resources/HandBrake
cp "$airu_cli_bin/airu" "$airu_app_stage"/Contents/MacOS/airu-cli
# Retain actool's system-facing AppIcon and package the full-resolution Dock family separately.
swift Scripts/generate-icon.swift --package "$airu_app_stage"
identity="${AIRU_SIGN_IDENTITY:--}"
signing_options=(--options 0)
if [[ "$identity" != "-" ]]; then signing_options=(--options runtime); fi
while IFS= read -r -d '' artifact; do
  codesign --force "${signing_options[@]}" --timestamp=none --sign "$identity" "$artifact"
done < <(find "$airu_app_stage"/Contents/Resources/Encoders/lib "$airu_app_stage"/Contents/Resources/Encoders/bin -type f -print0)
codesign --force "${signing_options[@]}" --timestamp=none --sign "$identity" "$airu_app_stage"/Contents/Resources/Upscaler/bin/realesrgan-ncnn-vulkan
codesign --force "${signing_options[@]}" --timestamp=none --sign "$identity" "$airu_app_stage"/Contents/Resources/HandBrake/bin/HandBrakeCLI
python3 Scripts/update-manifest.py "$airu_app_stage"/Contents/Resources/Upscaler
codesign --force "${signing_options[@]}" --timestamp=none --sign "$identity" "$airu_app_stage"/Contents/MacOS/airu-cli
python3 Scripts/update-manifest.py "$airu_app_stage"/Contents/Resources/Encoders
codesign --force "${signing_options[@]}" --timestamp=none --sign "$identity" "$airu_app_stage"
codesign --verify --deep --strict "$airu_app_stage"
# Xcode registers its intermediate app even though the CLI and offline engines
# are only added during packaging. Keep that incomplete copy out of Open With.
if ! airu_unregister_message="$(/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -u "$PWD/.build/xcode/Build/Products/Release/Airu.app" 2>&1)"; then
  # kLSApplicationNotFoundErr means this copy is already unregistered.
  case "$airu_unregister_message" in
    *": -10814"*) ;;
    *) printf '%s\n' "$airu_unregister_message" >&2; exit 1 ;;
  esac
fi
swift Scripts/publish-app.swift "$airu_app_stage" dist/Airu.app
echo "Built dist/Airu.app (arm64, bundled minimum macOS 27.0)"
