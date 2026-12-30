# VecPeek

Fast, accurate SVG thumbnails for Windows File Explorer.

**[Download the latest release](https://github.com/MezoPeeta/vecpeek/releases/latest)** (Windows 10 or 11, 64-bit)

| Before (PowerToys) | After (VecPeek) |
|:---:|:---:|
| ![A black square instead of the logo](docs/before.png) | ![The logo drawn correctly](docs/after.png) |

The same file in File Explorer. The small Edge badge is added by Windows, to show which app opens the file.

## Why use it

- **Fast:** a few milliseconds for the first thumbnail, usually one or two after that ([benchmarks](#benchmarks)).
- **Accurate:** draws CSS, text, filters, masks, patterns, clip paths and `.svgz`, including files that trip up
  other previewers.
- **Light:** one 4 MB DLL. No browser, no .NET, no background program, no temporary files.
- **Safe:** never opens the files or web addresses an SVG links to, and runs outside Explorer, so a bad file
  shouldn't take Explorer down with it.
- **Easy to remove:** installs for your user only, without admin rights, and puts the previous thumbnail handler
  back when you uninstall it.

Needs 64-bit (x64) Windows 10 or 11.

## Compared with PowerToys

![Nine SVG files drawn by PowerToys and by VecPeek](docs/comparison.png)

| | PowerToys 0.103 | VecPeek 0.1 |
|---|---|---|
| Time per thumbnail | about 900 ms | 1 to 4 ms for the first, then 0.3 to 2.3 ms |
| Memory per thumbnail | about 150 MB, for the program and its browser | about 10 MB in total, for the process hosting the DLL |
| Missing, blank or cropped | 4 of 9 | 0 of 9 |
| Started for each file | a .NET program and a WebView2 (Edge) browser | nothing |
| Temporary files for each file | SVG copy, bitmap and browser profile | none |

<sub>Several of the nine files were picked because they are known to cause trouble, so expect fewer failures in an
average folder.</sub>

**Why PowerToys gets some files wrong.** It edits the SVG as plain text before giving it to the browser. For example,
it looks for `width="` and also finds it inside `stroke-width="`
([issue 51840](https://github.com/microsoft/PowerToys/issues/51840)). It then puts the SVG inside an HTML page, where
XML features such as `svg:` prefixes and entities don't work. VecPeek reads the file as XML, as SVG is meant to be.

**When PowerToys is the better choice:**

- You want SVGs in the **preview pane**. VecPeek only makes thumbnails so far.
- Your SVGs contain **HTML**, or change CSS variables per element. A real browser handles those; VecPeek doesn't.
- You want other formats too, such as Markdown or G-code. You can keep PowerToys for those and turn off only its
  SVG thumbnails.

## Benchmarks

![Bar chart: PowerToys takes 869 to 940 ms per thumbnail, VecPeek 1.1 to 3.9 ms](docs/benchmark.svg)

| Milliseconds per thumbnail | PowerToys | VecPeek, first | VecPeek, later ones |
|---|---:|---:|---:|
| Simple icon | 940 | 1.1 | 0.31 |
| Text | 905 | 3.9 | 1.07 |
| Shadow (filter) | 879 | 2.9 | 1.36 |
| Embedded PNG | 869 | 3.1 | 2.33 |

- **Setup:** AMD Ryzen 5 8600G, 32 GB RAM, Windows 11 Pro, PowerToys 0.103. Thumbnails are 256 px; PowerToys and
  "first" are medians of 9 runs, "later ones" of 100.
- **PowerToys** starts its program again for every thumbnail, so that start is included.
- **VecPeek** stays loaded between thumbnails. "First" is the first one in a new process; starting Windows' host
  process, which happens once, isn't included.
- **Left out for both:** Explorer's own overhead. Fonts and programs were already in Windows' file cache, so the very
  first thumbnail after a restart will be slower.

To repeat this on your PC: `python tests\bench_powertoys.py` after building from source.

## How it works

1. Explorer needs a thumbnail and loads `vecpeek.dll` in a separate Windows process (`dllhost.exe`). The process
   stays around for the next files, so there is nothing to start each time.
2. The DLL reads the SVG straight from Explorer into memory.
3. It fixes what browsers tolerate but strict readers don't: compressed files, UTF-16 and Latin-1 text, wrongly
   labelled images and CSS variables.
4. If the file has text, it loads only the fonts that text needs, using Windows' own font list. Opening every
   installed font would be much slower.
5. [resvg](https://github.com/linebender/resvg), a dedicated SVG renderer, draws the picture at exactly the size
   Explorer asked for. This runs on its own thread with a 5 second limit.
6. The finished picture goes back to Explorer as a bitmap, and Windows caches it.

The DLL is written in Zig and calls resvg, which is written in Rust, through its C interface.

## Install

1. If you use PowerToys, **first** turn off **SVG thumbnails** under **File Explorer add-ons**. Turning it off
   later also removes VecPeek's registration, because both use the same registry entry.
2. Download `VecPeek-<version>-x64-setup.exe` from the [latest release](https://github.com/MezoPeeta/vecpeek/releases/latest) and run it.
   Windows may warn that the publisher is unknown, because the file isn't signed.
   Choose **More info → Run anyway** if you trust where you got it.

To update, run the new version's setup.

**Without the installer:** download `VecPeek-<version>-x64.zip` from the same page, choose **Extract All**, and double-click
`install.cmd`. Both ways install to `%LOCALAPPDATA%\Programs\VecPeek`.

For a silent install, run the setup with `/VERYSILENT`.

## Uninstall

Open **Settings → Apps → Installed apps** and uninstall **VecPeek**. If you used the zip, run `uninstall.cmd`
instead. If another program handled SVG thumbnails before, such as PowerToys, it takes over again.

## Problems

**I still see the old icons.** Windows keeps old thumbnails. Run **Disk Cleanup**, tick **Thumbnails**, then reopen the folder.

**Thumbnails stopped after changing PowerToys settings.** PowerToys took over or cleared the registry entry. Make sure
its **SVG thumbnails** setting is off, then run the VecPeek setup again.

**No thumbnails at all.** Use the Medium icons view or larger. In File Explorer Options → View, untick **Always show icons, never thumbnails**.

**One file has no thumbnail.** It's probably damaged. Try opening it in a browser. Files over 64 MB, or that take
longer than 5 seconds to draw, are skipped.

## Known limits

- This makes thumbnails only; it doesn't add SVG to the preview pane.
- HTML inside an SVG isn't drawn, and animations show their first frame.
- CSS variables get one value for the whole file; per-element and `@media` changes are ignored.
- A line of text that mixes several complex scripts, such as Hindi and Thai, can show boxes.

## Build from source

Needs Zig 0.17.1, the Visual Studio C++ build tools, and Rust 1.101.0 (`rustup toolchain install 1.101.0`),
which is only used to build resvg.

1. Unpack `resvg-0.51.0.tar.xz` from the [resvg v0.51.0 release](https://github.com/linebender/resvg/releases/tag/v0.51.0) into `vendor/`.
2. In `vendor/resvg-0.51.0`, run `git apply ../../patches/resvg-no-external-files.patch`. **Don't skip this:**
   without it, a malicious SVG can make Explorer connect to another computer.
3. From this folder, run `powershell -ExecutionPolicy Bypass -File package\package.ps1 -Version 0.1.0`.
   It builds everything, runs the unit tests and writes the zip and the setup to `dist\`. The setup needs
   [Inno Setup](https://jrsoftware.org/isinfo.php) 6.3 or later; without it you only get the zip.

After that, `zig build` is enough to rebuild while developing.

### Tests

- `git config core.hooksPath .githooks` makes Git run the tests before every push. Do this once after cloning.
- `zig build test` runs the unit tests.
- `zig-out\bin\host.exe zig-out\bin\vecpeek.dll 128 list.txt sheet.bmp` loads the DLL like Explorer does, without
  registering it, and checks its behaviour, output and memory use. `list.txt` holds one SVG path per line.
- `zig-out\bin\svgbench.exe 256 9 list.txt` times each file. Set `SVGBENCH_ALL_FONTS=1` to load every system font.
- `python tests\compare_edge.py list.txt outdir` compares the output with Edge (needs Pillow and NumPy).
- `python tests\bench_powertoys.py` compares speed with an installed PowerToys (needs psutil).
- `python tests\make_cases.py` regenerates the samples in `tests\svgs`.

## Licence

[MIT](LICENSE). The libraries built into the DLL keep their own licences, listed in the `LICENSES.txt` that ships
with each release.
