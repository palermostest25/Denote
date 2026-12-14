# Changelog

All notable changes to Denote are documented here. Versions follow semantic versioning.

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
