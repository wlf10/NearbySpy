## NearbySpy 1.7.0

### One window instead of four

- The separate windows are gone. NearbySpy now opens as a single window with a
  sidebar: **Players, Server, Favourites, Settings**.
- `/nspy`, `/nspy server`, `/nspy favs`, `/nspy settings`, the hub tile and the
  minimap button all lead into that one window, each to its own tab.
- Nothing is drawn twice: no second frame, no second title bar, no leftovers of a
  previous window underneath the current tab.

### Players tab

- Three metric cards — detected, active in the last 5 minutes, factions — stretch
  across the top of the page instead of sitting in a small block in the middle.
- The level chart and the class panel line up with those cards; the chart takes
  the width of two cards, the classes take the third.
- Every row carries the class icon and a faction crest, so a name can be read
  without opening the card.
- A search field with a clear button sits next to the filters; it folds case and
  keeps up with Cyrillic, hyphens and dots.
- The list refreshes itself while the window is open: new channel messages and
  new sightings appear without reopening the tab.

### Server tab — more of the snapshot, less text

- Factions are a ratio bar now (Horde left, Alliance right) with their shares in
  per cent, instead of one line of text.
- All nine classes are listed with bars and percentages.
- New **Levels** block: average level, median, share of level 60 and six bars by
  decade, all computed from the snapshot itself.
- Top zones are ten rows with bars instead of five lines of text.
- A footer line shows your own local database: records kept and gear snapshots
  taken.
- Everything in the page is derived from the page height, so a taller window
  shows more data instead of empty space.

### Favourites — two sections, larger rows

- **Players** and **Items** are separate sub-tabs at the top, each list using the
  full height of the page: about 25 players or 23 items instead of 16 per half.
- Player rows carry the class icon and faction crest; item rows use a bigger icon
  and a larger font.
- An item tooltip opens next to the item's icon, and only when the cursor is over
  that icon — it no longer covers the row you are reading.
- Removing an entry is an explicit small **x** on the right of the row: clicking
  a row opens the player card or the item tooltip, it never deletes.

### Settings

- The settings page fills the whole window and splits into two columns: check
  boxes on the left, drop-downs on the right.

### Your data

- **The database keeps 25 000 records instead of 10 000** (about 48 % of the
  SavedVariables load limit), so much more history stays on this machine.
- **Players you starred are never evicted** when the cap trims the oldest
  records, and a favourite whose key changed (a realm name was added or changed)
  is matched by name, so the row keeps its class, level and last-seen time.
- The stale error log is cleared on update: `errLast` used to keep the text of
  errors that were fixed months ago, so "are there errors now?" had no answer.

## NearbySpy 1.6.7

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

### Fixed: a meeting just past the ceiling was lost instead of evicting an old one

- While evicting the oldest record the addon touched a counter table that was
  declared lower in the file, so in Lua 5.1 the name resolved to an empty global
  and the call failed — before the new player was written. Every encounter beyond
  the 10 000 ceiling was dropped in silence (33 failures in the live error
  log), and the database simply stopped growing.
- The table is now declared before it is used; eviction does what it says.

### Fixed: the realm is found again, and the "?" is gone from the list

- The client in Forever returns an EMPTY string from `GetRealmName()` every time.
  Over every session the saved `db.realm` key never appeared once, so the addon
  honestly fell back to `"?"` and stored records under keys like `Name-?`.
  Measured on a live save on 30 November: 5 552 of 10 142 records carried
  `realm="?"` — every one of your own sightings (unit 1 145, guild 104, chat 32)
  and 4 271 records from the channel, whose senders have the same problem.
- The question mark you saw in the list was that value being drawn as a realm
  badge on every second row. A row with an unknown realm now simply carries no
  realm line; "unknown" stays in the player card.
- Auto-detection walks every known path to the realm name — `GetRealmName`,
  `GetNormalizedRealmName`, `GetPlayerInfoByGUID` (every return value, not a
  fixed position), the Battle.net account record, the guild info and the guild
  roster — and accepts an answer ONLY if it matches a realm name from the site
  snapshot. Guessing was never an option: a wrong realm rewrites record keys and
  corrupts the upload. A cross-realm guild roster counts only when all of its
  rows agree.
- When the client stays silent, `/nspy realm` prints the realms known to the site,
  `/nspy realm 3` picks one, and `/nspy realm <name>` sets an exact name (case is
  preserved). `/nspy realm probe` shows what the client actually returns, which is
  what narrowed this down. Records of your own sightings are rewritten and
  re-keyed, duplicates merged; records from the channel are left alone, because
  their `"?"` is about another player.
- `/nspy mem` reported "own realm 0" on any database because it asked
  `GetRealmName()` too; it now uses the resolved realm.

### New: the PvE or PvP rules of your realm are named

- The client exposes no function that returns the realm type — a dump of 4 950
  client functions has none, only indirect hints. The addon now derives the rules
  from the realm name (`... PvE`, `... PvP`, `... RP PvP`), checked against all
  11 realms of the snapshot, and cross-checks the answer with your PvP flag.
- The flag is deliberately silent where it proves nothing: inside an instance, in
  a sanctuary and in your own capital it is cleared on every realm, so the addon
  says nothing rather than guessing. `/nspy realm` prints the rules of the
  selected realm and what your flag says; `/nspy realm <N>` warns in one line if
  the two disagree, and leaves the decision to you.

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
- The bundled snapshot refreshes weekly on its own, so the counter is not stuck in
  the past: it read 110 780 players while the site already knew 162 668.

### Improved: the inspection window keeps its item tooltips

- In a busy place the inspect window opened with icons, but hovering a slot gave
  an empty tooltip. The cause was the addon's own passive inspection: the client
  holds the data of ONE inspected player, and the passive queue sends
  `NotifyInspect` every 0.9–1.8 seconds while the queue is not empty — in a
  capital it never is, so it kept replacing the set the window draws tooltips
  from.
- The passive inspection now stands down while the inspect window is shown, and
  hooks `NotifyInspect` to notice an inspection it did not start (your click,
  another addon): the next request waits 6 seconds, so it cannot land while you
  are moving the mouse over the slots. Its own calls are told apart by a flag,
  otherwise the addon would put itself to sleep.

### Fixed: the inspect window opens on the first click

- The same single-slot limitation seen from the other side: the client allows one
  inspection at a time, and answering takes about a second while the passive
  queue asks every 0.9–1.8 seconds — so the slot was busy with our own request
  35–50 % of the time, and a click landing in that window was refused. The window
  stayed empty, or did not open at all.
- The addon now repeats your request after 1.0, 2.2, 3.5 and 5.5 seconds until it
  is answered, and the passive queue slows down for a minute afterwards so the
  next click does not run into it again. While your request is waiting, the
  passive inspection does not take the slot at all, and it steps aside for a
  player you are looking at (target or mouseover).
- Success is judged by the data actually being readable, not by the event
  arriving, and the check runs a fraction of a second later because the client
  fills the data in the next frame. When the data is there, no repeat is sent.
  `/nspy gear` prints the counters (`yours`, `clean`, `yielded`, `recovered`,
  `retries`, `gaveup`, `deferred`), so a failed window can be explained from the
  chat instead of guessed at.

### New: your own record is published to the channel

- Until now only encountered players travelled through the channel, so you ended
  up in someone else's database only when they saw you. Your character now
  publishes itself: name, realm, class, level, race, faction and zone, in the same
  queue as ordinary encounters — on login, on a new level (immediately), on a zone
  change and every 30 minutes.
- The receiving side marks such a record with a flag inside the existing mask (no
  new slot, older files keep parsing). The difference matters: an ordinary shared
  record carries the realm of the SENDER, while a self record carries the realm of
  the player it describes — this is how the site's realm-id map fills itself.

### New: /nspy me takes a snapshot of your own gear

- A character cannot inspect itself, and the offline 3D model build needs your own
  race, gender and 19 slots. `/nspy me` writes them into the saved file: name,
  realm, race (display name and model name), class, level, gender from `UnitSex`
  and the item IDs per slot together with their names.
- The saved file is written on logout or `/reload`, so run the command and then
  `/reload` — otherwise the snapshot never reaches the disk.

### Fixed: vendor prices no longer stop being recorded

- A vendor could carry a GUID the client marks as a secret value; comparing it
  with an empty string threw "attempt to compare a secret string value" and the
  vendor registration failed as a whole. A plain GUID behaves exactly as before,
  and a secret one falls back to the `name@zone` key.



### Fixed: the Exchange tab shows refreshes, not only brand-new players

- The tab listed only players the channel taught us for the first time. A refresh
  of someone you had already met updated the database and never appeared in the
  tab, so the tab stood still while the chat reported incoming rows.
- Refreshed records now carry their own mark (a third bit in the existing flag
  mask, no new record slot), and the tab counts them.

### Fixed: the Exchange tab counts arrivals while the window is open

- Chat kept reporting "5 new" from the channel while the tab number did not move:
  channel packets arrive without a sighting of our own, so they never entered the
  list the tab is built from, and the window only repainted on click.
- Incoming records now enter the buffer by their packet time, and the window
  repaints two seconds after the last arrival instead of waiting for a click.


### Fixed: live encounters no longer go missing while a big transfer arrives

- Receiving had one budget for everything: 120 messages a minute, shared with bulk
  transfers over the same channel. While a large transfer was arriving, ordinary
  packets from the capital were dropped as "rate limit" — live encounters were
  lost and the channel looked broken.
- Bulk and ordinary packets now have separate budgets (240 and 120 a minute) with
  a combined guard of 300, so a flood cannot get through by alternating the two
  kinds. Sending also gives every tenth message of a transfer to a waiting live
  record: a transfer in the head of the queue used to occupy the single send slot
  for its whole length, about 2.4 minutes, with nothing else going out meanwhile.
  Throughput is unchanged — the channel still carries about 65 messages a minute —
  but live sightings no longer wait for a transfer to finish.


### New: gender is recorded for every player you meet

- Gender is read whenever a player is observed and stored inside the existing flag
  mask, so no record grows and older files still parse. It is filled on first
  sighting and never overwritten, the same rule as race.
- Reason: the site's 3D viewer has to pick the right character model, and a female
  character rendered with the male model looks plainly wrong.

### Changed: the "Fresh" tab is now the sum of "New" and "Exchange"

- It used to be a bare five-minute window, so on a long session it read lower than
  the two tabs it is made of: an hour in a capital gave New 900, Exchange 400 and
  Fresh 60, three numbers that could not be compared.
- Fresh now counts its own window plus own finds of this session plus channel
  records of this session, so it is a superset of both. The "ACTIVE < 5 MIN"
  metric card keeps the pure five-minute count, as its label promises.

