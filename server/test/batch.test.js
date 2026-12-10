'use strict';

const test = require('node:test');
const assert = require('node:assert');
const { createServer } = require('../src/server');

function open(port) {
	return new Promise((resolve, reject) => {
		const socket = new WebSocket(`ws://127.0.0.1:${port}/`);
		const frames = [];
		socket.addEventListener('message', (event) => frames.push(JSON.parse(event.data)));
		socket.addEventListener('open', () => resolve({ socket, frames, send: (message) => socket.send(JSON.stringify(message)) }));
		socket.addEventListener('error', reject);
	});
}

const wait = (ms) => new Promise((done) => setTimeout(done, ms));

test('batches messages for clients that ask for it', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 0 });
	const { port } = await server.listen(0, '127.0.0.1');

	const fast = await open(port);
	const plain = await open(port);
	fast.send({ t: 'hello', name: 'Fast', features: ['batch'] });
	plain.send({ t: 'hello', name: 'Plain' });
	await wait(100);
	assert.deepStrictEqual(fast.frames[0].features, ['batch']);
	assert.strictEqual(plain.frames[0].t, 'welcome');

	fast.frames.length = 0;
	plain.frames.length = 0;
	fast.send({ t: 'create', name: 'Batch', maxPlayers: 4, r: 1 });
	await wait(100);
	const batch = fast.frames.find((frame) => frame.t === 'batch');
	const flat = fast.frames.flatMap((frame) => frame.t === 'batch' ? frame.m : [frame]);
	assert.ok(flat.some((message) => message.t === 'joined' && message.r === 1));
	assert.ok(batch === undefined || batch.m.length > 1);

	plain.send({ t: 'join', id: flat.find((message) => message.t === 'joined').room.id, r: 2 });
	await wait(100);
	assert.ok(plain.frames.every((frame) => frame.t !== 'batch'));
	assert.ok(plain.frames.some((frame) => frame.t === 'joined'));
	const afterJoin = fast.frames.flatMap((frame) => frame.t === 'batch' ? frame.m : [frame]);
	assert.ok(afterJoin.some((message) => message.t === 'peer_join'));

	for (let i = 0; i < 5; i++) fast.send({ t: 'ping', time: i });
	await wait(100);
	const pongs = fast.frames.flatMap((frame) => frame.t === 'batch' ? frame.m : [frame]).filter((message) => message.t === 'pong');
	assert.deepStrictEqual(pongs.map((pong) => pong.time), [0, 1, 2, 3, 4]);

	fast.socket.close();
	plain.socket.close();
	await server.close();
});
