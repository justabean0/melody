import 'package:flutter/material.dart';
import '../../models/song.dart';
import '../../services/download_service.dart';

/// Executes a bulk download for [songs] with user-facing Material 3 SnackBar feedback.
Future<void> triggerBulkPlaylistDownload(
  BuildContext context, {
  required DownloadService downloadService,
  required List<Song> songs,
  required String label,
  required String displayName,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (songs.isEmpty) {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text('"$displayName" has no tracks to download.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    return;
  }

  if (downloadService.isBulkDownloading) {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(
        content: Text('A playlist download is already in progress.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    return;
  }

  final pendingCount = songs
      .where(
        (s) =>
            s.id.trim().isNotEmpty &&
            !s.isLocal &&
            !s.hasLocalSource &&
            !downloadService.isSongDownloaded(s),
      )
      .map((s) => s.id)
      .toSet()
      .length;

  if (pendingCount == 0) {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text('All tracks in "$displayName" are already offline.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    return;
  }

  final result = await downloadService.downloadSongs(
    songs,
    label: label,
  );

  if (!context.mounted) return;
  final activeMessenger = ScaffoldMessenger.maybeOf(context);
  activeMessenger?.hideCurrentSnackBar();

  final String message;
  if (result.cancelled) {
    message = result.downloaded > 0
        ? 'Download cancelled (${result.downloaded} saved).'
        : 'Download cancelled.';
  } else if (result.downloaded == 0 && result.failed == 0) {
    message = 'All tracks in "$displayName" are already offline.';
  } else if (result.failed == 0) {
    message =
        'Downloaded ${result.downloaded} ${result.downloaded == 1 ? 'song' : 'songs'} from "$displayName".';
  } else {
    message =
        'Downloaded ${result.downloaded} ${result.downloaded == 1 ? 'song' : 'songs'} (${result.failed} failed).';
  }

  activeMessenger?.showSnackBar(
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

/// Restrained Material 3 progress banner shown while bulk playlist download runs.
class PlaylistDownloadBanner extends StatelessWidget {
  final DownloadService downloadService;
  final String label;

  const PlaylistDownloadBanner({
    super.key,
    required this.downloadService,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: downloadService,
      builder: (context, _) {
        if (!downloadService.isBulkDownloading ||
            downloadService.bulkLabel != label ||
            downloadService.bulkTotalCount <= 0) {
          return const SizedBox.shrink();
        }

        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final completed = downloadService.bulkCompletedCount;
        final total = downloadService.bulkTotalCount;
        final progress = (completed / total).clamp(0.0, 1.0);

        return Container(
          key: const Key('playlist_bulk_download_banner'),
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.downloading_rounded,
                    size: 18,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Downloading $completed of $total ${total == 1 ? 'song' : 'songs'}…',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const Key('playlist_bulk_download_cancel_button'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onPressed: downloadService.cancelBulkDownload,
                    child: const Text('Cancel'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
