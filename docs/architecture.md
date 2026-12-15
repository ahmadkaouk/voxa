# Voxa architecture

Voxa is one macOS application process. The root `voxa` Swift package contains the
`Voxa` application target in `Sources/Voxa` and the `VoxaTests` target in
`Tests/VoxaTests`, with `voxa` as the development executable. The deployment
target is macOS 13; development uses Swift 6.0+.

```text
Voxa.app
  UI and hotkeys
        │
  DictationSession (@MainActor)
        ├── AudioRecorder       serial capture/conversion worker
        ├── TranscriptionClient async URLSession
        └── TranscriptOutput    serial clipboard/paste worker
```

## Ownership and concurrency

`DictationSession` is the sole observable owner of the dictation workflow.
`AppController` connects setup, settings, hotkeys, permission recovery, sounds,
overlay presentation, and shutdown. Local view state controls presentation only.
The native menu observes `AppController`, which forwards workflow state changes.
Audio levels update only the overlay; rebuilding menus on each level sample
interrupts submenu tracking while recording.

Each recording has an ID and settings snapshot. The session checks both its ID
and expected state after suspension so a late callback cannot complete a newer
recording. States are `idle`, `starting`, `recording`, `finishing`, `transcribing`,
`delivering`, `restoringClipboard`, and `failed`. Stop or cancel during preparation
is remembered; stopping during a permission prompt cannot start capture later.
Cancellation is limited to recording. Normal Quit invalidates pending work and
awaits capture teardown and clipboard cleanup before the process exits.

Model, output, and recording-limit preferences can change during a workflow.
The active recording keeps its snapshot; the next recording uses the new defaults.
These edits do not rebind hotkeys or reset physical key tracking.

After a paste request is sent and its clipboard text is read, `restoringClipboard`
permits another recording while the output worker finishes its 500 ms settling
interval and restoration. The recorder is released before delivery begins.
Later pastes and copies remain queued behind cleanup, and its final result only
updates the session if no newer recording has started. The window leaves delivery on the
read signal without a paste confirmation. It stays hidden or shows pending English
analysis; a ready review opens once clipboard cleanup finishes.

The configurable Finish & Send chord (Option+G by default) requests paste-and-submit
while recording in Autopaste mode. Plain Enter is never a built-in recording action.
The chord is swallowed only when the session accepts submission; repeats and the
key-up remain swallowed even if its modifier is released first. The non-consuming
global-monitor fallback never dispatches submission. Submit bindings require one
key plus a modifier and cannot overlap the toggle binding. Legacy `holdHotkey`
preferences migrate to `finishAndSubmitHotkey` when compatible, with a valid
non-overlapping fallback otherwise. Hold handlers and recording origin are removed.
This pins the
destination to the app active at the keypress and keeps the session busy until
Return is sent or skipped. Return follows the settling interval and is skipped
if delivery is unconfirmed, the clipboard changes, or a different app is active.
Submission also finishes without a paste confirmation bar.

The three workers are constructed directly. Small protocols and injected closures
allow deterministic tests.

## Recording, transcription, and delivery

| Component | Behavior |
| --- | --- |
| `AudioRecorder` | Owns AVAudioEngine lifecycle on a serial worker. A four-slot bounded inbox copies tap buffers without resampling or allocating audio buffers in the callback. Stop drains accepted audio; cancellation discards it. A pre-audio configuration change gets one clean engine restart for Bluetooth profile switching; later changes, interruptions, overruns, and a stalled microphone fail the recording and clean up. |
| `AudioWAVEncoder` | Downmixes and streams conversion to 16 kHz mono PCM16 WAV, bounded by the configured 1–3,600-second limit. Meter sensitivity and smoothing affect the display only. |
| `TranscriptionClient` | Uploads WAV data with async URLSession, the configured model, and a Bearer credential. The request timeout is 60 seconds. Redirects and automatic retries are disabled; errors are typed and no transcript/key is logged. |
| `MistralLiveTranscriber` | Transcribes while recording, for a model where `isLive` is true. Opens one WebSocket per recording, waits for `session.created`, then sends 16 kHz PCM16 as it is captured. Audio spoken before the connection is ready is queued in order. Connecting is limited to 10 seconds and finishing to 5. Redirects are refused and no transcript/key is logged. |
| `SentenceCorrections` | Fixes one live dictation, when `fixesMistakes` is on. `SpokenSentence.split` finds the sentences that have ended; each is sent once, with the two before it, through `SentenceFixClient`, which reuses `FeedbackClient` with Haiku 5.5 (or the OpenAI feedback model) and a 10-second limit. |
| `TranscriptOutput` | Serializes delivery and Copy Last Transcript. Autopaste saves all clipboard items/formats, sends paste, waits for consumption, and restores only if the clipboard still belongs to the operation. Clipboard Only intentionally replaces it; None skips automatic delivery. Explicit outcomes distinguish success from manual recovery. |

With a live model, `DictationSession` connects and starts the microphone at the same time.
`AudioRecorder` passes converted audio to the connection after every drained buffer and
once more for the resampler's tail, so the streamed audio is exactly the recording.
`DictationSession.live` publishes the words; updates are tied to the recording ID. After the
recording stops, the final transcript of the connection is delivered. Any connection
failure falls back to uploading the same recording with the model's `uploadModel`; an
empty live transcript is reported as no speech instead of being uploaded again. Practice
always uses the `uploadModel`.

Fixes are kept by the sentence as heard, so a final transcript that differs slightly from the
live words reuses every fix that still applies. `DictationSession` waits up to 2 seconds for the
missing ones, then delivers those sentences as heard. `SpokenSentence.accept` refuses a reply
unless about half of the words survive in order and little is added, because a model that answered
a dictated question would otherwise put its words in the speaker's mouth. The feedback callback
always gets the original transcript. The service is chosen when the recording starts, together
with its key, so changing it while speaking cannot send one service's key to the other.

Audio and the latest transcript are held in memory. The app does not persist a
recording/full-transcript history. A failed paste can be recovered with Copy Last
Transcript while the app remains open. Clipboard reads are a best-effort delivery
signal; macOS does not acknowledge universal paste success.

## English feedback

`DictationSettings` snapshots the opt-in at recording start. After obtaining the
original text, `DictationSession` emits a synchronous callback that only enqueues
analysis; output never awaits it. A second callback marks delivery complete,
including clipboard restoration and any Return submission. `AppController`
connects these callbacks to a separate `FeedbackController`, whose review is shown in the
nonactivating island panel; feedback never changes dictation state or output.

`FeedbackClient` sends a separate untrusted transcript message with fixed coaching
instructions, a strict `FeedbackAnalysis` schema, and `gpt-6-luna` with low reasoning effort,
or the same request to Claude (the chosen `ClaudeModel`, Sonnet 5.5 by default, low effort) when
`FeedbackService` is `.anthropic`. Every request is built in the OpenAI chat shape; for Claude the transport turns
it into a Messages API body (cached system prompt, `output_config.format` with `anyOf` in place
of type lists, `fallbacks: "default"` except on Haiku) and turns the reply back into the chat shape, so the
feedback, second-try and practice parsers are shared.
It uses an ephemeral URLSession, `store: false`, a 60-second timeout, and no
tools, redirects, or retries.
Input above 40,000 characters is skipped. Truncated or invalid responses produce
a quiet menu status. The output budget is 16,384 tokens. Feedback covers English only.
The response has four parts: `corrections` (ranked, most important first, kept to
eight), each quoting an exact source excerpt with a better wording, a plain-words reason,
up to three labelled alternatives, a stable `LearningFocus` and an optional `habit`;
`misheard` likely recognition errors, mapped to recognition issues that are never counted;
`natural`, the whole dictation as `NaturalSentence` pairs of an exact excerpt and how a
fluent speaker would say it; and `used`, the habits the speaker got right. Pairs must quote
the transcript in order; a malformed rewrite is dropped on its own without hiding the
corrections, and a malformed habit loses its label without dropping its correction.
Duplicate corrections are removed. Reviews are never written to disk.

## Coach

`Coach` owns what Voxa remembers about the speaker's English, as one `CoachDocument`.
A `Habit` is a specific repeated mistake with a plain-words title and rule and up to five
short examples. The model tags a correction with a habit from the list it was sent, or
proposes a new one; an unknown id falls back to the slug of the title. A habit is shown
once it has been corrected twice. Each reviewed dictation becomes a text-free
`CoachRecord`: date, word count, length, mistake count, the habits that slipped and the
habits used correctly. A dictation is recorded once it has both been delivered and
reviewed; one with nothing analysable, such as another language, is not recorded.

Every rule is a pure function of the document, so it can be checked without the app: the
focus (the speaker's choice while open, else the habit that slips most), the last ten
judged dictations of a habit, five clean in a row retiring it, a relapse reopening it,
weekly mistakes per 100 words with a 50-word minimum, and four-week slip trends. Up to 16
habit titles and rules, never examples, accompany the next feedback request.

`Coach` applies changes on the main actor at once and writes behind them through
`CoachStore`: one atomic 0600 file, `coach.json`, validated on load and save. Changes made
before the history has loaded are queued. A failed write keeps the change in memory until
Retry; history that cannot be opened is left untouched. `FeedbackController` defaults to an
in-memory store, so only the app's composition root touches the disk.

**Say it again** records through `DictationSession` with output overridden to none, which
also skips nearby-text capture. `FeedbackController` adopts that recording as a second try
instead of a new dictation, so the review survives it; `RetryClient` then compares both
attempts against the fixes and returns one verdict per fix: fixed, still or skipped, with
an exact excerpt of the second try. Excerpts that were never said are dropped. A cancelled
or failed second try restores the first review. **Speak freely** uses the same output
override and is otherwise an ordinary reviewed dictation. Second tries are never recorded.

### Automatic text context

`AccessibilityTextContext` implements the injected `TextContextCapturing` boundary.
It checks opt-in exclusions, Accessibility trust, secure input and protected apps,
then freezes the foreground PID before overlay changes. AX IPC runs on a detached
utility task, with a 450 ms total budget, 35 ms per-call timeout, and bounded tree
depth/node/read counts. `ContextTextExtractor` reads a UTF-16 range around the caret,
constrained by the visible range when available. For short multiline editors it
walks a nearby containing pane and collects visible static text above the editor,
pruning controls, protected fields, off-column sidebars and other editable controls.
No screen images, OCR, pasteboard, scrolling or external retrieval is involved.
Foreground app, focused window and field must still match after the read.

`DictationSession` owns a cancellable `TextContextCapture` for one recording ID.
It only takes an already-completed snapshot when queuing feedback, never awaiting
capture. Discard, failed preparation, shutdown, disabling feedback/context and
changed exclusions clear it. A newer recording cannot consume an older result.
`FeedbackTextContext` is intentionally not Codable; its text is capped at 2,400
UTF-16 units and only serialized into the feedback request's untrusted `context`
field. The prompt limits it to interpretation/phrasing and all response evidence
remains validated against the original transcript. The feedback controller retains
only the source app name for its indicator after the request completes. No context
is attached to a lesson, progress record, practice check, transcription or timing log.
Changing context preferences cancels pending context-bearing feedback as well as
capture; already-transmitted input cannot be recalled.

See [feedback validation](english-feedback.md) for coaching quality checks.

`FeedbackController` owns the findings array, request generation, presentation,
and the second-try state. Delivery and recording IDs prevent premature or stale panels.
New transcripts cancel earlier analysis; disabling and shutdown invalidate it.
⌘S and Esc both close the review. Nothing is saved by hand, and progress is independent
of either. Neither changes inserted text.

`FeedbackReviewView` shows the top four fixes as You said → Better rows. `FeedbackPairText`
marks the changed words on each side with a token diff, joining adjacent changes into one
mark. A fix whose habit is the coach's current focus carries a tag. The natural version
shows as text or, with `showsComparison` (⌘D), as sentence pairs; `FeedbackSpeech` reads
it with `AVSpeechSynthesizer` on the Mac. A dictation with no fixes still opens a review
when its natural version differs. The current transcript and natural version stay in memory
and are never written to disk. `FeedbackPairText` styling and the `Look` palette are
shared with the Coach window and practice.
Feedback has no automatic dismissal timer and does not close when clicking elsewhere.
A review stays visible until an explicit Close or Done action, or a
recording/practice lifecycle transition. Explicit closing clears the current review
so later delivery and idle callbacks cannot reopen it. Retired auto-close preference
keys are ignored when loading and omitted when saving preferences.

Storage is described under [Coach](#coach). Recording a dictation requires validated
analysis plus the delivery callback. Failed progress writes do not hide feedback. Disabling
cancels pending analysis, while already queued writes finish. Shutdown waits for those
writes, never for a stalled feedback request.

Existing v1 preferences default a missing `englishFeedbackEnabled` to false.
A custom transcription endpoint (OpenAI or Mistral) requires an explicit `VOXA_OPENAI_FEEDBACK_URL`
(HTTPS, or HTTP loopback for fixtures), avoiding an implicit fallback to OpenAI.

## Two-minute practice

`PracticeSession` owns a separate, explicitly opened interaction on one habit. It has no
transcript-output dependency. `AppController` shares one `AudioRecorder` between dictation
and practice, prevents opening practice until dictation/clipboard cleanup completes,
suspends feedback panels and normal dictation shortcuts while practice is open, and leaves
the recording overlay hidden only after microphone cleanup. Window close, sleep and quit
cancel practice; generation checks discard late permission, transcription and checking
completions. Capture is capped at 30 seconds. Typed answers bypass microphone permission
and transcription.

`PracticeClient` shares the feedback endpoint and ephemeral transport with two strict
schemas. One request writes five exercises from the habit's title, rule and examples:
sentences to say correctly, correct sentences to change so that they need the rule, and one
small situation. Malformed or repeated exercises are dropped, and fewer than three is a
failure. Each answer is checked in a second request as right, almost or unclear; "almost"
always carries a corrected version, falling back to the exercise's known answer. It cannot
judge pronunciation from transcribed text. No dictation, nearby text or other habit
accompanies these requests.

An unclear answer is never counted, and a later success is never "first try". A session
with at least one answer adds one date to the coach's practice log, also when left early.
Practice does not change a habit's clean run or the dictation records.

## Settings, credentials, and permissions

`SettingsViews` presents General, Shortcuts, Privacy, and API Keys beside a sidebar of capsule rows,
in the same `Look` as the Coach window: each page is a display title over white `SettingsCard`s. `GeneralSettingsView` manages microphone, Accessibility, and Input Monitoring
access without starting a recording. Model, output, recording limit, English feedback, and nearby-text switches
live in the menu bar. `PrivacySettingsView` keeps app exclusions inline beside data
details; shortcut editing has a single home in Shortcuts. Settings
page content is bounded to the available space beneath the heading so scrolling
reaches the final rows at every supported window size.
`CoachViews` draws the Coach window: Today, Habits and Progress in one centered column,
read straight from the `Coach` document, so search only filters. `Look` holds the shared
palette, the capsule controls and the bundled Inter typeface, which is
registered for the process on first use and falls back to the bold system font.
`PracticeSessionView` uses the same pieces on a stage that is dark in both appearances.
Shortcut capture stops when leaving its settings pane or deactivating the app.

`PreferencesStore` validates and saves one versioned UserDefaults value under
`nativePreferences.v1`. Existing settings keep the same format and storage key.
A first launch saves the defaults; invalid saved settings produce a recoverable
setup error. Failed saves restore the previous value.

`Keychain` uses native Security APIs for service `com.voxa`, with one account per
transcription provider: `OPENAI_API_KEY` and `MISTRAL_API_KEY`, matching the environment
variables of the same names. The selected model's provider supplies the transcription key;
English feedback and practice checks always use the OpenAI key, so with Voxtral a missing
OpenAI key only reports a feedback error. The environment source is read-only. Keychain mode retains the
environment fallback for a missing/empty item; denied Keychain access is an error.
Credentials are not written to preferences or diagnostic logs.

`Permissions` handles microphone, Accessibility, and Input Monitoring checks and
recovery. The installed app keeps bundle ID `com.voxa.menubar` and a stable signing
identity independently of the Swift target and executable names, so existing
permissions and UserDefaults remain associated with Voxa. Microphone access is
requested before capture. Permission state and hotkeys refresh when returning to
the app or waking the Mac.

## Installation and recovery

`scripts/package-macos.sh` builds and signs the Swift executable, icons, and sounds
with their license, then creates a DMG. `scripts/verify-native-bundle.sh` checks
the signature, identity, resources, deployment target, and exactly one executable.
`scripts/install.sh` verifies a staged copy and backs up the existing signed app
before replacement. A failed final move restores the previous app. Replacing a
running app is refused.

`CaptureGuard` blocks setup and recording if another Voxa copy is running.
It checks through AppKit before and after permission/credential work, so a copy
launched while a prompt is open is also detected.

Signed backups stay under `dist/apps.noindex/backups/`; preserve that directory
before cleaning build artifacts. To roll back, quit Voxa and restore the entire
preserved signed app bundle to `/Applications/Voxa.app`.

## Validation

`./scripts/check.sh` builds the app and runs Swift tests. XCTest is used when
available; Command Line Tools run the same shared assertions through standalone
harnesses. Discovery guards reject unregistered test files instead of silently
skipping them. Fixtures cover capture/conversion, session ordering and cleanup,
HTTP errors, output/clipboard recovery, settings/Keychain, and duplicate-app protection.

`scripts/test-install.sh` exercises clean installation, signed updates/backups,
failure recovery, and the running-app guard in temporary directories. See the
[development guide](development.md) for development commands and
the optional live clipboard and overlay checks.
