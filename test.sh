#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=26.0
./build.sh --core-only
LIBUSB_PREFIX="${LIBUSB_PREFIX:-$PWD/.build/usb}"
clang++ -std=c++17 -Wall -I"$LIBUSB_PREFIX/include/libusb-1.0" \
    Tests/Bridge.cpp -o .build/BridgeTests
.build/BridgeTests
for test in Bindings Pulse; do
    swiftc -parse-as-library -I .build -L .build -lRemoteCore \
        "Tests/$test.swift" -o ".build/${test}Tests"
    ".build/${test}Tests"
done
