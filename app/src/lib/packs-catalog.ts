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
  skillsDirectoryStatus:
    PackDiscoveryReport['packs'][number]['skillsDirectoryStatus'];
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
  absentPack: {
    status: PackDiscoveryReport['absentCatalogPack']['status'];
    present: boolean | null;
    shape: CatalogValue<string>;
    note: CatalogValue<string>;
  };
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
  const manifestPath = pack.manifestPath;
  if (
    pack.manifestStatus === 'missing'
    || pack.manifestStatus === 'unreadable'
    || typeof manifestPath !== 'string'
    || !manifestPath.trim()
    || manifestPath !== manifestPath.trim()
  ) {
    return { status: 'unknown', value: null };
  }
  return { status: 'known', value: manifestPath };
}

function catalogCompleteness(
  report: PackDiscoveryReport,
  hasPartialResults: boolean,
): PackCatalogModel['completeness'] {
  if (report.catalogStatus === 'ok') {
    return hasPartialResults ? 'partial' : 'complete';
  }
  if (
    report.catalogStatus === 'invalid'
    && (report.packs.length > 0
      || report.rootIssues.length > 0
      || report.dependencyIssues.length > 0)
  ) {
    return 'partial';
  }
  return 'unknown';
}

/**
 * Builds plain card data from verified discovery output only.
 * Source is the relative manifest path in the supplied synthetic catalog.
 * Permission wording is copied from supplied audit data; it is not an
 * enforcement claim.
 */
export function buildPackCatalogModel(report: PackDiscoveryReport): PackCatalogModel {
  // Complete means all source documents and declared roots were available,
  // with required pack/skill identities present. Optional descriptions may
  // remain explicitly unknown.
  const hasPartialResults = report.rootIssues.length > 0
    || report.dependencyIssues.length > 0
    || report.suppliedDataStatus !== 'ok'
    || report.catalogNoteStatus !== 'ok'
    || report.packs.some((pack) =>
      pack.manifestStatus !== 'valid'
      || verifiedManifestSource(pack).status !== 'known'
      || knownOrUnknown(pack.manifestName).status !== 'known'
      || knownOrUnknown(pack.version).status !== 'known'
      || pack.skillsDirectoryStatus === 'unreadable'
      || pack.skillsDirectoryStatus === 'not-a-directory'
      || pack.skills.some((skill) => knownOrUnknown(skill.name).status !== 'known'));

  return {
    catalogStatus: report.catalogStatus,
    completeness: catalogCompleteness(report, hasPartialResults),
    cards: report.packs.map((pack) => {
      const permissionCategory = pack.losses.find(
        (loss) => loss.categoryId === 'permission-model',
      );
      return {
        name: knownOrUnknown(pack.manifestName),
        description: knownOrUnknown(pack.description),
        skillsDirectoryStatus: pack.skillsDirectoryStatus,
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
    absentPack: {
      status: report.absentCatalogPack.status,
      present: report.absentCatalogPack.present,
      shape: report.absentCatalogPack.shape === 'unknown'
        ? { status: 'unknown', value: null }
        : textOrUnknown(report.absentCatalogPack.shape),
      note: textOrUnknown(report.absentCatalogPack.note),
    },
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
