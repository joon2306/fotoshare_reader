# Fotoshare Reader

Staff app for iPhone and iPad. It browses the booth videos, plays them, deletes them, and gives each guest their video:

- **AirDrop** to an iPhone guest (the iOS share sheet, with social and messaging options hidden).
- **QR code** for an Android guest, which opens the share page on the booth Wi-Fi.
- **Booth Wi-Fi QR** so Android guests can join the hotspot.

There is no staff login. The app is paired with the PC by scanning the pairing QR code, as in `../specifications/reader`.

## Run

Flutter on Windows can run the Dart code and tests, but it cannot build the iOS app. Building for a device needs macOS with Xcode.

```sh
flutter pub get
flutter analyze
flutter test
```

On a Mac, from this folder:

```sh
flutter pub get
cd ios && pod install && cd ..
flutter build ios --release          # or open ios/Runner.xcworkspace in Xcode
```

Sign with the team's Apple Developer account. The app is installed directly, not through the App Store.

## First use

1. Join the booth Wi-Fi, then open **Pair a device** on the PC.
2. Open Fotoshare Reader and tap **Scan pairing QR**.
3. Optional: in Events, tap the Wi-Fi icon, enter the hotspot name and password once, and the join QR is available.

Reader checks the connection when it returns to the foreground or a request fails. If the PC moved, Reader finds it by its paired server ID using Bonjour (`_fotoshare._tcp`). An open gallery reloads and resumes live updates when the PC returns. To switch PCs, use **Pair again** in Events or **Scan pairing QR** in the offline banner.

Pairing again creates a new Reader entry. After confirming the new pairing works, staff can remove the old entry from **Pair a device** on the booth PC.

## How it maps to the specifications

| Area | Where |
|------|-------|
| Pairing, discovery, offline mode | `lib/app/app_model.dart`, `lib/data/server_client.dart`, `ios/Runner/AppDelegate.swift` |
| Events, gallery, live updates, paging, selection, jump to time | `lib/ui/events_screen.dart`, `lib/ui/gallery_screen.dart` |
| Player, swipe between videos | `lib/ui/player_screen.dart` |
| QR share codes, brightness and screen wake | `lib/ui/qr_screen.dart`, `ios/Runner/AppDelegate.swift` |
| AirDrop from the cache under guest-facing names, Sent marks | `lib/ui/video_actions.dart`, `lib/data/video_cache.dart` |
| Device cache (Ready to send, 2 GB reserve, sent-first eviction) | `lib/data/video_cache.dart` |
| Recorder warnings on every screen | `lib/data/recorder_monitor.dart`, `lib/ui/widgets.dart`, `lib/main.dart` |

## Behaviour to know about

- **Caching.** Videos of an event are downloaded when they are sent, or when they arrive while the app is open. Downloads resume after an interruption. When free space drops below 2 GB, no new videos are cached and the oldest already-sent copies are removed first. Nothing is removed from the server.
- **Share sheet.** The built-in options that could publish, message or print a video are hidden. The sheet also has a **Help** action that opens the AirDrop checklist (guest's iPhone missing from the AirDrop row); "Try again" reopens the sheet with the same files. iOS offers no way to hide third-party share extensions, so they stay visible.
- **Jump to time** asks for a date and a time, then scrolls to the most recent video at or before that moment.
- **Offline.** With no booth server, the app lists the events that have videos on the device and plays or sends those videos. Deleting and displaying a guest share QR code require a live connection.
- **Secrets.** The device token and the hotspot password are stored in the iOS Keychain (readable after first unlock). The address and names are in preferences.

## Not done yet

- **Third-party share options cannot be hidden.** iOS only lets an app hide its built-in share options.
- **Checklist pictures.** The AirDrop checklist uses icons, not photos of the guest's iPhone screens. Real screenshots need a Mac and a test device.
- **iOS build and on-device test.** Only the Dart code has been analysed and unit tested. The Swift code (Bonjour discovery, share sheet with Help, free space, brightness) has not been compiled.

## Layout

```
lib/
  main.dart            app entry, recorder banner, root routing
  app/app_model.dart   pairing, connection state, server discovery
  data/                models, HTTP and SSE client, cache, settings, native bridge, monitor
  ui/                  setup, events, gallery, player, QR and Wi-Fi screens, shared actions
ios/Runner/AppDelegate.swift   Bonjour discovery, share sheet, free space, brightness
test/data/                     unit tests for models, client, SSE, cache
```
