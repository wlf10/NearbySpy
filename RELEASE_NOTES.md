## NearbySpy 1.7.5

### Fixed: the exchange channel went dead and the addon could not recover

- The exchange channel stopped being confirmed by the server: every send was
  refused while the addon kept trying to re-join the same dead channel.
- The addon now uses a new exchange channel, the same for every updated client,
  so the exchange works again.

### Fixed: picking the channel in chat made it vanish

- Showing the channel in chat no longer re-joins it, so it stays where you put
  it instead of resetting your chat windows.
- The old dead channel is no longer joined.
