"""Make a SAM2 source checkout installable without the CUDA toolkit.

Usage: python patch_sam2.py <sam2_checkout_dir>

The SAM2 commit Wan2.2-Animate pins always compiles a small CUDA extension
(sam2._C, used only to find connected components when filling holes in masks),
which fails on machines without nvcc. This drops the extension from setup.py and
gives get_connected_components() an OpenCV fallback with the same outputs. Safe
to run more than once.
"""
import os
import sys

FALLBACK = '''
    try:
        from sam2 import _C
    except ImportError:  # built without the CUDA extension: use OpenCV instead
        import cv2
        import numpy as np

        m = mask.to(torch.uint8).cpu().numpy()
        labels = np.zeros(m.shape, dtype=np.int32)
        counts = np.zeros(m.shape, dtype=np.int32)
        for i in range(m.shape[0]):
            _, lab, stats, _ = cv2.connectedComponentsWithStats(m[i, 0], connectivity=8)
            area = stats[:, cv2.CC_STAT_AREA].astype(np.int32)
            area[0] = 0  # label 0 is the background
            labels[i, 0] = lab
            counts[i, 0] = area[lab]
        return (torch.from_numpy(labels).to(mask.device),
                torch.from_numpy(counts).to(mask.device))
'''


def replace_once(path, old, new, done_marker):
    with open(path) as f:
        text = f.read()
    if done_marker in text:
        return False
    if old not in text:
        sys.exit(f"{path}: expected text not found; is this the pinned SAM2 commit?")
    with open(path, "w") as f:
        f.write(text.replace(old, new, 1))
    return True


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    root = sys.argv[1]
    replace_once(os.path.join(root, "setup.py"),
                 "ext_modules=get_extensions(),", "ext_modules=[],",
                 "ext_modules=[],")
    replace_once(os.path.join(root, "sam2", "utils", "misc.py"),
                 "\n    from sam2 import _C\n", FALLBACK,
                 "use OpenCV instead")
    print("SAM2 patched: no CUDA extension, OpenCV fallback for connected components")


if __name__ == "__main__":
    main()
