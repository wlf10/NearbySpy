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

### Removed: leftover debug probes

- The addon no longer ships its diagnostic probes: the /who test harness
  (`/nspy whotest`, `/nspy whostop`, `/nspy whochat`, `/nspy whohw`, the
  "who hw" scan route) and the one-off channel checks from this release cycle
  (`/nspy peer join`, `/nspy peer wiretest`, `/nspy shellprobe`) are gone, with
  their helper code — about a thousand lines. The assisted `/nspy who` scan and
  the SavedVariables diagnostics stay.
