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
