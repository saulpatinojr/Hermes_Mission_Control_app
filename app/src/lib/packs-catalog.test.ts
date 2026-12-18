import {
  chmod,
  cp,
  mkdir,
  mkdtemp,
  readFile,
  readdir,
  rm,
  symlink,
  writeFile,
} from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  readPackDiscoveryReport,
  readPackDiscoveryReportFromFixtureRoot,
} from './packs-discovery';
import { buildPackCatalogModel, readPackCatalogModel } from './packs-catalog';

const FIXTURE_ROOT = fileURLToPath(
  new URL('./packs-fixtures/', import.meta.url),
);

async function withFixtureCopy<T>(
  run: (root: string) => Promise<T>,
): Promise<T> {
  const temporaryParent = await mkdtemp(
    path.join(process.cwd(), 'packs-catalog-fixture-'),
  );
  const root = path.join(temporaryParent, 'fixtures');
  await cp(FIXTURE_ROOT, root, { recursive: true });
  try {
    return await run(root);
  } finally {
    await rm(temporaryParent, { recursive: true, force: true });
  }
}

describe('read-only pack catalog model', () => {
  it('maps a normal pack and its supplied permission-honesty text', async () => {
    const report = await readPackDiscoveryReport();
    const model = await readPackCatalogModel();
    const garden = model.cards.find(
      (card) =>
        card.name.status === 'known' && card.name.value === 'example-garden',
    );
    const discoveredGarden = report.packs.find(
      (pack) => pack.manifestName.value === 'example-garden',
    )!;
    const suppliedPermissionText = discoveredGarden.losses.find(
      (loss) => loss.categoryId === 'permission-model',
    )!.description;

    expect(garden).toMatchObject({
      name: { status: 'known', value: 'example-garden' },
      description: {
        status: 'known',
        value: 'Invented pack for planning a pretend vegetable garden.',
      },
      skillsDirectoryStatus: 'readable',
      version: { status: 'known', value: '1.2.0' },
      source: { status: 'known', value: 'catalog/example-garden/apm.yml' },
      permissionIntent: 'present',
      permissionHonestyPlaceholder: {
        status: 'known',
        value: suppliedPermissionText,
      },
    });
    expect(garden?.skills).toEqual([
      {
        name: { status: 'known', value: 'bed-planning' },
        description: {
          status: 'known',
          value: 'Lay out a pretend garden bed.',
        },
      },
      {
        name: { status: 'known', value: 'watering-notes' },
        description: {
          status: 'known',
          value: 'Note a pretend watering rota.',
        },
      },
    ]);
    expect(model.completeness).toBe('complete');
    expect(model.catalogNoteStatus).toBe('ok');
    expect(model.absentPack.shape).toEqual({ status: 'unknown', value: null });
  });

  it('keeps missing manifest and skill descriptions in explicit unknown states', async () => {
    await withFixtureCopy(async (root) => {
      const skillPath = path.join(
        root,
        'catalog',
        'example-minimal',
        '.apm',
        'skills',
        'simple-note',
        'SKILL.md',
      );
      const skillSource = await readFile(skillPath, 'utf8');
      await writeFile(
        skillPath,
        skillSource.replace('description: Make one pretend note.\n', ''),
        'utf8',
      );

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const minimal = model.cards.find(
        (card) =>
          card.name.status === 'known' && card.name.value === 'example-minimal',
      )!;

      expect(minimal.description).toEqual({ status: 'unknown', value: null });
      expect(minimal.version).toEqual({ status: 'known', value: '0.1.0' });
      expect(minimal.skills).toEqual([
        {
          name: { status: 'known', value: 'simple-note' },
          description: { status: 'unknown', value: null },
        },
      ]);
    });
  });

  it('marks a missing manifest source unknown while retaining the declared pack', async () => {
    await withFixtureCopy(async (root) => {
      await rm(path.join(root, 'catalog', 'example-garden', 'apm.yml'));

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find((card) => card.name.status === 'unknown');

      expect(garden).toMatchObject({
        name: { status: 'unknown', value: null },
        version: { status: 'unknown', value: null },
        source: { status: 'unknown', value: null },
      });
      expect(model.completeness).toBe('partial');
      expect(model.cards).toHaveLength(4);
    });
  });

  it('marks an unreadable manifest source unknown', async () => {
    await withFixtureCopy(async (root) => {
      const manifestPath = path.join(
        root,
        'catalog',
        'example-garden',
        'apm.yml',
      );
      await rm(manifestPath);
      await mkdir(manifestPath);

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find((card) => card.name.status === 'unknown');

      expect(garden?.source).toEqual({ status: 'unknown', value: null });
      expect(model.completeness).toBe('partial');
    });
  });

  it('records a readable non-object manifest as invalid but keeps its verified path', async () => {
    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'example-garden', 'apm.yml'),
        '- not a manifest mapping\n',
        'utf8',
      );

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find(
        (card) => card.source.value === 'catalog/example-garden/apm.yml',
      )!;

      expect(garden.source).toEqual({
        status: 'known',
        value: 'catalog/example-garden/apm.yml',
      });
      expect(model.completeness).toBe('partial');
    });
  });

  it('keeps a missing pack name unknown', async () => {
    await withFixtureCopy(async (root) => {
      const manifestPath = path.join(
        root,
        'catalog',
        'example-garden',
        'apm.yml',
      );
      await writeFile(
        manifestPath,
        'version: 1.2.0\ndescription: Invented fixture description.\n',
        'utf8',
      );

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find(
        (card) => card.source.value === 'catalog/example-garden/apm.yml',
      )!;
      expect(garden.name).toEqual({ status: 'unknown', value: null });
      expect(garden.version).toEqual({ status: 'known', value: '1.2.0' });
      expect(model.completeness).toBe('partial');
    });
  });

  it('keeps a missing pack version unknown', async () => {
    await withFixtureCopy(async (root) => {
      const manifestPath = path.join(
        root,
        'catalog',
        'example-garden',
        'apm.yml',
      );
      await writeFile(
        manifestPath,
        'name: example-garden\ndescription: Invented fixture description.\n',
        'utf8',
      );

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find(
        (card) =>
          card.name.status === 'known' && card.name.value === 'example-garden',
      )!;
      expect(garden.version).toEqual({ status: 'unknown', value: null });
      expect(model.completeness).toBe('partial');
    });
  });

  it('keeps a missing skill name unknown', async () => {
    await withFixtureCopy(async (root) => {
      const skillPath = path.join(
        root,
        'catalog',
        'example-garden',
        '.apm',
        'skills',
        'bed-planning',
        'SKILL.md',
      );
      const skillSource = await readFile(skillPath, 'utf8');
      await writeFile(
        skillPath,
        skillSource.replace('name: bed-planning\n', ''),
        'utf8',
      );

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find(
        (card) =>
          card.name.status === 'known' && card.name.value === 'example-garden',
      )!;
      expect(garden.name).toEqual({ status: 'known', value: 'example-garden' });
      expect(garden.version).toEqual({ status: 'known', value: '1.2.0' });
      expect(garden.skills[0].name).toEqual({ status: 'unknown', value: null });
      expect(model.completeness).toBe('partial');
    });
  });

  it('keeps missing permission wording unknown rather than inventing a placeholder', async () => {
    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const supplied = JSON.parse(await readFile(suppliedPath, 'utf8'));
      supplied.lossCategoriesFromAudit.categories =
        supplied.lossCategoriesFromAudit.categories.filter(
          (category: { id: string }) => category.id !== 'permission-model',
        );
      await writeFile(suppliedPath, JSON.stringify(supplied), 'utf8');

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.cards[0].permissionHonestyPlaceholder).toEqual({
        status: 'unknown',
        value: null,
      });
      expect(model.suppliedDataStatus).toBe('ok');
      expect(model.suppliedDataSections.lossCategories).toBe('ok');
    });

    await withFixtureCopy(async (root) => {
      const suppliedPath = path.join(root, 'supplied-data.json');
      const supplied = JSON.parse(await readFile(suppliedPath, 'utf8'));
      supplied.lossCategoriesFromAudit.categories = null;
      await writeFile(suppliedPath, JSON.stringify(supplied), 'utf8');

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.cards[0].permissionHonestyPlaceholder).toEqual({
        status: 'unknown',
        value: null,
      });
      expect(model.suppliedDataStatus).toBe('invalid');
      expect(model.suppliedDataSections.lossCategories).toBe('invalid');
      expect(model.completeness).toBe('partial');
    });
  });

  it('marks an isolated degraded catalog note as partial', async () => {
    for (const noteStatus of ['missing', 'invalid'] as const) {
      await withFixtureCopy(async (root) => {
        const notePath = path.join(root, 'catalog-note.json');
        if (noteStatus === 'missing') {
          await rm(notePath);
        } else {
          await writeFile(notePath, '{invalid json', 'utf8');
        }

        const model = buildPackCatalogModel(
          await readPackDiscoveryReportFromFixtureRoot(root),
        );
        expect(model.catalogStatus).toBe('ok');
        expect(model.catalogNoteStatus).toBe(noteStatus);
        expect(model.absentPack.status).toBe('unknown');
        expect(model.completeness).toBe('partial');
      });
    }
  });

  it('rejects catalog notes with missing or non-boolean absent-pack presence', async () => {
    for (const presentValue of ['missing', 'false'] as const) {
      await withFixtureCopy(async (root) => {
        const notePath = path.join(root, 'catalog-note.json');
        const note = JSON.parse(await readFile(notePath, 'utf8'));
        if (presentValue === 'missing') {
          delete note.absentPack.present;
        } else {
          note.absentPack.present = 'false';
        }
        await writeFile(notePath, JSON.stringify(note), 'utf8');

        const report = await readPackDiscoveryReportFromFixtureRoot(root);
        const model = buildPackCatalogModel(report);
        expect(report.catalogNoteStatus).toBe('invalid');
        expect(model.catalogNoteStatus).toBe('invalid');
        expect(model.absentPack).toMatchObject({
          status: 'unknown',
          present: null,
        });
        expect(model.completeness).toBe('partial');
      });
    }
  });

  it('keeps a valid catalog note when absent-pack shape is blank or missing', async () => {
    for (const shapeValue of ['blank', 'missing'] as const) {
      await withFixtureCopy(async (root) => {
        const notePath = path.join(root, 'catalog-note.json');
        const note = JSON.parse(await readFile(notePath, 'utf8'));
        if (shapeValue === 'blank') {
          note.absentPack.shape = ' \t ';
        } else {
          delete note.absentPack.shape;
        }
        await writeFile(notePath, JSON.stringify(note), 'utf8');

        const model = buildPackCatalogModel(
          await readPackDiscoveryReportFromFixtureRoot(root),
        );
        expect(model.catalogNoteStatus).toBe('ok');
        expect(model.absentPack).toMatchObject({
          status: 'absent/unknown',
          present: false,
          shape: { status: 'unknown', value: null },
          note: { status: 'known' },
        });
        expect(model.completeness).toBe('partial');
      });
    }
  });

  it('distinguishes skills enumeration failure, empty, and absent directories', async () => {
    await withFixtureCopy(async (root) => {
      const skillsPath = path.join(
        root,
        'catalog',
        'example-garden',
        '.apm',
        'skills',
      );
      await rm(skillsPath, { recursive: true });
      await writeFile(skillsPath, 'not a directory', 'utf8');

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find(
        (card) =>
          card.name.status === 'known' && card.name.value === 'example-garden',
      )!;
      expect(garden.skillsDirectoryStatus).toBe('not-a-directory');
      expect(garden.skills).toEqual([]);
      expect(model.completeness).toBe('partial');
    });

    await withFixtureCopy(async (root) => {
      const skillsPath = path.join(
        root,
        'catalog',
        'example-garden',
        '.apm',
        'skills',
      );
      await rm(skillsPath, { recursive: true });
      await mkdir(skillsPath);

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find(
        (card) =>
          card.name.status === 'known' && card.name.value === 'example-garden',
      )!;
      expect(garden.skillsDirectoryStatus).toBe('readable');
      expect(garden.skills).toEqual([]);
      expect(model.completeness).toBe('complete');
    });

    await withFixtureCopy(async (root) => {
      const skillsPath = path.join(
        root,
        'catalog',
        'example-garden',
        '.apm',
        'skills',
      );
      await rm(skillsPath, { recursive: true });

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find(
        (card) =>
          card.name.status === 'known' && card.name.value === 'example-garden',
      )!;
      expect(garden.skillsDirectoryStatus).toBe('absent');
      expect(garden.skills).toEqual([]);
      expect(model.completeness).toBe('complete');
    });
  });

  it('marks permission-restricted skills directories unreadable when the platform enforces it', async (context) => {
    if (process.platform === 'win32') {
      context.skip(
        'This platform does not enforce the fixture directory mode.',
      );
    }
    await withFixtureCopy(async (root) => {
      const skillsPath = path.join(
        root,
        'catalog',
        'example-garden',
        '.apm',
        'skills',
      );
      await chmod(skillsPath, 0);
      try {
        let readable = true;
        try {
          await readdir(skillsPath);
        } catch {
          readable = false;
        }
        if (readable) {
          context.skip(
            'The current user can still inspect mode-restricted directories.',
          );
        }

        const model = buildPackCatalogModel(
          await readPackDiscoveryReportFromFixtureRoot(root),
        );
        const garden = model.cards.find(
          (card) =>
            card.name.status === 'known' &&
            card.name.value === 'example-garden',
        )!;
        expect(garden.skillsDirectoryStatus).toBe('unreadable');
        expect(model.completeness).toBe('partial');
      } finally {
        await chmod(skillsPath, 0o700);
      }
    });
  });

  it('treats a dangling skills-directory symlink as a failure where symlinks are supported', async (context) => {
    if (process.platform === 'win32') {
      context.skip(
        'This platform may require elevated permission to create directory links.',
      );
    }
    await withFixtureCopy(async (root) => {
      const skillsPath = path.join(
        root,
        'catalog',
        'example-garden',
        '.apm',
        'skills',
      );
      const missingTarget = path.join(root, 'catalog', 'not-present');
      await rm(skillsPath, { recursive: true });
      try {
        await symlink(missingTarget, skillsPath, 'dir');
      } catch (error) {
        const code =
          typeof error === 'object' && error !== null && 'code' in error
            ? (error as NodeJS.ErrnoException).code
            : undefined;
        if (
          code === 'EPERM' ||
          code === 'EACCES' ||
          code === 'ENOSYS' ||
          code === 'ENOTSUP'
        ) {
          context.skip('This platform does not allow the fixture link.');
        }
        throw error;
      }

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      const garden = model.cards.find(
        (card) =>
          card.name.status === 'known' && card.name.value === 'example-garden',
      )!;
      expect(garden.skillsDirectoryStatus).toBe('unreadable');
      expect(model.completeness).toBe('partial');
    });
  });

  it('carries root issues and marks partial and empty results honestly', async () => {
    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'apm.yml'),
        [
          'name: example-catalog',
          'version: "1"',
          'dependencies:',
          '  - name: example-garden',
          '    path: example-garden',
          '  - name: missing-example',
          '    path: missing-example',
          '',
        ].join('\n'),
        'utf8',
      );

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.catalogStatus).toBe('ok');
      expect(model.completeness).toBe('partial');
      expect(model.cards).toHaveLength(1);
      expect(model.rootIssues).toEqual([
        {
          index: 1,
          root: 'catalog/missing-example',
          status: 'missing',
        },
      ]);
    });

    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'apm.yml'),
        [
          'name: example-catalog',
          'version: "1"',
          'dependencies:',
          '  - name: missing-example',
          '    path: missing-example',
          '',
        ].join('\n'),
        'utf8',
      );

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.catalogStatus).toBe('ok');
      expect(model.completeness).toBe('partial');
      expect(model.cards).toEqual([]);
      expect(model.rootIssues).toHaveLength(1);
    });
  });

  it('treats blank and zero-dependency empty catalogs as unknown completeness', async () => {
    await withFixtureCopy(async (root) => {
      await writeFile(path.join(root, 'catalog', 'apm.yml'), ' \t \n', 'utf8');
      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.catalogStatus).toBe('empty');
      expect(model.completeness).toBe('unknown');
      expect(model.cards).toEqual([]);
    });

    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'apm.yml'),
        ['name: example-catalog', 'version: "1"', 'dependencies: []', ''].join(
          '\n',
        ),
        'utf8',
      );
      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.catalogStatus).toBe('empty');
      expect(model.completeness).toBe('unknown');
      expect(model.cards).toEqual([]);
    });
  });

  it('keeps unreadable and syntax-invalid catalog manifests unknown', async () => {
    await withFixtureCopy(async (root) => {
      const catalogManifest = path.join(root, 'catalog', 'apm.yml');
      await rm(catalogManifest);
      await mkdir(catalogManifest);
      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.catalogStatus).toBe('unreadable');
      expect(model.completeness).toBe('unknown');
    });

    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'apm.yml'),
        'dependencies: [',
        'utf8',
      );
      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.catalogStatus).toBe('invalid');
      expect(model.completeness).toBe('unknown');
    });
  });

  it('carries dependency and catalog status detail without changing discovery status', async () => {
    await withFixtureCopy(async (root) => {
      await writeFile(
        path.join(root, 'catalog', 'apm.yml'),
        [
          'name: example-catalog',
          'version: "1"',
          'dependencies:',
          '  - name: example-garden',
          '    path: example-garden',
          '  - malformed-entry',
          '',
        ].join('\n'),
        'utf8',
      );
      await writeFile(
        path.join(root, 'catalog-note.json'),
        '{invalid json',
        'utf8',
      );

      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.catalogStatus).toBe('invalid');
      expect(model.completeness).toBe('partial');
      expect(model.dependencyIssues).toHaveLength(1);
      expect(model.catalogNoteStatus).toBe('invalid');
      expect(model.absentPack.status).toBe('unknown');
    });

    await withFixtureCopy(async (root) => {
      await rm(path.join(root, 'catalog', 'apm.yml'));
      const model = buildPackCatalogModel(
        await readPackDiscoveryReportFromFixtureRoot(root),
      );
      expect(model.catalogStatus).toBe('missing');
      expect(model.completeness).toBe('unknown');
      expect(model.cards).toEqual([]);
    });
  });

  it('turns blank present values and blank roots into explicit unknowns', async () => {
    const report = await readPackDiscoveryReport();
    const firstPack = report.packs[0];
    const blankPack = {
      ...firstPack,
      root: ' \t ',
      manifestPath: '  ',
      manifestName: { status: 'present' as const, value: ' \t ' },
      version: { status: 'present' as const, value: '  ' },
      description: { status: 'present' as const, value: ' ' },
      skills: firstPack.skills.map((skill, index) =>
        index === 0
          ? {
              ...skill,
              name: { status: 'present' as const, value: ' ' },
              description: { status: 'present' as const, value: '\t' },
            }
          : skill,
      ),
      losses: firstPack.losses.map((loss) =>
        loss.categoryId === 'permission-model'
          ? { ...loss, description: ' \t ' }
          : loss,
      ),
    };
    const model = buildPackCatalogModel({ ...report, packs: [blankPack] });
    const card = model.cards[0];

    expect(card.name).toEqual({ status: 'unknown', value: null });
    expect(card.version).toEqual({ status: 'unknown', value: null });
    expect(card.description).toEqual({ status: 'unknown', value: null });
    expect(card.skills[0]).toEqual({
      name: { status: 'unknown', value: null },
      description: { status: 'unknown', value: null },
    });
    expect(card.source).toEqual({ status: 'unknown', value: null });
    expect(card.permissionHonestyPlaceholder).toEqual({
      status: 'unknown',
      value: null,
    });
    expect(card.source.value).not.toBe('/apm.yml');

    const unverifiedReport = {
      ...report,
      packs: [
        {
          ...firstPack,
          manifestStatus: 'missing' as const,
          manifestPath: 'catalog/example-garden/apm.yml',
        },
      ],
    };
    expect(buildPackCatalogModel(unverifiedReport).cards[0].source).toEqual({
      status: 'unknown',
      value: null,
    });
  });

  it('does not mark a valid manifest complete without an exact verified path', async () => {
    const report = await readPackDiscoveryReport();
    const firstPack = report.packs[0];
    for (const manifestPath of [null, ' \t ']) {
      const model = buildPackCatalogModel({
        ...report,
        packs: [
          {
            ...firstPack,
            manifestStatus: 'valid',
            manifestPath,
          },
        ],
      });
      expect(model.cards[0].source).toEqual({ status: 'unknown', value: null });
      expect(model.completeness).toBe('partial');
    }

    const paddedPathModel = buildPackCatalogModel({
      ...report,
      packs: [
        {
          ...firstPack,
          manifestPath: ' catalog/example-garden/apm.yml ',
        },
      ],
    });
    expect(paddedPathModel.cards[0].source).toEqual({
      status: 'unknown',
      value: null,
    });
    expect(paddedPathModel.completeness).toBe('partial');
  });

  it('keeps missing catalog status unknown even when root issues exist', async () => {
    const report = await readPackDiscoveryReport();
    const issue = {
      index: 0,
      root: 'catalog/example-garden',
      status: 'missing' as const,
    };
    const missingStatusModel = buildPackCatalogModel({
      ...report,
      catalogStatus: 'missing',
      rootIssues: [issue],
    });
    const absentStatusModel = buildPackCatalogModel({
      ...report,
      catalogStatus: undefined as never,
      rootIssues: [issue],
    });
    expect(missingStatusModel.completeness).toBe('unknown');
    expect(absentStatusModel.completeness).toBe('unknown');
  });

  it('keeps blank absent-pack shape and note explicitly unknown', async () => {
    const report = await readPackDiscoveryReport();
    const model = buildPackCatalogModel({
      ...report,
      absentCatalogPack: {
        ...report.absentCatalogPack,
        shape: ' \t ',
        note: '  ',
      },
    });

    expect(model.absentPack).toEqual({
      status: 'absent/unknown',
      present: false,
      shape: { status: 'unknown', value: null },
      note: { status: 'unknown', value: null },
    });
    expect(model.completeness).toBe('partial');

    const paddedUnknownShapeModel = buildPackCatalogModel({
      ...report,
      absentCatalogPack: {
        ...report.absentCatalogPack,
        shape: ' unknown ',
      },
    });
    expect(paddedUnknownShapeModel.absentPack.shape).toEqual({
      status: 'unknown',
      value: null,
    });
    expect(paddedUnknownShapeModel.completeness).toBe('complete');

    const malformedPresenceModel = buildPackCatalogModel({
      ...report,
      absentCatalogPack: {
        ...report.absentCatalogPack,
        present: 'false' as never,
      },
    });
    expect(malformedPresenceModel.absentPack).toMatchObject({
      status: 'unknown',
      present: null,
    });
    expect(malformedPresenceModel.completeness).toBe('partial');

    const mismatchedStatusModel = buildPackCatalogModel({
      ...report,
      absentCatalogPack: {
        ...report.absentCatalogPack,
        present: true,
        status: 'absent/unknown',
      },
    });
    expect(mismatchedStatusModel.absentPack).toMatchObject({
      status: 'unknown',
      present: null,
    });
    expect(mismatchedStatusModel.completeness).toBe('partial');
  });

  it('requires an allowlisted skills-directory status for completeness', async () => {
    const report = await readPackDiscoveryReport();
    const firstPack = report.packs[0];
    for (const skillsDirectoryStatus of [undefined, 'unexpected'] as const) {
      const model = buildPackCatalogModel({
        ...report,
        packs: [
          {
            ...firstPack,
            skillsDirectoryStatus: skillsDirectoryStatus as never,
          },
        ],
      });
      expect(model.completeness).toBe('partial');
    }

    const unreadableModel = buildPackCatalogModel({
      ...report,
      packs: [
        {
          ...firstPack,
          skillsDirectoryStatus: 'unreadable',
        },
      ],
    });
    expect(unreadableModel.completeness).toBe('partial');
  });

  it('keeps absent and note metadata out of the card list', async () => {
    const report = await readPackDiscoveryReport();
    const model = buildPackCatalogModel(report);

    expect(model.cards.map((card) => card.name)).toEqual(
      report.packs.map((pack) =>
        pack.manifestName.status === 'present'
          ? { status: 'known', value: pack.manifestName.value }
          : { status: 'unknown', value: null },
      ),
    );
    expect(model.cards).toHaveLength(report.packs.length);
    expect(
      model.cards.some(
        (card) => card.name.status === 'known' && card.name.value === 'note',
      ),
    ).toBe(false);
    expect(model.absentPack).toMatchObject({
      status: 'absent/unknown',
      present: false,
      shape: { status: 'unknown', value: null },
    });
  });
});
