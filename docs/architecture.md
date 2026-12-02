# Architecture

`psd-preview` is one in-process COM DLL that Windows loads inside the surrogate
hosts `dllhost.exe` (thumbnails) and `prevhost.exe` (preview pane). It exposes a
single coclass through the shell extension interfaces and never runs inside
`explorer.exe`.

## Module map

| Path | Responsibility |
| :--- | :--- |
| `src/main.zig` | DLL entry points: `DllMain`, `DllGetClassObject`, `DllCanUnloadNow`, `DllRegisterServer`, `DllUnregisterServer`, `DllInstall`. Owns the class factory and the `/i:` argument parsing. |
| `src/config.zig` | Single source of truth for the CLSID, AppID, shell interface IIDs, handler names, supported extensions, safety limits and zoom range. GUIDs are parsed from the text constants so registry strings and COM constants cannot drift apart. |
| `src/registry.zig` | Writes and removes the `Software\Classes` entries, the `PreviewHandlers` value, and (un)registration for the machine and user hives, then notifies the shell with `SHChangeNotify`. Never creates or deletes the shared `HKCR\AppID` key. |
| `src/com/abi.zig` | Minimal COM/Win32 ABI declarations: `GUID`, `HRESULT`, `IUnknown`, `IStream`, `IInitializeWithStream`, `IThumbnailProvider`, `IPreviewHandler`, `BITMAPINFO`, and the GUID comparison helper. |
| `src/com/handler.zig` | The `Handler` object. One allocation backs three interface pointers (`initialize`, `thumbnail`, `preview`); `@fieldParentPtr` recovers the object from any of them. Owns stream lifetime, the parsed document, cached preview pixels and the child window. |
| `src/com/stream_reader.zig` | Rewinds the shell's `IStream` and copies it into memory in 64 KiB chunks, enforcing `max_decode_bytes`. |
| `src/com/state.zig` | Process-wide counters (`object_count`, `server_lock_count`) used by `DllCanUnloadNow`. |
| `src/psd/parser.zig` | Parses the PSD/PSB header, scans Image Resources for an embedded JPEG (`0x040C`) or the legacy uncompressed thumbnail (`0x0409`), skips the layer section, then decodes the composite Image Data into premultiplied BGRA. Handles raw, PackBits and both ZIP variants, and returns typed errors so callers can fail closed. |
| `src/psd/color.zig` | Sample conversion helpers: premultiplication, 8/16/32-bit sample reads, linear 32-bit alpha, CMYK to RGB, grayscale/duotone/multichannel fallbacks and the D50 Lab to sRGB transform. |
| `src/psd/packbits.zig` | PackBits RLE row decoder with explicit overrun and truncation errors. |
| `src/render/pixels.zig` | 32-bpp BGRA size and stride arithmetic with the decode budget checks. |
| `src/render/thumbnail.zig` | Aspect-preserving thumbnail size math, the nearest-neighbour resize into premultiplied BGRA, and the legacy BGR to BGRA expansion. |
| `src/render/wic.zig` | Hand-rolled WIC interfaces (`IWICImagingFactory`, `IWICBitmapDecoder`, `IWICFormatConverter`, `IWICBitmapScaler`), the embedded JPEG decode path, and the `wantsFantScale` decision that keeps non-downscales on the local resampler. |
| `src/render/overlay.zig` | Preview info overlay text: size, color mode, bit depth and zoom percentage, plus the DPI metric scaling. Pure functions, unit tested without a window. |
| `src/render/rendering.zig` | GDI preview window: class registration, the checkerboard back buffer, `AlphaBlend` draw, DPI-scaled overlay, wheel zoom, drag pan, double-click fit toggle, and `HBITMAP` creation for thumbnails. |
| `src/parser_test.zig` | Test root. Builds synthetic PSD/PSB byte streams and asserts parser and renderer behaviour, plus one small embedded JPEG literal so the WIC decode and Fant scaling path runs against real encoded data. |

## Data flow

### Thumbnail (`IThumbnailProvider`)

1. `IInitializeWithStream::Initialize` stores the shell stream (adds a
   reference) and drops any previous document.
2. `GetThumbnail(size)` calls `ensureDocument`: the stream is read fully into
   memory, then `parser.parse` produces either an embedded JPEG slice or
   decoded composite pixels.
3. `rendering.createThumbnail` computes the output size with
   `thumbnailSize`, then asks WIC for a Fant-interpolated downscale
   (`decodeJpegScaled` for the embedded JPEG, `scaleBgra` for in-memory
   composite or legacy pixels). If the scaler is unavailable it falls back to
   `resizedBgra`, and then copies the result into a 32-bpp top-down DIB
   section returned as `HBITMAP` with `WTS_ALPHATYPE.argb`.

### Preview (`IPreviewHandler`)

1. `SetWindow` stores the host window and rectangle; `SetRect` updates the
   rectangle. Both route through `rendering.updatePreviewWindow`.
2. `DoPreview` ensures the document exists, then creates (or resizes) a child
   window owned by the handler and invalidates it.
3. `WM_PAINT` renders into an off-screen DIB section: checkerboard, then the
   scaled image through `AlphaBlend` with `HALFTONE` stretching, then a single
   `BitBlt` to the window, then the info overlay drawn with a
   `LOGPIXELSX`-scaled `Segoe UI` font. The source pixels come from either the
   decoded composite or a lazily decoded embedded JPEG or legacy thumbnail,
   cached in `Handler.pixels`.
4. Mouse input is handled in the window procedure: wheel zoom keeps the point
   under the cursor fixed, left-drag pans, double-click toggles fit vs 1:1.
5. `Unload` destroys the child window and frees document, source buffer and
   cached pixels in dependency order.

## Lifetime and ownership

- `Handler.refs` is the single COM reference count. Each successful
  `QueryInterface` increments it, each `Release` decrements it, and the object
  frees itself at zero.
- `Handler.source_data` owns the bytes the parsed document borrows (the JPEG
  slice points into it), so `clearDocument` frees the document before the
  buffer.
- Decoding uses the allocator handed to `Handler.create` (currently
  `std.heap.page_allocator` from the class factory).
- `DllCanUnloadNow` returns `S_OK` only when the object count, server lock
  count and factory reference count are all zero.

## Failure policy

Every external input is treated as hostile:

- Dimensions, channel counts, depths and color modes are validated before
  allocation; unsupported values return typed errors and become `E_FAIL` at
  the COM boundary, so the shell shows its default icon.
- All size arithmetic uses `std.math.mul`/`std.math.add` and the limits in
  `config.zig` (`max_decode_bytes`, `max_working_bytes`,
  `max_image_dimension`, `max_thumbnail_dimension`).
- Short buffers and overrunning RLE runs are rejected rather than padded, so
  nothing reads past the end of a decoded plane.
