const PUBLIC_STATIC_ASSET_EXTENSIONS = new Set([
  'avif',
  'css',
  'gif',
  'ico',
  'jpeg',
  'jpg',
  'js',
  'map',
  'png',
  'svg',
  'txt',
  'webmanifest',
  'webp',
  'woff',
  'woff2',
]);

export function isPublicStaticAssetPath(pathname: string): boolean {
  const segments = pathname.split('/').filter(Boolean);
  const finalSegment = segments[segments.length - 1] ?? '';
  const filenameParts = finalSegment.split('.');
  const extension = filenameParts.length > 1
    ? filenameParts[filenameParts.length - 1].toLowerCase()
    : null;
  return extension !== null
    && extension !== undefined
    && PUBLIC_STATIC_ASSET_EXTENSIONS.has(extension);
}
