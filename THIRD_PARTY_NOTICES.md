# Third-party notices

Bypass as a whole is licensed under the GNU Affero General Public License v3.0 (see [LICENSE](LICENSE) and
[NOTICE.md](NOTICE.md)). It links, bundles or is derived from the components below. Every license text is in
the [licenses/](licenses) folder; the same folder ships inside the app at `Bypass.app/Contents/Resources/Lizenzen/`.

Versions are the ones the current release is built against. If you build Bypass yourself, the versions of the
Homebrew libraries are whatever your Homebrew installs; check that their licenses have not changed.

## Linked into the Bypass binary (static libraries)

| Component | Version | License | License file | Upstream | Used for |
|---|---|---|---|---|---|
| chiaki-ng (libchiaki) | v1.10.1 (commit `f30da0a`), unmodified | AGPL-3.0-only with the OpenSSL linking exception | [chiaki-ng-AGPL-3.0-only-OpenSSL.txt](licenses/chiaki-ng-AGPL-3.0-only-OpenSSL.txt) | https://github.com/chiaki-ng/chiaki-ng | PlayStation Remote Play protocol: registration, session, video/audio, DualSense input and feedback |
| curl (libcurl) | 8.11.1-DEV, as pinned by chiaki-ng v1.10.1 | curl license (MIT-style); `lib/inet_pton.c`, `lib/inet_ntop.c` ISC; `lib/krb5.c` BSD-3-Clause | [curl.txt](licenses/curl.txt), [curl-ISC.txt](licenses/curl-ISC.txt), [curl-BSD-3-Clause.txt](licenses/curl-BSD-3-Clause.txt) | https://github.com/curl/curl | HTTPS requests made by libchiaki (PSN remote-connection setup in `remote/holepunch.c`, `aia.c`) |
| Jerasure | 2.0, as pinned by chiaki-ng v1.10.1 | BSD-3-Clause | [jerasure.txt](licenses/jerasure.txt) | https://github.com/streetpea/jerasure (fork of Jerasure by James S. Plank) | Reed-Solomon forward error correction of the Remote Play video stream |
| GF-Complete | Revision 1.03, as pinned by chiaki-ng v1.10.1 | BSD-3-Clause | [gf-complete.txt](licenses/gf-complete.txt) | https://github.com/streetpea/gf-complete | Galois-field arithmetic for Jerasure |
| nanopb | 0.4.9.2, as pinned by chiaki-ng v1.10.1 | zlib license | [nanopb.txt](licenses/nanopb.txt) | https://github.com/nanopb/nanopb | Protocol Buffers messages of the Remote Play protocol |
| Opus (libopus) | 1.6.1 (Homebrew) | BSD-3-Clause (with patent notices in the license file) | [opus.txt](licenses/opus.txt) | https://opus-codec.org/ | Decoding console audio and encoding the microphone in Remote Play |
| json-c | 0.19 (Homebrew) | MIT | [json-c.txt](licenses/json-c.txt) | https://github.com/json-c/json-c | JSON parsing in libchiaki's PSN remote-connection code |
| miniupnpc | 2.3.5 (Homebrew) | BSD-3-Clause | [miniupnpc.txt](licenses/miniupnpc.txt) | https://github.com/miniupnp/miniupnp | UPnP port mapping in libchiaki's PSN remote-connection code |
| libevent (libevent, libevent_pthreads) | 2.1.13 (Homebrew `2.1.13_1`) | BSD-3-Clause, plus the notices listed in its license file | [libevent.txt](licenses/libevent.txt) | https://libevent.org/ | Event loop of libchiaki's PSN remote-connection code |
| OpenSSL (libssl, libcrypto) | 3.5.9 (Homebrew `openssl@3`) | Apache-2.0 | [openssl.txt](licenses/openssl.txt) | https://www.openssl.org/ | Cryptography of the Remote Play session (via libchiaki) |

`libpr.a` is built from `fernspiel/pr_shim.c`, which is part of Bypass (AGPL-3.0). The system libraries
`libc++`, `libz` and `libresolv` and Apple's frameworks come with macOS and are not redistributed.

## Bundled framework

| Component | Version | License | License file | Upstream | Used for |
|---|---|---|---|---|---|
| WebRTC (Google, prebuilt `WebRTC.framework`) | M158 (stasel/WebRTC release `158.0.0`, `WebRTC-M158.xcframework.zip`, SHA-256 `dd26ba28fb9c8dbc82f4be3085e8d112a4e2a4e654e1786a9977a748c24c4912`; WebRTC `branch-heads/8127`, commit `fb1c41a93d92d4188f068f437d80ef2c4b50c3a9`); only the macOS arm64 slice is shipped | BSD-3-Clause, plus the components below | [WebRTC.txt](licenses/WebRTC.txt) and [WebRTC-third-party/](licenses/WebRTC-third-party) | https://webrtc.googlesource.com/src, binaries from https://github.com/stasel/WebRTC | Xbox Remote Play: peer connection, ICE, DTLS/SRTP, H.264 video and audio |

### Code compiled into WebRTC.framework

The framework is a static build of the WebRTC M158 tree (stasel/WebRTC `scripts/build.sh`, GN args
`rtc_libvpx_build_vp9=true rtc_system_openh264=true rtc_use_h265=true rtc_include_tests=false`). The list below
follows the `DEPS` file of that commit, the `README.chromium` files of the pinned Chromium `third_party`
revision (`c6f3635342`) and of WebRTC's in-tree `third_party` folders, and source paths found in the shipped
binary. Revisions are the ones pinned by WebRTC M158. Every text was taken verbatim from the upstream source at
that revision (Rust: current `rust-lang/rust` license files, which are unchanged across versions).

| Component | Revision | License | License file | Upstream |
|---|---|---|---|---|
| WebRTC patent grant | — | Google additional IP rights grant (patents) | [WebRTC-PATENTS.txt](licenses/WebRTC-third-party/WebRTC-PATENTS.txt) | https://webrtc.googlesource.com/src (`PATENTS`) |
| BoringSSL | `af41e135bc` | Apache-2.0; older parts OpenSSL/SSLeay-derived, ISC and others as listed in the file | [BoringSSL-LICENSE.txt](licenses/WebRTC-third-party/BoringSSL-LICENSE.txt) | https://boringssl.googlesource.com/boringssl |
| libsrtp | `cd5d177bf1` | BSD-3-Clause | [libsrtp-LICENSE.txt](licenses/WebRTC-third-party/libsrtp-LICENSE.txt) | https://chromium.googlesource.com/chromium/deps/libsrtp |
| libvpx (VP8/VP9) | `37f48364a7` | BSD-3-Clause + WebM patent grant | [libvpx-LICENSE.txt](licenses/WebRTC-third-party/libvpx-LICENSE.txt), [libvpx-PATENTS.txt](licenses/WebRTC-third-party/libvpx-PATENTS.txt) | https://chromium.googlesource.com/webm/libvpx |
| libaom (AV1 encoder) | `5d7dc4b2b9` | BSD-2-Clause + Alliance for Open Media Patent License 1.0 | [libaom-LICENSE.txt](licenses/WebRTC-third-party/libaom-LICENSE.txt), [libaom-PATENTS.txt](licenses/WebRTC-third-party/libaom-PATENTS.txt) | https://aomedia.googlesource.com/aom |
| dav1d (AV1 decoder) | `99f3354ed0` | BSD-2-Clause | [dav1d-COPYING.txt](licenses/WebRTC-third-party/dav1d-COPYING.txt) | https://code.videolan.org/videolan/dav1d |
| libyuv | `1e2e3a3599` | BSD-3-Clause + patent grant | [libyuv-LICENSE.txt](licenses/WebRTC-third-party/libyuv-LICENSE.txt), [libyuv-PATENTS.txt](licenses/WebRTC-third-party/libyuv-PATENTS.txt) | https://chromium.googlesource.com/libyuv/libyuv |
| Opus (built into WebRTC) | `55513e81d8` | BSD-3-Clause with Opus patent notices | [opus-COPYING.txt](licenses/WebRTC-third-party/opus-COPYING.txt) | https://opus-codec.org/ |
| Abseil | `f55358c60f` | Apache-2.0 | [Abseil-LICENSE.txt](licenses/WebRTC-third-party/Abseil-LICENSE.txt) | https://github.com/abseil/abseil-cpp |
| Protocol Buffers (lite runtime) | 36.0 | BSD-3-Clause | [protobuf-LICENSE.txt](licenses/WebRTC-third-party/protobuf-LICENSE.txt) | https://github.com/protocolbuffers/protobuf |
| CRC32C (used by dcSCTP) | `2bbb3be42e` | BSD-3-Clause | [crc32c-LICENSE.txt](licenses/WebRTC-third-party/crc32c-LICENSE.txt) | https://github.com/google/crc32c |
| PFFFT | `483453d8f7` | BSD-like (FFTPACK) license | [pffft-LICENSE.txt](licenses/WebRTC-third-party/pffft-LICENSE.txt) | https://bitbucket.org/jpommier/pffft |
| RNNoise (tables used by the RNN VAD) | `91ef401f4c` | BSD-3-Clause | [rnnoise-COPYING.txt](licenses/WebRTC-third-party/rnnoise-COPYING.txt) | https://gitlab.xiph.org/xiph/rnnoise |
| Ooura FFT (`common_audio/third_party/ooura`) | in-tree | Takuya Ooura license | [ooura-fft-LICENSE.txt](licenses/WebRTC-third-party/ooura-fft-LICENSE.txt) | WebRTC source tree |
| spl_sqrt_floor (`common_audio/third_party/spl_sqrt_floor`) | in-tree | Wilco Dijkstra permissive license | [spl_sqrt_floor-LICENSE.txt](licenses/WebRTC-third-party/spl_sqrt_floor-LICENSE.txt) | WebRTC source tree |
| fft (`modules/third_party/fft`) | in-tree | Mark Olesen permissive license | [fft-LICENSE.txt](licenses/WebRTC-third-party/fft-LICENSE.txt) | WebRTC source tree |
| G.711 (`modules/third_party/g711`) | in-tree | Public domain (SpanDSP) | [g711-LICENSE.txt](licenses/WebRTC-third-party/g711-LICENSE.txt) | WebRTC source tree |
| G.722 (`modules/third_party/g722`) | in-tree | Public domain (SpanDSP) | [g722-LICENSE.txt](licenses/WebRTC-third-party/g722-LICENSE.txt) | WebRTC source tree |
| libc++ / libc++abi (Chromium's bundled C++ runtime) | `97b436da4c` / `440f888525` | Apache-2.0 WITH LLVM-exception (legacy parts NCSA, MIT) | [libcxx-LICENSE.txt](licenses/WebRTC-third-party/libcxx-LICENSE.txt), [libcxxabi-LICENSE.txt](licenses/WebRTC-third-party/libcxxabi-LICENSE.txt) | https://github.com/llvm/llvm-project |
| Rust standard library (for WebRTC's Rust parts) | Chromium's Rust toolchain at M158 | MIT OR Apache-2.0 | [rust-std-LICENSE-MIT.txt](licenses/WebRTC-third-party/rust-std-LICENSE-MIT.txt), [rust-std-LICENSE-APACHE.txt](licenses/WebRTC-third-party/rust-std-LICENSE-APACHE.txt) | https://github.com/rust-lang/rust |
| JsonCpp | `3347a4b86b` | Public domain / MIT | [jsoncpp-LICENSE.txt](licenses/WebRTC-third-party/jsoncpp-LICENSE.txt) | https://github.com/open-source-parsers/jsoncpp |

Not part of the shipped framework: OpenH264 (`rtc_system_openh264=true`, so it is not compiled in) and FFmpeg
(H.264/H.265 go through Apple VideoToolbox); no OpenH264 or FFmpeg code or strings are in the binary. usrsctp is
no longer used by WebRTC M158 (SCTP is WebRTC's own dcSCTP, covered by WebRTC's BSD license). JsonCpp is a
dependency of the WebRTC tree; no JsonCpp code was found in the shipped binary, its license is included to be safe.
Build-only tools (Clang, GN, Ninja, NASM, depot_tools) and test-only dependencies are not redistributed.

## Code derived from other projects

| Origin | License | License file | Upstream | What Bypass takes from it |
|---|---|---|---|---|
| PushFPS (DosukaSOL and the PushFPS contributors), a modified version of Veyra (Likely7 and the Veyra contributors) | GPL-3.0 (files written for PushFPS: GPL-3.0-or-later) | [PushFPS-GPL-3.0.txt](licenses/PushFPS-GPL-3.0.txt) | https://github.com/DosukaSOL/PushFPS, https://github.com/Likely7/Veyra-NRVideo | Swift/Metal port of the PushFPS macOS core (`portable/core`: `Motion.cpp`, `Interpolate.cpp`, `HudLock.h`, `Image.h`; `portable/app/shaders/frame.frag`) in `zwischenbild.swift` (GPL-3.0-only, because its disocclusion fill and minimap exclusion follow Veyra's `FlowFill.hlsl` / `EffectExclusion.hlsl`) and `hochskalieren.swift`; duplicate-frame detection after `Dedup.h` and frame pacing repair in `metalbild.swift`; the test pattern after `portable/app/src/TestPattern.cpp` in `testbild.swift`; the audio delay idea in `tonweg.swift`. Upstream revision: best match PushFPS v4.4.5, commit `d1e4d16` (2026-11-23). See [docs/PROVENANCE.md](docs/PROVENANCE.md). |
| AMD FidelityFX Super Resolution 1 (RCAS) | MIT | [AMD-FidelityFX-FSR1-MIT.txt](licenses/AMD-FidelityFX-FSR1-MIT.txt) | https://github.com/GPUOpen-Effects/FidelityFX-FSR | Bypass's own short implementation of the RCAS sharpening formula (`ffx_fsr1.h`, `FsrRcasF`) in `hochskalieren.swift` |
| AMD FidelityFX SDK 1.1 (FSR3 frame interpolation / optical flow) | MIT | — | https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK | Ideas only for `zwischenbild2.swift`; no code copied |
| Greenlight (unknownskl) | MIT | [Greenlight-MIT.txt](licenses/Greenlight-MIT.txt) | https://github.com/unknownskl/greenlight | Xbox Remote Play (xHome) protocol: endpoint paths, JSON fields and message strings documented in `fernspiel/xbox_protokoll.md` and implemented in `xbox.swift` (branch `main-v2`, commit `ea0f9ec3fb`) |
| xal-node (unknownskl) | MIT | [xal-node-MIT.txt](licenses/xal-node-MIT.txt) | https://github.com/unknownskl/xal-node | Microsoft/Xbox Live sign-in flow and public client identifiers (commit `e8f1557e97`) |
| xbox-webapi-node (unknownskl) | MIT | [xbox-webapi-node-MIT.txt](licenses/xbox-webapi-node-MIT.txt) | https://github.com/unknownskl/xbox-webapi-node | Console list request details (branch `release/2.0.0`, commit `6ce18b630b`) |
| xbox-xcloud-player (unknownskl) | not verified (no LICENSE visible on GitHub) | — | https://github.com/unknownskl/xbox-xcloud-player | Read as a protocol reference (tag `0.2.11`, `34775ed5c4`; `main`, `a6511a6457`); no code copied |
| xstreaming-player / XStreaming (Geocld) | xstreaming-player: no license visible on GitHub; XStreaming: AGPL-3.0 | — | https://github.com/Geocld/xstreaming-player, https://github.com/Geocld/XStreaming | Connection order (candidates, codec order, channels) rebuilt after its behaviour; no code copied |
| chiaki-ng headers | AGPL-3.0-only with OpenSSL exception | [chiaki-ng-AGPL-3.0-only-OpenSSL.txt](licenses/chiaki-ng-AGPL-3.0-only-OpenSSL.txt) | https://github.com/chiaki-ng/chiaki-ng | `mikro_bruecke.h` re-declares libchiaki function prototypes |

The public client identifiers used for PlayStation Network and Microsoft sign-in are the same publicly known
values used by chiaki-ng and Greenlight/xal-node. They identify the client app, not a user.

## Fonts and system frameworks

Bypass uses Apple system fonts and frameworks (AppKit, Metal, MetalFX, AVFoundation, VideoToolbox, CoreAudio,
GameController and others) through macOS. They are not redistributed.
