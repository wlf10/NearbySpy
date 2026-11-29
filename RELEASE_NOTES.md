## NearbySpy 1.7.0

### Improved: /nspy ask answers you in chat, both ways

- The request itself worked all along, but its arrival was invisible: everything
  about an incoming answer went through the debug channel, which prints to chat
  only when debug mode is on. A live save showed `askSent=1`, `askIn=12` and
  twelve merged records while the chat stayed silent, so the command looked dead.
- Each answer now prints one line per peer with the row count and how many were
  new or updated. Silence is reported too: after two minutes without an answer you
  get "no answer yet, the window is open", and a window that closes with nothing
  in it says so instead of vanishing.

### Fixed: a reload no longer throws away an answer in flight

- A request was remembered only in memory, so `/reload` or a client restart made
  every arriving answer a stranger's: the log said "answer ignored: no open
  requests" and the peer's packets were dropped while it was still sending them.
- The request's nonce, addressee, deadline and row count now live in
  SavedVariables, and an answer arriving after a reload is matched against them.

### Improved: what /nspy ask brings now shows up in the Exchange tab

- The tab listed only players the channel taught us for the first time. An answer
  that refreshed records you already had updated the database but never appeared in
  the tab, so the tab stood still while the chat reported incoming rows.
- Answers to your own request now carry their own mark (a third bit in the existing
  flag mask, no new record slot), and the tab shows them.

### Fixed: the Exchange tab counts arrivals while the window is open

- Chat kept reporting "5 new" from the channel while the tab number did not move:
  channel packets arrive without a sighting of our own, so they never entered the
  list the tab is built from, and the window only repainted on click.
- Incoming records now enter the buffer by their packet time, and the window
  repaints two seconds after the last arrival instead of waiting for a click.

### Improved: one answer carries 600 records instead of 300

- A three-hour request against a live save found 506 usable records, and the old
  ceiling cut it to 300 of 506. The cost of a full 600-row answer is about 120
  messages, roughly two minutes of channel at one message per 1.2 seconds.
- The queue that holds incoming answer rows was raised with it, so the tail of a
  long answer no longer disappears silently.

### Fixed: a big answer no longer silences live traffic

- Receiving had one budget for everything: 120 messages a minute. A full answer
  uses almost all of it, and while it was arriving, ordinary packets from the
  capital were dropped as "rate limit" — live encounters were lost and the channel
  looked broken.
- Answers and ordinary packets now have separate budgets (240 and 120 a minute)
  with a combined guard of 300, so a flood cannot get through by alternating the
  two kinds. Sending also gives every tenth message of an answer to a waiting live
  record: an answer in the head of the queue used to occupy the single send slot
  for its whole length, about 2.4 minutes, and nothing else went out meanwhile.
  Throughput is unchanged — the channel still carries about 65 messages a minute —
  but live sightings no longer wait for an answer to finish.

### New: /nspy askall walks the peers of the channel one at a time

- `/nspy askall 180` asks every peer who has spoken in the channel, one by one,
  each for three hours of their records. The list comes from the channel itself,
  so there is nothing to type: on a live save it found 20 peers, about 15 minutes
  of walking.
- The next request goes out only when the previous answer has drained and 45
  seconds have passed, so two answers never compete for the channel. Each peer
  asked is announced in chat; `/nspy askall stop` and `/nspy askall status`
  control and inspect the walk, and it survives `/reload` because its state lives
  in SavedVariables.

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

### Changed: /nspy ask and /nspy askall are not in the help window

- Both commands work as before, but they exchange databases between your own
  installations, so they are not part of the everyday command list. Their chat
  output is one line per step and nothing else.
