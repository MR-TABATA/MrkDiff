#!/bin/sh
# Compatibility wrapper. The shared engine lives in MrkAppRelease.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec sh "$ROOT/../MrkAppRelease/scripts/release.sh" mrkdiff-hex "$@"
