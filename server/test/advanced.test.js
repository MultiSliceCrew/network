'use strict';

const test = require('node:test');
const assert = require('node:assert');
const { createServer } = require('../src/server');

function connect(port) {
	return new Promise((resolve, reject) => {
		const socket = new WebSocket(`ws://127.0.0.1:${port}/`);
		const queue = [];
		const waiters = [];
		socket.binaryType = 'arraybuffer';
		socket.addEventListener('message', (event) => {
			const message = typeof event.data === 'string' ? JSON.parse(event.data) : { binary: Buffer.from(event.data) };
			const index = waiters.findIndex((waiter) => waiter.match(message));
			if (index >= 0) waiters.splice(index, 1)[0].resolve(message);
			else queue.push(message);
		});
		socket.addEventListener('open', () => resolve({
			socket,
			send: (message) => socket.send(JSON.stringify(message)),
			wait: (type) => new Promise((done, fail) => {
				const match = (message) => type === 'binary' ? message.binary !== undefined : message.t === type;
				const index = queue.findIndex(match);
				if (index >= 0) return done(queue.splice(index, 1)[0]);
				const timer = setTimeout(() => fail(new Error('timeout waiting for ' + type)), 2000);
				waiters.push({ match, resolve: (message) => { clearTimeout(timer); done(message); } });
			}),
			close: () => socket.close()
		}));
		socket.addEventListener('error', reject);
	});
}

const dgram = require('node:dgram');

async function hello(port, name, extra = {}) {
	const client = await connect(port);
	client.send(Object.assign({ t: 'hello', name }, extra));
	client.welcome = await client.wait('welcome');
	return client;
}

test('sessions resume a dropped player in their room', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 2000 });
	const { port } = await server.listen(0, '127.0.0.1');
	const a = await hello(port, 'Alice');
	const b = await hello(port, 'Bob');
	a.send({ t: 'create', name: 'R' });
	const room = (await a.wait('joined')).room;
	b.send({ t: 'join', id: room.id });
	await b.wait('joined');
	await a.wait('peer_join');

	b.close();
	assert.strictEqual((await a.wait('peer_away')).id, b.welcome.id);

	const back = await hello(port, 'Whoever', { session: b.welcome.session });
	assert.strictEqual(back.welcome.resumed, true);
	assert.strictEqual(back.welcome.id, b.welcome.id);
	assert.strictEqual(back.welcome.name, 'Bob');
	const rejoined = await back.wait('joined');
	assert.strictEqual(rejoined.resumed, true);
	assert.strictEqual(rejoined.room.id, room.id);
	assert.strictEqual((await a.wait('peer_back')).id, b.welcome.id);

	back.send({ t: 'bye' });
	assert.strictEqual((await a.wait('peer_leave')).reason, 'left');
	a.close();
	await server.close();
});

test('grace expiry removes the player', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 150 });
	const { port } = await server.listen(0, '127.0.0.1');
	const a = await hello(port, 'Alice');
	const b = await hello(port, 'Bob');
	a.send({ t: 'create' });
	const room = (await a.wait('joined')).room;
	b.send({ t: 'join', id: room.id });
	await b.wait('joined');
	a.close();
	await b.wait('peer_away');
	const left = await b.wait('peer_leave');
	assert.strictEqual(left.reason, 'timeout');
	assert.strictEqual((await b.wait('host')).id, b.welcome.id);
	b.close();
	await server.close();
});

test('spectators, chat history, pings and system messages', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 0, pingBroadcastInterval: 50, name: 'Test Server' });
	const { port } = await server.listen(0, '127.0.0.1');
	const a = await hello(port, 'Alice');
	const b = await hello(port, 'Bob');
	const c = await hello(port, 'Cam');
	a.send({ t: 'create', maxPlayers: 1 });
	const room = (await a.wait('joined')).room;
	a.send({ t: 'chat', text: 'first' });
	await a.wait('chat');
	b.send({ t: 'join', id: room.id });
	assert.strictEqual((await b.wait('error')).code, 'room_full');
	b.send({ t: 'join', id: room.id, spectate: true });
	const joined = await b.wait('joined');
	assert.strictEqual(joined.room.history[0].text, 'first');
	assert.strictEqual(joined.room.players.find((p) => p.id === b.welcome.id).spectator, true);
	assert.strictEqual(joined.room.spectators, 1);
	assert.strictEqual(joined.room.players.length, 2);

	c.send({ t: 'list' });
	const listed = (await c.wait('rooms')).rooms[0];
	assert.strictEqual(listed.players, 1);
	assert.strictEqual(listed.host, 'Alice');

	a.send({ t: 'ping', time: 1, rtt: 42 });
	await a.wait('pong');
	let pings;
	do pings = await b.wait('pings');
	while (pings.pings[a.welcome.id] !== 42);

	server.rooms.get(room.id).system('hello all');
	const system = await b.wait('chat');
	assert.strictEqual(system.system, true);
	assert.strictEqual(system.name, 'Test Server');
	a.close();
	b.close();
	c.close();
	await server.close();
});

test('matchmaking queue', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 0 });
	const { port } = await server.listen(0, '127.0.0.1');
	const a = await hello(port, 'Alice');
	const b = await hello(port, 'Bob');
	const c = await hello(port, 'Cam');
	a.send({ t: 'queue', meta: { song: 'x', mode: 'versus' }, size: 2, r: 5 });
	const queued = await a.wait('queued');
	assert.strictEqual(queued.position, 1);
	assert.strictEqual(queued.r, 5);
	c.send({ t: 'queue', meta: { song: 'y' }, size: 2 });
	await c.wait('queued');
	b.send({ t: 'queue', meta: { mode: 'versus', song: 'x' }, size: 2 });
	await b.wait('queued');
	const matchA = await a.wait('matched');
	const matchB = await b.wait('matched');
	assert.strictEqual(matchA.room.id, matchB.room.id);
	assert.strictEqual(matchA.room.players.length, 2);
	assert.strictEqual(matchA.room.meta.song, 'x');
	c.send({ t: 'unqueue', r: 1 });
	assert.strictEqual((await c.wait('unqueued')).was, true);
	a.close();
	b.close();
	c.close();
	await server.close();
});

test('plugins, protocol checks and unique names', async () => {
	const banned = new Set();
	const server = createServer({ port: 0, log: false, graceMs: 0, protocol: 3, game: 'multislice', uniqueNames: true });
	server.use({
		chat(client, room, text) {
			if (text === '/ping') {
				client.send({ t: 'chat', system: true, from: 0, text: 'pong' });
				return true;
			}
		},
		kick(room, host, target) {
			banned.add(target.session + room.id);
		},
		canJoin(client, room) {
			if (banned.has(client.session + room.id)) return 'You were removed from this room';
		}
	});
	server.on('custom', function (client, message) {
		client.send({ t: 'custom', r: message.r, echo: message.value * 2 });
	});
	const { port } = await server.listen(0, '127.0.0.1');

	const old = await connect(port);
	old.send({ t: 'hello', name: 'Old', protocol: 2 });
	assert.strictEqual((await old.wait('error')).code, 'protocol');

	const a = await hello(port, 'Same', { protocol: 3, game: 'multislice' });
	const b = await hello(port, 'same', { protocol: 3 });
	assert.notStrictEqual(b.welcome.name.toLowerCase(), 'same');

	a.send({ t: 'custom', value: 21, r: 9 });
	assert.strictEqual((await a.wait('custom')).echo, 42);

	a.send({ t: 'create' });
	const room = (await a.wait('joined')).room;
	a.send({ t: 'chat', text: '/ping' });
	assert.strictEqual((await a.wait('chat')).text, 'pong');
	b.send({ t: 'join', id: room.id });
	await b.wait('joined');
	a.send({ t: 'kick', id: b.welcome.id });
	await b.wait('kicked');
	b.send({ t: 'join', id: room.id });
	const refused = await b.wait('error');
	assert.strictEqual(refused.code, 'refused');
	a.close();
	b.close();
	await server.close();
});

test('lan discovery answers', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 0, discoveryPort: 17979, discoveryRequest: 'PING_TEST', discoveryTag: 'tester', name: 'Lan' });
	const { port } = await server.listen(0, '127.0.0.1');
	const socket = dgram.createSocket('udp4');
	const reply = await new Promise((resolve, reject) => {
		const timer = setTimeout(() => reject(new Error('no discovery reply')), 2000);
		socket.on('message', (message) => {
			clearTimeout(timer);
			resolve(JSON.parse(message.toString()));
		});
		socket.send(Buffer.from('PING_TEST'), 17979, '127.0.0.1');
	});
	socket.close();
	assert.strictEqual(reply.type, 'tester');
	assert.strictEqual(reply.port, port);
	assert.strictEqual(reply.name, 'Lan');
	await server.close();
});
