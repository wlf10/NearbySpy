## NearbySpy 1.8.0

### Fixed: the database can no longer be lost in one silent moment

- On 29 November the client failed to read the saved file, and the addon — seeing
  no table — started a fresh one and wrote it over the old on the way out: 59 375
  records became 0, with nothing said in chat. The client log holds the reason:
  `Error loading .../NearbySpy.lua: constant table overflow`.
- The cause is a Lua 5.1 limit rather than one bad function: SavedVariables is
  compiled as a single chunk, and a chunk may hold at most 262 143 constants.
  Measured on files of this exact shape: 66 000 records still load, 68 000 do not.
  So the ceiling is about 65 000 records, and the 23 November database (81 347
  records, 46 MB) was already standing at 96 % of it — loading only by luck.
- The database now holds at most 10 000 records: about 2.4 MB, 15 % of the limit.
  The oldest records are evicted as new ones arrive, in one amortised pass every
  500 records rather than on every sighting. Age is taken from the packet time as
  well as from your own sighting, so a record learned through the channel is not
  thrown away as "ancient" only because you never met that player yourself.
- Eviction is announced rather than silent: the first pass in a session prints one
  line, and `/nspy mem` shows `records N of 10000` plus how many were dropped in
  total. On the live save (12 758 records) the cap kept the newest 10 000, aged
  from 3.8 to 10.5 hours.

### Improved: the DETECTED counter shows the full number, as the site does

- While the database was one big table, its size was the answer to "how many
  players do I know". With a record ceiling that is no longer true: the saved file
  keeps recent encounters only, and a counter on top of it would read 10 000
  forever.
- The full number already ships with the addon. `NearbySpy_Data`, the companion
  module, carries the site's census snapshot with `total`, `levels`, `classes` and
  `factions` ready to read, so the card, the faction line, the level chart and the
  class bars all come from it — with no walk over your database at all.
- The card label carries the snapshot date (`DETECTED · 30.11`): a number from the
  site is data as of a date, not a live counter, and it should not pretend
  otherwise. Without the data module the window falls back to local numbers.
- Windows stay local on purpose: "active < 5 min", 15m/1h and "new this session"
  describe the list in front of you, not the realm.

### Fixed: the census snapshot is updated on a schedule, not by hand

- The data file claimed "Auto-updated weekly", but nothing updated it: it stood at
  26 November with 110 780 players while the site already knew 162 668 — the
  counter would have been short by 52 000 and looked broken.
- `scripts/refresh_datapack.sh` now downloads the snapshot, verifies it in real Lua
  5.1 (compiles, `total > 0`, all 60 levels present), stamps the companion addon's
  version with the snapshot date, uploads both addons to the client with an md5
  check and rebuilds `dist/NearbySpy_Data-<date>.zip`. It runs weekly, Monday 09:15.
