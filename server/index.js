#!/usr/bin/env node
'use strict';

const { createServer } = require('./src/server');
const { Community } = require('./src/community');

function parseArgs(argv) {
	const options = {};
	for (let i = 0; i < argv.length; i++) {
		const arg = argv[i];
		if (!arg.startsWith('--')) continue;
		const [key, inline] = arg.slice(2).split('=');
		const value = inline !== undefined ? inline : (argv[i + 1] && !argv[i + 1].startsWith('--') ? argv[++i] : 'true');
		options[key] = value;
	}
	return options;
}

const args = parseArgs(process.argv.slice(2));
const env = process.env;

const options = {
	port: Number(args.port || env.PORT || 7777),
	host: args.host || env.HOST || '0.0.0.0',
	path: args.path || env.NETWORK_PATH || '/',
	motd: args.motd || env.NETWORK_MOTD || '',
	dataFile: args.data || env.NETWORK_DATA || null,
	maxClients: Number(args['max-clients'] || env.NETWORK_MAX_CLIENTS || 1000),
	maxRooms: Number(args['max-rooms'] || env.NETWORK_MAX_ROOMS || 500),
	maxPlayersPerRoom: Number(args['max-players'] || env.NETWORK_MAX_PLAYERS || 16),
	allowedOrigins: (args.origins || env.NETWORK_ORIGINS || '').split(',').map((origin) => origin.trim()).filter((origin) => origin.length > 0),
	name: args.name || env.NETWORK_NAME || 'Network Server',
	graceMs: Number(args.grace || env.NETWORK_GRACE_MS || 30000),
	uniqueNames: (args['unique-names'] || env.NETWORK_UNIQUE_NAMES) === 'true',
	maxSpectators: Number(args['max-spectators'] || env.NETWORK_MAX_SPECTATORS || 8),
	discoveryPort: Number(args.discovery || env.NETWORK_DISCOVERY_PORT || 0),
	discoveryRequest: args['discovery-request'] || env.NETWORK_DISCOVERY_REQUEST || 'NETWORK_DISCOVER',
	discoveryTag: args['discovery-tag'] || env.NETWORK_DISCOVERY_TAG || 'network',
	ratingRange: Number(args['rating-range'] || env.NETWORK_RATING_RANGE || 100),
	ratingGrowth: Number(args['rating-growth'] || env.NETWORK_RATING_GROWTH || 25),
	matchFillMs: Number(args['match-fill'] || env.NETWORK_MATCH_FILL_MS || 30000),
	readyCheckMs: Number(args['ready-check'] || env.NETWORK_READY_CHECK_MS || 15000),
	log: args.quiet !== 'true'
};

const server = createServer(options);

if ((args.community || env.NETWORK_COMMUNITY || 'true') !== 'false') {
	const dataFile = options.dataFile;
	server.use(new Community({
		file: args['community-data'] || env.NETWORK_COMMUNITY_DATA || (dataFile ? dataFile.replace(/\.json$/i, '') + '.community.json' : null),
		discordClientId: args['discord-client-id'] || env.NETWORK_DISCORD_CLIENT_ID || '',
		discordClientSecret: env.NETWORK_DISCORD_CLIENT_SECRET || '',
		publicUrl: args['public-url'] || env.NETWORK_PUBLIC_URL || env.RENDER_EXTERNAL_URL || ''
	}));
}

server.listen();

function shutdown() {
	server.close().then(() => process.exit(0));
}

process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
