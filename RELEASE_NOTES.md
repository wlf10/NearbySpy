## NearbySpy 1.7.1

### Item tooltips now show the stats of the item you actually wear

- Many green items drop with a **random enchantment** — "of the Bear", "of the
  Eagle" and so on. The base item has no stats at all: they belong to the suffix of
  that particular instance. The tooltip used to look the item up by its number, so
  such a piece showed nothing but "Binds when equipped / Neck / Requires level 27".
- The gear snapshot now keeps the **item link** for every slot whose link carries a
  suffix, an enchant or gems (a plain link is rebuilt from the number and is not
  stored, so the saved file does not grow). The tooltip uses that link, so it shows
  exactly what the game shows on the worn item.
- Favourites remember the link too, so an item starred from a player card keeps its
  real stats. Items starred before this update get them after being re-starred once.

### Money is always three parts, with the carry

- 19 800 copper is printed as **`1g 98s 00c`**, never `198s 00c`: silver cannot go
  past 99, and silver and copper are padded to two digits (`0g 00s 05c`).

### Fixed: an answer to a database request no longer waits for other traffic

- The answer to an incoming `/nspy ask` was queued inside the same routine that
  drains outbound records, and that routine only ran when there was something to
  send. A player standing in a city with no new sightings to report had an empty
  queue — so the answer was prepared and never sent. A walk over eleven peers
  (`/nspy askall 720`) came back with zero answers for exactly that reason.
- An answer now counts as work on its own and leaves on the next timer tick.

### Layout: the tab strip lines up with the cards

- The filter strip (All / Fresh / New / Exchange new, the search field and the
  counter) now ends exactly where the three metric cards end.
- The player list keeps its own right inset: the scroll bar lives there, and
  stretching the list pushed the bar outside the cards.
- The page's left padding is down to 2 px.

