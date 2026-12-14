## NearbySpy 1.7.5

### Fixed: the exchange channel went dead and the addon could not recover

- The channel `nearbyspya` stopped being confirmed by the server: the client
  reported the channel locally (id 3, 25 members) while no join notice ever
  arrived, and every addon send was refused with result code `7` — whether the
  channel was addressed by number, by name or by number-as-string. The addon
  kept trying to re-join the same dead channel.
- The exchange channel is now created anew every UTC day:
  `nspy` + base36(day number) + faction suffix (for example `nspyg2ha` for
  Alliance). The day number comes from the game's server time, so every updated
  client computes the same name with no coordination, and the name changes at
  00:00 UTC on its own.
- A fresh channel is healthy again: send result code `0`, the addon's own
  packets echo back, and the receive counters grow.

### Fixed: picking the channel in chat made it vanish

- Showing the exchange channel backed itself with a channel re-join whenever the
  client lacked the chat API, and a re-join is a leave-and-enter that resets the
  chat window choice. Showing the channel now only adds or removes channel lines
  in chat windows and never re-joins anything.
- The old channel `nearbyspya` is no longer joined at all: it is dead (empty,
  never confirmed), so holding it only cluttered the channel list.

### Fixed: the minimap button disappeared after /reload

- The button was created only on `PLAYER_LOGIN`, which the client fires once per
  game session — after a `/reload` the icon stayed gone until the game was
  restarted. It is now also built on `PLAYER_ENTERING_WORLD` (the builder is
  idempotent, so no second button appears).

### Added: diagnostics for the next round

- `scanErrLast` keeps the text of a nameplate scan error (the counter alone —
  `scanErr = 63` — could not explain anything, the text was swallowed by
  `pcall`).
- `chanName`, `chanIdNow`, `joinTried` and `relogN` show which channel name is
  in use today, whether the channel really exists, what each join attempt
  returned and how many channel rebuilds happened.
- `/nspy peer join [name]` and `/nspy peer wiretest` print the same facts into
  chat, so a single command answers what previously took several reloads.

### Fixed: a release archive missed the player card file

- `NearbySpy_Card.lua` was listed in the TOC but missing from every archive
  since 1.7.0, so the client could not load the addon from the downloaded zip.
  The packaging list now includes it.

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

