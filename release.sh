#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

REPO="${GITHUB_REPO:-DottChen/dji-vibe-mic}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
PUBLISH=false
NEW_VERSION=""

for arg in "$@"; do
    case "$arg" in
        --publish) PUBLISH=true ;;
        -h|--help)
            cat <<'EOF'
Usage: ./release.sh [version] [--publish]

Examples:
  ./release.sh                     # Build, Developer ID sign, and package current version
  ./release.sh 0.2.1               # Bump Info.plist to 0.2.1, build, sign, and package
  ./release.sh 0.2.1 --publish     # Also upload .zip and .dmg to GitHub Releases

Optional environment variables:
  SIGN_IDENTITY   Codesigning identity (auto-detects single Developer ID Application cert if unset)
  NOTARY_PROFILE  Keychain profile from `xcrun notarytool store-credentials` to notarize & staple
  GITHUB_REPO     GitHub repo for --publish (default: DottChen/dji-vibe-mic)
EOF
            exit 0
            ;;
        *)
            if [[ -n "$NEW_VERSION" ]]; then
                echo "Unexpected argument: $arg" >&2
                exit 1
            fi
            NEW_VERSION="$arg"
            ;;
    esac
done

if [[ -z "$SIGN_IDENTITY" ]]; then
    found_ids=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && found_ids+=("$line")
    done < <(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p')
    if (( ${#found_ids[@]} == 1 )); then
        SIGN_IDENTITY="${found_ids[0]}"
    elif (( ${#found_ids[@]} > 1 )); then
        echo "Multiple Developer ID Application certificates found. Set SIGN_IDENTITY explicitly:" >&2
        printf '  %s\n' "${found_ids[@]}" >&2
        exit 1
    else
        echo "No Developer ID Application certificate found in Keychain." >&2
        exit 1
    fi
fi
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "Release builds require a real Developer ID certificate, not ad-hoc signing." >&2
    exit 1
fi
if ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$SIGN_IDENTITY"; then
    echo "Signing identity not found in Keychain: $SIGN_IDENTITY" >&2
    exit 1
fi

if [[ -n "$NEW_VERSION" ]]; then
    current_build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Resources/Info.plist)
    next_build=$((current_build + 1))
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $NEW_VERSION" Resources/Info.plist
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $next_build" Resources/Info.plist
    printf 'Updated Info.plist to version %s (build %s)\n' "$NEW_VERSION" "$next_build"
fi

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
arch=$(uname -m)
tag="v${version}"

./test.sh
SIGN_IDENTITY="$SIGN_IDENTITY" ./build.sh
".build/Vibe Mic 3.app/Contents/MacOS/VibeMic3" --self-test

release_dir=".build/release"
mkdir -p "$release_dir"
app=".build/Vibe Mic 3.app"
zip_name="Vibe-Mic-3-${version}-macOS-${arch}.zip"
dmg_name="Vibe-Mic-3-${version}-macOS-${arch}.dmg"
zip_path="$release_dir/$zip_name"
dmg_path="$release_dir/$dmg_name"

rm -f "$zip_path" "$dmg_path"
ditto -c -k --keepParent --norsrc --noextattr "$app" "$zip_path"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    printf 'Submitting %s for Apple notarization (profile: %s)...\n' "$zip_name" "$NOTARY_PROFILE"
    xcrun notarytool submit "$zip_path" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    rm -f "$zip_path"
    ditto -c -k --keepParent --norsrc --noextattr "$app" "$zip_path"
fi

stage=$(mktemp -d "${TMPDIR:-/tmp}/VibeMic3Release.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto --norsrc --noextattr "$app" "$stage/Vibe Mic 3.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "Vibe Mic 3" -srcfolder "$stage" -ov -format UDZO "$dmg_path" >/dev/null
codesign --force --sign "$SIGN_IDENTITY" --timestamp "$dmg_path"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$dmg_path" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg_path"
fi
hdiutil verify "$dmg_path" >/dev/null

manifest_path="$release_dir/latest.json"
zip_size=$(stat -f%z "$zip_path")
dmg_size=$(stat -f%z "$dmg_path")
notes=$(git log -1 --pretty=%B 2>/dev/null || true)
python3 - "$manifest_path" "$REPO" "$tag" "$zip_name" "$zip_size" "$dmg_name" "$dmg_size" "$notes" <<'PY'
import json, sys
out, repo, tag, zip_name, zip_size, dmg_name, dmg_size, notes = sys.argv[1:]
base = f"https://github.com/{repo}/releases/download/{tag}"
payload = {
    "tag_name": tag,
    "name": f"Vibe Mic 3 {tag}",
    "body": notes.strip(),
    "html_url": f"https://github.com/{repo}/releases/tag/{tag}",
    "draft": False,
    "prerelease": False,
    "assets": [
        {"name": zip_name, "browser_download_url": f"{base}/{zip_name}", "size": int(zip_size)},
        {"name": dmg_name, "browser_download_url": f"{base}/{dmg_name}", "size": int(dmg_size)},
    ],
}
with open(out, "w", encoding="utf-8") as f:
    json.dump(payload, f, ensure_ascii=False, indent=2)
PY

printf 'Artifacts ready:\n  %s\n  %s\n  %s\n' "$zip_path" "$dmg_path" "$manifest_path"

if [[ "$PUBLISH" == true ]]; then
    if ! command -v gh >/dev/null 2>&1; then
        echo "GitHub CLI (gh) is required for --publish." >&2
        exit 1
    fi
    if gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
        gh release upload "$tag" "$zip_path" "$dmg_path" "$manifest_path" --repo "$REPO" --clobber
    else
        gh release create "$tag" "$zip_path" "$dmg_path" "$manifest_path" \
            --repo "$REPO" \
            --title "Vibe Mic 3 ${tag}" \
            --generate-notes
    fi
    printf 'Published %s to https://github.com/%s/releases/tag/%s\n' "$tag" "$REPO" "$tag"
fi
