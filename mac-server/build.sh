#!/bin/bash
# Build the unified menu bar app, including the same Python receiver used by launch.py.
set -euo pipefail
cd "$(dirname "$0")"
exec ../mac-bluetooth/build.sh
