#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
base=../Android/app/src/main/java/com/itamas
jar=${ANDROID_JAR:-${ANDROID_HOME}/platforms/android-35/android.jar}
javac -cp "$jar" -d "$out" "$base/Hanofer.java" "$base/bridge/BridgeProtocol.java" "$base/bridge/Pcm5300.java" Hanofer5300Test.java
java -ea -cp "$out:$jar" com.itamas.bridge.Hanofer5300Test
