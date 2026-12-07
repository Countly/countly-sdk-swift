#!/usr/bin/env bash
# Builds every target of the package for one platform, then compiles its tests there without running them.
#
# `xcodebuild` is used rather than `swift build` because only it can target the device SDKs. `generic/platform=` builds
# for the platform without resolving a concrete device, so no simulator has to be booted. CODE_SIGNING_ALLOWED=NO
# because the device SDKs would otherwise want a team and a provisioning profile that CI has no business holding.
#
# A test that touches a platform-guarded type has to carry the same guard, and nothing catches a missing one except
# compiling there. The suites that run are gated on simulator availability and are advisory, so a test-only compile
# break would otherwise be reported in a job that cannot fail the run.
#   $1 the platform, as a generic xcodebuild destination names it: macOS, iOS, tvOS, watchOS or visionOS
#   $2 the SDK to build every target with, such as iphoneos26.2
set -euo pipefail
platform=$1
sdk=$2

xcodebuild build -scheme Countly-Package -sdk "$sdk" -destination "generic/platform=$platform" CODE_SIGNING_ALLOWED=NO
xcodebuild build-for-testing -scheme Countly-Package -destination "generic/platform=$platform" CODE_SIGNING_ALLOWED=NO
