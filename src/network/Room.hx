package network;

import network.Types;

@:allow(network.Client)
class Room
{
	public var id(default, null):String;
	public var name(default, null):String;
	public var host(default, null):Int;
	public var maxPlayers(default, null):Int;
	public var locked(default, null):Bool;
	public var isPrivate(default, null):Bool;
	public var started(default, null):Bool;
	public var countdownAt(default, null):Float = 0;
	public var meta(default, null):Dynamic;
	public var state(default, null):Dynamic;
	public var players(default, null):Map<Int, PlayerInfo> = new Map();
	public var history(default, null):Array<ChatMessage> = [];
	public var vote:Null<VoteInfo> = null;

	public var playerCount(get, never):Int;
	public var spectatorCount(get, never):Int;

	public function new(data:Dynamic)
	{
		apply(data);
	}

	function apply(data:Dynamic):Void
	{
		id = data.id;
		name = data.name;
		host = data.host;
		maxPlayers = data.maxPlayers;
		locked = data.locked == true;
		isPrivate = Reflect.field(data, "private") == true;
		started = data.started == true;
		countdownAt = data.countdown != null ? data.countdown : 0;
		meta = data.meta != null ? data.meta : {};
		state = data.state != null ? data.state : {};
		players.clear();
		var list:Array<Dynamic> = data.players;
		if (list != null)
			for (player in list)
				players.set(player.id, Room.toPlayer(player));
		var chat:Array<Dynamic> = data.history;
		history = chat != null ? [for (entry in chat) Room.toChat(entry)] : [];
		var active:Dynamic = data.vote;
		vote = active != null ? {
			id: active.id,
			question: active.question != null ? active.question : "",
			options: active.options != null ? active.options : [],
			endsAt: active.endsAt != null ? active.endsAt : 0,
			counts: active.counts != null ? active.counts : [],
			from: active.from != null ? active.from : -1
		} : null;
	}

	public static function toPlayer(data:Dynamic):PlayerInfo
	{
		return {
			id: data.id,
			name: data.name,
			data: data.data != null ? data.data : {},
			ping: data.ping != null ? Std.int(data.ping) : 0,
			away: data.away == true,
			spectator: data.spectator == true
		};
	}

	public static function toChat(data:Dynamic):ChatMessage
	{
		return {
			from: data.from != null ? Std.int(data.from) : 0,
			name: data.name != null ? data.name : "",
			text: data.text != null ? data.text : "",
			system: data.system == true,
			time: data.time != null ? data.time : 0,
			data: data.data
		};
	}

	public function getPlayer(id:Int):Null<PlayerInfo>
	{
		return players.get(id);
	}

	public function getState(key:String, ?fallback:Dynamic):Dynamic
	{
		return Reflect.hasField(state, key) ? Reflect.field(state, key) : fallback;
	}

	public function playerList(includeSpectators:Bool = true):Array<PlayerInfo>
	{
		var list:Array<PlayerInfo> = [for (player in players) if (includeSpectators || !player.spectator) player];
		list.sort(function(a, b) return a.id - b.id);
		return list;
	}

	public function spectators():Array<PlayerInfo>
	{
		var list:Array<PlayerInfo> = [for (player in players) if (player.spectator) player];
		list.sort(function(a, b) return a.id - b.id);
		return list;
	}

	public function everyone(field:String, value:Dynamic = true, includeHost:Bool = true):Bool
	{
		for (player in players)
		{
			if (player.spectator || (!includeHost && player.id == host)) continue;
			if (Reflect.field(player.data, field) != value) return false;
		}
		return true;
	}

	function get_playerCount():Int
	{
		var count:Int = 0;
		for (player in players)
			if (!player.spectator) count++;
		return count;
	}

	function get_spectatorCount():Int
	{
		var count:Int = 0;
		for (player in players)
			if (player.spectator) count++;
		return count;
	}
}
