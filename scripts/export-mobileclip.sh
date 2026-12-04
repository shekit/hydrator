#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$REPO_ROOT/.harness/mobileclip-export"
OUT_DIR="$REPO_ROOT/resources/Models"
mkdir -p "$WORK_DIR" "$OUT_DIR"

export HF_HOME="$WORK_DIR/hf-cache"
export TORCH_HOME="$WORK_DIR/torch-cache"
export UV_CACHE_DIR="$WORK_DIR/uv-cache"
export TMPDIR="$WORK_DIR/tmp"
mkdir -p "$HF_HOME" "$TORCH_HOME" "$UV_CACHE_DIR" "$TMPDIR"

cd "$WORK_DIR"

uv run --python 3.12 \
  --with "numpy<2.0" \
  --with "torch==2.5.1" \
  --with "torchvision==0.20.1" \
  --with "timm>=1.0.15" \
  --with "open-clip-torch>=2.31.0" \
  --with "coremltools==8.3.0" \
  python - "$OUT_DIR" <<'PY'
import json
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import open_clip
import torch
import torch.nn as nn
import torch.nn.functional as F

out_dir = Path(sys.argv[1])
work_dir = Path.cwd()

model_name = "MobileCLIP2-S2"
pretrained = "dfndr2b"
print(f"Loading {model_name} ({pretrained})...")
model, _, preprocess = open_clip.create_model_and_transforms(model_name, pretrained=pretrained)
tokenizer = open_clip.get_tokenizer(model_name)
model.eval()

# Reparameterize MobileOne/FastViT blocks for fast single-branch inference
try:
    from timm.utils.model import reparameterize_model
    model.visual = reparameterize_model(model.visual)
    print("Reparameterized visual encoder via timm.utils.model.reparameterize_model")
except Exception as exc:
    print(f"Reparameterize note: {exc}")

# Extract exact preprocessing params from open_clip transform
img_size = 256
mean = [0.0, 0.0, 0.0]
std = [1.0, 1.0, 1.0]
for t in getattr(preprocess, "transforms", []):
    cls = t.__class__.__name__
    if cls == "Resize" and hasattr(t, "size"):
        img_size = t.size if isinstance(t.size, int) else t.size[0]
    elif cls == "CenterCrop" and hasattr(t, "size"):
        img_size = t.size if isinstance(t.size, int) else t.size[0]
    elif cls == "Normalize":
        mean = [float(x) for x in t.mean]
        std = [float(x) for x in t.std]

print(f"Image size={img_size}, mean={mean}, std={std}")

class NormalizedImageEncoder(nn.Module):
    def __init__(self, clip_model, mean_vals, std_vals):
        super().__init__()
        self.clip_model = clip_model
        self.register_buffer("mean", torch.tensor(mean_vals, dtype=torch.float32).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor(std_vals, dtype=torch.float32).view(1, 3, 1, 1))

    def forward(self, x):
        # Input x arrives in [0, 1] RGB from CoreML ImageType(scale=1/255)
        x = (x - self.mean) / self.std
        feats = self.clip_model.encode_image(x)
        return F.normalize(feats, dim=-1)

wrapper = NormalizedImageEncoder(model, mean, std).eval()
example = torch.rand(1, 3, img_size, img_size, dtype=torch.float32)

with torch.no_grad():
    sample_emb = wrapper(example)
    embed_dim = int(sample_emb.shape[-1])
    print(f"Visual embedding dim={embed_dim}, norm={sample_emb.norm().item():.4f}")

traced = torch.jit.trace(wrapper, example)
mlmodel = ct.convert(
    traced,
    inputs=[
        ct.ImageType(
            name="image",
            shape=(1, 3, img_size, img_size),
            scale=1.0 / 255.0,
            bias=[0.0, 0.0, 0.0],
            color_layout=ct.colorlayout.RGB,
        )
    ],
    outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
    compute_precision=ct.precision.FLOAT16,
    minimum_deployment_target=ct.target.macOS14,
)

mlpackage_path = work_dir / "mobileclip2_s2_image.mlpackage"
mlmodel.save(str(mlpackage_path))
print(f"Saved {mlpackage_path}")

# Precompute normalized text embeddings for drinking vs. hard-negative classes
prompt_groups = [
    {
        "id": "drinking",
        "label": "Drinking from bottle/cup",
        "isPositive": True,
        "prompts": [
            "a webcam photo of a person drinking water from a water bottle",
            "a person drinking from a bottle, flask, tumbler, mug, or glass",
            "a person tilting a water bottle or cup up to their mouth to drink",
            "a person taking a sip from a reusable water bottle or coffee mug",
            "a person drinking through a straw from a bottle or tumbler",
            "a close-up of someone sipping a drink from a bottle or cup",
        ],
    },
    {
        "id": "holding_bottle",
        "label": "Holding bottle (not drinking)",
        "isPositive": False,
        "prompts": [
            "a person holding a water bottle or mug in their hand away from their mouth",
            "a person showing a water bottle to the camera without drinking",
            "a person sitting at a desk with a water bottle or cup nearby",
        ],
    },
    {
        "id": "touching_face",
        "label": "Touching face / chin",
        "isPositive": False,
        "prompts": [
            "a person touching their face, chin, or mouth with their bare hand",
            "a person resting their chin or cheek on their hand while looking at a screen",
            "a person covering their mouth or rubbing their nose with their hand",
        ],
    },
    {
        "id": "holding_phone",
        "label": "Holding phone",
        "isPositive": False,
        "prompts": [
            "a person holding a smartphone near their face or ear",
            "a person looking at or talking on a mobile phone",
        ],
    },
    {
        "id": "idle_desk",
        "label": "Sitting at desk",
        "isPositive": False,
        "prompts": [
            "a webcam photo of a person sitting at a desk looking at a computer screen",
            "a person working on a laptop without holding a bottle or cup",
            "a headshot of a person looking straight at a webcam",
        ],
    },
]

logit_scale = float(model.logit_scale.exp().detach().cpu().item()) if hasattr(model, "logit_scale") else 100.0
categories_out = []
with torch.no_grad():
    for group in prompt_groups:
        tokens = tokenizer(group["prompts"])
        txt = model.encode_text(tokens)
        txt = F.normalize(txt, dim=-1)
        # Average normalized prompt vectors then re-normalize (standard CLIP prompt ensembling)
        proto = F.normalize(txt.mean(dim=0, keepdim=True), dim=-1).squeeze(0)
        categories_out.append({
            "id": group["id"],
            "label": group["label"],
            "isPositive": group["isPositive"],
            "embedding": [round(float(v), 6) for v in proto.cpu().tolist()],
        })

payload = {
    "model": f"{model_name}:{pretrained}",
    "imageSize": img_size,
    "embeddingDim": embed_dim,
    "logitScale": round(logit_scale, 4),
    "categories": categories_out,
}
prompts_path = out_dir / "drink_prompts.json"
prompts_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")
print(f"Saved {prompts_path} (logitScale={logit_scale:.2f})")
PY

rm -rf "$OUT_DIR/mobileclip2_s2_image.mlmodelc"
xcrun coremlcompiler compile "$WORK_DIR/mobileclip2_s2_image.mlpackage" "$OUT_DIR"
echo "Compiled CoreML MobileCLIP2-S2 into $OUT_DIR/mobileclip2_s2_image.mlmodelc"
du -sh "$OUT_DIR/mobileclip2_s2_image.mlmodelc" "$OUT_DIR/drink_prompts.json"
