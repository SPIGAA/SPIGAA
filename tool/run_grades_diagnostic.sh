#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$SCRIPT_DIR/../pubspec.yaml" ]]; then
  PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
elif [[ -f "$PWD/pubspec.yaml" ]]; then
  PROJECT_ROOT="$(pwd)"
else
  echo "Run this script from the SPIGAA repository or place it in its tool/ directory." >&2
  exit 1
fi

command -v dart >/dev/null 2>&1 || {
  echo "Dart SDK not found in PATH." >&2
  exit 1
}

if [[ ! -f "$PROJECT_ROOT/tool/grades_diagnostic.dart" || \
      ! -f "$PROJECT_ROOT/tool/tool_credentials.dart" ]]; then
  echo "Missing tool/grades_diagnostic.dart or tool/tool_credentials.dart." >&2
  exit 1
fi

case "${1:-}" in
  ""|--prompt)
    # Prompt by default even when old credentials are exported in the shell.
    # This prevents accidentally reusing stale SIGAA_USERNAME/PASSWORD values.
    read -r -p "IFSC username: " SIGAA_USERNAME
    read -r -s -p "IFSC password: " SIGAA_PASSWORD
    printf '\n'
    ;;
  --env)
    : "${SIGAA_USERNAME:?Set SIGAA_USERNAME before using --env}"
    : "${SIGAA_PASSWORD:?Set SIGAA_PASSWORD before using --env}"
    ;;
  -h|--help)
    echo "Usage: ./tool/run_grades_diagnostic.sh [--prompt|--env]"
    echo "  --prompt  Ask for credentials (default; ignores inherited values)."
    echo "  --env     Explicitly use SIGAA_USERNAME and SIGAA_PASSWORD."
    exit 0
    ;;
  *)
    echo "Unknown option: $1" >&2
    echo "Use --help for usage." >&2
    exit 2
    ;;
esac

if [[ -z "$SIGAA_USERNAME" || -z "$SIGAA_PASSWORD" ]]; then
  echo "Username and password are required." >&2
  exit 1
fi

export SIGAA_USERNAME SIGAA_PASSWORD
cleanup() {
  unset SIGAA_USERNAME SIGAA_PASSWORD
}
trap cleanup EXIT HUP INT TERM

cd "$PROJECT_ROOT"
dart run tool/grades_diagnostic.dart
