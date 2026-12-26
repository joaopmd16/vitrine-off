#!/bin/sh
# Builds stems/main.m (what it checks is at its top) for the Mac. $1: a folder with VitrineBeat.mlmodelc (scripts/beat-model.py),
# without which the beat is heard by SGSingBeat.m alone.
set -e
cd "$(dirname "$0")/.."
SING=../../tweak/Sources/Shared/Sing
mkdir -p build/stems
[ -z "$1" ] || cp -R "$1/VitrineBeat.mlmodelc" build/stems/
xcrun clang -fobjc-arc -O2 -g -Wall -Werror -target "$(uname -m)-apple-macos15.0" -I stems/shim -I stems/shim/Core -I ../../tweak/Sources stems/main.m \
    "$SING"/SGSingMashup.m "$SING"/SGSingBeat.m "$SING"/SGSingBeatModel.m "$SING"/SGSingEngine.m "$SING"/SGSingMemory.m "$SING"/SGSingSeparator.m \
    "$SING"/SGSingStage.m "$SING"/SGSingGlide.m "$SING"/SGSingClip.m "$SING"/SGSingStretch.m "$SING"/SGSingBed.m "$SING"/SGSingTones.m "$SING"/SGSingDrop.m ../../tweak/Sources/Shared/Player/SGTimePitch.m -framework Foundation -framework AVFoundation -framework AudioToolbox -framework Accelerate -framework CoreML -framework CoreGraphics -o build/stems/stems
