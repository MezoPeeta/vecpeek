"""compare_edge.py <list.txt> <outdir> - renders the list with svgbench and Edge, reports differences.

Score = percent of pixels in the 128px cell that differ by more than 48/255 in any channel.
"""
import pathlib, subprocess, sys, tempfile, time
import numpy as np
from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
EDGE = r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
SIZE, COLS = 128, 10
lst, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).resolve()
out.mkdir(parents=True, exist_ok=True)
files = lst.read_text(encoding="utf-8").split("\n")
rows = -(-len(files) // COLS)

r = subprocess.run([ROOT / "zig-out/bin/svgbench.exe", str(SIZE), "9", str(lst), str(out / "resvg.bmp")],
                   capture_output=True, encoding="utf-8")
(out / "timings.tsv").write_text(r.stdout, encoding="utf-8")
if r.returncode:
    sys.exit(f"svgbench failed ({r.returncode}): {r.stderr[:2000]}")
status = [l.split("\t")[0] for l in r.stdout.splitlines()[1:]]

css = f"*{{margin:0}}body{{background:#fff;width:{SIZE*COLS}px;line-height:0}}img{{width:{SIZE}px;height:{SIZE}px;object-fit:contain;float:left}}"
(out / "edge.html").write_text(f"<!doctype html><meta charset=utf-8><style>{css}</style>" + "".join(
    f'<img alt="" src="{pathlib.Path(f).as_uri()}">' for f in files), encoding="utf-8")
shot = out / "edge.png"
shot.unlink(missing_ok=True)
with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile:
    subprocess.run([EDGE, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
                    f"--user-data-dir={profile}", f"--window-size={SIZE*COLS},{SIZE*rows}",
                    f"--screenshot={shot}", (out / "edge.html").as_uri()], capture_output=True, timeout=60)
    for _ in range(40):
        if shot.exists(): break
        time.sleep(.25)

a = np.asarray(Image.open(out / "resvg.bmp").convert("RGB")).astype(int)
b = np.asarray(Image.open(shot).convert("RGB")).astype(int)
print("sheet sizes", a.shape, b.shape)
scores = []
for i, f in enumerate(files):
    y, x = i // COLS * SIZE, i % COLS * SIZE
    ca, cb = a[y:y+SIZE, x:x+SIZE], b[y:y+SIZE, x:x+SIZE]
    d = (np.abs(ca - cb).max(2) > 48).mean() * 100
    note = " resvg-blank" * bool((ca == 255).all()) + " edge-blank" * bool((cb == 255).all())
    scores.append((d, status[i] + note, f))
good = sum(s[0] < 2 for s in scores)
print(f"{good}/{len(files)} under 2% different; status counts:", {s: status.count(s) for s in set(status)})
for d, n, f in sorted(scores, reverse=True)[:25]:
    if d >= 1 or n != "ok": print(f"{d:6.2f}%  {n:30} {pathlib.Path(f).name}")
