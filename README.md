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

Send the session as `Authorization: Bearer <session>`. Visitors count as online for 75 seconds after their last ping, so ping every 30 seconds. Every player gets a friend code like `MS-4F2K-9QX7`, and a request to someone who already sent you one accepts it.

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

## Protocol

Every message is a JSON object with a `t` field. Requests may carry `r`, which the server copies into its reply or error. Binary frames sent inside a room are relayed to the other players with the sender id prepended as a big endian 32 bit integer.

## Tests

```
cd server && npm test
bash tests/run.sh
```

## License

MIT
