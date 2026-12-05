import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/lyrics.dart';
import '../../providers/playback_provider.dart';

class LyricsView extends StatelessWidget {
  const LyricsView({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Selector<PlaybackProvider, ({bool isLoadingLyrics, LyricsData? lyrics})>(
      selector: (_, playback) => (
        isLoadingLyrics: playback.isLoadingLyrics,
        lyrics: playback.lyrics,
      ),
      builder: (context, state, _) {
        if (state.isLoadingLyrics) {
          return const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Fetching lyrics...'),
              ],
            ),
          );
        }

        final lyrics = state.lyrics;
        if (lyrics == null || lyrics.isEmpty) {
          return Center(
            child: Padding(
              padding: EdgeInsets.fromLTRB(24, 24, 24, 24 + bottomInset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lyrics_outlined,
                    size: 64,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.45),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'No lyrics available',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Synced or plain lyrics could not be found for this track.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        if (!lyrics.isSynced) {
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(24, 24, 24, 36 + bottomInset),
            child: Text(
              lyrics.plainLyrics ?? '',
              style: theme.textTheme.titleMedium?.copyWith(
                height: 1.8,
                color: colorScheme.onSurface.withValues(alpha: 0.88),
              ),
              textAlign: TextAlign.center,
            ),
          );
        }

        return _SyncedLyricsView(
          lyrics: lyrics,
          playback: context.read<PlaybackProvider>(),
          disableAnimations: disableAnimations,
          bottomInset: bottomInset,
        );
      },
    );
  }
}

class _SyncedLyricsView extends StatefulWidget {
  final LyricsData lyrics;
  final PlaybackProvider playback;
  final bool disableAnimations;
  final double bottomInset;

  const _SyncedLyricsView({
    required this.lyrics,
    required this.playback,
    required this.disableAnimations,
    required this.bottomInset,
  });

  @override
  State<_SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<_SyncedLyricsView> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<int> _activeIndexNotifier = ValueNotifier<int>(0);
  ValueListenable<Duration>? _positionListenable;
  int _lastScrolledIndex = -1;
  List<GlobalKey> _lineKeys = const [];

  @override
  void initState() {
    super.initState();
    _initKeys();
    _attachPositionListener();
  }

  @override
  void didUpdateWidget(covariant _SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.lyrics, widget.lyrics) ||
        _lineKeys.length != widget.lyrics.syncedLyrics.length) {
      _initKeys();
    }
    if (!identical(oldWidget.playback, widget.playback)) {
      _detachPositionListener();
      _attachPositionListener();
    } else {
      _syncActiveIndexFromListenable();
    }
  }

  @override
  void dispose() {
    _detachPositionListener();
    _activeIndexNotifier.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _initKeys() {
    _lastScrolledIndex = -1;
    _lineKeys = List<GlobalKey>.generate(
      widget.lyrics.syncedLyrics.length,
      (_) => GlobalKey(),
    );
  }

  void _attachPositionListener() {
    _positionListenable = PlaybackProvider.positionListenableOf(widget.playback);
    _positionListenable?.addListener(_syncActiveIndexFromListenable);
    _syncActiveIndexFromListenable();
  }

  void _detachPositionListener() {
    _positionListenable?.removeListener(_syncActiveIndexFromListenable);
    _positionListenable = null;
  }

  int _computeActiveIndex(Duration pos) {
    final lines = widget.lyrics.syncedLyrics;
    if (lines.isEmpty) return -1;
    final currentMs = pos.inMilliseconds;
    for (int i = lines.length - 1; i >= 0; i--) {
      if (currentMs >= lines[i].timeMs) {
        return i;
      }
    }
    return 0;
  }

  void _syncActiveIndexFromListenable() {
    final listenable = _positionListenable;
    if (listenable == null) return;
    final nextIndex = _computeActiveIndex(listenable.value);
    if (_activeIndexNotifier.value != nextIndex) {
      _activeIndexNotifier.value = nextIndex;
      _scheduleScrollTo(nextIndex);
    }
  }

  void _scheduleScrollTo(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _scrollToActive(index, disableAnimations: widget.disableAnimations);
      }
    });
  }

  void _scrollToActive(int index, {required bool disableAnimations}) {
    if (index == _lastScrolledIndex || index < 0 || index >= _lineKeys.length) {
      return;
    }
    final targetContext = _lineKeys[index].currentContext;
    if (targetContext == null) return;
    _lastScrolledIndex = index;

    Scrollable.ensureVisible(
      targetContext,
      alignment: 0.36,
      duration: disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _buildSyncedList(BuildContext context, {int? mockActiveIndex}) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final lines = widget.lyrics.syncedLyrics;

    if (mockActiveIndex != null) {
      if (_activeIndexNotifier.value != mockActiveIndex) {
        _activeIndexNotifier.value = mockActiveIndex;
      }
      _scheduleScrollTo(mockActiveIndex);
    } else if (_lastScrolledIndex == -1) {
      _scheduleScrollTo(_activeIndexNotifier.value);
    }

    // Synced lyrics in non-lazy Column so ensureVisible works accurately across any seek jump
    return SingleChildScrollView(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(20, 16, 20, 48 + widget.bottomInset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 12),
            child: Text(
              'Tap any line to seek',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.78),
              ),
            ),
          ),
          ...List.generate(lines.length, (index) {
            final line = lines[index];
            return KeyedSubtree(
              key: _lineKeys[index],
              child: InkWell(
                onTap: () => widget.playback.seek(Duration(milliseconds: line.timeMs)),
                borderRadius: BorderRadius.circular(12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 10.0,
                      horizontal: 8.0,
                    ),
                    child: ValueListenableBuilder<int>(
                      valueListenable: _activeIndexNotifier,
                      child: Text(
                        line.text,
                        textAlign: TextAlign.start,
                      ),
                      builder: (_, activeIndex, textChild) {
                        final isActive = index == activeIndex;
                        return AnimatedDefaultTextStyle(
                          duration: widget.disableAnimations
                              ? Duration.zero
                              : const Duration(milliseconds: 200),
                          curve: Curves.easeOutCubic,
                          style: (theme.textTheme.titleLarge ?? const TextStyle())
                              .copyWith(
                            fontSize: isActive ? 22 : 17,
                            height: 1.35,
                            fontWeight:
                                isActive ? FontWeight.w700 : FontWeight.w500,
                            color: isActive
                                ? colorScheme.primary
                                : colorScheme.onSurfaceVariant
                                    .withValues(alpha: 0.78),
                          ),
                          child: textChild!,
                        );
                      },
                    ),
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_positionListenable != null) {
      return _buildSyncedList(context);
    }

    // Fallback for test mocks implementing PlaybackProvider without Expando ValueNotifier
    return Selector<PlaybackProvider, int>(
      selector: (_, p) => p.activeLyricIndex,
      builder: (ctx, activeIndex, _) => _buildSyncedList(
        ctx,
        mockActiveIndex: activeIndex,
      ),
    );
  }
}
