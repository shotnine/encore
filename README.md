# Encore

A player for the covers in your iPhone's voice memos. It listens to each recording on the phone, puts
takes of the same song together even if none has a name, and plays them like a music app: shuffle,
repeat, queue, playlists, lock-screen controls and lyrics that follow your singing.

iOS doesn't let apps read the Voice Memos library, so Encore plays copies:

- **A few at a time:** in Voice Memos, select recordings → Share → Save to Files → On My iPhone → Encore.
- **Everything at once:** `tools/voice-memos-from-iphone.py` on a Linux computer (backup → extract → send).

Listening uses Apple's on-device speech recognition. If you turn on lookup, short phrases that repeat
in your recordings are sent to [LRCLIB](https://lrclib.net) to find song names and lyrics.

- `./check.sh` tests the sorting, naming, lyrics timing and queue on Linux.
- `./build.sh` builds the IPA with xtool (`--same` keeps the version).
