package network;

import haxe.Json;
import haxe.io.Bytes;
import network.Types;

class Client implements Messenger
{
	public static inline var VERSION:String = "1.11.0";

	public var socket(default, null):WebSocket;
	public var url(default, null):String;
	public var id(default, null):Int = -1;
	public var name(default, null):String = "";
	public var data(default, null):Dynamic = {};
	public var room(default, null):Null<Room>;
	public var motd(default, null):String = "";
	public var serverName(default, null):String = "";
	public var serverVersion(default, null):String = "";
	public var limits(default, null):Dynamic = {};
	public var session:String = "";
	public var resumed(default, null):Bool = false;
	public var queued(default, null):Bool = false;
	public var queueStatus(default, null):Null<QueueStatus> = null;
	public var matchOffer(default, null):Null<MatchOffer> = null;

	/**
		A community session from `Community.login`. Sent with `hello`, so the server links this
		connection to the player's account and sends friend events over it.
	**/
	public var communitySession:String = "";

	public var game:Null<String>;
	public var protocol:Null<Dynamic>;
	public var hello:Dynamic = {};

	public var connected(get, never):Bool;
	public var connecting(get, never):Bool;
	public var reconnecting(get, never):Bool;
	public var reconnectIn(get, never):Float;
	public var inRoom(get, never):Bool;
	public var isHost(get, never):Bool;
	public var isSpectator(get, never):Bool;

	public var latency(default, null):Float = 0;
	public var jitter(default, null):Float = 0;
	public var serverTimeOffset(default, null):Float = 0;
	/**
		From 0 (offline) to 4 (great), from the ping and how much it changes. For a signal icon.
	**/
	public var signal(get, never):Int;
	public var pingInterval:Float = 2;
	public var requestTimeout:Float = 10;
	public var timeout:Float = 20;
	public var clockSamples:Int = 8;

	public var autoReconnect:Bool = false;
	public var queueWhileOffline:Bool = true;
	public var maxQueued:Int = 64;
	public var firstReconnectDelay:Float = 0.25;
	public var reconnectJitter:Float = 0.2;
	public var batching(default, null):Bool = false;
	public var reconnectDelay:Float = 1;
	public var maxReconnectDelay:Float = 30;
	public var maxReconnectAttempts:Int = 0;

	public var onConnect:Void->Void;
	public var onDisconnect:Int->String->Void;
	public var onReconnecting:Float->Int->Void;
	public var onError:NetworkError->Void;
	public var onRoomList:Array<RoomSummary>->Void;
	public var onJoin:Room->Void;
	public var onLeave:Void->Void;
	public var onRoomChanged:Room->Void;
	public var onPeerJoin:PlayerInfo->Void;
	public var onPeerLeave:PlayerInfo->String->Void;
	public var onPeerAway:PlayerInfo->Void;
	public var onPeerBack:PlayerInfo->Void;
	public var onHostChanged:Int->Void;
	public var onState:String->Dynamic->Void;
	public var onPlayerData:PlayerInfo->Void;
	public var onPings:Void->Void;
	public var onChat:PlayerInfo->String->Void;
	public var onChatMessage:ChatMessage->Void;
	public var onSystemMessage:String->Dynamic->Void;
	public var onStart:Dynamic->Float->Void;
	public var onStop:Dynamic->Void;
	public var onKicked:String->Void;
	public var onQueued:Int->Int->Void;
	public var onQueueUpdate:QueueStatus->Void;
	public var onMatchFound:MatchOffer->Void;
	public var onMatchReady:MatchOffer->Void;
	public var onMatchCancelled:String->Bool->Void;
	public var onMatched:Room->Void;
	public var onCommunityEvents:Array<Dynamic>->Void;
	public var onMessage:String->Int->Dynamic->Void;
	public var onBinary:Int->Bytes->Void;
	public var onRaw:Dynamic->Void;
	public var onRenamed:String->Void;
	public var onReaction:PlayerInfo->String->Void;
	public var onCountdown:Float->Float->Dynamic->Void;
	public var onCountdownCancel:Void->Void;
	public var onWhisper:Int->String->String->Void;
	public var onInvite:InviteInfo->Void;
	public var onInviteAnswer:Int->String->Bool->Void;
	public var onVoteStart:VoteInfo->Void;
	public var onVoteUpdate:VoteInfo->Void;
	public var onVoteEnd:VoteResult->Void;
	public var invites(default, null):Map<String, InviteInfo> = new Map();
	public var blocked(default, null):Map<Int, Bool> = new Map();

	var handlers:Map<String, Array<Int->Dynamic->Void>> = new Map();
	var types:Map<String, Array<Dynamic->Void>> = new Map();
	var requests:Map<Int, PendingRequest> = new Map();
	var nextRequest:Int = 1;
	var lastPing:Float = 0;
	var lastHeard:Float = 0;
	var wantConnected:Bool = false;
	var reconnectAt:Float = -1;
	var currentDelay:Float = 0;
	var attempts:Int = 0;
	var samples:Array<ClockSample> = [];
	var outbox:Array<{message:Dynamic, request:Bool}> = [];

	public function new() {}

	public function connect(url:String, name:String, ?data:Dynamic, ?session:String):Void
	{
		this.url = url;
		this.name = name;
		this.data = data != null ? data : {};
		if (session != null) this.session = session;
		wantConnected = true;
		currentDelay = reconnectDelay;
		attempts = 0;
		reconnectAt = -1;
		WebSocket.prewarm(url);
		open();
	}

	public function disconnect(reason:String = "Bye"):Void
	{
		wantConnected = false;
		reconnectAt = -1;
		queued = false;
		dropOutbox();
		if (socket != null && socket.state == OPEN) raw({t: "bye"});
		session = "";
		if (socket != null) socket.close(1000, reason);
	}

	public function reconnectNow():Void
	{
		if (!wantConnected || connected || connecting) return;
		reconnectAt = -1;
		open();
	}

	public function cancelReconnect():Void
	{
		wantConnected = false;
		reconnectAt = -1;
		dropOutbox();
	}

	function get_signal():Int
	{
		if (!connected) return 0;
		if (haxe.Timer.stamp() - lastHeard > Math.max(5, pingInterval * 3)) return 1;
		var cost:Float = latency + jitter * 2;
		return cost < 80 ? 4 : (cost < 160 ? 3 : (cost < 320 ? 2 : 1));
	}

	public var queuedMessages(get, never):Int;

	inline function get_queuedMessages():Int
	{
		return outbox.length;
	}

	public function pingNow():Void
	{
		if (!connected) return;
		lastPing = haxe.Timer.stamp();
		raw({t: "ping", time: lastPing * 1000, rtt: Math.round(latency)});
	}

	function canQueue(message:Dynamic):Bool
	{
		if (!queueWhileOffline || !wantConnected || id >= 0 && socket != null && socket.state == OPEN) return false;
		var type:String = message.t;
		return type != "hello" && type != "ping" && type != "bye";
	}

	function flushOutbox(resumed:Bool):Void
	{
		if (outbox.length == 0) return;
		var pending = outbox;
		outbox = [];
		for (entry in pending)
		{
			if (!resumed && !entry.request) continue;
			if (socket != null) socket.send(Json.stringify(entry.message));
		}
	}

	function dropOutbox():Void
	{
		var pending = outbox;
		outbox = [];
		for (entry in pending)
		{
			if (!entry.request) continue;
			var requestId:Null<Int> = entry.message.r;
			if (requestId == null || !requests.exists(requestId)) continue;
			var request:PendingRequest = requests.get(requestId);
			requests.remove(requestId);
			if (request.callback != null) request.callback(null, {code: "disconnected", message: "Not connected"});
		}
	}

	public function update():Void
	{
		if (socket != null) socket.update();

		var now:Float = haxe.Timer.stamp();

		if (connected)
		{
			if (pingInterval > 0 && now - lastPing >= pingInterval)
			{
				lastPing = now;
				raw({t: "ping", time: now * 1000, rtt: Math.round(latency)});
			}
			if (timeout > 0 && now - lastHeard > timeout)
			{
				lastHeard = now;
				dispatchError({code: "timeout", message: "The server stopped answering"});
				socket.close(4008, "Timed out");
			}
		}

		if (requests.iterator().hasNext())
		{
			for (key in [for (k in requests.keys()) k])
			{
				var pending:PendingRequest = requests.get(key);
				if (now - pending.sent > requestTimeout)
				{
					requests.remove(key);
					if (pending.callback != null) pending.callback(null, {code: "timeout", message: "The server did not answer"});
				}
			}
		}

		if (reconnectAt >= 0 && now >= reconnectAt)
		{
			reconnectAt = -1;
			open();
		}
	}

	public function serverTime():Float
	{
		return haxe.Timer.stamp() * 1000 + serverTimeOffset;
	}

	public function toLocalTime(serverMs:Float):Float
	{
		return serverMs - serverTimeOffset;
	}

	public function hasPeer(id:Int):Bool
	{
		return room != null && room.players.exists(id);
	}

	public function on(event:String, handler:Int->Dynamic->Void):Void
	{
		var list:Array<Int->Dynamic->Void> = handlers.get(event);
		if (list == null) handlers.set(event, list = []);
		list.push(handler);
	}

	public function off(event:String, ?handler:Int->Dynamic->Void):Void
	{
		if (handler == null)
		{
			handlers.remove(event);
			return;
		}
		var list:Array<Int->Dynamic->Void> = handlers.get(event);
		if (list != null) list.remove(handler);
	}

	public function onType(type:String, handler:Dynamic->Void):Void
	{
		var list:Array<Dynamic->Void> = types.get(type);
		if (list == null) types.set(type, list = []);
		list.push(handler);
	}

	public function offType(type:String, ?handler:Dynamic->Void):Void
	{
		if (handler == null)
		{
			types.remove(type);
			return;
		}
		var list:Array<Dynamic->Void> = types.get(type);
		if (list != null) list.remove(handler);
	}

	public function info(callback:ServerInfo->NetworkError->Void):Void
	{
		request({t: "info"}, function(message, error) callback(message, error));
	}

	public function listRooms(?callback:Array<RoomSummary>->Void):Void
	{
		request({t: "list"}, function(message, error)
		{
			if (error != null) return;
			if (callback != null) callback(message.rooms);
		});
	}

	/**
		Everyone connected to the server, with their room and ping. Extra fields from server plugins are in `extra`.
	**/
	public function listPlayers(callback:Array<OnlinePlayerInfo>->Int->Void, limit:Int = 200):Void
	{
		request({t: "players", limit: limit}, function(message, error)
		{
			if (error != null || message == null)
			{
				callback([], 0);
				return;
			}
			var list:Array<Dynamic> = message.players != null ? message.players : [];
			var players:Array<OnlinePlayerInfo> = [for (entry in list) {
				id: Std.int(entry.id),
				name: Std.string(entry.name),
				ping: entry.ping != null ? Std.int(entry.ping) : 0,
				away: entry.away == true,
				spectator: entry.spectator == true,
				room: entry.room,
				roomName: entry.roomName,
				inRoom: entry.inRoom == true,
				since: entry.since != null ? entry.since : 0,
				extra: entry
			}];
			callback(players, message.total != null ? Std.int(message.total) : players.length);
		});
	}

	public function createRoom(?options:RoomOptions, ?callback:Room->NetworkError->Void):Void
	{
		var message:Dynamic = {t: "create"};
		if (options != null)
		{
			message.name = options.name;
			message.maxPlayers = options.maxPlayers;
			message.password = options.password;
			message.meta = options.meta;
			message.lockOnStart = options.lockOnStart == true;
			Reflect.setField(message, "private", options.isPrivate == true);
		}
		request(message, joinCallback(callback));
	}

	public function joinRoom(id:String, ?password:String, ?callback:Room->NetworkError->Void, spectate:Bool = false):Void
	{
		request({t: "join", id: id, password: password, spectate: spectate}, joinCallback(callback));
	}

	public inline function spectateRoom(id:String, ?password:String, ?callback:Room->NetworkError->Void):Void
	{
		joinRoom(id, password, callback, true);
	}

	public function quickJoin(?meta:Dynamic, maxPlayers:Int = 2, ?callback:Room->NetworkError->Void):Void
	{
		request({t: "quick", meta: meta != null ? meta : {}, maxPlayers: maxPlayers}, joinCallback(callback));
	}

	public function findMatch(?meta:Dynamic, size:Int = 2, ?callback:Int->NetworkError->Void, ?options:MatchOptions):Void
	{
		var message:Dynamic = {t: "queue", meta: meta != null ? meta : {}, size: size};
		if (options != null)
		{
			if (options.rating != null) message.rating = options.rating;
			if (options.minSize != null) message.minSize = options.minSize;
			if (options.readyCheck == true) message.readyCheck = true;
		}
		request(message, function(message, error)
		{
			if (callback != null) callback(message != null ? message.position : -1, error);
		});
	}

	public function cancelMatch():Void
	{
		if (!queued && matchOffer == null) return;
		queued = false;
		matchOffer = null;
		queueStatus = null;
		raw({t: "unqueue"});
	}

	/**
		Accepts the match from `onMatchFound` when the queue uses a ready check.
	**/
	public function acceptMatch():Bool
	{
		if (matchOffer == null) return false;
		return raw({t: "matchReady", id: matchOffer.id, ready: true});
	}

	public function declineMatch():Bool
	{
		if (matchOffer == null) return false;
		var id:String = matchOffer.id;
		matchOffer = null;
		return raw({t: "matchReady", id: id, ready: false});
	}

	/**
		Shows friends what the player is doing, like "playing" a song. Needs `communitySession`.
		`room` is a room code friends can join.
	**/
	public function setPresence(state:String, ?detail:String, ?song:String, ?room:String, ?callback:Dynamic->NetworkError->Void):Bool
	{
		var message:Dynamic = {t: "presence", state: state};
		if (detail != null) message.detail = detail;
		if (song != null) message.song = song;
		if (room != null) message.room = room;
		return request(message, callback != null ? function(reply, error) callback(reply != null ? reply.status : null, error) : null);
	}

	public function leaveRoom():Void
	{
		if (room == null) return;
		raw({t: "leave"});
		room = null;
		if (onLeave != null) onLeave();
	}

	public function setSpectator(value:Bool):Bool
	{
		return raw({t: "spectate", value: value});
	}

	public function send(event:String, ?payload:Dynamic, ?to:Array<Int>, echo:Bool = false):Bool
	{
		var message:Dynamic = {t: "msg", event: event, data: payload};
		if (to != null) message.to = to;
		if (echo) message.echo = true;
		return raw(message);
	}

	public inline function sendTo(target:Int, event:String, ?payload:Dynamic):Bool
	{
		return send(event, payload, [target]);
	}

	public function sendBinary(bytes:Bytes):Bool
	{
		return socket != null && socket.sendBytes(bytes);
	}

	public function chat(text:String):Bool
	{
		return raw({t: "chat", text: text});
	}

	public function rename(newName:String, ?callback:String->NetworkError->Void):Bool
	{
		return request({t: "rename", name: newName}, function(message, error)
		{
			if (message != null) name = message.name;
			if (callback != null) callback(message != null ? message.name : null, error);
		});
	}

	public function setPlayerData(values:Dynamic):Bool
	{
		for (field in Reflect.fields(values))
		{
			var value:Dynamic = Reflect.field(values, field);
			if (value == null) Reflect.deleteField(data, field);
			else Reflect.setField(data, field, value);
		}
		return raw({t: "player", data: values});
	}

	public function setState(key:String, value:Dynamic):Bool
	{
		return raw({t: "state", key: key, value: value});
	}

	public function setRoom(?name:String, ?meta:Dynamic, ?maxPlayers:Int, ?isPrivate:Bool, ?password:String, ?lockOnStart:Bool):Bool
	{
		var message:Dynamic = {t: "meta"};
		if (name != null) message.name = name;
		if (meta != null) message.meta = meta;
		if (maxPlayers != null) message.maxPlayers = maxPlayers;
		if (isPrivate != null) Reflect.setField(message, "private", isPrivate);
		if (password != null) message.password = password.length > 0 ? password : null;
		if (lockOnStart != null) message.lockOnStart = lockOnStart;
		return raw(message);
	}

	public function start(?payload:Dynamic, delayMs:Float = 0):Bool
	{
		return raw({t: "start", data: payload, delay: delayMs});
	}

	public function countdown(seconds:Float, ?payload:Dynamic, ?callback:Float->NetworkError->Void):Bool
	{
		return request({t: "countdown", seconds: seconds, data: payload}, function(message, error)
		{
			if (callback != null) callback(message != null ? toLocalTime(message.at) : 0, error);
		});
	}

	public function cancelCountdown():Bool
	{
		return raw({t: "countdown", cancel: true});
	}

	public function countdownRemaining():Float
	{
		if (room == null || room.countdownAt <= 0) return 0;
		return Math.max(0, (room.countdownAt - serverTime()) / 1000);
	}

	public function react(emote:String):Bool
	{
		return raw({t: "react", emote: emote});
	}

	public function whisper(to:Dynamic, text:String, ?callback:Int->NetworkError->Void):Bool
	{
		return request({t: "whisper", to: to, text: text}, function(message, error)
		{
			if (callback != null) callback(message != null ? message.to : -1, error);
		});
	}

	public function invite(to:Dynamic, ?callback:Int->NetworkError->Void):Bool
	{
		return request({t: "invite", to: to}, function(message, error)
		{
			if (callback != null) callback(message != null ? message.to : -1, error);
		});
	}

	public function acceptInvite(roomId:String, ?callback:Room->NetworkError->Void, spectate:Bool = false):Bool
	{
		invites.remove(roomId);
		return request({t: "accept", room: roomId, spectate: spectate}, joinCallback(callback));
	}

	public function declineInvite(roomId:String):Bool
	{
		invites.remove(roomId);
		return request({t: "decline", room: roomId});
	}

	public function pendingInvites():Array<InviteInfo>
	{
		var now:Float = haxe.Timer.stamp() * 1000;
		var result:Array<InviteInfo> = [];
		for (key => invite in invites)
		{
			if (invite.expires < now) invites.remove(key);
			else
				result.push(invite);
		}
		return result;
	}

	public function block(target:Dynamic, ?callback:Bool->NetworkError->Void):Bool
	{
		return setBlocked(target, true, callback);
	}

	public function unblock(target:Dynamic, ?callback:Bool->NetworkError->Void):Bool
	{
		return setBlocked(target, false, callback);
	}

	function setBlocked(target:Dynamic, value:Bool, ?callback:Bool->NetworkError->Void):Bool
	{
		return request({t: "block", to: target, unblock: !value}, function(message, error)
		{
			if (message != null)
			{
				if (message.blocked == true) blocked.set(message.id, true);
				else
					blocked.remove(message.id);
			}
			if (callback != null) callback(message != null && message.blocked == true, error);
		});
	}

	public function startVote(options:Array<Dynamic>, ?question:String, seconds:Float = 20, anonymous:Bool = true, tieBreak:String = "random",
			?callback:String->NetworkError->Void):Bool
	{
		return request({t: "vote", options: options, question: question, seconds: seconds, anonymous: anonymous, tieBreak: tieBreak}, function(message, error)
		{
			if (callback != null) callback(message != null ? message.id : null, error);
		});
	}

	public function cancelVote():Bool
	{
		return request({t: "vote", cancel: true});
	}

	public function vote(option:Int, ?callback:Int->NetworkError->Void):Bool
	{
		return request({t: "ballot", option: option, id: room != null && room.vote != null ? room.vote.id : null}, function(message, error)
		{
			if (callback != null) callback(message != null ? message.option : -1, error);
		});
	}

	public function voteRemaining():Float
	{
		if (room == null || room.vote == null) return 0;
		return Math.max(0, (room.vote.endsAt - serverTime()) / 1000);
	}

	public function stop(?payload:Dynamic):Bool
	{
		return raw({t: "stop", data: payload});
	}

	public function kick(target:Int, reason:String = ""):Bool
	{
		return raw({t: "kick", id: target, reason: reason});
	}

	public function transferHost(target:Int):Bool
	{
		return raw({t: "host", id: target});
	}

	public function submitScore(board:String, score:Float, ?extra:Dynamic, ?callback:Int->NetworkError->Void):Void
	{
		request({t: "score", board: board, score: score, data: extra}, function(message, error)
		{
			if (callback != null) callback(message != null ? message.rank : -1, error);
		});
	}

	public function getScores(board:String, limit:Int = 10, callback:Array<ScoreEntry>->NetworkError->Void):Void
	{
		request({t: "scores", board: board, limit: limit}, function(message, error)
		{
			callback(message != null ? message.scores : [], error);
		});
	}

	public function raw(message:Dynamic):Bool
	{
		if (canQueue(message) && (socket == null || socket.state != OPEN || id < 0))
		{
			if (outbox.length >= maxQueued) return false;
			outbox.push({message: message, request: message.r != null});
			return true;
		}
		if (socket == null || socket.state != OPEN) return false;
		return socket.send(Json.stringify(message));
	}

	public function request(message:Dynamic, ?callback:Dynamic->NetworkError->Void):Bool
	{
		var requestId:Int = nextRequest++;
		message.r = requestId;
		requests.set(requestId, {callback: callback, sent: haxe.Timer.stamp()});
		if (!raw(message))
		{
			requests.remove(requestId);
			if (callback != null) callback(null, {code: "not_connected", message: "Not connected"});
			return false;
		}
		return true;
	}

	function joinCallback(callback:Room->NetworkError->Void):Dynamic->NetworkError->Void
	{
		return function(message:Dynamic, error:NetworkError)
		{
			if (callback != null) callback(error == null ? room : null, error);
		};
	}

	function open():Void
	{
		if (socket != null)
		{
			socket.onClose = null;
			socket.onOpen = null;
			socket.onMessage = null;
			socket.onBinary = null;
			socket.onError = null;
			socket.close();
		}
		socket = new WebSocket(url);
		socket.onOpen = function()
		{
			var message:Dynamic = {t: "hello", name: name, data: data, version: VERSION, features: ["batch"]};
			if (session.length > 0) message.session = session;
			if (communitySession.length > 0) message.community = communitySession;
			if (game != null) message.game = game;
			if (protocol != null) message.protocol = protocol;
			for (field in Reflect.fields(hello))
				Reflect.setField(message, field, Reflect.field(hello, field));
			raw(message);
		};
		socket.onMessage = handleText;
		socket.onBinary = handleBinary;
		socket.onError = function(message:String) dispatchError({code: "socket", message: message});
		socket.onClose = handleClose;
		socket.connect();
	}

	function handleClose(code:Int, reason:String):Void
	{
		var wasConnected:Bool = id >= 0;
		id = -1;
		queued = false;
		samples = [];
		for (pending in requests)
			if (pending.callback != null) pending.callback(null, {code: "disconnected", message: "Connection closed"});
		requests.clear();
		outbox = [for (entry in outbox) if (!entry.request) entry];
		var fatal:Bool = code == 4000 || code == 4001 || code == 4003;
		if (fatal || !autoReconnect || !wantConnected) room = null;
		if (wasConnected && onDisconnect != null) onDisconnect(code, reason);
		if (wantConnected && autoReconnect && !fatal && (maxReconnectAttempts <= 0 || attempts < maxReconnectAttempts))
		{
			attempts++;
			var delay:Float = attempts == 1 && wasConnected && firstReconnectDelay >= 0 ? firstReconnectDelay : currentDelay;
			if (reconnectJitter > 0) delay *= 1 + (Math.random() * 2 - 1) * reconnectJitter;
			reconnectAt = haxe.Timer.stamp() + delay;
			if (onReconnecting != null) onReconnecting(delay, attempts);
			if (!(attempts == 1 && wasConnected)) currentDelay = Math.min(maxReconnectDelay, currentDelay * 2);
		}
		else
		{
			wantConnected = false;
			room = null;
			dropOutbox();
		}
	}

	function handleBinary(bytes:Bytes):Void
	{
		lastHeard = haxe.Timer.stamp();
		if (bytes.length < 4) return;
		var from:Int = (bytes.get(0) << 24) | (bytes.get(1) << 16) | (bytes.get(2) << 8) | bytes.get(3);
		if (onBinary != null) onBinary(from, bytes.sub(4, bytes.length - 4));
	}

	function addClockSample(rtt:Float, offset:Float):Void
	{
		samples.push({rtt: rtt, offset: offset});
		if (samples.length > clockSamples) samples.shift();
		var best:ClockSample = samples[0];
		for (sample in samples)
			if (sample.rtt < best.rtt) best = sample;
		serverTimeOffset = best.offset;
		var previous:Float = latency;
		latency = latency <= 0 ? rtt : latency * 0.8 + rtt * 0.2;
		jitter = jitter * 0.8 + Math.abs(rtt - previous) * 0.2;
	}

	function player(playerId:Int):Null<PlayerInfo>
	{
		return room != null ? room.players.get(playerId) : null;
	}

	function enterRoom(message:Dynamic):Room
	{
		if (room != null && room.id == message.room.id) room.apply(message.room);
		else room = new Room(message.room);
		queued = false;
		return room;
	}

	function handleText(text:String):Void
	{
		lastHeard = haxe.Timer.stamp();
		var message:Dynamic;
		try
		{
			message = Json.parse(text);
		}
		catch (e:Dynamic)
		{
			return;
		}
		if (message != null && message.t == "batch" && Std.isOfType(message.m, Array))
		{
			var list:Array<Dynamic> = message.m;
			for (entry in list)
				if (entry != null) handleMessage(entry);
			return;
		}
		handleMessage(message);
	}

	function handleMessage(message:Dynamic):Void
	{
		if (onRaw != null) onRaw(message);

		var type:String = message.t;
		var requestId:Null<Int> = message.r;

		switch (type)
		{
			case "welcome":
				id = message.id;
				name = message.name;
				motd = message.motd != null ? message.motd : "";
				serverName = message.server != null ? message.server : "";
				serverVersion = message.version;
				limits = message.limits != null ? message.limits : {};
				if (message.session != null) session = message.session;
				resumed = message.resumed == true;
				if (!resumed) room = null;
				var now:Float = haxe.Timer.stamp() * 1000;
				samples = [];
				serverTimeOffset = message.time - now;
				currentDelay = reconnectDelay;
				attempts = 0;
				lastPing = 0;
				lastHeard = haxe.Timer.stamp();
				var features:Array<Dynamic> = Std.isOfType(message.features, Array) ? message.features : [];
				batching = features.indexOf("batch") >= 0;
				if (onConnect != null) onConnect();
				flushOutbox(resumed);
			case "pong":
				var now:Float = haxe.Timer.stamp() * 1000;
				var rtt:Float = Math.max(0, now - (message.time : Float));
				addClockSample(rtt, (message.server : Float) + rtt / 2 - now);
			case "rooms":
				if (onRoomList != null) onRoomList(message.rooms);
			case "joined":
				if (onJoin != null) onJoin(enterRoom(message));
				else enterRoom(message);
			case "matchFound":
				queued = false;
				matchOffer = {id: message.id, players: message.players, timeout: message.timeout, ready: 0};
				if (onMatchFound != null) onMatchFound(matchOffer);
			case "matchReady":
				if (matchOffer != null && matchOffer.id == message.id)
				{
					matchOffer.ready = message.ready;
					if (onMatchReady != null) onMatchReady(matchOffer);
				}
			case "matchCancelled":
				matchOffer = null;
				if (message.requeued != true) queueStatus = null;
				if (onMatchCancelled != null) onMatchCancelled(message.reason, message.requeued == true);
			case "community":
				var events:Array<Dynamic> = Std.isOfType(message.events, Array) ? message.events : [];
				if (onCommunityEvents != null && events.length > 0) onCommunityEvents(events);
			case "matched":
				matchOffer = null;
				queueStatus = null;
				var matchedRoom:Room = enterRoom(message);
				if (onMatched != null) onMatched(matchedRoom);
				if (onJoin != null) onJoin(matchedRoom);
			case "queued":
				queued = true;
				queueStatus = {
					position: message.position,
					size: message.size,
					minSize: message.minSize != null ? message.minSize : message.size,
					waiting: message.waiting != null ? message.waiting : message.position,
					estimate: message.estimate != null ? message.estimate : -1
				};
				if (onQueued != null) onQueued(message.position, message.size);
				if (onQueueUpdate != null) onQueueUpdate(queueStatus);
			case "unqueued":
				queued = false;
			case "left":
			case "renamed":
				name = message.name;
				if (onRenamed != null) onRenamed(name);
			case "room":
				if (room != null)
				{
					room.apply(message.room);
					if (onRoomChanged != null) onRoomChanged(room);
				}
			case "peer_join":
				if (room != null)
				{
					var joined:PlayerInfo = Room.toPlayer(message.player);
					room.players.set(joined.id, joined);
					if (onPeerJoin != null) onPeerJoin(joined);
				}
			case "peer_leave":
				if (room != null)
				{
					var gone:PlayerInfo = room.players.get(message.id);
					room.players.remove(message.id);
					if (gone != null && onPeerLeave != null) onPeerLeave(gone, message.reason);
				}
			case "peer_away":
				var away:PlayerInfo = player(message.id);
				if (away != null)
				{
					away.away = true;
					if (onPeerAway != null) onPeerAway(away);
				}
			case "peer_back":
				var back:PlayerInfo = player(message.id);
				if (back != null)
				{
					back.away = false;
					if (onPeerBack != null) onPeerBack(back);
				}
			case "pings":
				if (room != null)
				{
					var pings:Dynamic = message.pings;
					for (field in Reflect.fields(pings))
					{
						var target:PlayerInfo = room.players.get(Std.parseInt(field));
						if (target != null) target.ping = Std.int(Reflect.field(pings, field));
					}
					if (onPings != null) onPings();
				}
			case "host":
				if (room != null)
				{
					room.host = message.id;
					if (onHostChanged != null) onHostChanged(message.id);
				}
			case "state":
				if (room != null)
				{
					if (message.value == null) Reflect.deleteField(room.state, message.key);
					else Reflect.setField(room.state, message.key, message.value);
					if (onState != null) onState(message.key, message.value);
				}
			case "player":
				var changed:PlayerInfo = player(message.id);
				if (changed != null)
				{
					changed.name = message.name;
					changed.data = message.data != null ? message.data : {};
					if (message.spectator != null) changed.spectator = message.spectator == true;
					if (onPlayerData != null) onPlayerData(changed);
				}
			case "chat":
				var entry:ChatMessage = Room.toChat(message);
				if (room != null)
				{
					room.history.push(entry);
					var limit:Int = limits.chat != null ? limits.chat : 30;
					while (room.history.length > limit)
						room.history.shift();
				}
				if (onChatMessage != null) onChatMessage(entry);
				if (entry.system)
				{
					if (onSystemMessage != null) onSystemMessage(entry.text, entry.data);
				}
				else if (onChat != null)
				{
					var speaker:PlayerInfo = player(entry.from);
					if (speaker == null) speaker = {id: entry.from, name: entry.name, data: {}, ping: 0, away: false, spectator: false};
					onChat(speaker, entry.text);
				}
			case "start":
				if (room != null)
				{
					room.started = true;
					room.countdownAt = 0;
				}
				if (onStart != null) onStart(message.data, toLocalTime(message.at));
			case "countdown":
				var at:Float = message.at != null ? message.at : 0;
				if (room != null) room.countdownAt = at;
				if (at <= 0)
				{
					if (onCountdownCancel != null) onCountdownCancel();
				}
				else if (onCountdown != null) onCountdown(toLocalTime(at), message.seconds != null ? message.seconds : 0, message.data);
			case "react":
				if (onReaction != null)
				{
					var reactor:PlayerInfo = player(message.from);
					if (reactor == null) reactor = {id: message.from, name: message.name, data: {}, ping: 0, away: false, spectator: false};
					onReaction(reactor, message.emote);
				}
			case "whisper":
				if (!blocked.exists(message.from) && onWhisper != null) onWhisper(message.from, message.name, message.text);
			case "invite":
				var info:InviteInfo = {
					from: message.from,
					name: message.name,
					room: message.room,
					expires: toLocalTime(message.expires)
				};
				invites.set(info.room.id, info);
				if (onInvite != null) onInvite(info);
			case "invite_answer":
				if (onInviteAnswer != null) onInviteAnswer(message.id, message.name, message.accepted == true);
			case "vote_start":
				var started:VoteInfo = {
					id: message.id,
					question: message.question != null ? message.question : "",
					options: message.options != null ? message.options : [],
					endsAt: message.endsAt,
					counts: [for (_ in 0...(message.options != null ? (message.options : Array<Dynamic>).length : 0)) 0],
					from: message.from
				};
				if (room != null) room.vote = started;
				if (onVoteStart != null) onVoteStart(started);
			case "vote_update":
				if (room != null && room.vote != null && room.vote.id == message.id)
				{
					room.vote.counts = message.counts;
					if (onVoteUpdate != null) onVoteUpdate(room.vote);
				}
			case "vote_end":
				if (room != null) room.vote = null;
				if (onVoteEnd != null) onVoteEnd({
					id: message.id,
					counts: message.counts != null ? message.counts : [],
					winner: message.winner != null ? message.winner : -1,
					option: message.option,
					tie: message.tie == true,
					reason: message.reason != null ? message.reason : ""
				});
			case "stop":
				if (room != null) room.started = false;
				if (onStop != null) onStop(message.data);
			case "kicked":
				room = null;
				if (onKicked != null) onKicked(message.reason);
			case "msg":
				var event:String = message.event;
				var from:Int = message.from;
				var list:Array<Int->Dynamic->Void> = handlers.get(event);
				if (list != null)
					for (handler in list.copy())
						handler(from, message.data);
				if (onMessage != null) onMessage(event, from, message.data);
			case "error":
				var error:NetworkError = {code: message.code, message: message.message};
				if (requestId != null && requests.exists(requestId))
				{
					var pending:PendingRequest = requests.get(requestId);
					requests.remove(requestId);
					if (pending.callback != null) pending.callback(null, error);
					return;
				}
				dispatchError(error);
				return;
			default:
		}

		var listeners:Array<Dynamic->Void> = types.get(type);
		if (listeners != null)
			for (listener in listeners.copy())
				listener(message);

		if (requestId != null && requests.exists(requestId))
		{
			var pending:PendingRequest = requests.get(requestId);
			requests.remove(requestId);
			if (pending.callback != null) pending.callback(message, null);
		}
	}

	function dispatchError(error:NetworkError):Void
	{
		if (onError != null) onError(error);
	}

	inline function get_connected():Bool
	{
		return socket != null && socket.state == OPEN && id >= 0;
	}

	inline function get_connecting():Bool
	{
		return socket != null && (socket.state == CONNECTING || (socket.state == OPEN && id < 0));
	}

	inline function get_reconnecting():Bool
	{
		return reconnectAt >= 0;
	}

	function get_reconnectIn():Float
	{
		return reconnectAt >= 0 ? Math.max(0, reconnectAt - haxe.Timer.stamp()) : 0;
	}

	inline function get_inRoom():Bool
	{
		return room != null;
	}

	inline function get_isHost():Bool
	{
		return room != null && room.host == id;
	}

	function get_isSpectator():Bool
	{
		var self:Null<PlayerInfo> = player(id);
		return self != null && self.spectator;
	}
}

private typedef PendingRequest =
{
	var callback:Dynamic->NetworkError->Void;
	var sent:Float;
}

private typedef ClockSample =
{
	var rtt:Float;
	var offset:Float;
}
