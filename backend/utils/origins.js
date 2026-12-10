
// CORS helper. Supports comma-separated origins and
// one-label wildcards such as https://*.vercel.app.

function parseOrigins(value) {
  return String(value || '')
    .split(',')
    .map((origin) => origin.trim().replace(/\/$/, ''))
    .filter(Boolean);
}

function matchesWildcardOrigin(pattern, origin) {
  const marker = '://*';
  const markerIndex = pattern.indexOf(marker);

  if (markerIndex === -1) return false;

  const prefix = pattern.slice(0, markerIndex + 3);
  const suffix = pattern.slice(markerIndex + marker.length);

  if (!origin.startsWith(prefix) || !origin.endsWith(suffix)) {
    return false;
  }

  const subdomain = origin.slice(prefix.length, origin.length - suffix.length);

  // Match exactly one valid subdomain label.
  return (
    subdomain.length > 0 &&
    !subdomain.includes('.') &&
    /^[A-Za-z0-9-]+$/.test(subdomain) &&
    !subdomain.startsWith('-') &&
    !subdomain.endsWith('-')
  );
}

function buildOriginMatcher(list) {
  const exact = new Set();
  const patterns = [];

  for (const entry of list) {
    if (entry.includes('*')) {
      patterns.push(entry);
    } else {
      exact.add(entry);
    }
  }

  return (origin) =>
    exact.has(origin) ||
    patterns.some((pattern) => matchesWildcardOrigin(pattern, origin));
}

module.exports = { parseOrigins, buildOriginMatcher };
