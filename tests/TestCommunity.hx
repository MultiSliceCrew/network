package;

import network.Client;
import network.Community;
import network.Http;

class TestCommunity
{
	static var failed:Bool = false;
	static var count:Int = 0;
	static var finished:Bool = false;
	static var alice:Community;
	static var bobby:Community;
	static var game:Client;
	static var rival:Client;
	static var url:String;

	static function check(condition:Bool, label:String):Void
	{
		if (!condition)
		{
			failed = true;
			log('FAIL $label');
		}
		else count++;
	}

	static function log(text:String):Void
	{
		#if sys
		Sys.println(text);
		#else
		js.Syntax.code("console.log({0})", text);
		#end
	}

	static function main():Void
	{
		var port:String = #if sys Sys.getEnv("COMMUNITY_PORT") #else js.Syntax.code("process.env.COMMUNITY_PORT") #end;
		url = 'ws://127.0.0.1:$port/';
		check(Community.baseUrlOf("wss://example.com/") == "https://example.com", "base url from wss");
		check(Community.isFriendCode("ms-abcd-2345") && Community.isFriendCode("ABCD2345") && !Community.isFriendCode("@bobby"), "friend codes");

		check(Community.statusOf('Http Error #404: {"error":"not found"}') == 404 && Community.statusOf("Timeout") == 0, "status of an error");
		new Community(url).serverInfo(function(info, status, error) check(info != null && status == 200 && error == null, "server info"));
		new Community("ws://127.0.0.1:1/").serverInfo(function(info, status, error) check(info == null && status == 0 && error == "Could not reach the server", "server not reached"));

		alice = new Community(url);
		bobby = new Community(url);
		alice.pollInterval = 0.2;
		bobby.pollInterval = 0.2;
		var requested:Bool = false;

		bobby.onFriendRequest = function(from)
		{
			check(from.username == "alice", "request notice");
			requested = true;
			bobby.acceptFriend(from.id, function(error) check(error == null && bobby.friends.length == 1, "accepted"));
		};
		alice.onFriendAccepted = function(friend)
		{
			check(friend.id == "200" && alice.friends.length == 1, "accepted notice");
			stepPresence();
		};

		alice.login("badToken", function(profile, error)
		{
			check(profile == null && error != null, "bad login fails");
			alice.login("tokenAlice", function(profile, error)
			{
				check(profile != null && profile.code != null, "alice logged in");
				bobby.login("tokenBobby", function(profile, error)
				{
					check(profile != null, "bobby logged in");
					alice.addFriend("@bobby", function(error) check(error == null && alice.outgoing.length == 1, "request sent"));
				});
			});
		});

		run();
	}

	static function stepPresence():Void
	{
		game = new Client();
		bobby.attachClient(game);
		var notices:Int = 0;
		bobby.onPresence = function(friend)
		{
			notices++;
			if (notices == 1)
			{
				check(friend.status.song == "Bopeebo", "live presence over the game connection");
				stepPlay();
			}
		};
		game.onConnect = function()
		{
			alice.setPresence("playing", "Week 1", "Bopeebo", null, function(status, error) check(error == null && status.state == "playing", "presence set"));
		};
		game.connect(url, "Bobby");
	}

	static function stepPlay():Void
	{
		alice.reportPlay("Bopeebo", "Hard", 123456, 97.5, 80, true, true, function(result, error)
		{
			check(error == null && result.best && result.rank == 1 && result.board == "bopeebo:hard", "play recorded");
			check(alice.myStats.plays == 1 && alice.myStats.fullCombos == 1, "stats updated");
			bobby.profile("alice", function(profile, stats, relation, error)
			{
				check(error == null && relation == "friend" && stats.best.length == 1, "friend profile");
				alice.setProfile("Hello", null, false, function(me, error)
				{
					check(me.bio == "Hello", "bio saved");
					var stranger:Community = new Community(url);
					stranger.profile(alice.me.code, function(profile, stats, relation, error)
					{
						check(profile.isPrivate == true && stats == null, "private profile");
						stepCloudSave();
					});
				});
			});
		});
	}

	static function stepCloudSave():Void
	{
		alice.downloadCloudSave(function(info, error)
		{
			check(info == null && error == null, "no cloud save yet");
			alice.uploadCloudSave("first", 0, false, "test", function(saved, error, conflict)
			{
				check(error == null && saved.revision == 1, "cloud save uploaded");
				alice.uploadCloudSave("stale", 0, false, null, function(saved, error, conflict)
				{
					check(saved == null && conflict != null && conflict.revision == 1, "cloud save conflict");
					alice.downloadCloudSave(function(info, error)
					{
						check(error == null && info.data == "first" && info.device == "test", "cloud save downloaded");
						var login = alice.startBrowserLogin();
						check(login.state.length == 32 && login.url.indexOf("/community/auth/start?state=") > 0, "browser login url");
						stepMatch();
					});
				});
			});
		});
	}

	static function stepMatch():Void
	{
		rival = new Client();
		var offers:Int = 0;
		var onFound = function(client:Client) return function(offer)
		{
			offers++;
			check(offer.players == 2, "match offer");
			client.acceptMatch();
		};
		game.onMatchFound = onFound(game);
		rival.onMatchFound = onFound(rival);
		game.onMatched = function(room)
		{
			check(offers == 2 && room.playerCount == 2, "ready check match");
			check(game.queueStatus == null && game.matchOffer == null, "queue cleared");
			finish();
		};
		rival.onConnect = function()
		{
			game.findMatch({mode: "duel"}, 2, function(position, error)
			{
				check(error == null && position == 1 && game.queueStatus != null, "queued");
				rival.findMatch({mode: "duel"}, 2, null, {readyCheck: true, rating: 1000});
			}, {readyCheck: true, rating: 1010});
		};
		rival.connect(url, "Rival");
	}

	static function finish():Void
	{
		finished = true;
		game.disconnect();
		rival.disconnect();
		log('TestCommunity: $count checks' + (failed ? ", FAILED" : ""));
		#if sys
		Sys.exit(failed ? 1 : 0);
		#else
		js.Syntax.code("process.exit({0})", failed ? 1 : 0);
		#end
	}

	static function tick():Void
	{
		alice.update();
		bobby.update();
		Http.update();
		if (game != null) game.update();
		if (rival != null) rival.update();
	}

	static function run():Void
	{
		var started:Float = haxe.Timer.stamp();
		#if sys
		while (!finished)
		{
			tick();
			if (haxe.Timer.stamp() - started > 20)
			{
				log("FAIL timeout");
				Sys.exit(1);
			}
			Sys.sleep(0.01);
		}
		#else
		var timer = new haxe.Timer(10);
		timer.run = function()
		{
			tick();
			if (haxe.Timer.stamp() - started > 20)
			{
				log("FAIL timeout");
				js.Syntax.code("process.exit(1)");
			}
		};
		#end
	}
}
