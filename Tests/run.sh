#!/bin/sh
# Builds and runs the device-free regression checks into .build/checks.
# From the repository root: Tests/run.sh
set -eu
cd "$(dirname "$0")/.."
out=.build/checks
mkdir -p "$out"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/$out/cache}"

xcrun clang -fobjc-arc -c Shared/TLSKey.m -o "$out/TLSKey.o"

# check <name> <app sources...>: compiles the app sources with Tests/Checks/<name>.swift and runs it.
check() {
    name=$1
    shift
    xcrun swiftc -swift-version 5 -import-objc-header Shared/TLSKey.h "$@" \
        "Tests/Checks/$name.swift" "$out/TLSKey.o" -o "$out/$name"
    echo "== $name"
    "$out/$name"
}

check KeyInputChecks Shared/ControlLink.swift iOS/KeyInput.swift
check TrackpadChecks Shared/ControlLink.swift iOS/TrackpadGesture.swift
check RemoteButtonChecks Shared/ControlLink.swift macOS/MacInput.swift
check MotionChecks Shared/ControlLink.swift Shared/InputMotionBatch.swift \
    iOS/MotionSender.swift macOS/MotionDelivery.swift macOS/MacInput.swift
check InputOrderingChecks Shared/ControlLink.swift Shared/InputMotionBatch.swift \
    iOS/MotionSender.swift macOS/OrderedInput.swift
check DirectMotionChecks Shared/ControlLink.swift Shared/InputMotionBatch.swift \
    Shared/DirectMotionHistory.swift Shared/DirectLaneWire.swift macOS/OrderedInput.swift
check ReceiptChecks Shared/ControlLink.swift macOS/OrderedInput.swift \
    Shared/DirectLaneWire.swift iOS/DirectLane.swift iOS/DirectLaneClient.swift
check BluetoothCreditChecks Shared/ControlLink.swift Shared/InputBluetooth.swift
check BluetoothQualityChecks macOS/BluetoothDeliveryQuality.swift

echo "All checks passed."
