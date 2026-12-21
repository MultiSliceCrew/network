'use strict';

const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createServer } = require('../src/server');
const { Community } = require('../src/community');

function fakeDiscord(url, init) {
	const token = (init.headers.Authorization || '').slice(7);
	const users = { tokenAlice: { id: '100', username: 'alice' }, tokenBobby: { id: '200', username: 'bobby' } };
	const user = users[token];
	if (!user) return Promise.resolve({ ok: false, status: 401, json: async () => ({}) });
	return Promise.resolve({ ok: true, status: 200, json: async () => ({ application: { id: '123' }, scopes: ['identify'], user }) });
}

async function start(options = {}) {
	const server = createServer({ port: 0, log: false, graceMs: 0 });
	server.use(new Community(Object.assign({ discordClientId: '123', fetch: fakeDiscord, rateBurst: 1000 }, options)));
	const { port } = await server.listen(0, '127.0.0.1');
	const call = async (method, route, body, session) => {
		const headers = { 'Content-Type': 'application/json' };
		if (session) headers.Authorization = `Bearer ${session}`;
		const response = await fetch(`http://127.0.0.1:${port}/community/${route}`, { method, headers, body: body ? JSON.stringify(body) : undefined });
		return { status: response.status, body: await response.json() };
	};
	return { server, call };
}

test('keeps one cloud save per Discord account with revisions', async () => {
	const { server, call } = await start({ maxSaveBytes: 1000 });
	try {
		assert.strictEqual((await call('GET', 'save/info')).status, 401);
		const alice = (await call('POST', 'login', { token: 'tokenAlice' })).body.session;
		const bobby = (await call('POST', 'login', { token: 'tokenBobby' })).body.session;

		assert.strictEqual((await call('GET', 'save/info', null, alice)).body.exists, false);
		assert.strictEqual((await call('GET', 'save', null, alice)).status, 404);

		const first = await call('POST', 'save', { data: '{"score":1}', revision: 0, device: 'phone' }, alice);
		assert.strictEqual(first.status, 200);
		assert.strictEqual(first.body.revision, 1);

		const same = await call('POST', 'save', { data: '{"score":1}', revision: 1 }, alice);
		assert.strictEqual(same.body.revision, 1);

		const stale = await call('POST', 'save', { data: '{"score":2}', revision: 0 }, alice);
		assert.strictEqual(stale.status, 409);
		assert.strictEqual(stale.body.info.revision, 1);

		const forced = await call('POST', 'save', { data: '{"score":3}', revision: 0, force: true }, alice);
		assert.strictEqual(forced.body.revision, 2);

		const read = await call('GET', 'save', null, alice);
		assert.strictEqual(read.body.data, '{"score":3}');
		assert.strictEqual((await call('GET', 'save/info', null, bobby)).body.exists, false);

		assert.strictEqual((await call('POST', 'save', { data: 'x'.repeat(2000), revision: 2 }, alice)).status, 413);
		assert.strictEqual((await call('POST', 'save', { revision: 2 }, alice)).status, 400);

		assert.strictEqual((await call('POST', 'save/delete', null, alice)).body.exists, false);
		assert.strictEqual((await call('GET', 'save', null, alice)).status, 404);
	} finally {
		await server.close();
	}
});

test('stores cloud saves on disk next to the community data', async () => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cloudsave-'));
	const file = path.join(dir, 'data.community.json');
	let { server, call } = await start({ file });
	const alice = (await call('POST', 'login', { token: 'tokenAlice' })).body.session;
	await call('POST', 'save', { data: 'saved on disk', revision: 0 }, alice);
	await server.close();
	assert.ok(fs.existsSync(path.join(dir, 'data.community.saves', '100.save')));

	({ server, call } = await start({ file }));
	try {
		const read = await call('GET', 'save', null, alice);
		assert.strictEqual(read.body.data, 'saved on disk');
		assert.strictEqual(read.body.revision, 1);
	} finally {
		await server.close();
		fs.rmSync(dir, { recursive: true, force: true });
	}
});
