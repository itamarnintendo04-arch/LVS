# LVS – Local Video Sharing

LVS is an app for **computer, phone (Android / iPhone) and Android TV** that:

1. **Uploads MKV files and extracts their tracks** (audio, subtitles, video) on the computer or the phone, losslessly and without ffmpeg.
2. **Syncs the account from the computer to the phone over USB.**
3. **Connects the TV by scanning a QR code** with the phone, and plays the movies from the computer/phone on the TV, with audio-track and subtitle selection.

Everything runs on the local network only. No cloud, no servers.

## Downloads

Every push to `main` builds all versions in **GitHub Actions** (the "Actions" tab → the latest run → Artifacts):

| File | Device |
|---|---|
| `LVS-Android.apk` | Android phone |
| `LVS-AndroidTV.apk` | Android TV / Google TV |
| `LVS-iOS-unsigned.ipa` | iPhone (unsigned: install with AltStore / Sideloadly) |
| `LVS-Windows.zip`, `LVS-macOS.zip`, `LVS-Linux.tar.gz` | Computer |

Push a tag such as `v1.0.0` (`git tag v1.0.0 && git push --tags`) to create a **Release** with all the files attached.

### Installing on the TV
Copy `LVS-AndroidTV.apk` to the TV (for example with the *Send Files to TV* app or a USB stick) and install it with a file manager. Alternatively, with the TV's ADB enabled: `adb connect <TV-IP> && adb install LVS-AndroidTV.apk`.

## How it works

```
 Computer (LVS)  ──USB cable──►  Phone (LVS)  ──QR scan──►  TV (LVS TV)
 creates the account          receives the account      receives the account
 extracts + shares            extracts + shares         plays from the computer/phone
          ▲                                                        │
          └──────────────── Wi-Fi (HTTP + Range) ──────────────────┘
```

1. **Computer** – on first launch, create an account (a name only).
2. **Phone** – open LVS, connect it to the computer with a cable, and on the computer go to "Phone over USB" → "Sync". Approve on the phone.
   - Android: enable *USB debugging* under Developer options, and install [Platform-Tools (adb)](https://developer.android.com/tools/releases/platform-tools) on the computer.
   - iPhone: requires Apple Devices / iTunes on Windows (macOS works as is) and [libimobiledevice](https://libimobiledevice.org) (`iproxy`, `idevice_id`). On macOS: `brew install libimobiledevice`. You can also put the files in a `tools` folder next to LVS.
   - Missing components? On the computer's "Phone over USB" screen there's an **Install** button that opens the download in the browser, a button to open the `tools` folder (extract the ZIP there), and **Check again**.
   - No cable? On the computer's "Account" screen there is an "account QR code" you can scan from the phone.
3. **TV** – open LVS TV. A QR code appears. On the phone: "Connect TV" → scan. Done.
4. Upload MKV files on the computer or the phone. On the TV, pick a movie → play, then choose audio and subtitles from the menu.

## What extraction produces

| Track | Output |
|---|---|
| Video | single-track `.mkv` (lossless) |
| Audio (AAC, AC-3, E-AC-3, DTS, TrueHD, FLAC, Opus…) | single-track `.mka` (lossless) |
| Text subtitles (SRT/ASS/SSA/WebVTT) | `.srt` (plus the original `.ass` with styles) |
| Image subtitles (PGS/VobSub) | `.mks` |

The MKV parser is written in pure Dart (`lib/core/ebml.dart`, `lib/core/mkv.dart`), so it runs identically on every platform.

## Ports (local network)

| Port | Use |
|---|---|
| UDP 47320 | discovering devices on the same account |
| TCP 47321 | sharing the library / pairing the TV (HTTP, protected by the account key) |
| TCP 47322 | USB sync on the phone (loopback only, via `adb forward` / `iproxy`) |

## Development

```bash
flutter pub get
flutter test
flutter run -d windows                 # computer
flutter run --flavor mobile            # Android phone
flutter run --flavor tv                # Android TV
flutter run -d <iphone>                # iPhone
```

### Signing the Android app (optional)
Without signing, the APKs are signed with a temporary debug key (fine for installation, but an update may require uninstalling first). For a fixed key, add these secrets to the repository: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.

## Player
The built-in player (mpv via `media_kit`) plays MKV on **every** device: computer, iPhone, Android and TV.
- **Audio** button: switch between the audio tracks in the file.
- **Subtitles** button: choose a subtitle track from the file, or upload an external file (`.srt` / `.ass` / `.vtt`). On the TV you can only choose from the existing tracks.
- TV remote: center = play/pause, left/right = 10 seconds, up/down = show the controls.

On Linux, playback needs libmpv: `sudo apt install libmpv2`.

## Known limitations
- The computer/phone must keep LVS open for the TV to see its library.
- On iPhone, local-network discovery may be limited; the TV connects using the addresses saved during pairing.
