"""Make side-by-side review sheets: original frame next to the generated frame.

Usage:
    python qa_sheets.py <original.mp4 | original_frames_dir> <generated_frames_dir> <out_dir>
                        [--per-sheet 12] [--label shot5]

Each sheet holds --per-sheet frames in two columns; every cell shows the frame
number, the original on the left and the generated frame on the right.
Sheets are written as <out_dir>/<label>_sheet_01.jpg and so on.
"""
import argparse
import os
import shutil
import subprocess
import tempfile

from PIL import Image, ImageDraw, ImageFont

CELL_W, CELL_H, LABEL_H, GAP = 360, 270, 22, 6


def list_frames(folder):
    return [os.path.join(folder, n) for n in sorted(os.listdir(folder))
            if n.lower().endswith((".png", ".jpg"))]


def video_frames(path, scratch):
    exe = shutil.which("ffmpeg")
    if not exe:
        import imageio_ffmpeg
        exe = imageio_ffmpeg.get_ffmpeg_exe()
    out = tempfile.mkdtemp(dir=scratch)
    subprocess.run([exe, "-v", "error", "-i", path, "-fps_mode", "passthrough",
                    os.path.join(out, "%05d.png")], check=True)
    return list_frames(out)


def font(size):
    for path in ("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
                 "/usr/share/fonts/dejavu/DejaVuSans-Bold.ttf"):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("original")
    ap.add_argument("generated")
    ap.add_argument("out_dir")
    ap.add_argument("--per-sheet", type=int, default=12)
    ap.add_argument("--label", default="shot")
    args = ap.parse_args()

    scratch = tempfile.mkdtemp(prefix="qa_")
    try:
        orig = (list_frames(args.original) if os.path.isdir(args.original)
                else video_frames(args.original, scratch))
        gen = list_frames(args.generated)
        n = min(len(orig), len(gen))
        if len(orig) != len(gen):
            print(f"warning: {len(orig)} original vs {len(gen)} generated frames; using {n}")
        os.makedirs(args.out_dir, exist_ok=True)
        f = font(15)
        cols = 2
        cell_w = 2 * CELL_W + GAP
        for s, start in enumerate(range(0, n, args.per_sheet), 1):
            idx = list(range(start, min(start + args.per_sheet, n)))
            rows = (len(idx) + cols - 1) // cols
            sheet = Image.new("RGB", (cols * cell_w + (cols + 1) * GAP * 2,
                                      rows * (CELL_H + LABEL_H) + (rows + 1) * GAP), (24, 24, 28))
            d = ImageDraw.Draw(sheet)
            for k, i in enumerate(idx):
                x = GAP * 2 + (k % cols) * (cell_w + GAP * 2)
                y = GAP + (k // cols) * (CELL_H + LABEL_H + GAP)
                d.text((x, y + 2), f"frame {i + 1}   original | generated", font=f, fill=(255, 230, 120))
                for j, path in enumerate((orig[i], gen[i])):
                    im = Image.open(path).convert("RGB")
                    im.thumbnail((CELL_W, CELL_H), Image.LANCZOS)
                    sheet.paste(im, (x + j * (CELL_W + GAP), y + LABEL_H))
            out = os.path.join(args.out_dir, f"{args.label}_sheet_{s:02d}.jpg")
            sheet.save(out, quality=88)
            print(out)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    main()
