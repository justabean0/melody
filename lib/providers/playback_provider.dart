import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/lyrics.dart';
import '../models/song.dart';
import '../services/audio_service.dart';
import '../services/lyrics_service.dart';

class PlaybackProvider extends ChangeNotifier {
  static final Expando<double> _speedByProvider =
      Expando<double>('melody_playback_speed');
  static final Expando<MelodyAudioService> _serviceByProvider =
      Expando<MelodyAudioService>('melody_playback_service');
  static final Expando<ValueNotifier<Duration>> _positionNotifierByProvider =
      Expando<ValueNotifier<Duration>>('melody_position_notifier');
  static final Expando<ValueNotifier<Duration>> _bufferedNotifierByProvider =
      Expando<ValueNotifier<Duration>>('melody_buffered_notifier');

  /// Optional test hook allowing mock PlaybackProviders to handle queue reorders.
  @visibleForTesting
  static final Expando<void Function(int oldIndex, int newIndex)>
      reorderHandlerByProvider =
      Expando<void Function(int, int)>('melody_reorder_handler');

  /// Optional test hook allowing mock PlaybackProviders to expose user-queued IDs.
  @visibleForTesting
  static final Expando<Set<String>> userQueuedIdsByProvider =
      Expando<Set<String>>('melody_user_queued_ids');

  /// Optional test hook allowing mock PlaybackProviders to expose autoplay IDs.
  @visibleForTesting
  static final Expando<Set<String>> autoplayQueuedIdsByProvider =
      Expando<Set<String>>('melody_autoplay_queued_ids');

  /// Returns the most recently applied playback speed for [provider] without
  /// adding instance getters that would break `implements PlaybackProvider` mocks.
  static double speedOf(PlaybackProvider provider) =>
      _speedByProvider[provider] ?? 1.0;

  /// Records the latest playback speed for [provider] across UI rebuilds/reopens.
  static void rememberSpeed(PlaybackProvider provider, double speed) {
    _speedByProvider[provider] = speed;
  }

  /// Reorders an upcoming queue item cleanly on [provider] without breaking mock implementations.
  static void reorderQueue(
    PlaybackProvider provider,
    int oldIndex,
    int newIndex,
  ) {
    final service = _serviceByProvider[provider];
    if (service != null) {
      service.reorderQueue(oldIndex, newIndex);
      return;
    }
    reorderHandlerByProvider[provider]?.call(oldIndex, newIndex);
  }

  /// Jumps directly to [index] in the active queue using the in-queue skip/jump path
  /// (preserving `Queued`/`Autoplay` badges and `<20s` early-skip re-seeding on next).
  static Future<void> jumpToQueueIndex(
    PlaybackProvider provider,
    int index,
  ) async {
    final service = _serviceByProvider[provider];
    if (service != null) {
      await service.jumpToQueueIndex(index);
      return;
    }
    if (index == provider.currentIndex + 1) {
      await provider.playNext();
      return;
    }
    if (index == provider.currentIndex - 1) {
      await provider.playPrevious();
      return;
    }
    if (index >= 0 && index < provider.queue.length) {
      await provider.playSong(
        provider.queue[index],
        contextQueue: provider.queue,
        startIndex: index,
      );
    }
  }

  /// Returns true if [songId] was explicitly queued by the user on [provider].
  static bool isUserQueued(PlaybackProvider provider, String songId) {
    final service = _serviceByProvider[provider];
    if (service != null) return service.isUserQueued(songId);
    return userQueuedIdsByProvider[provider]?.contains(songId) ?? false;
  }

  /// Returns true if [songId] was populated by smart autoplay on [provider].
  static bool isAutoplayQueued(PlaybackProvider provider, String songId) {
    final service = _serviceByProvider[provider];
    if (service != null) return service.isAutoplayQueued(songId);
    return autoplayQueuedIdsByProvider[provider]?.contains(songId) ?? false;
  }

  /// Returns the narrow position [ValueListenable] for real [PlaybackProvider]
  /// instances, or null for `implements PlaybackProvider` test mocks.
  static ValueListenable<Duration>? positionListenableOf(
    PlaybackProvider provider,
  ) =>
      _positionNotifierByProvider[provider];

  /// Returns the narrow buffered-position [ValueListenable] for real
  /// [PlaybackProvider] instances, or null for test mocks.
  static ValueListenable<Duration>? bufferedPositionListenableOf(
    PlaybackProvider provider,
  ) =>
      _bufferedNotifierByProvider[provider];

  final MelodyAudioService _audioService;
  final ValueNotifier<Duration> _positionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration> _bufferedPositionNotifier =
      ValueNotifier<Duration>(Duration.zero);

  Song? get currentSong => _audioService.currentSong;
  List<Song> get queue => _audioService.queue;
  int get currentIndex => _audioService.currentIndex;
  bool get isPlaying => _audioService.isPlaying;
  bool get isLoading => _audioService.isLoading;
  Duration get position => _audioService.position;
  Duration get duration => _audioService.duration;
  MelodyLoopMode get loopMode => _audioService.loopMode;
  bool get isShuffle => _audioService.isShuffle;

  LyricsData? _lyrics;
  LyricsData? get lyrics => _lyrics;
  String? _lastLyricsSongId;

  bool _isLoadingLyrics = false;
  bool get isLoadingLyrics => _isLoadingLyrics;

  bool _isDisposed = false;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<void>? _stateSub;
  StreamSubscription<Song?>? _songSub;

  PlaybackProvider({MelodyAudioService? audioService, bool restoreSession = true})
      : _audioService = audioService ?? MelodyAudioService() {
    _serviceByProvider[this] = _audioService;
    _speedByProvider[this] = _audioService.playbackSpeed;
    _positionNotifier.value = _audioService.position;
    _bufferedPositionNotifier.value = _audioService.bufferedPosition;
    _positionNotifierByProvider[this] = _positionNotifier;
    _bufferedNotifierByProvider[this] = _bufferedPositionNotifier;
    _audioService.init();

    // High-frequency position & bufferedPosition ticks update ONLY narrow ValueNotifiers;
    // they NEVER trigger notifyListeners() on PlaybackProvider.
    _posSub = _audioService.onPositionChange.listen((pos) {
      if (!_isDisposed && _positionNotifier.value != pos) {
        _positionNotifier.value = pos;
      }
    });
    _audioService.bufferedPositionListenable.addListener(_onBufferedPositionChanged);

    _stateSub = _audioService.onStateChange.listen((_) {
      if (!_isDisposed) notifyListeners();
    });

    _songSub = _audioService.onSongChange.listen((song) {
      if (!_isDisposed) _onSongChanged(song);
    });

    if (restoreSession) {
      _restoreSession();
    }
  }

  void _onBufferedPositionChanged() {
    if (_isDisposed) return;
    final buffered = _audioService.bufferedPosition;
    if (_bufferedPositionNotifier.value != buffered) {
      _bufferedPositionNotifier.value = buffered;
    }
  }

  Future<void> _restoreSession() async {
    final restored = await _audioService.restoreLastSession();
    if (restored && !_isDisposed) {
      _positionNotifier.value = _audioService.position;
      _bufferedPositionNotifier.value = _audioService.bufferedPosition;
      notifyListeners();
    }
  }

  void _onSongChanged(Song? song) {
    if (_isDisposed) return;
    if (song == null) {
      _lastLyricsSongId = null;
      _lyrics = null;
      notifyListeners();
      return;
    }

    if (_lastLyricsSongId != song.id) {
      _lastLyricsSongId = song.id;
      _loadLyrics(song);
    }
    notifyListeners();
  }

  Future<void> _loadLyrics(Song song) async {
    if (_isDisposed) return;
    _isLoadingLyrics = true;
    _lyrics = null;
    notifyListeners();

    try {
      final fetched = await LyricsService.fetchLyrics(
        title: song.title,
        artist: song.artist,
        durationSeconds: song.duration,
      );
      if (_isDisposed || _lastLyricsSongId != song.id) return;
      _lyrics = fetched;
    } catch (_) {
      if (_isDisposed || _lastLyricsSongId != song.id) return;
      _lyrics = null;
    } finally {
      if (!_isDisposed) {
        _isLoadingLyrics = false;
        notifyListeners();
      }
    }
  }

  /// Get index of the current active lyric line for synced scrolling
  int get activeLyricIndex {
    if (_lyrics == null || !_lyrics!.isSynced) return -1;
    final currentMs = position.inMilliseconds;
    final lines = _lyrics!.syncedLyrics;

    for (int i = lines.length - 1; i >= 0; i--) {
      if (currentMs >= lines[i].timeMs) {
        return i;
      }
    }
    return 0;
  }

  Future<void> playSong(Song song, {List<Song>? contextQueue, int? startIndex}) async {
    await _audioService.playSong(song, contextQueue: contextQueue, startIndex: startIndex);
  }

  Future<void> togglePlayPause() async {
    await _audioService.togglePlayPause();
  }

  Future<void> playNext() async {
    await _audioService.playNext();
  }

  Future<void> playPrevious() async {
    await _audioService.playPrevious();
  }

  Future<void> seek(Duration position) async {
    await _audioService.seek(position);
  }

  void toggleShuffle() {
    _audioService.toggleShuffle();
  }

  void cycleLoopMode() {
    _audioService.cycleLoopMode();
  }

  void setPlaybackSpeed(double speed) {
    _speedByProvider[this] = speed;
    _audioService.setPlaybackSpeed(speed);
  }

  void addToQueue(Song song) {
    _audioService.addToQueue(song);
  }

  void playNextInQueue(Song song) {
    _audioService.playNextInQueue(song);
  }

  void removeFromQueue(int index) {
    _audioService.removeFromQueue(index);
  }

  void clearQueue() {
    _audioService.clearQueue();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _posSub?.cancel();
    _stateSub?.cancel();
    _songSub?.cancel();
    _audioService.bufferedPositionListenable.removeListener(_onBufferedPositionChanged);
    _positionNotifier.dispose();
    _bufferedPositionNotifier.dispose();
    _audioService.dispose();
    super.dispose();
  }
}

/// Narrow builder that listens ONLY to high-frequency position / buffered ticks
/// via [ValueListenableBuilder] on real [PlaybackProvider] instances, falling back
/// to a scoped [Selector] for mock providers in widget tests.
class PlaybackPositionBuilder extends StatelessWidget {
  final Widget Function(
    BuildContext context,
    Duration position,
    Duration bufferedPosition,
  ) builder;

  const PlaybackPositionBuilder({
    super.key,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) {
    final playback = context.read<PlaybackProvider>();
    final posListenable = PlaybackProvider.positionListenableOf(playback);
    final bufListenable = PlaybackProvider.bufferedPositionListenableOf(playback);

    if (posListenable != null) {
      return ValueListenableBuilder<Duration>(
        valueListenable: posListenable,
        builder: (ctx, pos, _) {
          if (bufListenable == null) {
            return builder(ctx, pos, Duration.zero);
          }
          return ValueListenableBuilder<Duration>(
            valueListenable: bufListenable,
            builder: (ctx2, buffered, _) => builder(ctx2, pos, buffered),
          );
        },
      );
    }

    return Selector<PlaybackProvider, Duration>(
      selector: (_, p) => p.position,
      builder: (ctx, pos, _) => builder(ctx, pos, Duration.zero),
    );
  }
}
