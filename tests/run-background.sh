#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
javac -d "$out" BackgroundAccessTest.java ../Android/app/src/main/java/com/itamas/BackgroundAccessPolicy.java
java -ea -cp "$out" com.itamas.BackgroundAccessTest
