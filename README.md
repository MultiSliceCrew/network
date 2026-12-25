# network

Online multiplayer for Haxe games. The client is written in Haxe and runs on hxcpp (Windows, macOS, Linux, Android, iOS), HashLink, Neko, eval and JavaScript. The server is plain Node.js with no dependencies.

- Rooms with names, codes, passwords, private rooms, player limits and metadata
- Quick join by metadata (for example the same song and difficulty)
- Events to everyone or to chosen players, plus raw binary relay for fast data
- Shared room state (host only), per player data, chat
- Host migration, kick, transfer host, start and stop with a shared server clock
- Latency and server clock estimation for syncing
- Leaderboards over WebSocket or HTTP, saved to a JSON file
- Sessions: a dropped player keeps their seat and comes back with the same id
- Spectators, matchmaking queue, shared pings and chat history
- LAN server discovery over UDP
- Server plugins with hooks for game rules
- Auto reconnect with a fast first retry and jitter, a queue for messages sent while reconnecting, request timeouts, rate limiting and heartbeats
- Buffered native sockets, cached DNS and batched server messages for lower latency
- `SyncState` for per player values with delta updates and interpolation, `Rpc` for calls between players

## Install

```
haxelib git network https://github.com/MultiSliceCrew/network
```

## Sync and RPC

```haxe
var sync = new SyncState(client, "match", 10);
sync.set("health", health);
sync.update(elapsed);
var opponentHealth = sync.sample(opponentId, "health", 1);

var rpc = new Rpc(client);
rpc.register("emote", (from, args) -> playEmote(from, args[0]));
rpc.call(opponentId, "emote", ["hey"], (result, error) -> {});
```

## Server

Requires Node.js 18 or newer.

```
cd server
node index.js --port 7777 --data data/scores.json --motd "Welcome!"
```

| Option | Environment | Default |
|---|---|---|
| `--port` | `PORT` | `7777` |
| `--host` | `HOST` | `0.0.0.0` |
| `--path` | `NETWORK_PATH` | `/` |
| `--motd` | `NETWORK_MOTD` | empty |
| `--data` | `NETWORK_DATA` | no persistence |
| `--max-clients` | `NETWORK_MAX_CLIENTS` | `1000` |
| `--max-rooms` | `NETWORK_MAX_ROOMS` | `500` |
| `--max-players` | `NETWORK_MAX_PLAYERS` | `16` |
| `--origins` | `NETWORK_ORIGINS` | any origin |
| `--name` | `NETWORK_NAME` | `Network Server` |
| `--grace` | `NETWORK_GRACE_MS` | `30000` |
| `--unique-names` | `NETWORK_UNIQUE_NAMES` | `false` |
| `--max-spectators` | `NETWORK_MAX_SPECTATORS` | `8` |
| `--discovery` | `NETWORK_DISCOVERY_PORT` | off |
| `--discovery-request` | `NETWORK_DISCOVERY_REQUEST` | `NETWORK_DISCOVER` |
| `--discovery-tag` | `NETWORK_DISCOVERY_TAG` | `network` |
| `--quiet` | | logs on |
| `--community` | `NETWORK_COMMUNITY` | `true` |
| `--community-data` | `NETWORK_COMMUNITY_DATA` | next to `--data`, or no persistence |
| `--discord-client-id` | `NETWORK_DISCORD_CLIENT_ID` | any Discord app |

HTTP endpoints: `GET /health`, `GET /rooms`, `GET /scores/<board>?limit=10`, `POST /scores/<board>` with `{"name", "score", "data"}`.

### Community

The community endpoints count who is on a website or game and keep friend lists, with players logged in through Discord. The page logs in with Discord's OAuth (`identify` scope) and sends the token once to `POST /community/login`; the server checks it with Discord, makes sure it belongs to `--discord-client-id`, and answers with its own session. Discord tokens are never stored.

| Route | Body | Needs session |
|---|---|---|
| `GET /community/stats` | | no |
| `POST /community/ping` | `{"visitor"}` (8 to 64 letters, digits, `-` or `_`) | optional |
| `POST /community/login` | `{"token"}` | no |
| `POST /community/logout` | | yes |
| `GET /community/me` | | yes |
| `GET /community/friends` | | yes |
| `POST /community/friends/request` | `{"username"}` or `{"code"}` | yes |
| `POST /community/friends/accept`, `decline`, `cancel`, `remove` | `{"id"}` | yes |
| `POST /community/presence` | `{"state", "detail", "song", "room"}` | yes |
| `POST /community/profile` | `{"bio", "appearOffline", "publicProfile"}` | yes |
| `POST /community/play` | `{"song", "difficulty", "score", "accuracy", "seconds", "cleared", "fullCombo"}` | yes |
| `GET /community/profile/<id, username or code>` | | optional |
| `GET /community/events?since=<seq>` | | yes |
| `GET /community/events/stream?token=<session>` | | in the address |

Send the session as `Authorization: Bearer <session>`. Visitors count as online for 75 seconds after their last ping, so ping every 30 seconds. Every player gets a friend code like `MS-4F2K-9QX7`, and a request to someone who already sent you one accepts it.

**Presence.** `state` is `online`, `menus`, `playing`, `editing`, `site` or `away`; `room` is a room code friends can join. Only friends see it. Players who choose `appearOffline` show as offline to everyone else.

**Live notices.** Each player has a feed of the last 100 events: `friendOnline`, `friendOffline`, `presence`, `friendRequest`, `friendAccepted`, `friendRemoved` and `friendBest`. Websites read it as Server-Sent Events from `events/stream` (it also sends `stats` every 25 seconds); games poll `events?since=` or get it over their WebSocket: a `hello` with `"community": "<session>"` links the connection to the account, then events arrive as `{"t": "community", "events": [...]}` and `{"t": "presence", ...}` sets the status.

**Profiles and stats.** `play` records a finished song: plays, clears, full combos, time played, the best score on each song and the last 10 plays. Cleared songs also go to the `song:difficulty` leaderboard (for example `bopeebo:hard`) under the player's Discord name, with their id in `data.user`. Profiles show the stats unless the player turned `publicProfile` off; friends always see them. `GET /boards` lists every leaderboard with its size and leader (`?search=`), and `GET /scores/<board>` takes `offset`, `limit` and `player` (which adds `playerRank`).

Put it behind a reverse proxy with TLS (nginx, Caddy, Cloudflare) to use `wss://`.

The server can be extended from JavaScript:

```js
const { createServer } = require('./src/server');

const server = createServer({ port: 7777 });
server.on('roll', function (client, message) {
	client.send({ t: 'msg', from: 0, event: 'roll', data: Math.floor(Math.random() * 6) + 1 });
});
server.listen();
```

Plugins hook into the server's flow. A hook that returns a value stops the rest:

```js
server.use({
	canJoin(client, room, message) {
		if (room.ext.banned?.has(client.session)) return 'You were removed from this room';
	},
	kick(room, host, target) {
		(room.ext.banned ??= new Set()).add(target.session);
	},
	chat(client, room, text) {
		if (text === '/who') {
			client.send({ t: 'chat', from: 0, system: true, text: [...room.players.values()].map((p) => p.name).join(', ') });
			return true;
		}
	},
	join(client, room) {
		room.system(client.name + ' joined');
	}
});
```

Hooks: `attach`, `connect`, `hello`, `welcome`, `resume`, `canJoin`, `join`, `leave`, `away`, `back`, `chat`, `kick`, `host`, `playerData`, `roomCreate`, `roomClose`, `disconnect`, `http`.

## Client

Call `update()` once per frame. Callbacks always run inside `update()`, on the main thread.

```haxe
import network.Client;

var client = new Client();
client.autoReconnect = true;

client.onConnect = function() client.quickJoin({song: "bopeebo", difficulty: "hard"}, 2);
client.onJoin = function(room) showRoomCode(room.id);
client.onPeerJoin = function(player) showToast(player.name + " joined");
client.onStart = function(data, localTime) startSongAt(localTime);

client.on("note", function(from, data) opponentHit(data.lane, data.time));

client.connect("ws://localhost:7777/", "Breno");

function update(elapsed:Float)
{
	client.update();
	network.Http.update();
}

client.send("note", {lane: 2, time: songPosition});
client.setPlayerData({ready: true});
if (client.isHost) client.start({song: "bopeebo"}, 3000);
```

Rooms:

```haxe
client.createRoom({name: "My room", maxPlayers: 4, password: "1234", meta: {mode: "versus"}}, function(room, error) {});
client.joinRoom("ABC123", "1234", function(room, error) if (error != null) showError(error.message));
client.listRooms(function(rooms) roomList.show(rooms));
client.setState("speed", 1.5);
client.kick(playerId, "afk");
client.leaveRoom();
```

Sessions, spectators, matchmaking and LAN discovery:

```haxe
client.autoReconnect = true;
client.connect(url, "Breno", null, savedSession);
client.onConnect = function() save(client.session);
client.onPeerAway = function(player) showToast(player.name + " lost connection");

client.spectateRoom("ABC123");
client.findMatch({song: "bopeebo"}, 2);

client.findMatch({mode: "duel"}, 2, null, {rating: 1200, minSize: 2, readyCheck: true});
client.onQueueUpdate = status -> trace('${status.waiting} waiting, about ${status.estimate} ms');
client.onMatchFound = offer -> client.acceptMatch();
client.onMatchCancelled = (reason, requeued) -> trace(reason);
client.onMatched = function(room) startVersus(room);

var discovery = new network.Discovery(7778);
discovery.onDone = function(servers) for (server in servers) serverList.add(server.name, server.url);
discovery.start();
```

Leaderboards:

```haxe
client.submitScore("week1-hard", 123456, {accuracy: 98.5}, function(rank, error) {});
client.getScores("week1-hard", 10, function(scores, error) {});

var board = new network.Leaderboard("https://my-server.com");
board.top("week1-hard", 10, function(scores) {});
```

Low level WebSocket, usable with any server:

```haxe
var socket = new network.WebSocket("wss://echo.example.com/");
socket.onOpen = function() socket.send("hi");
socket.onMessage = function(text) chatBox.add(text);
socket.connect();
```

On native targets `wss://` uses `sys.ssl.Socket`. Set `WebSocket.verifyCertificates = false` only for testing with self signed certificates.

## Matchmaking

`findMatch(meta, size, callback, options)` puts the player in a queue with others who asked for the same `meta` and `size`. Without options the first `size` players are matched in order, as before.

- `rating`: players are matched with others within `ratingRange` (100) of their rating, and the range grows by `ratingGrowth` (25) every second they wait.
- `minSize`: after `matchFillMs` (30 seconds) a match can start with fewer players, down to `minSize`.
- `readyCheck`: everyone gets `onMatchFound` and has `readyCheckMs` (15 seconds) to `acceptMatch()`. If someone declines or runs out of time they leave the queue and the others go back to the front of it.

`queued` updates (`onQueueUpdate`) carry the position, how many are waiting and an `estimate` in milliseconds from the last 20 matches (`-1` until there is one). The server options are also `--rating-range`, `--rating-growth`, `--match-fill` and `--ready-check`.

## Community in the game

`Community` uses the same community as the website from Haxe.

```haxe
var community = new Community("wss://play.example.com/");
community.resume(savedSession);
community.onFriendOnline = friend -> showToast(friend.globalName + " is online");
community.onFriendRequest = from -> showToast(from.username + " wants to be friends");
community.attachClient(client);

community.setPresence("playing", "Week 1", "Bopeebo");
community.reportPlay("Bopeebo", "Hard", score, accuracy, seconds, true, fullCombo, (result, error) -> if (result.best) showToast("New best!"));
community.profile("alice", (profile, stats, relation, error) -> {});
```

Log in with `login(discordToken)` and keep `session` to `resume` later. `friends`, `incoming`, `outgoing` and `onlineFriends()` are kept up to date from the notices; `addFriend` takes a Discord username or a friend code. With `attachClient`, notices arrive at once over the game connection (attach before `connect`); otherwise they are polled every `pollInterval` seconds. Presence is sent again every `presenceInterval` seconds. Call `update()` every frame.

## Requests, downloads and files

`HttpClient` asks servers for data. Callbacks run inside `update()`.

```haxe
var api = new HttpClient("https://api.example.com", new HttpCache("cache/api"));
api.headers.set("User-Agent", "MyGame/1.0");

api.getJson("/songs", data -> list.show(data), task -> showError(task.error), {query: {page: 2}});
api.get("/cover.png", {priority: 5, maxAge: 3600}, task -> if (task.ok) setCover(task.bytes));
api.post("/scores", {song: "bopeebo", score: 1000}, null, task -> trace(task.status));

function update() api.update();
```

Connections stay open for a few seconds and are used again, so many small requests to the same server skip the TLS handshake. GET requests are tried again after connection problems and busy answers. `task.cancel()` and `api.cancel(filter)` stop them without calling the callback, and `task.stale` tells that the server was unreachable and the answer is an old one.

`Download` saves a file to disk (native targets). It continues where it stopped, tries the next address when one fails and only gives the file its name after checking it:

```haxe
var download = new Download(["https://a.com/mod.zip", "https://b.com/mod.zip"], "mods/mod.zip", {checksum: "9e107d9d372bb6826bd81d3542a419d6"});
download.onProgress = d -> bar.value = d.progress;
download.onDone = d -> install(d.path);
download.onError = d -> showError(d.error);
download.start();

function update() download.update();
```

`Transfer` sends a small file to a player in your room, who has to accept it:

```haxe
var files = new Transfer(client);
files.onOffer = offer -> files.accept(offer.id, (bytes, error) -> if (bytes != null) load(offer.name, bytes));
files.send(playerId, "my-chart.json", bytes, null, error -> trace(error == null ? "sent" : error), p -> bar.value = p);

function update() files.update();
```

`offer.name` never has folders, and the content is checked when it arrives. What comes from another player is still theirs: check it before using it as a script or a mod.

## Protocol

Every message is a JSON object with a `t` field. Requests may carry `r`, which the server copies into its reply or error. Binary frames sent inside a room are relayed to the other players with the sender id prepended as a big endian 32 bit integer.

## Tests

```
cd server && npm test
bash tests/run.sh
```

## License

MIT
