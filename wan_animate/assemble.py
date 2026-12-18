"""Join generated and original shots into the final video.

Usage:
    python assemble.py plan.json output.mp4

plan.json lists the pieces in order; paths are relative to the plan file:

    {
      "fps": 25,
      "size": [1440, 1080],
      "audio": "segment_audio.wav",
      "parts": [
        {"frames": "out/shot1/enhanced", "first": 1, "last": 105},
        {"video": "shots/shot1.mp4", "first": 106, "last": 150},
        {"video": "shots/shot2.mp4"}
      ]
    }

"frames" is a folder of numbered PNG/JPG frames, "video" a video file. "first"
and "last" pick an inclusive, 1-based frame range (default: all frames). Every
frame is scaled to "size" (letterboxed if its shape differs) and the audio is
laid under the joined frames.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

from PIL import Image


def ffmpeg_exe():
    exe = shutil.which("ffmpeg")
    if exe:
        return exe
    import imageio_ffmpeg  # bundled with Wan's requirements
    return imageio_ffmpeg.get_ffmpeg_exe()


def frames_of(part, base, scratch):
    if "frames" in part:
        folder = os.path.join(base, part["frames"])
    else:
        folder = tempfile.mkdtemp(dir=scratch)
        subprocess.run([ffmpeg_exe(), "-v", "error", "-i", os.path.join(base, part["video"]),
                        "-fps_mode", "passthrough", os.path.join(folder, "%05d.png")], check=True)
    names = sorted(n for n in os.listdir(folder) if n.lower().endswith((".png", ".jpg")))
    first = part.get("first", 1)
    last = part.get("last", len(names))
    if not 1 <= first <= last <= len(names):
        sys.exit(f"Frame range {first}-{last} is outside {folder} ({len(names)} frames)")
    return [os.path.join(folder, n) for n in names[first - 1:last]]


def fit(img, size):
    w, h = size
    scale = min(w / img.width, h / img.height)
    resized = img.resize((round(img.width * scale), round(img.height * scale)), Image.LANCZOS)
    if resized.size == (w, h):
        return resized
    canvas = Image.new("RGB", (w, h))
    canvas.paste(resized, ((w - resized.width) // 2, (h - resized.height) // 2))
    return canvas


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    plan_path, output = sys.argv[1], sys.argv[2]
    with open(plan_path) as f:
        plan = json.load(f)
    base = os.path.dirname(os.path.abspath(plan_path))
    fps, size = plan.get("fps", 25), tuple(plan.get("size", (1440, 1080)))

    scratch = tempfile.mkdtemp(prefix="assemble_")
    try:
        seq = os.path.join(scratch, "seq")
        os.makedirs(seq)
        n = 0
        for i, part in enumerate(plan["parts"], 1):
            paths = frames_of(part, base, scratch)
            for p in paths:
                n += 1
                fit(Image.open(p).convert("RGB"), size).save(os.path.join(seq, f"{n:05d}.png"))
            print(f"part {i}: {len(paths)} frames")

        cmd = [ffmpeg_exe(), "-v", "error", "-y", "-framerate", str(fps), "-i", os.path.join(seq, "%05d.png")]
        if plan.get("audio"):
            cmd += ["-i", os.path.join(base, plan["audio"]), "-c:a", "aac", "-b:a", "192k", "-shortest"]
        cmd += ["-c:v", "libx264", "-preset", "slow", "-crf", "16", "-pix_fmt", "yuv420p",
                "-movflags", "+faststart", output]
        subprocess.run(cmd, check=True)
        print(f"{n} frames, {n / fps:.2f} s at {fps} fps, {size[0]}x{size[1]} -> {output}")
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    main()
