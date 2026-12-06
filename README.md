# NearbySpy

A WoW addon that passively records **players you encounter** into SavedVariables.
Install and play — nothing to click. To feed the statistics site (RealmPulse,
realmstats.net) upload your `SavedVariables/NearbySpy.lua` file there after
logging out; the addon never uploads anything to a web server. Optional in-game
peer sharing is on by default (`/nspy peer off` to disable).

## What it does

Passive collection (the main mode, works on its own):

- **Target, focus, mouseover** — everyone you look at.
- **Nameplates** (`nameplate1..40` + a 2-second tick) — exact coordinates;
  in the current beta nameplate events are silent, kept in case they return.
- **Party/raid** — the full roster on changes.
- **Guild** — roster (level, class, zone of every guildmate), refreshed every 10 min.
- **Chat** (`CHAT_MSG_SAY/YELL/CHANNEL`) — the speaker's name from /say, /yell
  and channels (trade, local defense, etc.) without class/level/zone: city
  channels show players the other sources never reach.

For each player it stores: name-realm, class, level, faction, race, zone/map,
coordinates, first/last seen time, encounter counter (a new encounter = a gap
longer than 10 minutes), source (unit/who/guild/chat).

Everything is written to `WTF/.../SavedVariables/NearbySpy.lua` (the global
`NearbySpy` table).

## Your own journal: /nspy me

Besides the player database, the addon keeps a journal of **your character**:

- playtime (per session, per day, total) and how many sessions you played;
- zones with the time spent in each and how often you entered them;
- level, XP percentage, level-ups, deaths, money;
- players you met this session and how many of them were new to the database.

The journal is a bounded section of the same SavedVariables file (`db.journal`:
40 sessions, 30 days, 25 zones per character), so the site can read it from the
upload you already make — the addon itself still sends nothing anywhere.

```
/nspy me        -- print the summary in chat
/nspy journal   -- same thing
```

Playtime is counted from a one-minute heartbeat, not from "login until logout",
so a client that crashes does not add its offline hours: the next login closes
that session at its last heartbeat and marks it truncated.

Outside the game: `python3 scripts/parse_journal.py <SavedVariables/NearbySpy.lua>`
prints the same numbers (add `--json` for a machine-readable report).

## Player card: "who was that?"

Click any row in the player window — or type `/nspy card <name>` — to open the
card of that player. The layout follows the game's own character sheet: the
player's **3D model sits in the middle of the equipment cells**, and the
description is a column on the right.

**Equipment grid** — 8 cells on the left, 8 on the right and 3 underneath, the
same arrangement as the character frame:

| Left (8) | Right (8) | Under the model (3) |
|---|---|---|
| head, neck, shoulder, chest, waist, legs, feet, shirt | wrist, hands, back, two fingers, two trinkets, tabard | main hand, off hand, ranged |

A cell shows only the icon, like the game. An empty cell shows the faint
silhouette of that item type (the client's own `UI-PaperDoll-Slot-*` art).
Hover a cell for the game's own item tooltip — armour, damage, stats,
requirements — with where the item comes from appended below it; click it to
keep the item in favourites.

**The 3D model** is the player's own body, restored from the model id that the
passive inspector captured the last time he was inspected; the gear from the
same snapshot is then tried on it, and the mouse wheel turns the model. If the
snapshot has no model id (it predates this feature), the card honestly says so
and shows *his gear on your own character* instead. If the record came from
another client over the channel, the model id travels with the packet too — but
only from clients that have been updated.

**The description column** carries class (in class colour), level, faction, race,
realm, zone, first/last contact, encounter count, source, equipment summary
(item level, number of items, snapshot time), which 3D mode is in use, and
whether a talent build was captured.

**Where items come from.** The card records three kinds of source, all collected
by the addon itself: "Made by" (recipes from a profession window you opened),
"Sold by" (merchants whose window you opened) and "Drops from" (corpses you
looted). The game client ships no server loot tables, so a source you never saw
is reported as "Source unknown so far" — the tables fill up as you play.

**Favourites.** The star next to the player's name keeps him; a click on an item
cell keeps that item. `/nspy fav` opens the favourites window with both lists
(click a player there to open his card, click an item to drop it from the list).
Starred players are also marked with a star in the main list. Everything is kept
in SavedVariables, so it survives a relog.

Everything on the card is read from the player record, so it works for players
met by another client through the sharing channel too. Two honest notes: a
numeric stat sheet (health, mana, strength…) is **not** shown, because the
client gives no API for another player's stats; and "no equipment snapshot" in a
row that came over the channel means nobody has inspected that player yet — gear
arrives in the channel only from clients that did.

## Assisted mode: /nspy suggest

Since build 1.60.1.70291 the server answers `/who` **only to a physical click**
(a hardware gate — programmatic who is dead). So it works like this:

1. Type `/nspy suggest`.
2. The addon types the next query into the who search box (splitting
   overflowed replies by class) and tells you in chat to click the button.
3. You click the search button — the addon collects the reply and types the
   next query.
4. Stop: type `/nspy suggest` again.

Your only job is clicking the search button — no typing required.

## Installation

1. Copy BOTH folders — `NearbySpy` and `NearbySpy_Data` — into
   `World of Warcraft/_classic_beta_/Interface/AddOns/`. `NearbySpy_Data` is the
   weekly census snapshot behind `/nspy server`; without it the other windows work
   normally and that one window says the module is missing.
2. Enable the addon on the character select screen (if flagged "out of date" —
   tick "Load out of date add-ons").
3. Enter the game — no startup chat message unless debug mode is enabled.
   Existing `announce` settings are preserved; `/nspy announce` toggles encounter messages.

## Commands

| Command | What it does |
|---|---|
| `/nspy` (or `/nearbyspy`) | window listing recorded players |
| `/nspy help` | in-game command reference window |
| `/nspy suggest` | assisted /who mode: the addon types the query, you click search |
| `/nspy count` | counters + debug summary |
| `/nspy announce` | toggle "first seen nearby" chat messages |
| `/nspy debug` | debug mode: on → logs (digests, scan progress, gate blocks) in chat; off → stealth mode, logs only to the SV ring |
| `/nspy peer on` / `off` | opt in/out of in-game channel sharing; on by default |
| `/nspy peer new` | list what arrived over the channel (persisted, survives relog) |
| `/nspy peer` | channel and queue status |
| `/nspy reset` | clear the database |
| `/nspy server` | server census window (ships with the NearbySpy_Data module) |
| `/nspy menu` | hub menu window (also: left-click the minimap button) |
| `/nspy card <name>` | player card: 3D model, gear with item tooltips, description |
| `/nspy fav` | favourites window (starred players and items) |
| `/nspy minimap` | show/hide the minimap button |
| `/nspy settings` | settings window (peer sharing, interface language, heatmap timezone) |

## In-game peer sharing (on by default)

The channel is joined automatically on login (`/nspy peer off` opts out).
`/nspy peer on` re-joins `nearbyspydata` on the current realm. Only the first
locally discovered record with a known class and level is queued; subsequent
updates and records received from peers are not sent.

Message format, protocol **N7** (13 or 14 fields, `;`-separated; the 14th is a
tail of values that did not fit a code):

```
N7;game;realm;name;class;level;race;faction;zoneId;x;y;time[;tail]
```

`class`, `race`, `faction`, `game` and `realm` travel as one-character codes
(finite sets); a value outside the built-in table is sent as text in the tail,
so a new realm or a custom race is never lost. `realm` is a base36 index into
the realm table, and `time` is the observation moment in base36 seconds — both
exist to keep records small: a 240-byte message carries 5 records instead of 2,
which doubles the channel throughput at the same send interval.

`zoneId` is the map id (a number, identical in every client language), `x`/`y`
are map coordinates 0..1. The localized zone name travels once per zone per
session, as a fallback for clients that cannot resolve the id. `0`, `?` and `-`
mean "the sender did not know" — nothing is invented. No chat text is ever
sent, and the packet is capped at 240 bytes (a chat message is limited to 255
bytes by the client). An oversized packet loses the zone name first, then the
coordinates, instead of being dropped whole.

Every older format (**N2** … **N6**) is still accepted, so a client that has not
been updated keeps working in both directions; `/nspy peer proto` switches
sending back to **N5** (text fields) if the channel still has old clients. A
packet in a newer format is ignored by an old client instead of being
half-parsed.

### Gear and builds travel the same channel

A second packet type **G7** carries what the passive inspector already collects
for players you meet — the equipped items and the talent build:

```
G7;game;realm;name;time;flags;gear[;talents[;modelID]]
```

`flags` carry `g` (gear present), `t` (build present) and `m` (model id
present) in that order — the fields follow the same order:
`gear`, `talents`, `model id`. Older clients ignore the unknown flag letter and
read the same field positions, so the packet stays compatible in both
directions; the model id is dropped first when a message would exceed the
240-byte cap, and the gear last. `gear` is a bit
stream in base64: a 19-bit bitmap of which slots are filled, 8 bits of item
level and 20 bits per item id, in ascending slot order — the slot number is not
sent because the bitmap already carries it. Measured on 849 live snapshots, the
text form (`1:20521,2:276740,…`) takes 115 characters and this one 51, which is
what keeps the worst real snapshot inside a single 240-byte message (151 bytes).

The talent import string is *not* re-encoded: it is already built from the
base64 alphabet, so any repacking would return the same bits.

Gear packets are queued separately and only sent while the encounter queue is
empty — a 133-byte snapshot must never push out the 47-byte encounters, and the
server allows roughly ten messages a minute on this channel. A snapshot from a
peer is never re-sent, and an incoming snapshot is applied only when it is newer
than the one already stored, so a stale packet cannot overwrite your own
inspection. `/nspy peer gear` shows the counters, `/nspy peer gear on|off`
toggles sharing, `/nspy peer seed N` re-queues N already collected snapshots.
Queue limit: 60; age limit: 120 seconds; at most one send per 10 seconds,
on a mouse click. Messages are hidden from ordinary chat windows but visible
to channel members and the game server. Peer data is untrusted and can be
inaccurate. `/nspy peer off` leaves the channel and clears the pending queue.
There is no web-server upload. The channel itself is shared by the whole
cluster, so packets from other realms can arrive too: they are accepted and
marked with their realm unless you turn off *Accept other realms* in the
settings. Received records are never re-sent.

### Diagnosing the peer channel

`/nspy debug` prints peer activity to chat (and always into the SavedVariables
ring, so it can be read after logout even in stealth mode):

- `Peer queued: Name (MAGE 20, forever) q=3` — a record passed every gate and
  waits for a mouse click;
- `Peer sent: Name q=2 sent=7`, `Peer send blocked: channel nearbyspydata not
  joined` (once a minute), `Peer send error: …`;
- `Peer in: Name MAGE 20 (Alliance) new` / `… merged` — `merged` means a valid
  packet refreshed a player already in the database: that is the proof the
  channel is alive, because such rows keep their original source;
- `Peer in: … [realm=CAMWOW EU4 Realm 6 PvP]` — the realm suffix appears only
  for another realm; the channel is cluster-wide, so such packets are kept and
  marked `peerRealm` / `peerForeign` on the row;
- `Peer rejected: bad level` (and the other gate names) — logged once per
  session, never per packet;
- `Channel notice: …` — join/leave notices for the channel, i.e. who is in it.

`/nspy peer` prints the live counters plus the counters of the previous session
(persisted in `db.debug.peer`).

The player window has a single exchange filter (4th tile, next to All/Fresh/New)
and `/nspy peer new` prints the same list in chat. Both read `peerAt`/`peerNew`,
which are stored on the player row, so the list survives a relog. The tab itself
is scoped to the current session — `/nspy peer list` is what shows everything
the channel ever delivered:

- rows first learned from a peer carry `peerNew` (tag `new` in the list);
- a packet that only refreshed a player we already knew sets `peerAt` alone
  (tag `upd`) — that is the honest answer to "is the channel alive";
- the CONTACT column in the exchange list shows the packet arrival time, not our
  own last sighting;
- the settings window has **Accept other realms** (`db.peerAllRealms`, on by
  default). Off rejects foreign packets at the gate and hides the rows already
  stored (nothing is deleted), and the export skips them too;
- the realm under a player's name and the realm selector both use region plus
  ruleset (`EU PvP`, `EU PvE`, `EU RP PvP`), because the cluster's realms differ
  only by shard and number. The full realm name is still stored with every
  record and shown in the tooltip. The ZONE column always means a location: peer
  packets carry no zone, so those rows show `?` there.

## Sharing the data

File: `WTF/Account/<ACCOUNT>/SavedVariables/NearbySpy.lua`
(written on logout or `/reload`).

## Limitations (honest list)

- Programmatic `/who` is dead since build 1.60.1.70291 — physical click only (see suggest).
- `/who` shows only your own faction — full coverage needs characters of both factions.
- Sees only what the client exposes: mouseover/target within visibility range,
  combat log participants, your own guild only.
- Cannot see stealthed players (the Blizzard API doesn't expose them).
- Level is unavailable from the combat log — those entries have class/race but no level.

## Localization

English (default), Simplified Chinese, Russian, German, French, Korean.
The window uses the client's own font, so every client locale renders natively.

## License

MIT.
