<p align="center">
  <picture>
    <source srcset="assets/icon.svg" type="image/svg+xml">
    <img src="assets/icon-256.png" width="128" height="128" alt="psd-preview icon: stacked PSD canvases with a transparency checkerboard thumbnail">
  </picture>
</p>

# psd-preview

A Windows Explorer thumbnail and preview pane extension for PSD/PSB files,
written in Zig 0.17.1. The product is a single in-process COM DLL
(`psd_preview.dll`) with no external runtime dependency: thumbnails are loaded
in isolation by `dllhost.exe` and the preview pane by `prevhost.exe`, so the
DLL is never injected into `explorer.exe`.

Documentation:

- [docs/architecture.md](docs/architecture.md): module map and data flow.
- [docs/contributing.md](docs/contributing.md): build, test, format and
  release workflow for contributors.

## Build and test

Prerequisite: Zig `0.17.1` (`build.zig.zon` pins `minimum_zig_version`).

```powershell
zig build                 # writes zig-out\bin\psd_preview.dll
zig build test            # runs the parser and renderer unit tests
zig fmt build.zig src     # format before committing
```

The target is fixed to `x86_64-windows-gnu`. The repository has no
third-party dependencies.

## CI and release

- `.github/workflows/ci.yml`: on pushes to `master` and on pull requests, runs
  `zig fmt --check`, `zig build` and `zig build test` on `windows-latest`
  with Zig 0.17.1.
- `.github/workflows/release.yml`: triggered by pushing a tag of the form
  `v*`. The workflow first checks that the tag version (with the `v` prefix
  removed) matches `.version` in `build.zig.zon` exactly; on a mismatch it
  fails immediately without building or publishing. Only when they match does
  it run the tests, build with ReleaseSafe, and package
  `psd_preview.dll` as `psd-preview-v<version>-x86_64-windows.zip` for the
  matching GitHub Release.
- Release procedure: change `.version` in `build.zig.zon`, merge it into
  `master`, then create and push a tag with the same version. Version
  `0.1.0` corresponds to `git tag v0.1.0`.

## Registration and unregistration

Recommended registration (automatic mode, machine-wide first):

```powershell
regsvr32 /s /n /i:auto zig-out\bin\psd_preview.dll
regsvr32 /u /s /n /i:auto zig-out\bin\psd_preview.dll
```

- `DllInstall` parses the `/i:` argument: `user` writes
  `HKCU\Software\Classes`, `machine` writes `HKLM\Software\Classes`, and
  `auto` tries `HKLM` first and falls back to `HKCU`. With no argument the
  default is `user`.
- Note: the Explorer thumbnail cache extract host cannot see handlers that are
  registered only under HKCU, so thumbnails in Explorer require machine-wide
  registration (an elevated install). Direct calls still work with an HKCU
  registration, but Explorer thumbnails and the Preview pane will not
  appear.
- Calling `DllRegisterServer` / `DllUnregisterServer` directly (without
  `/i:`) uses `auto` mode.
- What gets registered: `InprocServer32` (`ThreadingModel=Apartment`) for
  CLSID `{7B9E4A10-3C82-4F51-9D2A-8E1C6B04F291}`, an `AppID`
  `{6D2B5079-2F0B-48DD-AB7F-97CEC514D30B}` that points at the shared
  Prevhost surrogate shipped with Windows (this extension never creates or
  deletes `HKCR\AppID` itself, so uninstalling it does not disturb other
  preview handlers), `ShellEx` entries for `.psd` / `.psb` and under
  `SystemFileAssociations` (thumbnail IID `{E357FCCD-A995-4576-B01F-234630154E96}`,
  preview IID `{8895B1C6-B41F-4C1C-A562-0D564250836F}`), and the
  `PreviewHandlers` entry. Registration and unregistration both notify the
  shell through `SHChangeNotify`.
- Initialization implements only `IInitializeWithStream`, not
  `IInitializeWithFile`. This is what keeps the host isolation intact.

## Supported formats

Decoding takes two paths, preferring the fast one:

1. Embedded preview: scans Image Resources for the `8BIM 0x040C` block and,
   when `format == 1`, extracts the JPEG slice and hands it to the system WIC
   decoder. When no JPEG block is present it falls back to the legacy `0x0409`
   block, whose uncompressed BGR rows are expanded to premultiplied BGRA.
2. Composite fallback: parses the Image Data section at the end of the file and
   converts it to premultiplied BGRA.

| Dimension | Support |
| :--- | :--- |
| Format | PSD (version 1), PSB (version 2) |
| Bit depth | 1 / 8 / 16 / 32-bit (32-bit is treated as linear values without sRGB gamma) |
| Color mode | 0 Bitmap, 1 Grayscale, 2 Indexed (768-byte palette), 3 RGB, 4 CMYK (inverted ink channels handled), 7 Multichannel (first channel as gray), 8 Duotone (gray ramp), 9 Lab (D50 to sRGB, 8/16-bit) |
| Compression | 0 Raw, 1 PackBits RLE (including the PSB 4-byte row length table), 2 ZIP, 3 ZIP with prediction (1/8/16/32-bit rows) |
| Embedded thumbnail | `0x040C` JPEG first, legacy `0x0409` uncompressed BGR (24/32-bit, padded stride) as fallback |
| Preview interaction | Checkerboard transparency background, wheel zoom anchored at the cursor (0.1x-16x), drag to pan, double-click to toggle fit/1:1 |
| Preview overlay | DPI-scaled info box in the top-left corner with pixel size, color mode, bit depth and current zoom |
| Thumbnail resampling | WIC `IWICBitmapScaler` with Fant interpolation on downscales (`wic.wantsFantScale`), nearest-neighbour fallback |

Safety limits: maximum `100000` px per side, a `256 MB` decode/working budget,
and thumbnail requests clamped to `1024` px. Documents that exceed a limit or
are malformed return `E_FAIL`, so the shell falls back to the default icon.

## Preview pane

Select a PSD/PSB file in File Explorer and enable its built-in **Preview pane**
with **Alt+P**. The image appears inside the pane on the right. This is separate
from the **Details pane** (Alt+Shift+P), which shows file properties.

The preview handler creates a `WS_CHILD` window inside the rectangle Explorer
provides; it does not open a standalone preview window. It paints with GDI:
a checkerboard shows transparency, and the composite is scaled with `HALFTONE`
stretching.

Window creation and resizing temporarily use the host window's DPI awareness
context, then restore the calling thread's context. This keeps the image inside
the pane when the isolated preview host and Explorer use different DPI contexts,
without changing either process's DPI awareness. The DPI APIs are resolved at
runtime so the DLL remains loadable on older Windows 10 versions.

| Input | Behaviour |
| :--- | :--- |
| Wheel | Zoom anchored at the cursor, clamped to 0.1x-16x |
| Drag with the left button | Pan the image |
| Double-click | Toggle between fit-to-window and 1:1 |

An info overlay in the top-left corner reports the pixel dimensions, color
mode, bit depth and the current zoom percentage. Its font height and margins
are scaled by the DPI reported for the paint surface (`LOGPIXELSX`), so the
text stays readable at 150% and 200% display scaling without touching the
process-wide DPI awareness of `dllhost.exe`.

The overlay text itself is produced by `render/overlay.zig` and is unit tested
independently of any window.

## Not supported (explicit boundaries)

- Duotone ink curves and multichannel spot inks: a duotone document renders
  the gray ramp of its single composite channel, and a multichannel document
  renders its first channel as gray. The curves in resource `0x0408` and the
  extra spot channels are not composited.
- Lab at 32-bit depth: returns `UnsupportedColorMode`, because the float
  normalization of the Lab axes is not documented and guessing would render
  wrong colors. 8-bit and 16-bit Lab decode normally.
- The legacy `0x0409` block is only honoured in its raw BGR form; the JPEG
  variant of that block is ignored because `0x040C` already carries it.
- ZIP composite data is expected as one zlib stream for the whole image, which
  is what Photoshop writes and what `psd-tools` reads. Files that split the
  composite into one stream per channel (some ImageMagick output) are rejected
  as `CorruptZip` rather than guessed at.
- True streaming parsing: the whole `IStream` is read into memory before
  parsing, and large files are bounded by the `256 MB` budget above. Seeking
  past the layer tree as described in the design document is not implemented.
- No standalone `preview_harness.exe` debug host; debugging relies on the real
  shell hosts.

## Differences from the design document

The reference document `zig_windows_psd_psb.md` suggests a Direct2D preview
with WIC Fant scaling. The current implementation intentionally keeps a smaller
GDI pipeline. The differences are:

- The preview pane draws with GDI `AlphaBlend` plus `HALFTONE` stretching: no
  GPU acceleration. Metrics such as the overlay font height and margins are
  scaled from the paint DC's `LOGPIXELSX`, so the HUD stays readable at 150%
  and 200% display scaling, but the process-wide DPI awareness context of
  `dllhost.exe` is deliberately left untouched.
- Thumbnail scaling asks the WIC `IWICBitmapScaler` for Fant interpolation on
  real downscales (`wic.wantsFantScale`), for embedded JPEGs as well as for
  in-memory composites and legacy thumbnails. The scaler is tried first and its
  failure is what selects the nearest-neighbour resampler in
  `render/thumbnail.zig`, so no separate availability probe is needed.

## Troubleshooting

- No preview appears: confirm that the DLL was registered from its current
  path; re-register after moving it. Deleting the thumbnail cache or
  restarting Explorer rules out stale cache entries.
- The DLL is busy when rebuilding: it is normal for `dllhost.exe` /
  `prevhost.exe` to hold the file. Close the preview pane and wait for the
  hosts to exit before rebuilding; do not kill `explorer.exe`.
- Some files fall back to the default icon: 32-bit Lab, color modes outside
  the supported list, files over the `256 MB` budget, or malformed compression
  streams.
- Leftover registry entries: unregister with the same DLL using `/u`. It
  removes only its own CLSID, ShellEx and PreviewHandlers entries and never
  touches the shared AppID.
