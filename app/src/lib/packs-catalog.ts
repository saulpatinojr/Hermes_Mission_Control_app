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
  completeness: 'complete' | 'partial' | 'unknown';
  cards: PackCatalogCard[];
  absentPack: PackDiscoveryReport['absentCatalogPack'];
  rootIssues: PackDiscoveryReport['rootIssues'];
  dependencyIssues: PackDiscoveryReport['dependencyIssues'];
  suppliedDataStatus: PackDiscoveryReport['suppliedDataStatus'];
  suppliedDataSections: PackDiscoveryReport['suppliedDataSections'];
  catalogNoteStatus: PackDiscoveryReport['catalogNoteStatus'];
};

function knownOrUnknown(value: {
  status: 'present' | 'unknown';
  value: string | null;
}): CatalogValue<string> {
  return value.status === 'present'
    ? textOrUnknown(value.value)
    : { status: 'unknown', value: null };
}

function textOrUnknown(value: string | null | undefined): CatalogValue<string> {
  return typeof value === 'string' && value.trim()
    ? { status: 'known', value: value.trim() }
    : { status: 'unknown', value: null };
}

function verifiedManifestSource(pack: PackDiscoveryReport['packs'][number]): CatalogValue<string> {
  if (pack.manifestStatus === 'missing' || pack.manifestStatus === 'unreadable') {
    return { status: 'unknown', value: null };
  }
  return textOrUnknown(pack.manifestPath);
}

/**
 * Builds plain card data from verified discovery output only.
 * Source is the relative manifest path in the supplied synthetic catalog.
 * Permission wording is copied from supplied audit data; it is not an
 * enforcement claim.
 */
export function buildPackCatalogModel(report: PackDiscoveryReport): PackCatalogModel {
  // Complete means every declared root and required pack/skill identity was
  // available. Optional descriptions may remain explicitly unknown.
  const hasPartialResults = report.rootIssues.length > 0
    || report.dependencyIssues.length > 0
    || report.packs.some((pack) =>
      pack.manifestStatus !== 'valid'
      || knownOrUnknown(pack.manifestName).status !== 'known'
      || knownOrUnknown(pack.version).status !== 'known'
      || pack.skills.some((skill) => knownOrUnknown(skill.name).status !== 'known'));
  const completeness = hasPartialResults
    ? 'partial'
    : report.catalogStatus === 'ok' || report.catalogStatus === 'empty'
      ? 'complete'
      : 'unknown';

  return {
    catalogStatus: report.catalogStatus,
    completeness,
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
        source: verifiedManifestSource(pack),
        permissionIntent: pack.permissionIntent,
        permissionHonestyPlaceholder: textOrUnknown(permissionCategory?.description),
      };
    }),
    // The discovery result carries the absent-catalog note separately. It is
    // deliberately not converted into a card or a guessed pack identity.
    absentPack: report.absentCatalogPack,
    rootIssues: report.rootIssues,
    dependencyIssues: report.dependencyIssues,
    suppliedDataStatus: report.suppliedDataStatus,
    suppliedDataSections: report.suppliedDataSections,
    catalogNoteStatus: report.catalogNoteStatus,
  };
}

export async function readPackCatalogModel(): Promise<PackCatalogModel> {
  return buildPackCatalogModel(await readPackDiscoveryReport());
}
