# Security

## Reporting a problem

Please **don't open a public issue** for security problems. Use GitHub's
[private vulnerability reporting](https://github.com/bypassmac/bypass/security/advisories/new) instead.
You'll get an answer as soon as possible.

## What Bypass stores and sends

- **No account, no analytics, no telemetry.** Bypass never phones home.
- **Network traffic only for Remote Play,** and only when you use it:
  - PlayStation: Sony's sign-in page (`auth.api.sonyentertainmentnetwork.com`, `remoteplay.dl.playstation.net`) and your console on your home network or over PSN.
  - Xbox: Microsoft's device-code sign-in (`login.live.com`, `login.microsoftonline.com`, `*.xboxlive.com`) and your console.
- **Sign-ins stay on your Mac.** PSN and Xbox tokens are kept in your user folder
  (`~/Library/Application Support/Bypass`) and are never sent anywhere except to Sony or Microsoft.
- The client IDs in `fernspiel.swift` and `xbox.swift` are the **public** identifiers of the official
  Remote Play / Xbox apps (the same values chiaki-ng and Greenlight use). They are not personal secrets.

## Supported versions

Only the latest release gets fixes.
