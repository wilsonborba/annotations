# Annotations

Flutter Web and multi-device client for Asodya and Wilson Borba study notes. It
provides a Notion-inspired landing page, topic/search/channel discovery,
available article translations, a signed-in 3-region Web workspace (`My notes`)
with full note creation/editing, light/dark themes, English/Portuguese/Thai
interface labels, waitlist registration and temporary browser sharing. The font
is self-hosted Ubuntu Sans with Thai fallback. Selected Asodya illustrations and
branding are local assets.

Publishing, Groups, and private JSON operations belong to the API with explicit
`If-Match` optimistic locking. There is no administrative dashboard, login
requirement for public reading, comments or automatic translation. Article
language and interface language are independent. An author can distribute the
same post through multiple channels.

## Workspace layout

The repository is a Dart workspace (root `pubspec.yaml`) with one lock file:

- `apps/cloud`: browser application (web target, `web/`, `_worker.js`, and routes).
- `apps/local`: installed application for Android, iOS (iPhone and iPad), Linux and
  macOS.
- `common/annotations_shared`: shared code in `lib/` with `core`, `dal`, `domain` and
  `presentation`, its assets and its tests.

The entry points in `apps/cloud/lib/main.dart` and `apps/local/lib/main.dart` stay thin.

## Platform profiles

Each app decides its profile once at start: full writer (macOS, Linux, iPad, Android
tablet), phone (Android phone, iPhone) or browser (`apps/cloud`). iOS uses the iPad
interface idiom from the runner. Android uses the shortest display side, 600 dp or
more for a tablet. Window resize and rotation never change the profile.
`common/annotations_shared/lib/core/features.dart` maps each feature to available,
read-only or absent per profile. Code asks `AppFeatures.current.isAvailable(feature)`
and `isReadOnly(feature)`. Transcription stays off in `FeatureSwitches` until a model
release exists. Hidden features give no authorization; the server checks access.

## Development and verification

Run `flutter pub get` and `flutter analyze` at the workspace root. Run the shared
tests from the package folder: `cd common/annotations_shared && flutter test`. Flutter
builds the test asset bundle from the current package, so tests do not run from the
root. To use the isolated
backend, run `cargo run --example browser_fixture` in the sibling `annotations_api`
repository, then explicitly populate its localhost API with `scripts/populate_demo.py`.
Build this frontend with:

```
API_BASE_URL=http://127.0.0.1:18111 ./scripts/build_cloudflare.sh
```

### Apple build checks

`scripts/build_apple_app.sh macos` builds the desktop app. The `ios` argument builds an unsigned device archive for subsequent signing and export. Installing on a physical iPhone or iPad still requires a valid provisioning profile. Both use the existing approved client app-context build setting from the environment. No account or signing secret belongs in source.

The Apple delivery workflow uses standard hosted macOS runners. It checks the shared source, builds the application and captures fresh iPhone and iPad simulator startup. Simulator checks use an unreachable local API and contain no real account data. An unsigned device archive is not an installable public IPA. The initial Apple candidate uses the validated PDF native module. Apple handwriting OCR linkage and genuine model inference are deferred; existing Android, Linux and web OCR are unchanged. Optional prototype runtime tooling retains pinned official artifact integrity/signature checks, but is not part of this login-first Apple package. The current startup candidate requires macOS 14 or iOS/iPadOS 15.1. The separately published 2.9.2+69 manual IPA requires iOS/iPadOS 13; its actual embedded binaries were audited independently. Universal Mac packaging checks every nested native binary for Intel and Apple Silicon slices.

macOS packaging preserves the application signature; a successful build does not establish Developer ID signing or notarization. Ad-hoc candidates use `annotations-macos-universal-unsigned-qa.zip` and must remain QA artifacts. The canonical production filename is reserved for a Developer ID application accepted by Gatekeeper.

`AppleDistributionChannels` configures reviewed Apple production channels independently of GitHub's latest release. Empty settings disable the corresponding CTA. A direct Mac channel requires an explicit stable tag, canonical asset URL, GitHub SHA-256/size and the operator-owned asset label `annotations-production:macos:developer-id:notarized:com.asodya.annotations`, applied only after reviewing the signing/notarization receipt. The pinned installer command also specifies that tag; a Mac-only release must not replace the latest release used by existing Linux installers. Official App Store and TestFlight links are accepted only on their canonical Apple hosts. Unsigned iOS archives never enable an official App Store/TestFlight install button. The separately reviewed manual IPA is clearly identified and requires user-managed signing.

Manual native recovery can select `macos-15-intel` and disable the web job. The optional `run_ios_login` lane preserves a simulator-only default-main app ZIP before exercising Sign in on fresh iPhone/iPad simulators. It uses the approved public client context and no user credentials; only origin/path, OS acceptance and cropped query-free browser evidence are retained. A simulator package is not an IPA and cannot be installed on a physical device. QA-only workflow/test changes use explicit dispatch to avoid rebuilding the unchanged web app.

Hosted startup smoke checks exercise the real app and Sign in entry without account credentials. Optional extended PDF fixtures require `APPLE_EXTENDED_FEATURE_QA=true`; the OCR portion additionally needs a separately validated future native module. Synthetic inference would prove ABI behavior only. Genuine OCR model access and accuracy remain separately unverified until authorized model delivery and real inference pass.

### Native & Web PDF renderer (`native/pdf_krilla`)

PDF export uses `krilla 0.7.0` and `icu_segmenter 2.4.0` from `native/pdf_krilla`
via `dart:ffi` on native platforms and `wasm32` in the browser. Compiled outputs
are gitignored; on a fresh checkout `flutter analyze` and `flutter test` pass
(krilla native/wasm tests skip cleanly when unbuilt). Build the renderer on
demand with `scripts/build_pdf_krilla.sh`:

- Linux & Web (`pdf_krilla.wasm`): `./scripts/build_pdf_krilla.sh all` (builds both outputs so `krilla_pdf_ffi_test.dart` executes in full; also run automatically by `apps/local/linux/CMakeLists.txt` and `scripts/build_cloudflare.sh`).
- Android: built automatically by `apps/local/android/app/build.gradle.kts` (`./scripts/build_pdf_krilla.sh android`).
- macOS & iOS (run on a Mac with Xcode + `aarch64-apple-darwin`, `x86_64-apple-darwin`, `aarch64-apple-ios`, `aarch64-apple-ios-sim` Rust targets installed):
  `cd apps/local && flutter build macos --debug && flutter build ios --no-codesign --debug` (their Xcode `Run Script` phases invoke `scripts/build_pdf_krilla.sh macos` / `ios` and link the static library via `-force_load`).

Serve `apps/cloud/build/web` with an SPA fallback to `index.html` for browser checks. Production
builds default to the central gateway and set `DEVELOPMENT_MODE=false`. They include
an explicit Bangkok build timestamp in the footer. To verify initial HTML metadata,
run `node apps/cloud/test/web/share_worker_test.mjs` with an available Node runtime.

## Routes and media

- `/v1/home`: landing, recent articles and informational waitlist.
- `/v1/menu?q=&topic=&channel=`: searchable public catalog.
- `/v1/menu/{channel}/{slug}?lang={available-language}`: one public translation.
- `/v1/instant` and `/v1/instant/{code}`: public temporary exchange across browsers.

The reader supports source/provider cards, external PDF links, images, YouTube and
individual Reports embeds. Charts/tables remain rendered by Reports. The client
only renders server data and server validation errors; it does not grant publishing
permissions or own content validation/quota/expiry rules.

Rooms use a fixed 15-minute lifetime from creation. Anyone with the code can read
and edit during that interval. Upload progress is the browser's actual transfer
progress; a separate saving state remains until the server acknowledges storage.
The server enforces 50,000,000 bytes per file and per active uploader IP. Polling
keeps two browsers updated. Errors, stale edits and expiry remain visible. Files
are downloaded through expiry-checked service URLs, not permanent storage links.

### Embedded report cards

A report card shows the selected dataset title and its reporting period. When the dataset has no period, the card uses the period from the report. The source appears when Reports supplies one. A live card shows the time of its last refresh. Large live tables and horizontal bar charts show a bounded preview when the full report can be opened. Snapshots and offline cards keep the loaded data available inside the note.

## Cloudflare Pages

Run `./scripts/deploy_cloudflare.sh`. It runs a standalone Cloudflare Pages API uploader
from `scripts/cloudflare_deployer.py`, attaches the Pages advanced-mode worker, and
configures `annotations.asodya.com`. No credentials are included in browser assets.
`_worker.js` is uploaded as a worker, not a public static file. It derives article metadata
from the public API only, escapes HTML, preserves content language and returns generic
metadata for unavailable/private posts. Credentials come from environment variables or the
current user's `~/.config/cloudflare/env` file.

## Telemetry

The [`screen_trail`](https://pub.dev/packages/screen_trail) package sends
errors and mapped usage to separate SQL-backed gateway routes. `common/annotations_shared/tracking_manifest.json` lists screens, actions,
labels, tree paths and descriptions. The matching Dart constants live in
`common/annotations_shared/lib/core/tracking_manifest.dart`.

Navigation uses the router observer and concrete-route listener. The root listener
records mapped clicks and scrolling. Existing field controllers supply typed input.
Form callbacks record submits. No control layout or authentication flow changes.
Instant Share capability values and room path tokens are excluded on the device.
Existing consent remains in place. Tests inject fake transports and disable periodic
network delivery. The API adapter also reports handled service failures.

Installed apps open **Add report** in a dedicated discovery screen. Search and
pagination use the Reports session API; project and data tier are its supported
catalog filters. Source choices and available date filters come from the selected
report's readable dataset descriptors. The compact report picker remains available
and links to the full screen.

A custom reporting period is inserted as a snapshot: the Reports service captures
only the filtered rows and preserves the selected dates in the snapshot's existing
metadata. The screen identifies that it will not refresh. Live insertion uses all
available dates. No new fields are added to published note schema v1. A future
filtered Live format requires a new immutable schema version and mixed-client
validation.

### User-managed Apple installation

The public landing keeps production App Store/TestFlight channels separate from the owner-approved development Mac ZIP and manually signed iPhone/iPad IPA. Preview bytes are pinned to the exact first-party 2.9.2+69 build and delivered only through the fixed api_for_apps routes. Buttons require a matching anonymous HEAD length/SHA-256; the gateway verifies the complete bytes before GET. A preview release must never replace the Linux/Android latest release.

The manual IPA contains only the device archive's original application under `Payload/`, preserving modes and contents, for both iPhone and iPad. It is not a simulator app, not App Store distribution and has no physical-device QA claim. Users sign/install on their own Mac or Windows computer with AltServer and their own Apple ID; free profiles require renewal after seven days. Follow the official AltStore instructions linked in the app. No Apple account credentials are requested by this website or exported to CI. The development Mac ZIP is explicitly not notarized; existing Gatekeeper checks are unchanged.
