## NearbySpy 1.7.2

### Fixed: the channel timer died on its first tick in 1.7.1

- In 1.7.1 the background tick that drains the exchange channel stopped after its
  very first run. On a live save this read as `timerTicks=1`, `timerSent=0`,
  `channel=0`, `addonIn=0`: the addon did not re-join the channel after a reload,
  received nothing, and its own queues only filled up and were trimmed.
- The cause was a helper declared **below** the timer in the file. Lua 5.1 sees a
  local only after its declaration, so the call resolved to an empty global and the
  tick body failed — with nothing said anywhere.
- The helper is now a global function like the other things the tick calls, and the
  tick body is wrapped: an error inside it is counted (`timerErr`, `timerErrLast` in
  the saved file) and the next tick is always scheduled. It can no longer stop
  silently.
- If you are on 1.7.1, updating to 1.7.2 is what restores channel exchange.

