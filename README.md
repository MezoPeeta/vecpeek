# VecPeek

Fast SVG thumbnails for Windows File Explorer.

- **Fast:** a typical icon takes under a millisecond. No browser is started.
- **Accurate:** drawn with [resvg](https://github.com/linebender/resvg), including CSS, text, filters, masks and `.svgz`.
- **Self-contained:** one DLL, installed for your user only, no admin rights.
- **Private:** never opens files or web addresses that an SVG links to.

Needs 64-bit (x64) Windows 10 or 11.

## Install

1. Download and run `VecPeek-<version>-x64-setup.exe`.
   Windows may warn that the publisher is unknown, because the file isn't signed.
   Choose **More info → Run anyway** if you trust where you got it.
2. If you use PowerToys, turn off **SVG thumbnails** under **File Explorer add-ons**.

To update, run the new version's setup.

**Without the installer:** download `VecPeek-<version>-x64.zip`, choose **Extract All**, and double-click
`install.cmd`. Both ways install to `%LOCALAPPDATA%\Programs\VecPeek`.

For a silent install, run the setup with `/VERYSILENT`.

## Uninstall

Open **Settings → Apps → Installed apps** and uninstall **VecPeek**. If you used the zip, run `uninstall.cmd`
instead. If another program handled SVG thumbnails before, such as PowerToys, it takes over again.

## Problems

**I still see the old icons.** Windows keeps old thumbnails. Run **Disk Cleanup**, tick **Thumbnails**, then reopen the folder.

**No thumbnails at all.** Use the Medium icons view or larger. In File Explorer Options → View, untick **Always show icons, never thumbnails**.

**One file has no thumbnail.** It's probably damaged. Try opening it in a browser. Files over 64 MB, or that take
longer than 5 seconds to draw, are skipped.

## Known limits

- This makes thumbnails only; it doesn't add SVG to the preview pane.
- HTML inside an SVG isn't drawn, and animations show their first frame.
- CSS variables get one value for the whole file; per-element and `@media` changes are ignored.
- A line of text that mixes several complex scripts, such as Hindi and Thai, can show boxes.

## Build from source

Needs Zig 0.15.1, the Visual Studio C++ build tools, and Rust 1.101.0 (`rustup toolchain install 1.101.0`),
which is only used to build resvg.

1. Unpack `resvg-0.51.0.tar.xz` from the [resvg v0.51.0 release](https://github.com/linebender/resvg/releases/tag/v0.51.0) into `vendor/`.
2. In `vendor/resvg-0.51.0`, run `git apply ../../patches/resvg-no-external-files.patch`. **Don't skip this:**
   without it, a malicious SVG can make Explorer connect to another computer.
3. From this folder, run `powershell -ExecutionPolicy Bypass -File package\package.ps1 -Version 0.1.0`.
   It builds everything, runs the unit tests and writes the zip and the setup to `dist\`. The setup needs
   [Inno Setup](https://jrsoftware.org/isinfo.php) 6.3 or later; without it you only get the zip.

After that, `zig build` is enough to rebuild while developing.

### Tests

- `zig build test` runs the unit tests.
- `zig-out\bin\host.exe zig-out\bin\vecpeek.dll 128 list.txt sheet.bmp` loads the DLL like Explorer does, without
  registering it, and checks its behaviour, output and memory use. `list.txt` holds one SVG path per line.
- `zig-out\bin\svgbench.exe 256 9 list.txt` times each file. Set `SVGBENCH_ALL_FONTS=1` to load every system font.
- `python tests\compare_edge.py list.txt outdir` compares the output with Edge (needs Pillow and NumPy).
- `python tests\make_cases.py` regenerates the samples in `tests\svgs`.

## Licence

[MIT](LICENSE). The libraries built into the DLL keep their own licences, listed in the `LICENSES.txt` that ships
with each release.
