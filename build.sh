#!/bin/zsh
set -euo pipefail
src_dir="${0:A:h}"
stage_dir="${1:-/private/tmp/glodance-flex-build}"
app_dir="$stage_dir/글로댄스-사본.app"
module_cache="${WORKMODE_MODULE_CACHE:-$stage_dir/ModuleCache}"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$module_cache"
swiftc -swift-version 5 "${SWIFT_OPTIMIZATION:--O}" -Xfrontend -warn-long-expression-type-checking=300 -target arm64-apple-macosx13.0 -module-cache-path "$module_cache" "$src_dir/FocusPreferences.swift" "$src_dir/FlexibleFocusTests.swift" "$src_dir/Theme.swift" "$src_dir/HologramMotion.swift" "$src_dir/LoginLaunch.swift" "$src_dir/LoginFocus.swift" "$src_dir/LoginFocusTests.swift" "$src_dir/LoginTermination.swift" "$src_dir/LoginTerminationTests.swift" "$src_dir/LoginTerminationDispatchTests.swift" "$src_dir/LoginSleepGate.swift" "$src_dir/LoginSleepGateTests.swift" "$src_dir/LoginPowerIntegrationTests.swift" "$src_dir/PowerEventLog.swift" "$src_dir/Core.swift" "$src_dir/AutomaticRecording.swift" "$src_dir/AutomaticRecordingTests.swift" "$src_dir/FocusGuard.swift" "$src_dir/MainWindow.swift" "$src_dir/ResearchWindow.swift" "$src_dir/ResearchPolicyTests.swift" "$src_dir/DrawerWindow.swift" "$src_dir/StatisticsWindow.swift" "$src_dir/CompactStatisticsView.swift" "$src_dir/QARunner.swift" "$src_dir/main.swift" -o "$app_dir/Contents/MacOS/WorkMode" -framework AppKit -framework WebKit -framework ApplicationServices -framework ImageIO -framework UniformTypeIdentifiers -framework ServiceManagement -framework Security -framework IOKit
cp "$src_dir/Info.plist" "$app_dir/Contents/Info.plist"
cp "$src_dir/Assets/InstalledVisibleIcon.icns" "$app_dir/Contents/Resources/AppIcon.icns"
xattr -cr "$app_dir"
codesign --force --sign - "$app_dir"
codesign --verify --deep --strict "$app_dir"
printf '%s\n' "$app_dir"
