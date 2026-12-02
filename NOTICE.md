# Bypass notice

Bypass: play your consoles on a Mac through a capture card or Remote Play.
Copyright © 2026 bypassmac and Bypass contributors.

## License

Bypass is free software: you can redistribute it and/or modify it under the terms of the GNU Affero General
Public License version 3 as published by the Free Software Foundation (see [LICENSE](LICENSE)).

Bypass is distributed in the hope that it will be useful, but **WITHOUT ANY WARRANTY**; without even the
implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero General Public
License for more details.

The AGPL-3.0 applies to Bypass as a whole because it links chiaki-ng (AGPL-3.0-only with the OpenSSL linking
exception). The parts listed below keep their own licenses; their texts are in [licenses/](licenses) and the
full list is in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Source code

The Corresponding Source of every Bypass release is the Git tag of the same name in
https://github.com/bypassmac/bypass. Release builds also ship the license texts inside the app, in
`Bypass.app/Contents/Resources/Lizenzen/`.

## Code from other projects and modifications

- **chiaki-ng** (https://github.com/chiaki-ng/chiaki-ng), v1.10.1 (commit `f30da0a`), is linked **unmodified**
  as a static library for PlayStation Remote Play. `fernspiel/pr_shim.c` and `mikro_bruecke.h` are Bypass's own
  glue code around it.
- **PushFPS** (https://github.com/DosukaSOL/PushFPS), Copyright (C) 2026 DosukaSOL and the PushFPS
  contributors, a modified version of **Veyra** (https://github.com/Likely7/Veyra-NRVideo), Copyright (C)
  Likely7 and the Veyra contributors, licensed under GPL-3.0 (files written for PushFPS also under any later
  version). Bypass contains a modified port of the PushFPS macOS core (motion search, interpolation, HUD lock
  and the frame shader) to Swift and Metal. Modifications (GPL-3.0 section 5a): translated from C++/GLSL to
  Swift/Metal, restructured into Bypass's own render pipeline (`zwischenbild.swift`, `hochskalieren.swift`,
  `metalbild.swift`, `testbild.swift`), adapted to capture-card input on Apple silicon and changed further by the Bypass
  contributors since 2026. The complete, dated list of changes is the Git history of
  https://github.com/bypassmac/bypass. GPL-3.0 code may be combined with AGPL-3.0 code under section 13 of
  both licenses; the GPL-3.0 text is in [licenses/PushFPS-GPL-3.0.txt](licenses/PushFPS-GPL-3.0.txt).
  Upstream revision (best match, not recorded at the time of porting): PushFPS v4.4.5, commit `d1e4d16`
  (2026-11-23). The disocclusion fill and minimap exclusion follow Veyra shaders (`FlowFill`,
  `EffectExclusion`), so `zwischenbild.swift` is marked GPL-3.0-only. Details: [docs/PROVENANCE.md](docs/PROVENANCE.md).
- **AMD FidelityFX Super Resolution 1**, Copyright (c) 2021 Advanced Micro Devices, Inc. (MIT): Bypass's own
  implementation of the RCAS sharpening formula.
- **Greenlight** (Copyright (c) 2019 UnknownSKL (Jim Kroon)), **xal-node** (Copyright (c) 2023 UnknownSKL
  (Jim Kroon)) and **xbox-webapi-node** (Copyright (c) 2020 UnknownSKL), all MIT: the Xbox Remote Play protocol
  details that Bypass implements in Swift.
- **WebRTC** (Copyright (c) 2011, The WebRTC project authors, BSD-3-Clause) is bundled as a prebuilt,
  unmodified framework (M158) for Xbox Remote Play.

## Trademarks

PlayStation, PS5 and DualSense are trademarks or registered trademarks of Sony Interactive Entertainment Inc.
Xbox is a trademark of the Microsoft group of companies. All other trademarks are the property of their
respective owners.

Bypass is an independent project. It is not affiliated with, sponsored by or endorsed by Sony Interactive
Entertainment or Microsoft. The names are used only to describe which consoles Bypass works with.
