Changelog
=========

Server 1.5.0
------------

- Community endpoints under `/community`: active visitor and logged in counts, Discord login checked on the server, friend codes, friend requests by Discord username or code, accept, decline, cancel and remove, and who of your friends is online. Saved next to `--data` or in `--community-data`. Turn them off with `--community false`.
- CORS answers allow the `Authorization` header.

1.7.0
-----

- Faster native sockets: frames and the handshake are read through a 16 KB buffer instead of one system call per byte, and frames are written with one allocation and a 32 bit mask.
- DNS answers are cached for `WebSocket.dnsCacheSeconds` (300 by default), so reconnects skip the lookup. `Client.connect` resolves the host in the background while the socket opens, and `WebSocket.prewarm(url)` can do it ahead of time. A failed connect forgets the cached address.
- Message batching: the client asks for it in `hello`, and the server sends everything it produced in the same tick as one `batch` frame. Binary frames and closes flush the batch first, so order is kept. Clients that do not ask get single messages as before.
- Messages sent while reconnecting are queued (`queueWhileOffline`, up to `maxQueued`) and sent after `welcome`. Room messages are only sent when the session was resumed, and queued requests fail if the client gives up.
- The first reconnect after a drop happens after `firstReconnectDelay` (0.25 s) instead of the full delay, and every delay gets `reconnectJitter` so players do not all reconnect at once.
- `Client.pingNow()`, `Client.batching` and `Client.queuedMessages`.

1.6.0
-----

- Private messages: `Client.whisper(to, text)` sends to a player by id or name anywhere on the server, `onWhisper` receives them, limited by `whisperLimit` per 10 seconds.
- Invites: `Client.invite(to)` asks a player to join your room, even a private room with a password. The guest gets `onInvite`, `pendingInvites()`, `acceptInvite(room)` or `declineInvite(room)`, and the host hears back through `onInviteAnswer`. Invites last `inviteMs`.
- `Client.block` and `unblock` stop whispers and invites from a player.
- Room votes: the host calls `startVote(options, question, seconds)`, players answer with `vote(option)`, everyone gets `onVoteStart`, `onVoteUpdate` and `onVoteEnd` with the counts and the winner. Votes end early when every player voted, spectators cannot vote, ties are broken at random by default, and a room's active vote comes with the room to players who join late.
- Server hooks `whisper`, `invite` and `voteEnd`.

1.5.0
-----

- Online player list: the `players` message and `Client.listPlayers(callback)` return everyone on the server with their ping, away state and public room. The `playerInfo` hook adds fields, which the client keeps in `extra`.
- The `nameAllowed` hook lets plugins reserve names, for accounts. `uniqueName` respects it even without `uniqueNames`.
- `server.setName(client, name, force)` renames a player from the server; with `force` anyone else using the name is moved off it. `Client.onRenamed` is called when the server changes your name.

1.4.0
-----

- `ServerList` keeps a list of public servers from JSON text, files or URLs (`load`, `loadData`, `fetch`, `add`, `remove`), checks each one for ping, players, rooms and version with `refresh`, marks servers made for another game or protocol, sorts them with `sorted` and picks the best with `best`.
- `Http.timeout` and a per request timeout on `Http.request`, `Http.getJson` and `Probe.server`, so sleeping free cloud hosts have time to wake up.

1.3.0
-----

- Reactions: `Client.react(emote)` sends a short emote to the room and `onReaction` receives it. The server limits each player with `reactionLimit` per `reactionWindowMs` and has a `react` hook.
- Countdowns: the host calls `countdown(seconds, payload)` and the server sends `start` with the payload when it ends. `cancelCountdown()`, `countdownRemaining()`, `onCountdown`, `onCountdownCancel`, `Room.countdownAt`, the `countdown` and `countdownEnd` hooks and `maxCountdown`. `stop` and empty rooms cancel the countdown.
- `Probe` checks servers over HTTP before connecting: `Probe.server(url)` and `Probe.servers(urls)` return whether each is online, its ping, name, players, rooms, game and protocol, sorted from the best server.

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
