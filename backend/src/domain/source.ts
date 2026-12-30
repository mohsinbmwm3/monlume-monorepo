/** Source provenance shared across financial records. */
export const SOURCE_TYPES = ['manual', 'imported', 'verified', 'estimated'] as const;
export type SourceType = (typeof SOURCE_TYPES)[number];
