## NearbySpy 1.7.5

### Fixed: the exchange channel

- The exchange channel stopped being confirmed by the server: every send was
  refused while the addon kept trying to re-join a dead channel.
- The addon now uses a new exchange channel, the same for every updated client,
  so the exchange works again.
- The channel no longer re-joins itself when it is shown in chat, so it stays
  where you put it instead of resetting your chat windows.
