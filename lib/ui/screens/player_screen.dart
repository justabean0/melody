import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:provider/provider.dart';
import '../../models/song.dart';
import '../../providers/playback_provider.dart';
import '../../providers/library_provider.dart';
import '../../providers/theme_provider.dart';
import '../../services/audio_service.dart';
import '../../services/download_service.dart';
import '../../services/innertube_service.dart';
import '../../utils/thumbnail_utils.dart';
import '../components/lyrics_view.dart';
import '../components/song_tile.dart';
import 'artist_detail_screen.dart';

class PlayerScreen extends StatefulWidget {
  final DownloadService? downloadService;

  const PlayerScreen({super.key, this.downloadService});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late DownloadService _downloadService;
  PageController? _artworkPageController;
  bool _isProgrammaticPageSync = false;
  int _programmaticSyncSeq = 0;
  int _lastSyncedQueueIndex = -1;
  List<String> _lastSyncedQueueIds = const [];
  String? _activeSongId;
  double _playbackSpeed = 1.0;
  bool _isResolvingArtist = false;
  ColorScheme? _adaptiveScheme;
  String? _adaptiveRequestKey;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _downloadService = widget.downloadService ?? DownloadService();
    _playbackSpeed = PlaybackProvider.speedOf(context.read<PlaybackProvider>());
  }

  @override
  void didUpdateWidget(covariant PlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.downloadService != oldWidget.downloadService) {
      _downloadService = widget.downloadService ?? DownloadService();
    }
  }

  @override
  void dispose() {
    _artworkPageController?.dispose();
    _tabController.dispose();
    super.dispose();
  }

  String _formatDuration(Duration d) {
    final minutes = d.inMinutes;
    final seconds = d.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  List<String> _splitArtistNames(String displayArtist) {
    return displayArtist
        .split(',')
        .map((a) => a.trim())
        .where((a) => a.isNotEmpty)
        .toList();
  }

  Future<void> _onArtistTapped(
    Song song,
    String displayArtist,
    List<String> artistNames,
  ) async {
    if (artistNames.isEmpty ||
        displayArtist.toLowerCase() == 'unknown artist' ||
        displayArtist.toLowerCase() == 'unknown') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Artist details unavailable for this track.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    if (artistNames.length == 1) {
      await _openArtistDetail(
        artistNames.first,
        songId: song.id,
        artistId: song.artistId,
      );
      return;
    }

    await _showArtistPickerSheet(context, song, artistNames);
  }

  Future<void> _showArtistPickerSheet(
    BuildContext context,
    Song song,
    List<String> artistNames,
  ) async {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  'Artists',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              ...artistNames.asMap().entries.map((entry) {
                final index = entry.key;
                final name = entry.value;
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  minTileHeight: 52,
                  leading: CircleAvatar(
                    backgroundColor: colorScheme.surfaceContainerHigh,
                    child: Icon(
                      Icons.person_outline_rounded,
                      color: colorScheme.primary,
                    ),
                  ),
                  title: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _openArtistDetail(
                      name,
                      songId: song.id,
                      artistId: index == 0 ? song.artistId : null,
                    );
                  },
                );
              }),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openArtistDetail(
    String artistName, {
    required String songId,
    String? artistId,
  }) async {
    final directId = artistId?.trim();
    if (directId != null && directId.isNotEmpty) {
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ArtistDetailScreen(
            browseId: directId,
            name: artistName,
          ),
        ),
      );
      return;
    }

    if (_isResolvingArtist) return;
    setState(() => _isResolvingArtist = true);

    Artist? resolved;
    try {
      resolved = await InnerTubeService.resolveArtistByName(artistName);
    } catch (_) {
      resolved = null;
    }

    if (!mounted) return;
    setState(() => _isResolvingArtist = false);

    if (_activeSongId != songId) return;

    if (resolved != null && resolved.browseId.isNotEmpty) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ArtistDetailScreen(
            browseId: resolved!.browseId,
            name: resolved.name.isNotEmpty ? resolved.name : artistName,
            thumbnailUrl: resolved.thumbnailUrl,
          ),
        ),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Could not load artist page for $artistName.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _handleDownloadTap(BuildContext context, Song song) async {
    if (song.isLocal || song.hasLocalSource) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved on device: ${song.title}'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final current = _downloadService.stateFor(song.id);
    if (current.status == DownloadStatus.downloading) {
      return;
    }
    if (current.status == DownloadStatus.downloaded ||
        _downloadService.isSongDownloaded(song)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Already downloaded: ${song.title}'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final result = await _downloadService.downloadSong(song);
    if (!context.mounted) return;

    if (result.status == DownloadStatus.downloaded) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Downloaded "${song.title}"'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } else if (result.status == DownloadStatus.failed) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Download failed for "${song.title}"'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Offline downloads will be available soon.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  ThemeProvider? _maybeWatchThemeProvider(BuildContext context) {
    try {
      return Provider.of<ThemeProvider>(context);
    } on ProviderNotFoundException {
      return null;
    }
  }

  void _syncAdaptiveTint({
    required Song song,
    required ThemeProvider? themeProvider,
    required ColorScheme baseScheme,
  }) {
    if (themeProvider == null || !themeProvider.adaptivePlayerTint) {
      _adaptiveRequestKey = null;
      _adaptiveScheme = null;
      return;
    }

    final key =
        '${song.id}|${song.thumbnailUrl}|${baseScheme.brightness.name}|${themeProvider.surfaceStyle.name}|${ThemeProvider.argb32(themeProvider.accentColor)}';
    if (_adaptiveRequestKey == key) return;
    _adaptiveRequestKey = key;
    _adaptiveScheme = null;

    themeProvider
        .resolveAdaptivePlayerScheme(
      thumbnailUrl: song.thumbnailUrl,
      baseScheme: baseScheme,
    )
        .then((resolved) {
      if (!mounted || _adaptiveRequestKey != key) return;
      if (resolved != null) {
        setState(() => _adaptiveScheme = resolved);
      }
    });
  }

  bool _sameQueueIds(List<Song> a, List<Song> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  void _showQueueBottomSheet(BuildContext context, ThemeData sheetTheme) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: sheetTheme.colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        final colorScheme = sheetTheme.colorScheme;
        return Theme(
          data: sheetTheme,
          child: Selector<PlaybackProvider,
              ({Song? currentSong, int currentIndex, List<Song> queue})>(
            selector: (_, p) => (
              currentSong: p.currentSong,
              currentIndex: p.currentIndex,
              queue: p.queue,
            ),
            shouldRebuild: (prev, next) =>
                prev.currentSong?.id != next.currentSong?.id ||
                prev.currentIndex != next.currentIndex ||
                !_sameQueueIds(prev.queue, next.queue),
            builder: (selCtx, state, _) {
              final playback = selCtx.read<PlaybackProvider>();
              return DraggableScrollableSheet(
                initialChildSize: 0.65,
                minChildSize: 0.4,
                maxChildSize: 0.92,
                expand: false,
                builder: (_, scrollController) => _buildQueueView(
                  selCtx,
                  playback,
                  state.currentSong,
                  state.queue,
                  state.currentIndex,
                  sheetTheme,
                  colorScheme,
                  controller: scrollController,
                ),
              );
            },
          ),
        );
      },
    );
  }

  static bool _songMetadataChanged(Song? a, Song? b) {
    if (identical(a, b)) return false;
    if (a == null || b == null) return true;
    return a.id != b.id ||
        a.title != b.title ||
        a.artist != b.artist ||
        a.artistId != b.artistId ||
        a.thumbnailUrl != b.thumbnailUrl ||
        a.duration != b.duration ||
        a.localUri != b.localUri;
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = _maybeWatchThemeProvider(context);
    final baseTheme = Theme.of(context);
    final baseScheme = baseTheme.colorScheme;
    final playback = context.read<PlaybackProvider>();

    return Selector<PlaybackProvider, Song?>(
      selector: (_, p) => p.currentSong,
      shouldRebuild: _songMetadataChanged,
      builder: (context, song, _) {
        if (song != null && song.id != _activeSongId) {
          _activeSongId = song.id;
          _isResolvingArtist = false;
        }

        if (song == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('No song playing')),
          );
        }

        _syncAdaptiveTint(
          song: song,
          themeProvider: themeProvider,
          baseScheme: baseScheme,
        );

        final hasAdaptiveTint = (themeProvider?.adaptivePlayerTint ?? false) &&
            _adaptiveScheme != null;
        final ColorScheme colorScheme =
            hasAdaptiveTint ? _adaptiveScheme! : baseScheme;
        final surfaceStyle =
            themeProvider?.surfaceStyle ?? ThemeSurfaceStyle.oledBlack;
        final ThemeData theme = hasAdaptiveTint
            ? ThemeProvider.buildThemeData(
                colorScheme,
                surfaceStyle: surfaceStyle,
              )
            : baseTheme;
        final useAmbientWash = hasAdaptiveTint &&
            surfaceStyle != ThemeSurfaceStyle.highContrast;

        return Theme(
          data: theme,
          child: Builder(
            builder: (playerCtx) => Scaffold(
              appBar: AppBar(
                leadingWidth: 52,
                titleSpacing: 0,
                centerTitle: true,
                leading: IconButton(
                  tooltip: 'Minimize player',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
                  onPressed: () => Navigator.of(playerCtx).pop(),
                ),
                title: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 240),
                  child: SizedBox(
                    width: double.infinity,
                    child: TabBar(
                      controller: _tabController,
                      isScrollable: false,
                      indicatorSize: TabBarIndicatorSize.tab,
                      dividerColor: Colors.transparent,
                      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                      indicator: UnderlineTabIndicator(
                        borderSide: BorderSide(
                          color: colorScheme.primary,
                          width: 2.5,
                        ),
                        borderRadius: BorderRadius.circular(2),
                      ),
                      labelColor: colorScheme.onSurface,
                      unselectedLabelColor: colorScheme.onSurfaceVariant,
                      labelStyle: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      unselectedLabelStyle: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                      tabs: const [
                        Tab(
                          child: SizedBox(
                            width: double.infinity,
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('Now Playing', maxLines: 1),
                              ),
                            ),
                          ),
                        ),
                        Tab(
                          child: SizedBox(
                            width: double.infinity,
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('Lyrics', maxLines: 1),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                actions: const [
                  SizedBox(width: 52),
                ],
              ),
              body: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: useAmbientWash
                      ? LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0.0, 0.72],
                          colors: [
                            Color.lerp(
                              colorScheme.surface,
                              colorScheme.surfaceContainerHigh,
                              0.55,
                            )!,
                            colorScheme.surface,
                          ],
                        )
                      : null,
                ),
                child: SafeArea(
                  top: false,
                  bottom: true,
                  child: TabBarView(
                    controller: _tabController,
                    physics: const NeverScrollableScrollPhysics(),
                    children: [
                      _buildPlayerView(
                        playerCtx,
                        song,
                        playback,
                        theme,
                        colorScheme,
                      ),
                      const LyricsView(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPlayerView(
    BuildContext context,
    Song song,
    PlaybackProvider playback,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final cleanedArtist = InnerTubeService.cleanArtistText(song.artist);
    final displayArtist =
        cleanedArtist.isNotEmpty ? cleanedArtist : 'Unknown Artist';
    final artistNames = _splitArtistNames(displayArtist);
    final activeSpeed = (PlaybackProvider.speedOf(playback) - 1.0).abs() > 0.01
        ? PlaybackProvider.speedOf(playback)
        : _playbackSpeed;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isLandscapeTwoPane = constraints.maxWidth > 540 &&
            constraints.maxWidth > constraints.maxHeight;

        if (isLandscapeTwoPane) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28.0, vertical: 12.0),
            child: Row(
              key: const Key('player_landscape_two_pane'),
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  flex: 46,
                  child: Center(
                    child: _buildArtworkCard(song, colorScheme),
                  ),
                ),
                const SizedBox(width: 28),
                Expanded(
                  flex: 54,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildTrackHeaderAndActions(
                              context: context,
                              song: song,
                              displayArtist: displayArtist,
                              artistNames: artistNames,
                              activeSpeed: activeSpeed,
                              playback: playback,
                              theme: theme,
                              colorScheme: colorScheme,
                            ),
                            const SizedBox(height: 6),
                            _PlayerSeekBarSection(
                              song: song,
                              theme: theme,
                              colorScheme: colorScheme,
                              formatDuration: _formatDuration,
                            ),
                            const SizedBox(height: 8),
                            _PlayerTransportControls(colorScheme: colorScheme),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        final double maxArtWidth = math.max(0.0, constraints.maxWidth - 48.0);
        final double maxArtHeight = math.max(0.0, constraints.maxHeight * 0.48);
        final double artSide = math.min(maxArtWidth, maxArtHeight);
        final double topPadding =
            (constraints.maxHeight * 0.04).clamp(24.0, 36.0);
        final double headerToSeekGap =
            (constraints.maxHeight * 0.018).clamp(6.0, 18.0);
        final double seekToTransportGap =
            (constraints.maxHeight * 0.03).clamp(12.0, 28.0);
        final double bottomMargin =
            (constraints.maxHeight * 0.064).clamp(40.0, 56.0);

        return SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(height: topPadding),

                    // Swipeable Album Cover Artwork Carousel
                    _buildArtworkCarousel(
                      context: context,
                      song: song,
                      playback: playback,
                      colorScheme: colorScheme,
                      height: artSide,
                    ),

                    const SizedBox(height: 16),
                  ],
                ),

                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildTrackHeaderAndActions(
                        context: context,
                        song: song,
                        displayArtist: displayArtist,
                        artistNames: artistNames,
                        activeSpeed: activeSpeed,
                        playback: playback,
                        theme: theme,
                        colorScheme: colorScheme,
                      ),

                      SizedBox(height: headerToSeekGap),

                      _PlayerSeekBarSection(
                        song: song,
                        theme: theme,
                        colorScheme: colorScheme,
                        formatDuration: _formatDuration,
                      ),

                      SizedBox(height: seekToTransportGap),

                      _PlayerTransportControls(colorScheme: colorScheme),

                      SizedBox(height: bottomMargin),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildArtworkCarousel({
    required BuildContext context,
    required Song song,
    required PlaybackProvider playback,
    required ColorScheme colorScheme,
    required double height,
  }) {
    return Selector<PlaybackProvider, ({List<Song> queue, int currentIndex})>(
      selector: (_, p) => (queue: p.queue, currentIndex: p.currentIndex),
      shouldRebuild: (prev, next) =>
          prev.currentIndex != next.currentIndex ||
          !_sameQueueIds(prev.queue, next.queue),
      builder: (ctx, state, _) {
        final items = state.queue.isNotEmpty ? state.queue : <Song>[song];
        int targetIndex = 0;
        if (state.queue.isNotEmpty &&
            state.currentIndex >= 0 &&
            state.currentIndex < state.queue.length) {
          targetIndex = state.currentIndex;
        } else {
          final foundIdx = items.indexWhere((s) => s.id == song.id);
          if (foundIdx >= 0) targetIndex = foundIdx;
        }

        _artworkPageController ??= PageController(
          viewportFraction: 1.0,
          initialPage: targetIndex,
        );

        final currentIds = items.map((s) => s.id).toList(growable: false);
        final queueChanged = currentIds.length != _lastSyncedQueueIds.length ||
            !_listEquals(currentIds, _lastSyncedQueueIds);
        final needsAttachSync = !(_artworkPageController?.hasClients ?? false);
        if (targetIndex != _lastSyncedQueueIndex || queueChanged || needsAttachSync) {
          _lastSyncedQueueIndex = targetIndex;
          _lastSyncedQueueIds = currentIds;
          final syncSeq = ++_programmaticSyncSeq;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || syncSeq != _programmaticSyncSeq) return;
            final controller = _artworkPageController;
            if (controller == null || !controller.hasClients) return;
            final currentPage = controller.page?.round();
            if (currentPage == targetIndex) return;
            _isProgrammaticPageSync = true;
            final distance =
                currentPage != null ? (currentPage - targetIndex).abs() : 0;
            if (!needsAttachSync &&
                distance <= 1 &&
                !MediaQuery.disableAnimationsOf(context)) {
              controller
                  .animateToPage(
                    targetIndex,
                    duration: const Duration(milliseconds: 280),
                    curve: Curves.easeOutCubic,
                  )
                  .whenComplete(() {
                if (syncSeq == _programmaticSyncSeq) {
                  _isProgrammaticPageSync = false;
                }
              });
            } else {
              controller.jumpToPage(targetIndex);
              _isProgrammaticPageSync = false;
            }
          });
        }

        return SizedBox(
          height: height,
          child: PageView.builder(
            key: const Key('player_artwork_pageview'),
            controller: _artworkPageController,
            clipBehavior: Clip.none,
            itemCount: items.length,
            onPageChanged: (newIndex) {
              if (_isProgrammaticPageSync) return;
              if (newIndex == targetIndex) return;
              if (newIndex < 0 || newIndex >= items.length) return;
              _lastSyncedQueueIndex = newIndex;
              PlaybackProvider.jumpToQueueIndex(playback, newIndex);
            },
            itemBuilder: (_, index) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24.0),
                child: Center(
                  child: SizedBox.square(
                    dimension: height,
                    child: _buildArtworkCard(items[index], colorScheme),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Widget _buildArtworkCard(Song song, ColorScheme colorScheme) {
    return AspectRatio(
      aspectRatio: 1.0,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: colorScheme.primary.withAlpha(40),
              blurRadius: 32,
              spreadRadius: 4,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: song.hasRemoteThumbnail
              ? LayoutBuilder(
                  builder: (ctx, constraints) {
                    final side = constraints.biggest.shortestSide.isFinite &&
                            constraints.biggest.shortestSide > 0
                        ? constraints.biggest.shortestSide
                        : MediaQuery.sizeOf(ctx).width * 0.85;
                    final memCachePx = ThumbnailUtils.memCacheDimension(ctx, side);
                    return CachedNetworkImage(
                      imageUrl: ThumbnailUtils.upgradeUrl(
                        song.thumbnailUrl,
                        size: 1080,
                      ),
                      memCacheWidth: memCachePx,
                      memCacheHeight: memCachePx,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => Container(
                        color: colorScheme.surfaceContainerHighest,
                      ),
                      errorWidget: (_, __, ___) => Container(
                        color: colorScheme.surfaceContainerHighest,
                        child: Icon(
                          Icons.music_note_rounded,
                          size: 80,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    );
                  },
                )
              : Container(
                  color: colorScheme.surfaceContainerHighest,
                  child: Center(
                    child: Icon(
                      Icons.music_note_rounded,
                      size: 80,
                      color: colorScheme.primary,
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildTrackHeaderAndActions({
    required BuildContext context,
    required Song song,
    required String displayArtist,
    required List<String> artistNames,
    required double activeSpeed,
    required PlaybackProvider playback,
    required ThemeData theme,
    required ColorScheme colorScheme,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Left-aligned Song Title
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            song.title,
            textAlign: TextAlign.start,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 25,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: colorScheme.onSurface,
              letterSpacing: -0.2,
            ),
          ),
        ),

        const SizedBox(height: 2),

        // Tappable left-aligned Artist + 4 borderless theme-colored icon actions
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Semantics(
                button: true,
                label: 'Open artist $displayArtist',
                child: InkWell(
                  key: const Key('player_artist_button'),
                  onTap: _isResolvingArtist
                      ? null
                      : () => _onArtistTapped(
                            song,
                            displayArtist,
                            artistNames,
                          ),
                  borderRadius: BorderRadius.circular(8),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              displayArtist,
                              textAlign: TextAlign.start,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w500,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (_isResolvingArtist) ...[
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: colorScheme.primary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            _PlayerActionIconsRow(
              song: song,
              playbackSpeed: activeSpeed,
              downloadService: _downloadService,
              colorScheme: colorScheme,
              onSpeedSelected: (speed) {
                PlaybackProvider.rememberSpeed(playback, speed);
                setState(() => _playbackSpeed = speed);
                playback.setPlaybackSpeed(speed);
              },
              onOpenQueue: () => _showQueueBottomSheet(context, theme),
              onDownloadPressed: () => _handleDownloadTap(context, song),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildQueueView(
    BuildContext context,
    PlaybackProvider playback,
    Song? currentSong,
    List<Song> queue,
    int currentIdx,
    ThemeData theme,
    ColorScheme colorScheme, {
    ScrollController? controller,
  }) {

    final upcoming = (currentIdx >= 0 && currentIdx + 1 < queue.length)
        ? queue.sublist(currentIdx + 1)
        : <Song>[];

    return ListView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(16.0, 4.0, 16.0, 32.0),
      children: [
        if (currentSong != null) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 4.0),
            child: Text(
              'Now Playing',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Container(
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer.withAlpha(50),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: colorScheme.primary.withAlpha(70),
                width: 1.5,
              ),
            ),
            child: SongTile(song: currentSong),
          ),
          const SizedBox(height: 20),
        ],
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4.0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  upcoming.isNotEmpty
                      ? 'Up Next (${upcoming.length} ${upcoming.length == 1 ? 'track' : 'tracks'})'
                      : 'Up Next',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (upcoming.isNotEmpty) ...[
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: playback.clearQueue,
                  icon: const Icon(Icons.clear_all, size: 18),
                  label: const Text('Clear Queue'),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 8),
        if (upcoming.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40.0),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.queue_music,
                    size: 48,
                    color: colorScheme.onSurfaceVariant.withAlpha(90),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'No upcoming songs in queue',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Tap ⋮ on any track and select\n"Play Next" or "Add to Queue".',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant.withAlpha(160),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          ReorderableListView.builder(
            key: const Key('player_queue_reorderable_list'),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: upcoming.length,
            proxyDecorator: (child, index, animation) {
              return Material(
                color: colorScheme.surfaceContainerHigh,
                elevation: 4,
                borderRadius: BorderRadius.circular(14),
                child: child,
              );
            },
            onReorder: (oldUpcomingIdx, newUpcomingIdx) {
              var adjusted = newUpcomingIdx;
              if (adjusted > oldUpcomingIdx) {
                adjusted -= 1;
              }
              if (adjusted == oldUpcomingIdx) return;
              PlaybackProvider.reorderQueue(
                playback,
                currentIdx + 1 + oldUpcomingIdx,
                currentIdx + 1 + adjusted,
              );
            },
            itemBuilder: (itemCtx, upcomingIndex) {
              final song = upcoming[upcomingIndex];
              final actualQueueIndex = currentIdx + 1 + upcomingIndex;
              final isUserQueued = PlaybackProvider.isUserQueued(playback, song.id);
              final isAutoplay =
                  !isUserQueued && PlaybackProvider.isAutoplayQueued(playback, song.id);
              final badgeLabel =
                  isUserQueued ? 'Queued' : (isAutoplay ? 'Autoplay' : null);

              return Dismissible(
                key: ValueKey('queue_${song.id}_$actualQueueIndex'),
                direction: DismissDirection.endToStart,
                background: Container(
                  decoration: BoxDecoration(
                    color: colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  child: Icon(
                    Icons.delete_outline_rounded,
                    color: colorScheme.onErrorContainer,
                  ),
                ),
                onDismissed: (_) {
                  playback.removeFromQueue(actualQueueIndex);
                  if (context.mounted) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(
                        content: Text('Removed "${song.title}" from queue'),
                        duration: const Duration(seconds: 2),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                },
                child: Row(
                  children: [
                    ReorderableDragStartListener(
                      index: upcomingIndex,
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: Icon(
                            Icons.drag_handle_rounded,
                            size: 20,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: SongTile(
                        song: song,
                        index: actualQueueIndex,
                        contextQueue: queue,
                        badgeLabel: badgeLabel,
                        badgeHighlighted: isUserQueued,
                        contentPadding: const EdgeInsets.fromLTRB(0, 2, 4, 2),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

class _PlayerSeekBarSection extends StatefulWidget {
  final Song song;
  final ThemeData theme;
  final ColorScheme colorScheme;
  final String Function(Duration) formatDuration;

  const _PlayerSeekBarSection({
    required this.song,
    required this.theme,
    required this.colorScheme,
    required this.formatDuration,
  });

  @override
  State<_PlayerSeekBarSection> createState() => _PlayerSeekBarSectionState();
}

class _PlayerSeekBarSectionState extends State<_PlayerSeekBarSection> {
  double _dragValue = -1.0;
  double? _pendingSeekValue;
  int _seekSeq = 0;

  @override
  void didUpdateWidget(covariant _PlayerSeekBarSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.id != widget.song.id) {
      _dragValue = -1.0;
      _pendingSeekValue = null;
      _seekSeq++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final timeStyle = widget.theme.textTheme.bodySmall?.copyWith(
      color: widget.colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return Selector<PlaybackProvider, ({Duration duration, bool isLoading})>(
      selector: (_, p) => (duration: p.duration, isLoading: p.isLoading),
      builder: (context, state, _) {
        final accurateDuration = state.duration > Duration.zero
            ? state.duration
            : Duration(seconds: widget.song.duration);
        final totalDuration = accurateDuration.inMilliseconds.toDouble();
        final maxDuration = totalDuration > 0 ? totalDuration : 1.0;

        return PlaybackPositionBuilder(
          builder: (ctx, position, bufferedPosition) {
            final overridePos = _dragValue >= 0.0 ? _dragValue : _pendingSeekValue;
            final currentPos = overridePos != null
                ? overridePos.clamp(0.0, maxDuration)
                : (state.isLoading
                    ? 0.0
                    : position.inMilliseconds
                        .toDouble()
                        .clamp(0.0, maxDuration));
            final double? bufferedTrack =
                (!state.isLoading && totalDuration > 0 && bufferedPosition > Duration.zero)
                    ? bufferedPosition.inMilliseconds
                        .toDouble()
                        .clamp(0.0, maxDuration)
                    : null;

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SliderTheme(
                  data: SliderTheme.of(ctx).copyWith(
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.0),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 14.0),
                    trackHeight: 4.0,
                  ),
                  child: Slider(
                    value: currentPos,
                    secondaryTrackValue: bufferedTrack,
                    min: 0.0,
                    max: maxDuration,
                    onChanged: (val) {
                      setState(() {
                        _dragValue = val;
                        _pendingSeekValue = null;
                      });
                    },
                    onChangeEnd: (val) {
                      final seq = ++_seekSeq;
                      setState(() {
                        _pendingSeekValue = val;
                        _dragValue = -1.0;
                      });
                      ctx
                          .read<PlaybackProvider>()
                          .seek(Duration(milliseconds: val.toInt()))
                          .whenComplete(() {
                        if (mounted && seq == _seekSeq && _pendingSeekValue != null) {
                          setState(() {
                            _pendingSeekValue = null;
                          });
                        }
                      });
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        widget.formatDuration(
                          overridePos != null
                              ? Duration(milliseconds: overridePos.toInt())
                              : (state.isLoading ? Duration.zero : position),
                        ),
                        style: timeStyle,
                      ),
                      Text(
                        widget.formatDuration(accurateDuration),
                        style: timeStyle,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _PlayerTransportControls extends StatelessWidget {
  final ColorScheme colorScheme;

  const _PlayerTransportControls({required this.colorScheme});

  @override
  Widget build(BuildContext context) {
    return Selector<PlaybackProvider,
        ({bool isPlaying, bool isLoading, bool isShuffle, MelodyLoopMode loopMode})>(
      selector: (_, p) => (
        isPlaying: p.isPlaying,
        isLoading: p.isLoading,
        isShuffle: p.isShuffle,
        loopMode: p.loopMode,
      ),
      builder: (context, state, _) {
        final playback = context.read<PlaybackProvider>();
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              tooltip: 'Shuffle',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(
                Icons.shuffle_rounded,
                color: state.isShuffle
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
              onPressed: playback.toggleShuffle,
            ),
            IconButton(
              tooltip: 'Previous track',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.skip_previous_rounded, size: 38),
              onPressed: playback.playPrevious,
            ),
            Container(
              decoration: BoxDecoration(
                color: colorScheme.primary,
                shape: BoxShape.circle,
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (state.isLoading)
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.all(6.0),
                        child: IgnorePointer(
                          child: CircularProgressIndicator(
                            strokeWidth: 3,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              colorScheme.onPrimary.withAlpha(200),
                            ),
                          ),
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: state.isPlaying ? 'Pause' : 'Play',
                    iconSize: 44,
                    icon: Icon(
                      state.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      color: colorScheme.onPrimary,
                    ),
                    onPressed: playback.togglePlayPause,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Next track',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.skip_next_rounded, size: 38),
              onPressed: playback.playNext,
            ),
            IconButton(
              tooltip: 'Repeat mode',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(
                state.loopMode == MelodyLoopMode.one
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
                color: state.loopMode != MelodyLoopMode.off
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
              onPressed: playback.cycleLoopMode,
            ),
          ],
        );
      },
    );
  }
}

class _PlayerActionIconsRow extends StatelessWidget {
  final Song song;
  final double playbackSpeed;
  final DownloadService downloadService;
  final ColorScheme colorScheme;
  final ValueChanged<double> onSpeedSelected;
  final VoidCallback onOpenQueue;
  final VoidCallback onDownloadPressed;

  const _PlayerActionIconsRow({
    required this.song,
    required this.playbackSpeed,
    required this.downloadService,
    required this.colorScheme,
    required this.onSpeedSelected,
    required this.onOpenQueue,
    required this.onDownloadPressed,
  });

  ButtonStyle _compactBorderlessStyle() {
    return IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: EdgeInsets.zero,
      minimumSize: const Size(44, 48),
      fixedSize: const Size(44, 48),
    );
  }

  String _formatSpeedBadge(double speed) {
    if ((speed - speed.roundToDouble()).abs() < 0.01) {
      return '${speed.round()}×';
    }
    final tenths = speed * 10;
    if ((tenths - tenths.roundToDouble()).abs() < 0.01) {
      return '${speed.toStringAsFixed(1)}×';
    }
    return '${speed.toStringAsFixed(2)}×';
  }

  @override
  Widget build(BuildContext context) {
    final speedActive = (playbackSpeed - 1.0).abs() > 0.01;
    final buttonStyle = _compactBorderlessStyle();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. Speed (borderless icon-only popup trigger with compact inline rate label when != 1.0)
        PopupMenuButton<double>(
          key: const Key('player_speed_button'),
          tooltip: 'Playback Speed',
          padding: EdgeInsets.zero,
          initialValue: playbackSpeed,
          onSelected: onSpeedSelected,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 0.75, child: Text('0.75x')),
            PopupMenuItem(value: 1.0, child: Text('1.0x (Normal)')),
            PopupMenuItem(value: 1.25, child: Text('1.25x')),
            PopupMenuItem(value: 1.5, child: Text('1.5x')),
            PopupMenuItem(value: 2.0, child: Text('2.0x')),
          ],
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 48),
            child: SizedBox(
              height: 48,
              child: Center(
                child: speedActive
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.speed_rounded,
                              size: 18,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              _formatSpeedBadge(playbackSpeed),
                              maxLines: 1,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: colorScheme.primary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      )
                    : Icon(
                        Icons.speed_rounded,
                        size: 22,
                        color: colorScheme.primary,
                      ),
              ),
            ),
          ),
        ),

        // 2. Queue
        IconButton(
          key: const Key('player_queue_button'),
          tooltip: 'Queue',
          style: buttonStyle,
          icon: Icon(
            Icons.queue_music_rounded,
            size: 22,
            color: colorScheme.primary,
          ),
          onPressed: onOpenQueue,
        ),

        // 3. Download
        ListenableBuilder(
          listenable: downloadService,
          builder: (_, __) {
            final dlState = downloadService.stateFor(song.id);
            final effectiveStatus =
                (song.isLocal || song.hasLocalSource || downloadService.isSongDownloaded(song))
                    ? DownloadStatus.downloaded
                    : dlState.status;
            final Widget icon;
            final String tooltip;

            switch (effectiveStatus) {
              case DownloadStatus.downloading:
                tooltip = 'Downloading';
                icon = SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    value: dlState.progress > 0 ? dlState.progress : null,
                    strokeWidth: 2.2,
                    color: colorScheme.primary,
                  ),
                );
                break;
              case DownloadStatus.downloaded:
                tooltip = 'Downloaded';
                icon = Icon(
                  Icons.download_done_rounded,
                  size: 22,
                  color: colorScheme.primary,
                );
                break;
              case DownloadStatus.failed:
                tooltip = 'Retry download';
                icon = Icon(
                  Icons.error_outline_rounded,
                  size: 22,
                  color: colorScheme.error,
                );
                break;
              case DownloadStatus.notDownloaded:
                tooltip = 'Download';
                icon = Icon(
                  Icons.download_rounded,
                  size: 22,
                  color: colorScheme.primary,
                );
                break;
            }

            return IconButton(
              key: const Key('player_download_button'),
              tooltip: tooltip,
              style: buttonStyle,
              icon: icon,
              onPressed: onDownloadPressed,
            );
          },
        ),

        // 4. Like (scoped narrowly so toggling does not rebuild player screen)
        Selector<LibraryProvider, bool>(
          selector: (_, library) => library.isLiked(song.id),
          builder: (ctx, isLiked, _) => IconButton(
            key: const Key('player_like_button'),
            tooltip: isLiked ? 'Remove from Favorites' : 'Add to Favorites',
            style: buttonStyle,
            icon: Icon(
              isLiked ? Icons.favorite : Icons.favorite_border,
              size: 22,
              color: colorScheme.primary,
            ),
            onPressed: () => ctx.read<LibraryProvider>().toggleLike(song),
          ),
        ),
      ],
    );
  }
}
