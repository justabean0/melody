import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/song.dart';
import '../../providers/library_provider.dart';
import '../../providers/playback_provider.dart';
import '../../services/download_service.dart';
import '../components/playlist_download_banner.dart';
import '../components/playlist_transfer_dialogs.dart';
import '../components/song_tile.dart';

class PlaylistDetailScreen extends StatefulWidget {
  final String playlistId;
  final Playlist initialPlaylist;
  final DownloadService? downloadService;

  const PlaylistDetailScreen({
    super.key,
    required this.playlistId,
    required this.initialPlaylist,
    this.downloadService,
  });

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  final ValueNotifier<String?> _openSwipeRowId = ValueNotifier<String?>(null);
  late DownloadService _downloadService;

  String get _bulkDownloadLabel => 'playlist:${widget.playlistId}';

  @override
  void initState() {
    super.initState();
    _downloadService = widget.downloadService ?? DownloadService();
  }

  @override
  void didUpdateWidget(covariant PlaylistDetailScreen oldWidget) {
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

  Future<void> _removeSong(Playlist playlist, Song song) async {
    await context
        .read<LibraryProvider>()
        .removeSongFromPlaylist(playlist.id, song.id);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text('Removed "${song.title}" from ${playlist.title}'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _confirmDeletePlaylist(
    BuildContext context,
    LibraryProvider library,
    Playlist playlist,
  ) async {
    final colorScheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete "${playlist.title}"?'),
        content: const Text(
          'This playlist and its track list will be permanently removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.error,
              foregroundColor: colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      if (_downloadService.isBulkDownloading &&
          _downloadService.bulkLabel == _bulkDownloadLabel) {
        _downloadService.cancelBulkDownload();
      }
      await library.deletePlaylist(playlist.id);
      if (context.mounted) {
        Navigator.of(context).pop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    final playback = context.read<PlaybackProvider>();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    const double bottomPadding = 24.0;

    final playlist = library.playlists
            .where((p) => p.id == widget.playlistId)
            .firstOrNull ??
        widget.initialPlaylist;
    final songs = playlist.songs;

    return ListenableBuilder(
      listenable: _downloadService,
      builder: (context, _) {
        final downloadedCount =
            songs.where(_downloadService.isSongDownloaded).length;
        final allDownloaded =
            songs.isNotEmpty && downloadedCount == songs.length;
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
                  playlist.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onSurface,
                  ),
                ),
                Text(
                  '${songs.length} ${songs.length == 1 ? 'song' : 'songs'}'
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
              if (songs.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: FilledButton.tonalIcon(
                    key: const Key('playlist_detail_play_all_button'),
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
                        songs.first,
                        contextQueue: songs,
                        startIndex: 0,
                      );
                    },
                  ),
                ),
              PopupMenuButton<String>(
                key: const Key('playlist_detail_menu_button'),
                tooltip: '${playlist.title} options',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onSelected: (value) {
                  if (value == 'download_all') {
                    triggerBulkPlaylistDownload(
                      context,
                      downloadService: _downloadService,
                      songs: songs,
                      label: _bulkDownloadLabel,
                      displayName: playlist.title,
                    );
                  } else if (value == 'cancel_download') {
                    _downloadService.cancelBulkDownload();
                  } else if (value == 'export') {
                    PlaylistTransferUi.showExportPlaylistSheet(
                      context,
                      playlistTitle: playlist.title,
                      songs: songs,
                    );
                  } else if (value == 'delete') {
                    _confirmDeletePlaylist(context, library, playlist);
                  }
                },
                itemBuilder: (_) => [
                  if (songs.isNotEmpty)
                    if (isThisBulkDownloading)
                      const PopupMenuItem(
                        key: Key('playlist_detail_cancel_download_menu_item'),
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
                        key: const Key('playlist_detail_download_all_menu_item'),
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
                    key: Key('playlist_detail_export_menu_item'),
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
                  PopupMenuItem(
                    key: const Key('playlist_detail_delete_menu_item'),
                    value: 'delete',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.delete_outline_rounded,
                          color: colorScheme.error,
                          size: 20,
                        ),
                        const SizedBox(width: 12),
                        const Flexible(
                          child: Text(
                            'Delete Playlist',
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
                  child: songs.isEmpty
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
                                    Icons.queue_music_rounded,
                                    size: 32,
                                    color: colorScheme.onPrimaryContainer,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'Playlist is empty',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: colorScheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Add songs from Search, Home, or the Player menu to build this playlist.',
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
                          itemCount: songs.length,
                          itemBuilder: (_, index) {
                            final song = songs[index];
                            return SwipeToRevealDelete(
                              key: ValueKey(
                                'playlist_swipe_${playlist.id}_${song.id}',
                              ),
                              rowId: song.id,
                              openRowId: _openSwipeRowId,
                              backgroundColor: colorScheme.surface,
                              deleteTooltip: 'Remove from playlist',
                              onDelete: () => _removeSong(playlist, song),
                              child: SongTile(
                                song: song,
                                contextQueue: songs,
                                index: index,
                                showDownloadAction: true,
                                downloadService: _downloadService,
                                removeFromPlaylistLabel: 'Remove from playlist',
                                onRemoveFromPlaylist: () =>
                                    _removeSong(playlist, song),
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
