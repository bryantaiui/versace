#!/bin/zsh
# One-time setup for Versace's optional PDF sidecar (PDF → Word / PowerPoint / Excel / Markdown).
# Creates a private Python environment in Application Support and downloads the packages from PyPI.
# Nothing keeps running afterwards. To remove it, delete the folder printed at the end.
set -euo pipefail

HERE="${0:A:h}"
DIR="$HOME/Library/Application Support/Versace/pdf-sidecar"
VENV="$DIR/.venv"

# Python 3.10 or newer; versions with the widest package support come first.
PYTHON=""
for candidate in python3.13 python3.12 python3.11 python3.10 python3; do
    if command -v "$candidate" >/dev/null 2>&1 \
        && "$candidate" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null; then
        PYTHON="$candidate"
        break
    fi
done
if [[ -z "$PYTHON" ]]; then
    echo "Python 3.10 or newer is needed (for example: brew install python@3.13)." >&2
    exit 1
fi

echo "Using $($PYTHON --version) from $(command -v $PYTHON)"
mkdir -p "$DIR"
"$PYTHON" -m venv "$VENV"
"$VENV/bin/python3" -m pip install --disable-pip-version-check --only-binary=:all: -r "$HERE/pdf-sidecar-requirements.txt"
echo
echo "Installed conversions:"
"$VENV/bin/python3" -I "$HERE/pdf_sidecar.py" check
echo "OK -> $DIR"
