## NearbySpy 1.7.8

### Changed: one exchange channel for everyone

- The addon now uses a common exchange channel that no longer depends on the
  addon version, so players on different updates see each other; a
  version-specific channel is kept as a spare.
- A short pause before joining the channels after /reload gives the chat system
  time to settle, so the first entry is confirmed instead of being refused.
