#!/bin/sh
# clone した直後に 1 度だけ。公開リポ宛の push を拒否するフックを有効にする。
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
git -C "$ROOT" config core.hooksPath .githooks
chmod +x "$ROOT/.githooks/pre-push"
echo "core.hooksPath = .githooks（公開リポ MrDiff 宛の push を拒否します）"
