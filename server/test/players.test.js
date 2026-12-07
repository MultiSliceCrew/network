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

test('online players, reserved names and forced renames', async () => {
	const reserved = new Set(['owner']);
	const server = createServer({ port: 0, log: false, graceMs: 0, uniqueNames: true });
	server.use({
		nameAllowed: (name, client) => !reserved.has(name.toLowerCase()) || client.ext.account === name.toLowerCase(),
		playerInfo: (client) => ({ account: Boolean(client.ext.account) })
	});
	const { port } = await server.listen(0, '127.0.0.1');

	const a = await connect(port);
	a.send({ t: 'hello', name: 'Owner' });
	const welcomeA = await a.wait('welcome');
	assert.strictEqual(welcomeA.name, 'Owner2');

	const b = await connect(port);
	b.send({ t: 'hello', name: 'Guest' });
	const welcomeB = await b.wait('welcome');

	const clientA = server.clients.get(welcomeA.id);
	clientA.ext.account = 'owner';
	assert.strictEqual(server.setName(clientA, 'Owner', true), 'Owner');
	assert.strictEqual((await a.wait('renamed')).name, 'Owner');

	b.send({ t: 'create', name: 'Public room' });
	await b.wait('joined');

	a.send({ t: 'players', r: 1 });
	const list = await a.wait('players');
	assert.strictEqual(list.total, 2);
	const owner = list.players.find((player) => player.id === welcomeA.id);
	const guest = list.players.find((player) => player.id === welcomeB.id);
	assert.strictEqual(owner.name, 'Owner');
	assert.strictEqual(owner.account, true);
	assert.strictEqual(guest.account, false);
	assert.strictEqual(guest.roomName, 'Public room');

	a.close();
	b.close();
	await server.close();
});
