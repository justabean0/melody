import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/library_provider.dart';
import '../../providers/playback_provider.dart';
import '../../services/download_service.dart';
import '../components/playlist_download_banner.dart';
import '../components/playlist_transfer_dialogs.dart';
import '../components/song_tile.dart';

class LikedSongsScreen extends StatefulWidget {
  final DownloadService? downloadService;

  const LikedSongsScreen({
    super.key,
    this.downloadService,
  });

  @override
  State<LikedSongsScreen> createState() => _LikedSongsScreenState();
}

class _LikedSongsScreenState extends State<LikedSongsScreen> {
  static const String _bulkDownloadLabel = 'Favourite Songs';
  final ValueNotifier<String?> _openSwipeRowId = ValueNotifier<String?>(null);
  late DownloadService _downloadService;

  @override
  void initState() {
    super.initState();
    _downloadService = widget.downloadService ?? DownloadService();
  }

  @override
  void didUpdateWidget(covariant LikedSongsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.downloadService != oldWidget.downloadService) {
      _downloadService = widget.downloadService ?? DownloadService();
    }
  }

  @override
  void dispose() {
    _openSwipeRowId.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    final playback = context.read<PlaybackProvider>();
    final liked = library.likedSongs;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    const double bottomPadding = 24.0;

    return ListenableBuilder(
      listenable: _downloadService,
      builder: (context, _) {
        final downloadedCount =
            liked.where(_downloadService.isSongDownloaded).length;
        final allDownloaded =
            liked.isNotEmpty && downloadedCount == liked.length;
        final isThisBulkDownloading =
            _downloadService.isBulkDownloading &&
                _downloadService.bulkLabel == _bulkDownloadLabel;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 4,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Favourite Songs',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onSurface,
                  ),
                ),
                Text(
                  '${liked.length} ${liked.length == 1 ? 'song' : 'songs'}'
                  '${downloadedCount > 0 ? ' • $downloadedCount offline' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            actions: [
              if (liked.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: FilledButton.tonalIcon(
                    key: const Key('liked_songs_play_all_button'),
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                    label: const Text('Play All'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    onPressed: () {
                      if (playback.isShuffle) {
                        playback.toggleShuffle();
                      }
                      playback.playSong(
                        liked.first,
                        contextQueue: liked,
                        startIndex: 0,
                      );
                    },
                  ),
                ),
              PopupMenuButton<String>(
                key: const Key('liked_songs_menu_button'),
                tooltip: 'Favourite Songs options',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onSelected: (value) {
                  if (value == 'download_all') {
                    triggerBulkPlaylistDownload(
                      context,
                      downloadService: _downloadService,
                      songs: liked,
                      label: _bulkDownloadLabel,
                      displayName: 'Favourite Songs',
                    );
                  } else if (value == 'cancel_download') {
                    _downloadService.cancelBulkDownload();
                  } else if (value == 'export') {
                    PlaylistTransferUi.showExportPlaylistSheet(
                      context,
                      playlistTitle: 'Favourite Songs',
                      songs: liked,
                    );
                  }
                },
                itemBuilder: (_) => [
                  if (liked.isNotEmpty)
                    if (isThisBulkDownloading)
                      const PopupMenuItem(
                        key: Key('liked_songs_cancel_download_menu_item'),
                        value: 'cancel_download',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.cancel_outlined, size: 20),
                            SizedBox(width: 12),
                            Flexible(
                              child: Text(
                                'Cancel Download',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      PopupMenuItem(
                        key: const Key('liked_songs_download_all_menu_item'),
                        value: 'download_all',
                        enabled: !allDownloaded && !_downloadService.isBulkDownloading,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              allDownloaded
                                  ? Icons.download_done_rounded
                                  : Icons.download_rounded,
                              color: allDownloaded ? colorScheme.primary : null,
                              size: 20,
                            ),
                            const SizedBox(width: 12),
                            Flexible(
                              child: Text(
                                allDownloaded ? 'All Downloaded' : 'Download All',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                  const PopupMenuItem(
                    value: 'export',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.file_upload_outlined, size: 20),
                        SizedBox(width: 12),
                        Flexible(
                          child: Text(
                            'Export Playlist',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Column(
              children: [
                PlaylistDownloadBanner(
                  downloadService: _downloadService,
                  label: _bulkDownloadLabel,
                ),
                Expanded(
                  child: liked.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(
                              24,
                              24,
                              24,
                              bottomPadding,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 68,
                                  height: 68,
                                  decoration: BoxDecoration(
                                    color: colorScheme.primaryContainer
                                        .withValues(alpha: 0.6),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.favorite_border_rounded,
                                    size: 32,
                                    color: colorScheme.onPrimaryContainer,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'No favourite songs yet',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: colorScheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Tap the heart icon on any track to save it to your Favourite Songs.',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(
                            0,
                            8,
                            0,
                            bottomPadding,
                          ),
                          itemCount: liked.length,
                          itemBuilder: (_, index) {
                            final song = liked[index];
                            return SwipeToRevealDelete(
                              key: ValueKey('liked_swipe_${song.id}'),
                              rowId: song.id,
                              openRowId: _openSwipeRowId,
                              backgroundColor: colorScheme.surface,
                              deleteTooltip: 'Remove from Favourite Songs',
                              onDelete: () => library.toggleLike(song),
                              child: SongTile(
                                song: song,
                                contextQueue: liked,
                                index: index,
                                showDownloadAction: true,
                                downloadService: _downloadService,
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
