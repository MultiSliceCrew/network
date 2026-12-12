'use strict';

const test = require('node:test');
const assert = require('node:assert');
const { createServer } = require('../src/server');
const { Community, normalizeCode } = require('../src/community');

const PEOPLE = {
	tokenAlice: { id: '100', username: 'alice', global_name: 'Alice', avatar: null },
	tokenBobby: { id: '200', username: 'bobby', global_name: null, avatar: 'abc' },
	tokenCarla: { id: '300', username: 'carla', global_name: 'Carla', avatar: null }
};

function fakeDiscord(url, init) {
	const token = (init.headers.Authorization || '').slice(7);
	if (token === 'tokenOther') return Promise.resolve({ ok: true, status: 200, json: async () => ({ application: { id: '999' }, scopes: ['identify'], user: { id: '400', username: 'mallory' } }) });
	const user = PEOPLE[token];
	if (!user) return Promise.resolve({ ok: false, status: 401, json: async () => ({}) });
	return Promise.resolve({ ok: true, status: 200, json: async () => ({ application: { id: '123' }, scopes: ['identify'], user }) });
}

async function start() {
	const server = createServer({ port: 0, log: false, graceMs: 0 });
	server.use(new Community({ discordClientId: '123', fetch: fakeDiscord, rateBurst: 1000 }));
	const { port } = await server.listen(0, '127.0.0.1');
	const base = `http://127.0.0.1:${port}/community`;
	const call = async (method, route, body, session) => {
		const headers = { 'Content-Type': 'application/json' };
		if (session) headers.Authorization = `Bearer ${session}`;
		const response = await fetch(`${base}/${route}`, { method, headers, body: body ? JSON.stringify(body) : undefined });
		return { status: response.status, body: await response.json() };
	};
	return { server, call, base };
}

test('normalizes friend codes', () => {
	assert.strictEqual(normalizeCode('ms-abcd-2345'), 'MS-ABCD-2345');
	assert.strictEqual(normalizeCode('ABCD2345'), 'MS-ABCD-2345');
	assert.strictEqual(normalizeCode('abc'), null);
});

test('logs in with Discord, counts active users and handles friends', async () => {
	const { server, call } = await start();
	try {
		assert.strictEqual((await call('POST', 'login', { token: 'nope-token' })).status, 401);
		assert.strictEqual((await call('POST', 'login', { token: 'tokenOther' })).status, 403);

		const alice = await call('POST', 'login', { token: 'tokenAlice' });
		const bobby = await call('POST', 'login', { token: 'tokenBobby' });
		const carla = await call('POST', 'login', { token: 'tokenCarla' });
		assert.strictEqual(alice.status, 200);
		assert.match(alice.body.me.code, /^MS-[A-Z0-9]{4}-[A-Z0-9]{4}$/);

		await call('POST', 'ping', { visitor: 'visitor-anon-1' });
		const stats = await call('POST', 'ping', { visitor: 'visitor-alice-1' }, alice.body.session);
		assert.strictEqual(stats.body.members, 3);
		assert.strictEqual(stats.body.loggedIn, 3);
		assert.ok(stats.body.online >= 3);

		assert.strictEqual((await call('GET', 'friends')).status, 401);
		assert.strictEqual((await call('POST', 'friends/request', { username: 'alice' }, alice.body.session)).status, 400);
		assert.strictEqual((await call('POST', 'friends/request', { username: 'ghost' }, alice.body.session)).status, 404);

		const sent = await call('POST', 'friends/request', { username: '@Bobby' }, alice.body.session);
		assert.strictEqual(sent.status, 200);
		assert.strictEqual(sent.body.outgoing[0].id, '200');
		assert.strictEqual((await call('POST', 'friends/request', { username: 'bobby' }, alice.body.session)).status, 409);

		const bobbyView = await call('GET', 'friends', null, bobby.body.session);
		assert.strictEqual(bobbyView.body.incoming[0].id, '100');
		const accepted = await call('POST', 'friends/accept', { id: '100' }, bobby.body.session);
		assert.strictEqual(accepted.body.friends[0].username, 'alice');
		assert.strictEqual(accepted.body.friends[0].online, true);

		const byCode = await call('POST', 'friends/request', { code: alice.body.me.code.toLowerCase() }, carla.body.session);
		assert.strictEqual(byCode.status, 200);
		const back = await call('POST', 'friends/request', { username: 'carla' }, alice.body.session);
		assert.deepStrictEqual(back.body.friends.map((friend) => friend.id).sort(), ['200', '300']);

		const removed = await call('POST', 'friends/remove', { id: '200' }, alice.body.session);
		assert.deepStrictEqual(removed.body.friends.map((friend) => friend.id), ['300']);
		assert.strictEqual((await call('GET', 'friends', null, bobby.body.session)).body.friends.length, 0);

		assert.strictEqual((await call('GET', 'me', null, carla.body.session)).body.me.code !== undefined, true);
		await call('POST', 'logout', {}, carla.body.session);
		assert.strictEqual((await call('GET', 'me', null, carla.body.session)).status, 401);

		const preflight = await fetch(`http://127.0.0.1:${server.http.address().port}/community/friends`, { method: 'OPTIONS' });
		assert.match(preflight.headers.get('access-control-allow-headers'), /Authorization/);
	} finally {
		await server.close();
	}
});
