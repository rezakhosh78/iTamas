#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
base=../Android/app/src/main/java/com/airsim/bridge
javac -d "$d" "$base/CallChipset.java" "$base/BridgeProtocol.java" "$base/BridgeStats.java" "$base/CallSignal.java" CallSignalTest.java
java -ea -cp "$d" com.airsim.bridge.CallSignalTest
