# LAN Audio Android — Standalone

Standalone Flutter Android app. No LAN Audio server, Docker, or desktop companion is required.

## Alpha features
- YouTube search and direct video URL lookup
- Audio-only stream resolution and playback
- Queue, shuffle, repeat
- Local audio downloads to app-private storage
- Playback history
- Dark UI

## Build
GitHub Actions builds a release APK on every push to `main`.
Open **Actions → Build Android APK → latest run → Artifacts** and download `LAN-Audio-Android-APK`. Extract the ZIP and install `app-release.apk`.

## Limitations
- Early standalone alpha; YouTube extraction can be affected by upstream changes.
- Downloads currently live in app-private documents storage.
- Background media notification / lock-screen controls, Android Mix support, and public Downloads-folder export are follow-up tasks.
- Respect YouTube's Terms of Service and applicable copyright law.
