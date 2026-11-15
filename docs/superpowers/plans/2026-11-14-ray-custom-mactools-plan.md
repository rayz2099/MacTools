# Ray Custom MacTools Adaptation Plan

> Aligned and finalized after `/grill-me` review.

## Resolved Design Decisions

1. **6-Plugin Whitelist**
   - Retained plugins only: `SystemStatus` (`system-status`), `DisplayBrightness` (`display-brightness`), `DisplayResolution` (`display-resolution`), `MenuBarHidden` (`menu-bar-hidden`), `CloudflareR2` (`cloudflare-r2`), `WindowLayouts` (`window-layouts`).
   - All other ~62 plugins are excluded from local sync and quarantined from `InstalledPlugins` via `--prune-unlisted`.

2. **Streamlined Build & Install (`justfile`)**
   - Add root `justfile` with `setup`, `build`, `test`, `install`, and `run` recipes.
   - `just install` builds `MacTools`, CLI helpers (`MacToolsCLI`, `MacToolsCLIBroker`), and the 6 whitelisted plugin schemes, syncs only those 6 `.mactoolsplugin` packages while pruning unlisted packages (`scripts/plugins/sync-debug-plugins.sh --plugin ... --prune-unlisted`), installs `MacTools Dev.app` to `~/Applications` via `scripts/install-debug-app.sh`, and relaunches it.
   - Local signing/team identifiers live strictly in gitignored `LocalConfig.xcconfig`; secrets (MinIO AK/SK) never enter git-tracked files.

3. **Generic S3v4 Image Host (`Plugins/CloudflareR2`)**
   - Extend `R2Configuration` and `R2UploadService` in-place to support generic S3v4 endpoints (custom `endpointURL` with HTTP/HTTPS and optional port/path, configurable `region` defaulting to `auto` for R2 or `us-east-1` etc. for S3/MinIO) using path-style addressing (`<endpointURL>/<bucket>/<encodedKey>`).
   - Keep Cloudflare R2 URL generation intact when `endpointURL` is empty and `accountID` is provided (`https://<accountID>.r2.cloudflarestorage.com`).
   - Automatically derive public download URL from `<endpointURL>/<bucket>/<encodedKey>` when `publicBaseURL` is blank and `endpointURL` is set.

4. **Silent Instant Upload UX**
   - Add `silentUpload` (default `true`) and `usesDatePath` (default `true`) to `R2Configuration`.
   - When `silentUpload` is enabled: skip the filename prompt modal and modal `NSAlert` completion popup; auto-generate object key `<prefix>/YYYY/MM/DD/<6-char-id>_<sanitizedName>.<ext>` (respecting `objectPrefix`, e.g. `u-pic`); auto-copy formatted link (`url` or Markdown `![](url)`, default `url`) to `NSPasteboard.general`; update status text and upload history.
   - Keep an explicit interactive mode toggle (`silentUpload == false`) rather than using silent fallback.

5. **Image Preprocessing Pipeline (`R2ImagePreprocessor`)**
   - Default configuration: preserve original format (`original`), strip privacy metadata (EXIF/GPS/TIFF) (`stripMetadata = true`), quality `85`, max width `0` (unlimited). Clipboard images without an existing encoded format save as PNG by default before optional conversion.
   - Supported output formats: `original`, `webp` (via `/opt/homebrew/bin/cwebp`), `jpeg`, `png`.
   - Strict no-fallback rule: if `webp` is selected and `cwebp` is missing or fails, throw an explicit error instead of silently falling back to PNG/JPEG.
   - Non-image files bypass image preprocessing untouched.

6. **Upload Triggers, Menu-Bar Disclosure & Settings UI**
   - Register two global shortcuts: `upload-clipboard` ("Upload Clipboard Image/File") and `upload-file` ("Select File to Upload").
   - Change `CloudflareR2Plugin` panel row to `.disclosure`, revealing action rows for clipboard upload, file picker upload, and the latest 5 upload history entries (clicking copies the formatted URL without dismissing unexpectedly).
   - Enhance `R2SettingsView` with S3 endpoint/region fields, image preprocessing controls, copy format picker, drag-and-drop upload zone (`.fileURL`, `.image`), clipboard upload button, and persisted history management (retains latest 10 entries).

7. **DisplayBrightness Non-Activating HUD & File Split**
   - Split voice shortcut logic out of `Plugins/DisplayBrightness/Sources/DisplayBrightnessPlugin.swift` into `DisplayBrightnessPlugin+Voice.swift` so every source file stays under 1000 lines.
   - Add `DisplayBrightnessHUDPresenter` (`NSPanel`, `.borderless`, `.nonactivatingPanel`, `.statusBar` window level, `.hudWindow` `NSVisualEffectView`) anchored at bottom-center of the target display with a `1.2s` auto-fade timer, triggered on shortcut brightness changes.

8. **SystemStatus Default Footprint**
   - Default menu-bar item: only `.network` enabled with `.minimal` layout and `.stacked` value style (`↓`/`↑` dual-line throughput without icon or label).
   - Default popup panel items: `[.cpu, .memory, .network, .topProcesses]` visible; `[.gpu, .disk, .battery]` hidden.

## Execution & Verification Steps

1. **SystemStatus Defaults**
   - Update `SystemStatusConfiguration.swift` default configuration and empty-store load path.
   - Update `SystemStatusPluginTests.swift` and `SystemStatusSamplingDemandTests.swift`; verify with `make test TEST_FILTER=SystemStatusPluginTests` and `make test TEST_FILTER=SystemStatusSamplingDemandTests`.

2. **DisplayBrightness HUD & Split**
   - Create `DisplayBrightnessPlugin+Voice.swift` and `DisplayBrightnessHUDPresenter.swift`; wire HUD presenter into `DisplayBrightnessPlugin.swift`.
   - Add HUD tests in `DisplayBrightnessPluginTests.swift`; verify with `make test TEST_FILTER=DisplayBrightnessPluginTests`.

3. **CloudflareR2 S3v4 + Preprocessing + Instant Upload + UI**
   - Implement `R2ImagePreprocessor.swift` and update `R2Configuration.swift`, `R2UploadService.swift`, `CloudflareR2Plugin.swift`, `R2UploadProgressPresenter.swift`, and `R2SettingsView.swift`.
   - Update/add unit tests in `R2ConfigurationTests.swift`, `R2UploadServiceTests.swift`, `R2ImagePreprocessorTests.swift`, and `CloudflareR2PluginTests.swift`; verify with `make test TEST_FILTER=...`.

4. **Whitelist Sync & `justfile`**
   - Add `--prune-unlisted` support to `scripts/plugins/sync-debug-plugins.sh` and test coverage in `scripts/tests/test_sync_debug_plugins.py`.
   - Add root `justfile` and verify `make script-tests`.

5. **Local Setup, Live S3 E2E & Install**
   - Initialize gitignored `LocalConfig.xcconfig`, seed local MinIO credentials outside git, verify real upload & public HTTP 200 retrieval against `http://api.minio.internal.linran.top/image`, and run `just install`.
