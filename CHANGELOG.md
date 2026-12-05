Changelog
=========

1.2.0
-----

- `SyncState` replicates per player values to the room: only changed keys are sent at a fixed rate, keyframes for players who join late, removed keys, sequence checks, `onChange`, `onRemove`, and `sample()` to interpolate numbers on the server clock.
- `Rpc` calls functions on other players with `call`, `broadcast`, `register` and `registerAsync`, with replies, errors, timeouts and calls that fail when the player leaves.
- `Messenger` interface implemented by `Client` (`hasPeer` added), so both helpers can run on any transport.

1.1.0
-----

- Sessions: a dropped player keeps their id, name, data and room seat for the grace time and comes back with `Client.session`. Peers get `onPeerAway` and `onPeerBack`.
- Spectators: `spectateRoom`, `setSpectator`, `maxSpectators`, and spectators don't take player seats.
- Matchmaking queue with `findMatch`, `cancelMatch`, `onQueued` and `onMatched`.
- Every player's ping is shared with the room (`PlayerInfo.ping`, `onPings`).
- Chat history in `Room.history`, system messages (`onSystemMessage`) and `onChatMessage`.
- Clock sync keeps the lowest latency sample, plus `jitter` and `toLocalTime`.
- `Client.timeout`, `reconnecting`, `reconnectIn`, `onReconnecting`, `maxReconnectAttempts`, `onType` for custom server messages, `game`, `protocol` and extra `hello` fields.
- `Discovery` finds servers on the local network over UDP.
- Server plugins with `use()` and hooks (hello, canJoin, join, leave, away, back, chat, kick, host, playerData, roomCreate, roomClose, http and more), `room.system()`, `room.sync()`, `room.ext` and `client.ext`.
- Server options for name, game, protocol, unique names, grace time, ping broadcasts, chat history and LAN discovery.
- Host migration skips players who are away or spectating.

1.0.0
-----

- WebSocket client for hxcpp, HashLink, Neko, eval and JavaScript with `wss://` support on native targets.
- `Client` with rooms, quick join, events, binary relay, state, player data, chat, host tools, latency and server clock.
- `Http` and `Leaderboard` helpers.
- Node.js server with rooms, relay, heartbeats, rate limiting, origin checks and JSON leaderboards.
