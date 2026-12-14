# Changelog

All notable changes to Denote are documented here. Versions follow semantic versioning.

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
