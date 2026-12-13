import {
  readPackDiscoveryReport,
  type PackDiscoveryReport,
} from './packs-discovery';

export type CatalogValue<T> =
  | { status: 'known'; value: T }
  | { status: 'unknown'; value: null };

export type PackCatalogCard = {
  name: CatalogValue<string>;
  description: CatalogValue<string>;
  skills: Array<{
    name: CatalogValue<string>;
    description: CatalogValue<string>;
  }>;
  version: CatalogValue<string>;
  source: CatalogValue<string>;
  permissionIntent: 'present' | 'absent';
  permissionHonestyPlaceholder: CatalogValue<string>;
};

export type PackCatalogModel = {
  catalogStatus: PackDiscoveryReport['catalogStatus'];
  cards: PackCatalogCard[];
  absentPack: PackDiscoveryReport['absentCatalogPack'];
};

function knownOrUnknown(value: {
  status: 'present' | 'unknown';
  value: string | null;
}): CatalogValue<string> {
  return value.status === 'present' && value.value !== null
    ? { status: 'known', value: value.value }
    : { status: 'unknown', value: null };
}

function textOrUnknown(value: string | null | undefined): CatalogValue<string> {
  return typeof value === 'string' && value.trim()
    ? { status: 'known', value: value.trim() }
    : { status: 'unknown', value: null };
}

/**
 * Builds plain card data from verified discovery output only.
 * Source is the relative manifest path in the supplied synthetic catalog.
 * Permission wording is copied from supplied audit data; it is not an
 * enforcement claim.
 */
export function buildPackCatalogModel(report: PackDiscoveryReport): PackCatalogModel {
  return {
    catalogStatus: report.catalogStatus,
    cards: report.packs.map((pack) => {
      const permissionCategory = pack.losses.find(
        (loss) => loss.categoryId === 'permission-model',
      );
      return {
        name: knownOrUnknown(pack.manifestName),
        description: knownOrUnknown(pack.description),
        skills: pack.skills.map((skill) => ({
          name: knownOrUnknown(skill.name),
          description: knownOrUnknown(skill.description),
        })),
        version: knownOrUnknown(pack.version),
        source: textOrUnknown(`${pack.root}/apm.yml`),
        permissionIntent: pack.permissionIntent,
        permissionHonestyPlaceholder: textOrUnknown(permissionCategory?.description),
      };
    }),
    // The discovery result carries the absent-catalog note separately. It is
    // deliberately not converted into a card or a guessed pack identity.
    absentPack: report.absentCatalogPack,
  };
}

export async function readPackCatalogModel(): Promise<PackCatalogModel> {
  return buildPackCatalogModel(await readPackDiscoveryReport());
}
