import { readFile, readdir } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { load } from 'js-yaml';

const FIXTURE_ROOT = fileURLToPath(new URL('./packs-fixtures/', import.meta.url));

type JsonRecord = Record<string, unknown>;
type KnownString = { status: 'present'; value: string } | { status: 'unknown'; value: null };
type CompatibilityShape = 'object' | 'array' | 'scalar' | 'null' | 'empty' | 'unknown';
type CompatibilityFormat = 'yaml' | 'json' | 'json-in-yml' | 'unreadable';

export type PackCompatibilityFile = {
  file: string;
  format: CompatibilityFormat;
  shape: CompatibilityShape;
  keys: string[] | null;
  interpretation: 'keys listed as found; no schema assumed';
};

export type PackLossItem = {
  item: string;
  status: string;
};

export type PackLossCategory = {
  categoryId: string;
  description: string | null;
  items: PackLossItem[];
};

export type PackDiscoveryEntry = {
  root: string;
  dependencyName: KnownString;
  manifestName: KnownString;
  version: KnownString;
  releaseTag: { status: 'present' | 'missing/unknown'; value: string | null };
  agents: {
    primary: KnownString;
    siblings: { status: 'supplied' | 'unknown'; names: string[] };
    files: string[];
  };
  skills: Array<{ directory: string; name: KnownString }>;
  prompts: string[];
  instructions: Array<{ file: string; role: 'contract' | 'non-contract' | 'unknown' }>;
  permissionIntent: 'present' | 'absent';
  compatibility: PackCompatibilityFile[];
  hooksExamplesTests: string[];
  losses: PackLossCategory[];
};

export type PackDiscoveryReport = {
  rootManifest: string;
  discoveredPackRoots: string[];
  excludedDecoys: string[];
  packs: PackDiscoveryEntry[];
  absentCatalogPack: {
    status: 'present' | 'absent/unknown' | 'unknown';
    present: boolean | null;
    shape: string;
    note: string | null;
  };
  lossCategories: Array<{ id: string; description: string }>;
  relatedDefectsReportedSeparately: string[];
  unknowns: string[];
};

function isRecord(value: unknown): value is JsonRecord {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function stringValue(value: unknown): KnownString {
  return typeof value === 'string' && value.trim()
    ? { status: 'present', value: value.trim() }
    : { status: 'unknown', value: null };
}

function safeRelativePath(root: string, candidate: string): string | null {
  const relative = path.relative(root, candidate);
  if (!relative || relative === '..' || relative.startsWith(`..${path.sep}`) || path.isAbsolute(relative)) {
    return null;
  }
  return relative.split(path.sep).join('/');
}

async function readJsonFile(filePath: string): Promise<unknown> {
  return JSON.parse(await readFile(filePath, 'utf8')) as unknown;
}

async function readYamlFile(filePath: string): Promise<unknown> {
  return load(await readFile(filePath, 'utf8'));
}

async function directFiles(directory: string, extensions?: Set<string>): Promise<string[]> {
  try {
    const entries = await readdir(directory, { withFileTypes: true });
    return entries
      .filter((entry) => entry.isFile())
      .map((entry) => entry.name)
      .filter((name) => !extensions || extensions.has(path.extname(name).toLowerCase()))
      .sort();
  } catch {
    return [];
  }
}

async function markdownFiles(directory: string): Promise<string[]> {
  return directFiles(directory, new Set(['.md']));
}

async function filesBelow(directory: string, packRoot: string): Promise<string[]> {
  const found: string[] = [];
  async function visit(current: string): Promise<void> {
    let entries;
    try {
      entries = await readdir(current, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries.sort((left, right) => left.name.localeCompare(right.name))) {
      const fullPath = path.join(current, entry.name);
      if (entry.isDirectory()) {
        await visit(fullPath);
      } else if (entry.isFile()) {
        const relative = safeRelativePath(packRoot, fullPath);
        if (relative) found.push(relative);
      }
    }
  }
  await visit(directory);
  return found.sort();
}

function yamlFrontmatter(markdown: string): unknown {
  const match = markdown.match(/^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/);
  return match ? load(match[1]) : null;
}

function compatibilityFormat(fileName: string, source: string): CompatibilityFormat {
  const trimmed = source.trim();
  const isJsonContainer = (trimmed.startsWith('{') || trimmed.startsWith('['));
  if (isJsonContainer) {
    try {
      JSON.parse(trimmed);
      return path.extname(fileName).toLowerCase() === '.yml'
        || path.extname(fileName).toLowerCase() === '.yaml'
        ? 'json-in-yml'
        : 'json';
    } catch {
      // The YAML parser below will report valid YAML or mark the file unreadable.
    }
  }
  return 'yaml';
}

function shapeOf(value: unknown): CompatibilityShape {
  if (value === undefined) return 'empty';
  if (value === null) return 'null';
  if (Array.isArray(value)) return 'array';
  if (isRecord(value)) return 'object';
  return 'scalar';
}

async function readCompatibility(packRoot: string): Promise<PackCompatibilityFile[]> {
  const directory = path.join(packRoot, 'compatibility');
  const names = await directFiles(directory, new Set(['.yml', '.yaml', '.json']));
  const result: PackCompatibilityFile[] = [];
  for (const name of names) {
    const filePath = path.join(directory, name);
    const relative = safeRelativePath(packRoot, filePath);
    if (!relative) continue;
    try {
      const source = await readFile(filePath, 'utf8');
      const parsed = load(source);
      result.push({
        file: relative,
        format: compatibilityFormat(name, source),
        shape: shapeOf(parsed),
        keys: isRecord(parsed) ? Object.keys(parsed) : [],
        interpretation: 'keys listed as found; no schema assumed',
      });
    } catch {
      result.push({
        file: relative,
        format: 'unreadable',
        shape: 'unknown',
        keys: null,
        interpretation: 'keys listed as found; no schema assumed',
      });
    }
  }
  return result;
}

function categoryDescription(categories: Array<{ id: string; description: string }>, id: string): string | null {
  return categories.find((category) => category.id === id)?.description ?? null;
}

function lossCategory(
  categories: Array<{ id: string; description: string }>,
  categoryId: string,
  items: PackLossItem[],
): PackLossCategory {
  return { categoryId, description: categoryDescription(categories, categoryId), items };
}

function stringArray(value: unknown): string[] {
  return Array.isArray(value) ? value.filter((item): item is string => typeof item === 'string') : [];
}

async function packEntry(
  fixtureRoot: string,
  catalogRoot: string,
  dependency: JsonRecord,
  supplied: JsonRecord,
  categories: Array<{ id: string; description: string }>,
): Promise<PackDiscoveryEntry | null> {
  const dependencyName = stringValue(dependency.name);
  const dependencyPath = typeof dependency.path === 'string' ? dependency.path : null;
  if (!dependencyPath || path.isAbsolute(dependencyPath)) return null;

  const packRoot = path.resolve(catalogRoot, dependencyPath);
  const relativeCatalogPath = safeRelativePath(catalogRoot, packRoot);
  if (!relativeCatalogPath || relativeCatalogPath.includes('/')) return null;
  const relativeRoot = safeRelativePath(fixtureRoot, packRoot);
  if (!relativeRoot) return null;

  let manifest: JsonRecord = {};
  try {
    const parsed = await readYamlFile(path.join(packRoot, 'apm.yml'));
    if (isRecord(parsed)) manifest = parsed;
  } catch {
    // Keep absent or unreadable manifest fields explicitly unknown.
  }
  const manifestName = stringValue(manifest.name);
  const version = stringValue(manifest.version);
  const declarationKey = manifestName.value ?? dependencyName.value;

  const primaryDeclarations = isRecord(supplied.primaryAndSiblingDeclarations)
    ? supplied.primaryAndSiblingDeclarations
    : {};
  const declaration = declarationKey ? primaryDeclarations[declarationKey] : undefined;
  const declarationRecord = isRecord(declaration) ? declaration : null;
  const primary = declarationRecord && typeof declarationRecord.primary === 'string'
    ? { status: 'present' as const, value: declarationRecord.primary }
    : { status: 'unknown' as const, value: null };
  const siblingsWereSupplied = declarationRecord && Array.isArray(declarationRecord.siblings);
  const siblings = {
    status: siblingsWereSupplied ? 'supplied' as const : 'unknown' as const,
    names: siblingsWereSupplied ? stringArray(declarationRecord.siblings) : [],
  };

  const agentsDirectory = path.join(packRoot, '.apm', 'agents');
  const agentNames = await directFiles(agentsDirectory, new Set(['.md']));
  const agentFiles = agentNames
    .filter((name) => name.endsWith('.agent.md'))
    .map((name) => `.apm/agents/${name}`);

  const skillsDirectory = path.join(packRoot, '.apm', 'skills');
  let skillDirectories: string[] = [];
  try {
    skillDirectories = (await readdir(skillsDirectory, { withFileTypes: true }))
      .filter((entry) => entry.isDirectory())
      .map((entry) => entry.name)
      .sort();
  } catch {
    skillDirectories = [];
  }
  const skills: PackDiscoveryEntry['skills'] = [];
  for (const directory of skillDirectories) {
    const skillFile = path.join(skillsDirectory, directory, 'SKILL.md');
    try {
      const frontmatter = yamlFrontmatter(await readFile(skillFile, 'utf8'));
      skills.push({
        directory,
        name: stringValue(isRecord(frontmatter) ? frontmatter.name : undefined),
      });
    } catch {
      skills.push({ directory, name: { status: 'unknown', value: null } });
    }
  }

  const promptNames = await markdownFiles(path.join(packRoot, '.apm', 'prompts'));
  const prompts = promptNames.map((name) => `.apm/prompts/${name}`);
  const instructionNames = await markdownFiles(path.join(packRoot, '.apm', 'instructions'));
  const contractDeclarations = isRecord(supplied.contractInstructions)
    ? supplied.contractInstructions
    : {};
  const contractValue = declarationKey ? contractDeclarations[declarationKey] : undefined;
  const contractKnown = contractValue === null || typeof contractValue === 'string';
  const contractName = typeof contractValue === 'string' ? contractValue : null;
  const instructions = instructionNames.map((name) => {
    const instruction = name.replace(/\.md$/i, '');
    return {
      file: `.apm/instructions/${name}`,
      role: !contractKnown
        ? 'unknown' as const
        : instruction === contractName
          ? 'contract' as const
          : 'non-contract' as const,
    };
  });

  const compatibility = await readCompatibility(packRoot);
  const permissionIntent = compatibility.some((file) => path.basename(file.file) === 'tool-permissions.yml')
    ? 'present' as const
    : 'absent' as const;
  const hooksExamplesTests = (
    await Promise.all(['hooks', 'examples', 'tests'].map((folder) =>
      filesBelow(path.join(packRoot, folder), packRoot)))
  ).flat().sort();

  const releaseTags = isRecord(supplied.releaseTags) ? supplied.releaseTags : {};
  const releaseTagValue = declarationKey ? releaseTags[declarationKey] : undefined;
  const releaseTag = typeof releaseTagValue === 'string'
    ? { status: 'present' as const, value: releaseTagValue }
    : { status: 'missing/unknown' as const, value: null };

  const losses = [
    lossCategory(categories, 'prompts', prompts.map((item) => ({
      item,
      status: 'supplied audit reports this prompt dropped',
    }))),
    lossCategory(categories, 'non-contract-instructions', instructions.map((instruction) => ({
      item: instruction.file,
      status: instruction.role === 'contract'
        ? 'supplied declaration marks contract instruction; audit says it is carried'
        : instruction.role === 'non-contract'
          ? 'supplied audit reports this non-contract instruction dropped'
          : 'contract role is unknown; no loss inferred',
    }))),
    lossCategory(categories, 'sibling-agent-bodies-and-permissions', [
      ...siblings.names.map((name) => ({
        item: `sibling agent ${name}`,
        status: 'supplied audit reports sibling body and permissions lost',
      })),
      ...(siblings.names.length === 0
        ? [{ item: 'sibling agents', status: siblings.status === 'unknown'
          ? 'sibling declaration is unknown'
          : 'none supplied; no sibling loss assigned' }]
        : []),
    ]),
    lossCategory(categories, 'permission-model', [{
      item: permissionIntent === 'present'
        ? 'compatibility/tool-permissions.yml'
        : 'tool-permissions.yml',
      status: permissionIntent === 'present'
        ? 'permission intent is present; supplied audit says it is not enforced'
        : 'permission intent is absent; enforcement is not claimed',
    }]),
    lossCategory(categories, 'hooks-examples-tests', hooksExamplesTests.map((item) => ({
      item,
      status: 'supplied audit reports this item dropped',
    }))),
    lossCategory(categories, 'pack-version', [{
      item: 'apm.yml#version',
      status: version.status === 'present'
        ? `supplied audit reports manifest version ${version.value} dropped`
        : 'manifest version is unknown; no version loss inferred',
    }]),
  ];

  return {
    root: relativeRoot,
    dependencyName,
    manifestName,
    version,
    releaseTag,
    agents: {
      primary,
      siblings,
      files: agentFiles,
    },
    skills,
    prompts,
    instructions,
    permissionIntent,
    compatibility,
    hooksExamplesTests,
    losses,
  };
}

export async function readPackDiscoveryReport(): Promise<PackDiscoveryReport> {
  const absoluteFixtureRoot = path.resolve(FIXTURE_ROOT);
  const catalogRoot = path.join(absoluteFixtureRoot, 'catalog');
  const rootManifestRelative = 'catalog/apm.yml';
  const suppliedPath = path.join(absoluteFixtureRoot, 'supplied-data.json');
  const catalogNotePath = path.join(absoluteFixtureRoot, 'catalog-note.json');

  let supplied: JsonRecord = {};
  let rootManifest: JsonRecord = {};
  let catalogNote: JsonRecord = {};
  try {
    const value = await readJsonFile(suppliedPath);
    if (isRecord(value)) supplied = value;
  } catch {
    // Missing supplied declarations remain unknown.
  }
  try {
    const value = await readYamlFile(path.join(absoluteFixtureRoot, rootManifestRelative));
    if (isRecord(value)) rootManifest = value;
  } catch {
    // A missing or unreadable root manifest produces no guessed pack roots.
  }
  try {
    const value = await readJsonFile(catalogNotePath);
    if (isRecord(value)) catalogNote = value;
  } catch {
    // The absent catalog entry remains unknown.
  }

  const categoriesObject = isRecord(supplied.lossCategoriesFromAudit)
    ? supplied.lossCategoriesFromAudit
    : {};
  const categories = Array.isArray(categoriesObject.categories)
    ? categoriesObject.categories
      .filter(isRecord)
      .filter((category): category is JsonRecord & { id: string; description: string } =>
        typeof category.id === 'string' && typeof category.description === 'string')
    : [];
  const dependencies = Array.isArray(rootManifest.dependencies)
    ? rootManifest.dependencies.filter(isRecord)
    : [];
  const packs: PackDiscoveryEntry[] = [];
  for (const dependency of dependencies) {
    const entry = await packEntry(
      absoluteFixtureRoot,
      catalogRoot,
      dependency,
      supplied,
      categories,
    );
    if (entry) packs.push(entry);
  }

  const suppliedRule = isRecord(supplied.packRootRule) ? supplied.packRootRule : {};
  const excludedDecoys = stringArray(suppliedRule.excludedDecoys);
  const absentPackObject = isRecord(catalogNote.absentPack) ? catalogNote.absentPack : {};
  const absentPackPresent = typeof absentPackObject.present === 'boolean'
    ? absentPackObject.present
    : null;
  const absentPackShape = typeof absentPackObject.shape === 'string'
    ? absentPackObject.shape
    : 'unknown';
  const absentPackNote = typeof catalogNote.note === 'string' ? catalogNote.note : null;
  const relatedDefectsReportedSeparately = stringArray(supplied.lossCategoriesFromAudit
    && isRecord(supplied.lossCategoriesFromAudit)
    ? supplied.lossCategoriesFromAudit.relatedDefectsReportedSeparately
    : undefined);

  return {
    rootManifest: rootManifestRelative,
    discoveredPackRoots: packs.map((pack) => pack.root),
    excludedDecoys,
    packs,
    absentCatalogPack: {
      status: absentPackPresent === false
        ? 'absent/unknown'
        : absentPackPresent === true
          ? 'present'
          : 'unknown',
      present: absentPackPresent,
      shape: absentPackShape,
      note: absentPackNote,
    },
    lossCategories: categories.map(({ id, description }) => ({ id, description })),
    relatedDefectsReportedSeparately,
    unknowns: stringArray(supplied.unknowns),
  };
}

function listOrUnknown(values: string[]): string {
  return values.length ? values.join(', ') : 'none listed';
}

export function formatPackDiscoveryReport(report: PackDiscoveryReport): string {
  const lines = [
    `Pack roots discovered from ${report.rootManifest}: ${report.packs.length}.`,
    `Excluded decoys from supplied data: ${listOrUnknown(report.excludedDecoys)}.`,
  ];
  for (const pack of report.packs) {
    lines.push(
      `\nPack ${pack.manifestName.status === 'present' ? pack.manifestName.value : 'unknown'} (${pack.root})`,
      `  Agents: primary ${pack.agents.primary.status === 'present' ? pack.agents.primary.value : 'unknown'}; siblings ${pack.agents.siblings.status === 'supplied' ? listOrUnknown(pack.agents.siblings.names) : 'unknown'}.`,
      `  Agent files: ${listOrUnknown(pack.agents.files)}.`,
      `  Skills: ${listOrUnknown(pack.skills.map((skill) => skill.name.status === 'present' ? skill.name.value : 'unknown'))}.`,
      `  Prompts: ${listOrUnknown(pack.prompts)}.`,
      `  Instructions: ${listOrUnknown(pack.instructions.map((item) => `${item.file} (${item.role})`))}.`,
      `  Permission intent: ${pack.permissionIntent}; no enforcement claim.`,
      `  Version: ${pack.version.status === 'present' ? pack.version.value : 'unknown'}; supplied release tag: ${pack.releaseTag.status === 'present' ? pack.releaseTag.value : 'missing/unknown'}.`,
    );
    for (const file of pack.compatibility) {
      const keys = file.keys === null ? 'unknown' : listOrUnknown(file.keys);
      lines.push(
        `  Compatibility ${file.file}: ${file.format}, ${file.shape}, keys ${keys}; no schema assumed.`,
      );
    }
    lines.push(
      `  Hooks/examples/tests: ${listOrUnknown(pack.hooksExamplesTests)}.`,
      '  Supplied audit loss report:',
    );
    for (const loss of pack.losses) {
      const items = loss.items.map((item) => `${item.item}: ${item.status}`);
      lines.push(
        `    ${loss.categoryId}: ${listOrUnknown(items)} — ${loss.description ?? 'description unknown'}`,
      );
    }
  }
  lines.push(
    `\nAdditional catalog pack: ${report.absentCatalogPack.status}; shape unknown${report.absentCatalogPack.note ? `. ${report.absentCatalogPack.note}` : '.'}`,
    `Unknowns supplied with the fixtures: ${listOrUnknown(report.unknowns)}.`,
    `Related defects supplied separately: ${listOrUnknown(report.relatedDefectsReportedSeparately)}.`,
    'Audit findings above are supplied inputs, not measurements of converter, APM, permission enforcement, or distribution behavior.',
  );
  return lines.join('\n');
}
