package;

import network.Client;

class TestSocial
{
	static var failed:Bool = false;
	static var done:Bool = false;
	static var count:Int = 0;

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
		var port:String = #if sys Sys.getEnv("NETWORK_PORT") #else js.Syntax.code("process.env.NETWORK_PORT") #end;
		var url:String = 'ws://127.0.0.1:$port/';
		var a:Client = new Client();
		var b:Client = new Client();
		var whispered:Bool = false;
		var answered:Bool = false;
		var voteEnded:Bool = false;
		var updates:Int = 0;

		a.onConnect = function() b.connect(url, "Social Bee");
		b.onConnect = function()
		{
			a.whisper(b.id, "psst", function(to, error) check(error == null && to == b.id, "whisper sent"));
		};
		b.onWhisper = function(from, name, text)
		{
			check(from == a.id && text == "psst", "whisper received");
			whispered = true;
			a.createRoom({name: "Social", password: "pw", isPrivate: true}, function(room, error)
			{
				check(error == null, "room created");
				a.invite(b.name, function(to, error) check(error == null && to == b.id, "invite sent"));
			});
		};
		b.onInvite = function(invite)
		{
			check(invite.from == a.id && invite.room.id == a.room.id, "invite received");
			check(b.pendingInvites().length == 1, "invite pending");
			b.acceptInvite(invite.room.id, function(room, error) check(error == null && room != null && room.id == a.room.id, "joined through invite"));
		};
		a.onInviteAnswer = function(id, name, accepted)
		{
			check(id == b.id && accepted, "invite accepted");
			answered = true;
			a.startVote(["Bopeebo", "Fresh"], "Next?", 30, true, "random", function(id, error) check(error == null && id != null, "vote started"));
		};
		b.onVoteStart = function(vote)
		{
			check(vote.options.length == 2 && vote.question == "Next?", "vote seen");
			check(b.voteRemaining() > 20, "vote remaining");
			a.vote(1);
			b.vote(1);
		};
		a.onVoteUpdate = function(vote) updates++;
		a.onVoteEnd = function(result)
		{
			check(result.winner == 1 && result.option == "Fresh" && result.reason == "everyone", "vote result");
			check(a.room.vote == null, "vote cleared");
			voteEnded = true;
		};

		a.connect(url, "Social Ace");
		var began:Float = haxe.Timer.stamp();
		var step = function():Bool
		{
			a.update();
			b.update();
			if (whispered && answered && voteEnded && !done)
			{
				check(updates >= 1, "vote updates");
				a.disconnect();
				b.disconnect();
				done = true;
			}
			return done || haxe.Timer.stamp() - began > 10;
		};

		#if sys
		while (!step())
			Sys.sleep(0.005);
		finish();
		#else
		var timer:haxe.Timer = new haxe.Timer(5);
		timer.run = function()
		{
			if (step())
			{
				timer.stop();
				finish();
			}
		};
		#end
	}

	static function finish():Void
	{
		if (!done) failed = true;
		log('$count social checks passed' + (failed ? ", FAILED" : ""));
		#if sys
		Sys.exit(failed ? 1 : 0);
		#else
		js.Syntax.code("process.exit({0})", failed ? 1 : 0);
		#end
	}
}
