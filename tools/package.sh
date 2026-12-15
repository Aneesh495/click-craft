#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
bin=$1
source_sha=$(git rev-parse HEAD)
version=$(cat VERSION)
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.craft-stage.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/examples"
cp examples/*.json "$stage/examples/"
cp LICENSE "$stage/"
python3 tools/package_docs.py "$stage" --project "$PWD" --source "$source_sha"
install -m 755 "$bin/click-craft" "$stage/click-craft"
printf '%s\n' "$source_sha" > "$stage/SOURCE"
printf '%s\n' "$version" > "$stage/VERSION"
case "$(uname -s)" in
    Darwin)
        app="$stage/Click Craft.app"
        mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
        cp packaging/Info.plist "$app/Contents/Info.plist"
        /usr/libexec/PlistBuddy -c "Add :CraftSourceSHA string $source_sha" "$app/Contents/Info.plist"
        cp examples/*.json "$app/Contents/Resources/"
        install -m 755 "$bin/ClickCraft" "$app/Contents/MacOS/ClickCraft"
        /usr/bin/codesign --force --sign - --timestamp=none "$app"
        /usr/bin/codesign --verify --strict "$app"
        archive="Click-Craft-macos-$(uname -m).zip"
        /usr/bin/ditto -c -k --norsrc "$stage" "$stage/../.craft-package.zip"
        mv "$stage/../.craft-package.zip" "dist/$archive"
        rm -rf -- "dist/Click Craft.app"
        /usr/bin/ditto "$app" "dist/Click Craft.app"
        ;;
    Linux)
        archive="Click-Craft-linux-$(uname -m).tar.gz"
        tar -czf "dist/$archive" -C "$stage" .
        ;;
    *) printf 'Packaging is available on macOS and Linux.\n' >&2; exit 2 ;;
esac
printf '%s\n' "dist/$archive"
