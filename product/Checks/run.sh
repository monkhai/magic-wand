#!/bin/sh
# Builds and runs the device-free regression checks into .build/checks.
# From the repository root: product/Checks/run.sh
set -eu
cd "$(dirname "$0")/../.."
out=.build/checks
mkdir -p "$out"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/$out/cache}"

xcrun clang -fobjc-arc -c product/Shared/TLSKey.m -o "$out/TLSKey.o"

# check <name> <app sources...>: compiles the app sources with product/Checks/<name>.swift and runs it.
check() {
    name=$1
    shift
    xcrun swiftc -swift-version 5 -import-objc-header product/Shared/TLSKey.h "$@" \
        "product/Checks/$name.swift" "$out/TLSKey.o" -o "$out/$name"
    echo "== $name"
    "$out/$name"
}

check KeyInputChecks product/Shared/ControlLink.swift product/Phone/KeyInput.swift
check TrackpadChecks product/Shared/ControlLink.swift product/Phone/TrackpadGesture.swift
check RemoteButtonChecks product/Shared/ControlLink.swift product/Mac/MacInput.swift
check MotionChecks product/Shared/ControlLink.swift product/Shared/InputMotionBatch.swift \
    product/Phone/MotionSender.swift product/Mac/MotionDelivery.swift product/Mac/MacInput.swift
check InputOrderingChecks product/Shared/ControlLink.swift product/Shared/InputMotionBatch.swift \
    product/Phone/MotionSender.swift product/Mac/OrderedInput.swift
check DirectMotionChecks product/Shared/ControlLink.swift product/Shared/InputMotionBatch.swift \
    product/Shared/DirectMotionHistory.swift product/Shared/DirectLaneWire.swift product/Mac/OrderedInput.swift
check ReceiptChecks product/Shared/ControlLink.swift product/Mac/OrderedInput.swift \
    product/Shared/DirectLaneWire.swift product/Phone/DirectLane.swift product/Phone/DirectLaneClient.swift
check BluetoothCreditChecks product/Shared/ControlLink.swift product/Shared/InputBluetooth.swift
check BluetoothQualityChecks product/Mac/BluetoothDeliveryQuality.swift

echo "All checks passed."
