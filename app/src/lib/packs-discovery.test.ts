import { createHash } from 'node:crypto';
import { readFile, readdir, stat } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { beforeAll, describe, expect, it } from 'vitest';
import {
  formatPackDiscoveryReport,
  readPackDiscoveryReport,
  type PackDiscoveryReport,
} from './packs-discovery';

const FIXTURE_ROOT = fileURLToPath(new URL('./packs-fixtures/', import.meta.url));

type SuppliedData = {
  packRootRule: {
    expectedPackRoots: string[];
    excludedDecoys: string[];
  };
  primaryAndSiblingDeclarations: Record<string, string | {
    primary: string | null;
    siblings: string[];
    state?: string;
  }>;
  contractInstructions: Record<string, string | null>;
  releaseTags: Record<string, string | null>;
  lossCategoriesFromAudit: {
    categories: Array<{ id: string; description: string }>;
  };
};

let report: PackDiscoveryReport;
let supplied: SuppliedData;

async function fixtureSnapshot(root: string): Promise<Record<string, string>> {
  const snapshot: Record<string, string> = {};
  async function visit(directory: string): Promise<void> {
    const entries = await readdir(directory, { withFileTypes: true });
    for (const entry of entries) {
      const fullPath = path.join(directory, entry.name);
      const relative = path.relative(root, fullPath).split(path.sep).join('/');
      if (entry.isDirectory()) {
        snapshot[`${relative}/`] = 'directory';
        await visit(fullPath);
      } else if (entry.isFile()) {
        const [metadata, contents] = await Promise.all([stat(fullPath), readFile(fullPath)]);
        snapshot[relative] = [
          String(metadata.size),
          String(metadata.mtimeMs),
          createHash('sha256').update(contents).digest('hex'),
        ].join(':');
      }
    }
  }
  await visit(root);
  return snapshot;
}

function packNamed(name: string) {
  const found = report.packs.find((pack) => pack.manifestName.value === name);
  expect(found, `fixture pack ${name} should be discovered from the root manifest`).toBeDefined();
  return found!;
}

beforeAll(async () => {
  supplied = JSON.parse(
    await readFile(path.join(FIXTURE_ROOT, 'supplied-data.json'), 'utf8'),
  ) as SuppliedData;
  const before = await fixtureSnapshot(FIXTURE_ROOT);
  report = await readPackDiscoveryReport();
  const after = await fixtureSnapshot(FIXTURE_ROOT);
  expect(after).toEqual(before);
});

describe('synthetic pack discovery and supplied loss report', () => {
  it('discovers only root-manifest dependencies and excludes both manifest decoys', async () => {
    const expectedRoots = supplied.packRootRule.expectedPackRoots
      .map((name) => `catalog/${name}`);
    expect(report.discoveredPackRoots).toEqual(expectedRoots);
    expect(report.packs).toHaveLength(supplied.packRootRule.expectedPackRoots.length);

    const discovered = new Set(report.discoveredPackRoots);
    for (const decoy of supplied.packRootRule.excludedDecoys) {
      const decoyPath = decoy.split(' (')[0];
      expect(discovered.has(decoyPath)).toBe(false);
    }

    const allManifestFiles: string[] = [];
    async function collect(directory: string): Promise<void> {
      for (const entry of await readdir(directory, { withFileTypes: true })) {
        const fullPath = path.join(directory, entry.name);
        if (entry.isDirectory()) await collect(fullPath);
        else if (entry.isFile() && entry.name === 'apm.yml') {
          allManifestFiles.push(path.relative(FIXTURE_ROOT, fullPath).split(path.sep).join('/'));
        }
      }
    }
    await collect(path.join(FIXTURE_ROOT, 'catalog'));
    expect(allManifestFiles).toContain('catalog/apm.yml');
    expect(allManifestFiles.length).toBeGreaterThan(report.packs.length);
  });

  it('reports the normal single-agent pack and applies supplied loss items', () => {
    const garden = packNamed('example-garden');
    const declarations = supplied.primaryAndSiblingDeclarations[garden.manifestName.value!];
    const contractInstruction = supplied.contractInstructions[garden.manifestName.value!];
    const releaseTag = supplied.releaseTags[garden.manifestName.value!];
    if (typeof declarations === 'string') throw new Error('agent declaration is unavailable');

    expect(garden.agents.primary).toEqual({
      status: 'present',
      value: declarations.primary,
    });
    expect(garden.agents.siblings).toEqual({ status: 'supplied', names: [] });
    expect(garden.agents.files).toHaveLength(1);
    expect(garden.skills.map((skill) => skill.name.value)).toEqual([
      'bed-planning',
      'watering-notes',
    ]);
    expect(garden.prompts).toHaveLength(1);
    expect(garden.instructions).toEqual([
      { file: '.apm/instructions/garden-contract.md', role: 'contract' },
      { file: '.apm/instructions/garden-safety.md', role: 'non-contract' },
    ]);
    expect(garden.instructions.find((item) => item.role === 'contract')?.file)
      .toContain(contractInstruction);
    expect(garden.permissionIntent).toBe('present');
    expect(garden.version).toEqual({ status: 'present', value: '1.2.0' });
    expect(garden.releaseTag).toEqual({ status: 'present', value: releaseTag });
    expect(garden.hooksExamplesTests).toEqual([
      'examples/example.md',
      'hooks/example-hook.md',
      'tests/example-check.md',
    ]);

    const promptLoss = garden.losses.find((loss) => loss.categoryId === 'prompts');
    expect(promptLoss?.items).toEqual([
      {
        item: '.apm/prompts/plan-a-bed.md',
        status: 'supplied audit reports this prompt dropped',
      },
    ]);
    const instructionLoss = garden.losses.find(
      (loss) => loss.categoryId === 'non-contract-instructions',
    );
    expect(instructionLoss?.items.map((item) => item.status)).toEqual([
      'supplied declaration marks contract instruction; audit says it is carried',
      'supplied audit reports this non-contract instruction dropped',
    ]);
    expect(garden.losses.find((loss) => loss.categoryId === 'hooks-examples-tests')
      ?.items.map((item) => item.item)).toEqual(garden.hooksExamplesTests);

    for (const category of supplied.lossCategoriesFromAudit.categories) {
      expect(garden.losses.find((loss) => loss.categoryId === category.id)?.description)
        .toBe(category.description);
    }
  });

  it('reports the three-agent pack and parses JSON stored in YAML files', () => {
    const declaration = Object.entries(supplied.primaryAndSiblingDeclarations)
      .find(([, value]) => typeof value === 'object' && value !== null && value.siblings.length === 2);
    expect(declaration).toBeDefined();
    const [packName, agents] = declaration!;
    const harbor = packNamed(packName);

    expect(harbor.agents.primary).toEqual({ status: 'present', value: agents.primary });
    expect(harbor.agents.siblings).toEqual({
      status: 'supplied',
      names: agents.siblings,
    });
    expect(harbor.agents.files).toHaveLength(3);
    expect(harbor.compatibility.find((file) => file.file.endsWith('capability-map.yml')))
      .toMatchObject({
        format: 'json-in-yml',
        shape: 'object',
        keys: ['pack', 'primary_agent', 'capabilities'],
      });
    expect(harbor.compatibility.find((file) => file.file.endsWith('compatibility-matrix.yml')))
      .toMatchObject({
        format: 'json-in-yml',
        shape: 'object',
        keys: ['pack', 'targets'],
      });
    expect(harbor.permissionIntent).toBe('present');
    expect(harbor.losses.find((loss) => loss.categoryId === 'sibling-agent-bodies-and-permissions')
      ?.items.map((item) => item.item)).toEqual(agents.siblings.map((name) => `sibling agent ${name}`));
  });

  it('keeps missing minimal-pack fields unknown rather than filling them in', () => {
    const declaration = Object.entries(supplied.primaryAndSiblingDeclarations)
      .find(([, value]) => typeof value === 'object' && value !== null && value.primary === null);
    expect(declaration).toBeDefined();
    const [packName] = declaration!;
    const minimal = packNamed(packName);

    expect(minimal.agents.primary).toEqual({ status: 'unknown', value: null });
    expect(minimal.agents.siblings).toEqual({ status: 'supplied', names: [] });
    expect(minimal.prompts).toEqual([]);
    expect(minimal.instructions).toEqual([]);
    expect(minimal.compatibility).toEqual([]);
    expect(minimal.permissionIntent).toBe('absent');
    expect(minimal.version).toEqual({ status: 'present', value: '0.1.0' });
    expect(minimal.releaseTag).toEqual({ status: 'missing/unknown', value: null });
  });

  it('reports unrecognised compatibility keys without mapping them to a schema', () => {
    const oddKeysPack = packNamed('example-oddkeys');
    const map = oddKeysPack.compatibility.find((file) => file.file.endsWith('capability-map.yml'));
    expect(map).toMatchObject({
      format: 'yaml',
      shape: 'object',
      keys: ['zephyr_index', 'quill_state', 'lantern_rows'],
      interpretation: 'keys listed as found; no schema assumed',
    });
    const formatted = formatPackDiscoveryReport(report);
    for (const key of map?.keys ?? []) {
      expect(formatted).toContain(key);
    }
  });

  it('records the absent catalog entry as unknown without inventing a name', () => {
    expect(report.absentCatalogPack).toMatchObject({
      status: 'absent/unknown',
      present: false,
      shape: 'unknown',
    });
    expect(report.absentCatalogPack.note).toContain('absent from the snapshot');
    expect(formatPackDiscoveryReport(report)).toContain(
      'Additional catalog pack: absent/unknown; shape unknown.',
    );
  });
});
