# Changelog

All notable changes to Denote are documented here. Versions follow semantic versioning.

## 0.4.0

### Added
- **Setup Assistant.** A guided first-run flow, also in Settings, with separate steps for Speech-to-Text (Groq or on-device) and the AI Assistant (CLIProxyAPI, OpenRouter, Ollama or custom).
  - The Groq key is tested automatically.
  - The assistant connects as you type and picks a model.
  - It warns when a Groq key or address ends up in the wrong place.
  - The last page offers to re-transcribe recordings that failed earlier and to create missing notes.
- **Ask by voice.** A microphone in Ask (per recording and across the library) records your question, transcribes it with your speech-to-text engine and sends it. The answer is read aloud, without citations or Markdown.
- **Ask** button in the library toolbar (⌘K) once the AI assistant is connected.
- *Set Up Groq* and *Set Up AI Assistant* buttons where transcription failed or AI isn't connected.
- One-tap "Transcribe N Failed Recordings Again" in Settings › Speech-to-Text.
- **Speaker identification.** The AI assistant labels who said what (*Speaker 1*, *Speaker 2*, or real names when they're mentioned).
  - Run it from the Transcript tab, or automatically after each transcription.
  - Speakers are colour-coded. Tap one to rename it, or give two speakers the same name to merge them.
  - Only text is sent. Notes use the speaker names.
- **Export documents.** Export as **PDF** or **Word (.docx)**, plus Markdown and text, with four templates:
  - **Meeting Minutes:** details and attendees, summary, discussion, decisions, action-item table and open questions.
  - **Executive Brief**
  - **Detailed Notes**
  - **Transcript:** speaker-labelled, with optional timestamps.

  Open it from the share button on a recording or from Notes.

### Changed
- Rebuilt the Ask box:
  - Return sends.
  - It grows to six lines.
  - The recording header and player collapse while you type, so the conversation stays visible above the keyboard.
  - It scrolls to the newest message, and the keyboard dismisses interactively.
- Settings are reorganised into **Setup Assistant**, **Speech-to-Text** and **AI Assistant · Notes & Ask**, with plain-language explanations.
- Groq is no longer offered as an AI assistant service, to avoid confusing it with CLIProxyAPI. Existing profiles keep working.
- Server addresses are completed automatically: `/v1` is added, and `http://` is used for local IPs.
- Groq model labels now say which to use: **Large v3 Turbo (Recommended)**.
- The Ask Your Library acknowledgement is remembered.
- **No more [S12] markers in text.** Notes and answers no longer show segment references at the end of sentences. Sources appear as small tappable timestamps instead, and exports are clean. New notes are asked not to include the markers at all.

## 0.3.0

### Added
- **Groq Whisper transcription.** Paste a free Groq key in Settings › Transcription. Choose large-v3-turbo or large-v3. Audio is uploaded in 8-minute parts with timestamps, and rate limits are retried automatically. It can also be an opt-in fallback when on-device transcription fails.
- **Transcribe With…** on every recording sends it to a specific engine (on-device, Groq or a custom server).
- **Test Transcription** in Settings speaks a sentence with the system voice and transcribes it with the selected engine, showing the result or the exact error.
- **Live Activity and Dynamic Island.** While recording, they show a live timer and title with Pause/Resume, Bookmark and Stop buttons. These work from the Lock Screen without opening the app. After you stop, the activity shows *Saved* and links to the recording.
- **Control Center / Lock Screen / Action button control**, and a Quick Record widget for the Home Screen and Lock Screen.
- New Shortcuts: *Start or Stop Recording*, *Stop Recording* and *Add Bookmark*.
- `denote://record`, `denote://recorder` and `denote://open?id=` links.
- Groq preset for AI notes and chat.
- Library filter chips, a sort menu (newest, oldest, longest, title), and suggested questions in Ask.
- iPad keyboard shortcuts: ⌘N record, ⌘, settings, Space pause/resume, ⌘B bookmark, ⌘↩ stop.

### Changed
- **Model selection rebuilt.** A searchable picker groups models by vendor and keeps chat-incompatible models apart. It remembers recent models, caches each provider's list (so it opens instantly and works offline), and accepts any typed model ID.
- The provider editor checks the connection automatically as you type ("Connected · N models"), preselects a sensible model, and has a show/hide toggle for the key.
- A model chip in Notes and Ask switches the model in place.
- The model list parser accepts OpenAI, Ollama and bare-array formats. Entries without an ID are skipped instead of failing the whole list.
- On-device transcription reserves the speech locale before use. It falls back to the on-device SFSpeechRecognizer if SpeechAnalyzer fails, and error messages now point to the fix.
- Redesigned recorder: larger timer, a smoother waveform drawn with Canvas, pulsing status, and a bookmark strip.
- Pausing keeps the microphone input open (without recording), so Resume works from the Lock Screen.

## [0.2.0] - 2026-12-14

Recommended first install.

### Added
- **Ask your library:** questions across all transcribed recordings (or one folder). Relevant excerpts are found on the device and only those are sent, after an explicit acknowledgement. Citations such as `[R2:S14]` are checked and link to the recording.
- Haptic feedback when recording starts and stops; a "Recording in progress" screen if you open a recording that is still being captured.

### Fixed / hardened
- Recording UI no longer re-renders the whole app 20× per second (smoother, less battery).
- Stopping returns immediately; merging segments into one M4A happens in the background, and transcription starts after it.
- Playback can never reconfigure or deactivate the audio session while a recording is running.
- Recording stops and saves automatically before storage runs out; a low-storage warning shows during recording.
- The audio tap follows the hardware input format, avoiding crashes when switching between Bluetooth and the built-in mic.
- Deleting a recording (including during transcription or chat) can no longer crash.
- If on-device transcription is refused while Denote is in the background, the job stays queued and resumes when the app is opened, instead of failing.
- Clear guidance when Apple's speech model must be downloaded first (needs internet once).
- The first-recording consent notice no longer occasionally stops the recorder from opening.

## [0.1.0] - 2026-12-14

First release. Unsigned IPA for signing and installing with Feather.

### Added
- One-tap recording with pause/resume, bookmarks, live level meter, input route display and storage warning. Recording continues in the background while the audio session is active.
- Crash-safe capture: gapless ~60 s AAC segments plus a journal; launch-time recovery of interrupted or orphaned audio (never deleted without consent); segments are merged and verified into a single M4A after stopping.
- Interruption, route-change and media-services-reset handling; auto-resume only when iOS allows it and you hadn't paused.
- Library with search (titles, transcripts, notes), favourites, folders, date sections, status badges, rename/move/export/delete.
- Playback with scrubber, ±15 s skip, 0.75–2× speed, bookmark jumps and transcript follow-along.
- On-device transcription with Apple SpeechAnalyzer/SpeechTranscriber (speech-model download via AssetInventory) and an on-device-only SFSpeechRecognizer fallback; persistent, resumable job queue with progress, cancel and retry; transcript editing and speaker labels with the original preserved; manual transcript entry.
- Opt-in remote transcription through any OpenAI-compatible `/audio/transcriptions` server (faster-whisper / WhisperX), chunked with timing offsets.
- Bring-your-own AI: multiple OpenAI-compatible provider profiles (CLIProxyAPI, OpenRouter, Ollama, custom), keys stored in the Keychain, model discovery, connection test, streaming, bounded retries with Retry-After.
- AI notes from templates with hierarchical chunking for long recordings and explicit coverage; versioned regeneration; manual edits; links from action items to their source segments.
- Recording-scoped AI chat with local retrieval and validated segment citations.
- Exports: Markdown, text, SRT, M4A, chat transcript. Full backup and restore (`.denotebackup`, never includes credentials).
- App Intents / Shortcuts: Start Recording, Open Recorder, Open Latest Recording.
- Onboarding (skippable), first-recording consent notice, privacy page, secret-free diagnostics.
- CI: simulator unit and UI tests, a verified unsigned arm64 IPA, and tag-driven GitHub Releases with a SHA-256 checksum.

### Known limitations
- Not yet tested on a physical device or through Feather (see the device checklist in the README).
- No Live Activity or library-wide chat yet.
- The Keychain round-trip unit test is skipped on CI because unsigned simulator builds have no keychain entitlement; error mapping is covered by other tests.
