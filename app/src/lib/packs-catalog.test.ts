import {
  cp, mkdtemp, readFile, rm, writeFile,
} from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  readPackDiscoveryReport,
  readPackDiscoveryReportFromFixtureRoot,
} from './packs-discovery';
import { buildPackCatalogModel, readPackCatalogModel } from './packs-catalog';

const FIXTURE_ROOT = fileURLToPath(new URL('./packs-fixtures/', import.meta.url));

async function withFixtureCopy<T>(run: (root: string) => Promise<T>): Promise<T> {
  const temporaryParent = await mkdtemp(path.join(process.cwd(), 'packs-catalog-fixture-'));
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
      (card) => card.name.status === 'known' && card.name.value === 'example-garden',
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
        description: { status: 'known', value: 'Lay out a pretend garden bed.' },
      },
      {
        name: { status: 'known', value: 'watering-notes' },
        description: { status: 'known', value: 'Note a pretend watering rota.' },
      },
    ]);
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

      const model = buildPackCatalogModel(await readPackDiscoveryReportFromFixtureRoot(root));
      const minimal = model.cards.find(
        (card) => card.name.status === 'known' && card.name.value === 'example-minimal',
      )!;

      expect(minimal.description).toEqual({ status: 'unknown', value: null });
      expect(minimal.version).toEqual({ status: 'known', value: '0.1.0' });
      expect(minimal.skills).toEqual([{
        name: { status: 'known', value: 'simple-note' },
        description: { status: 'unknown', value: null },
      }]);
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

      const model = buildPackCatalogModel(await readPackDiscoveryReportFromFixtureRoot(root));
      expect(model.cards[0].permissionHonestyPlaceholder)
        .toEqual({ status: 'unknown', value: null });
    });
  });

  it('keeps absent and note metadata out of the card list', async () => {
    const report = await readPackDiscoveryReport();
    const model = buildPackCatalogModel(report);

    expect(model.cards.map((card) => card.name)).toEqual(
      report.packs.map((pack) => (
        pack.manifestName.status === 'present'
          ? { status: 'known', value: pack.manifestName.value }
          : { status: 'unknown', value: null }
      )),
    );
    expect(model.cards).toHaveLength(report.packs.length);
    expect(model.cards.some((card) => (
      card.name.status === 'known' && card.name.value === 'note'
    ))).toBe(false);
    expect(model.absentPack).toMatchObject({
      status: 'absent/unknown',
      present: false,
      shape: 'unknown',
    });
  });
});
