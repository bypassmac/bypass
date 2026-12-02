<div align="center">

<img src="docs/images/hero.svg" width="100%" alt="Bypass – play PlayStation and Xbox on your Mac">

[![Latest release](https://img.shields.io/github/v/release/bypassmac/bypass?label=latest%20release&color=000)](https://github.com/bypassmac/bypass/releases/latest)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-000)](LICENSE)
[![macOS Apple Silicon](https://img.shields.io/badge/macOS-Apple%20Silicon-000?logo=apple)](#what-you-need)

[![YouTube](https://img.shields.io/badge/YouTube-@bypassmac-000?logo=youtube&logoColor=white)](https://www.youtube.com/@bypassmac)
[![Instagram](https://img.shields.io/badge/Instagram-@bypassmac-000?logo=instagram&logoColor=white)](https://www.instagram.com/bypassmac/)
[![TikTok](https://img.shields.io/badge/TikTok-@bypassformac-000?logo=tiktok&logoColor=white)](https://www.tiktok.com/@bypassformac)
[![X](https://img.shields.io/badge/X-@rosterbtw-000?logo=x&logoColor=white)](https://x.com/rosterbtw)

</div>

Bypass shows your console on your Mac, with as little delay as possible. Plug in a USB capture card, or skip
the card and use Remote Play for PS5, PS4 and Xbox. Bypass adds frame generation, upscaling, picture styles,
an equalizer and recording on top, all built on Metal for Apple Silicon.

---

## Why Bypass

**Lowest latency with the Direct path.** Bypass can read your capture card over USB itself and skip the
macOS camera stack. No buffer, late frames are dropped, and the picture goes to Metal without a copy.

**4K HDR in 10-bit.** On the Direct path Bypass reads true 10-bit HDR (P010, PQ / BT.2020). When a game
only sends SDR, Bypass switches to 8-bit at full frame rate, and back to 10-bit when HDR returns.

**Frame generation.** Turn a 30 or 60 fps game into 60 or 120 fps on your screen. Choose Apple's
**Low latency** interpolation or Bypass's own **Built-in** method, which works in 4K HDR.

**Remote Play without a capture card.** Play your PS5, PS4 or Xbox over your network. Sign in, pair once,
and play with your controller.

**Recording and clips.** Screenshots, HEVC recordings in 10-bit HDR, and a buffer that keeps the last
30 seconds. Works with the capture card and with Remote Play.

**Made for Mac.** Native Swift and Metal, MetalFX upscaling, ProMotion support, Game Mode, full controller
navigation, and a setup page that looks at your Mac and suggests the right settings.

---

## Features

| Feature | What it does |
| --- | --- |
| **Source choice** | The start screen asks "What are you playing on?": **Capture Card**, **PlayStation** or **Xbox**. Switch anytime with `Q`. "Recently played" brings you back fast. |
| **Setup** | A guided first start in five chapters: **Welcome**, **Capture card**, **Remote Play**, **Recordings**, **Controls**. Open it again with **Run Setup Again…**, or **Skip setup**. |
| **Direct path** | "Fastest path, bypassing macOS": reads UVC capture cards over USB itself. All formats (YUY2, NV12, P010, MJPEG), 10-bit, up to 4K120 where the card supports it. |
| **macOS path** | The most compatible path, through macOS (AVCapture, 8-bit). Works with any UVC capture card. |
| **Card modes** | **Resolution**, **Frame rate** (up to 240 Hz) and **Format** are read from the card itself. **Test card** and **Restart card** help when something is wrong. |
| **HDR** | 10-bit HDR (PQ / BT.2020) on the Direct path, with **HDR brightness**: **Natural**, **Bright** or **Brighter**. Automatic switch between "Game in HDR – 10-bit" and "Game in SDR – 8-bit". |
| **Console tips** | Pick your console (PS5, PS4, Xbox, Switch, PC) and get a "No picture?" tip about HDCP for it. |
| **Card recovery** | **Restart Capture Card** (`⇧⌘R`), an automatic restart when the card hangs, and a reconnect after you unplug it ("Capture card reconnected"). |
| **Card audio over USB** | On the Direct path the sound of the card comes straight over USB at 48 kHz. |
| **Picture style** | **Natural**, **Vivid**, **Bright** and **Dark** (for a dark room). |
| **Fine-tuning** | **Brightness**, **Contrast**, **Saturation**, **Gamma** and **Sharpness**. |
| **Picture size** | **Fit**, **Fill** or **Stretch**. |
| **Upscaling** | **Off**, **MetalFX** or **MetalFX + Sharpen** (RCAS sharpening after AMD FSR 1). **Target**: **Auto** (window size), 1440p, 4K, 5K, 6K or 8K. |
| **Smooth gradients** | Removes banding in skies and dark scenes. |
| **Rendering** | **macOS** (most compatible), **Metal Direct** (fastest), **Metal VRR** (ProMotion) or **Automatic**. |
| **Color rendering** | **Color space** (sRGB / Rec.709, Display P3, Adobe RGB; BT.2020 in HDR), **Tone curve** (Gamma 2.2, Gamma 2.4, Rec.709 legacy) and **Color range** (Automatic, Limited 16–235, Full 0–255). |
| **Color** | **White balance** (**Temperature**, **Tint**, **Vibrance**) and **Color wheels** for **Shadows**, **Midtones**, **Highlights** and **Global**. |
| **Before / after** | Press `V` to compare, or hold `O` to see the original picture. |
| **Frame gen** | Doubles the frame rate with an automatic target (for example 30 → 60 or 60 → 120). **Game runs at**: **Auto**, 30, 40 or 60. |
| **Method: Low latency** | Apple's low-latency frame interpolation, 1080p SDR, with **Processing size** (1080p / 720p) and optional **Super resolution**. Needs macOS 26. |
| **Method: Built-in** | Metal motion estimation for 4K HDR. |
| **Frame gen fine-tuning** | **Quality** (Fast / Balanced), **Artifact style** (Precise / Wavy), **Smear guard** (Normal / Strong / Max), **Detail** (Auto / Soft / Sharp), **HUD guard** and **Minimap** (Smooth / Blend / Real). |
| **Frame pacing** | Repairs uneven frame pacing, finds doubled frames (30 fps inside a 60 Hz signal) and detects scene cuts. |
| **Lowest latency** | One click sets everything for the lowest delay. Press it again to restore your settings. |
| **On-screen stats** | **Off**, **Dot** or **Full**, in the **Left** or **Right** corner. Shows card-to-screen latency, fps and, for Remote Play, ping, jitter, loss and bitrate. Toggle with `I`. |
| **Sound devices** | Choose **Input** and **Output**. **Volume** up to 200 % (up to 400 % with `+`), plus a **Level** meter. |
| **Equalizer** | 10 bands (31 Hz – 16 kHz) with a live spectrum and presets: **Flat**, **Footsteps / FPS**, **Bass boost**, **Voice / Dialog**, **Night mode**, **Headphones**, **Custom**. |
| **Playback** | **Buffer** (Fast / Normal / Safe), **Output at 48 kHz** and **Audio delay** (0–100 ms) to keep the sound in sync with frame generation. |
| **Screenshots** | PNG files, also copied to the clipboard. Saved to `~/Pictures/Bypass`. Press `P`. |
| **Recordings** | HEVC with hardware encoding, 10-bit PQ / BT.2020 in HDR, with game sound. Saved to `~/Movies/Bypass`. Press `R`. Both folders can be changed in Setup. |
| **Keep last 30 s** | A clip buffer that saves the last 30 seconds when you press `⇧R`. |
| **PlayStation Remote Play** | PS5 (HEVC) and PS4 (H.264) through chiaki-ng. **Sign in to PSN**, find consoles at home, **Pair…** with a PIN, **Route**: Auto, Home or Internet. |
| **PlayStation options** | **Resolution** 720p or 1080p at 60 fps, **Bitrate** 15 / 30 / 50 Mbit/s, **HDR** (PS5), **Vibration**, **Adaptive triggers** (DualSense), **Microphone**, touchpad, motion and light bar. |
| **PlayStation console control** | **Wake console**, **Put console to sleep**, **Turn off console**, **Reconnect**, **Remove pairing**. |
| **Xbox Remote Play** | **Sign in to Xbox** with a code at microsoft.com/link. **Resolution** 720p or 1080p, **Bitrate limit** (Auto, 10–40 Mbit/s), **Trigger rumble**, **Microphone**, and a **Second controller** that plays as player 2. SDR only. |
| **Controllers** | DualSense, DualShock 4 and Xbox controllers. Menus work with the controller: d-pad or stick to move, A / ✕ to choose, B / ○ to go back. |
| **Controller charge only** | A Sony controller plugged into your Mac only charges and stays connected to the console. |
| **Window and display** | **Start in full screen**, **Full screen on** (choose the display), **Always on top**, **Auto connect**, **Reduce motion**, **Show intro**. |
| **Send to OBS** | Shares the picture with OBS through Syphon (server name "Bypass"). Needs OBS installed: Bypass uses the Syphon framework that comes with OBS. |
| **Game profiles** | **New profile** saves Picture, Color, Smoothness, Sound and the card mode for each game. |
| **Mac & Controller** | **Your Mac** shows chip, memory, refresh rate and connection (USB or Thunderbolt) and rates your Mac: "Good for 4K", "Good for 1440p" or "Best at 1080p". **Apply recommended** sets it up in one click, **Restore previous** undoes it. Also **Your card** (**Card test**), **Controller** and **Permissions**. |

---

## How it works

```mermaid
flowchart LR
    A[Console] -->|HDMI| B[Capture card]
    B -->|USB| C{Path}
    C -->|Direct| D[Bypass reads UVC over USB]
    C -->|macOS| E[AVCapture]
    D --> F[Metal: color, upscaling, frame gen]
    E --> F
    F --> G[Your display]
    H[PS5 / PS4 / Xbox] -->|Remote Play over network| I[Hardware video decoder]
    I --> F
```

1. **Capture.** On the **Direct** path Bypass talks to the capture card over USB and skips the macOS camera
   stack. This gives all formats, true 10-bit and the full frame rate of the card. The **macOS** path uses
   AVCapture and works with every UVC card, but only in 8-bit.
2. **No waiting.** There is no frame buffer. A late frame is dropped instead of queued. The picture goes
   from IOSurface to Metal without a copy. When the menu is closed in full screen, its views are removed so
   only the picture is drawn.
3. **Metal.** Color, picture style, upscaling and frame generation all run on the GPU in one pass per frame.

> [!NOTE]
> Frame generation makes motion **smoother**, but it does not make your input **faster**. The generated frames
> are guesses between two real frames, so the game still reacts at its own frame rate. For competitive games,
> turn frame gen off and use **Lowest latency**.

---

## In motion

<img src="docs/images/latency.svg" width="100%" alt="Latency: console, capture card, Direct path, Metal, display – 9 ms card to screen">

**Latency.** The Direct path reads the card over USB and hands every frame to Metal without a copy or a buffer.

<img src="docs/images/hdr.svg" width="100%" alt="HDR: 8-bit banding versus smooth 10-bit">

**HDR.** True 10-bit (P010, PQ / BT.2020) on the Direct path. When a game sends SDR, Bypass switches to 8-bit at full frame rate on its own.

<img src="docs/images/remote-play.svg" width="100%" alt="Remote Play: pair a PS5 or Xbox with your Mac">

**Remote Play.** No capture card needed: sign in, pair once with the code from your console, play.

<img src="docs/images/frame-generation.svg" width="100%" alt="Frame generation: 30 fps game shown at 60 fps">

**Frame generation.** Generated frames between the real ones make motion smoother. Your input stays as fast as the game itself.

---

## Download and install

1. Open [Releases](https://github.com/bypassmac/bypass/releases/latest) and download `Bypass-<version>.zip`.
2. Unzip it and move **Bypass.app** to your **Applications** folder.
3. Open Bypass.

Bypass is **ad-hoc signed** and **not notarized** by Apple, so macOS blocks the first start. To open it:

- try to open it once, then go to **System Settings → Privacy & Security**, scroll down and click
  **Open Anyway**. On macOS 15 and later this is the only way; or
- on older macOS versions, right-click **Bypass.app** and choose **Open**, then **Open** again.

You only need to do this once.

> [!TIP]
> Check that your download is complete and unchanged. Each release has a `SHA256SUMS.txt`. In Terminal, in
> the folder with both files:
>
> ```sh
> shasum -a 256 -c SHA256SUMS.txt
> ```
>
> Or run `shasum -a 256 Bypass-<version>.zip` and compare the result with the line in `SHA256SUMS.txt`.

On first use, macOS asks for a few permissions. **Camera** is needed for the capture card, **Microphone**
for card audio and Remote Play voice chat, and **Local network** to find your consoles for Remote Play.

---

## What you need

| | Requirement |
| --- | --- |
| **Mac** | Apple Silicon (M1 or later). Intel Macs are not supported. |
| **macOS** | macOS 26 or later recommended. macOS 15.4 or later may work, but is untested: some bundled libraries are built for newer macOS. |
| **Low latency frame gen, Super resolution** | macOS 26. |
| **Capture card** | A USB capture card that works as a standard UVC video device. Not needed for Remote Play. |
| **Console** | PS5, PS4, Xbox Series X\|S, Xbox One, Nintendo Switch or a PC over a capture card. PS5, PS4 or Xbox for Remote Play. |
| **Memory** | 8K as the upscaling target needs at least 32 GB of RAM. |
| **For 4K** | Mac & Controller rates your Mac by its GPU: "Good for 4K" from 30 GPU cores, "Good for 1440p" from 14. |

---

## Tested hardware

| Hardware | Path | Tested with | Status |
| --- | --- | --- | --- |
| AVerMedia Live Gamer Ultra 2.1 | Direct and macOS | PS5 Pro, Xbox Series X | Tested |
| Other UVC capture cards | macOS | – | Should work |
| Other UVC capture cards | Direct | – | Experimental |
| PlayStation Remote Play | Network | PS5 Pro | Tested |
| Xbox Remote Play | Network | Xbox Series X | Tested, experimental |

Have a different card? Please tell us how it runs with the
[Hardware report](https://github.com/bypassmac/bypass/issues/new?template=hardware_report.yml) template.
Your report helps to fill this table.

> [!NOTE]
> On the LGU 2.1, 10-bit HDR (P010) reaches up to 4K30, 1440p60 or 1080p120. 4K120 is available only when
> you ask for it.

---

## Get started

1. **Connect.** Console HDMI out → capture card HDMI in. Capture card USB → your Mac. If the card has an
   HDMI out, you can connect a TV there too.
2. **PS5 only: turn HDCP off.** On the PS5, go to **Settings → System → HDMI** and turn off
   **Enable HDCP**. Otherwise you get no picture. The "No picture?" tip in Bypass shows this for each console.
3. **Open Bypass.**
4. **Choose your source:** **Capture Card**, **PlayStation** or **Xbox**. You can switch later with `Q`.
5. **Follow Setup.** The five chapters (**Welcome**, **Capture card**, **Remote Play**, **Recordings**,
   **Controls**) set up the card, Remote Play, the recording folder and your controls.
6. **Go full screen** with `F`.
7. **Open the menu** with `Tab` (or **Options + Share** on the controller).
8. **Open Settings** with `E` to fine-tune the picture, sound and frame generation.

> [!TIP]
> Not sure what to pick? Open **Settings → Mac & Controller** and click **Apply recommended**.

---

## Remote Play

No capture card? Play over your network instead. A wired (Ethernet) connection on the console and the Mac
gives the best result.

### PlayStation (PS5 and PS4)

1. **On the console:** turn on Remote Play. On PS5: **Settings → System → Remote Play → Enable Remote Play**.
   On PS4: **Settings → Remote Play Connection Settings**.
   To wake the console from rest mode, also turn on **Stay connected to the internet** and
   **Enable turning on PS5 from network** under **Settings → System → Power saving → Features available in
   rest mode**.
2. **Sign in.** In Bypass, choose **PlayStation**, then **Sign in to PSN**. A sign-in window shows Sony's own
   page. Bypass only receives the sign-in code that Sony sends back, never your password.
3. **Pair.** Choose your console and click **Pair…**. On the PS5, go to
   **Settings → System → Remote Play → Link Device** and type the PIN it shows into Bypass.
4. **Route.** **Auto** picks the best way. **Home** stays on your home network. **Internet** connects over PSN
   when you are away.
5. **Settings.** Choose **Resolution**, **Bitrate**, **HDR** (PS5), **Vibration**, **Adaptive triggers** and
   **Microphone** under **Settings → Connection**.

### Xbox (experimental)

1. **On the console:** go to **Settings → Devices & connections → Remote features** and turn on
   **Enable remote features**. Set the power mode to **Sleep** so Bypass can find the Xbox.
2. **Sign in.** In Bypass, choose **Xbox**, then **Sign in to Xbox**. Bypass shows a code. Open
   [microsoft.com/link](https://microsoft.com/link) on any device, enter the code and sign in.
3. **Choose your Xbox** and connect.
4. **Settings.** Choose **Resolution**, **Bitrate limit**, **Trigger rumble**, **Microphone** and an optional
   **Second controller**.

> [!NOTE]
> Xbox Remote Play in Bypass is **experimental and unofficial**. It talks to the same service as the official
> Xbox app, but Microsoft does not support it and may change it at any time. Xbox streams are SDR only.

---

## Keyboard and controller shortcuts

| Key | Action |
| --- | --- |
| `Tab` | Menu |
| `E` or `⌘,` | Settings |
| `F` or `⌃⌘F` | Full screen |
| `Q` | Switch source |
| `P` | Screenshot |
| `R` | Start / stop recording |
| `⇧R` | Save the last 30 seconds as a clip |
| `I` | On-screen stats |
| `V` | Before / after |
| `O` (hold) | Show the original picture |
| `+` / `−` | Volume |
| `M` | Mute |
| `⇧⌘R` | Restart capture card |
| `Esc` | Close |
| **Options + Share** (☰ + ⧉) | Menu (controller) |
| **B** / **○** | Back (controller) |
| **A** / **✕** | Choose (controller) |

---

## Privacy

- **No account, no analytics, no telemetry.** Bypass never phones home.
- **The network is used only for Remote Play**, and only when you use it: Sony's or Microsoft's sign-in and
  your console.
- **Your sign-ins stay on your Mac.** PSN and Xbox sign-ins and pairing keys are stored as private files in
  `~/Library/Application Support/Bypass`, readable only by you. They are sent only to Sony or Microsoft.
- **Your settings** are stored in the normal macOS preferences. Screenshots go to `~/Pictures/Bypass` and
  recordings to `~/Movies/Bypass` (you can change both). A log for troubleshooting is written to
  `~/Library/Logs/Bypass.log` and stays on your Mac.
- The client IDs in `fernspiel.swift` and `xbox.swift` are the **public** identifiers of the official Remote
  Play and Xbox apps, the same values chiaki-ng and Greenlight use. They are not personal secrets.

Found a security problem? See [SECURITY.md](SECURITY.md).

---

## Build from source

You need an Apple Silicon Mac, the **Xcode Command Line Tools** (`xcode-select --install`) and
[Homebrew](https://brew.sh).

```sh
git clone --recursive https://github.com/bypassmac/bypass.git
cd bypass
./scripts/bootstrap.sh
MACOS_ZIEL=15.4 ./build.sh
```

If you cloned without `--recursive`, `./scripts/bootstrap.sh` initializes the chiaki-ng submodule for you
(or run `git submodule update --init fernspiel/chiaki-ng`).

`bootstrap.sh` runs once and skips every step that is already done. It:

1. checks for Apple Silicon, the Command Line Tools and Homebrew;
2. installs missing Homebrew packages (opus, json-c, miniupnpc, libevent, openssl@3, cmake, ninja, protobuf,
   pkgconf);
3. fetches chiaki-ng v1.10.1 and only the nested parts it needs;
4. creates a Python venv with a matching protobuf runtime;
5. builds the chiaki-ng library with CMake and Ninja;
6. builds Bypass's small C layer around it;
7. downloads Google WebRTC M158, verifies its SHA-256 and extracts the arm64 macOS framework.

`build.sh` then builds `Bypass.app` next to the script. Pass a path to build somewhere else:
`./build.sh /path/to/Bypass.app`.

| Variable | Used by | What it does |
| --- | --- | --- |
| `CHIAKI_SRC` | bootstrap | Git URL or local path to clone chiaki-ng from. A local path also works for offline builds. |
| `WEBRTC_ZIP` | bootstrap | Path to an already downloaded `WebRTC-M158.xcframework.zip`. The checksum is still verified. |
| `BYPASS_PYTHON` | bootstrap | A Python that already has a matching protobuf. Skips the venv. |
| `MACOS_ZIEL` | both | Minimum macOS version (default `15.4`). Must be the same for both scripts. |
| `FORCE` | bootstrap | `FORCE=1` rebuilds everything. |

> [!NOTE]
> Bypass uses a private Core Animation filter (`CAFilter`, Gaussian blur) to blur the game picture behind the
> settings on the macOS rendering path. That is fine for a downloaded app, but it means Bypass cannot be on the
> Mac App Store.

Code comments and some identifiers are in German; the UI is English. See [CONTRIBUTING.md](CONTRIBUTING.md)
before you open a pull request.

---

## Credits

Bypass stands on the work of these projects:

- **[chiaki-ng](https://github.com/chiaki-ng/chiaki-ng)**: PlayStation Remote Play. Linked unmodified as a
  static library (AGPL-3.0).
- **[Google WebRTC](https://webrtc.org)**: the network layer for Xbox Remote Play (BSD-3-Clause, plus the
  licenses of the code compiled into it), bundled as a prebuilt framework.
- **AMD FidelityFX Super Resolution 1**: the RCAS sharpening formula behind **MetalFX + Sharpen** (MIT).
- **[Greenlight](https://github.com/unknownskl/greenlight)**, **[xal-node](https://github.com/unknownskl/xal-node)**
  and **[xbox-webapi-node](https://github.com/unknownskl/xbox-webapi-node)** by unknownskl: the Xbox Remote Play
  protocol, sign-in flow and console list that Bypass implements in Swift (MIT).
- **[xstreaming-player](https://github.com/Geocld/xstreaming-player)** and
  **[XStreaming](https://github.com/Geocld/XStreaming)** by Geocld: used as a reference for the order of the Xbox
  streaming connection. No code was copied.

Thank you to everyone who built and shared these.

---

## Follow Bypass

- YouTube: [@bypassmac](https://www.youtube.com/@bypassmac)
- Instagram: [@bypassmac](https://www.instagram.com/bypassmac/)
- TikTok: [@bypassformac](https://www.tiktok.com/@bypassformac)
- X: [@rosterbtw](https://x.com/rosterbtw)

---

## License

Bypass is free software under the **GNU Affero General Public License v3.0** ([LICENSE](LICENSE)). The
AGPL-3.0 applies to the app as a whole.

Some files keep their own licenses; see [NOTICE.md](NOTICE.md).

- [LICENSE](LICENSE): the AGPL-3.0 text
- [NOTICE.md](NOTICE.md): copyright, modifications and where to get the source
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md): every third-party component, version and license
- [licenses/](licenses): the full license texts

Release builds also ship these texts inside the app.

---

## Disclaimer

Bypass is an independent project. It is not affiliated with, sponsored by or endorsed by Sony Interactive
Entertainment or Microsoft.

PlayStation, PS5, PS4, DualSense and DualShock are trademarks or registered trademarks of Sony Interactive
Entertainment Inc. Xbox is a trademark of the Microsoft group of companies. All other trademarks are the
property of their respective owners. They are used here only to describe which consoles Bypass works with.
