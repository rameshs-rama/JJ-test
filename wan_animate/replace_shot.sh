#!/usr/bin/env bash
#
# replace_shot.sh - replace the character in one shot with the person in a
# reference image, keeping the shot's background, camera and motion
# (Wan2.2-Animate-14B "replacement" mode with the relighting LoRA).
#
# Usage: replace_shot.sh <shot.mp4> <reference.png> <out_dir> [seed]
#
# Writes:
#   <out_dir>/process/     pose, face, mask and background videos made by Wan's
#                          preprocessing (check src_mask.mp4 if a shot looks wrong)
#   <out_dir>/raw.mp4      Wan's output (labelled 30 fps; it holds one frame per
#                          source frame)
#   <out_dir>/frames/      one PNG per source frame, 0001.png onwards
#
# Needs the environment from setup_box.sh.
set -euo pipefail

[ $# -ge 3 ] || { sed -n '2,17p' "$0"; exit 2; }
source "${WAN_WORK:-/workspace/wan}/env.sh"

shot="$(realpath "$1")"
ref="$(realpath "$2")"
out="$(realpath -m "$3")"
seed="${4:-42}"
mkdir -p "$out"
cd "$WAN_SRC"

echo "==> Preprocessing $(basename "$shot") (pose, face crops, character mask)"
# --fps -1 keeps the source frame rate, so output frame i matches source frame i.
"$WAN_PY" wan/modules/animate/preprocess/preprocess_data.py \
  --ckpt_path "$WAN_MODEL/process_checkpoint" \
  --video_path "$shot" \
  --refer_path "$ref" \
  --save_path "$out/process" \
  --resolution_area 1280 720 \
  --fps -1 \
  --replace_flag \
  --iterations 3 --k 7 --w_len 1 --h_len 1

echo "==> Generating (seed $seed)"
"$WAN_PY" generate.py \
  --task animate-14B \
  --ckpt_dir "$WAN_MODEL" \
  --src_root_path "$out/process" \
  --refert_num 1 \
  --replace_flag \
  --use_relighting_lora \
  --base_seed "$seed" \
  --save_file "$out/raw.mp4"

echo "==> Splitting into frames"
"$WAN_PY" - "$shot" "$out/raw.mp4" "$out/frames" <<'PY'
import os, shutil, sys
import cv2
src, raw, dst = sys.argv[1:4]
def count(path):
    cap = cv2.VideoCapture(path); n = 0
    while cap.grab(): n += 1
    return n
n_src, n_raw = count(src), count(raw)
if n_raw < n_src:
    sys.exit(f"Wan returned {n_raw} frames for a {n_src}-frame shot")
shutil.rmtree(dst, ignore_errors=True); os.makedirs(dst)
cap = cv2.VideoCapture(raw)
for i in range(n_src):
    ok, frame = cap.read()
    cv2.imwrite(os.path.join(dst, f"{i + 1:04d}.png"), frame)
print(f"{n_src} frames -> {dst}")
PY
