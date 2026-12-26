# Encore

A player for the covers in your iPhone's voice memos. It listens to each recording on the phone, puts
takes of the same song together even if none has a name, and plays them like a music app: shuffle,
repeat, queue, playlists, lock-screen controls and lyrics that follow your singing.

iOS doesn't let apps read the Voice Memos library, so Encore plays copies:

- **A few at a time:** in Voice Memos, select recordings → Share → Save to Files → On My iPhone → Encore.
- **Everything at once:** `tools/voice-memos-from-iphone.py` on a Linux computer (backup → extract → send).

It also records: pause and resume, record over a part, trim, cut, undo, enhance with optional reverb, and
new takes straight into a song with its lyrics on screen. Edits keep the original until you delete it.

Listening uses Apple's on-device speech recognition. If you turn on lookup, short phrases that repeat
in your recordings are sent to [LRCLIB](https://lrclib.net) to find song names and lyrics.

## Install

Add the shotnine source to AltStore or SideStore: `https://raw.githubusercontent.com/shotnine/altstore/main/source.json`.
For this app on its own: `https://raw.githubusercontent.com/shotnine/encore/main/altstore/source.json`.
Or download the IPA from the [releases](https://github.com/shotnine/encore/releases). Needs iOS 17 or later.

This is an early version and hasn't been tested widely on iPhones yet.

## Build

- `./check.sh` tests the sorting, naming, lyrics timing and queue on Linux.
- `./check-mac.sh` tests playing, joining and saving sound on macOS (in a WSML virtual machine).
- `./build.sh` builds the IPA with xtool (`--same` keeps the version).
