## [2.17.5] - 2026-12-29

### Features

- *(tasks)* Track catalog snapshot and closed-catalog semantic linking SSE stages in AI task extraction progress and display v3 subtask counts and link hints (#131)

## [2.17.1] - 2026-12-27

### Miscellaneous Tasks

- *(icons)* Synchronize all native platform launcher icons (Android, iOS, macOS, Linux) and web icons with the locked Annotations L1 cube logo (#129)

## [2.17.0] - 2026-12-27

### Features

- *(ui)* Upgrade `asodya_ui` to `v0.6.0` enforcing `AS3.CHROME.MATRIX.01` across Mobile (`56px`, 2-element top bar, `288px` drawer), Tablet (`56px`, 2-element top bar, `300px` drawer), and Desktop (`64px` public top bar with zero burger; minimal `56px` workspace top bar with collapsible sidebar and inline bottom-left account panel)

## [2.16.0] - 2026-12-27

### Features

- *(ui)* Adopt `asodya_ui` `v0.5.0` with locked `L1` Extruded Asodya Cube `Annotations` branding across app chrome and web favicons (`AS3.LOGO.DETERMINISTIC.v2`), separated `AsodyaLanguageSelector` (`EN` / `PT` / `TH`) and Sun/Moon `AsodyaThemeToggle` controls (`AS3.CHROME.CONTROLS.01`), and clean mobile drawer navigation

### Bug Fixes

- *(hygiene)* Replace machine-specific temporary paths in tests with portable system-temp and environment-configured paths

## [2.15.1] - 2026-12-27

### Bug Fixes

- *(ui)* Declutter mobile top bars, organize landing nav, keep single hero CTA, and retain workspace sidebar links (#123)

### Miscellaneous Tasks

- *(gitflow)* Synchronize development with Annotations v2.15.0
- *(gitflow)* Synchronize feature line with Annotations v2.15.0

## [2.15.0] - 2026-12-26

### Features

- *(v3)* Align Annotations chrome, locked icon, tasks_api drafts, and legal consent gate (#121)

### Bug Fixes

- *(v3)* Pin asodya_ui v0.1.0, scope brand test, and update 4 palette goldens (#121)

### Miscellaneous Tasks

- *(gitflow)* Synchronize development with Annotations v2.14.0
- *(gitflow)* Synchronize feature line with Annotations v2.14.0
- *(gitflow)* Promote feature/main to development for v2.15.0

## [2.14.0] - 2026-12-26

### Web

- *(my-notes)* Replace dense raw provenance lines on My notes rows with compact icon metadata, aligned revision and visibility badges, and an expandable inline Details drawer for Note history and Cloud copy (#120).

## [2.13.3] - 2026-12-24

### Installed apps

- *(voice)* Create the native audio cache on first use so fresh installations can record and play voice notes.

## [2.13.2] - 2026-12-23

### Android

- *(voice)* Tap a recording to play it. Close the player to stop listening and keep the attachment. Switching clips starts the new one from the beginning.
- *(voice)* Dismiss idle playback controls when editing elsewhere. Opening a note and restoring selections no longer bring up the player.

## [2.13.1] - 2026-12-23

### Web and packaging

- *(downloads)* Use the verified macOS disk image for web downloads and keep ZIP access for existing clients.
- *(macos)* Package and verify the drag-and-drop installer alongside the ZIP. Installed apps remain on 2.13.0 build 79.

## [2.13.0] - 2026-12-23

### Features

- *(voice)* Add cross-platform audio capture, playback and timed captions
- *(notes)* Integrate dictation and editable voice transcripts into notes

## [2.12.0] - 2026-12-20

### Features

- *(publication)* Add explicit Update published action in Web My Notes (list and grid), Web Note Editor, and installed Workspace menus/dialogs to update published snapshots in place without unpublishing first
- *(publication)* Fetch fresh saved revision IDs after flushing edits and preserve previously published representations and language via `publicationUpdatePayload`

## [2.11.3] - 2026-12-20

### Bug Fixes

- *(web)* Disable pointer events and native selection callout on Flutter's hidden `.flt-text-editing` DOM textarea so iPadOS Safari taps and selections hit the canvas directly
- *(paper)* Allow `text-block-editor-pos` hit-testing and borders to grow with multi-line text, move corner resize handles outside text bounds, disable `detectWordBoundary` on touch, fix `_PaperScaleGestureRecognizer` single-finger handling inside open text, and place initial cursor before `revealBlock()`

## [2.11.2] - 2026-12-20

### Bug Fixes

- *(auth)* Wait for delayed `csrf` cookie after `/apps/api/v1/exchange` and skip racing boot check on `/sync`
- *(downloads)* Load macOS, iPad, and iPhone release metadata dynamically from `/downloads/macos` and `/downloads/ios`
- *(paper)* Resolve iPadOS Safari typing, virtual keyboard focus/resize, Apple Pencil pressure/cancel, and Instant room IME issues

## [2.11.1] - 2026-12-19

### Features

- *(version)* Inject ICT ISO-8601 deployed_at into Web version.json and derive BUILD_NAME from pubspec.yaml (Rule 29)
- *(footer)* Format footer version as single line v{version} · YYYY-MM-DD HH:mm:ss ICT with zero prefixes or labels (Rule 29)

## [2.11.0] - 2026-12-19

### Refactoring

- *(api)* Remove /me/ from operational resource routes across services, adapters, and tests (#105)
- *(api)* Move public discovery API reads to /public/notes, /public/authors, and /public/projects (#105)
- *(api)* Update Reports calls to GET /projects/{project}/reports?readable=true and POST /projects/{project}/items, and Certifications summary to /apps/certifications/v1/quizzes/{id}/summary (#105)
- *(routing)* Move public reader route from /v1/notes/:id to /v1/public/notes/:id and move owner notes/tasks routes to /v1/notes and /v1/tasks (#105)

### Bug Fixes

- *(auth)* Redirect logout from /v1/notes and /v1/tasks back to /v1/home (#105)
- *(share)* Build public reader QR URLs using /v1/public/notes/{id} (#105)

## [2.10.3] - 2026-12-16

### 🐛 Bug Fixes

- *(downloads)* Wrap Thai platform descriptions (#54)
- *(downloads)* Show real per-system installation methods (#54)

### ⚙️ Miscellaneous Tasks

- *(gitflow)* Synchronize development with v2.10.2
- *(gitflow)* Synchronize feature line with v2.10.2

## [2.10.2] - 2026-12-15

### 🐛 Bug Fixes

- *(downloads)* Expose verified per-system installation methods (#54)
- *(apple)* Prioritize native login and separate device downloads (#54)

### ⚙️ Miscellaneous Tasks

- *(gitflow)* Synchronize development with v2.10.1
- *(gitflow)* Synchronize feature line with v2.10.1

## [2.10.1] - 2026-12-15

### 🐛 Bug Fixes

- *(apple)* Unblock native archives and verify Keychain bridge (#54)

### 🧪 Testing

- *(apple)* Verify OS login launch and preserve simulator packages (#54)

## 2.9.2: Edit CSV and Excel attachments in ChartTablePage on Linux and Web

- Add lenient raw matrix loading (`ChartTableDraft.fromRawMatrix` and `ReportsXlsxData.readRawSheets`), RFC 4180 CSV serialization (`encodeCsvBytes`), and minimal OOXML `.xlsx` workbook encoding (`ReportsXlsxData.encodeWorkbook`) so messy or unprepared CSV and `.xlsx` attachments open cleanly and round-trip with preserved sheets.
- Reuse `ChartTablePage` via `showAttachmentTableEditorPage` with read-only attachment titles, `Save` action, and in-place replacement via `AttachmentHandler.replaceAttachmentBytes`.
- Expose `Edit table` (`Key('card-bar-edit-table')` and `Key('card-edit-table')`) on `csv_table` and `.xlsx` `file_card` attachments on Linux and Web only, keeping Android and the Web Add menu unchanged.

## 2.9.1: Cross-device auto-sync, in-place conflict resolution, and Delete everywhere

- Sync `auto_sync_enabled` across Linux, Android, and Web via `PATCH /me/notes/{id}/auto-sync`, SQLite schema version 11 persistence, `pullAccountNotes` state propagation, and bidirectional open-note polling and lifecycle checks in `NoteEditorPage`.
- Resolve `409 Conflict` sync collisions in place without creating duplicate conflict copies, adding `SyncConflictPolicy` (`mostRecent` default, `ask`, `overrideCloud`, `pullCloud`), `Preferences` persistence, and `showSyncConflictDialog` with a remember choice option.
- Replace the top-bar auto-sync pill with the interactive corner Sync Status pill (`EditorSyncStatusPill` and `SyncStatusPanel`) across Draw and Typed editors, opening a desktop popover or mobile bottom sheet with status summary, Sync now, Auto-sync, conflict policy selection, and Delete everywhere.
- Fix Delete everywhere across `NoteSyncService`, `WorkspaceHandler`, `MyNotesService`, `WebCloudNoteStore`, and `NoteEditorPage` with `409` revision retry, `404` tolerance, paired Typed cleanup, `dispose()` safety, and full-sweep remote delete propagation.

## 2.9.0: Tasks workspace, A2 paper modes, opt-in auto-sync, and workspace pagination

- Add `TaskStatus` (`open`, `in_progress`, `completed`, `cancelled`), paginated task queries (`listOwnTaskPage`), confirmed task deletion (`deleteTask`), 4-status styling in `TaskCardView`, 4-status editing and deletion in `TaskDialog`, and the `"Open full tasks screen"` picker bridge across Web, Linux, and Android.
- Add the responsive `TasksWorkspacePage` (`/v1/tasks` on Linux/Android, `/v1/me/tasks` on Web) with split master-detail on desktop, bottom-sheet editing on mobile, text search, status filter chips, cursor pagination, and workspace/top-bar entry points.
- Add three lossless paper layout modes (`infinite`, `a2Vertical`, and `a2Horizontal`) with ISO 216 A2 geometry (`a2PageHeight`, `a2PageCount`), `Preferences` persistence, docked `_PaperA2Pager`, keyboard and swipe page stepping, and identical PDF export across all modes.
- Add opt-in per-note automatic cloud sync (`Preferences.autoSyncNoteIds`, OFF by default) for signed-in Linux and Android apps after first sync, with 2s debounced silent sync on autosave completion, editor pill/menu controls, mobile options switch, and Workspace menu/badge.
- Add paginated Workspace note lists (`WorkspaceHandler` and `_WorkspacePaginationBar`, 12 items on desktop / 10 on phone) and guard `_pullUpdate` title synchronization when summary items omit the `title` key.

## 2.8.8: Interactive column width and row height resizing for CSV tables

- Validate optional sparse `column_widths` (48 to 800) and `row_heights` (22 to 400) maps on `csv_table` cards across `note-original`, `note-typed`, and `instant-room` schemas, and expose `columnWidths` and `rowHeights` on `CsvTableCard`.
- Add shared `CsvTableLayout` geometry and update `CardLayout`, `AttachmentCache`, and `PdfExportMapper` to render variable column widths, variable wrapped row heights, live drag previews, and clamped wheel scroll bounds across Web, Linux, and Android.
- Add `AttachmentHandler` resize, auto-fit, and reset commands backed by undo and redo history, interactive `CsvTableResizeOverlay` column and row dividers with double-tap auto-fit and live pixel pill, `CardBar` and `CardMenu` controls, and the `CsvTableSizesDialog` editor.

## 2.8.7: Cross-device note rename, Web cache refresh, and pre-flush editor commits

- Upload trimmed note titles and explicit empty-title clears in `NoteSyncService` across `POST`, `PUT`, `PATCH`, and Typed sync payloads, and pull title-only updates and cleared cloud titles on other devices.
- Send optional `metadata.title` in `MyNotesService.putNoteRepresentation` so combined Web document and title edits save atomically in one `PUT`, keeping title-only edits on `PATCH`.
- Always refresh non-conflicting cloud notes from the server when opening in Web `NoteEditorPage`, evict 404 cached entries, and expire refused (`401`/`403`) Web sessions cleanly via `AccountService.expireIfCurrent`.
- Add `PaperHandler.flushAll()` with pre-flush callbacks for `TypedNoteHandler.commit` and `TextHandler` pending composition so edits within the debounce window flush before Sync, Back, Export, Study Source, Publish, and Dispose.

## 2.8.6: Quiz preparation loading modal and cross-app Certifications handoff (#51)

- Add an active animated loading state (`Preparing...` with spinner) to the editor `Prepare quiz` / `Continue quiz` toolbar control (`editor-prepare-quiz`) across desktop and mobile while preventing duplicate submissions.
- Add the non-dismissible-while-loading modal handoff dialog (`QuizHandoffDialog`) transitioning cleanly between preparing, concluded (`Open in Certifications` action + close control), and error recovery states across Web, Linux, and Android.
- Route study handoff through `CertificationsHandoffLauncher`: canonical `/v1/studies/{uuid}` on Web, `asodya-certifications://open/v1/studies/{uuid}` on Linux when `com.asodya.certifications.desktop` is registered (`xdg-mime`), and package-targeted Android `MethodChannel` (`com.asodya.annotations/certifications_handoff`) with `com.asodya.certifications`, falling back cleanly to browser continuation when the native receiver is absent.
- Enforce canonical UUID validation on study IDs (`isCanonicalStudyId`) and async owner scope rechecks (`isCurrent`) across handoff probes before dispatching or arming return-to-note study reads.

## 2.8.5: Fix Web Krilla PDF WASM call for Ask Cortex and export

- Replace unsafe JS `callMethod('apply', ...)` invocation in `krilla_pdf_web.dart` with typed `dart:js_interop` extension calls (`wasmAlloc`, `wasmFree`, `wasmRenderPdf`) so `dart2js` passes all six arguments to `asodya_krilla_wasm_render_pdf` on Web.
- Validate WASM magic bytes and support both root-relative and relative `assets/` paths when loading `pdf_krilla.wasm` from deep routes such as `/v1/me/notes/<id>`.
- Fixes Web Ask Cortex snapshot preparation and PDF export for text-only, ink, and empty notes without inline images or file cards.

## 2.8.4: Responsive Ask Cortex workspace across Web, Linux, and Android

- Redesign the Ask Cortex workspace (`AskCortexWebView`) with a two-pane desktop layout (`Context & sources` and primary workspace), compact progressive disclosures on narrow screens, left-aligned 20px note resource checkboxes, clickable file upload card, and collapsible options.
- Enable the redesigned workspace across Web (`apps/cloud`), Linux, and Android (`apps/local`): Web integrates inside `PageShell` (`automaticallyImplyLeading: false`) with contextual back navigation and clickable `My notes` breadcrumb, while Linux and Android render inside native `Scaffold` without Web top bars or breadcrumbs.
- Support state-driven workspace views (preparing, active processing with locked sources, interrupted upload recovery, private draft review with `Copy`, `Discard`, and `Insert into note`, compact inserted and discarded completion cards, and external file mode with `Content type` selector).
- Preserve all existing content-job service logic, temporary input rules, consent gating, SHA-256 identity, durable resume, SSE streaming, duplicate-insertion protection, and owner session fencing.

## 2.8.3: Fix Web attachment upload, charts, task cards, and keyboard clipboard

- Send `purpose: 'attachment'`, sanitized filename and media type, and matching `PUT /me/files/{id}/content` content-type in `MyNotesService.uploadAttachment` so saving Web notes with imported images or files succeeds cleanly.
- Prefer byte imports over path imports in `AttachmentHandler` when `bytes` are present.
- Ensure Reports embeds resolve `_reportsSourceFor` directly in `NoteEditorPage` when creating or adding Reports cards.
- Omit `content-type: application/json` from bodyless `ApiAdapter` requests so `GET /me/tasks` and `GET /me/tasks/{id}` avoid unnecessary CORS preflights.
- Fix Web keyboard copy, cut, and paste (`Ctrl+C`/`Cmd+C`, `Ctrl+X`/`Cmd+X`, `Ctrl+V`/`Cmd+V`): yield `SelectionHandler.key` while a text block has focus, preserve internal copy state when Web `clipboard-read` is denied, fix `Delta.concat` rich paste in `GuardedQuillController`, and wire a DOM `paste` listener in `PaperScreen`.

## 2.8.2: Route Web editor owner requests through credentialed browser client

- Expose `AccountService.httpClient` and update `_ownerHttpClient` in `NoteEditorPage` (plus `App` `ContentJobReviewAccess` fallback) to wrap the cookie-backed browser HTTP client instead of uncredentialed `service.api.client`.
- Fixes HTTP 401 failures on Web editor owner actions including Prepare quiz (`readNoteSourceCatalog`), task cards, Reports cards, Ask Cortex, and export hydration while keeping `x-csrf-token` on mutations.

## 2.8.1: Fix Annotations Web Sign in app context key

- Build Annotations Web with the canonical `auth_apps` `appContextFernetKey` and enforce a non-secret SHA-256 verification guard in `scripts/build_cloudflare.sh` so browser Sign in lands directly on `auth.asodya.com/login` and returns to `My notes`.

## 2.8.0: Web workspace redesign and full browser note editor

- Redesign Web `My notes` into a 3-region desktop workspace (global search top bar with `Cmd/Ctrl+K`, persistent left sidebar with `My notes`, `Notes`, `Instant`, `Tags`, `Groups`, `Published`, and real cloud sync status, and fluid main area with summary cards, sort, List/Grid toggle, and aligned 4-region note rows).
- Enable full note authoring and editing on Web (`apps/cloud`) with `platform: 'web'` provenance, `Groups` (`/me/projects`) management, tags, `If-Match` optimistic locking conflict recovery, Web PDF export download, Ask Cortex support, and Original/Typed note editing.

## 2.7.5: Restore installed build configuration defines for native sign-in

- Include the required `APP_CONTEXT_KEY`, `BUILD_NAME`, `BUILD_TIMESTAMP`, and production `DEVELOPMENT_MODE` build defines in the released Linux x64 and Android APK artifacts so fresh native sign-in handoff works cleanly.

## 2.7.4: Keep active text box resize handles mounted during multi-frame drags

- Keep `TextBlockLayer` resize handle slots keyed and fixed across rebuilds so multi-frame corner drags keep their gesture recognizer attached through release and commit cleanly.

## 2.7.3: Sync fallback, My notes and footer redesign, and canvas UX improvements

- Ignore stale unsynced Typed companion notes in `syncTarget` when their source revision is behind the Original note so Original edits always sync cleanly.
- Clip paper canvas layers and frame `NoteReader` inside an opaque rounded border so sheets, ink, and embedded cards never spill over the top bar or footer.
- Redesign `/v1/me/notes` with summary stats, filter pills, search, surface cards, and 10-per-page pagination; hide landing tabs inside My notes, add a clean header card with back navigation, and simplify the footer to brand, build version, and five essential links.
- Add a Copy action to Ask Cortex answer drafts, sanitize plain-text paste inside open text blocks, search downward for free space when pasting onto an occupied page, show corner resize handles on active text blocks, and fix Draw mode Select touch lasso and tap selection.

## 2.7.2: Note editor top bar cleanup, Ask Cortex SSE auto-reconnect, and Insert fix

- Remove the redundant Sync button and device status chip from the note editor top bar while keeping one clean Sync action inside the overflow menu.
- Automatically reconnect interrupted Ask Cortex SSE streams with bounded backoff when the backend job is still running instead of failing immediately with a progress error.
- Keep open note scope guards valid across autosave refreshes, sanitize markup and control characters before inserting Ask Cortex answers, keep long job identifiers within schema bounds, scroll inserted answers into view, and provide a Back to note action after insertion.

## 2.7.1: Ask Cortex prompt cleanup, published reader fix, and My notes browser access

- Remove instruction-style wrapper text from Ask Cortex requests and clear stale starting status text when an error occurs or the user edits the question or attachments.
- Preserve restricted report, task, and quiz identifiers on published note payloads and decode representations using their declared schema version so published notes open without load errors.
- Add an explicit Sync control and status indicator in the note editor, separate from Publish.
- Show My notes in signed-in browser navigation, probe `/user/info/v1/` even when JS cookies omit `csrf`, and upgrade MyNotePage with responsive sizing, in-browser attachment previews, and explicit file retry controls.

## 2.7.0: UI/UX redesign and Ask Cortex fix

- Fix Ask Cortex lifecycle deadlocks after failed file validation, upload, or cleanup so users keep their question text, can remove or replace individual files, and can submit subsequent requests without getting stuck.
- Add a two-pane desktop Ask Cortex workspace on wide displays while keeping mobile layouts compact.
- Redesign chart creation into a wide Chart Studio on desktop with custom-paint visual chart-type tiles and live preview, while preserving staged 320dp mobile charting and adding clean spacing above compact chart bodies.
- Use distinct Spectrum 2 icons for Add report, Create chart, and Insert table in the editor Add menu.
- Simplify the note editor top toolbar into one row and move secondary actions into a styled three-dot overflow menu.

## 2.6.10: Chart presentation options

- Add chart presentation settings for axis titles, legend visibility, persistent value labels, value format, decimal places, and series theme colors through immutable v2 chart templates.
- Keep published v1 chart contracts immutable and preserve source rows, data types, and legacy chart bindings.
- Update reports_view to v0.3.3 to render configured chart presentation options cleanly across wide and 320dp layouts.

## 2.6.9 — Installed copy-job controls

- Retry and Cancel stay clickable above selected-card controls when a file import fails.
- Preserve note contents, the selected resource and normal drawing while the transient copy job is handled.
- Linux and Android patch; browser remains 2.6.8.

## 2.6.8 — Browser resource actions

- The private browser reader lists original filenames and links with concise Download/Open controls in both Original and Typed views.
- File identity becomes visible before a slow PDF preview; reading and opening preserve the note and owned source attachments.
- Source includes the reviewed Retry/Cancel control stacking repair for the following native patch; installed channels remain 2.6.7 until that separate activation.

## 2.6.7 — installed apps

- Keep selected Link/File actions visible and clickable above neighboring live cards, preserving canvas ink and existing drawing, selection and lock behavior.
- Include the selected-language visitor date formatting released in browser2.6.6.

## 2.6.6 — browser

- Format Instant visitor dates in the selected English, Brazilian Portuguese or Thai language while preserving device timezone and the 24-hour clock.

## 2.6.5 — installed apps

- Let explicit embedded Task, report and quiz controls work in Draw Select. Keep pen, eraser, shapes and active point editing on the canvas surface.
- Suppress embedded navigation whenever the page is locked, including when the optional toolbar-lock preference is off.

## 2.6.4 — installed apps

- Keep visitor history usable at 320dp in Portuguese with a scrolling body, fixed accessible Close/pager controls and a flexible page counter. Browser already carries this repair in2.6.3.
- Show private Q&A job status once, preserve Resume guidance and record only safe stream failure categories/status codes. Account changes remove only the expired private job route.
- Retain regression coverage for repeated chart/task page pinches and real line-chart content.

## 2.5.1

- Generate a validated temporary note PDF without requiring UI preview pages, fixing real installed Ask Cortex submission. Preserve TXT/CSV resource MIME and expose them in the native picker.
- Shorten action labels, retain privacy/recovery guidance beside controls, and make report magnifier controls fit narrow English/Portuguese screens.
- Hide inert report controls during PDF capture while preserving the exact chart/header geometry and ink alignment.

## 2.5.0

- Ask Cortex about an installed owner note through explicit temporary PDF-view/context consent and selected resources, with durable same-job retries and a private answer draft. This does not sync, publish or add the source to Cortex memory.
- Sync a pending linked Typed representation through its one logical workspace row, preserving the Original and same cloud note identity; label Original/Typed views accurately.
- Preserve report/task logical layout under page zoom, expose separate bounded report-content magnification, and retain pending ordinary Instant views across redacted route tracking.

## 2.4.2

- Compact the spreadsheet toolbar, expose the full selected value, preserve selected text formatting and make every color swatch visible in dark mode.
- Expose Group/Ungroup directly in Draw Select as well as Type mode.
- Privately associate existing current-generation Instant view events for creator-only visitor history; no new tracking events or visitor identifiers.

## 2.4.1

- Fix direct point dragging in Draw Select; label Group visibly and keep synthetic release positions out of freehand samples.
- Present explicitly linked Original/Typed representations as one logical workspace note, with view switching, legacy organization and recoverable alternate records preserved. Keep image/file resources in accepted formal output.
- Refine Linux spreadsheet hierarchy/grid, find free insertion space, offer explicit recovery for overlapping expansion, and identify invalid cells without losing the draft.

## 2.4.0 — 2026-12-10

- Preserve live report date filters through opt-in Original3 and Typed2 formats, existing Reports queries, sync, reopen and PDF. Retain immutable older schemas/defaults and prevent old-client content downgrade.
- Add explicit recognition run language plus per-segment, selected and all review languages, independent manual translation targets/text, and durable opt-in feedback2 metadata with unchanged model/run provenance and retry IDs. No automatic translation or model training is claimed.
- Capture report cards for PDF at their actual saved geometry using the same preview renderer; preserve chart and ink alignment, private export notices, and period/size image identity.
- Reject percentage suffixes in number-typed chart cells while percentage types retain0.25 semantics for25%.

## 2.3.1 — 2026-12-10

- Keep local recognition output on the registered Typed-v1 contract independently of an Original-v2 table note used as input. Registration retains the actual Original version; existing v1 inputs and durable result retry remain compatible. Validate both input versions and structured Typed output.

## 2.3.0 — 2026-12-10

- Linux adds a normal-menu standalone spreadsheet, cell/row/column selection and types, insert/delete operations, CSV/Excel import, and cell/row/column bold, italic and text color. Reopen preserves styles and percentage/date semantics; saved tables can feed chart creation. Keep the quick chart popup and its explicit full editor, chart preview/insert, and Android file-based flow.
- Persist standalone tables in opt-in note-original v2; v1 remains immutable/default, and the API rejects old-client downgrades. Add canvas/browser rendering, PDF tables and actual PDF bold/italic font faces. Failed local saves retain the grid and stable table identity for retry.
- Authenticated Instant managers can inspect existing visitor history; anonymous rooms cannot be claimed. Show unavailable departure/duration explicitly instead of inventing data. Pin room operations/files/polling to their original lifetime so a replaced room is not silently adopted.
- Native GTK keyboard, type/format/structure changes, SQLite save/reopen and visual capture passed; production schema/readback and released-artifact evidence are recorded in the acceptance tracker. Recognition/translation language controls and wider original workflow acceptance remain separate work.

## 2.2.27 — 2026-12-10

- Ordinary users create personal charts in the dedicated Annotations destination automatically. Only administrators choose a destination. Backend role and ownership checks protect custom/system destinations and existing receipts.
- Keep public report browsing unchanged. Full standalone spreadsheet and end-to-end multi-device ink acceptance remain tracked separately.

## 2.2.26 — 2026-12-10

- Keep committed Linux ink above live embedded cards and preserve drawing input across them.
- Match handwriting feedback to the existing sample-column wire contract; retry older invalid envelopes with the same decision ID. Preserve adjacent edits and distinguish server receipt from the local Typed-note save.
- Refine visual and typed/transcript PDFs, keep attachment previews together, resolve original filenames and disambiguate archive names. Retain note-v1 content contracts.
- Validate real GTK keyboard review against the authenticated public backend and training intake using an isolated synthetic fixture; no training approval or training run.

## 2.2.25

- Chart creation keeps the quick popup. Linux adds an explicit full editor with editable source cells, numbered rows, lettered columns, column types, scrolling and keyboard navigation. Draft percentages and dates retain their editing semantics when reopened (#78, #91).
- Android and Linux can import CSV/Excel directly in chart creation. Android keeps the quick flow and has no manual grid controls (#93).
- Preview the saved chart before inserting it; a failed preview retries the original chart without creating another one. Thirteen immutable Reports templates cover fundamental bar, line, area, pie, doughnut, scatter, histogram and combination charts (#92).
- The Reports engine now applies the chosen chart template and recovers valid pre-upgrade chart bindings. Persisted note v1 stays unchanged. Standalone formatted tables, row/cell formatting and advanced chart controls remain separate work.

## 2.2.24

- Focus fills the screen with the canvas and groups Exit Focus and Lock on the left. Lock keeps the current writing configuration and blocks navigation, including keyboard and system back. Editing toolbar and corner controls are included by default, with an input settings option (#97, #98).
- The floating lock can move only in normal, unlocked mode. Its location survives reopening and is restored after Focus (#99).
- Pen and shape buttons show their remembered ink color (#94).
- Linux updates show downloaded bytes, percentage when the size is known, and verification, extraction, installation and restart stages. Invalid size or checksum stops installation (#95).

## 2.2.23

- Report period selection uses the loaded dataset metadata, including date filters supplied by the preview. Empty dataset dates fall back to the report period (#80).

## 2.2.22

- Handwriting review keeps the original model prediction apart from corrected text across repeated corrections, saved drafts and feedback retries. Confirmed corrections remain the training label. Older corrected drafts that lost their prediction show it as unavailable; their feedback uses an empty suggestion rather than inventing a prediction (#96).
- Report and chart actions have distinct labels and icons. The report discovery screen uses the loaded preview's source and reporting period when available (#80, #91).

## 2.2.21

- Add report opens a dedicated discovery screen on Linux and Android, with search, project and data tier filters, pagination, readable source selection, report information and a preview. The compact picker links to it.
- A custom period uses an explicitly identified snapshot that keeps the selected values and does not refresh. Live insertion uses all available dates. Existing note schema v1 remains unchanged (#80).

## 2.2.20

- Embedded report cards show the dataset title and its period, using the report period when needed. Large live tables and horizontal bar charts open quickly with a bounded preview and access to the full report.

## [2.10.0] - 2026-12-15

### 🚀 Features

- *(apple)* Add hosted delivery checks and native study sender refs #54
- *(apple)* Wire OCR exports and verified platform downloads refs #54

### 🧪 Testing

- *(apple)* Restore clean shared source checks refs #54

## [2.2.19] - 2026-12-10

### 🐛 Bug Fixes

- *(performance)* A Reports chart is drawn again only when its data changes. Before, each edit, scroll and zoom drew every chart of the note again from all its rows. With a large chart on the page, typing and scrolling now stay smooth: on Linux, typing went from 20 of 56 slow frames to none, and scrolling from 30 of 69 to none (#79)

### 🧪 Testing

- *(performance)* An editor benchmark for the installed app (`apps/local/integration_test/editor_perf_test.dart`, run with `flutter drive --profile`). It measures the frames when a note with live cards opens, when the user types, adds a large chart, and types and scrolls with it (#79)

## [2.2.18] - 2026-12-10

### 🐛 Bug Fixes

- *(cards)* An edit of other content of a note does not load the live data again. Typing, drawing, and moving or resizing a card keep the data of the Reports, task and quiz cards. Before, each edit loaded every live card of the note again (on Android, typing three words sent nine task requests) (#90)
- *(cards)* A card loads again when it is new, when its own content changes (for example another task or dataset), or when the Reports connection, account or language changes (#90)
- *(cards)* The live cards load again about every 15 minutes. They keep their data on the page while they load. A snapshot keeps its captured data. A failed refresh keeps the quiz on its card (#90)

### 🚀 Features

- *(reports)* A live Reports card shows **Refresh** and the time of its last update ("Updated 10:42") in its header (#90)

## [2.2.17] - 2026-12-10

### 🐛 Bug Fixes

- *(android)* **Open** on a file, PDF or picture card opens the file in an app of the device. Android opens it in its default app, or shows **Open with** with **Just once** and **Always**. Before, Open did nothing on Android, because the app sent a file link that Android refuses (#89)
- *(android)* When no app on the device opens the file, the app shows "No app on this device opens this card." (#89)
- *(reader)* In the read-only reader, a tap on a picture opens it, like a tap on a file card (#89)

## [2.2.16] - 2026-12-09

### 🐛 Bug Fixes

- *(cards)* **Open** on a task card opens the task in a dialog with its title, status, due date and description. With the owner's session, **Edit task** changes the title, description, due date and status, and **Mark as completed** or **Mark as to do** changes the status. The card shows the saved task at once. Without the owner's session, the dialog only shows the task. Before, the button was a status chip, and a press on it selected the card (#88)
- *(cards)* The status of a task card is a label (**To do** or **Completed**), not a button (#88)
- *(cards)* A press on a button of an embedded card (task, quiz or Reports) goes only to that button. Before, the page also took the press, so the card became selected or moved (#88)
- *(links)* A tap on a link card selects it and does not open the link. **Open** and **Edit link** show next to the selected card for a mouse or a pen, and in the touch menu for touch. Before, a second tap on a selected link opened the link (#88)
- *(links)* **Edit link** shows the current link and title. A changed title stays, and an empty title removes it. A new link with an unchanged title takes the title of its page (#88)
- *(editor)* The touch menu and the card buttons show centered on the selection, not centered on the page (#88)

## [2.2.15] - 2026-12-09

### 🚀 Features

- *(web)* A synced note opens and reads in the browser. A row of My notes opens a read-only reader of the note with its handwriting, drawings, typed text, images, tables, links, files, tasks, quizzes and Reports cards. A note with Original and Typed opens on its main view, with a switch. Reports data is kept only while the page is open (#86)

### 🐛 Bug Fixes

- *(web)* My notes shows every note of the account, not only the first page (#86)

## [2.2.14] - 2026-12-09

### 🐛 Bug Fixes

- *(sync)* A note synced on one device comes to the other installed apps of the same account. When the signed-in note list opens, the app brings the account's cloud notes that this device does not hold, with their files, private notes included. An unchanged copy takes a newer cloud version; a copy changed on this device keeps its change until the next explicit sync. A note open in an editor is never replaced (#85)
- *(sync)* A synced note removed from this device stays removed here; the cloud copy and the other devices do not change (#85)

## [2.2.13] - 2026-12-09

### 🐛 Bug Fixes

- *(instant)* **Open or create room** on the expired notice opens a new room under the same code. Before, it went back to the code page, and the same code showed the expired notice again (a loop). Needs annotations_api v2.3.1 (#84)
- *(instant)* The code page refuses a code that the server would refuse and shows the rule: only A to Z, 0 to 9, hyphens or underscores. A pasted room link gives its code. Before, such codes showed "This content could not be loaded" (#84)

## [2.2.12] - 2026-12-09

### 🐛 Bug Fixes

- *(phone)* An inserted Reports card is tall enough for its chart. The height comes from the verified 240 px embed chart plus the card text at the page's fit-width zoom, on the 8-unit grid and not below 544 units (#77)

## [2.2.11] - 2026-12-09

### 🚀 Features

- *(reports)* A Reports card that needs sign-in or permission shows **Open in Reports**, which opens the report's canonical address in the browser. Public projections show no link (#76)

## [2.2.10] - 2026-12-09

### 🐛 Bug Fixes

- *(account)* Send the application as `app_id` in the web session exchange and the installed-app handoff exchange, the gateway field name (gateway v1.5.1) (#75)

## [2.2.9] - 2026-12-09

### 🐛 Bug Fixes

- *(account)* Bind the account to the user UUID that the gateway sends as `x-uuid`, not to the integer gateway id. Reports cards no longer show "Sign in" to a signed-in user (#74)
- *(account)* Move notes, server file links, transcription drafts and queued transcription work that earlier builds bound to the integer id to the user UUID on the next online check (#74)
- *(reports)* Read `user_uuid_id` from Reports `GET /me` (Reports v3.3.0) (#74)

## [2.2.8] - 2026-12-08

### 🐛 Bug Fixes

- *(transcription)* Choose handwriting on a read-only view of the real page: each handwriting part is marked and numbered in reading order, with Select all and Clear; shapes, text and cards are not offered
- *(transcription)* Check the chosen parts and the model before Convert; the default model loads by itself
- *(transcription)* Show the real conversion stages, name the cause of a failure, and offer Try again and Back to selection; Back ends an unfinished run but keeps a recognized result that waits to be sent
- *(transcription)* Mark the source of each passage on the page during review

## [2.2.7] - 2026-12-08

### 🐛 Bug Fixes

- *(ui)* Place a new task card, picture, file or link next to the handwriting at its start place instead of on top of it, and keep it clear of the wrapped part of other task cards
- *(ui)* Make a task card fill its frame, so the move outline and the overlap rules match the visible card
- *(ui)* Reject a drag or an arrow-key move that would put a wrapped task card over another object

## [2.2.6] - 2026-12-08

### 🐛 Bug Fixes

- *(sync)* Upload the images and files of a note before its first sync and send their server ids, so sync and publish no longer fail with 422 on Linux and Android; each file uploads once per account and a lost server file uploads again
- *(sync)* Map server files back to local files in a conflict copy and download the files this device does not hold
- *(workspace)* Show Published next to the sync state, give Unpublish an icon, and say why a sync or publish failed
- *(reader)* Show the images of a published note from the public media route instead of a grey placeholder

## [2.2.5] - 2026-12-08

### 🐛 Bug Fixes

- *(ui)* Show every app message as the design toast, so the Prepare quiz, task and Reports messages are visible on the phone editor instead of white text on a transparent bar
- *(ui)* Use the Folder icon for Project and the Education icon for Prepare quiz, and name the phone layout button "Toolbar and page options"
- *(ui)* Title the phone Undo and Redo card Edit, not Add

## [2.2.4] - 2026-12-08

### 🐛 Bug Fixes

- *(transcription)* Allow opening transcription and content jobs on unsynced signed-in notes (`note.accountId == null`), surface autosave failures cleanly, and send `transcription_run_id` when syncing transcribed Typed notes
- *(linux)* Bundle resolved `libonnxruntime.so` with Linux desktop bundles so local handwriting OCR runs without external libraries
- *(reports)* Pass installed owner identity for unsynced notes, fall back to guest showcase for public report embeds, filter unreadable datasets from search picker, and hydrate snapshot `visualTemplate` bindings
- *(tasks)* Support loading and exporting task and quiz cards on signed-in unsynced local notes

## [2.2.3] - 2026-12-08

### 🐛 Bug Fixes

- *(landing)* Remove direct GitHub APK fallback on error so downloads always use Asodya API release metadata and stream endpoints with visible release version
- *(paper)* Repaint image and preview cards automatically on decode via `filesVersion`, draw visual loading bars on pending image cards and copy jobs, reveal newly placed cards in the viewport, and normalize bare domain links with inline validation
- *(editor)* Add inline note title editing (`editor-note-title`), deduplicate the Project vs Quiz toolbar icons, allow Reports/Task cards/Charts on signed-in local unassigned notes, keep `AddMenu` accessible in Draw mode, and open selected link cards on click
- *(stylus)* Track forwarded pointer IDs per pointer in `SelectionHandler` and recover orphaned stylus pointers in `DrawHandler` so Linux pen input does not lock after palm/pointer transitions
- *(mobile)* Add touch long-press empty-canvas menu (`Paste` and `Select all`) plus Google Docs style font size decrease/increase buttons (`-`/`+`) in `TextTools`

### 🚀 Features

- *(linux)* Add in-app Linux update check and SHA-256 verified self-updater button in the Workspace bar

## [2.2.2] - 2026-12-08

### 🐛 Bug Fixes

- *(landing)* Keep the Linux `install.sh` command active regardless of API availability and fall back to the GitHub Releases Android APK download URL when the API download service returns an error

## [2.2.1] - 2026-12-08

### 🐛 Bug Fixes

- *(landing)* Replace the Linux archive download button and filename on Landing and Download pages with the copyable `curl -fsSL https://annotations.asodya.com/install.sh | bash` command and `Copy command` action

## [2.2.0] - 2026-12-07

### 🚀 Features

- *(phone)* Enable full non-handwriting Paper authoring on phone (`PlatformProfile.phone`): enable text blocks, Reports embeds/charts, Task cards, file/link attachments, Paper backgrounds, and placement controls while excluding handwriting, pens, erasers, and transcription controls
- *(phone)* Use phone-proportioned card frames (`880x544` Reports cards matching `16:10`, `880x288` Task cards centered on 1000-unit Paper) and responsive viewport-clamped Report and Task dialogs without overflow on `360px` screens

## [2.1.1] - 2026-12-07

### 🐛 Bug Fixes

- *(web)* Disable Flutter's PWA service worker (`--pwa-strategy=none`) and unregister stale service workers on load so browser clients receive new deployments immediately
- *(ui)* Add direct attach-file icon (`mobile-attach-file`) to the compact mobile paper bar, apply compact mobile mode on rotated phones (`shortestSide < 640`), and lift bottom paper overlays above bottom-docked toolbars

## [2.1.0] - 2026-12-07

### 🚀 Features

- *(ocr)* Add native Rust `handwriting_ocr` PP-OCRv5 library with ONNX Runtime dynamic loading, FFI/Web runtime selection, passage decoding, durable access grants, and cloud transcription fallback (#45, #46, #48)
- *(ui)* Add compact mobile Instant top bar opening a full-screen `Options` screen so the writing/drawing canvas stays clear and avoids overlapping scroll controls
- *(workspace)* Allow opening Instant rooms directly from the workspace without signing in, and add direct Project assignment from the note editor

### 🐛 Bug Fixes

- *(android)* Declare `android.permission.INTERNET` and browser `<queries>` intents in the main `AndroidManifest.xml` so release APKs can complete sign-in
- *(web)* Read attachment bytes directly from `XFile` when `kIsWeb` or the picker returns an empty or `content://` path
- *(ui)* Keep `AppDialog` `minWidth` unconstrained below 400 px width and make the note Project picker scrollable

## [2.0.0] - 2026-12-06

### 🚀 Features

- *(telemetry)* Adopt shared tracking with mapped Annotations controls
- *(core)* Add platform profiles and feature availability
- *(core)* Share settings, logs, screen_trail tracking and client errors
- *(domain)* Add lossless versioned note document models (#19)
- *(domain)* Add offline editor placement rules with shared rule fixtures (#20)
- *(domain)* Add one Notes command history with 100 steps and no history in Instant (#21)
- *(domain)* Add the ink model with four brushes, editable nodes, shapes and partial erasing (#22)
- *(editor)* Pin flutter_quill 11.5.0 behind the Annotations text adapter (#23)
- *(domain)* Add the selection and clipboard model for blocks, ink and groups (#24)
- *(dal)* Add the durable local note store with managed attachments and crash recovery (#25)
- *(ui)* Build the Annotations design system with tokens, typography, Spectrum 2 icons and solid surfaces (#18)
- *(canvas)* Build the long paper canvas with zoom and pan, paper backgrounds, hover borders and honest save states (#26)
- *(ui)* Add typed text blocks with the text tools and the type C limit feedback (#27)
- *(ui)* Add Type and Draw modes, the four pens, tool settings and shapes (#28)
- *(ui)* Add Figma-style point and curve editing for drawings and shapes (#29)
- *(ui)* Add the normal and dangerous erasers with live erasing (#30)
- *(ui)* Add the toolbar icons from Spectrum 2 (#31)
- *(ui)* Add the toolbar with docking, floating, collapse and contextual controls (#31)
- *(domain)* Compact samples, item-row autosave and sync operations (#19)
- *(ui)* Selection, move, resize, grouping, clipboard and the Undo notice (#32)
- *(ui)* View lock, finger settings and Focus (#33)
- *(ui)* Attachments and cards for pictures, files, links, websites, YouTube, CSV and PDF (#34)
- *(ui)* Simple typed editor for phones and read-only notes (#35)
- *(domain)* Add manual private sync, publication, deletion scopes, projects/tags, and backup (#37)
- *(dal)* Add public discovery, reader and synced notes adapters (#39)
- *(domain)* Add PDF export mapper for Original and Typed with B13 print rules (#41)
- *(dal)* Add Instant room adapter with revisions, sharing states and expiry (#43)
- *(domain)* Add transcription drafts, typed ordering, and changed-part updates (#46)
- *(dal)* Add optional Cortex content-job adapter with resume (#47)
- *(dal)* Add task card adapter for /me/tasks (#50)
- *(dal)* Add FINAL native handoff sign-in and secure session storage (#36)
- *(ui)* Build the v2 landing pages (#53)
- *(ui)* Add the 43 landing images with their licence manifest (#53)
- *(ui)* Redesign the landing pages after the owner's design review (#53)
- *(#41)* Wire krilla + icu_segmenter PDF backend via FFI and wasm32
- *(#41)* Rename pdf_krilla, add build_pdf_krilla.sh, wire macOS/iOS, remove tracked wasm
- *(domain)* Share Instant room edits per item, with room operations for groups and the page (#44)
- *(domain)* The editor saves through a port; an Instant room shares through it (#44)
- *(domain)* Instant room files for the editor (#44)
- *(ui)* The Instant room page with the shared editor (#44)
- *(ui)* Simple typed controls for an Instant room on phones (#44)
- *(44)* Add QR sharing for active rooms
- Add Reports embed data adapters
- *(reports)* Merge authorized embed adapters (#49)
- *(ui)* Browser account menu, sign-in flow and My notes, work in progress (#38)
- *(ui)* Installed intro, writer workspace and note editor route, work in progress (#38)
- *(ui)* Installed sign-in with the native handoff and match code (#38)
- *(ui)* Sync, publish, unpublish and delete everywhere in the writer workspace (#38)
- *(ui)* Projects and tags for a note from the workspace menu (#38)
- *(ui)* Public browsing, author and project pages and the reader, work in progress (#40)
- *(64)* Link landing notes to public reader
- *(65)* Add local expandable QR sharing
- Reuse canonical QR share control in Instant rooms
- Add Certifications browser continuation adapter
- *(notes)* Prepare and resume selected quiz sources
- *(instant)* Integrate reviewed room editor and sharing fixes (#44)
- *(ui)* Export dialog with print preview, preflight and PDF or ZIP save, work in progress (#42)
- *(export)* Recover print preview WIP
- Add Reports embed data adapters
- *(export)* Embed authorized Reports charts in PDF
- *(notes)* Add saved quiz card on browser return
- *(ui)* Render Reports and task note cards
- *(quiz)* Consume owner summaries in cards and exports
- *(reports)* Add owner-scoped catalog embeds
- *(reports)* Create chart cards from attached tables
- *(reports)* Import bounded xlsx chart sources
- *(notes)* Attach existing tasks to paper cards
- *(notes)* Create task cards from note editor
- Add transcription API and model download core
- Persist mandatory transcription feedback retries (#45)
- *(transcription)* Coordinate durable local runs
- *(transcription)* Add local review flow
- *(notes)* Add explicit content job review
- *(notes)* Reconcile saved prepared quiz on return
- *(study)* Show typed source in editor
- *(ui)* Add copy actions beside QR links
- *(notes)* Compact narrow full writer controls
- *(reports)* Hydrate bound templates in Notes
- *(landing)* Expose verified Android and Linux releases

### 🐛 Bug Fixes

- *(local)* Set the installed app identifier to com.asodya.annotations
- *(local)* Show Annotations as the installed app name
- *(changelog)* Restore released sections after regeneration
- *(privacy)* Exclude Instant content from tracking and error reports (#17)
- *(editor)* Resolve the text engine font family to the package fonts (#59)
- *(ui)* Keep the space limit message readable over short text blocks (#27)
- *(domain)* Place structured blocks on the invisible grid and allow CSV and PDF cards in Instant (#20)
- *(ui)* Make ink transparent in Type mode and give text the pen palette (#27, #60)
- *(ui)* Add the explicit Apply pen style action for selected strokes (#28)
- *(domain)* Erase part of a shape in partial mode (#22)
- *(domain)* Copy text and pictures together and duplicate to the first free place (#24)
- *(ui)* Hide the eraser line choice while Delete anything is on (#30)
- *(shell)* Give each page its own scroll view (#58)
- *(annotations#37)* Align sync, publication, conflict, deletion, and catalog with annotations_api
- *(annotations#39)* Parse real annotations_api public discovery and reader shapes
- *(annotations#43)* Align InstantRoomService routes and 409/upload shapes with annotations_api
- *(annotations#46)* Persist transcription drafts and write accepted Typed note into LocalNoteStore
- *(annotations#47)* Align content job client_job_id, kind, SSE ?after/Last-Event-ID, and /me/files upload
- *(annotations#50)* Use status open/completed and persist task_card reference in LocalNoteStore
- *(ui)* Show the first page in the PDF card with pdfrx (#34)
- *(annotations#36)* Map api_for_apps data.code, add OS secure storage handlers, and wire log/telemetry redaction
- *(annotations#36)* Extract pure-Dart log redactor so local_store_writer runs without dart:ui
- *(annotations#37,#43,#47)* Align request bodies with annotations_api and add strict contract fake
- *(ui)* Replace three landing images with text or symbol problems (#53)
- *(ui)* Use escapes instead of dash characters in the landing code (#53)
- *(pdf)* Honour CARGO_TARGET_DIR in scripts/build_pdf_krilla.sh (#41)
- *(pdf)* Build both x86_64 and arm64 iOS simulator slices via lipo (#41)
- *(krilla)* Pass fresh-worktree analyze and test gates (#41)
- *(sync)* Persist server note identity and revisions for cloud calls (#63)
- *(sync)* Isolate conflict copies and require revision ids (#63)
- *(ui)* A shared change to the open text block closes it (#44)
- Enforce Reports reference and cache identity
- *(66)* Retain typed body focus across rebuilds
- *(editor)* Merge retained phone body focus (#66)
- *(ui)* The installed login says when it cannot start (#38)
- *(ui)* Installed login messages in the interface language (#38)
- Retry publication for local notes
- *(workspace)* Isolate notes by verified account
- *(auth)* Guard installed session checks against replacement
- *(web)* Keep native device store out of bundle
- Prevent narrow app bar overflow
- Prevent app bar overflow across viewport widths
- Scale wide navigation cutoff with text size
- *(ui)* Reader and browse use the app icons; the typed page lines up with its title (#40)
- *(ui)* Resolve #40 project author lookup, transient error retry, and restricted card guard
- *(40)* Sync browse query with route
- Remove unused QR component import
- Use public QR origin in native development
- Guard instant room lifecycle and page conflicts
- *(notes)* Parse study detail and stop stale prepare flows
- Stop room file selection when disconnected
- Close instant room failure and edit gates
- Report disabled room edits as editor rejections
- *(export)* Validate representations and report placeholders
- *(export)* Restrict typed pair discovery
- *(export)* Draw Original strokes and shapes from their stored outlines (#42)
- *(export)* Say 1 page, not 1 pages, under the preview (#42)
- *(export)* Print free text at the editor size and place (#42)
- *(export)* An untitled note prints its title in the interface language (#42)
- *(export)* Measure and style native PDF text per span (#42)
- Enforce Reports reference and cache identity
- *(export)* Capture Reports charts above opaque routes
- *(export)* Fix the Reports capture viewport
- *(account)* Guard browser session response races
- *(account)* Discard stale private list results
- *(account)* Reset private list on account replacement
- *(account)* Verify exchange session after identity check
- *(account)* Bind notes to verified session revision
- *(notes)* Integrate reviewed account guard and saved quiz return (#38, #51)
- *(export)* Declare archive as a direct dependency
- *(export)* Keep partial chart captions on print theme
- *(export)* Preserve typed list, table, and figure captions
- *(pdf)* Preserve referenced note content in exports
- *(export)* Preserve large and referenced note items
- *(export)* Fit visual previews and tall ink
- *(export)* Preserve oversized original content
- *(export)* Render oversized originals proportionally
- *(export)* Pad oversized ink previews
- *(export)* Fence account changes and native saves
- *(export)* Keep first oversized unit with title
- *(ios)* Preserve export filename in picker
- *(notes)* Load saved quiz summaries in readers
- *(notes)* Finalize quiz reader guards
- *(export)* Guard context after async entry checks
- *(reports)* Distinguish published template versions
- *(notes)* Show embedded cards in read-only views
- *(notes)* Scope public embedded cards and refresh references
- *(reports)* Preserve create intent across retries
- *(notes)* Paginate owner task card picker
- *(notes)* Guard task picker during pending retry
- *(reader)* Bound QR dialog and hide restricted embeds
- *(transcription)* Bind local runs and allow empty feedback
- *(transcription)* Stream cloud results and parse resumed drafts
- *(content-jobs)* Stream resumed progress events
- *(content-jobs)* Scope persistence to verified owner
- *(content-jobs)* Cancel stale event response bodies
- *(tasks)* Localize create dialog title
- *(transcription)* Persist feedback with corrections
- *(ui)* Carry approved photo-free landing into V2 (#53)
- *(content-jobs)* Retain terminal and upload recovery state
- *(transcription)* Fail closed on stale source review
- *(transcription)* Restore retryable feedback drafts
- *(content-jobs)* Fence terminal result projections
- *(content-jobs)* Preserve handled terminal results
- *(transcription)* Protect typed notes across owners
- *(transcription)* Serialize typed owner acceptance
- *(transcription)* Fence source revisions at typed save
- *(notes)* Replace phone device collage with drawn notes
- *(notes)* Label mobile showcase scenes
- *(notes)* Size docked toolbar clearance
- *(i18n)* Reconcile study-source labels after integration
- *(tracking)* Include the handwriting review entry action
- *(study)* Refresh source status without build-phase state
- *(study)* Verify the typed source document before linking
- *(study)* Show source on original handwritten notes
- *(notes)* Preserve edits before opening study source
- *(notes)* Preserve study source in read-only views
- Preserve Notes view center on rotation
- Preserve Notes view center across resizes
- Separate internal My notes navigation
- Classify My notes shell by matched route
- Wrap note editor actions on narrow screens
- *(branding)* Use Asodya launcher icons across native apps
- *(installer)* Validate desktop launcher paths and rollback
- *(installer)* Add Android release package workflow
- *(installer)* Validate staged Android package
- *(linux)* Track Krilla source and lock inputs
- *(notes)* Constrain sign-in and content review layouts
- *(notes)* Keep review actions compact on full writers
- *(auth)* Resolve unavailable installed session storage
- *(paper)* Keep narrow focus exit compact
- *(paper)* Keep focus controls in compact row
- *(paper)* Preserve expand in typed focus
- *(annotations#38)* Align task card selection bounds
- *(annotations)* Measure task cards during resize
- *(annotations)* Defer task geometry notifications
- *(account)* Recheck replacement CSRF session

### 💼 Other

- Back-merge v1.1.0 into feature/main
- Add mapped frontend telemetry (#13)
- Align Annotations shared tracking revision (#13)
- Replace asodya_tracking with screen_trail (#14)
- Split the app into a Dart workspace (#15)
- Record the workspace split in the changelog (#15)
- Set the installed app identifier (#15)
- Show Annotations as the installed app name (#15)
- Add platform profiles and feature availability (#16)
- Record platform profiles in the changelog (#16)
- Restore the released changelog sections (#16)
- Share settings, logs, tracking and client errors (#17)
- Exclude Instant content from telemetry (#17)
- Add lossless note document models (#19)
- Add offline editor placement rules (#20)
- Add one Notes command history (#21)
- Add the ink model (#22)
- Pin the text engine behind the Annotations adapter (#23)
- Add the selection and clipboard model (#24)
- Add the durable local note store (#25)
- Add the Annotations design system (#18)
- Add the paper canvas (#26)
- Resolve the text engine font family (#59)
- Add typed text blocks (#27)
- Keep the space limit message readable (#27)
- Add Type and Draw modes and the pens (#28)
- Place structured blocks on the invisible grid and allow CSV and PDF cards in Instant (#20)
- Make ink transparent in Type mode and give text the pen palette (#27, #60)
- Add the explicit Apply pen style action for selected strokes (#28)
- Erase part of a shape in partial mode (#22)
- Copy text and pictures together and duplicate to the first free place (#24)
- Add point and curve editing for drawings and shapes (#29)
- Add the normal and dangerous erasers with live erasing (#30)
- *(ui)* Toolbar with docking, collapse, More and contextual controls (#31)
- *(ui)* Toolbar tests, touch selection, narrow layout (#31)
- Add the editor toolbar (#31)
- Hide the eraser line choice while Delete anything is on (#30)
- *(domain)* Compact stroke samples in the app (#19)
- Compact samples, larger notes, item-row autosave and sync operations (#19)
- Check only the changed items of each edit (#62)
- *(ui)* Selection gestures, move, resize and object actions (#32)
- Selection, move, resize, grouping, clipboard and the Undo notice (#32)
- *(ui)* View lock, finger settings and Focus (#33)
- View lock, finger settings and Focus (#33)
- *(ui)* Card layouts, attachment cache and attachment handler (#34)
- *(ui)* Attachments wiring, drop, paste, card menu (#34)
- Attachments and cards (#34)
- Give each shell page its own scroll view (#58)
- *(ui)* Phone typed editor and read-only notes (#35)
- Phone typed editor and read-only notes (#35)
- *(ui)* Try pdfrx for the PDF card page (#34)
- PDF card shows the first page (#34)
- *(#41)* Option B krilla 0.7.0 + icu_segmenter 2.4.0 Thai PDF spike
- Annotations#63 account isolation and revision fixes
- Integrate verified-account workspace and session guards (#38)
- Compact language switch for narrow app bar
- Accept reviewed responsive navigation and locale coverage
- Add readable public note and room QR sharing controls (#65)
- Align Notes print export with accepted main
- Integrate verified account session guard
- Carry verified browser session guard into export topic
- Align print export with accepted annotations main
- Include frozen #42 export foundation
- Align annotations #52 with accepted main
- *(export)* Include visible previews in quiz summary topic
- Integrate saved quiz summary card consumer
- Include existing Notes 45 feedback support
- *(notes)* Combine reviewed cards and owner-scoped helpers
- Include transcription feedback durability fixes
- Include approved photo-free landing update
- Combine transcription owner and revision protections
- Carry approved mobile illustration requirements
- Include prepared-study promotion service
- Retain toolbar sizing after child layout changes
- Combine study-source metadata with transcription persistence
- Combine reviewed QR sharing with internal navigation
- Compose reviewed installed app branding and installer

### 🚜 Refactor

- *(workspace)* Split the app into apps/cloud, apps/local and common/annotations_shared
- *(ui)* One join link for the Instant room (#44)
- *(export)* Keep padded bounds explicit
- Keep SQLite note store Dart-only

### 📚 Documentation

- *(changelog)* Record frontend telemetry adoption
- *(changelog)* Record the shared tracking revision alignment
- *(changelog)* Record the workspace split
- *(changelog)* Record platform profiles
- *(changelog)* Record shared settings, logs and tracking
- *(changelog)* Record Instant telemetry privacy correction
- *(changelog)* Record versioned note document models
- *(changelog)* Record offline editor placement rules
- *(changelog)* Record the Notes command history
- *(changelog)* Record the ink model
- *(changelog)* Record the text engine adapter
- *(changelog)* Record the selection and clipboard model
- *(changelog)* Record the durable local note store
- *(changelog)* Record the Annotations design system
- *(changelog)* Record the paper canvas
- *(changelog)* Record the text engine font fix
- *(changelog)* Record typed text blocks
- *(changelog)* Record Type and Draw modes and the pens
- *(changelog)* Record Reports embed adapters (#49)
- *(changelog)* Record retained phone input focus (#66)
- *(changelog)* Record installed workspace and verified session isolation
- *(changelog)* Record browser storage build fix (#69)
- *(changelog)* Record reviewed Instant room delivery
- *(changelog)* Record reviewed account and quiz return fixes

### ⚡ Performance

- *(editor)* Check only the changed items of each edit (#62)

### 🎨 Styling

- Format integrated writer shell
- *(export)* Format merged editor controls
- *(notes)* Resolve composed layout analysis findings
- *(notes)* Brace status panel condition

### 🧪 Testing

- *(ui)* Selection gestures, move, resize, actions and the Undo notice (#32)
- *(annotations#41)* Split PDF export tests per scope item and verify redaction with pdftotext + image XObject check
- *(ui)* Signed-in state everywhere, dead session and My notes tests (#38)
- *(ui)* The fake gateway answers 401 on /me without a session (#38)
- *(ui)* Installed intro and writer workspace tests (#38)
- *(ui)* Installed sign-in, match code, Finish, dead session and Fernet reference (#38)
- *(auth)* Initialize preferences for integrated sign-out checks
- Cover annotations toolbar breakpoints
- Update wide navigation boundary expectations
- *(ui)* Browsing, author and project pages, reader views and locks (#40)
- *(64)* Expect legacy article not found
- Scope QR dialog label assertion
- Cover stale prepared handoff cancellation
- Make prepared editor race fixtures explicit
- *(export)* Cover report preflight and save picker errors
- *(export)* Cover unavailable report preflight
- *(annotations)* Prove paired report chart PDF export
- Prove paired Reports PDF artifact flow
- *(notes)* Prepare account and quiz return integration review
- *(export)* Cover Thai text with Reports images
- *(export)* Compare Thai marks with native PDF
- *(export)* Verify reference companion archive bytes
- *(export)* Forward preview mapper arguments
- *(export)* Forward summary mapper arguments
- *(export)* Forward preview mapper arguments
- *(export)* Verify oversized fallback companions
- *(paper)* Align references with approved toolbar clearance
- *(notes)* Refresh paper goldens after toolbar clearance
- *(notes)* Verify source revalidation after study creation
- *(installer)* Exercise link rejection on valid bundle
- Expect Notes61 schema version 7
- *(notes)* Verify owner layout corrections
- *(notes)* Capture with normal shadows
- *(notes)* Enable normal shadows before capture rendering
- *(notes)* Repaint captures before restoring shadow setting
- *(annotations#38)* Import task card loading widget
- *(annotations#38)* Match captured task card fixture
- *(annotations#38)* Use additive overlap selection
- *(annotations)* Align task-card resize fixture
- *(annotations)* Refresh task-card resize geometry
- *(annotations)* Resize standalone task card
- *(account)* Keep stale notes response pending in race

### ⚙️ Miscellaneous Tasks

- *(test)* Format contract files and fix backend references/content_jobs text rule
- *(changelog)* Record public reader and QR sharing
- *(changelog)* Record prepared quiz handoff
- *(review)* Compose studied-note source navigation candidate
## [1.1.0] - 2026-10-26

### 🚀 Features

- Remove Instant Share items, paper writing sheet and shell polish (#11)
- Merge Instant Share removal and shell polish (#11)

### 🐛 Bug Fixes

- Use Workers-compatible redirect mode for share metadata (#7)
- Merge Workers-compatible share metadata fetch (#7)
- Top bar language switcher, content language dropdown and linked author (#12)
- Merge language controls and linked author (#12)
- Full-width author section divider (#12)
- Merge author divider width (#12)
- Show a not-found state for missing or private notes (#2)
- Merge not-found state (#2)

### 💼 Other

- Promote release/v1.0.0 to development
- Promote feature/main to development for v1.1.0
- Promote v1.1.0

### 🧪 Testing

- Cover waitlist error, empty and failing catalog, and preview fallback (#10)
- Merge acceptance state coverage (#10)

### ⚙️ Miscellaneous Tasks

- *(release)* V1.1.0
## [1.0.0] - 2026-10-26

### 🚀 Features

- Add Asodya Flutter shell and independent locale preferences (#2)
- Merge public frontend shell (#2)
- Build public landing and persistent waitlist feedback (#3)
- Merge landing and waitlist (#3)
- Browse public notes by query, topic and publication (#4)
- Merge public catalog (#4)
- Render default articles and independent content translations (#5)
- Merge translated article reader (#5)
- Render provider cards and individual report frames (#6)
- Merge media and embed rendering (#6)
- Add anonymous temporary sharing rooms (#8)
- Merge temporary room interface (#8)
- Add branded release builds and Pages deployment (#9)
- Merge Cloudflare deployment workflow (#9)
- Render public article metadata for shared links (#7)
- Merge article sharing metadata (#7)
- Merge public site delivery verification (#10)

### 🧪 Testing

- Verify responsive reading and temporary browser exchange (#10)

### ⚙️ Miscellaneous Tasks

- Initialise repository root
- Add project baseline and ignore local context (#1)
- Merge repository bootstrap (#1)
- *(release)* Document Annotations v1.0.0
