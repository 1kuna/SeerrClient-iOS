# Cinera

Cinera is the unified iOS, Apple TV (tvOS), macOS, and Windows client for
Jellyfin, Seerr, and the NAS `playnow` gateway. Apple bundle ID
`com.kuna.SeerrClient`, Apple Developer team `A74G8926JQ`.

## Repo map

- `CineraServer/` — self-hosted Python gateway, SQLite watch history, and Compose stack.
- `.github/` — GitHub Actions CI (`ios-ci.yml`).
- `SeerrClient/` — iOS app and shared Apple models, services (`JellyfinService`, `PlayNowService`, `HandoffManager`, `TVSeerrService`, `SeerrDownloadSupport`), and playback.
- `SeerrClient.xcodeproj/` — generated Xcode project for all Apple targets.
- `SeerrClientMac/` — native macOS app views (`SeerrClientMacApp`, browse, downloads and settings, and detail views) and entitlements.
- `SeerrClientTV/` — tvOS app views (`SeerrClientTVApp`, browse, downloads and settings, and detail views).
- `SeerrClientTests/` — iOS unit tests.
- `SeerrClientWindows/` — Electron main process, React renderer (`src/views/`, `src/components/`), tests, and packaging.

## Build and test

XcodeGen reads `project.yml`. After changing target membership, shared Swift
file lists (`SeerrClientTV`/`SeerrClientMac`), or `CURRENT_PROJECT_VERSION`,
run `xcodegen generate` from the repo root and review the generated
`SeerrClient.xcodeproj` diff. To run any Apple app locally, open
`SeerrClient.xcodeproj` in Xcode and pick its scheme.

Run heavy builds and suites through Mycelium (`myce run`). Use a macOS worker
with Xcode and the needed SDKs for Apple builds. Use `--wait` to return the
command's exit status. The iOS test example uses an iPhone 17 Pro. If the worker
has a different simulator model, use its name or run the iOS job in CI.

- Cinera Server tests: `myce run --wait -- python3 -m unittest discover -s CineraServer/tests -v`
- iOS build (Release): `myce run --wait -- xcodebuild -project SeerrClient.xcodeproj -scheme SeerrClient -configuration Release -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`
- iOS tests: `myce run --wait -- xcodebuild -project SeerrClient.xcodeproj -scheme SeerrClient -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=latest' -only-testing:SeerrClientTests CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES test`
- tvOS build (Release): `myce run --wait -- xcodebuild -project SeerrClient.xcodeproj -scheme SeerrClientTV -configuration Release -destination 'generic/platform=tvOS Simulator' CODE_SIGNING_ALLOWED=NO build`
- macOS build (Release): `myce run --wait -- xcodebuild -project SeerrClient.xcodeproj -scheme SeerrClientMac -configuration Release -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build`
- tvOS and macOS have no XCTest targets. After building, smoke-test sign-in,
  Library, and playback on a test simulator or Mac.
- Windows install, test, build, and check startup: `myce run --wait -- bash -c 'cd SeerrClientWindows && npm install --no-audit --no-fund && npm test && npm run build && npm run check:start'`

Windows CI runs these npm commands on a hosted Windows runner. The startup
check loads the built renderer and checks for sign-in. Packaging on Windows
uses `npm run dist:win` from `SeerrClientWindows/`.

## TestFlight

Use an authorized signing Mac with App Store Connect access. Bump
`CURRENT_PROJECT_VERSION` in `project.yml` and run `xcodegen generate` first.
Set `SCHEME` to `SeerrClient`, `SeerrClientTV`, or `SeerrClientMac` and
`DESTINATION` to `generic/platform=iOS`, `generic/platform=tvOS`, or
`generic/platform=macOS` respectively, and set `ARCHIVE`, `EXPORT_DIR`, and
`EXPORT_OPTIONS` to local paths outside the repo.

- Archive: `xcodebuild -project SeerrClient.xcodeproj -scheme "$SCHEME" -configuration Release -destination "$DESTINATION" -archivePath "$ARCHIVE" DEVELOPMENT_TEAM=A74G8926JQ CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates archive`
- Upload (Xcode ignores `TMPDIR` for `XcodeDistPipeline.*`, so clean only our own staging dirs newer than a pre-export marker in `DARWIN_USER_TEMP_DIR` on exit):
  ```sh
  EXPORT_MARK="$(mktemp)"
  cleanup_export() {
    USER_TMP="$(getconf DARWIN_USER_TEMP_DIR)"
    for d in "$USER_TMP"/XcodeDistPipeline.*; do
      [ -d "$d" ] && [ "$d" -nt "$EXPORT_MARK" ] || continue
      if [ -d "$d/Root/Payload/SeerrClient.app" ] || [ -d "$d/Root/Payload/SeerrClientTV.app" ] || [ -d "$d/Root/Applications/Cinera.app" ] || [ -f "$d/Root/Cinera.pkg" ]; then
        rm -rf "$d"
      fi
    done
    for l in "$USER_TMP"/"${SCHEME}"_*.xcdistributionlogs; do
      [ -d "$l" ] && [ "$l" -nt "$EXPORT_MARK" ] && rm -rf "$l"
    done
    rm -f "$EXPORT_MARK"
  }
  trap cleanup_export EXIT
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT_DIR" -exportOptionsPlist "$EXPORT_OPTIONS" -allowProvisioningUpdates
  ```
  After each real upload, confirm no Cinera `XcodeDistPipeline.*` folders remain in `$(getconf DARWIN_USER_TEMP_DIR)`.

The export plist uses `method=app-store-connect`, `destination=upload`,
`signingStyle=automatic`, and `teamID=A74G8926JQ`. Export uploads directly
to App Store Connect. Verify processing there before telling anyone it is
available in TestFlight. `SeerrClientMac` requires a signed archive with App
Sandbox enabled through `SeerrClientMac/SeerrClientMac.entitlements`.

## Live systems and notes

- NAS gateway: `ssh nas`, then `/volume1/docker/media-stack/playnow/`.
- Windows testing: coordinate the `b70` Windows 11 guest with Valence via
  `/home/kuna/.local/share/valence/windows-selftest/vm.lock` on `b70`.
  Leave the Valence `prepared`, `prepared-selfstart`, and `baseline` VMs alone.
- Get Zach's yes before touching his PC, phone, Apple TV, or live NAS gateway. Verified TestFlight builds can be pushed directly without asking first.
- Read the main checkout's root `STATE.md` for live releases and holds and
  `RESULTS.md` for prior checks. Both are git-excluded local files.
