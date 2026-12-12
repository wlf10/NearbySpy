## NearbySpy 1.7.4

### Fixed: the exchange channel was not joined at all

- The addon entered its channel with `JoinChannelByName` and never waited for the
  game's chat channels to become available. The channel number kept changing
  between sessions (6 → 5 → 1), the client never confirmed the join, and every
  packet raised a silent refusal. The addon now uses `JoinTemporaryChannel` (the
  call other channel addons use on this client), waits for chat readiness, retries
  up to 12 times, and respects combat and chat-messaging lockdown.

### Fixed: a refused send was counted as delivered

- `SendAddonMessage` returns a result code, and only `0` means success. Code `7`
  was treated as delivery, so records were marked as sent while the client had
  refused them. Non-zero codes now count as a failure and two code-7 answers ask
  for a re-join.

### Fixed: the channel vanished from chat when picked

- Showing the channel re-joined it once per chat window (ten times), which reset
  the user's window choice. Now it is one re-join per session.

### Changed: the exchange is invisible again

- The addon sends only addon messages, which no player sees in chat. A visible
  channel line is possible only through an explicit setting; a diagnostic probe
  that wrote `nearbyspy selftest` into the channel was removed.

### Added: diagnostics in SavedVariables

- `joinVia`, `joinWhy`, `joinTries`, `sendCode`, `e7`, `chanList`, `chanNoticeN`
  and `selfProbe` show whether the channel is truly joined and whether the receive
  path answers its own marker.

