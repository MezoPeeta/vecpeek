"""Times VecPeek against the installed PowerToys thumbnailer on files from tests/svgs.

PowerToys starts its program for every thumbnail, so that is what gets timed. VecPeek is
timed through COM, as Explorer calls it: the first thumbnail in a new process, then later
ones. Needs psutil. Takes about a minute.
"""
import os, pathlib, re, shutil, statistics, subprocess, sys, tempfile, threading, time
import psutil

ROOT = pathlib.Path(__file__).resolve().parent.parent
HOST, DLL = ROOT / "zig-out/bin/host.exe", ROOT / "zig-out/bin/vecpeek.dll"
POWERTOYS = next((p for p in (pathlib.Path(os.environ[v]) / "PowerToys/PowerToys.SvgThumbnailProvider.exe"
                              for v in ("LOCALAPPDATA", "ProgramFiles")) if p.exists()), None)
FILES = {"Simple icon": "heroicon_stroke_width", "Text": "text", "Shadow (filter)": "blur_shadow", "Embedded PNG": "embedded_png"}
SIZE, RUNS = "256", 9


def vecpeek(files, tmp):
    listing = tmp / "list.txt"
    listing.write_text("\n".join(f.as_posix() for f in files), encoding="utf-8")
    r = subprocess.run([HOST, DLL, SIZE, listing, tmp / "sheet.bmp", "--times"], capture_output=True, text=True, check=True)
    return [int(t) / 1000 for t in re.findall(r"^time (\d+)", r.stderr, re.M)]


def powertoys(svg, tmp):
    """Milliseconds, and peak private MB of the program plus the browser it starts."""
    copy = tmp / svg.name
    shutil.copy(svg, copy)
    start = time.perf_counter()
    p = psutil.Popen([POWERTOYS, copy, SIZE])
    peak, done = 0, threading.Event()

    def watch():
        nonlocal peak
        while not done.is_set():
            total = 0
            try:
                for proc in [p, *p.children(recursive=True)]:
                    try: total += proc.memory_info().private
                    except psutil.Error: pass
            except psutil.Error: pass
            peak = max(peak, total)
            time.sleep(.05)

    t = threading.Thread(target=watch); t.start()
    p.wait(timeout=30)
    ms = (time.perf_counter() - start) * 1000
    done.set(); t.join()
    return ms, peak / 2**20


if not POWERTOYS: sys.exit("PowerToys is not installed.")
median = statistics.median
with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
    tmp = pathlib.Path(d)
    print(f"{'milliseconds, median of ' + str(RUNS):30}{'PowerToys':>11}{'min-max':>12}{'VecPeek first':>15}{'later':>8}")
    peaks = []
    for label, name in FILES.items():
        svg = ROOT / f"tests/svgs/{name}.svg"
        runs = [powertoys(svg, tmp) for _ in range(RUNS)]
        ms = [r[0] for r in runs]; peaks += [r[1] for r in runs]
        first = [vecpeek([svg], tmp)[0] for _ in range(RUNS)]
        later = vecpeek([svg] * 101, tmp)[1:]
        print(f"{label:30}{median(ms):11.0f}{f'{min(ms):.0f}-{max(ms):.0f}':>12}{median(first):15.1f}{median(later):8.2f}", flush=True)
    print(f"PowerToys peak private memory per thumbnail: {median(peaks):.0f} MB")
