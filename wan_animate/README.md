# Character replacement with Wan2.2-Animate

Scripts for swapping the character in a video clip for a real person, using
[Wan2.2-Animate-14B](https://github.com/Wan-Video/Wan2.2) in *replacement*
mode. The original background, camera and motion are kept, and the relighting
LoRA matches the person to each shot's lighting. A face-restoration pass and
side-by-side review sheets help check every frame.

Generation needs a Linux machine with a large NVIDIA GPU (an 80 GB H100 or
similar). Splitting, review sheets and assembly run anywhere with Python 3,
Pillow and ffmpeg.

| Script | What it does |
|---|---|
| `setup_box.sh` | Installs Wan2.2 (pinned commit), PyTorch 2.8 with a prebuilt FlashAttention wheel, SAM2, GFPGAN and the model weights under `$WAN_WORK` (default `/workspace/wan`). Re-running skips what is already there. |
| `patch_sam2.py` | Used by `setup_box.sh`: lets the SAM2 version Wan pins install without the CUDA compiler. |
| `replace_shot.sh` | One shot in, one shot out: Wan's preprocessing (pose, face crops, character mask) then generation, split into one PNG per source frame. |
| `enhance_faces.py` | GFPGAN face restoration on a folder of frames, blended with the original (`--strength`, default 0.6) so skin texture and lighting survive. |
| `qa_sheets.py` | Contact sheets showing each original frame next to its generated frame, for review. |
| `assemble.py` | Joins generated and untouched shots from a JSON plan, scales to the output size and adds the audio. |

## Typical run

```bash
bash setup_box.sh                                   # once per machine
bash replace_shot.sh shot.mp4 person.png out/shot   # per shot
python enhance_faces.py out/shot/frames out/shot/enhanced
python qa_sheets.py shot.mp4 out/shot/enhanced qa --label shot
python assemble.py plan.json final.mp4
```

Cut each shot at its hard cuts first (for example with ffmpeg's `select='gt(scene,0.25)'`)
so every piece Wan sees is one continuous camera shot, and give it a reference
photo of the person in the outfit they should wear. A full-body or three-quarter
length photo with a clearly visible face works best.

Only use photos of people who have agreed to be used this way.
