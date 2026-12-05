package network;

interface Messenger
{
	public var id(default, null):Int;
	public function send(event:String, ?payload:Dynamic, ?to:Array<Int>, echo:Bool = false):Bool;
	public function on(event:String, handler:Int->Dynamic->Void):Void;
	public function off(event:String, ?handler:Int->Dynamic->Void):Void;
	public function hasPeer(id:Int):Bool;
	public function serverTime():Float;
}
