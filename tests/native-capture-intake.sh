#!/bin/bash
# Scope: temporary synthetic camera transport and watched photo files only.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d "${TMPDIR:-/tmp}/xynxpix-intake.XXXXXXXX")
trap 'rm -rf "$fixture"' EXIT
swiftc -o "$fixture/acceptance" Sources/XynxPixPro/{CaptureIntake,CaptureCamera,CaptureStudio}.swift \
    tests/helpers/native-capture-intake.swift
"$fixture/acceptance" "$fixture"
