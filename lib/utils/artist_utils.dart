const Set<String> _canonicalFavouritePlaylistTitles = {
  'liked music',
  'liked songs',
  'favourite songs',
  'favorite songs',
  'favourites',
  'favorites',
};

const Set<String> _unknownArtistTokens = {
  '<unknown>',
  'unknown',
  'unknown artist',
};

/// Normalizes semicolon- and comma-delimited artist strings into clean `, `
/// formatting, collapsing repeated separators/whitespace and deduplicating
/// exact artist tokens case-insensitively while preserving order.
String normalizeArtistString(String raw, {String fallback = ''}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return fallback;

  final parts = trimmed.split(RegExp(r'[;,]+'));
  final seen = <String>{};
  final normalized = <String>[];

  for (final part in parts) {
    final cleaned = part.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) continue;
    final key = cleaned.toLowerCase();
    if (seen.add(key)) {
      normalized.add(cleaned);
    }
  }

  if (normalized.isEmpty) return fallback;
  return normalized.join(', ');
}

/// Returns `true` when [title] refers to a canonical Liked / Favourite Songs
/// playlist that should unify into Melody's `Favourite Songs`.
bool isCanonicalFavouritePlaylistTitle(String title) {
  final normalized = title.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  if (normalized.isEmpty) return false;
  return _canonicalFavouritePlaylistTitles.contains(normalized);
}

/// Returns a normalized `title|artist` identity key for track deduplication
/// when both title and artist are meaningful; otherwise returns `null`.
String? normalizeTrackIdentityKey(String title, String artist) {
  final normTitle = title.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  if (normTitle.isEmpty || normTitle == 'unknown track') return null;

  final normArtist = normalizeArtistString(artist).toLowerCase();
  if (normArtist.isEmpty || _unknownArtistTokens.contains(normArtist)) {
    return null;
  }

  return '$normTitle|$normArtist';
}
