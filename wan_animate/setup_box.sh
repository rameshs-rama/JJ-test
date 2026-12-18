#!/usr/bin/env bash
#
# setup_box.sh - install Wan2.2-Animate-14B (character replacement) on a Linux
# machine with an NVIDIA GPU, e.g. a rented H100.
#
# Everything goes under $WAN_WORK (default /workspace/wan): the Wan2.2 code, a
# Python virtual environment, the model weights and the face-restoration model.
# On a rented box /workspace usually survives the box being stopped, so a
# second run on a new box skips the big downloads.
#
# Usage:
#   bash setup_box.sh                    full install (GPU required)
#   bash setup_box.sh --skip-weights     code and libraries only
#   bash setup_box.sh --skip-gpu-check   install without a GPU (testing only)
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WAN_WORK="${WAN_WORK:-/workspace/wan}"
WAN_REPO="https://github.com/Wan-Video/Wan2.2.git"
WAN_COMMIT="1ea34ff48f87168174e12956e200b1d908b1c5ff"   # Wan2.2 main, 21 Sep 2026
MODEL_REPO="Wan-AI/Wan2.2-Animate-14B"
# flash-attn ships prebuilt Linux wheels only up to torch 2.8 (CUDA 12), so
# torch is pinned there; anything newer means a long CUDA compile.
TORCH_VERSION="2.8.0"
TORCHVISION_VERSION="0.23.0"
TORCHAUDIO_VERSION="2.8.0"
FLASH_ATTN_VERSION="2.8.3.post2"
GFPGAN_URL="https://github.com/TencentARC/GFPGAN/releases/download/v1.3.0/GFPGANv1.4.pth"

DOWNLOAD_WEIGHTS=1
CHECK_GPU=1
for arg in "$@"; do
  case "$arg" in
    --skip-weights)   DOWNLOAD_WEIGHTS=0 ;;
    --skip-gpu-check) CHECK_GPU=0 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Linux" ] || die "This needs Linux (on Windows, use WSL2)."

if [ "$CHECK_GPU" = 1 ]; then
  command -v nvidia-smi >/dev/null || die "No NVIDIA driver found (nvidia-smi missing)."
  nvidia-smi --query-gpu=name,memory.total,compute_cap --format=csv,noheader
  cc="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d ' ')"
  case "$cc" in
    ""|[0-7].*) warn "FlashAttention 2 needs an Ampere-or-newer GPU (compute capability 8.0+); found '${cc:-unknown}'." ;;
  esac
fi

for cmd in git curl; do command -v "$cmd" >/dev/null || die "'$cmd' is not installed."; done

PYTHON=""
for cand in python3.12 python3.11 python3.10 python3.13 python3; do
  if command -v "$cand" >/dev/null && "$cand" -c 'import sys; sys.exit(0 if (3,10) <= sys.version_info[:2] <= (3,13) else 1)'; then
    PYTHON="$cand"; break
  fi
done
[ -n "$PYTHON" ] || die "Need Python 3.10-3.13."

mkdir -p "$WAN_WORK"
WAN_SRC="$WAN_WORK/Wan2.2"
VENV="$WAN_WORK/venv"
MODEL_DIR="$WAN_WORK/models/Wan2.2-Animate-14B"

log "Wan2.2 code at commit ${WAN_COMMIT:0:12}"
if [ ! -d "$WAN_SRC/.git" ]; then
  git init -q "$WAN_SRC"
  git -C "$WAN_SRC" remote add origin "$WAN_REPO"
fi
git -C "$WAN_SRC" fetch -q --depth 1 origin "$WAN_COMMIT"
git -C "$WAN_SRC" checkout -q FETCH_HEAD

log "Python environment ($("$PYTHON" --version))"
if [ ! -x "$VENV/bin/python" ]; then
  if ! "$PYTHON" -m venv "$VENV" 2>/dev/null; then
    rm -rf "$VENV"
    "$PYTHON" -m pip install -q --user uv
    "$HOME/.local/bin/uv" venv -q --seed --python "$PYTHON" "$VENV"
  fi
fi
PY="$VENV/bin/python"
"$PY" -m pip install -q --upgrade pip setuptools wheel packaging

# Wan pins numpy<2; constraining it everywhere stops later installs (pandas,
# matplotlib's contourpy) from pulling versions that need numpy 2.
CONSTRAINTS="$WAN_WORK/constraints.txt"
printf 'torch==%s\ntorchvision==%s\ntorchaudio==%s\nnumpy<2\n' \
  "$TORCH_VERSION" "$TORCHVISION_VERSION" "$TORCHAUDIO_VERSION" > "$CONSTRAINTS"
pip_install() { "$PY" -m pip install --progress-bar off -c "$CONSTRAINTS" "$@"; }

log "PyTorch $TORCH_VERSION"
pip_install "torch==$TORCH_VERSION" "torchvision==$TORCHVISION_VERSION" "torchaudio==$TORCHAUDIO_VERSION"

log "Wan2.2 requirements (base + animate)"
grep -viE '^[[:space:]]*flash[-_]attn' "$WAN_SRC/requirements.txt" > "$WAN_WORK/requirements-base.txt"
# SAM2 is installed on its own below; the pose detector runs on the GPU.
grep -viE 'sam2' "$WAN_SRC/requirements_animate.txt" \
  | sed -E 's/^onnxruntime[[:space:]]*$/onnxruntime-gpu/' > "$WAN_WORK/requirements-animate.txt"
pip_install -r "$WAN_WORK/requirements-base.txt"
pip_install -r "$WAN_WORK/requirements-animate.txt"
# Imported by Wan but missing from its requirement files: moviepy by the
# animate preprocessing, librosa by `import wan` (via the speech-to-video code).
pip_install moviepy librosa "huggingface_hub[hf_transfer]"

log "SAM2 (segmentation, as pinned by Wan)"
sam2_commit="$(grep -oE 'facebookresearch/sam2\.git@[0-9a-f]+' "$WAN_SRC/requirements_animate.txt" | cut -d@ -f2)"
[ -n "$sam2_commit" ] || die "Could not find the SAM2 pin in requirements_animate.txt"
# That SAM2 commit always compiles a CUDA extension, which needs nvcc. Install
# a patched copy instead (see patch_sam2.py), built against the torch above.
if ! "$PY" -c 'import sam2' 2>/dev/null; then
  SAM2_SRC="$WAN_WORK/sam2-src"
  if [ ! -d "$SAM2_SRC/.git" ]; then
    git init -q "$SAM2_SRC"
    git -C "$SAM2_SRC" remote add origin https://github.com/facebookresearch/sam2.git
  fi
  git -C "$SAM2_SRC" fetch -q --depth 1 origin "$sam2_commit"
  git -C "$SAM2_SRC" checkout -q --force FETCH_HEAD
  "$PY" "$SCRIPT_DIR/patch_sam2.py" "$SAM2_SRC"
  # Editable, as Wan does: SAM2's model configs (sam2_configs/*.yaml) are not
  # packaged, so they must be read from the checkout.
  pip_install --no-build-isolation -e "$SAM2_SRC"
fi

log "flash-attn $FLASH_ATTN_VERSION"
if ! "$PY" -c 'import flash_attn' 2>/dev/null; then
  py_tag="$("$PY" -c 'import sys; print(f"cp{sys.version_info[0]}{sys.version_info[1]}")')"
  abi="$("$PY" -c 'import torch; print(str(torch._C._GLIBCXX_USE_CXX11_ABI).upper())')"
  wheel="flash_attn-${FLASH_ATTN_VERSION}+cu12torch${TORCH_VERSION%.*}cxx11abi${abi}-${py_tag}-${py_tag}-linux_x86_64.whl"
  url="https://github.com/Dao-AILab/flash-attention/releases/download/v${FLASH_ATTN_VERSION}/${wheel}"
  if [ "$(uname -m)" = "x86_64" ] && pip_install "$url"; then
    :
  else
    warn "No prebuilt flash-attn for this machine; compiling (needs nvcc, can take 30+ minutes)."
    pip_install ninja psutil
    MAX_JOBS="${MAX_JOBS:-8}" pip_install --no-build-isolation "flash-attn==$FLASH_ATTN_VERSION"
  fi
fi

log "Face restoration (GFPGAN v1.4)"
pip_install gfpgan
# basicsr 1.4.2 imports a torchvision module that torchvision 0.17+ removed.
# Locate the file without importing basicsr, since that import is what fails.
deg="$("$PY" -c 'import importlib.util, os; print(os.path.join(importlib.util.find_spec("basicsr").submodule_search_locations[0], "data", "degradations.py"))')"
sed -i 's/from torchvision.transforms.functional_tensor import rgb_to_grayscale/from torchvision.transforms.functional import rgb_to_grayscale/' "$deg"
mkdir -p "$WAN_WORK/models/gfpgan"
[ -s "$WAN_WORK/models/gfpgan/GFPGANv1.4.pth" ] || curl -fL --retry 3 -o "$WAN_WORK/models/gfpgan/GFPGANv1.4.pth" "$GFPGAN_URL"

if [ "$DOWNLOAD_WEIGHTS" = 1 ]; then
  log "Model weights: $MODEL_REPO -> $MODEL_DIR (large; resumes if interrupted)"
  HF_HUB_ENABLE_HF_TRANSFER=1 "$PY" - "$MODEL_REPO" "$MODEL_DIR" <<'PY'
import sys
from huggingface_hub import snapshot_download
snapshot_download(repo_id=sys.argv[1], local_dir=sys.argv[2])
PY
  du -sh "$MODEL_DIR"
fi

log "Checking the install"
(cd "$WAN_SRC" && CHECK_GPU="$CHECK_GPU" "$PY" - <<'PY'
import os
import torch, flash_attn, sam2, onnxruntime, decord, peft, gfpgan
from hydra import compose
compose(config_name="sam2_hiera_l.yaml")  # SAM2 config Wan's preprocessing loads
if os.environ["CHECK_GPU"] == "1":
    import wan  # touches the GPU on import
print("torch", torch.__version__, "| CUDA available:", torch.cuda.is_available())
print("flash_attn", flash_attn.__version__, "| onnxruntime providers:", onnxruntime.get_available_providers())
PY
)
cat > "$WAN_WORK/env.sh" <<EOF
export WAN_WORK="$WAN_WORK"
export WAN_SRC="$WAN_SRC"
export WAN_PY="$PY"
export WAN_MODEL="$MODEL_DIR"
export GFPGAN_MODEL="$WAN_WORK/models/gfpgan/GFPGANv1.4.pth"
EOF
log "Done. Settings saved to $WAN_WORK/env.sh"
