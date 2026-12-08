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


async function hello(port, name) {
	const c = await connect(port);
	c.send({ t: 'hello', name });
	c.welcome = await c.wait('welcome');
	return c;
}

test('whispers, blocks, invites to locked rooms and declines', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 0 });
	const { port } = await server.listen(0, '127.0.0.1');
	const host = await hello(port, 'Host');
	const friend = await hello(port, 'Friend');
	const stranger = await hello(port, 'Stranger');

	host.send({ t: 'whisper', r: 1, to: 'friend', text: 'hey' });
	const whisper = await friend.wait('whisper');
	assert.strictEqual(whisper.text, 'hey');
	assert.strictEqual(whisper.name, 'Host');
	assert.strictEqual((await host.wait('whisper_ok')).to, friend.welcome.id);

	friend.send({ t: 'block', r: 2, to: stranger.welcome.id });
	assert.strictEqual((await friend.wait('block_ok')).blocked, true);
	stranger.send({ t: 'whisper', r: 3, to: friend.welcome.id, text: 'spam' });
	await stranger.wait('whisper_ok');

	host.send({ t: 'create', name: 'Locked', password: 'secret', private: true });
	const joined = await host.wait('joined');
	host.send({ t: 'invite', r: 4, to: friend.welcome.id });
	const invite = await friend.wait('invite');
	assert.strictEqual(invite.room.id, joined.room.id);
	await host.wait('invite_ok');

	stranger.send({ t: 'join', r: 5, id: joined.room.id });
	assert.strictEqual((await stranger.wait('error')).code, 'bad_password');
	friend.send({ t: 'accept', r: 6, room: joined.room.id });
	const accepted = await friend.wait('joined');
	assert.strictEqual(accepted.room.id, joined.room.id);
	const answer = await host.wait('invite_answer');
	assert.strictEqual(answer.accepted, true);

	host.send({ t: 'invite', r: 7, to: 'stranger' });
	await stranger.wait('invite');
	stranger.send({ t: 'decline', r: 8, room: joined.room.id });
	const declined = await host.wait('invite_answer');
	assert.strictEqual(declined.accepted, false);
	stranger.send({ t: 'accept', r: 9, room: joined.room.id });
	assert.strictEqual((await stranger.wait('error')).code, 'no_invite');

	for (const c of [host, friend, stranger]) c.close();
	await server.close();
});

test('room votes end when everyone voted and pick the winner', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 0 });
	const { port } = await server.listen(0, '127.0.0.1');
	const a = await hello(port, 'A');
	const b = await hello(port, 'B');
	const c = await hello(port, 'C');
	a.send({ t: 'create', name: 'Vote room', maxPlayers: 4 });
	const room = (await a.wait('joined')).room;
	b.send({ t: 'join', id: room.id });
	await b.wait('joined');
	c.send({ t: 'join', id: room.id, spectate: true });
	await c.wait('joined');

	b.send({ t: 'vote', r: 1, options: ['Bopeebo', 'Fresh'] });
	assert.strictEqual((await b.wait('error')).code, 'not_host');

	a.send({ t: 'vote', r: 2, question: 'Next song?', options: ['Bopeebo', 'Fresh', 'Dadbattle'], seconds: 30 });
	const started = await b.wait('vote_start');
	assert.deepStrictEqual(started.options, ['Bopeebo', 'Fresh', 'Dadbattle']);
	c.send({ t: 'ballot', r: 3, option: 0 });
	assert.strictEqual((await c.wait('error')).code, 'spectator');
	a.send({ t: 'ballot', option: 1 });
	await a.wait('ballot_ok');
	b.send({ t: 'ballot', option: 1 });
	const ended = await c.wait('vote_end');
	assert.strictEqual(ended.winner, 1);
	assert.strictEqual(ended.option, 'Fresh');
	assert.strictEqual(ended.reason, 'everyone');
	assert.deepStrictEqual(ended.counts, [0, 2, 0]);

	for (const s of [a, b, c]) s.close();
	await server.close();
});
