package network;

typedef PlayerInfo =
{
	var id:Int;
	var name:String;
	var data:Dynamic;
	var ping:Int;
	var away:Bool;
	var spectator:Bool;
}

typedef OnlinePlayerInfo =
{
	var id:Int;
	var name:String;
	var ping:Int;
	var away:Bool;
	var spectator:Bool;
	var room:Null<String>;
	var roomName:Null<String>;
	var inRoom:Bool;
	var since:Float;
	var extra:Dynamic;
}

typedef ChatMessage =
{
	var from:Int;
	var name:String;
	var text:String;
	var system:Bool;
	var time:Float;
	var data:Dynamic;
}

typedef ServerInfo =
{
	var name:String;
	var version:String;
	var motd:String;
	var clients:Int;
	var rooms:Int;
	var uptime:Float;
}

typedef DiscoveredServer =
{
	var name:String;
	var host:String;
	var port:Int;
	var path:String;
	var motd:String;
	var clients:Int;
	var rooms:Int;
	var url:String;
	var data:Dynamic;
}

typedef RoomSummary =
{
	var id:String;
	var name:String;
	var players:Int;
	var spectators:Int;
	var host:String;
	var maxPlayers:Int;
	var locked:Bool;
	var started:Bool;
	var meta:Dynamic;
}

typedef RoomOptions =
{
	@:optional var name:String;
	@:optional var maxPlayers:Int;
	@:optional var password:String;
	@:optional var meta:Dynamic;
	@:optional var isPrivate:Bool;
	@:optional var lockOnStart:Bool;
	@:optional var spectate:Bool;
}

typedef ScoreEntry =
{
	var name:String;
	var score:Float;
	var data:Dynamic;
	var time:Float;
}

typedef NetworkError =
{
	var code:String;
	var message:String;
}

typedef InviteInfo =
{
	var from:Int;
	var name:String;
	var room:RoomSummary;
	var expires:Float;
}

typedef VoteInfo =
{
	var id:String;
	var question:String;
	var options:Array<Dynamic>;
	var endsAt:Float;
	var counts:Array<Int>;
	var from:Int;
}

typedef VoteResult =
{
	var id:String;
	var counts:Array<Int>;
	var winner:Int;
	var option:Dynamic;
	var tie:Bool;
	var reason:String;
}

typedef MatchOptions =
{
	@:optional var rating:Float;
	@:optional var minSize:Int;
	@:optional var readyCheck:Bool;
}

typedef QueueStatus =
{
	var position:Int;
	var size:Int;
	var minSize:Int;
	var waiting:Int;
	var estimate:Float;
}

typedef MatchOffer =
{
	var id:String;
	var players:Int;
	var timeout:Float;
	var ready:Int;
}
