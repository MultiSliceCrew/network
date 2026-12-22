package network;

import haxe.Json;
import network.Types;

typedef PresenceStatus =
{
	var state:String;
	var detail:String;
	var song:String;
	var room:Null<String>;
	var at:Float;
}

typedef CommunityProfile =
{
	var id:String;
	var username:String;
	var globalName:String;
	var avatar:String;
	var bio:String;
	var joined:Float;
	var online:Bool;
	var lastSeen:Float;
	@:optional var status:Null<PresenceStatus>;
	@:optional var code:String;
	@:optional var settings:Dynamic;
	@:optional var isPrivate:Bool;
}

typedef CommunityStats =
{
	var plays:Int;
	var clears:Int;
	var fullCombos:Int;
	var playSeconds:Float;
	var totalScore:Float;
	var songs:Int;
	var best:Array<Dynamic>;
	var recent:Array<Dynamic>;
}

typedef CommunityEvent =
{
	var seq:Int;
	var type:String;
	var at:Float;
	@:optional var friend:CommunityProfile;
	@:optional var from:CommunityProfile;
	@:optional var play:Dynamic;
	@:optional var id:String;
}

typedef PlayResult =
{
	var play:Dynamic;
	var best:Bool;
	var board:Null<String>;
	var rank:Int;
	var stats:CommunityStats;
}

typedef CloudSaveInfo =
{
	var exists:Bool;
	var revision:Int;
	var updatedAt:Float;
	var size:Int;
	var hash:String;
	@:optional var device:String;
	@:optional var data:String;
}

typedef CommunityInfo =
{
	var discordLogin:Bool;
	var browserLogin:Bool;
	var persistent:Bool;
	@:optional var maxSaveBytes:Int;
	@:optional var build:String;
}

typedef CommunityCounts =
{
	var online:Int;
	var loggedIn:Int;
	var members:Int;
}

/**
	The community of a network server, the same one the website uses: Discord login, friends,
	what friends are doing, live notices, public profiles and play stats.
	Call `update()` every frame. With `attachClient`, notices arrive at once over the game connection;
	otherwise they are polled every `pollInterval` seconds.
**/
class Community
{
	public var baseUrl(default, null):String;
	public var session(default, null):String = "";
	public var me(default, null):Null<CommunityProfile> = null;
	public var myStats(default, null):Null<CommunityStats> = null;
	public var friends(default, null):Array<CommunityProfile> = [];
	public var incoming(default, null):Array<CommunityProfile> = [];
	public var outgoing(default, null):Array<CommunityProfile> = [];
	public var loggedIn(get, never):Bool;

	public var pollInterval:Float = 15;
	public var presenceInterval:Float = 60;
	public var timeout:Float = 15;

	public var onLogin:CommunityProfile->Void;
	public var onLogout:Void->Void;
	public var onSessionExpired:Void->Void;
	public var onFriendsChanged:Void->Void;
	public var onFriendOnline:CommunityProfile->Void;
	public var onFriendOffline:CommunityProfile->Void;
	public var onPresence:CommunityProfile->Void;
	public var onFriendRequest:CommunityProfile->Void;
	public var onFriendAccepted:CommunityProfile->Void;
	public var onFriendRemoved:String->Void;
	public var onFriendBest:CommunityProfile->Dynamic->Void;
	public var onEvent:CommunityEvent->Void;
	public var onError:String->Void;

	var seq:Int = 0;
	var lastPoll:Float = -1;
	var polling:Bool = false;
	var lastPresence:Float = -1;
	var presence:Null<Dynamic> = null;
	var client:Null<Client> = null;
	var previousEvents:Null<Array<Dynamic>->Void> = null;

	public function new(baseUrl:String, ?session:String)
	{
		this.baseUrl = baseUrlOf(baseUrl);
		if (session != null) this.session = session;
	}

	/**
		Turns a server address like `wss://host/` into the HTTP address the community lives on.
	**/
	public static function baseUrlOf(url:String):String
	{
		var value:String = StringTools.trim(url);
		if (StringTools.startsWith(value, "wss://")) value = "https://" + value.substr(6);
		else if (StringTools.startsWith(value, "ws://")) value = "http://" + value.substr(5);
		while (StringTools.endsWith(value, "/"))
			value = value.substr(0, value.length - 1);
		return value;
	}

	/**
		Whether the text is a friend code like `MS-ABCD-2345`, rather than a Discord username.
	**/
	public static function isFriendCode(value:String):Bool
	{
		return ~/^(MS-?)?[A-Z0-9]{4}-?[A-Z0-9]{4}$/i.match(StringTools.trim(value));
	}

	/**
		Logs in with a Discord OAuth access token that has the `identify` scope. Keep `session` to stay logged in.
	**/
	public function login(discordToken:String, ?callback:CommunityProfile->String->Void):Void
	{
		call("POST", "login", {token: discordToken}, false, function(data:Dynamic)
		{
			session = data.session;
			me = data.me;
			seq = 0;
			if (client != null) client.communitySession = session;
			if (onLogin != null) onLogin(me);
			if (callback != null) callback(me, null);
			refreshFriends();
		}, function(error:String) if (callback != null) callback(null, error));
	}

	/**
		Starts a Discord login in the browser, for platforms without the Discord app. Open the returned `url`,
		then call `pollBrowserLogin(state)` every few seconds until it logs in. The server needs a Discord client secret.
	**/
	public function startBrowserLogin():{url:String, state:String}
	{
		var chars:String = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
		var state:String = "";
		for (i in 0...32)
			state += chars.charAt(Std.random(chars.length));
		return {url: baseUrl + "/community/auth/start?state=" + state, state: state};
	}

	/**
		Checks a browser login. `done` is false while the player has not finished it in the browser.
	**/
	public function pollBrowserLogin(state:String, callback:Bool->Null<CommunityProfile>->Null<String>->Void):Void
	{
		call("GET", "auth/poll?state=" + StringTools.urlEncode(state), null, false, function(data:Dynamic)
		{
			if (data == null || data.done != true)
			{
				callback(false, null, null);
				return;
			}
			session = data.session;
			me = data.me;
			seq = 0;
			if (client != null) client.communitySession = session;
			if (onLogin != null) onLogin(me);
			callback(true, me, null);
			refreshFriends();
		}, function(error:String) callback(true, null, error));
	}

	/**
		Uses a session saved from an earlier login and checks that it still works.
	**/
	public function resume(savedSession:String, ?callback:CommunityProfile->String->Void):Void
	{
		session = savedSession;
		if (client != null) client.communitySession = session;
		refreshMe(function(profile, error)
		{
			if (profile != null)
			{
				if (onLogin != null) onLogin(profile);
				refreshFriends();
			}
			if (callback != null) callback(profile, error);
		});
	}

	public function logout():Void
	{
		if (session.length > 0) call("POST", "logout", {}, true, function(_) {}, null);
		clearSession();
		if (onLogout != null) onLogout();
	}

	public function refreshMe(?callback:CommunityProfile->String->Void):Void
	{
		call("GET", "me", null, true, function(data:Dynamic)
		{
			me = data.me;
			myStats = data.stats;
			if (callback != null) callback(me, null);
		}, function(error:String) if (callback != null) callback(null, error));
	}

	public function refreshFriends(?callback:String->Void):Void
	{
		call("GET", "friends", null, true, function(data:Dynamic)
		{
			applyFriends(data);
			if (callback != null) callback(null);
		}, function(error:String) if (callback != null) callback(error));
	}

	/**
		Sends a friend request to a Discord username or a friend code. A request they already sent you is accepted.
	**/
	public function addFriend(usernameOrCode:String, ?callback:String->Void):Void
	{
		var body:Dynamic = isFriendCode(usernameOrCode) ? {code: usernameOrCode} : {username: usernameOrCode};
		call("POST", "friends/request", body, true, function(data:Dynamic)
		{
			applyFriends(data);
			if (callback != null) callback(null);
		}, function(error:String) if (callback != null) callback(error));
	}

	public function acceptFriend(id:String, ?callback:String->Void):Void
		friendAction("accept", id, callback);

	public function declineFriend(id:String, ?callback:String->Void):Void
		friendAction("decline", id, callback);

	public function cancelRequest(id:String, ?callback:String->Void):Void
		friendAction("cancel", id, callback);

	public function removeFriend(id:String, ?callback:String->Void):Void
		friendAction("remove", id, callback);

	public function onlineFriends():Array<CommunityProfile>
		return [for (friend in friends) if (friend.online) friend];

	/**
		Tells friends what the player is doing: `menus`, `playing`, `editing`, `online` or `away`.
		`room` is a room code friends can join. It is sent again every `presenceInterval` seconds while logged in.
	**/
	public function setPresence(state:String, ?detail:String, ?song:String, ?room:String, ?callback:PresenceStatus->String->Void):Void
	{
		presence = {state: state, detail: detail != null ? detail : "", song: song != null ? song : "", room: room};
		sendPresence(callback);
	}

	public function setProfile(?bio:String, ?appearOffline:Bool, ?publicProfile:Bool, ?callback:CommunityProfile->String->Void):Void
	{
		var body:Dynamic = {};
		if (bio != null) body.bio = bio;
		if (appearOffline != null) body.appearOffline = appearOffline;
		if (publicProfile != null) body.publicProfile = publicProfile;
		call("POST", "profile", body, true, function(data:Dynamic)
		{
			me = data.me;
			if (callback != null) callback(me, null);
		}, function(error:String) if (callback != null) callback(null, error));
	}

	/**
		Records a finished song for the player's stats and the song's leaderboard (`song:difficulty`).
	**/
	public function reportPlay(song:String, difficulty:String, score:Float, accuracy:Float, seconds:Float, cleared:Bool = true, fullCombo:Bool = false,
			?callback:PlayResult->String->Void):Void
	{
		var body:Dynamic = {
			song: song,
			difficulty: difficulty,
			score: score,
			accuracy: accuracy,
			seconds: seconds,
			cleared: cleared,
			fullCombo: fullCombo
		};
		call("POST", "play", body, true, function(data:Dynamic)
		{
			myStats = data.stats;
			if (callback != null) callback(data, null);
		}, function(error:String) if (callback != null) callback(null, error));
	}

	/**
		Gets a public profile by Discord id, username or friend code.
	**/
	public function profile(key:String, callback:CommunityProfile->Null<CommunityStats>->String->String->Void):Void
	{
		call("GET", "profile/" + StringTools.urlEncode(key), null, session.length > 0, function(data:Dynamic)
		{
			var result:CommunityProfile = data.profile;
			if (Reflect.field(data.profile, "private") == true) result.isPrivate = true;
			callback(result, data.stats, data.relation, null);
		}, function(error:String) callback(null, null, null, error));
	}

	/**
		How many people are on the site and in the game right now.
	**/
	public function counts(callback:CommunityCounts->String->Void):Void
	{
		call("GET", "stats", null, false, function(data:Dynamic) callback(data, null), function(error:String) callback(null, error));
	}

	/**
		Gets community notices over the game connection, at once, instead of polling.
		The client sends the session with its next `hello`, so attach before connecting.
	**/
	public function attachClient(client:Client):Void
	{
		detachClient();
		this.client = client;
		client.communitySession = session;
		previousEvents = client.onCommunityEvents;
		client.onCommunityEvents = function(events:Array<Dynamic>)
		{
			handleEvents(events);
			if (previousEvents != null) previousEvents(events);
		};
	}

	public function detachClient():Void
	{
		if (client == null) return;
		client.onCommunityEvents = previousEvents;
		client.communitySession = "";
		client = null;
		previousEvents = null;
	}

	public function update():Void
	{
		Http.update();
		if (!loggedIn) return;
		var now:Float = haxe.Timer.stamp();
		var live:Bool = client != null && client.connected;
		if (!live && !polling && (lastPoll < 0 || now - lastPoll >= pollInterval))
			poll();
		if (presence != null && lastPresence >= 0 && now - lastPresence >= presenceInterval)
			sendPresence(null);
	}

	/**
		Asks for new notices now.
	**/
	public function poll():Void
	{
		if (!loggedIn || polling) return;
		polling = true;
		lastPoll = haxe.Timer.stamp();
		call("GET", "events?since=" + seq, null, true, function(data:Dynamic)
		{
			polling = false;
			var events:Array<Dynamic> = Std.isOfType(data.events, Array) ? data.events : [];
			handleEvents(events);
		}, function(_) polling = false);
	}

	/**
		Handles notices from the server. Called by itself for polled and attached notices.
	**/
	public function handleEvents(events:Array<Dynamic>):Void
	{
		var friendsChanged:Bool = false;
		for (event in events)
		{
			var number:Int = event.seq != null ? Std.int(event.seq) : 0;
			if (number > 0 && number <= seq) continue;
			if (number > seq) seq = number;
			switch (Std.string(event.type))
			{
				case "bound":
					if (event.me != null) me = event.me;
				case "unbound":
					expire();
				case "friendOnline":
					upsertFriend(event.friend);
					friendsChanged = true;
					if (onFriendOnline != null) onFriendOnline(event.friend);
				case "friendOffline":
					upsertFriend(event.friend);
					friendsChanged = true;
					if (onFriendOffline != null) onFriendOffline(event.friend);
				case "presence":
					upsertFriend(event.friend);
					friendsChanged = true;
					if (onPresence != null) onPresence(event.friend);
				case "friendRequest":
					if (!contains(incoming, event.from.id)) incoming.push(event.from);
					friendsChanged = true;
					if (onFriendRequest != null) onFriendRequest(event.from);
				case "friendAccepted":
					outgoing = [for (other in outgoing) if (other.id != event.friend.id) other];
					upsertFriend(event.friend);
					friendsChanged = true;
					if (onFriendAccepted != null) onFriendAccepted(event.friend);
				case "friendRemoved":
					friends = [for (other in friends) if (other.id != event.id) other];
					friendsChanged = true;
					if (onFriendRemoved != null) onFriendRemoved(event.id);
				case "friendBest":
					if (onFriendBest != null) onFriendBest(event.friend, event.play);
				default:
			}
			if (onEvent != null) onEvent(event);
		}
		if (friendsChanged && onFriendsChanged != null) onFriendsChanged();
	}

	function friendAction(action:String, id:String, callback:Null<String->Void>):Void
	{
		call("POST", "friends/" + action, {id: id}, true, function(data:Dynamic)
		{
			applyFriends(data);
			if (callback != null) callback(null);
		}, function(error:String) if (callback != null) callback(error));
	}

	function sendPresence(callback:Null<PresenceStatus->String->Void>):Void
	{
		if (!loggedIn || presence == null) return;
		lastPresence = haxe.Timer.stamp();
		if (client != null && client.connected)
		{
			client.setPresence(presence.state, presence.detail, presence.song, presence.room, function(status:Dynamic, error:NetworkError)
			{
				if (callback != null) callback(status, error != null ? error.message : null);
			});
			return;
		}
		call("POST", "presence", presence, true, function(data:Dynamic)
		{
			if (callback != null) callback(data.status, null);
		}, function(error:String) if (callback != null) callback(null, error));
	}

	function applyFriends(data:Dynamic):Void
	{
		if (data.me != null) me = data.me;
		friends = data.friends != null ? data.friends : [];
		incoming = data.incoming != null ? data.incoming : [];
		outgoing = data.outgoing != null ? data.outgoing : [];
		if (onFriendsChanged != null) onFriendsChanged();
	}

	function upsertFriend(profile:CommunityProfile):Void
	{
		if (profile == null) return;
		for (i in 0...friends.length)
		{
			if (friends[i].id == profile.id)
			{
				friends[i] = profile;
				return;
			}
		}
		friends.push(profile);
	}

	static function contains(list:Array<CommunityProfile>, id:String):Bool
	{
		for (item in list)
			if (item.id == id)
				return true;
		return false;
	}

	function clearSession():Void
	{
		session = "";
		me = null;
		myStats = null;
		friends = [];
		incoming = [];
		outgoing = [];
		seq = 0;
		presence = null;
		lastPresence = -1;
		if (client != null) client.communitySession = "";
	}

	function expire():Void
	{
		if (session.length == 0) return;
		clearSession();
		if (onSessionExpired != null) onSessionExpired();
	}

	function call(method:String, route:String, body:Dynamic, auth:Bool, onResult:Dynamic->Void, onFailure:Null<String->Void>):Void
	{
		if (auth && session.length == 0)
		{
			if (onFailure != null) onFailure("Log in with Discord first");
			return;
		}
		var headers:Map<String, String> = new Map();
		if (auth) headers.set("Authorization", "Bearer " + session);
		Http.request(baseUrl + "/community/" + route, method, body, onResult, function(error:String)
		{
			if (auth && error.indexOf("#401") >= 0) expire();
			var message:String = readError(error);
			if (onError != null) onError(message);
			if (onFailure != null) onFailure(message);
		}, timeout, headers);
	}

	static function readError(error:String):String
	{
		var start:Int = error.indexOf("{");
		if (start >= 0)
		{
			try
			{
				var data:Dynamic = Json.parse(error.substr(start));
				if (data != null && data.message != null) return Std.string(data.message);
			}
			catch (e:Dynamic) {}
		}
		return switch (statusOf(error))
		{
			case 0: error.indexOf("Invalid JSON") == 0 ? "The server sent an answer that could not be read" : "Could not reach the server";
			case 404: "This server is outdated and does not have this feature yet";
			case 429: "Too many requests, wait a moment";
			case 502 | 503 | 504: "The server is starting, try again in a minute";
			case status: 'The server answered with error $status';
		};
	}

	public static function statusOf(error:Null<String>):Int
	{
		var pattern:EReg = ~/#([0-9]{3})/;
		return error != null && pattern.match(error) ? Std.parseInt(pattern.matched(1)) ?? 0 : 0;
	}

	public function serverInfo(callback:Null<CommunityInfo>->Int->Null<String>->Void):Void
	{
		Http.request(baseUrl + "/community/info", "GET", null, function(data:Dynamic)
		{
			if (data == null || data.browserLogin == null) callback(null, 404, readError("#404"));
			else callback(data, 200, null);
		}, function(error:String) callback(null, statusOf(error), readError(error)), timeout);
	}

	/**
		Reads what the cloud save of the logged in account looks like, without downloading it.
	**/
	public function cloudSaveInfo(callback:Null<CloudSaveInfo>->Null<String>->Void):Void
	{
		call("GET", "save/info", null, true, function(data:Dynamic) callback(data, null), function(error:String) callback(null, error));
	}

	/**
		Downloads the cloud save of the logged in account. `info.data` holds the save; `info` is null when there is none yet.
	**/
	public function downloadCloudSave(callback:Null<CloudSaveInfo>->Null<String>->Void):Void
	{
		call("GET", "save", null, true, function(data:Dynamic) callback(data, null), function(error:String)
		{
			if (error.indexOf("There is no cloud save") >= 0) callback(null, null);
			else callback(null, error);
		});
	}

	/**
		Uploads `data` as the cloud save. `revision` is the revision this save was based on, so a save changed on another
		device is not overwritten: then `conflict` holds the newer cloud save info. `force` overwrites anyway.
	**/
	public function uploadCloudSave(data:String, revision:Int, force:Bool = false, ?device:String,
			callback:Null<CloudSaveInfo>->Null<String>->Null<CloudSaveInfo>->Void):Void
	{
		if (session.length == 0)
		{
			callback(null, "Log in with Discord first", null);
			return;
		}
		var headers:Map<String, String> = new Map();
		headers.set("Authorization", "Bearer " + session);
		Http.request(baseUrl + "/community/save", "POST", {data: data, revision: revision, force: force, device: device ?? ""}, function(result:Dynamic)
		{
			callback(result, null, null);
		}, function(error:String)
		{
			if (error.indexOf("#401") >= 0) expire();
			var conflict:Null<CloudSaveInfo> = null;
			var start:Int = error.indexOf("{");
			if (error.indexOf("#409") >= 0 && start >= 0)
			{
				try
				{
					conflict = Json.parse(error.substr(start)).info;
				}
				catch (e:Dynamic) {}
			}
			callback(null, readError(error), conflict);
		}, Math.max(timeout, 60), headers);
	}

	/**
		Deletes the cloud save of the logged in account.
	**/
	public function deleteCloudSave(?callback:Null<String>->Void):Void
	{
		call("POST", "save/delete", {}, true, function(_) if (callback != null) callback(null), function(error:String) if (callback != null) callback(error));
	}

	inline function get_loggedIn():Bool
		return session.length > 0;
}
