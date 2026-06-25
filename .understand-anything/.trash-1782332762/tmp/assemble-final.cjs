#!/usr/bin/env node
const fs = require('fs');
const path = require('path');
const ROOT = '/Users/nicolas.rodsevich/src/mason/.understand-anything';
const INTER = path.join(ROOT, 'intermediate');

const assembled = JSON.parse(fs.readFileSync(path.join(INTER, 'assembled-graph.json'), 'utf8'));
let layers = JSON.parse(fs.readFileSync(path.join(INTER, 'layers.json'), 'utf8'));
let tour = JSON.parse(fs.readFileSync(path.join(INTER, 'tour.json'), 'utf8'));

const nodes = assembled.nodes || [];
const edges = assembled.edges || [];
const nodeIds = new Set(nodes.map(n => n.id));

// --- Normalize layers ---
if (layers && !Array.isArray(layers) && Array.isArray(layers.layers)) layers = layers.layers;
const knownPrefixes = ['file:', 'function:', 'class:', 'module:', 'concept:', 'config:', 'document:', 'service:', 'pipeline:', 'table:', 'schema:', 'resource:', 'endpoint:', 'step:'];
const hasPrefix = id => knownPrefixes.some(p => id.startsWith(p));
const kebab = s => String(s).toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');

let droppedLayerRefs = 0;
layers = layers.map(l => {
  let ids = l.nodeIds || l.nodes || [];
  ids = ids.map(x => (x && typeof x === 'object' && x.id) ? x.id : x);
  ids = ids.map(x => hasPrefix(x) ? x : `file:${x}`);
  const before = ids.length;
  ids = ids.filter(x => nodeIds.has(x));
  droppedLayerRefs += before - ids.length;
  return {
    id: l.id || `layer:${kebab(l.name)}`,
    name: l.name,
    description: l.description || '',
    nodeIds: ids,
  };
});

// --- Normalize tour ---
if (tour && !Array.isArray(tour) && Array.isArray(tour.steps)) tour = tour.steps;
if (tour && !Array.isArray(tour) && Array.isArray(tour.tour)) tour = tour.tour;
let droppedTourRefs = 0;
tour = tour.map(s => {
  let ids = s.nodeIds || s.nodesToInspect || [];
  ids = ids.map(x => (x && typeof x === 'object' && x.id) ? x.id : x);
  ids = ids.map(x => hasPrefix(x) ? x : `file:${x}`);
  const before = ids.length;
  ids = ids.filter(x => nodeIds.has(x));
  droppedTourRefs += before - ids.length;
  const step = {
    order: s.order,
    title: s.title,
    description: s.description || s.whyItMatters || '',
    nodeIds: ids,
  };
  if (s.languageLesson) step.languageLesson = s.languageLesson;
  return step;
}).sort((a, b) => a.order - b.order);

const graph = {
  version: '1.0.0',
  project: {
    name: 'masonex',
    languages: ['dart', 'javascript', 'json', 'markdown', 'python', 'shell', 'typescript', 'yaml'],
    frameworks: ['Mustache', 'Melos', 'Mocha', 'Webpack', 'GitHub Actions'],
    description: 'masonex es una colección de paquetes Dart (monorepo gestionado con Melos) que permite crear y consumir plantillas reutilizables llamadas bricks. Es un fork de mason que añade protección de datos binarios, sintaxis extendida de plantillas (pipes, notación de punto y etiquetas de cierre alternativas) y un motor de renderizado avanzado basado en mustachex con soporte mejorado de Lambdas y Partials. Incluye además un servidor MCP (mcp_masonex) que expone masonex como herramientas para agentes de IA.',
    analyzedAt: process.env.UA_NOW,
    gitCommitHash: process.env.UA_COMMIT,
  },
  nodes,
  edges,
  layers,
  tour,
};

fs.writeFileSync(path.join(INTER, 'assembled-graph.json'), JSON.stringify(graph, null, 2));
console.log('Dropped layer refs:', droppedLayerRefs, '| Dropped tour refs:', droppedTourRefs);
console.log('Layers:', layers.length, '| Tour steps:', tour.length);
console.log('Nodes:', nodes.length, '| Edges:', edges.length);
