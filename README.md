# Cinera

Cinera is an open-source client for self-hosted media on iPhone, iPad, Apple TV,
Mac, and Windows. It brings together your Jellyfin library and playback, Seerr
discovery and requests, and download progress and playback resume through the
optional NAS `playnow` gateway.

## Build from source

| Platform | Requirements | App |
| --- | --- | --- |
| iPhone and iPad | iOS or iPadOS 17+ | `SeerrClient` Xcode scheme |
| Apple TV | tvOS 18+ | `SeerrClientTV` Xcode scheme |
| Mac | macOS 14+ | `SeerrClientMac` Xcode scheme |
| Windows | Windows 11 for the tested configuration | `SeerrClientWindows/` (Electron) |

For Apple platforms, open `SeerrClient.xcodeproj` in Xcode, choose the matching
scheme and a destination, then run the app. For Windows, use Node.js 22 and run
the following from the repository root.

```sh
cd SeerrClientWindows
npm install --no-audit --no-fund
npm run build
npm start
```

Use your own Jellyfin and Seerr servers when signing in. See
[AGENTS.md](AGENTS.md) for project generation, command-line checks, packaging,
and TestFlight.

## License

Cinera builds on Seerr Client for iOS, copyright 2026 Frost Forge Labs Inc.
It is licensed under the [Apache License, Version 2.0](LICENSE). See
[NOTICE](NOTICE) for upstream and third-party attributions.
