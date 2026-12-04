#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$REPO_ROOT/.harness/model-export"
OUT_DIR="$REPO_ROOT/resources/Models"
mkdir -p "$WORK_DIR" "$OUT_DIR"

export YOLO_CONFIG_DIR="$WORK_DIR/ultralytics-cfg"
export TORCH_HOME="$WORK_DIR/torch-cache"
export UV_CACHE_DIR="$WORK_DIR/uv-cache"
export TMPDIR="$WORK_DIR/tmp"
mkdir -p "$YOLO_CONFIG_DIR" "$TORCH_HOME" "$UV_CACHE_DIR" "$TMPDIR"

cd "$WORK_DIR"

uv run --python 3.12 \
  --with "numpy<2.0" \
  --with "torch==2.5.1" \
  --with "torchvision==0.20.1" \
  --with "coremltools==8.3.0" \
  --with "ultralytics>=8.3.0" \
  python - <<'PY'
from pathlib import Path
from ultralytics import YOLO

work = Path.cwd()
model = YOLO(str(work / "yolo11n.pt"))
exported = Path(model.export(format="coreml", nms=True, imgsz=640))
print(f"EXPORTED_MLPACKAGE={exported}")
PY

MLPACKAGE="$WORK_DIR/yolo11n.mlpackage"
if [ ! -d "$MLPACKAGE" ]; then
  echo "Expected exported CoreML package at $MLPACKAGE" >&2
  exit 1
fi

rm -rf "$OUT_DIR/yolo11n.mlmodelc"
xcrun coremlcompiler compile "$MLPACKAGE" "$OUT_DIR"
echo "Compiled CoreML model into $OUT_DIR/yolo11n.mlmodelc"
ls -lh "$OUT_DIR/yolo11n.mlmodelc"
