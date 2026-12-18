import { createHash } from 'node:crypto';
import {
  chmod,
  cp,
  lstat,
  mkdir,
  mkdtemp,
  readFile,
  readdir,
  rm,
  stat,
  writeFile,
} from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir } from 'node:os';
import { beforeAll, describe, expect, it } from 'vitest';
import {
  formatPackDiscoveryReport,
  directoryIdentityKey,
  readPackDiscoveryReport,
  readPackDiscoveryReportFromFixtureRoot,
  retainUniqueDirectoryIdentity,
  type PackDiscoveryReport,
} from './packs-discovery';

const FIXTURE_ROOT = fileURLToPath(
  new URL('./packs-fixtures/', import.meta.url),
);

type SuppliedData = {
  packRootRule: {
    expectedPackRoots: string[];
    excludedDecoys: string[];
  };
  primaryAndSiblingDeclarations: Record<
    string,
    | string
    | {
        primary: string | null;
        siblings: string[];
        state?: string;
      }
  >;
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
        const [metadata, contents] = await Promise.all([
          stat(fullPath),
          readFile(fullPath),
        ]);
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
  expect(
    found,
    `fixture pack ${name} should be discovered from the root manifest`,
  ).toBeDefined();
  return found!;
}

async function withFixtureCopy<T>(
  run: (root: string) => Promise<T>,
): Promise<T> {
  const temporaryParent = await mkdtemp(
    path.join(tmpdir(), 'packs-discovery-fixture-'),
  );
  const root = path.join(temporaryParent, 'fixtures');
  await cp(FIXTURE_ROOT, root, { recursive: true });
  try {
    return await run(root);
  } finally {
    await rm(temporaryParent, { recursive: true, force: true });
  }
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
    const expectedRoots = supplied.packRootRule.expectedPackRoots.map(
      (name) => `catalog/${name}`,
    );
    expect(report.discoveredPackRoots).toEqual(expectedRoots);
    expect(report.packs).toHaveLength(
      supplied.packRootRule.expectedPackRoots.length,
    );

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
          allManifestFiles.push(
            path.relative(FIXTURE_ROOT, fullPath).split(path.sep).join('/'),
          );
        }
      }
    }
    await collect(path.join(FIXTURE_ROOT, 'catalog'));
    expect(allManifestFiles).toContain('catalog/apm.yml');
    expect(allManifestFiles.length).toBeGreaterThan(report.packs.length);
    expect(report.catalogStatus).toBe('ok');
    expect(report.suppliedDataStatus).toBe('ok');
    expect(report.catalogNoteStatus).toBe('ok');
  });

  it('reports the normal single-agent pack and applies supplied loss items', () => {
    const garden = packNamed('example-garden');
    const declarations =
      supplied.primaryAndSiblingDeclarations[garden.manifestName.value!];
    const contractInstruction =
      supplied.contractInstructions[garden.manifestName.value!];
    const releaseTag = supplied.releaseTags[garden.manifestName.value!];
    if (typeof declarations === 'string')
      throw new Error('agent declaration is unavailable');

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
    expect(
      garden.instructions.find((item) => item.role === 'contract')?.file,
    ).toContain(contractInstruction);
    expect(garden.permissionIntent).toBe('present');
    expect(garden.version).toEqual({ status: 'present', value: '1.2.0' });
    expect(garden.releaseTag).toEqual({ status: 'present', value: releaseTag });
    expect(garden.hooksExamplesTests).toEqual([
      'examples/example.md',
      'hooks/example-hook.md',
      'tests/example-check.md',
    ]);

    const promptLoss = garden.losses.find(
      (loss) => loss.categoryId === 'prompts',
    );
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
    expect(
      garden.losses
        .find((loss) => loss.categoryId === 'hooks-examples-tests')
        ?.items.map((item) => item.item),
    ).toEqual(garden.hooksExamplesTests);

    for (const category of supplied.lossCategoriesFromAudit.categories) {
      expect(
        garden.losses.find((loss) => loss.categoryId === category.id)
          ?.description,
      ).toBe(category.description);
    }
  });

  it('reports the three-agent pack and parses JSON stored in YAML files', () => {
    const declaration = Object.entries(
      supplied.primaryAndSiblingDeclarations,
    ).find(
      ([, value]) =>
        typeof value === 'object' &&
        value !== null &&
        value.siblings.length === 2,
    );
    expect(declaration).toBeDefined();
    const [packName, agents] = declaration!;
    const harbor = packNamed(packName);

    expect(harbor.agents.primary).toEqual({
      status: 'present',
      value: agents.primary,
    });
    expect(harbor.agents.siblings).toEqual({
      status: 'supplied',
      names: agents.siblings,
    });
    expect(harbor.agents.files).toHaveLength(3);
    expect(
      harbor.compatibility.find((file) =>
        file.file.endsWith('capability-map.yml'),
      ),
    ).toMatchObject({
      format: 'json-in-yml',
      shape: 'object',
      keys: ['pack', 'primary_agent', 'capabilities'],
    });
    expect(
      harbor.compatibility.find((file) =>
        file.file.endsWith('compatibility-matrix.yml'),
      ),
    ).toMatchObject({
      format: 'json-in-yml',
      shape: 'object',
      keys: ['pack', 'targets'],
    });
    expect(harbor.permissionIntent).toBe('present');
    expect(
      harbor.losses
        .find(
          (loss) => loss.categoryId === 'sibling-agent-bodies-and-permissions',
        )
        ?.items.map((item) => item.item),
    ).toEqual(agents.siblings.map((name) => `sibling agent ${name}`));
  });

  it('keeps missing minimal-pack fields unknown rather than filling them in', () => {
    const declaration = Object.entries(
      supplied.primaryAndSiblingDeclarations,
    ).find(
      ([, value]) =>
        typeof value === 'object' && value !== null && value.primary === null,
    );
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
    expect(minimal.releaseTag).toEqual({
      status: 'missing/unknown',
      value: null,
    });
  });

  it('reports unrecognised compatibility keys without mapping them to a schema', () => {
    const oddKeysPack = packNamed('example-oddkeys');
    const map = oddKeysPack.compatibility.find((file) =>
      file.file.endsWith('capability-map.yml'),
    );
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

  it('preserves the supplied absent-pack shape in the formatted report', async () => {
    await withFixtureCopy(async (root) => {
      const notePath = path.join(root, 'catalog-note.json');
      const note = JSON.parse(await readFile(notePath, 'utf8'));
      note.absentPack.shape = 'fixture-recorded-shape';
      await writeFile(notePath, JSON.stringify(note), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      expect(result.absentCatalogPack.shape).toBe('fixture-recorded-shape');
      expect(formatPackDiscoveryReport(result)).toContain(
        'Additional catalog pack: absent/unknown; shape fixture-recorded-shape.',
      );
    });
  });

  it('keeps valid supplied sections when release tags are missing or malformed', async () => {
    for (const releaseTags of ['missing', 'malformed'] as const) {
      await withFixtureCopy(async (root) => {
        const suppliedPath = path.join(root, 'supplied-data.json');
        const source = JSON.parse(await readFile(suppliedPath, 'utf8'));
        if (releaseTags === 'missing') {
          delete source.releaseTags;
        } else {
          source.releaseTags = [];
        }
        await writeFile(suppliedPath, JSON.stringify(source), 'utf8');

        const result = await readPackDiscoveryReportFromFixtureRoot(root);
        const garden = result.packs.find(
          (pack) => pack.manifestName.value === 'example-garden',
        )!;
        expect(result.suppliedDataStatus).toBe('invalid');
        expect(result.suppliedDataSections.releaseTags).toBe(
          releaseTags === 'missing' ? 'missing' : 'invalid',
        );
        expect(result.suppliedDataSections.primaryAndSiblingDeclarations).toBe(
          'ok',
        );
        expect(result.suppliedDataSections.lossCategories).toBe('ok');
        expect(result.suppliedDataSections.packRootRule).toBe('ok');
        expect(result.suppliedDataSections.unknowns).toBe('ok');
        expect(
          result.suppliedDataSections.relatedDefectsReportedSeparately,
        ).toBe('ok');
        expect(garden.agents.primary.status).toBe('present');
        expect(
          garden.losses.find((loss) => loss.categoryId === 'prompts')?.items[0]
            .status,
        ).toBe('supplied audit reports this prompt dropped');
        expect(result.excludedDecoys).toEqual(report.excludedDecoys);
        expect(result.unknowns).toEqual(report.unknowns);
        expect(result.relatedDefectsReportedSeparately).toEqual(
          report.relatedDefectsReportedSeparately,
        );
        expect(garden.releaseTag).toEqual({
          status: 'missing/unknown',
          value: null,
        });
      });
    }
  });

  it('marks malformed per-pack entries invalid without erasing valid entries', async () => {
    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const source = JSON.parse(await readFile(suppliedPath, 'utf8'));
      source.primaryAndSiblingDeclarations['example-garden'] = 42;
      source.contractInstructions['example-garden'] = 42;
      source.releaseTags['example-harbor'] = 42;
      await writeFile(suppliedPath, JSON.stringify(source), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const garden = result.packs.find(
        (pack) => pack.manifestName.value === 'example-garden',
      )!;
      const harbor = result.packs.find(
        (pack) => pack.manifestName.value === 'example-harbor',
      )!;

      expect(result.suppliedDataStatus).toBe('invalid');
      expect(result.suppliedDataSections.primaryAndSiblingDeclarations).toBe(
        'invalid',
      );
      expect(result.suppliedDataSections.contractInstructions).toBe('invalid');
      expect(result.suppliedDataSections.releaseTags).toBe('invalid');
      expect(garden.agents.primary).toEqual({ status: 'unknown', value: null });
      expect(garden.agents.siblings).toEqual({ status: 'unknown', names: [] });
      expect(harbor.agents.primary).toEqual({
        status: 'present',
        value: 'harbor-guide',
      });
      expect(harbor.agents.siblings.names).toEqual([
        'tide-watcher',
        'dock-keeper',
      ]);
      expect(garden.instructions.every((item) => item.role === 'unknown')).toBe(
        true,
      );
      expect(
        harbor.instructions.find((item) =>
          item.file.includes('harbor-contract'),
        )?.role,
      ).toBe('contract');
      expect(garden.releaseTag).toEqual({
        status: 'present',
        value: 'example-garden-v1.2.0',
      });
      expect(harbor.releaseTag).toEqual({
        status: 'missing/unknown',
        value: null,
      });
    });
  });

  it('validates primary-agent and sibling fields independently', async () => {
    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const source = JSON.parse(await readFile(suppliedPath, 'utf8'));
      source.primaryAndSiblingDeclarations['example-harbor'].primary = ' \t ';
      await writeFile(suppliedPath, JSON.stringify(source), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const harbor = result.packs.find(
        (pack) => pack.manifestName.value === 'example-harbor',
      )!;
      expect(result.suppliedDataSections.primaryAndSiblingDeclarations).toBe(
        'invalid',
      );
      expect(harbor.agents.primary).toEqual({ status: 'unknown', value: null });
      expect(harbor.agents.siblings).toEqual({
        status: 'supplied',
        names: ['tide-watcher', 'dock-keeper'],
      });
    });

    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const source = JSON.parse(await readFile(suppliedPath, 'utf8'));
      delete source.primaryAndSiblingDeclarations['example-harbor'].primary;
      await writeFile(suppliedPath, JSON.stringify(source), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const harbor = result.packs.find(
        (pack) => pack.manifestName.value === 'example-harbor',
      )!;
      expect(result.suppliedDataSections.primaryAndSiblingDeclarations).toBe(
        'invalid',
      );
      expect(harbor.agents.primary).toEqual({ status: 'unknown', value: null });
      expect(harbor.agents.siblings).toEqual({
        status: 'supplied',
        names: ['tide-watcher', 'dock-keeper'],
      });
    });

    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const source = JSON.parse(await readFile(suppliedPath, 'utf8'));
      source.primaryAndSiblingDeclarations['example-harbor'].siblings = [
        ' ',
        42,
      ];
      await writeFile(suppliedPath, JSON.stringify(source), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const harbor = result.packs.find(
        (pack) => pack.manifestName.value === 'example-harbor',
      )!;
      expect(result.suppliedDataSections.primaryAndSiblingDeclarations).toBe(
        'invalid',
      );
      expect(harbor.agents.primary).toEqual({
        status: 'present',
        value: 'harbor-guide',
      });
      expect(harbor.agents.siblings).toEqual({ status: 'unknown', names: [] });
    });

    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const source = JSON.parse(await readFile(suppliedPath, 'utf8'));
      delete source.primaryAndSiblingDeclarations['example-harbor'].siblings;
      await writeFile(suppliedPath, JSON.stringify(source), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const harbor = result.packs.find(
        (pack) => pack.manifestName.value === 'example-harbor',
      )!;
      expect(result.suppliedDataSections.primaryAndSiblingDeclarations).toBe(
        'invalid',
      );
      expect(harbor.agents.primary).toEqual({
        status: 'present',
        value: 'harbor-guide',
      });
      expect(harbor.agents.siblings).toEqual({ status: 'unknown', names: [] });
    });
  });

  it('never treats section note metadata as a pack entry', async () => {
    await withFixtureCopy(async (root) => {
      const catalog = path.join(root, 'catalog');
      const sourcePack = path.join(catalog, 'example-garden');
      const notePack = path.join(catalog, 'note');
      await cp(sourcePack, notePack, { recursive: true });
      const noteManifest = path.join(notePack, 'apm.yml');
      const manifest = await readFile(noteManifest, 'utf8');
      await writeFile(
        noteManifest,
        manifest.replace('name: example-garden', 'name: note'),
        'utf8',
      );

      const catalogManifest = path.join(catalog, 'apm.yml');
      const catalogText = await readFile(catalogManifest, 'utf8');
      await writeFile(
        catalogManifest,
        catalogText.replace(
          'targets:',
          '  - name: note\n    path: note\ntargets:',
        ),
        'utf8',
      );

      const suppliedPath = path.join(root, 'supplied-data.json');
      const suppliedSource = JSON.parse(await readFile(suppliedPath, 'utf8'));
      suppliedSource.contractInstructions.note =
        'metadata prose, not a pack declaration';
      await writeFile(suppliedPath, JSON.stringify(suppliedSource), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const note = result.packs.find(
        (pack) => pack.manifestName.value === 'note',
      )!;
      expect(note.agents.primary).toEqual({ status: 'unknown', value: null });
      expect(note.agents.siblings).toEqual({ status: 'unknown', names: [] });
      expect(note.releaseTag).toEqual({
        status: 'missing/unknown',
        value: null,
      });
      expect(
        note.instructions.every(
          (instruction) => instruction.role === 'unknown',
        ),
      ).toBe(true);
    });
  });

  it('treats whitespace-only catalog notes as invalid and gates absent-pack details', async () => {
    await withFixtureCopy(async (root) => {
      const notePath = path.join(root, 'catalog-note.json');
      const note = JSON.parse(await readFile(notePath, 'utf8'));
      note.note = ' \t ';
      await writeFile(notePath, JSON.stringify(note), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      expect(result.catalogNoteStatus).toBe('invalid');
      expect(result.absentCatalogPack).toEqual({
        status: 'unknown',
        present: null,
        shape: 'unknown',
        shapeStatus: 'unknown',
        note: null,
      });
    });
  });

  it('does not count missing or non-directory dependency roots', async () => {
    await withFixtureCopy(async (root) => {
      const catalog = path.join(root, 'catalog');
      await writeFile(path.join(catalog, 'file-root'), 'fixture file', 'utf8');
      await writeFile(
        path.join(catalog, 'apm.yml'),
        [
          'name: fixture-catalog',
          'version: "1"',
          'dependencies:',
          '  - name: missing-pack',
          '    path: missing-root',
          '  - name: file-pack',
          '    path: file-root',
          '',
        ].join('\n'),
        'utf8',
      );

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      expect(result.catalogStatus).toBe('ok');
      expect(result.packs).toEqual([]);
      expect(result.discoveredPackRoots).toEqual([]);
      expect(result.rootIssues).toEqual([
        { index: 0, root: 'catalog/missing-root', status: 'missing' },
        { index: 1, root: 'catalog/file-root', status: 'not-a-directory' },
      ]);
      expect(formatPackDiscoveryReport(result)).toContain(
        'it was not counted as a pack',
      );
    });
  });

  it('distinguishes missing, empty, and invalid catalogs', async () => {
    await withFixtureCopy(async (root) => {
      const catalogPath = path.join(root, 'catalog', 'apm.yml');
      await rm(catalogPath);
      expect(
        (await readPackDiscoveryReportFromFixtureRoot(root)).catalogStatus,
      ).toBe('missing');
    });
    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'apm.yml'),
        ['name: empty-catalog', 'version: "1"', 'dependencies: []', ''].join(
          '\n',
        ),
        'utf8',
      );
      expect(
        (await readPackDiscoveryReportFromFixtureRoot(root)).catalogStatus,
      ).toBe('empty');
    });
    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'apm.yml'),
        'dependencies: [',
        'utf8',
      );
      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      expect(result.catalogStatus).toBe('invalid');
      expect(result.packs).toEqual([]);
      expect(formatPackDiscoveryReport(result)).toContain(
        'Catalog status: invalid',
      );
    });
    await withFixtureCopy(async (root) => {
      const catalogPath = path.join(root, 'catalog', 'apm.yml');
      await rm(catalogPath);
      await mkdir(catalogPath);
      expect(
        (await readPackDiscoveryReportFromFixtureRoot(root)).catalogStatus,
      ).toBe('unreadable');
    });
  });

  it('reports duplicate roots and malformed dependencies instead of dropping them', async () => {
    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'apm.yml'),
        [
          'name: fixture-catalog',
          'version: "1"',
          'dependencies:',
          '  - name: first-entry',
          '    path: example-garden',
          '  - name: duplicate-entry',
          '    path: example-garden',
          '  - name: missing-path',
          '  - path: example-harbor',
          '  - malformed-entry',
          '  - name: nested-root',
          '    path: orchestrators/example-nested',
          '  - name: traversal-root',
          '    path: ../example-garden',
          '',
        ].join('\n'),
        'utf8',
      );

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      expect(result.catalogStatus).toBe('invalid');
      expect(result.packs.map((pack) => pack.root)).toEqual([
        'catalog/example-garden',
      ]);
      expect(result.discoveredPackRoots).toHaveLength(1);
      expect(result.dependencyIssues.map((issue) => issue.index)).toEqual([
        1, 2, 3, 4, 5, 6,
      ]);
      expect(result.dependencyIssues[0].reason).toContain('duplicate');
      expect(formatPackDiscoveryReport(result)).toContain(
        'Invalid dependency entry',
      );
    });
  });

  it('reports unreadable roots without counting them when permissions can enforce it', async (context) => {
    if (process.platform === 'win32') {
      context.skip(
        'This platform does not enforce the fixture directory mode.',
      );
    }
    await withFixtureCopy(async (root) => {
      const catalog = path.join(root, 'catalog');
      const blockedRoot = path.join(catalog, 'unreadable-root');
      await mkdir(blockedRoot);
      await writeFile(
        path.join(catalog, 'apm.yml'),
        [
          'name: fixture-catalog',
          'version: "1"',
          'dependencies:',
          '  - name: unreadable-pack',
          '    path: unreadable-root',
          '',
        ].join('\n'),
        'utf8',
      );
      await chmod(blockedRoot, 0);
      try {
        let readable = true;
        try {
          await readdir(blockedRoot);
        } catch {
          readable = false;
        }
        if (readable) {
          context.skip(
            'The current user can still inspect mode-restricted directories.',
          );
        }

        const result = await readPackDiscoveryReportFromFixtureRoot(root);
        expect(result.packs).toEqual([]);
        expect(result.rootIssues).toContainEqual({
          index: 0,
          root: 'catalog/unreadable-root',
          status: 'unreadable',
        });
      } finally {
        await chmod(blockedRoot, 0o700);
      }
    });
  });

  it('uses non-zero filesystem identity and falls back when unavailable', () => {
    const firstDeviceId = 9_007_199_254_740_992n;
    const nextDeviceId = firstDeviceId + 1n;
    expect(Number(firstDeviceId)).toBe(Number(nextDeviceId));
    expect(directoryIdentityKey({ dev: firstDeviceId, ino: 34n })).not.toBe(
      directoryIdentityKey({ dev: nextDeviceId, ino: 34n }),
    );
    expect(directoryIdentityKey({ dev: 0n, ino: 34n })).toBeNull();
    expect(directoryIdentityKey({ dev: 12n, ino: 0n })).toBeNull();
    const seen = new Set<string>();
    const firstIdentity = directoryIdentityKey({
      dev: firstDeviceId,
      ino: 34n,
    })!;
    expect(retainUniqueDirectoryIdentity(firstIdentity, seen)).toBe(true);
    expect(retainUniqueDirectoryIdentity(firstIdentity, seen)).toBe(false);
    expect(retainUniqueDirectoryIdentity(null, seen)).toBe(true);
    expect(retainUniqueDirectoryIdentity(null, seen)).toBe(true);
  });

  it('deduplicates aliases by filesystem identity where the filesystem supports them', async (context) => {
    await withFixtureCopy(async (root) => {
      const catalog = path.join(root, 'catalog');
      const originalRoot = path.join(catalog, 'example-garden');
      const alternateCaseRoot = path.join(catalog, 'Example-garden');
      let alternateIdentity: string | null = null;
      try {
        alternateIdentity = directoryIdentityKey(
          await lstat(alternateCaseRoot, { bigint: true }),
        );
      } catch {
        context.skip(
          'The filesystem treats differently cased names as separate paths.',
        );
      }
      const originalStats = await lstat(originalRoot, { bigint: true });
      if (
        directoryIdentityKey(originalStats) === null ||
        directoryIdentityKey(originalStats) !== alternateIdentity
      ) {
        context.skip(
          'This filesystem does not expose a shared identity for case aliases.',
        );
      }
      await writeFile(
        path.join(catalog, 'apm.yml'),
        [
          'name: fixture-catalog',
          'version: "1"',
          'dependencies:',
          '  - name: original',
          '    path: example-garden',
          '  - name: alias',
          '    path: Example-garden',
          '',
        ].join('\n'),
        'utf8',
      );

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      expect(result.packs.map((pack) => pack.root)).toEqual([
        'catalog/example-garden',
      ]);
      expect(result.dependencyIssues).toContainEqual({
        index: 1,
        root: 'catalog/Example-garden',
        reason: 'duplicate pack root; the first entry is retained',
      });
    });
  });

  it('reports compatibility JSON scalars, invalid JSON, dates, and binary values accurately', async () => {
    await withFixtureCopy(async (root) => {
      const compatibility = path.join(
        root,
        'catalog',
        'example-garden',
        'compatibility',
      );
      await writeFile(
        path.join(compatibility, 'scalar.json'),
        JSON.stringify('fixture value'),
        'utf8',
      );
      await writeFile(
        path.join(compatibility, 'invalid.json'),
        '{invalid json',
        'utf8',
      );
      await writeFile(
        path.join(compatibility, 'date.yml'),
        '2026-12-13\n',
        'utf8',
      );
      await writeFile(
        path.join(compatibility, 'binary.yml'),
        '!!binary SGVsbG8=\n',
        'utf8',
      );

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const garden = result.packs.find(
        (pack) => pack.manifestName.value === 'example-garden',
      )!;
      expect(
        garden.compatibility.find((file) => file.file.endsWith('scalar.json')),
      ).toMatchObject({ format: 'json', shape: 'scalar', keys: [] });
      expect(
        garden.compatibility.find((file) => file.file.endsWith('invalid.json')),
      ).toMatchObject({ format: 'invalid', shape: 'unknown', keys: null });
      expect(
        garden.compatibility.find((file) => file.file.endsWith('date.yml')),
      ).toMatchObject({ format: 'yaml', shape: 'date', keys: [] });
      expect(
        garden.compatibility.find((file) => file.file.endsWith('binary.yml')),
      ).toMatchObject({ format: 'yaml', shape: 'binary', keys: [] });
    });
  });

  it('keeps absent, unreadable, invalid, and empty supplied-data statuses explicit', async () => {
    await withFixtureCopy(async (root) => {
      await rm(path.join(root, 'supplied-data.json'));
      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      expect(result.suppliedDataStatus).toBe('missing');
      expect(result.packs[0].agents.primary).toEqual({
        status: 'unknown',
        value: null,
      });
      expect(
        result.packs[0].losses.every((loss) =>
          loss.items.every((item) =>
            item.status.includes('loss categories status is missing'),
          ),
        ),
      ).toBe(true);
      expect(formatPackDiscoveryReport(result)).toContain(
        'Supplied audit data status: missing.',
      );
    });
    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'supplied-data.json'),
        '{invalid json',
        'utf8',
      );
      expect(
        (await readPackDiscoveryReportFromFixtureRoot(root)).suppliedDataStatus,
      ).toBe('invalid');
    });
    await withFixtureCopy(async (root) => {
      await writeFile(path.join(root, 'supplied-data.json'), '{}', 'utf8');
      expect(
        (await readPackDiscoveryReportFromFixtureRoot(root)).suppliedDataStatus,
      ).toBe('empty');
    });
    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      await rm(suppliedPath);
      await mkdir(suppliedPath);
      expect(
        (await readPackDiscoveryReportFromFixtureRoot(root)).suppliedDataStatus,
      ).toBe('unreadable');
    });
    await withFixtureCopy(async (root) => {
      await rm(path.join(root, 'catalog-note.json'));
      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      expect(result.catalogNoteStatus).toBe('missing');
      expect(result.absentCatalogPack).toMatchObject({
        status: 'unknown',
        present: null,
        shape: 'unknown',
        note: null,
      });
    });
    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog-note.json'),
        '{invalid json',
        'utf8',
      );
      expect(
        (await readPackDiscoveryReportFromFixtureRoot(root)).catalogNoteStatus,
      ).toBe('invalid');
    });
    await withFixtureCopy(async (root) => {
      const notePath = path.join(root, 'catalog-note.json');
      await rm(notePath);
      await mkdir(notePath);
      expect(
        (await readPackDiscoveryReportFromFixtureRoot(root)).catalogNoteStatus,
      ).toBe('unreadable');
    });
  });

  it('marks a loss unknown when its supplied category is absent', async () => {
    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const source = JSON.parse(await readFile(suppliedPath, 'utf8'));
      source.lossCategoriesFromAudit.categories =
        source.lossCategoriesFromAudit.categories.filter(
          (category: { id: string }) => category.id !== 'prompts',
        );
      await writeFile(suppliedPath, JSON.stringify(source), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const promptLoss = result.packs[0].losses.find(
        (loss) => loss.categoryId === 'prompts',
      );
      expect(promptLoss?.description).toBeNull();
      expect(promptLoss?.items[0].status).toBe(
        'unknown; category not supplied',
      );
    });
  });

  it('treats whitespace primary-agent names and release tags as unknown', async () => {
    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const source = JSON.parse(await readFile(suppliedPath, 'utf8'));
      source.primaryAndSiblingDeclarations['example-garden'].primary = ' \t ';
      source.releaseTags['example-garden'] = '   ';
      await writeFile(suppliedPath, JSON.stringify(source), 'utf8');

      const result = await readPackDiscoveryReportFromFixtureRoot(root);
      const garden = result.packs.find(
        (pack) => pack.manifestName.value === 'example-garden',
      )!;
      expect(garden.agents.primary).toEqual({ status: 'unknown', value: null });
      expect(garden.releaseTag).toEqual({
        status: 'missing/unknown',
        value: null,
      });
    });
  });
});
