# UI rendering performance

## November 2026 fixes

- Each workspace now pauses its visual animations when hidden. The main view also pauses display-only updates under a modal or while the window is inactive. Audio, recording, and transport status polling continue.
- The aquarium uses one roughly 12 FPS timer instead of a display-refresh ticker plus a self-rescheduling image loop. It stops requesting images while hidden, invalidates obsolete asynchronous results, and caches its static landscape until its size changes. The actual 6 × 3 pixel effect is retained.
- Repaint boundaries separate the aquarium, input scope, meters, and workspaces from the static chrome.
- Studio input meters rebuild guitar lane cards instead of the entire Studio. Hidden transport updates retain state without rebuilding the view; completed recordings are still saved.
- Linux defaults to GPU-accelerated Skia. The installed Flutter engine's Impeller GLES renderer was significantly more expensive on the tested Intel GPU. This is a renderer choice, not software rendering or an audio-quality setting.

## Frames are the cost (2026-11-20)

Every Flutter frame recomposites the whole window, so the number of frames per second matters far more than what changed. Measured on the same laptop (Intel i915, release build, GPU Skia, 15 s per run, focused window, pedalboard visible):

- The aquarium's drawing and its pixel effect were cheap; repainting an unchanged frame 12×/s cost about three quarters of what the fish did.
- Identical meter readings no longer reach the UI (the engine repeats them while audio is idle), so an idle window produces no frames.
- While meters are live, a finished aquarium frame waits for the next meter frame instead of adding one of its own (about 10 fps instead of 12).

| Case | Before | After |
| --- | --- | --- |
| Audio idle, no fish | 18% CPU, 5.5% render | 2% CPU, 0.4% render |
| Audio idle, fish | 33% CPU, 11% render | 20% CPU, 7% render |
| Live meters (mock engine), no fish | 18% CPU, 5.9% render | 19% CPU, 5.7% render |
| Live meters (mock engine), fish | 38% CPU, 11.6% render | 21% CPU, 5.8% render |

CPU is percent of one core summed over threads (UI and raster). `AERO_NO_FISH=1` swaps the aquarium for a plain panel for comparisons.

## Measurements

Measured on this development laptop's Intel i915 GPU, Wayland, a 1280 × 720 logical window at 2× scale (2560 × 1440 physical pixels), with the idle pedalboard and aquarium visible. Tests used isolated control/catalog sockets and temporary state, with no audio engine attached.

| Build / renderer | Intel render-engine active time | Observation window |
| --- | ---: | --- |
| Existing release / Impeller | 55.0% | 20 seconds |
| Same existing release / Skia | 24.5% | 20 seconds |
| Updated UI / Impeller | 15–20% | Confirmed focused intervals in a 4-second run |
| Same updated UI / Skia | 7.3–7.6% | Confirmed focused 1-second intervals from two runs |
| Updated UI, inactive | Approximately 1–4% | Inactive intervals |

These are per-process DRM engine busy-time deltas, not clock-normalized GPU utilization or a whole-system monitor reading. The existing binary's exact source revision was not established. The updated runs log native focus state; intervals after focus loss are excluded from visible-window results. Treat the short focused samples as a useful local comparison, not a guarantee for every GPU, window size, or live session. The same-binary renderer comparisons isolate the backend choice.

## Renderer selection

The Linux runner accepts `AERO_UI_RENDERER`:

- `skia` (default): GPU-accelerated Skia.
- `impeller`: opt into Impeller for comparison on other GPUs.
- `auto`: leave the renderer at the Flutter SDK's default.

For example, launch normally with `./tools/dev.sh ui`, or compare with `AERO_UI_RENDERER=impeller ./tools/dev.sh ui`. The variable is inherited by the UI. Restart the UI to change renderers. Older Flutter engines without the renderer-selection API retain their SDK default.

## Repeat the measurement

Use a release build, keep the same window size and scale, and leave the window focused during a visible-animation comparison. Test inactive windows separately.

```sh
python3 tools/profile-ui-gpu.py --pid <pedal_ui_pid> --seconds 20 --output /tmp/aero-gpu.json
```

The sampler reads driver counters from `/proc/<pid>/fdinfo`, deduplicates shared DRM client descriptors, and requires no elevated GPU permissions when those counters are readable. Its output explains when counters are unavailable. Memory snapshots may include buffers shared with other clients and should not be summed across processes.

Regression coverage includes hidden/resumed aquarium image requests, background reuse and resizing, app lifecycle changes, covered-route meters, localized Studio meters, and recording completion while Studio is hidden.

References: [Flutter repaint boundaries](https://api.flutter.dev/flutter/widgets/RepaintBoundary-class.html), [Flutter performance guidance](https://docs.flutter.dev/perf/best-practices), [Linux DRM usage statistics](https://docs.kernel.org/gpu/drm-usage-stats.html).
