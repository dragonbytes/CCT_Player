#!/bin/sh
# Run from the source directory. Leave the original cctplay intact.
set -eu
mkdir -p build
lwasm --6309 --format=os9 -o build/cctplay cct_os9.asm
lwasm --6309 --format=os9 -o build/driver cctsound.asm
lwasm --6309 --format=os9 -o build/descriptor cctq.asm
lwasm --6309 --format=os9 -o build/loader cctload.asm
lwasm --6309 --format=os9 -o build/manager cctman.asm
# Order matters. F$Fork starts the first module. Its primary link keeps
# the group in memory until I$Open links the manager, driver and device.
# Keep this group separate so IOMan need not map the player into system space.
cat build/loader build/manager build/driver build/descriptor > build/cctsound
