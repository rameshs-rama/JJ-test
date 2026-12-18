"""Restore and sharpen faces in a folder of frames with GFPGAN v1.4.

Usage:
    python enhance_faces.py <in_dir> <out_dir> [--strength 0.6] [--model PATH]

--strength blends the restored face over the original: 0 leaves the frame
unchanged and 1 uses the restored face only. Values around 0.5-0.7 keep the
skin texture and lighting from the video while sharpening the eyes, teeth and
edges, which reads as a real photo; 1.0 can look airbrushed.

Frames where no face is found are copied unchanged. A faces.csv file in
<out_dir> lists how many faces were found in each frame, for checking.
"""
import argparse
import csv
import os
import sys

import cv2
import numpy as np


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("in_dir")
    ap.add_argument("out_dir")
    ap.add_argument("--strength", type=float, default=0.6)
    ap.add_argument("--model", default=os.environ.get("GFPGAN_MODEL", "GFPGANv1.4.pth"))
    args = ap.parse_args()

    if not 0.0 <= args.strength <= 1.0:
        sys.exit("--strength must be between 0 and 1")
    from gfpgan import GFPGANer  # imported late so --help works without it

    restorer = GFPGANer(model_path=args.model, upscale=1, arch="clean",
                        channel_multiplier=2, bg_upsampler=None)
    names = sorted(n for n in os.listdir(args.in_dir) if n.lower().endswith((".png", ".jpg")))
    if not names:
        sys.exit(f"No frames in {args.in_dir}")
    os.makedirs(args.out_dir, exist_ok=True)

    rows = []
    for name in names:
        img = cv2.imread(os.path.join(args.in_dir, name), cv2.IMREAD_COLOR)
        _, faces, restored = restorer.enhance(img, has_aligned=False, only_center_face=False,
                                              paste_back=True, weight=0.5)
        if faces and restored is not None:
            if restored.shape != img.shape:
                restored = cv2.resize(restored, (img.shape[1], img.shape[0]), interpolation=cv2.INTER_AREA)
            out = cv2.addWeighted(restored, args.strength, img, 1.0 - args.strength, 0)
        else:
            out = img
        cv2.imwrite(os.path.join(args.out_dir, name), out.astype(np.uint8))
        rows.append((name, len(faces)))

    with open(os.path.join(args.out_dir, "faces.csv"), "w", newline="") as f:
        csv.writer(f).writerows([("frame", "faces_found"), *rows])
    missed = [n for n, k in rows if k == 0]
    print(f"{len(names)} frames, face found in {len(names) - len(missed)}")
    if missed:
        print("no face found in: " + ", ".join(missed))


if __name__ == "__main__":
    main()
