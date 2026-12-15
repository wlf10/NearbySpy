## NearbySpy 1.7.7

### Fixed: the exchange channel keeps working

- After a disconnect or /reload the addon now rejoins the exchange channel by
  itself and retries the entry instead of staying off.
- The addon now uses a new exchange channel, the same for every updated client.
- A channel created by hand ("nspya") is no longer left.
- The previous exchange channel is left when the addon moves to a new one,
  so the channel list no longer keeps the old channel.
