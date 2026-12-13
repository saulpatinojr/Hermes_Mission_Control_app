import { lstat, readFile, readdir } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { load } from 'js-yaml';

const FIXTURE_ROOT = fileURLToPath(new URL('./packs-fixtures/', import.meta.url));

type JsonRecord = Record<string, unknown>;
type KnownString = { status: 'present'; value: string } | { status: 'unknown'; value: null };
type DocumentStatus = 'ok' | 'missing' | 'unreadable' | 'invalid' | 'empty';
type CompatibilityShape =
  | 'object' | 'array' | 'scalar' | 'null' | 'empty' | 'date' | 'binary' | 'unknown';
type CompatibilityFormat =
  | 'yaml' | 'json' | 'json-in-yml' | 'invalid' | 'unreadable';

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
  catalogStatus: DocumentStatus;
  suppliedDataStatus: DocumentStatus;
  catalogNoteStatus: DocumentStatus;
  discoveredPackRoots: string[];
  dependencyIssues: Array<{ index: number; root: string | null; reason: string }>;
  rootIssues: Array<{
    index: number;
    root: string;
    status: 'missing' | 'not-a-directory' | 'unreadable';
  }>;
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
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function stringValue(value: unknown): KnownString {
  return typeof value === 'string' && value.trim()
    ? { status: 'present', value: value.trim() }
    : { status: 'unknown', value: null };
}

function readErrorStatus(error: unknown): 'missing' | 'unreadable' {
  return typeof error === 'object'
    && error !== null
    && 'code' in error
    && (error as NodeJS.ErrnoException).code === 'ENOENT'
    ? 'missing'
    : 'unreadable';
}

async function readText(filePath: string): Promise<
  { status: 'ok'; source: string } | { status: 'missing' | 'unreadable'; source: null }
> {
  try {
    return { status: 'ok', source: await readFile(filePath, 'utf8') };
  } catch (error) {
    return { status: readErrorStatus(error), source: null };
  }
}

async function readJsonObject(
  filePath: string,
  requiredKeys: string[],
): Promise<{ status: DocumentStatus; value: JsonRecord | null }> {
  const input = await readText(filePath);
  if (input.status !== 'ok') return { status: input.status, value: null };
  if (!input.source.trim()) return { status: 'empty', value: null };
  let parsed: unknown;
  try {
    parsed = JSON.parse(input.source) as unknown;
  } catch {
    return { status: 'invalid', value: null };
  }
  if (!isRecord(parsed)) return { status: 'invalid', value: null };
  if (Object.keys(parsed).length === 0) return { status: 'empty', value: parsed };
  if (requiredKeys.some((key) => !Object.hasOwn(parsed, key))) {
    return { status: 'invalid', value: parsed };
  }
  return { status: 'ok', value: parsed };
}

function isStringList(value: unknown): boolean {
  return Array.isArray(value)
    && value.every((item) => typeof item === 'string' && Boolean(item.trim()));
}

function hasSuppliedDataShape(value: JsonRecord | null): boolean {
  if (!value) return false;
  const packRootRule = value.packRootRule;
  const primaryDeclarations = value.primaryAndSiblingDeclarations;
  const contracts = value.contractInstructions;
  const releaseTags = value.releaseTags;
  const audit = value.lossCategoriesFromAudit;
  if (
    !isRecord(packRootRule)
    || !isStringList(packRootRule.excludedDecoys)
    || !isRecord(primaryDeclarations)
    || !isRecord(contracts)
    || !isRecord(releaseTags)
    || !isRecord(audit)
    || !Array.isArray(audit.categories)
    || !isStringList(audit.relatedDefectsReportedSeparately)
    || !isStringList(value.unknowns)
  ) {
    return false;
  }
  return audit.categories.every((category) =>
    isRecord(category)
    && stringValue(category.id).status === 'present'
    && stringValue(category.description).status === 'present');
}

function hasCatalogNoteShape(value: JsonRecord | null): boolean {
  return Boolean(
    value
    && typeof value.note === 'string'
    && isRecord(value.absentPack),
  );
}

async function readCatalog(
  filePath: string,
): Promise<{ status: DocumentStatus; value: JsonRecord | null }> {
  const input = await readText(filePath);
  if (input.status !== 'ok') return { status: input.status, value: null };
  if (!input.source.trim()) return { status: 'empty', value: null };
  let parsed: unknown;
  try {
    parsed = load(input.source);
  } catch {
    return { status: 'invalid', value: null };
  }
  if (!isRecord(parsed)) return { status: 'invalid', value: null };
  if (!Array.isArray(parsed.dependencies)) return { status: 'invalid', value: parsed };
  return parsed.dependencies.length === 0
    ? { status: 'empty', value: parsed }
    : { status: 'ok', value: parsed };
}

function safeRelativePath(root: string, candidate: string): string | null {
  const relative = path.relative(root, candidate);
  if (!relative || relative === '..' || relative.startsWith(`..${path.sep}`) || path.isAbsolute(relative)) {
    return null;
  }
  return relative.split(path.sep).join('/');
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
  const extension = path.extname(fileName).toLowerCase();
  if (extension === '.json') return 'json';
  const trimmed = source.trim();
  if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return 'yaml';
  try {
    JSON.parse(trimmed);
    return 'json-in-yml';
  } catch {
    return 'yaml';
  }
}

function shapeOf(value: unknown): CompatibilityShape {
  if (value === undefined) return 'empty';
  if (value === null) return 'null';
  if (value instanceof Date) return 'date';
  if (value instanceof Uint8Array) return 'binary';
  if (Array.isArray(value)) return 'array';
  if (isRecord(value)) return 'object';
  if (typeof value === 'string' || typeof value === 'number' || typeof value === 'boolean') {
    return 'scalar';
  }
  return 'unknown';
}

async function readCompatibility(packRoot: string): Promise<PackCompatibilityFile[]> {
  const directory = path.join(packRoot, 'compatibility');
  const names = await directFiles(directory, new Set(['.yml', '.yaml', '.json']));
  const result: PackCompatibilityFile[] = [];
  for (const name of names) {
    const filePath = path.join(directory, name);
    const relative = safeRelativePath(packRoot, filePath);
    if (!relative) continue;
    const input = await readText(filePath);
    if (input.status !== 'ok') {
      result.push({
        file: relative,
        format: 'unreadable',
        shape: 'unknown',
        keys: null,
        interpretation: 'keys listed as found; no schema assumed',
      });
      continue;
    }
    const source = input.source;
    const extension = path.extname(name).toLowerCase();
    let parsed: unknown;
    let format: CompatibilityFormat;
    try {
      if (extension === '.json') {
        parsed = JSON.parse(source) as unknown;
        format = 'json';
      } else {
        parsed = load(source);
        format = compatibilityFormat(name, source);
      }
      result.push({
        file: relative,
        format,
        shape: shapeOf(parsed),
        keys: isRecord(parsed) ? Object.keys(parsed) : [],
        interpretation: 'keys listed as found; no schema assumed',
      });
    } catch {
      result.push({
        file: relative,
        format: 'invalid',
        shape: 'unknown',
        keys: null,
        interpretation: 'keys listed as found; no schema assumed',
      });
    }
  }
  return result;
}

function lossCategory(
  categories: Array<{ id: string; description: string }>,
  categoryId: string,
  items: PackLossItem[],
  suppliedDataStatus: DocumentStatus,
): PackLossCategory {
  const category = categories.find((item) => item.id === categoryId);
  const grounded = suppliedDataStatus === 'ok' && category !== undefined;
  const unknownStatus = suppliedDataStatus !== 'ok'
    ? `unknown; supplied data status is ${suppliedDataStatus}`
    : 'unknown; category not supplied';
  return {
    categoryId,
    description: category?.description ?? null,
    items: items.map((item) => ({
      ...item,
      status: grounded ? item.status : unknownStatus,
    })),
  };
}

function stringArray(value: unknown): string[] {
  return Array.isArray(value)
    ? value
      .filter((item): item is string => typeof item === 'string' && Boolean(item.trim()))
      .map((item) => item.trim())
    : [];
}

async function packEntry(
  packRoot: string,
  relativeRoot: string,
  dependencyName: KnownString,
  supplied: JsonRecord,
  categories: Array<{ id: string; description: string }>,
  suppliedDataStatus: DocumentStatus,
): Promise<PackDiscoveryEntry> {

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

  const primaryDeclarations = suppliedDataStatus === 'ok'
    && isRecord(supplied.primaryAndSiblingDeclarations)
    ? supplied.primaryAndSiblingDeclarations
    : {};
  const declaration = declarationKey ? primaryDeclarations[declarationKey] : undefined;
  const declarationRecord = isRecord(declaration) ? declaration : null;
  const primary = stringValue(declarationRecord?.primary);
  const siblingValues = declarationRecord?.siblings;
  const siblingsWereSupplied = Array.isArray(siblingValues)
    && siblingValues.every((value) =>
      typeof value === 'string' && Boolean(value.trim()));
  const siblings = {
    status: siblingsWereSupplied ? 'supplied' as const : 'unknown' as const,
    names: siblingsWereSupplied ? stringArray(siblingValues) : [],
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
  const contractDeclarations = suppliedDataStatus === 'ok'
    && isRecord(supplied.contractInstructions)
    ? supplied.contractInstructions
    : {};
  const contractValue = declarationKey ? contractDeclarations[declarationKey] : undefined;
  const contractKnown = Boolean(declarationKey)
    && Object.hasOwn(contractDeclarations, declarationKey!)
    && (contractValue === null || stringValue(contractValue).status === 'present');
  const contractName = stringValue(contractValue);
  const instructions = instructionNames.map((name) => {
    const instruction = name.replace(/\.md$/i, '');
    return {
      file: `.apm/instructions/${name}`,
      role: !contractKnown
        ? 'unknown' as const
        : contractValue === null
          ? 'non-contract' as const
          : instruction === contractName.value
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

  const releaseTags = suppliedDataStatus === 'ok' && isRecord(supplied.releaseTags)
    ? supplied.releaseTags
    : {};
  const releaseTagValue = declarationKey ? stringValue(releaseTags[declarationKey]) : null;
  const releaseTag = releaseTagValue?.status === 'present'
    ? { status: 'present' as const, value: releaseTagValue.value }
    : { status: 'missing/unknown' as const, value: null };

  const losses = [
    lossCategory(categories, 'prompts', prompts.map((item) => ({
      item,
      status: 'supplied audit reports this prompt dropped',
    })), suppliedDataStatus),
    lossCategory(categories, 'non-contract-instructions', instructions.map((instruction) => ({
      item: instruction.file,
      status: instruction.role === 'contract'
        ? 'supplied declaration marks contract instruction; audit says it is carried'
        : instruction.role === 'non-contract'
          ? 'supplied audit reports this non-contract instruction dropped'
          : 'contract role is unknown; no loss inferred',
    })), suppliedDataStatus),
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
    ], suppliedDataStatus),
    lossCategory(categories, 'permission-model', [{
      item: permissionIntent === 'present'
        ? 'compatibility/tool-permissions.yml'
        : 'tool-permissions.yml',
      status: permissionIntent === 'present'
        ? 'permission intent is present; supplied audit says it is not enforced'
        : 'permission intent is absent; enforcement is not claimed',
    }], suppliedDataStatus),
    lossCategory(categories, 'hooks-examples-tests', hooksExamplesTests.map((item) => ({
      item,
      status: 'supplied audit reports this item dropped',
    })), suppliedDataStatus),
    lossCategory(categories, 'pack-version', [{
      item: 'apm.yml#version',
      status: version.status === 'present'
        ? `supplied audit reports manifest version ${version.value} dropped`
        : 'manifest version is unknown; no version loss inferred',
    }], suppliedDataStatus),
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
  return readPackDiscoveryReportFromFixtureRoot(FIXTURE_ROOT);
}

/** @internal Test seam used with temporary copies of the supplied synthetic fixtures. */
export async function readPackDiscoveryReportFromFixtureRoot(
  fixtureRoot: string,
): Promise<PackDiscoveryReport> {
  const absoluteFixtureRoot = path.resolve(fixtureRoot);
  const catalogRoot = path.join(absoluteFixtureRoot, 'catalog');
  const rootManifestRelative = 'catalog/apm.yml';
  const suppliedPath = path.join(absoluteFixtureRoot, 'supplied-data.json');
  const catalogNotePath = path.join(absoluteFixtureRoot, 'catalog-note.json');
  const suppliedResult = await readJsonObject(suppliedPath, [
    'packRootRule',
    'primaryAndSiblingDeclarations',
    'contractInstructions',
    'releaseTags',
    'lossCategoriesFromAudit',
    'unknowns',
  ]);
  const catalogResult = await readCatalog(path.join(absoluteFixtureRoot, rootManifestRelative));
  const catalogNoteResult = await readJsonObject(catalogNotePath, ['note', 'absentPack']);
  const suppliedDataStatus = suppliedResult.status === 'ok'
    && !hasSuppliedDataShape(suppliedResult.value)
    ? 'invalid'
    : suppliedResult.status;
  const supplied = suppliedResult.value ?? {};
  const catalogNote = catalogNoteResult.value ?? {};
  let catalogStatus = catalogResult.status;
  const catalogNoteStatus = catalogNoteResult.status === 'ok'
    && !hasCatalogNoteShape(catalogNoteResult.value)
    ? 'invalid'
    : catalogNoteResult.status;

  const categoriesObject = suppliedDataStatus === 'ok'
    && isRecord(supplied.lossCategoriesFromAudit)
    ? supplied.lossCategoriesFromAudit
    : {};
  const categories = Array.isArray(categoriesObject.categories)
    ? categoriesObject.categories
      .filter(isRecord)
      .filter((category): category is JsonRecord & { id: string; description: string } =>
        typeof category.id === 'string' && typeof category.description === 'string')
    : [];
  const dependencies = isRecord(catalogResult.value)
    && Array.isArray(catalogResult.value.dependencies)
    ? catalogResult.value.dependencies
    : [];
  const packs: PackDiscoveryEntry[] = [];
  const dependencyIssues: PackDiscoveryReport['dependencyIssues'] = [];
  const rootIssues: PackDiscoveryReport['rootIssues'] = [];
  const seenRoots = new Set<string>();
  for (const [index, dependency] of dependencies.entries()) {
    if (!isRecord(dependency)) {
      dependencyIssues.push({
        index,
        root: null,
        reason: 'dependency entry is not an object',
      });
      continue;
    }
    const dependencyName = stringValue(dependency.name);
    const dependencyPath = stringValue(dependency.path);
    if (dependencyName.status !== 'present' || dependencyPath.status !== 'present') {
      dependencyIssues.push({
        index,
        root: null,
        reason: 'dependency name or path is missing or blank',
      });
      continue;
    }
    const rawDependencyPath = dependencyPath.value;
    if (
      path.isAbsolute(rawDependencyPath)
      || rawDependencyPath.includes('/')
      || rawDependencyPath.includes('\\')
      || rawDependencyPath === '.'
      || rawDependencyPath === '..'
      || /^[A-Za-z]:/.test(rawDependencyPath)
    ) {
      dependencyIssues.push({
        index,
        root: null,
        reason: 'dependency path is not a top-level relative folder',
      });
      continue;
    }
    const packRoot = path.resolve(catalogRoot, dependencyPath.value);
    const relativeCatalogPath = safeRelativePath(catalogRoot, packRoot);
    if (!relativeCatalogPath || relativeCatalogPath.includes('/')) {
      dependencyIssues.push({
        index,
        root: null,
        reason: 'dependency path is not a top-level relative folder',
      });
      continue;
    }
    const rootLabel = `catalog/${relativeCatalogPath}`;
    const dedupeKey = process.platform === 'win32'
      ? relativeCatalogPath.toLowerCase()
      : relativeCatalogPath;
    if (seenRoots.has(dedupeKey)) {
      dependencyIssues.push({
        index,
        root: rootLabel,
        reason: 'duplicate pack root; the first entry is retained',
      });
      continue;
    }
    seenRoots.add(dedupeKey);

    try {
      const rootStats = await lstat(packRoot);
      if (!rootStats.isDirectory()) {
        rootIssues.push({ index, root: rootLabel, status: 'not-a-directory' });
        continue;
      }
    } catch (error) {
      rootIssues.push({
        index,
        root: rootLabel,
        status: readErrorStatus(error),
      });
      continue;
    }

    const relativeRoot = safeRelativePath(absoluteFixtureRoot, packRoot);
    if (!relativeRoot) {
      dependencyIssues.push({
        index,
        root: rootLabel,
        reason: 'dependency path is outside the fixture catalog',
      });
      continue;
    }
    packs.push(await packEntry(
      packRoot,
      relativeRoot,
      dependencyName,
      supplied,
      categories,
      suppliedDataStatus,
    ));
  }
  if (dependencyIssues.length > 0 && catalogStatus === 'ok') {
    catalogStatus = 'invalid';
  }

  const suppliedRule = suppliedDataStatus === 'ok' && isRecord(supplied.packRootRule)
    ? supplied.packRootRule
    : {};
  const excludedDecoys = stringArray(suppliedRule.excludedDecoys);
  const absentPackObject = isRecord(catalogNote.absentPack) ? catalogNote.absentPack : {};
  const absentPackPresent = catalogNoteStatus === 'ok'
    && typeof absentPackObject.present === 'boolean'
    ? absentPackObject.present
    : null;
  const absentPackShape = catalogNoteStatus === 'ok'
    ? stringValue(absentPackObject.shape).value ?? 'unknown'
    : 'unknown';
  const absentPackNote = catalogNoteStatus === 'ok'
    ? stringValue(catalogNote.note).value
    : null;
  const relatedDefectsReportedSeparately = stringArray(suppliedDataStatus === 'ok'
    && isRecord(supplied.lossCategoriesFromAudit)
    ? supplied.lossCategoriesFromAudit.relatedDefectsReportedSeparately
    : undefined);

  return {
    rootManifest: rootManifestRelative,
    catalogStatus,
    suppliedDataStatus,
    catalogNoteStatus,
    discoveredPackRoots: packs.map((pack) => pack.root),
    dependencyIssues,
    rootIssues,
    excludedDecoys,
    packs,
    absentCatalogPack: {
      status: catalogNoteStatus !== 'ok'
        ? 'unknown'
        : absentPackPresent === false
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
    unknowns: stringArray(suppliedDataStatus === 'ok' ? supplied.unknowns : undefined),
  };
}

function listOrUnknown(values: string[]): string {
  return values.length ? values.join(', ') : 'none listed';
}

export function formatPackDiscoveryReport(report: PackDiscoveryReport): string {
  const lines = [
    `Catalog status: ${report.catalogStatus}; manifest ${report.rootManifest}; ${report.packs.length} valid pack roots discovered.`,
    `Supplied audit data status: ${report.suppliedDataStatus}.`,
    `Catalog note status: ${report.catalogNoteStatus}.`,
    `Excluded decoys from supplied data: ${report.suppliedDataStatus === 'ok' ? listOrUnknown(report.excludedDecoys) : 'unknown; supplied data is unavailable or invalid'}.`,
  ];
  for (const issue of report.dependencyIssues) {
    lines.push(
      `Invalid dependency entry ${issue.index}: ${issue.reason}${issue.root ? ` (${issue.root})` : ''}.`,
    );
  }
  for (const issue of report.rootIssues) {
    lines.push(`Pack root ${issue.root}: ${issue.status}; it was not counted as a pack.`);
  }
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
    `\nAdditional catalog pack: ${report.absentCatalogPack.status}; shape ${report.absentCatalogPack.shape}${report.absentCatalogPack.note ? `. ${report.absentCatalogPack.note}` : '.'}`,
    `Unknowns supplied with the fixtures: ${report.suppliedDataStatus === 'ok' ? listOrUnknown(report.unknowns) : `unknown; supplied data status is ${report.suppliedDataStatus}`}.`,
    `Related defects supplied separately: ${report.suppliedDataStatus === 'ok' ? listOrUnknown(report.relatedDefectsReportedSeparately) : 'unknown; supplied data is unavailable or invalid'}.`,
    'Audit findings above are supplied inputs, not measurements of converter, APM, permission enforcement, or distribution behavior.',
  );
  return lines.join('\n');
}
