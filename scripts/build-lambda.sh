#!/usr/bin/env bash
#
# Builds the thumbnailer Lambda package.
#
# The API function needs no build: it has no dependencies, so Terraform zips
# backend/api directly. The thumbnailer needs Pillow, and Pillow is a compiled
# extension. Installing it the ordinary way on a laptop produces a Windows or
# macOS binary that cannot run on Lambda, so pip is told explicitly which
# platform, Python version and implementation to resolve wheels for, and
# --only-binary stops it from quietly falling back to building from source.
#
# Run this before terraform plan or apply in infra/aws. CI runs it in the same
# step order.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/dist/thumbnailer"

PYTHON_VERSION="3.12"
PLATFORM="manylinux_2_28_aarch64"

PY="${PYTHON:-python}"
command -v "$PY" >/dev/null 2>&1 || PY=python3

echo "Building thumbnailer package for ${PLATFORM}, python ${PYTHON_VERSION}"

rm -rf "$OUT"
mkdir -p "$OUT"

cp "$ROOT/backend/thumbnailer/app.py" "$OUT/app.py"

"$PY" -m pip install \
  --quiet \
  --disable-pip-version-check \
  --only-binary=:all: \
  --implementation cp \
  --python-version "$PYTHON_VERSION" \
  --platform "$PLATFORM" \
  --target "$OUT" \
  --requirement "$ROOT/backend/thumbnailer/requirements.txt"

# Shrink the package. None of this is read at runtime, and a smaller artifact
# means a faster cold start.
find "$OUT" -type d -name "__pycache__" -prune -exec rm -rf {} + 2>/dev/null || true
find "$OUT" -type d -name "*.dist-info" -prune -exec rm -rf {} + 2>/dev/null || true
find "$OUT" -type d -name "tests" -prune -exec rm -rf {} + 2>/dev/null || true
find "$OUT" -type f -name "*.pyi" -delete 2>/dev/null || true

SIZE="$(du -sk "$OUT" | cut -f1)"
echo "Package ready at dist/thumbnailer (${SIZE} KB unzipped)"
