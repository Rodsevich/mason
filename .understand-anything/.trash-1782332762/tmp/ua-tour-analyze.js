#!/usr/bin/env node
'use strict';

const fs = require('fs');

function main() {
  const inPath = process.argv[2];
  const outPath = process.argv[3];
  if (!inPath || !outPath) {
    console.error('Usage: ua-tour-analyze.js <input.json> <output.json>');
    process.exit(1);
  }

  const raw = JSON.parse(fs.readFileSync(inPath, 'utf8'));
  const nodes = raw.nodes || [];
  const edges = raw.edges || [];
  const layers = raw.layers || [];

  const nodeById = new Map();
  for (const n of nodes) nodeById.set(n.id, n);

  // --- Fan-in / Fan-out ---
  const fanIn = new Map();
  const fanOut = new Map();
  for (const n of nodes) {
    fanIn.set(n.id, 0);
    fanOut.set(n.id, 0);
  }
  for (const e of edges) {
    if (!nodeById.has(e.source) || !nodeById.has(e.target)) continue;
    fanOut.set(e.source, (fanOut.get(e.source) || 0) + 1);
    fanIn.set(e.target, (fanIn.get(e.target) || 0) + 1);
  }

  const fanInRanking = [...nodeById.keys()]
    .map((id) => ({ id, fanIn: fanIn.get(id) || 0, name: nodeById.get(id).name }))
    .sort((a, b) => b.fanIn - a.fanIn)
    .slice(0, 20);

  const fanOutRanking = [...nodeById.keys()]
    .map((id) => ({ id, fanOut: fanOut.get(id) || 0, name: nodeById.get(id).name }))
    .sort((a, b) => b.fanOut - a.fanOut)
    .slice(0, 20);

  // --- Entry point candidates ---
  const fanOutValues = [...fanOut.values()].sort((a, b) => b - a);
  const fanOutTop10Idx = Math.max(0, Math.floor(fanOutValues.length * 0.1) - 1);
  const fanOutTop10Threshold = fanOutValues.length ? fanOutValues[fanOutTop10Idx] : 0;
  const fanInValues = [...fanIn.values()].sort((a, b) => a - b);
  const fanInBottom25Idx = Math.max(0, Math.floor(fanInValues.length * 0.25) - 1);
  const fanInBottom25Threshold = fanInValues.length ? fanInValues[fanInBottom25Idx] : 0;

  const ENTRY_NAMES = new Set([
    'index.ts', 'index.js', 'main.ts', 'main.js', 'app.ts', 'app.js',
    'server.ts', 'server.js', 'mod.rs', 'main.go', 'main.py', 'main.rs',
    'manage.py', 'app.py', 'wsgi.py', 'asgi.py', 'run.py', '__main__.py',
    'Application.java', 'Main.java', 'Program.cs', 'config.ru', 'index.php',
    'App.swift', 'Application.kt', 'main.cpp', 'main.c', 'main.dart',
  ]);

  function depth(fp) {
    if (!fp) return 99;
    return fp.split('/').length - 1;
  }

  const entryScores = [];
  for (const n of nodes) {
    let score = 0;
    const name = n.name || '';
    const fp = n.filePath || '';
    if (n.type === 'document') {
      if (name === 'README.md' && depth(fp) === 0) score += 5;
      else if (name === 'README.md') score += 3; // package-level README still strong
      else if (name.endsWith('.md') && depth(fp) === 0) score += 2;
    } else if (n.type === 'file') {
      if (ENTRY_NAMES.has(name)) score += 3;
      // .dart bin entrypoints (e.g. bin/masonex.dart) — treat bin/<x>.dart as entry
      if (/^bin\/.+\.dart$/.test(fp) || /\/bin\/[^/]+\.dart$/.test(fp)) score += 3;
      if (depth(fp) <= 1) score += 1;
      if ((fanOut.get(n.id) || 0) >= fanOutTop10Threshold && fanOutTop10Threshold > 0) score += 1;
      if ((fanIn.get(n.id) || 0) <= fanInBottom25Threshold) score += 1;
    }
    if (score > 0) entryScores.push({ id: n.id, score, name, type: n.type, summary: n.summary || '' });
  }
  entryScores.sort((a, b) => b.score - a.score);
  const entryPointCandidates = entryScores.slice(0, 8);

  // --- BFS from top CODE entry point ---
  const adj = new Map();
  for (const n of nodes) adj.set(n.id, []);
  for (const e of edges) {
    if (e.type === 'imports' || e.type === 'calls') {
      if (adj.has(e.source)) adj.get(e.source).push(e.target);
    }
  }

  const codeEntry = entryScores.find((c) => c.type === 'file');
  const startNode = codeEntry ? codeEntry.id : (nodes[0] ? nodes[0].id : null);

  const order = [];
  const depthMap = {};
  const byDepth = {};
  if (startNode) {
    const visited = new Set([startNode]);
    let frontier = [startNode];
    depthMap[startNode] = 0;
    let d = 0;
    while (frontier.length) {
      const next = [];
      for (const id of frontier) {
        order.push(id);
        if (!byDepth[d]) byDepth[d] = [];
        byDepth[d].push(id);
        for (const t of (adj.get(id) || [])) {
          if (!visited.has(t)) {
            visited.add(t);
            depthMap[t] = d + 1;
            next.push(t);
          }
        }
      }
      frontier = next;
      d += 1;
    }
  }

  // --- Non-code inventory ---
  function entry(n) { return { id: n.id, name: n.name, type: n.type, summary: n.summary || '' }; }
  const nonCodeFiles = { documentation: [], infrastructure: [], data: [], config: [] };
  for (const n of nodes) {
    if (n.type === 'document') nonCodeFiles.documentation.push(entry(n));
    else if (n.type === 'pipeline' || n.type === 'step') nonCodeFiles.infrastructure.push(entry(n));
    else if (n.type === 'config') nonCodeFiles.config.push(entry(n));
  }

  // --- Clusters via bidirectional relationships ---
  const edgeSet = new Set();
  for (const e of edges) {
    if (e.type === 'imports' || e.type === 'calls' || e.type === 'depends_on' || e.type === 'related') {
      edgeSet.add(e.source + '||' + e.target);
    }
  }
  const pairCount = new Map(); // undirected pair -> count of directed edges between them (any type)
  const undirected = new Map();
  for (const e of edges) {
    const key = [e.source, e.target].sort().join('||');
    undirected.set(key, (undirected.get(key) || 0) + 1);
  }
  const clusters = [];
  const seenPair = new Set();
  for (const e of edges) {
    const rev = e.target + '||' + e.source;
    const fwd = e.source + '||' + e.target;
    if (edgeSet.has(fwd) && edgeSet.has(rev)) {
      const key = [e.source, e.target].sort().join('||');
      if (seenPair.has(key)) continue;
      seenPair.add(key);
      const members = new Set([e.source, e.target]);
      // expand: add nodes connected to 2+ members
      for (const n of nodes) {
        if (members.has(n.id)) continue;
        let conn = 0;
        for (const m of members) {
          if (undirected.has([n.id, m].sort().join('||'))) conn += 1;
        }
        if (conn >= 2 && members.size < 5) members.add(n.id);
      }
      const memberArr = [...members];
      let edgeCount = 0;
      for (let i = 0; i < memberArr.length; i++) {
        for (let j = 0; j < memberArr.length; j++) {
          if (i === j) continue;
          if (edgeSet.has(memberArr[i] + '||' + memberArr[j])) edgeCount += 1;
        }
      }
      clusters.push({ nodes: memberArr, edgeCount });
    }
  }
  clusters.sort((a, b) => b.edgeCount - a.edgeCount);
  const topClusters = clusters.slice(0, 10);

  // --- Node summary index ---
  const nodeSummaryIndex = {};
  for (const n of nodes) {
    nodeSummaryIndex[n.id] = { name: n.name, type: n.type, summary: n.summary || '' };
  }

  const result = {
    scriptCompleted: true,
    entryPointCandidates: entryPointCandidates.map((c) => ({
      id: c.id, score: c.score, name: c.name, type: c.type, summary: c.summary,
    })),
    fanInRanking,
    fanOutRanking,
    bfsTraversal: { startNode, order, depthMap, byDepth },
    nonCodeFiles,
    clusters: topClusters,
    layers: { count: layers.length, list: layers },
    nodeSummaryIndex,
    totalNodes: nodes.length,
    totalEdges: edges.length,
  };

  fs.writeFileSync(outPath, JSON.stringify(result, null, 2));
  process.exit(0);
}

try {
  main();
} catch (err) {
  console.error(err && err.stack ? err.stack : String(err));
  process.exit(1);
}
