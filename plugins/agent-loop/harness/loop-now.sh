#!/usr/bin/env bash
# Prints the current time the way the loop writes it in comments, log lines,
# decision notes and the round log: 2026-12-06 09:10 UTC.
#
# Whoever writes a time runs this in the same call that writes it, or right
# before, so the time is read from the clock and never estimated (LOOP.md,
# "Checking").
#
# Usage: loop-now.sh
set -eu

if [ "$#" -ne 0 ]; then
  echo "usage: loop-now.sh" >&2
  exit 64
fi
date -u +"%Y-%m-%d %H:%M UTC"
