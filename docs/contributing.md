# Contributing

## Prerequisites

- Zig `0.17.1`. The version is pinned by `minimum_zig_version` in
  `build.zig.zon` and by both CI workflows.
- Windows x64. The build target is fixed to `x86_64-windows-gnu`; there is no
  support for other host platforms.

## Everyday commands

```powershell
zig fmt build.zig src          # format sources before committing
zig fmt --check build.zig src  # the gate CI runs
zig build                      # Debug build: zig-out\bin\psd_preview.dll
zig build test                 # parser, renderer and native preview window tests
zig build -Doptimize=ReleaseSafe
```

CI runs `zig fmt --check`, `zig build` and `zig build test` on every push to
`master` and on every pull request. All three must pass locally before you
open a pull request.

## Testing approach

`src/parser_test.zig` is the test root. Tests build PSD/PSB byte streams in
memory (header, color mode data, image resources, layer section, image data)
and assert on the parsed `Document`:

- a raw RGB composite becomes premultiplied BGRA in the expected byte order;
- an embedded `8BIM 0x040C` JPEG resource is selected before composite decode;
- PSB PackBits rows decode through the 4-byte row length table;
- CMYK, grayscale with alpha and 32-bit linear alpha follow PSD conventions;
- every unsupported or malformed input returns its typed error instead of
  panicking or reading out of bounds.

The preview window regression test initializes the COM handler with an in-memory
PSD and uses hidden native host windows. It checks the child style, actual parent,
root ancestor, absence of a top-level owner, host-relative bounds, resizing,
reparenting and cleanup through the `IPreviewHandler` entry points. Host windows
and handler calls use different DPI contexts to check both pane geometry and
restoration of the calling thread's context.

Add a new test next to the existing ones when you add behaviour. Prefer a
synthetic fixture built in memory over committing binary files; when a real
`.psd` is the only way to reproduce a bug, describe the file in the commit
message instead of adding it to the repository.

The one exception is a tiny JPEG, kept as an escaped string literal inside
`src/parser_test.zig`, because the Windows Imaging Component path cannot be
exercised without real encoded image data. Those tests link `ole32`,
`shlwapi` and `windowscodecs` through the test module in `build.zig`, call
`CoInitializeEx` themselves, and skip on a non-Windows host. They decode the
fixture, assert the BGRA bytes, and assert that `decodeJpegScaled` reports
`scaled == true`, so a wrong vtable slot or a wrong pixel format GUID in
`src/render/wic.zig` fails the suite instead of silently degrading thumbnails.
When you touch those COM interface declarations, check them against
`wincodec.h`: the slot order is the C vtable order, which is not always the
same as the order the header declares the methods in.

## Code conventions

- Comments and identifiers are English, and files stay ASCII.
- Fail closed: return a typed error for malformed input rather than clamping
  silently. Never read past a validated bound.
- Route every size computation through the helpers in `src/render/pixels.zig`
  or `std.math.mul`/`std.math.add` so overflow is explicit.
- Keep `src/config.zig` as the only place for identities (GUIDs, names,
  extensions) and limits. Registration strings and COM constants are derived
  from the same text constants on purpose.
- The handler must stay loadable by `dllhost.exe`/`prevhost.exe`: only
  `IInitializeWithStream` is implemented, `ThreadingModel` is `Apartment`, and
  no code may depend on running inside `explorer.exe`.
- No third-party dependencies. Only the Zig standard library and documented
  system libraries linked in `build.zig` (`ole32`, `advapi32`, `user32`,
  `gdi32`, `msimg32`, `shell32`, `shlwapi`, `windowscodecs`). The test module
  links the smaller subset it needs (`ole32`, `shlwapi`, `windowscodecs`,
  `user32`, `gdi32`, `msimg32`).

## Commit messages

The history follows Conventional Commits with a scope, for example:

```
feat(parser): decode ZIP-predicted image data
fix(com): compare GUID values, not pointers
docs(readme): add project icon
chore(release): bump version to 0.2.0
```

## Release workflow

1. Change `.version` in `build.zig.zon` and merge that to `master`.
2. Create and push a tag with the same version, for example
   `git tag -a v0.2.0 -m "psd-preview v0.2.0"` followed by
   `git push origin v0.2.0`.
3. `.github/workflows/release.yml` verifies the tag against `build.zig.zon`,
   runs the tests, builds with `ReleaseSafe`, and attaches
   `psd-preview-v<version>-x86_64-windows.zip` to the GitHub Release.

If the tag and the manifest version differ, the workflow fails before building,
so no mismatched artifact is ever published.

## Manual verification on Windows

Automated tests cannot cover the COM host integration, so check the following
by hand after a change that touches registration or rendering:

```powershell
# elevated shell, machine-wide registration
regsvr32 /s /n /i:auto zig-out\bin\psd_preview.dll
# user-only registration, no elevation required (no Explorer thumbnails)
regsvr32 /s /n /i:user zig-out\bin\psd_preview.dll
regsvr32 /u /s /n /i:auto zig-out\bin\psd_preview.dll
```

Then confirm thumbnails in Explorer and images inside its built-in Preview pane
(Alt+P), with no separate preview window. The Details pane (Alt+Shift+P) is a
different pane and does not host `IPreviewHandler`.
For a rendering change, also check:

- A transparent RGB document shows the checkerboard through the alpha channel.
- Large thumbnails are downscaled smoothly (Fant) rather than blocky, and the
  fallback path still produces a usable bitmap when the scaler is unavailable.
- The preview overlay reports the file's pixel size, color mode, bit depth and
  zoom, and stays readable at 100%, 150% and 200% display scaling.
- Wheel zoom, drag pan and double-click fit still behave after a resize.

If the DLL is locked during a rebuild, close the preview pane and wait for
`dllhost.exe`/`prevhost.exe` to exit; do not terminate `explorer.exe`.
