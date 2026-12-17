#!/usr/bin/env node
// Regenerate the self-contained SwiftUI library using the source project's own resolver.
// Usage: node scripts/sync_cardex.cjs /path/to/trusted/cardex [--check]
const fs = require('node:fs');
const path = require('node:path');
const { createRequire } = require('node:module');
const assert = require('node:assert/strict');
const argument = process.argv[2];
assert(argument && !argument.startsWith('-'), 'Provide a trusted Cardex checkout with its dependencies installed.');
const root = fs.realpathSync(argument);
const output = path.resolve(__dirname, '../Sources/PickBankUI/Resources/Cardex');
const check = process.argv.includes('--check');
const source = createRequire(path.join(root, 'package.json'));
process.chdir(root);
source('tsx/cjs');
const { hydrateCompactCard } = source('./src/engine/spec/hydrateCard.ts');
const { getCardFrontArtUri, hasExactCardFrontArt, getCardStudioPlateUri } = source('./src/data/cardArtRegistry.ts');
const { getCardBackPlateUri } = source('./src/data/cardBackArtRegistry.ts');
const issuers = new Map(source('./data/issuers.json').map(row => [row.id, row.name]));
const networks = new Map(source('./data/networks.json').map(row => [row.id, row.name]));
const rows = fs.readdirSync('data/catalog').filter(x => x.endsWith('.json')).sort()
    .flatMap(file => source('./data/catalog/' + file));
const ids = new Set();
const assets = new Map();
for (const [dir, target] of [['cards', 'Art'], ['textures', 'Textures']]) {
    const base = 'public/' + dir;
    for (const file of fs.readdirSync(base, { recursive: true }).sort()) {
        const origin = path.join(base, file);
        if (!/\.(webp|png)$/i.test(file)) continue;
        assert(fs.lstatSync(origin).isFile() && fs.realpathSync(origin).startsWith(root + path.sep));
        assets.set(target + '/' + file, fs.readFileSync(origin));
    }
}
function asset(uri) {
    if (!uri) return undefined;
    const relative = uri.replace(/^\/cards\//, 'Art/').replace(/^\/textures\//, 'Textures/');
    assert(assets.has(relative), 'Missing asset ' + uri);
    return relative;
}
const cards = rows.map(row => {
    assert(!ids.has(row.id), 'Duplicate ID ' + row.id);
    ids.add(row.id);
    const issuer = issuers.get(row.i);
    assert(issuer && row.n.every(n => networks.has(n)));
    const card = hydrateCompactCard(row, { id: row.i, name: issuer });
    const art = asset(getCardFrontArtUri(card));
    return {
        id: row.id, name: row.z, englishName: row.e, issuerId: row.i, issuerName: issuer.zh,
        issuerEnglish: issuer.en, networks: row.n, region: row.r, material: row.m, kind: row.k,
        orientation: card.orientation, colors: row.cl, year: row.y, aliases: row.al, design: row.a,
        art, exact: hasExactCardFrontArt(card), plate: asset(getCardStudioPlateUri(card)),
        reverse: asset(getCardBackPlateUri(card))
    };
});
const exhibits = source('./data/exhibits.json').map(({ id, title, cardIds }) => {
    assert(cardIds.every(item => ids.has(item)), 'Unknown design in exhibit ' + id);
    return { id, name: title.zh, englishName: title.en, cardIds };
});
const header = JSON.stringify({ schemaVersion: 2, exhibits, networks: Object.fromEntries(networks) });
const json = header.slice(0, -1) + ',"cards":[\n' + cards.map(v => JSON.stringify(v)).join(',\n') + '\n]}\n';
assets.set('catalog.json', Buffer.from(json));
for (const [file, bytes] of assets) {
    const to = path.join(output, file);
    if (check) assert(fs.readFileSync(to).equals(bytes), 'Stale asset ' + file);
    else {
        fs.mkdirSync(path.dirname(to), { recursive: true });
        fs.writeFileSync(to, bytes);
    }
}
for (const file of fs.readdirSync(output, { recursive: true })) {
    if (file !== "sample.json" && /\.(webp|png|json)$/i.test(file)) assert(assets.has(file), 'Unexpected asset ' + file);
}
console.log(JSON.stringify({
    cards: cards.length, exact: cards.filter(x => x.exact).length, withArt: cards.filter(x => x.art).length,
    exhibits: exhibits.length, issuers: issuers.size, networks: networks.size,
    art: [...assets.keys()].filter(x => x.startsWith('Art/')).length, textures: assets.size - 1 - [...assets.keys()].filter(x => x.startsWith('Art/')).length
}));
