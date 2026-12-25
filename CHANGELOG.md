Changelog
=========

1.11.0
------

- `HttpClient`: requests with a queue, priorities, limits per server, new tries for busy servers (with `Retry-After`), redirects, compressed answers, progress and `cancel()`. `HttpClient.shared` runs with `Http.update()`.
- `HttpCache`: keeps answers in memory and on disk, follows `Cache-Control`, `ETag` and `Last-Modified`, and gives an old answer when the server can't be reached.
- `Download`: files to disk that continue from where they stopped, even in another run, with mirrors, MD5, SHA-1 or SHA-256 checks, speed, time left, pause and a speed limit.
- `Transfer`: sends small files, like a chart, to a player in the same room. The other player accepts or refuses. Works on any server.
- `Url`, `Backoff` and `Checksum` (MD5, SHA-1 and SHA-256 of data that arrives in parts).
- `Http` uses its own HTTP/1.1 connections, kept open for the next request to the same server. A server that closed the connection before answering no longer leaves a thread spinning forever.
- `Client.signal`: from 0 to 4, for a signal icon.

1.10.0
------

- `Community.serverInfo` and `GET /community/info`: which logins the server has and if it keeps the saves, to check before opening the browser.
- Community errors are readable: a server without a feature, a server that is starting and a server that could not be reached each get their own message. `Community.statusOf` gives the HTTP status of an error.

1.9.0 and Server 1.7.0
----------------------

- Cloud saves per Discord account: `GET /community/save/info`, `GET /community/save`, `POST /community/save` and `POST /community/save/delete`. Each save has a revision, so a save made on another device is not overwritten by accident (409 with the newer `info`) unless `force` is set. Saves go to a `.saves` folder next to the community data, or to `saveDir`, up to `maxSaveBytes` (4 MB).
- `Community.cloudSaveInfo`, `downloadCloudSave`, `uploadCloudSave` and `deleteCloudSave`.
- Discord login through the browser, for phones and the web: `GET /community/auth/start`, `/community/auth/callback` and `/community/auth/poll`, with `Community.startBrowserLogin()` and `pollBrowserLogin()`. The server needs `NETWORK_DISCORD_CLIENT_SECRET` and its public address in `NETWORK_PUBLIC_URL` (Render sets `RENDER_EXTERNAL_URL`); add `<address>/community/auth/callback` as a redirect in the Discord app.

1.8.0 and Server 1.6.0
----------------------

- `Community`: the website's community in Haxe. Discord login and saved sessions, friends, requests, presence, profiles, play stats and live notices (`onFriendOnline`, `onFriendOffline`, `onPresence`, `onFriendRequest`, `onFriendAccepted`, `onFriendRemoved`, `onFriendBest`), polled or sent over the game connection with `attachClient`.
- Server presence: `POST /community/presence` and the `presence` message, shown only to friends, with an `appearOffline` setting.
- Server live notices: a feed per player with `GET /community/events?since=`, Server-Sent Events at `/community/events/stream`, and `community` messages for game connections that send their session in `hello`.
- Profiles and stats: `POST /community/play` keeps plays, clears, full combos, time played, best scores and recent plays, and submits cleared songs to the `song:difficulty` leaderboard. `GET /community/profile/<key>` shows them, with `publicProfile` and a bio set through `POST /community/profile`.
- Matchmaking: `rating` with a range that grows while waiting, `minSize` to start with fewer players after `matchFillMs`, a `readyCheck` with `matchFound`, `matchReady` and `matchCancelled`, and a wait `estimate`. `Client.findMatch` takes `MatchOptions`, with `onQueueUpdate`, `onMatchFound`, `onMatchReady`, `onMatchCancelled`, `acceptMatch()` and `declineMatch()`.
- `GET /boards` lists the leaderboards and `GET /scores/<board>` takes `offset`, `player` and returns `total` and ranks.
- `Http.request` takes headers. The server decodes the address, so `scores/bopeebo%3Ahard` works.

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
