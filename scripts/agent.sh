#!/usr/bin/env bash
# Launches, builds or tests Canopy Agent, the scripted coding-agent demo in examples/agent.
#
#   scripts/agent.sh [run] [flags]   build and start the agent (the default); flags such as
#                                    --autoplay, --reduced-motion and --record FILE pass through
#   scripts/agent.sh build           compile build/agent without starting it
#   scripts/agent.sh test [options]  build, then drive the agent through every UI path in a
#                                    pseudo-terminal (tools/agent/pty_test.py); options such as
#                                    -k NAME, --list, --jobs N and -v pass through
#   scripts/agent.sh help            print this help
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

binary=build/agent

usage() {
  sed -n '2,10s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
}

build() {
  mkdir -p build
  nim c --hints:off --nimcache:build/nimcache/agent -o:"$binary" examples/agent/agent.nim
}

command=run
case "${1:-}" in
  run | build | test) command=$1; shift ;;
  help | -h | --help) usage; exit 0 ;;
  -*) ;;  # Flags with no subcommand go to run.
  "") ;;
  *) echo "agent.sh: unknown command '$1'" >&2; usage >&2; exit 2 ;;
esac

case "$command" in
  run) build; exec "$binary" "$@" ;;
  build) build ;;
  test) build; exec python3 tools/agent/pty_test.py "$binary" "$@" ;;
esac
