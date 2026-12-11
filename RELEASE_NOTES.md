## NearbySpy 1.7.3

### Fixed: loot sources and player records were sometimes lost

- The client hands some strings as **secret values**: `type()` still says string,
  but any comparison raises "attempt to compare … (a secret string value)". Two
  collectors compared such a value before checking whether it could be read: item
  sources (239 failures in one session) and player records seen via target or
  mouseover (10 failures). Data was lost silently — no message, no row.
- A single helper now checks readability before any comparison, and all three
  places that touch client strings — loot sources, player records and race/faction
  learning — go through it.

### Fixed: the peer channel was hidden from chat even in debug mode

- After joining `nearbyspya` / `nearbyspyh`, the addon removed the channel from
  every chat frame. Membership and receiving kept working, so the channel looked
  dead while it was not. Debug mode now keeps the channel visible, and toggling
  `/nspy debug` shows or hides it to match.

### Added: a self-check of the receive path

- Once per session the addon sends a short marker into the channel and waits for
  its own echo, then writes the result to SavedVariables (`selfProbe`: `ok …ms`,
  `sent …` or `NO ECHO`). Together with `chanAny` / `chanSeen` this separates
  "nobody is writing in the channel" from "the receive path is broken" without a
  second player online.

