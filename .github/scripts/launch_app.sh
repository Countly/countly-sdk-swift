#!/usr/bin/env bash
# Builds the launch benchmark app (Benchmarks/LaunchApp) for the iOS simulator: with an SDK checkout linked statically,
# as Swift Package Manager links it into an app, and started in didFinishLaunching, or without the SDK at all. The app
# carries APP_FEATURES features (140 when unset, an executable of about 10 MB, a casual app's), built once into the
# module AppFeatures in app-features next to the .app's folder and linked into every build. Its executable is stripped
# as Xcode strips an app it archives, so its size is what the app ships.
#   $1 SDK checkout, or "-" for the app without the SDK
#   $2 bundle identifier
#   $3 the .app to write
#   $4 a folder for the SDK build
#   $5 "full-queue" for the build that launches with 1000 stored requests and no connection, optional
set -euo pipefail
sdk=$1
bundle_id=$2
app=$3
work=$4
variant=${5:-}
sources=$(cd "$(dirname "$0")/../../Benchmarks/LaunchApp" && pwd)

features="$(dirname "$app")/../app-features"
if [ ! -f "$features/libAppFeatures.a" ]; then
  python3 "$sources/features.py" "${APP_FEATURES:-140}" "$features/sources"
  (cd "$features" && xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios15.0-simulator -O -j"$(sysctl -n hw.ncpu)" \
    -parse-as-library -emit-library -static -emit-module -module-name AppFeatures -o libAppFeatures.a sources/*.swift)
fi

rm -rf "$app"
mkdir -p "$app" "$work"
flags=()
if [ "$sdk" != "-" ]; then
  (cd "$sdk" && xcodebuild build -scheme Countly -configuration Release -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$work" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO -quiet)
  products="$work/Build/Products/Release-iphonesimulator"
  # the frameworks and library the SDK's package manifest links on iOS
  flags=("$sources/../Tests/CountlyBenchmarks/ServerAnswers.swift" -D WITH_SDK -I "$products" "$products/Countly.o"
    -framework UserNotifications -framework CoreLocation -framework WebKit -framework CoreTelephony -lsqlite3)
  if [ "$variant" = full-queue ]; then flags+=(-D FULL_QUEUE); fi
  cp -R "$products/Countly_Countly.bundle" "$app/"
fi
xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios15.0-simulator -O -parse-as-library -Xlinker -dead_strip \
  -I "$features" "$features/libAppFeatures.a" ${flags[@]+"${flags[@]}"} "$sources/LaunchApp.swift" -o "$app/LaunchApp"
# no flags removes every symbol, Xcode's strip style for an application
xcrun strip "$app/LaunchApp"
sed "s/BUNDLE_ID/$bundle_id/" "$sources/Info.plist" > "$app/Info.plist"
codesign --force --sign - "$app"
