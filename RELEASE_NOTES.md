## NearbySpy 1.7.10

### Changed

- The Server page is now called **Statistics**. The prime-time heat map is gone;
  the level chart covers levels 1-59, and level-60 players are shown in a
  separate card beside it with a class breakdown. Hovering a class column shows
  its count and share.
- Exchange channels show up in the chat channel lists again after
  `/nspy peer chat on` (they stay hidden otherwise).

### Fixed

- Data exchange no longer stalls for minutes when the server starts throttling
  the exchange channel: the addon pauses and resumes as soon as the server
  allows messages again, so records keep flowing instead of piling up.
