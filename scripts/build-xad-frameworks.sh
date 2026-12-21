#!/bin/bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
package="$repo/Libraries/ArchiveXAD"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

(
    cd "$package/Upstream"
    shasum -a 256 -c <<'CHECKSUMS'
652953d7988b3c33f4f52b61c357afd1a7c2fc170e5e6e2219f4432b0c4cd39f  XADMaster-1.10.8.tar.gz
8e8532111d0163628eb828a60d67b53133afad3f710b1967e69d3b8eee28a811  UniversalDetector-1.1.tar.gz
CHECKSUMS
)

mkdir "$work/XADMaster" "$work/UniversalDetector"
tar -xzf "$package/Upstream/XADMaster-1.10.8.tar.gz" -C "$work/XADMaster" --strip-components 1
tar -xzf "$package/Upstream/UniversalDetector-1.1.tar.gz" -C "$work/UniversalDetector" --strip-components 1

# Modern macOS SDKs provide libc++ in place of the old libstdc++.
sed -i '' 's/libstdc++\.6\.dylib/libc++.1.dylib/g' "$work/XADMaster/XADMaster.xcodeproj/project.pbxproj"
xcodebuild -project "$work/XADMaster/XADMaster.xcodeproj" -target XADMaster -configuration Release \
    "SYMROOT=$work/products" "OBJROOT=$work/objects" MACOSX_DEPLOYMENT_TARGET=14.6 \
    'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    GCC_TREAT_WARNINGS_AS_ERRORS=NO

for name in XADMaster UniversalDetector; do
    xcodebuild -create-xcframework -framework "$work/products/Release/$name.framework" \
        -output "$work/$name.xcframework"
    rsync -a --delete "$work/$name.xcframework/" "$package/$name.xcframework/"
done
