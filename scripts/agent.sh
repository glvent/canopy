#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
mkdir -p build
exec nim r --out:build/agent examples/agent/agent.nim "$@"
