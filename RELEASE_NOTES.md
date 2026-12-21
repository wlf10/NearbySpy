## NearbySpy 1.7.9

### Fixed

- Data exchange no longer stops when the server refuses an exchange channel
  name: the addon switches to another channel by itself and comes back to the
  refused one later.
- The exchange channels are hidden everywhere now: no channel messages or join
  notices in chat windows, and no entries in the chat channel lists.

### Changed

- Exchange channels are re-created for each session, so a stuck name can no
  longer block sharing; players on older versions stay visible through the
  common channel.
- Each player now sends data into one of the three exchange channels picked by
  character, while listening to all three, so the traffic is spread across the
  channels.
