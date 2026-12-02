# Provenance of code derived from PushFPS and Veyra

Bypass is licensed under the AGPL-3.0. Some of its frame-generation code was ported from
[PushFPS](https://github.com/DosukaSOL/PushFPS), which is licensed under the GPL-3.0. PushFPS is itself a
modified version of [Veyra](https://github.com/Likely7/Veyra-NRVideo). This page lists what was taken, from
where, and under which license.

GPL-3.0 section 13 allows GPL-3.0 code to be combined with AGPL-3.0 code into one program. The ported files
stay under the GPL-3.0, and the program as a whole is conveyed under the AGPL-3.0. The GPL-3.0 text ships in
`licenses/` and in the app bundle.

## Upstream

| | |
|---|---|
| Project | PushFPS, https://github.com/DosukaSOL/PushFPS |
| Copyright | © 2026 DosukaSOL and the PushFPS contributors |
| Parts used | The platform-independent Linux/macOS core (`portable/core`, added in `efe2c57`, 2026-11-16) and the portable app's shader and test pattern (`portable/app`) |
| License of those parts | Each file is marked `SPDX-License-Identifier: GPL-3.0-or-later` and "Part of PushFPS, a modified version of Veyra". PushFPS's NOTICE.md says the files written for PushFPS are available under GPL-3.0 or any later version. |
| Veyra | © Likely7 and the Veyra contributors, GPL-3.0 (Veyra gives no "or later" option). PushFPS forked it on 2026-11-12. |
| Upstream revision | The exact commit was not recorded when the code was ported. **Best match:** PushFPS **v4.4.5**, commit `d1e4d16046b25e39e51d9a7708fab1f31f9eda90` (released 2026-11-23). That is the PushFPS release we were using then, and our code calls the HUD features "PushFPS 4.4". The port was done between 2026-11-23 and 2026-11-24: the first local copy of the ported code dates from 2026-11-24. If in doubt, read the source as "ported Nov 2026 from PushFPS main, around commits `201e462` (2026-11-23, Crosshair Hold) to `e21b7e1` (2026-11-24)". |

## Files in Bypass

| Bypass file | Upstream source | How it was used | SPDX in Bypass |
|---|---|---|---|
| `zwischenbild.swift` | `portable/core/src/Motion.cpp`, `portable/core/src/Interpolate.cpp`, `portable/core/include/veyra/portable/HudLock.h`, `Image.h` (pyramid halving), `portable/app/shaders/frame.frag` | Ported to Metal compute kernels and Swift, then heavily changed (see the file header for the list) | `GPL-3.0-only` |
| `zwischenbild.swift` (`luecke` kernel, minimap region) | `shaders/FlowFill.hlsl`, `shaders/EffectExclusion.hlsl` in PushFPS. Both files have no PushFPS copyright line and also exist in Veyra, so they are Veyra code. | Same approach, newly written in Metal. Only the compiled `.dxil` files were available locally. To be safe, they are treated as derived from Veyra's GPL-3.0 code. | covered by `GPL-3.0-only` above |
| `metalbild.swift` `istDoppelt` | `portable/core/include/veyra/portable/Dedup.h` | Ported (quarter-size luma, per-area change test) | `GPL-3.0-or-later` |
| `metalbild.swift` frame-pacing repair | PushFPS "Frame Pacing Repair" (`PushPacingRepair`, written for PushFPS) | Same idea, own implementation (median of recent intervals) | `GPL-3.0-or-later` (same file) |
| `testbild.swift` | `portable/app/src/TestPattern.cpp` | Same cadence logic (content repeated at signal rate, uneven 3/1 pacing). The scene is our own (landscape instead of city), and the output is YUY2. | `GPL-3.0-or-later` |
| `hochskalieren.swift` | No specific upstream file identified. It was labelled "parts ported from PushFPS" when written. The RCAS sharpening is our own short version of AMD FidelityFX FSR 1 `FsrRcasF` (MIT). | Kept as GPL-3.0-or-later to be safe | `GPL-3.0-or-later` |
| `tonweg.swift` (audio delay), `main.swift` (test picture flag) | PushFPS "Audio trim" and "Test picture" features | Feature ideas only, no code | none needed |

## Why `zwischenbild.swift` is GPL-3.0-only

The PushFPS portable files themselves allow "or later". Since the FlowFill and EffectExclusion ideas come
from shaders written by Veyra's authors, who license only the GPL-3.0, the file is marked with the stricter
`GPL-3.0-only`. Marking it this way is always allowed for code that is "or later".

## Modifications (GPL-3.0 section 5a)

The Bypass contributors changed all files above in November and December 2026: ported from C++/GLSL to
Swift and Metal, plus the many motion-estimation and HUD-protection changes listed at the top of
`zwischenbild.swift`. The complete list is the Git history of this repository.

## Open points

- The exact upstream commit is a best match, not verified line by line. To confirm it, diff `Motion.cpp`
  and `Interpolate.cpp` at `d1e4d16` against the ported kernels.
