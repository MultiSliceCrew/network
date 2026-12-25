package network;

/**
	How long to wait before each new try: every delay is longer than the last one, with a random part
	so many players don't come back at the same moment.
**/
class Backoff
{
	public var first:Float;
	public var max:Float;
	public var factor:Float;
	public var jitter:Float;
	public var tries(default, null):Int = 0;

	public function new(first:Float = 0.5, max:Float = 30, factor:Float = 2, jitter:Float = 0.2)
	{
		this.first = first;
		this.max = max;
		this.factor = factor;
		this.jitter = jitter;
	}

	public function next():Float
	{
		var delay:Float = Math.min(max, first * Math.pow(factor, tries));
		tries++;
		if (jitter > 0) delay *= 1 + (Math.random() * 2 - 1) * jitter;
		return delay;
	}

	public function reset():Void
	{
		tries = 0;
	}
}
