# Denote

**Record. Transcribe. Remember.** A local-first AI voice notebook for iPhone and iPad.

Denote records meetings, lectures, interviews and ideas with one tap. Audio stays on your device and is transcribed on the device, or, if you prefer speed and accuracy, by Groq's hosted Whisper with your own free key. If you choose to, Denote can summarise recordings and answer questions about them using **your own** OpenAI-compatible endpoint (for example CLIProxyAPI, OpenRouter or Ollama). There is no Denote account, server, subscription, analytics or tracking.

- Minimum OS: iOS / iPadOS 26.0 (newer APIs are availability-guarded)
- Bundle ID: `dev.denby.denote`. Keep it stable across updates.
- Distribution: an unsigned IPA from GitHub Releases, which you sign and install with [Feather](https://github.com/CLARATION/Feather)

---

## Features

| Area | What works |
|---|---|
| Recording | One-tap record/stop, pause/resume, bookmarks, live level waveform, elapsed time, input route, storage warning. **Live Activity on the Lock Screen and Dynamic Island** with a live timer and Pause/Resume, Bookmark and Stop buttons that work without opening the app. A **Control Center / Lock Screen / Action button control**, a Quick Record widget, and iPad keyboard shortcuts (⌘N record, Space pause, ⌘B bookmark, ⌘↩ stop). Keeps recording when the screen locks or you switch apps (active audio session). Handles interruptions such as phone calls, route changes and media-services resets. |
| Durability | Audio is written as gapless ~60 s AAC segments plus a journal. After a crash or termination you lose at most the segment in progress. On launch Denote offers to recover or discard unfinished or orphaned audio, and never deletes anything without asking. When recording stops, the segments are merged into one M4A, which is checked before the segments are removed. |
| Library | Search across titles, transcripts and notes. Filter chips for all, favourites and folders; sort by newest, oldest, longest or title. Date sections, status badges and summary previews. Swipe actions and context menus for rename, favourite, move, export and delete (with confirmation). |
| Playback | Scrubber, skip ±15 s, speeds from 0.75× to 2×, bookmark jumps, and highlighting of the current transcript segment. |
| Transcription | On-device by default: Apple SpeechAnalyzer / SpeechTranscriber (iOS 26) with speech-model download through AssetInventory. Falls back to `SFSpeechRecognizer` only when `requiresOnDeviceRecognition` is supported, and **never** uses Apple's server recognition. Shows progress, cancel and retry, and keeps a persistent queue that resumes after the app relaunches. Timestamped segments, transcript search, per-segment editing, and manual speaker labels. The original transcript is kept separately from your edits. |
| Groq transcription (opt-in) | Paste a free Groq key and choose *Groq Whisper* (large-v3-turbo or large-v3). Audio is uploaded in 8-minute parts with timestamps; rate limits are retried automatically. Optionally use Groq only as a fallback when on-device transcription fails, or pick an engine per recording (*Transcribe With…*). **Test Transcription** in Settings speaks a sentence with the system voice and transcribes it, so you can confirm the engine works and see the exact error if not. |
| Remote transcription (opt-in) | Any OpenAI-compatible `POST /audio/transcriptions` server, such as self-hosted faster-whisper or WhisperX. Audio is uploaded in chunks with timing offsets. Speaker labels are kept when the server returns them, and text-only responses never get invented timestamps. |
| AI notes | Five templates (meeting, lecture, interview, brainstorm, memo) plus your own. Notes include a title, summary, key points, decisions, action items with source-segment links, and open questions. Long transcripts are split into parts, summarised, and merged hierarchically, with coverage shown, so nothing is silently cut off. Every generation and every manual edit becomes a new version. |
| AI chat | Questions about a single recording, or across your whole library or a folder (*Library menu › Ask Across Recordings*, with an explicit disclosure before any excerpts are sent). Relevant transcript segments are found locally and sent as excerpts. Answers stream in, and you can cancel or retry. Citations such as `[S12]` are checked against real segment IDs and link to the audio. |
| Providers | Multiple profiles with presets: CLIProxyAPI, Groq, OpenRouter, Ollama and custom. The connection is checked automatically as you type. A searchable model picker groups models by vendor, remembers recent choices, caches the list for offline use and accepts any typed model ID; a quick model switcher sits in Notes and Ask. Optional test message (flagged because it spends tokens). Keys are stored in the Keychain only. Includes a per-generation model override, and context-budget, timeout, streaming, JSON-mode and temperature settings. |
| Export & backup | Notes and transcript as Markdown, transcript as text, SRT subtitles, M4A audio, and the chat as Markdown. A full `.denotebackup` archive (audio and metadata, **no credentials**) and restore from it. |
| Shortcuts | App Intents: *Start Recording*, *Start or Stop Recording* (ideal for the Action button), *Stop Recording*, *Add Bookmark*, *Open Recorder*, *Open Latest Recording*. Stop and Bookmark run in the background without opening Denote. |
| Settings | Providers, templates, transcription engine and language with model download, auto-transcribe, and auto-notes (**off by default**). Also storage use, backup and restore, delete all, privacy details, diagnostics without secrets or content, and version, build and commit. |

## Privacy model

- Recording only starts when you tap Record, and a visible indicator shows while it runs. There is no hidden capture, call recording or system-wide audio. The first time you record, Denote shows a consent notice, and the same reminder is in Settings. Get consent from people where it is required. The indicator does not replace consent.
- Transcription happens on the device by default.
- **AI processing is off by default.** When you turn it on, only **transcript text** is sent, and only to the provider you choose. Denote never fails over to another provider. Audio leaves the device only if you explicitly enable a remote transcription server.
- API keys are kept in the iOS Keychain (`AfterFirstUnlockThisDeviceOnly`). They never go into SwiftData, UserDefaults, backups, exports, logs or diagnostics. If the Keychain is unavailable for your signed build, Denote says so and does **not** fall back to plain-text storage.
- Transcript text is wrapped in delimiters and treated as untrusted data, and the model is told not to follow instructions found inside it. AI calls carry no tools and have no control over anything.
- No analytics, tracking or crash-reporting SDKs.

## Install with Feather

1. Open the latest [release](../../releases/latest) and download **`Denote.ipa`**. A private repo needs you to be signed in to GitHub. Check it against `Denote.ipa.sha256` if you like.
2. Save it to the **Files** app.
3. In **Feather**, import `Denote.ipa`. Sign it with **your own valid certificate and provisioning profile**, then install it.
4. Open Denote and follow the **Setup Assistant** (about two minutes). The microphone permission prompt appears the first time you record.

Notes:
- The IPA is **unsigned on purpose** and can't be installed directly. Installing still needs a valid signing certificate and profile for your device, and Denote does not bypass iOS code signing.
- Free and personal certificates expire, and certificates can be revoked. When that happens, re-sign in Feather. Some iOS versions require **Developer Mode** (Settings › Privacy & Security) for sideloaded apps.
- Denote needs no special entitlements: no app groups, push or iCloud. It includes one WidgetKit extension (`dev.denby.denote.widgets`) for the Live Activity, Dynamic Island, widget and Control Center control. Feather signs it together with the app; your provisioning profile must cover that bundle ID (wildcard profiles do). If your profile can't, Feather's *Remove extensions* option installs Denote without them and everything else still works. If your profile limits Keychain access, Denote tells you that API keys can't be saved.
- **Updating:** sign the new IPA with the **same certificate/identity** and the same bundle ID (`dev.denby.denote`). iOS then keeps the app's data. **Export a backup first** (Settings › Storage & Backup), because re-signing with a different identity or reinstalling can erase app data.

## Setup (the Setup Assistant does this for you)

Denote connects **two separate services**. They have different jobs and different keys:

| | Speech-to-Text | AI Assistant |
|---|---|---|
| Job | Turns audio into words | Writes notes, answers questions |
| Recommended | **Groq** (free key, `gsk_…`) | **Your CLIProxyAPI** (a key from its config) |
| Receives | Audio (Groq only) | Transcript text only — never audio |

The Setup Assistant runs on first launch and from **Settings › Setup Assistant**. It warns you if a Groq key or address ends up in the AI Assistant step, or another key ends up in the Groq field.

### 1. Speech-to-Text: Groq (recommended)

1. Create a free key at [console.groq.com/keys](https://console.groq.com/keys).
2. Paste it in the Speech-to-Text step (or Settings › Speech-to-Text › Groq). It is saved to the Keychain and **tested automatically**: you should see *Working* and the test sentence.
3. Model: keep **Whisper Large v3 Turbo** (the default). It is fast and accurate. Switch to Large v3 only for heavy accents or very noisy audio.

On-device transcription is still available if you prefer audio never to leave the phone. With a Groq key saved you can turn on **Use Groq if On-Device Fails**. Recordings that failed earlier can be retried in one tap from the Setup Assistant's last page or Settings › Speech-to-Text.

### 2. AI Assistant: CLIProxyAPI

1. **Server address:** for example `https://proxy.your-tailnet.ts.net`. `/v1` is added for you. Bare local or Tailscale IPs use `http://` automatically.
2. **API key:** one of the `api-keys` from your CLIProxyAPI config. This is **not** your Groq key.
3. Denote connects as you type (*Connected · N models*) and picks a sensible model. Tap **Model** to search all models, or type any ID and choose *Use "…"*.

You can switch models later from Settings or from the model chip in Notes and Ask. OpenRouter, Ollama and any OpenAI-compatible server work too. Plain `http://` is accepted only for local addresses (`.local`, private IPs, localhost, Tailscale `100.64/10`), and TLS checks are never disabled.

### 3. Automatic

- **Transcribe automatically:** on by default.
- **Create notes automatically:** offered once the AI assistant is connected. After each transcription, the transcript is sent to your assistant, and the notes and title are filled in. Choose a **Note style** (meeting, lecture, …).
- **Identify speakers automatically:** the assistant labels who said what. Rename or merge speakers from the Transcript tab.
- **Ask by voice:** tap the microphone in Ask, speak, then tap stop. The question is transcribed with your speech-to-text engine and sent, and the answer is read aloud. Both behaviours can be switched off in Settings.

### Optional remote transcription server

Settings › Transcription › Engine › *Remote server*. Then enable **Allow audio upload** and enter the base URL, model and optional key. This is separate from your chat provider; CLIProxyAPI usually does **not** offer `/audio/transcriptions`.

The server must follow this contract (OpenAI-compatible):

```
POST {base}/audio/transcriptions   (multipart/form-data)
  file=<chunk.m4a>  model=<model>  response_format=verbose_json
  timestamp_granularities[]=segment  language=<ISO 639-1, optional>
→ 200 {"text": "...", "segments": [{"start": 0.0, "end": 4.2, "text": "...", "speaker": "SPEAKER_00"?}]}
  (plain {"text": "..."} or a text/plain body is also accepted; such chunks get no fine-grained timestamps)
```

Servers that implement this include [faster-whisper-server / speaches](https://github.com/speaches-ai/speaches) and WhisperX wrappers that expose an OpenAI-compatible API. Diarized speaker labels are shown only when the server actually returns them.

## Exporting minutes

Tap the share button on a recording (or **Export Minutes** in Notes). Choose:

- **Template:** Meeting Minutes, Executive Brief, Detailed Notes or Transcript.
- **Format:** PDF, Word (.docx), Markdown or Text.
- **Options:** whether to include the full transcript, and timestamps.

The paper size is Letter in the US, Canada, Mexico and the Philippines, and A4 everywhere else.

## Architecture

```
Denote/
  App/                 DenoteApp, RootView, AppModel (DI + coordination), SettingsStore
  Core/Models/         SwiftData VersionedSchema (V1) + migration plan, domain DTOs
  Core/Audio/          AudioEngineRecorder (segmented AAC writer), RecorderController (state machine),
                       PlaybackController, AudioSessionController, AudioTools (compose/merge/split)
  Core/Transcription/  TranscriptionEngine protocol, Apple (SpeechAnalyzer/SFSpeech on-device), Remote, Mock
  Core/AI/             AIProfile, EndpointURL, OpenAICompatibleClient (+SSE), NoteGenerator, prompts, retrieval
  Core/Storage/        FileStore, RecordingJournal + RecoveryScanner, import/export, BackupArchive
  Core/Security/       Keychain SecretStore, Redactor
  Core/Jobs/           ProcessingQueue (persisted, sequential, resumable, bounded retries)
  Features/            Library, Recorder, Detail (transcript/notes), Chat, Settings, Onboarding, Shared
  Intents/             App Intents + App Shortcuts
Shared/                Live Activity attributes + intents (compiled into app and extension)
DenoteWidgets/         WidgetKit extension: Live Activity, Dynamic Island, Quick Record widget, Control
DenoteTests/           unit tests (mocked network/mic/speech, synthetic fixtures only)
DenoteUITests/         smoke tests (-uiTesting: in-memory store, mock engine)
scripts/               build-ipa.sh, ci-test.sh, make-icon.py
project.yml            XcodeGen spec: the single source of truth for the Xcode project
```

- UI state lives on the main actor. Audio capture runs on the AVAudioEngine tap thread, and transcription and network calls run asynchronously off the main thread. Cancellation is explicit throughout.
- Storage layout: `Application Support/recordings/<UUID>/` holds the audio and `journal.json`, with data protection `completeUntilFirstUserAuthentication` so recording keeps working while the device is locked. Metadata lives in SwiftData. Transcripts, note versions and chat are stored as versioned JSON fields, which keeps migrations simple.
- Retries: the AI client retries 429 and 5xx responses and timeouts up to 3 times, with exponential backoff and `Retry-After` (capped). 401, 403 and 404 responses and malformed replies are never retried. Failed jobs are removed from the queue and show a Retry button, so nothing loops forever.

## Building

CI does everything. To build locally you need Xcode 26.x and XcodeGen 2.48:

```bash
xcodegen generate            # creates Denote.xcodeproj from project.yml
scripts/ci-test.sh all       # unit + UI tests on a simulator
scripts/build-ipa.sh 42      # unsigned dist/Denote.ipa (+ .sha256), build number 42
python3 scripts/make-icon.py # regenerate the app icon
```

`build-ipa.sh` archives a Release build for `generic/platform=iOS` with signing disabled, then packages `Payload/Denote.app`. It verifies the bundle ID, version and build, the commit stamp, the microphone usage string, the `audio` background mode, that the icon is declared and compiled, that the executable is arm64, that no simulator slices are present, and that the IPA contains no provisioning profiles or certificates.

### CI / releases

`.github/workflows/ios.yml` runs on macOS 26 with Xcode 26.6:

- **PRs and pushes:** builds and runs unit and UI tests on a simulator. The `.xcresult` is uploaded on every run.
- **Pushes to `main` and manual runs:** also packages the IPA and uploads it as an Actions artifact.
- **Tags `vX.Y.Z`:** additionally create a GitHub Release with `Denote.ipa` and `Denote.ipa.sha256`, then download the assets again to verify the checksum. The build number is the Actions run number.

To cut a release: update `CHANGELOG.md`, then `git tag v0.1.1 && git push origin v0.1.1`.

## What is verified where

| | Status |
|---|---|
| Compiles for iOS Simulator and arm64 device (Release) | CI |
| 79 tests (CI: 78 passed, 1 skipped — Keychain round-trip needs a signed build). Unit tests: persistence and relaunch, recorder state machine and interruptions (mocked), queue resume and failure, URL normalisation, client auth/404/429/5xx/malformed/streaming/cancel, SSE parsing, chunk coverage, notes parsing, citations, backup round trip and path safety, exports, redaction, Keychain | CI (simulator) |
| UI smoke tests: onboarding skip, empty library, settings and AI-off default | CI (simulator) |
| Real microphone capture, lock-screen recording, phone-call interruptions, Apple speech models, Groq upload, Live Activity / Dynamic Island, Feather signing and install, Shortcuts and Action Button | **Pending: owner's device test (checklist below)** |

## Device test checklist (after installing through Feather)

- [ ] Airplane mode: launch, skip setup, record and play back without any AI configured.
- [ ] Record ≥ 30 min with the screen locked; switch apps and return. Check the duration, playback and waveform. Then try a 90-min lecture.
- [ ] Pause and resume; take a phone call during a recording; connect and disconnect headphones; when storage is low, check the warning appears. Force-quit during a recording, relaunch, and recover it. Confirm the indicator turns off and nothing records after Stop.
- [ ] Local transcription in English (en-AU if supported): first-use model download, then offline use, timestamp taps, an unsupported language (expect a clear message), and Retry.
- [ ] Add your CLIProxyAPI URL and key, load models or type an ID, test the connection, generate notes, and ask a question. Also try an invalid key, an unreachable proxy, a long recording, Cancel and Retry.
- [ ] Export audio, transcript and Markdown; export a backup; update via Feather with the same identity. Check the data survives (or restore the backup). Check privacy settings, and that nothing is uploaded when AI is off.
- [ ] Live Activity: start recording, lock the phone; check the timer, Pause/Resume, Bookmark and Stop on the Lock Screen and in the Dynamic Island. After Stop it shows *Saved*; tapping opens the recording.
- [ ] Groq: paste a key, run Test Transcription, transcribe a real recording with *Transcribe With… › Groq Whisper*.
- [ ] Shortcuts: run *Start Recording* from the Shortcuts app or the Action Button. If anything is unavailable after signing, note it; core features don't depend on it.

## Known limitations

- Speech-model availability and supported languages depend on the device and iOS version; Denote checks at runtime and doesn't assume.
- Background transcription uses only the limited background time iOS grants. Unfinished jobs resume the next time Denote is opened. Recording stops if iOS terminates the app or you force-quit it; the audio up to that point is kept, minus the segment in progress.
- The on-device `SFSpeechRecognizer` fallback splits audio into roughly 50 s pieces, so words at piece boundaries may be imperfect. SpeechAnalyzer, the default on iOS 26, has no such split for merged recordings.
- The Control Center control and Shortcuts open Denote to start recording (iOS only lets apps start the microphone in the foreground); Stop, Pause and Bookmark work from the Lock Screen without opening it. While paused, the microphone input stays open (not recorded) so you can resume from the Lock Screen; the orange indicator therefore stays on until you stop. Library-wide search uses local keyword retrieval, not embeddings.
- Speaker diarization comes only from a remote engine that returns speakers; you can always label speakers manually.

## Troubleshooting

- **"Keychain unavailable… missing entitlement"**: your signing profile blocks Keychain access. Re-sign with a profile that allows it and enter the key again.
- **401/403** means the key is wrong. **404** means the base URL path or model ID is wrong. **429** means you are rate-limited; Denote waits and retries. **TLS failed**: fix the certificate or use Tailscale HTTPS.
- **Transcription unavailable or failing**: run Settings › Transcription › **Test Transcription** to see the exact error. Choose another language, download the speech model, or switch to Groq. Your audio is never lost; use *Transcribe With…* on the recording to retry with another engine.
- **Live Activity doesn't appear**: check Settings › Denote › Live Activities is on (iOS), and Denote › Settings › Recording › Lock Screen & Dynamic Island. If Feather removed the extension, reinstall without *Remove extensions*.
- **Recording didn't start from a Shortcut**: iOS only allows recording in the foreground after microphone permission has been granted. Open Denote once and record manually first.
- Settings › Privacy & Consent › **Diagnostics** shows a copyable report with no secrets or content.
