#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
base=../Android/app/src/main/java/com/itamas
javac -d "$out" AnswerRouteTest.java "$base/PrivilegedBridgeCoordinator.java" \
 "$base/PrivilegedBridgeProtocol.java" "$base/AudioWatchdogSnapshot.java" "$base/PCMBridgeStatus.java"
java -cp "$out" com.itamas.AnswerRouteTest
