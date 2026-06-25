#!/usr/bin/env node
'use strict';
const fs = require('fs');
const ROOT = '/Users/nicolas.rodsevich/src/mason';
const buckets = JSON.parse(fs.readFileSync(ROOT + '/.understand-anything/tmp/ua-buckets.json', 'utf8'));

const META = {
  masonex: {
    id: 'layer:masonex-engine',
    name: 'Motor de bricks (masonex)',
    description: 'Núcleo del proyecto: código de lib/src del paquete masonex que implementa el motor de bricks, la generación de archivos, los bundles, la protección de datos binarios y el CLI (bin), incluyendo scripts de tooling propios del paquete.',
  },
  mustachex: {
    id: 'layer:mustachex-renderer',
    name: 'Motor de renderizado (mustachex)',
    description: 'Paquete mustachex: parser, scanner, renderer y filtros de la sintaxis mustache extendida que masonex utiliza para resolver las plantillas de los bricks.',
  },
  mcp: {
    id: 'layer:mcp-server',
    name: 'Servidor MCP (mcp_masonex)',
    description: 'Paquete mcp_masonex: servidor Model Context Protocol que expone las capacidades de masonex (listar, agregar y generar bricks) como herramientas consumibles por asistentes de IA.',
  },
  support: {
    id: 'layer:support-libs',
    name: 'Cliente de API y Logging',
    description: 'Bibliotecas de soporte transversales: mason_api (cliente HTTP del registro de bricks brickhub) y mason_logger (utilidades de logging y presentación en terminal usadas por el CLI).',
  },
  vscode: {
    id: 'layer:vscode-extension',
    name: 'Extensión VS Code',
    description: 'Extensión de VS Code escrita en TypeScript: comandos, vistas y wrappers (barrel mason/) que integran masonex dentro del editor invocando el CLI.',
  },
  bricks: {
    id: 'layer:bricks-templates',
    name: 'Plantillas de ejemplo (bricks)',
    description: 'Bricks de ejemplo del repositorio (__brick__/, brick.yaml y hooks/) junto con la app de ejemplo (apps/example) que demuestran el uso de masonex.',
  },
  test: {
    id: 'layer:tests-fixtures',
    name: 'Pruebas y fixtures',
    description: 'Suites de pruebas (unitarias, CLI y e2e) y fixtures de todos los paquetes, incluyendo las salidas esperadas y los datos de entrada usados para verificar el comportamiento del motor.',
  },
  documentation: {
    id: 'layer:documentation',
    name: 'Documentación',
    description: 'Documentación del proyecto: READMEs, CHANGELOGs, guías de autoría de bricks, documentación de IA y demás archivos Markdown que describen el uso y la arquitectura del monorepo.',
  },
  'ci-cd': {
    id: 'layer:ci-cd',
    name: 'CI/CD',
    description: 'Pipelines de GitHub Actions y sus pasos (build, setup, pana, e2e) que compilan, analizan y prueban cada paquete del monorepo.',
  },
  'infra-config': {
    id: 'layer:infra-config',
    name: 'Infraestructura y configuración',
    description: 'Configuración del monorepo y de cada paquete (pubspec, melos, analysis_options, build.yaml, cspell), scripts de tooling del repositorio y metadatos de soporte que orquestan y configuran el workspace.',
  },
};

// Desired display order (top surfaces -> core -> support -> templates -> cross-cutting)
const ORDER = [
  'masonex', 'mustachex', 'mcp', 'support', 'vscode',
  'bricks', 'test', 'documentation', 'ci-cd', 'infra-config',
];

const layers = [];
for (const key of ORDER) {
  const ids = buckets[key];
  if (!ids || ids.length === 0) continue;
  const m = META[key];
  layers.push({ id: m.id, name: m.name, description: m.description, nodeIds: ids });
}

// sanity
const total = layers.reduce((s, l) => s + l.nodeIds.length, 0);
const seen = new Set();
for (const l of layers) for (const id of l.nodeIds) seen.add(id);
console.log('layers:', layers.length, 'total nodeIds:', total, 'unique:', seen.size);

fs.writeFileSync(ROOT + '/.understand-anything/intermediate/layers.json', JSON.stringify(layers, null, 2));
console.log('written to layers.json');
