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

