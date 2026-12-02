#!/usr/bin/env node
'use strict';
const fs = require('fs');
const ROOT = '/Users/nicolas.rodsevich/src/mason';
const inp = JSON.parse(fs.readFileSync(ROOT + '/.understand-anything/tmp/ua-arch-input.json', 'utf8'));

function isTest(fp) {
  return /(^|\/)tests?\//.test(fp) ||
    /_test\.dart$/.test(fp) ||
    /\.test\.(ts|js)$/.test(fp) ||
    /\.spec\.(ts|js)$/.test(fp) ||
    /\/__tests__\//.test(fp);
}

// Priority-ordered classifier. First match wins -> guarantees exactly-one assignment.
function classify(n) {
  const fp = n.filePath;
  const type = n.type;

  // 1) CI/CD pipelines & steps (highest priority — node type wins)
  if (type === 'pipeline' || type === 'step') return 'ci-cd';

  // 2) Tests & fixtures (cross-cutting; classify before package routing)
  if (isTest(fp)) return 'test';

  // 3) Documentation (any document node not inside a test dir)
  if (type === 'document') return 'documentation';

  // 4) Bricks (example templates) + example app
  if (fp.startsWith('bricks/') || fp.startsWith('apps/')) return 'bricks';

  // 5) VS Code extension
  if (fp.startsWith('extensions/vscode/')) {
    // config files of the extension still belong with infra/config layer? Keep extension cohesive.
    return 'vscode';
  }

  // 6) Per-package source layers
  if (fp.startsWith('packages/mustachex/')) {
    if (type === 'config') return 'infra-config';
    return 'mustachex';
  }
  if (fp.startsWith('packages/mcp_masonex/')) {
    if (type === 'config') return 'infra-config';
    return 'mcp';
  }
  if (fp.startsWith('packages/mason_api/')) {
    if (type === 'config') return 'infra-config';
    return 'support';
  }
  if (fp.startsWith('packages/mason_logger/')) {
    if (type === 'config') return 'infra-config';
    return 'support';
  }
  if (fp.startsWith('packages/masonex/')) {
    if (type === 'config') return 'infra-config';
    return 'masonex';
  }

  // 7) Everything else: root configs, tooling, .github configs, .agent, .understand-anything
  return 'infra-config';
}

const buckets = {};
for (const n of inp.fileNodes) {
  const layer = classify(n);
  (buckets[layer] = buckets[layer] || []).push(n.id);
}

// Report
let total = 0;
for (const [k, v] of Object.entries(buckets)) { console.log(k + ': ' + v.length); total += v.length; }
console.log('TOTAL assigned:', total, '/ input:', inp.fileNodes.length);
// verify no dupes / no missing
const seen = new Set();
let dup = 0;
for (const v of Object.values(buckets)) for (const id of v) { if (seen.has(id)) dup++; seen.add(id); }
console.log('dupes:', dup, 'unique:', seen.size);
const missing = inp.fileNodes.filter(n => !seen.has(n.id));
console.log('missing:', missing.length);

fs.writeFileSync(ROOT + '/.understand-anything/tmp/ua-buckets.json', JSON.stringify(buckets, null, 2));
