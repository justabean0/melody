import 'dart:async';
import 'dart:math' as math;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import '../models/song.dart';
import 'anti_bot_service.dart';
import 'audio_cache_service.dart';
import 'database_service.dart';
import 'download_service.dart';
import 'local_audio_service.dart';
import 'log_service.dart';
import 'recommendation_service.dart';
import 'stream_resolver_service.dart';

enum MelodyLoopMode { off, all, one }

class MelodyAudioService {
  static MelodyAudioService? _instance;
  factory MelodyAudioService() => _instance ??= MelodyAudioService._internal();
  MelodyAudioService._internal()
      : _player = AudioPlayer(),
        _localAudioOverride = null,
        _downloadServiceOverride = null;

  static void flushActiveListeningStats() {
    _instance?.flushListeningStats();
  }

  @visibleForTesting
  MelodyAudioService.forTesting({
    AudioPlayer? player,
    LocalAudioService? localAudioService,
    DownloadService? downloadService,
  })  : _player = player ?? AudioPlayer(),
        _localAudioOverride = localAudioService,
        _downloadServiceOverride = downloadService;

  final AudioPlayer _player;
  final LocalAudioService? _localAudioOverride;
  final DownloadService? _downloadServiceOverride;

  LocalAudioService get _localAudio => _localAudioOverride ?? LocalAudioService();
  DownloadService get _downloadService => _downloadServiceOverride ?? DownloadService();

  AudioPlayer get player => _player;

  Song? _currentSong;
  Song? get currentSong => _currentSong;

  final List<Song> _queue = [];
  List<Song> get queue => List.unmodifiable(_queue);

  final Set<String> _userQueuedIds = {};
  final Set<String> _autoplayQueuedIds = {};
  final Set<String> _sessionPlayedIds = {};
  final Set<String> _sessionPlayedNormalizedKeys = {};
  final Set<String> _sessionSkippedIds = {};
  final Set<String> _sessionSkippedArtists = {};
  final List<Song> _sessionNonSkippedTracks = [];
  Song? _lastCompletedTrack;
  bool _currentTrackWasAutoplay = false;
  bool _currentTrackCompleted = false;
  int _currentTrackListenedMs = 0;
  bool _recorded50PctForCurrentTrack = false;
  bool _recorded80PctForCurrentTrack = false;
  static const int _targetAutoplayAheadCount = 5;
  bool _autoplayClearedByUser = false;
  bool _isDisposed = false;
  Future<List<Song>>? _inflightAutoplayFuture;
  String? _inflightAutoplaySeedId;

  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _bufferedPositionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<void>? _noisySub;
  bool _methodChannelRegistered = false;

  Timer? _startupStallTimer;
  int? _watchdogArmedToken;
  bool _startupStallRetriedForCurrentTrack = false;
  bool _hasHadPlaybackProgress = false;
  bool _currentPlaybackUsedLocalUri = false;
  String? _currentPlaybackLocalUri;
  String? _currentPlaybackLocalThumbPath;
  bool _isPreparingSource = false;
  bool _isRecoveringStream = false;
  StreamSubscription<PlaybackEvent>? _playbackEventSub;
  String? _lastPrefetchedQueueTargetKey;
  String? _lastProgressPrewarmKey;

  /// Configurable startup stall watchdog threshold (3.5s default) for tests.
  @visibleForTesting
  Duration startupStallTimeout = const Duration(milliseconds: 3500);

  /// Optional test override for stream URL resolution (used by stall-recovery tests).
  @visibleForTesting
  Future<String> Function(
    String videoId, {
    String? songTitle,
    String? artist,
    bool optimistic,
    bool skipCompanionProxy,
  })? streamResolverOverride;

  /// Optional test hook to observe next-track pre-warm invocations hermetically.
  @visibleForTesting
  Future<void> Function(Song song)? prewarmHandlerOverride;

  /// Optional test override for autoplay recommendation resolution.
  @visibleForTesting
  Future<List<Song>> Function(
    Song seedSong, {
    Set<String> excludeIds,
    Set<String> excludeNormalizedKeys,
  })? autoplayFetcherOverride;

  /// Optional test override for session-aware autoplay recommendation resolution.
  @visibleForTesting
  Future<List<Song>> Function(
    Song seedSong, {
    List<Song> sessionSeeds,
    List<String> recentArtists,
    Set<String> excludeIds,
    Set<String> excludeNormalizedKeys,
  })? sessionAutoplayFetcherOverride;

  @visibleForTesting
  Song? get lastCompletedTrackForTesting => _lastCompletedTrack;

  @visibleForTesting
  List<Song> get sessionNonSkippedTracksForTesting =>
      List.unmodifiable(_sessionNonSkippedTracks);

  @visibleForTesting
  Set<String> get autoplayQueuedIdsForTesting =>
      Set.unmodifiable(_autoplayQueuedIds);

  @visibleForTesting
  Set<String> get sessionSkippedArtistsForTesting =>
      Set.unmodifiable(_sessionSkippedArtists);

  /// Returns true if [songId] was explicitly queued by the user.
  bool isUserQueued(String songId) => _userQueuedIds.contains(songId);

  /// Returns true if [songId] was added by smart autoplay.
  bool isAutoplayQueued(String songId) => _autoplayQueuedIds.contains(songId);

  int _currentIndex = -1;
  int get currentIndex => _currentIndex;

  MelodyLoopMode _loopMode = MelodyLoopMode.off;
  MelodyLoopMode get loopMode => _loopMode;

  bool _isShuffle = false;
  bool get isShuffle => _isShuffle;

  bool _skipSilence = false;
  bool get skipSilence => _skipSilence;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  bool _isPlaying = false;
  bool get isPlaying => _isPlaying;

  bool _isPausedByUser = false;
  bool get isPausedByUser => _isPausedByUser;

  bool _needsStreamRecovery = false;
  bool get needsStreamRecovery => _needsStreamRecovery;

  bool _hasHandledCompletion = false;

  int _recoveryAttempts = 0;
  Duration _lastRecoveryPosition = Duration.zero;
  int _playOperationToken = 0;
  int get playOperationToken => _playOperationToken;

  Duration _position = Duration.zero;
  Duration get position => _position;

  Duration _duration = Duration.zero;
  Duration get duration => _duration;

  Duration get bufferedPosition => _bufferedPositionNotifier.value;

  final ValueNotifier<Duration> _positionNotifier = ValueNotifier<Duration>(Duration.zero);
  ValueListenable<Duration> get positionListenable => _positionNotifier;

  final ValueNotifier<Duration> _bufferedPositionNotifier = ValueNotifier<Duration>(Duration.zero);
  ValueListenable<Duration> get bufferedPositionListenable => _bufferedPositionNotifier;

  double _playbackSpeed = 1.0;
  double get playbackSpeed => _playbackSpeed;

  Duration _lastTrackedPosition = Duration.zero;
  int _pendingListeningMs = 0;
  Song? _activeSessionSong;
  String? _activeSessionKey;

  final _songChangeController = StreamController<Song?>.broadcast();
  Stream<Song?> get onSongChange => _songChangeController.stream;

  final _stateChangeController = StreamController<void>.broadcast();
  Stream<void> get onStateChange => _stateChangeController.stream;

  final _positionChangeController = StreamController<Duration>.broadcast();
  Stream<Duration> get onPositionChange => _positionChangeController.stream;

  void _emitSongChange(Song? song) {
    if (!_isDisposed && !_songChangeController.isClosed) {
      _songChangeController.add(song);
    }
  }

  void _emitStateChange() {
    if (!_isDisposed && !_stateChangeController.isClosed) {
      _stateChangeController.add(null);
    }
  }

  void _emitPositionChange(Duration pos) {
    _positionNotifier.value = pos;
    if (!_isDisposed && !_positionChangeController.isClosed) {
      _positionChangeController.add(pos);
    }
  }

  void _setBufferedPosition(Duration buffered) {
    if (_bufferedPositionNotifier.value != buffered) {
      _bufferedPositionNotifier.value = buffered;
    }
  }

  Duration _safeBufferedPosition() {
    try {
      return _player.bufferedPosition;
    } catch (_) {
      return _bufferedPositionNotifier.value;
    }
  }

  void _cancelStartupStallWatchdog() {
    _startupStallTimer?.cancel();
    _startupStallTimer = null;
    _watchdogArmedToken = null;
  }

  void _armStartupStallWatchdogIfNeeded(ProcessingState processingState) {
    if (_isDisposed ||
        _isPausedByUser ||
        _startupStallRetriedForCurrentTrack ||
        _hasHadPlaybackProgress) {
      return;
    }
    final song = _currentSong;
    if (song == null ||
        _currentPlaybackUsedLocalUri ||
        song.isLocal ||
        song.id.startsWith('local_')) {
      return;
    }
    if (processingState != ProcessingState.buffering) return;
    if (_safeBufferedPosition() > Duration.zero || _position > Duration.zero) {
      return;
    }
    final token = _playOperationToken;
    if (_startupStallTimer != null && _watchdogArmedToken == token) return;

    _cancelStartupStallWatchdog();
    _watchdogArmedToken = token;
    _startupStallTimer = Timer(startupStallTimeout, () {
      unawaited(_handleStartupStall(token));
    });
  }

  Future<String> _resolveStreamUrl(
    Song song, {
    required bool optimistic,
    bool skipCompanionProxy = false,
  }) {
    final override = streamResolverOverride;
    if (override != null) {
      return override(
        song.id,
        songTitle: song.title,
        artist: song.artist,
        optimistic: optimistic,
        skipCompanionProxy: skipCompanionProxy,
      );
    }
    return StreamResolverService.resolveAudioStreamUrl(
      song.id,
      songTitle: song.title,
      artist: song.artist,
      optimistic: optimistic,
      skipCompanionProxy: skipCompanionProxy,
    );
  }

  Future<void> _handleStartupStall(int stalledToken) async {
    _startupStallTimer = null;
    _watchdogArmedToken = null;
    if (_isDisposed ||
        _isPausedByUser ||
        stalledToken != _playOperationToken ||
        _startupStallRetriedForCurrentTrack ||
        _hasHadPlaybackProgress) {
      return;
    }
    final song = _currentSong;
    if (song == null ||
        _currentPlaybackUsedLocalUri ||
        song.isLocal ||
        song.id.startsWith('local_')) {
      return;
    }
    if (_player.processingState != ProcessingState.buffering ||
        _safeBufferedPosition() > Duration.zero ||
        _position > Duration.zero) {
      return;
    }

    _startupStallRetriedForCurrentTrack = true;
    final retryToken = ++_playOperationToken;
    _isLoading = true;
    _emitStateChange();

    LogService.warning(
      'Startup buffering stalled for ${startupStallTimeout.inMilliseconds}ms at 0ms buffered on ${song.id}. Purging cached URL and re-resolving fresh...',
      tag: 'AudioPlayer',
    );
    debugPrint(
      'AudioService: Startup buffering stalled on ${song.id}; purging cache and re-resolving fresh...',
    );

    try {
      await _player.stop();
    } catch (_) {}
    if (_isDisposed || _isPausedByUser || retryToken != _playOperationToken) {
      return;
    }

    StreamResolverService.invalidateCache(song.id);

    try {
      final freshUrl = await _resolveStreamUrl(song, optimistic: false);
      if (_isDisposed || _isPausedByUser || retryToken != _playOperationToken) {
        return;
      }

      final source = _createAudioSource(freshUrl);
      await _player.setAudioSource(source).timeout(const Duration(seconds: 10));
      _hasHandledCompletion = false;
      if ((_playbackSpeed - 1.0).abs() > 0.01) {
        try {
          await _player.setSpeed(_playbackSpeed);
        } catch (_) {}
      }

      if (_isDisposed || _isPausedByUser || retryToken != _playOperationToken) {
        try {
          await _player.pause();
        } catch (_) {}
        return;
      }

      try {
        final session = await AudioSession.instance;
        await session.setActive(true);
      } catch (_) {}

      unawaited(_player.play().catchError((e) {
        LogService.error('AudioPlayer stall-recovery play execution error: $e', tag: 'AudioPlayer');
      }));

      AudioCacheService.ensureHeadCached(song.id, freshUrl);
      _triggerNextTrackPrefetch();
      _updateNotification();
    } catch (e) {
      LogService.warning(
        'Startup stall recovery failed cleanly for ${song.id}: $e',
        tag: 'AudioPlayer',
      );
      _isPlaying = false;
      _updateNotification();
    } finally {
      if (retryToken == _playOperationToken) {
        _isLoading = false;
        _emitStateChange();
      }
    }
  }

  void init() {
    if (_isDisposed) return;
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    _bufferedPositionSub?.cancel();
    _durationSub?.cancel();
    _playbackEventSub?.cancel();
    _noisySub?.cancel();

    unawaited(_initAudioSession());
    unawaited(setSkipSilence(DatabaseService.getSkipSilence()));

    // Persistent playback notification channel actions
    _methodChannelRegistered = true;
    const MethodChannel('com.melody.music/playback').setMethodCallHandler((call) async {
      if (_isDisposed) return;
      debugPrint('AudioService: onMethodCall: ${call.method}, args: ${call.arguments}');
      if (call.method == 'onNotificationAction') {
        final action = call.arguments as String?;
        if (action == null) return;
        if (action == 'idleTeardown') {
          await _handleIdleTeardown();
          return;
        }
        if (action.startsWith('seek:')) {
          final ms = int.tryParse(action.substring(5)) ?? 0;
          await seek(Duration(milliseconds: ms));
          return;
        }
        switch (action) {
          case 'play':
            await resume();
            break;
          case 'pause':
            await pause();
            break;
          case 'stop':
            await stop();
            break;
          case 'playPause':
            await togglePlayPause();
            break;
          case 'next':
            await playNext();
            break;
          case 'prev':
            await playPrevious();
            break;
        }
      }
    });

    _playerStateSub = _player.playerStateStream.listen(
      (state) {
        if (_isDisposed) return;
        final wasPlaying = _isPlaying;
        _isPlaying = state.playing && state.processingState != ProcessingState.completed;

        if (state.processingState == ProcessingState.buffering) {
          _armStartupStallWatchdogIfNeeded(state.processingState);
        } else if (state.processingState == ProcessingState.ready ||
            state.processingState == ProcessingState.completed ||
            state.processingState == ProcessingState.idle) {
          _cancelStartupStallWatchdog();
        }

        if (state.processingState == ProcessingState.ready && !_isLoading) {
          _hasHandledCompletion = false;
        }

        if (state.processingState == ProcessingState.completed && !_isLoading) {
          _captureListeningProgress(_player.position, maxDeltaMs: 5000);
          _flushListeningTime();
          if (!_hasHandledCompletion) {
            _hasHandledCompletion = true;
            _handleTrackEnded();
          }
        }

        if (wasPlaying != _isPlaying) {
          if (!_isPlaying) {
            _captureListeningProgress(_player.position, maxDeltaMs: 5000);
            _flushListeningTime();
          }
          _position = _player.position;
          _emitPositionChange(_position);
          _updateNotification();
          _emitStateChange();
        }
      },
      onError: (Object err, StackTrace st) {
        if (_isDisposed) return;
        _handlePlaybackStreamError(err);
      },
    );

    try {
      _playbackEventSub = _player.playbackEventStream.listen(
        (_) {},
        onError: (Object err, StackTrace st) {
          if (_isDisposed) return;
          _handlePlaybackStreamError(err);
        },
      );
    } catch (_) {
      // Test fakes extending Fake implements AudioPlayer may omit playbackEventStream.
    }

    _positionSub = _player.positionStream.listen((pos) {
      if (_isDisposed) return;
      if (pos > Duration.zero) {
        _hasHadPlaybackProgress = true;
        _cancelStartupStallWatchdog();
      }
      if (!_isLoading) {
        if (_isPlaying) {
          _captureListeningProgress(pos, maxDeltaMs: 2500);
          if (_pendingListeningMs >= 10000) {
            _flushListeningTime();
          }
        }
        _lastTrackedPosition = pos;
        _position = pos;
        _emitPositionChange(pos);
        _maybeTriggerProgressPrewarm(pos);
        _maybeRecordPlaybackMilestone(pos);
      }
    });

    try {
      _bufferedPositionSub = _player.bufferedPositionStream.listen((buffered) {
        if (_isDisposed) return;
        _setBufferedPosition(buffered);
        if (buffered > Duration.zero) {
          _hasHadPlaybackProgress = true;
          _cancelStartupStallWatchdog();
        }
      });
    } catch (_) {
      // Test fakes extending Fake implements AudioPlayer may omit bufferedPositionStream.
    }

    _durationSub = _player.durationStream.listen((dur) {
      if (_isDisposed) return;
      if (dur != null && dur > Duration.zero) {
        _duration = dur;
        _position = _player.position;
        if (_currentSong != null && _currentSong!.duration <= 0) {
          final updatedSong = _currentSong!.copyWith(duration: dur.inSeconds);
          _currentSong = updatedSong;
          if (_currentIndex >= 0 && _currentIndex < _queue.length) {
            _queue[_currentIndex] = updatedSong;
          }
          _emitSongChange(updatedSong);
        }
        _updateNotification();
        _emitStateChange();
      }
    });
  }

  Future<void> _initAudioSession() async {
    try {
      final session = await AudioSession.instance;
      if (_isDisposed) return;
      await session.configure(const AudioSessionConfiguration.music());
      if (_isDisposed) return;
      _noisySub?.cancel();
      _noisySub = session.becomingNoisyEventStream.listen((_) {
        if (!_isDisposed) {
          pause();
        }
      });
    } catch (e) {
      debugPrint('AudioSession init warning: $e');
    }
  }

  void _updateNotification() {
    if (_currentSong == null) {
      try {
        const MethodChannel('com.melody.music/playback').invokeMethod('hideNotification');
      } catch (_) {}
      return;
    }
    try {
      final durMs = _duration.inMilliseconds > 0
          ? _duration.inMilliseconds
          : (_currentSong!.duration * 1000);
      final localUri = (_currentPlaybackLocalUri ?? _currentSong!.localUri ?? '').trim();
      final localThumb = (_currentPlaybackLocalThumbPath ??
              _downloadService.cachedLocalThumbnailPathFor(_currentSong!) ??
              '')
          .trim();
      const MethodChannel('com.melody.music/playback').invokeMethod('showNotification', {
        'trackId': _currentSong!.id,
        'title': _currentSong!.title,
        'artist': _currentSong!.artist,
        'isPlaying': _isPlaying,
        'thumbnailUrl': _currentSong!.thumbnailUrl,
        if (localUri.isNotEmpty) 'localUri': localUri,
        if (localThumb.isNotEmpty) 'localThumbnailPath': localThumb,
        'durationMs': durMs,
        'positionMs': _position.inMilliseconds,
      });
    } catch (_) {}
  }

  static bool _isLoopbackHttpUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return false;
    }
    final host = uri.host.trim().toLowerCase();
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  @visibleForTesting
  AudioSource createAudioSourceForTesting(String url) => _createAudioSource(url);

  AudioSource _createAudioSource(String url) {
    if (url.startsWith('content://') || url.startsWith('file://')) {
      return AudioSource.uri(Uri.parse(url));
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return AudioSource.file(url);
    }
    final uri = Uri.parse(url);
    if (_isLoopbackHttpUrl(url)) {
      // Loopback proxy requests must omit headers so just_audio does not wrap
      // 127.0.0.1 inside its own secondary _proxyHandlerForUri server.
      return AudioSource.uri(uri);
    }
    return AudioSource.uri(
      uri,
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      },
    );
  }

  ({String uri, LocalAudioMatch? match})? _lookupLocalSourceSync(Song song) {
    final direct = song.localUri?.trim();
    if (direct != null && direct.isNotEmpty) {
      return (uri: direct, match: null);
    }
    final indexMatch = _localAudio.lookupMatch(song);
    if (indexMatch != null && indexMatch.contentUri.trim().isNotEmpty) {
      return (uri: indexMatch.contentUri.trim(), match: indexMatch);
    }
    if (_localAudioOverride == null || _downloadServiceOverride != null) {
      final downloaded = _downloadService.cachedLocalUriFor(song);
      if (downloaded != null && downloaded.trim().isNotEmpty) {
        return (uri: downloaded.trim(), match: null);
      }
    }
    return null;
  }

  void _evictStaleLocalCandidate(
    Song song,
    ({String uri, LocalAudioMatch? match}) candidate,
  ) {
    if (candidate.match != null) {
      _localAudio.evictLocalMatch(song, candidate.match!);
    }
    if (!song.isLocal &&
        _downloadService.cachedLocalUriFor(song) == candidate.uri) {
      unawaited(_downloadService.removeDownload(song.id));
    }
  }

  void _logPlayerException(dynamic error, String url) {
    String host = '';
    String path = '';
    String itag = '';
    try {
      final uri = Uri.parse(url);
      host = uri.host;
      path = uri.path;
      itag = uri.queryParameters['itag'] ?? '';
    } catch (_) {}

    if (error is PlayerException) {
      LogService.error(
        'PlayerException: code=${error.code}, message="${error.message}", host=$host, path=$path, itag=$itag',
        tag: 'AudioPlayer',
      );
    } else {
      LogService.warning(
        'Playback error: $error, host=$host, path=$path, itag=$itag',
        tag: 'AudioPlayer',
      );
    }
  }

  bool _matchesActiveQueue(List<Song> candidate) {
    if (identical(candidate, _queue)) return true;
    if (candidate.length != _queue.length) return false;
    for (int i = 0; i < candidate.length; i++) {
      if (candidate[i].id != _queue[i].id) return false;
    }
    return true;
  }

  void _pruneQueueTagSetsFrom(int fromIndex) {
    final activeIds = fromIndex >= 0 && fromIndex < _queue.length
        ? _queue.skip(fromIndex).map((s) => s.id).toSet()
        : const <String>{};
    _userQueuedIds.removeWhere((id) => !activeIds.contains(id));
    _autoplayQueuedIds.removeWhere((id) => !activeIds.contains(id));
  }

  Future<void> playSong(Song song, {List<Song>? contextQueue, int? startIndex}) async {
    _finalizeOutgoingTrackTelemetry();
    AntiBotService.recordPlay(videoId: song.id);
    _isPausedByUser = false;
    _needsStreamRecovery = false;
    _recoveryAttempts = 0;
    _autoplayClearedByUser = false;

    if (contextQueue != null && contextQueue.isNotEmpty) {
      if (_matchesActiveQueue(contextQueue)) {
        final targetIndex = (startIndex != null &&
                startIndex >= 0 &&
                startIndex < _queue.length &&
                _queue[startIndex].id == song.id)
            ? startIndex
            : _queue.indexWhere((s) => s.id == song.id);
        if (targetIndex != -1) {
          _currentIndex = targetIndex;
          _pruneQueueTagSetsFrom(targetIndex);
        } else {
          _userQueuedIds.clear();
          _autoplayQueuedIds.clear();
          _queue.clear();
          _queue.addAll(contextQueue);
          _queue.insert(0, song);
          _currentIndex = 0;
        }
      } else {
        _userQueuedIds.clear();
        _autoplayQueuedIds.clear();
        _queue.clear();
        _queue.addAll(contextQueue);
        _currentIndex = startIndex ?? _queue.indexWhere((s) => s.id == song.id);
        if (_currentIndex == -1) {
          _queue.insert(0, song);
          _currentIndex = 0;
        }
      }
    } else {
      // Single song played by user: start fresh with this song as the active track
      _userQueuedIds.clear();
      _autoplayQueuedIds.clear();
      _queue.clear();
      _queue.add(song);
      _currentIndex = 0;
    }

    await _playCurrent();
  }

  Future<void> playQueue(List<Song> queue, {int startIndex = 0}) async {
    if (queue.isEmpty) return;
    _finalizeOutgoingTrackTelemetry();
    _isPausedByUser = false;
    _needsStreamRecovery = false;
    _recoveryAttempts = 0;
    _userQueuedIds.clear();
    _autoplayQueuedIds.clear();
    _autoplayClearedByUser = false;

    _queue.clear();
    _queue.addAll(queue);
    _currentIndex = (startIndex >= 0 && startIndex < _queue.length) ? startIndex : 0;

    await _playCurrent();
  }

  void _captureListeningProgress(Duration pos, {int maxDeltaMs = 2500}) {
    final deltaMs = (pos - _lastTrackedPosition).inMilliseconds;
    if (deltaMs > 0 && deltaMs <= maxDeltaMs) {
      _pendingListeningMs += deltaMs;
      _currentTrackListenedMs += deltaMs;
    }
    _lastTrackedPosition = pos;
  }

  void _maybeRecordPlaybackMilestone(Duration pos) {
    final song = _currentSong;
    if (song == null || song.isPodcast) return;
    final effDurSec = _duration.inSeconds > 0 ? _duration.inSeconds : song.duration;
    if (effDurSec <= 0) return;
    final listenedSec = math.max(_currentTrackListenedMs ~/ 1000, pos.inSeconds);
    final ratio = listenedSec / effDurSec;

    if (!_recorded80PctForCurrentTrack && ratio >= 0.80) {
      _recorded80PctForCurrentTrack = true;
      _recorded50PctForCurrentTrack = true;
      _lastCompletedTrack = song;
      _recordNonSkippedSessionTrack(song);
      unawaited(
        DatabaseService.recordTrackPlaybackSignal(
          song: song,
          listenedSeconds: listenedSec,
          trackDurationSeconds: effDurSec,
          completed: true,
          sessionKey: _activeSessionKey,
          bumpTasteVersion: true,
        ),
      );
    } else if (!_recorded50PctForCurrentTrack && ratio >= 0.50) {
      _recorded50PctForCurrentTrack = true;
      _recordNonSkippedSessionTrack(song);
      unawaited(
        DatabaseService.recordTrackPlaybackSignal(
          song: song,
          listenedSeconds: listenedSec,
          trackDurationSeconds: effDurSec,
          completed: false,
          sessionKey: _activeSessionKey,
          bumpTasteVersion: true,
        ),
      );
    }
  }

  void _finalizeOutgoingTrackTelemetry() {
    final outgoing = _currentSong;
    if (outgoing == null || outgoing.isPodcast || _currentTrackCompleted) return;
    if (!_hasHadPlaybackProgress &&
        _currentTrackListenedMs <= 0 &&
        _position <= Duration.zero) {
      return;
    }
    final listenedSec = math.max(_currentTrackListenedMs ~/ 1000, _position.inSeconds);
    final effDurSec = _duration.inSeconds > 0 ? _duration.inSeconds : outgoing.duration;
    final isEarlySkip =
        listenedSec < 20 || (effDurSec > 0 && (listenedSec / effDurSec) < 0.25);
    if (isEarlySkip) {
      _recordSkippedSessionTrack(outgoing);
      unawaited(
        DatabaseService.recordTrackPlaybackSignal(
          song: outgoing,
          listenedSeconds: listenedSec,
          trackDurationSeconds: effDurSec,
          isEarlySkip: true,
          sessionKey: _activeSessionKey,
          bumpTasteVersion: true,
        ),
      );
    } else {
      final completed80 = effDurSec > 0 && (listenedSec / effDurSec) >= 0.80;
      if (completed80) {
        _lastCompletedTrack = outgoing;
      }
      _recordNonSkippedSessionTrack(outgoing);
      unawaited(
        DatabaseService.recordTrackPlaybackSignal(
          song: outgoing,
          listenedSeconds: listenedSec,
          trackDurationSeconds: effDurSec,
          completed: completed80,
          sessionKey: _activeSessionKey,
          bumpTasteVersion: true,
        ),
      );
    }
  }

  /// Flushes accumulated listening seconds immediately to persistent daily/monthly stats.
  void flushListeningStats() {
    if (_isPlaying) {
      _captureListeningProgress(_player.position, maxDeltaMs: 5000);
    }
    _flushListeningTime();
  }

  void _flushListeningTime({bool resetRemainder = false}) {
    final secs = _pendingListeningMs ~/ 1000;
    if (secs > 0) {
      _pendingListeningMs = resetRemainder ? 0 : (_pendingListeningMs % 1000);
      unawaited(
        DatabaseService.recordListeningSeconds(
          secs,
          song: _activeSessionSong ?? _currentSong,
          sessionKey: _activeSessionKey,
        ),
      );
    } else if (resetRemainder) {
      _pendingListeningMs = 0;
    }
  }

  /// Loads [source], applies speed/audio-session settings, and starts playback.
  /// Returns false if cancelled/disposed/paused before playback started.
  Future<bool> _prepareAndStartSource(
    AudioSource source, {
    required Duration timeout,
    required int opToken,
    Duration? initialPosition,
    String errorLabel = 'AudioPlayer play execution error',
  }) async {
    _isPreparingSource = true;
    try {
      await _player
          .setAudioSource(source, initialPosition: initialPosition)
          .timeout(timeout);
    } finally {
      _isPreparingSource = false;
    }
    _hasHandledCompletion = false;
    if ((_playbackSpeed - 1.0).abs() > 0.01) {
      try {
        await _player.setSpeed(_playbackSpeed);
      } catch (_) {}
    }

    if (_isDisposed || opToken != _playOperationToken || _isPausedByUser) {
      try {
        await _player.pause();
      } catch (_) {}
      return false;
    }

    try {
      final session = await AudioSession.instance;
      await session.setActive(true);
    } catch (_) {}

    unawaited(_player.play().catchError((Object e) {
      LogService.error('$errorLabel: $e', tag: 'AudioPlayer');
      _handlePlaybackStreamError(e);
    }));
    return true;
  }

  void _handlePlaybackStreamError(Object error) {
    if (_isDisposed ||
        _isPausedByUser ||
        _isPreparingSource ||
        _isRecoveringStream ||
        _currentSong == null) {
      return;
    }
    final song = _currentSong!;
    if (_currentPlaybackUsedLocalUri ||
        song.isLocal ||
        song.id.startsWith('local_')) {
      LogService.warning(
        'Local playback stream error for ${song.id}: $error',
        tag: 'AudioPlayer',
      );
      return;
    }
    if ((_position.inSeconds - _lastRecoveryPosition.inSeconds).abs() <= 2) {
      _recoveryAttempts++;
    } else {
      _lastRecoveryPosition = _position;
      _recoveryAttempts = 1;
    }
    if (_recoveryAttempts > 2) {
      LogService.warning(
        'Playback stream error recovery limit reached at $_position for ${song.id}: $error',
        tag: 'AudioPlayer',
      );
      _isPlaying = false;
      _updateNotification();
      _emitStateChange();
      return;
    }
    LogService.warning(
      'Mid-stream playback error at $_position (attempt $_recoveryAttempts/2) for ${song.id}: $error. Recovering stream...',
      tag: 'AudioPlayer',
    );
    unawaited(AudioCacheService.evict(song.id));
    StreamResolverService.invalidateCache(song.id);
    unawaited(_recoverStreamAtPosition(_position));
  }

  Future<void> _playCurrent({
    int? token,
    bool suppressAutoplayPrefetch = false,
  }) async {
    _captureListeningProgress(_player.position, maxDeltaMs: 5000);
    _flushListeningTime(resetRemainder: true);
    _lastTrackedPosition = Duration.zero;
    if (_currentIndex < 0 || _currentIndex >= _queue.length) return;
    final opToken = token ?? ++_playOperationToken;
    _cancelStartupStallWatchdog();
    _startupStallRetriedForCurrentTrack = false;
    _hasHadPlaybackProgress = false;
    _currentPlaybackUsedLocalUri = false;
    _currentPlaybackLocalUri = null;
    _currentPlaybackLocalThumbPath = null;
    _lastPrefetchedQueueTargetKey = null;
    _lastProgressPrewarmKey = null;
    _isPausedByUser = false;
    _needsStreamRecovery = false;
    _recoveryAttempts = 0;
    _isPreparingSource = false;
    _isRecoveringStream = false;
    _isLoading = true;

    // 1. Immediately cut off old audio while keeping completion guard active during teardown
    try {
      await _player.stop();
    } catch (_) {}
    if (_isDisposed || opToken != _playOperationToken || _isPausedByUser) return;

    _currentSong = _queue[_currentIndex];
    _activeSessionSong = _currentSong;
    _activeSessionKey =
        'plog_${DateTime.now().microsecondsSinceEpoch}_${_currentSong!.id}';
    _currentTrackWasAutoplay = _autoplayQueuedIds.contains(_currentSong!.id);
    _currentTrackCompleted = false;
    _currentTrackListenedMs = 0;
    _recorded50PctForCurrentTrack = false;
    _recorded80PctForCurrentTrack = false;
    _recordSessionPlayed(_currentSong!);
    _recordNonSkippedSessionTrack(_currentSong!);
    _userQueuedIds.remove(_currentSong!.id);
    _autoplayQueuedIds.remove(_currentSong!.id);
    if (!_currentSong!.isPodcast) {
      unawaited(
        DatabaseService.recordTrackPlaybackSignal(
          song: _currentSong!,
          listenedSeconds: 0,
          trackDurationSeconds: _currentSong!.duration,
          sessionKey: _activeSessionKey,
          bumpTasteVersion: false,
        ),
      );
    }

    // 2. Immediately reset position and initialize duration to current song metadata
    _position = Duration.zero;
    _duration = Duration(seconds: _currentSong!.duration);
    _setBufferedPosition(Duration.zero);

    // Update notification immediately with new song info and duration
    _updateNotification();

    // 3. Immediately broadcast to UI so all sliders and timestamps reset instantly
    _emitPositionChange(Duration.zero);
    _emitSongChange(_currentSong);
    _emitStateChange();

    // Save to local history
    unawaited(DatabaseService.addToHistory(_currentSong!).catchError((e) {
      LogService.error('History write failed: $e', tag: 'Database');
    }));
    unawaited(_saveCurrentSession());
    LogService.recordBreadcrumb(
      'Playback started: "${_currentSong!.title}" (${_currentSong!.id})',
      category: 'playback',
    );

    try {
      bool playedLocally = false;
      final localCandidate = _lookupLocalSourceSync(_currentSong!);
      if (localCandidate != null) {
        final matchThumb = localCandidate.match?.thumbnailUrl?.trim() ?? '';
        final currentThumb = _currentSong!.thumbnailUrl.trim();
        final shouldEnrichThumb = matchThumb.isNotEmpty &&
            !matchThumb.contains('/audio/albumart/') &&
            (currentThumb.isEmpty || currentThumb.contains('/audio/albumart/'));
        if (shouldEnrichThumb) {
          _currentSong = _currentSong!.copyWith(thumbnailUrl: matchThumb);
          if (_currentIndex >= 0 && _currentIndex < _queue.length) {
            _queue[_currentIndex] = _currentSong!;
          }
          _emitSongChange(_currentSong);
        }
        _currentPlaybackLocalThumbPath =
            localCandidate.match?.localThumbnailPath ??
                _downloadService.cachedLocalThumbnailPathFor(_currentSong!);

        final readable = await _localAudio.isLocalUriReadable(localCandidate.uri);
        if (_isDisposed || opToken != _playOperationToken || _isPausedByUser) return;
        if (readable) {
          try {
            _currentPlaybackUsedLocalUri = true;
            _currentPlaybackLocalUri = localCandidate.uri;
            final localSource = _createAudioSource(localCandidate.uri);
            final started = await _prepareAndStartSource(
              localSource,
              timeout: const Duration(seconds: 8),
              opToken: opToken,
              errorLabel: 'AudioPlayer local play execution error',
            );
            if (!started) return;

            _triggerNextTrackPrefetch();
            if (!suppressAutoplayPrefetch) {
              _scheduleAutoplayPrefetchIfNeeded(_currentSong!, opToken);
            }
            _updateNotification();
            playedLocally = true;
          } catch (localErr) {
            _currentPlaybackUsedLocalUri = false;
            _currentPlaybackLocalUri = null;
            try {
              await _player.stop();
            } catch (_) {}
            LogService.warning(
              'Local URI playback failed for ${_currentSong!.id} (${localCandidate.uri}): $localErr',
              tag: 'AudioPlayer',
            );
            _evictStaleLocalCandidate(_currentSong!, localCandidate);
            if (_currentSong!.isLocal || _currentSong!.id.startsWith('local_')) {
              rethrow;
            }
          }
        } else {
          _currentPlaybackUsedLocalUri = false;
          _currentPlaybackLocalUri = null;
          LogService.warning(
            'Local URI missing/unreadable for ${_currentSong!.id} (${localCandidate.uri}); evicting stale entry and falling back to online stream',
            tag: 'AudioPlayer',
          );
          _evictStaleLocalCandidate(_currentSong!, localCandidate);
          if (_currentSong!.isLocal || _currentSong!.id.startsWith('local_')) {
            throw StateError('Local audio file is no longer readable: ${localCandidate.uri}');
          }
        }
      }

      if (!playedLocally) {
        _currentPlaybackUsedLocalUri = false;
        _currentPlaybackLocalUri = null;
        // 1. Resolve audio stream with instant cache check & hybrid fast path
        String streamUrl = await _resolveStreamUrl(
          _currentSong!,
          optimistic: true,
        );

        if (_isDisposed || opToken != _playOperationToken || _isPausedByUser) return;

        // 2. Local Disk Cache & 5s Head Proxy mapping
        String playableUrl = AudioCacheService.getPlayableUrl(_currentSong!.id, streamUrl);
        final usingLocalHeadProxy = playableUrl != streamUrl;

        try {
          final source = _createAudioSource(playableUrl);
          final started = await _prepareAndStartSource(
            source,
            timeout: const Duration(seconds: 8),
            opToken: opToken,
          );
          if (!started) return;
          if (_player.processingState == ProcessingState.buffering) {
            _armStartupStallWatchdogIfNeeded(ProcessingState.buffering);
          }
        } catch (playError) {
          // Immediately cancel native ExoPlayer on timeout or error
          try {
            await _player.stop();
          } catch (_) {}

          _logPlayerException(playError, streamUrl);

          if (_isDisposed || opToken != _playOperationToken || _isPausedByUser) return;
          await AudioCacheService.evict(_currentSong!.id);

          bool recoveredDirectSameUrl = false;
          if (usingLocalHeadProxy) {
            LogService.warning(
              'Head proxy preparation failed ($playError). Retrying resolved stream directly...',
              tag: 'AudioPlayer',
            );
            try {
              final directSource = _createAudioSource(streamUrl);
              final started = await _prepareAndStartSource(
                directSource,
                timeout: const Duration(seconds: 8),
                opToken: opToken,
                errorLabel: 'AudioPlayer direct play execution error',
              );
              if (!started) return;
              recoveredDirectSameUrl = true;
            } catch (_) {
              try {
                await _player.stop();
              } catch (_) {}
            }
          }

          if (!recoveredDirectSameUrl) {
            LogService.warning(
              'Optimistic source preparation failed ($playError). Retrying with safe direct stream (skipping proxy)...',
              tag: 'AudioPlayer',
            );
            debugPrint('Optimistic play error ($playError). Retrying with safe direct stream (skipping proxy)...');
            if (playError is! TimeoutException) {
              StreamResolverService.invalidateCache(_currentSong!.id);
            }

            // Safe fallback retry with direct resolved stream (bypassing local proxy and companion proxy)
            streamUrl = await _resolveStreamUrl(
              _currentSong!,
              optimistic: false,
              skipCompanionProxy: true,
            );
            if (_isDisposed || opToken != _playOperationToken || _isPausedByUser) return;

            final directFallbackSource = _createAudioSource(streamUrl);

            try {
              final started = await _prepareAndStartSource(
                directFallbackSource,
                timeout: const Duration(seconds: 10),
                opToken: opToken,
                errorLabel: 'AudioPlayer fallback play execution error',
              );
              if (!started) return;
            } catch (fallbackError) {
              // Immediately cancel native ExoPlayer on fallback timeout or error
              try {
                await _player.stop();
              } catch (_) {}

              _logPlayerException(fallbackError, streamUrl);
              StreamResolverService.invalidateCache(_currentSong!.id);

              if (_isDisposed || opToken != _playOperationToken || _isPausedByUser) return;
              rethrow;
            }
          }
        }

        if (_isDisposed || opToken != _playOperationToken || _isPausedByUser) {
          try {
            await _player.pause();
          } catch (_) {}
          return;
        }

        // 3. Keep 5-second head of this listened song in local cache for instant future replays
        AudioCacheService.ensureHeadCached(_currentSong!.id, streamUrl);

        // 4. NEXT-TRACK PRE-FETCHING & BACKGROUND AUTOPLAY:
        // Pre-resolve next track stream & pre-fetch upcoming similar autoplay tracks before track ends
        _triggerNextTrackPrefetch();
        if (!suppressAutoplayPrefetch) {
          _scheduleAutoplayPrefetchIfNeeded(_currentSong!, opToken);
        }
        _updateNotification();
      }
    } catch (e) {
      LogService.recordBreadcrumb('Playback error for ${_currentSong?.id}: $e', category: 'playback');
      debugPrint('Playback error resolving audio: $e');
      _isPlaying = false;
      _updateNotification();
    } finally {
      if (opToken == _playOperationToken) {
        _isLoading = false;
        _emitStateChange();
      }
    }
  }

  void _recordSessionPlayed(Song song) {
    _sessionPlayedIds.add(song.id);
    final normTitle = RecommendationService.normalizeTrackKey(song.title);
    if (normTitle.isNotEmpty) {
      final artistKey = RecommendationService.primaryArtistKey(song.artist);
      _sessionPlayedNormalizedKeys.add(
        artistKey.isNotEmpty ? '$normTitle|$artistKey' : normTitle,
      );
    }
    if (_sessionPlayedIds.length > 100) {
      _sessionPlayedIds.remove(_sessionPlayedIds.first);
    }
    if (_sessionPlayedNormalizedKeys.length > 100) {
      _sessionPlayedNormalizedKeys.remove(_sessionPlayedNormalizedKeys.first);
    }
  }

  void _recordNonSkippedSessionTrack(Song song) {
    if (song.isPodcast || _sessionSkippedIds.contains(song.id)) return;
    final ak = RecommendationService.primaryArtistKey(song.artist);
    if (ak.isNotEmpty) {
      _sessionSkippedArtists.remove(ak);
    }
    _sessionNonSkippedTracks.removeWhere((s) => s.id == song.id);
    _sessionNonSkippedTracks.add(song);
    if (_sessionNonSkippedTracks.length > 20) {
      _sessionNonSkippedTracks.removeAt(0);
    }
  }

  void _recordSkippedSessionTrack(Song song) {
    _sessionSkippedIds.add(song.id);
    if (_sessionSkippedIds.length > 100) {
      _sessionSkippedIds.remove(_sessionSkippedIds.first);
    }
    final ak = RecommendationService.primaryArtistKey(song.artist);
    if (ak.isNotEmpty) {
      _sessionSkippedArtists.add(ak);
      if (_sessionSkippedArtists.length > 50) {
        _sessionSkippedArtists.remove(_sessionSkippedArtists.first);
      }
    }
    _sessionNonSkippedTracks.removeWhere((s) => s.id == song.id);
  }

  Set<String> _recent24hPlayedIds() {
    final now = DateTime.now();
    const dayWindow = Duration(hours: 24);
    final recent = <String>{};
    for (final sig in DatabaseService.getTasteSignals(limit: 400)) {
      if (sig.signalType == 'play' &&
          !sig.isEarlySkip &&
          now.difference(sig.timestamp) < dayWindow) {
        recent.add(sig.songId);
      }
    }
    for (final log in DatabaseService.getRecentPlayLogs(limit: 50)) {
      if (now.difference(log.playedAt) < dayWindow) {
        recent.add(log.songId);
      }
    }
    return recent;
  }

  void _scheduleAutoplayPrefetchIfNeeded(Song seed, int opToken) {
    if (_isDisposed || _isPausedByUser || seed.isPodcast || _autoplayClearedByUser) {
      return;
    }
    if (_loopMode == MelodyLoopMode.one) return;
    final remainingUpcoming =
        _currentIndex >= 0 ? (_queue.length - 1 - _currentIndex) : 0;
    // Proactive replenishment when remaining unplayed tracks drop to <= 2
    if (remainingUpcoming > 2) return;
    unawaited(_prefetchAutoplayRecommendations(seed, opToken));
  }

  Future<List<Song>> _prefetchAutoplayRecommendations(
    Song seed,
    int opToken, {
    bool forceWhenEmpty = false,
    Set<String> extraExcludeIds = const {},
    bool bypassInflight = false,
  }) async {
    if (_isDisposed || seed.isPodcast) return const [];
    if (!forceWhenEmpty && _autoplayClearedByUser) return const [];

    final upcomingAutoplayCount = _currentIndex >= 0
        ? _queue
            .skip(_currentIndex + 1)
            .where((s) => _autoplayQueuedIds.contains(s.id))
            .length
        : 0;
    final neededCount = _targetAutoplayAheadCount - upcomingAutoplayCount;
    if (!forceWhenEmpty && !bypassInflight && neededCount <= 0) {
      return const [];
    }

    final excludeIds = <String>{
      ..._sessionPlayedIds,
      ..._sessionSkippedIds,
      ..._queue.map((s) => s.id),
      ..._recent24hPlayedIds(),
      ...extraExcludeIds,
    };
    final excludeNormalized = Set<String>.from(_sessionPlayedNormalizedKeys);
    for (final q in _queue) {
      final normTitle = RecommendationService.normalizeTrackKey(q.title);
      if (normTitle.isNotEmpty) {
        final ak = RecommendationService.primaryArtistKey(q.artist);
        excludeNormalized.add(ak.isNotEmpty ? '$normTitle|$ak' : normTitle);
      }
    }
    final slidingSeeds = _sessionNonSkippedTracks.length > 5
        ? _sessionNonSkippedTracks.sublist(_sessionNonSkippedTracks.length - 5)
        : List<Song>.from(_sessionNonSkippedTracks);
    final recentArtists = _queue
        .skip(math.max(0, _queue.length - 3))
        .map((s) => s.artist)
        .toList();

    Future<List<Song>> future;
    if (!bypassInflight &&
        _inflightAutoplayFuture != null &&
        _inflightAutoplaySeedId == seed.id) {
      future = _inflightAutoplayFuture!;
    } else {
      _inflightAutoplaySeedId = seed.id;
      final sessionFetcher = sessionAutoplayFetcherOverride;
      final legacyFetcher = autoplayFetcherOverride;
      future = sessionFetcher != null
          ? sessionFetcher(
              seed,
              sessionSeeds: slidingSeeds,
              recentArtists: recentArtists,
              excludeIds: excludeIds,
              excludeNormalizedKeys: excludeNormalized,
            )
          : (legacyFetcher != null
              ? legacyFetcher(
                  seed,
                  excludeIds: excludeIds,
                  excludeNormalizedKeys: excludeNormalized,
                )
              : RecommendationService.getAutoplayRecommendations(
                  seed,
                  sessionSeeds: slidingSeeds,
                  recentArtists: recentArtists,
                  excludeIds: excludeIds,
                  excludeNormalizedKeys: excludeNormalized,
                  skippedArtists: Set<String>.from(_sessionSkippedArtists),
                ));
      _inflightAutoplayFuture = future;
    }

    try {
      final recs = await future;
      if (_inflightAutoplaySeedId == seed.id) {
        _inflightAutoplayFuture = null;
        _inflightAutoplaySeedId = null;
      }
      if (_isDisposed || _isPausedByUser || opToken != _playOperationToken) {
        return const [];
      }
      if (!forceWhenEmpty && _autoplayClearedByUser) return const [];

      final currentUpcomingAutoplay = _currentIndex >= 0
          ? _queue
              .skip(_currentIndex + 1)
              .where((s) => _autoplayQueuedIds.contains(s.id))
              .length
          : 0;
      final maxToAdd = math.max(0, _targetAutoplayAheadCount - currentUpcomingAutoplay);
      if (maxToAdd == 0) return const [];

      final existingIds = _queue.map((s) => s.id).toSet();
      final appended = <Song>[];
      for (final r in recs) {
        if (appended.length >= maxToAdd) break;
        if (existingIds.add(r.id) &&
            !_sessionPlayedIds.contains(r.id) &&
            !_sessionSkippedIds.contains(r.id) &&
            !extraExcludeIds.contains(r.id)) {
          _queue.add(r);
          _autoplayQueuedIds.add(r.id);
          appended.add(r);
        }
      }
      if (appended.isNotEmpty) {
        _triggerNextTrackPrefetch();
        unawaited(_saveCurrentSession());
        if (!_isDisposed && !_stateChangeController.isClosed) {
          _stateChangeController.add(null);
        }
      }
      return appended;
    } catch (e) {
      if (_inflightAutoplaySeedId == seed.id) {
        _inflightAutoplayFuture = null;
        _inflightAutoplaySeedId = null;
      }
      debugPrint('AudioService: Autoplay prefetch error: $e');
      return const [];
    }
  }

  Future<void> _continueWithAutoplayOnTrackEnd() async {
    final seed = _currentSong;
    final opToken = _playOperationToken;
    if (seed == null || seed.isPodcast || _isPausedByUser || _isDisposed) {
      _isPlaying = false;
      _updateNotification();
      if (!_isDisposed && !_stateChangeController.isClosed) {
        _stateChangeController.add(null);
      }
      return;
    }

    await _prefetchAutoplayRecommendations(seed, opToken, forceWhenEmpty: true);
    if (_isDisposed || _isPausedByUser || opToken != _playOperationToken) {
      return;
    }

    if (hasNext) {
      await _advanceToNextOnTrackEnd();
    } else {
      _isPlaying = false;
      _updateNotification();
      if (!_isDisposed && !_stateChangeController.isClosed) {
        _stateChangeController.add(null);
      }
    }
  }

  Future<void> _advanceToNextOnTrackEnd() async {
    if (hasNext) {
      _currentIndex++;
      await _playCurrent();
    }
  }

  void _markCurrentTrackCompleted() {
    final song = _currentSong;
    _currentTrackCompleted = true;
    if (song == null || song.isPodcast) return;
    _lastCompletedTrack = song;
    _recordNonSkippedSessionTrack(song);
    final effDurSec = _duration.inSeconds > 0 ? _duration.inSeconds : song.duration;
    final listenedSec = effDurSec > 0
        ? effDurSec
        : math.max(_currentTrackListenedMs ~/ 1000, _position.inSeconds);
    unawaited(
      DatabaseService.recordTrackPlaybackSignal(
        song: song,
        listenedSeconds: listenedSec,
        trackDurationSeconds: effDurSec,
        completed: true,
        sessionKey: _activeSessionKey,
        bumpTasteVersion: true,
      ),
    );
  }

  /// Exposes track-end handling for deterministic unit tests.
  @visibleForTesting
  Future<void> handleTrackEndedForTesting() async {
    _markCurrentTrackCompleted();
    if (_loopMode == MelodyLoopMode.one) {
      await seek(Duration.zero);
      return;
    }
    if (hasNext) {
      await _advanceToNextOnTrackEnd();
      return;
    }
    if (_loopMode == MelodyLoopMode.all && _queue.isNotEmpty) {
      _currentIndex = 0;
      await _playCurrent();
      return;
    }
    await _continueWithAutoplayOnTrackEnd();
  }

  /// Seeds a song/queue state synchronously for unit tests without invoking ExoPlayer.
  @visibleForTesting
  void seedQueueForTesting(
    List<Song> songs, {
    int currentIndex = 0,
    Set<String> autoplayQueuedIds = const {},
    Set<String> userQueuedIds = const {},
    Song? lastCompletedTrack,
    bool currentTrackWasAutoplay = false,
    List<Song> sessionNonSkippedTracks = const [],
  }) {
    _cancelStartupStallWatchdog();
    _startupStallRetriedForCurrentTrack = false;
    _hasHadPlaybackProgress = false;
    _currentPlaybackUsedLocalUri = false;
    _currentPlaybackLocalUri = null;
    _currentPlaybackLocalThumbPath = null;
    _lastPrefetchedQueueTargetKey = null;
    _lastProgressPrewarmKey = null;
    _queue
      ..clear()
      ..addAll(songs);
    _userQueuedIds
      ..clear()
      ..addAll(userQueuedIds);
    _autoplayQueuedIds
      ..clear()
      ..addAll(autoplayQueuedIds);
    _sessionSkippedIds.clear();
    _sessionSkippedArtists.clear();
    _sessionNonSkippedTracks
      ..clear()
      ..addAll(sessionNonSkippedTracks);
    _lastCompletedTrack = lastCompletedTrack;
    _currentTrackWasAutoplay = currentTrackWasAutoplay;
    _currentTrackCompleted = false;
    _currentTrackListenedMs = 0;
    _recorded50PctForCurrentTrack = false;
    _recorded80PctForCurrentTrack = false;
    _autoplayClearedByUser = false;
    _isPausedByUser = false;
    if (_queue.isEmpty) {
      _currentIndex = -1;
      _currentSong = null;
      _duration = Duration.zero;
    } else {
      _currentIndex = currentIndex.clamp(0, _queue.length - 1);
      _currentSong = _queue[_currentIndex];
      _duration = Duration(seconds: _currentSong!.duration);
      if (autoplayQueuedIds.contains(_currentSong!.id)) {
        _currentTrackWasAutoplay = true;
        _autoplayQueuedIds.remove(_currentSong!.id);
      }
      _recordSessionPlayed(_currentSong!);
      _recordNonSkippedSessionTrack(_currentSong!);
    }
    _position = Duration.zero;
    _emitPositionChange(Duration.zero);
    _setBufferedPosition(Duration.zero);
  }

  bool _isLocalTrack(Song song) {
    if (identical(song, _currentSong) && _currentPlaybackUsedLocalUri) {
      return true;
    }
    final direct = song.localUri?.trim() ?? '';
    if (direct.startsWith('content://') || direct.startsWith('file://')) {
      return true;
    }
    return song.isLocal ||
        song.hasLocalSource ||
        _lookupLocalSourceSync(song) != null;
  }

  void _maybeTriggerProgressPrewarm(Duration pos) {
    if (_isDisposed || _isPausedByUser || _currentSong == null) return;
    if (_currentIndex < 0 || _currentIndex + 1 >= _queue.length) return;
    final effectiveDuration = _duration > Duration.zero
        ? _duration
        : Duration(seconds: _currentSong!.duration);
    final passed15s = pos >= const Duration(seconds: 15);
    final passed35Pct = effectiveDuration > Duration.zero &&
        pos.inMilliseconds >= (effectiveDuration.inMilliseconds * 0.35).round();
    if (passed15s || passed35Pct) {
      _triggerNextTrackPrefetch(fromProgress: true);
    }
  }

  void _triggerNextTrackPrefetch({bool fromProgress = false}) {
    if (_isDisposed || _currentIndex < 0 || _currentIndex + 1 >= _queue.length) {
      return;
    }
    final nextTrack = _queue[_currentIndex + 1];
    if (_isLocalTrack(nextTrack)) {
      return;
    }
    final targetKey = '${_currentSong?.id ?? ""}->${nextTrack.id}';
    if (fromProgress) {
      if (_lastProgressPrewarmKey == targetKey) return;
      _lastProgressPrewarmKey = targetKey;
    } else {
      if (_lastPrefetchedQueueTargetKey == targetKey) return;
      _lastPrefetchedQueueTargetKey = targetKey;
    }
    unawaited(_prefetchTrack(nextTrack));
  }

  Future<void> _prefetchTrack(Song song) async {
    if (_isDisposed || _isLocalTrack(song)) {
      return;
    }
    final override = prewarmHandlerOverride;
    if (override != null) {
      try {
        await override(song);
      } catch (_) {}
      return;
    }
    try {
      debugPrint('AudioService: Pre-fetching next track in queue: "${song.title}" (${song.id})');
      final url = await StreamResolverService.resolveAudioStreamUrl(
        song.id,
        songTitle: song.title,
        artist: song.artist,
        optimistic: true,
        isSpeculative: true,
      );
      // Pre-cache first 5-8 seconds (~128KB) to disk
      await AudioCacheService.prefetchHead(song.id, url);
    } catch (e) {
      debugPrint('Next-track prefetch error for ${song.id}: $e');
    }
  }

  void _handleTrackEnded() {
    // If the track was paused by the user when a stale completion event fires, do NOT auto-restart
    if (_isPausedByUser) {
      debugPrint('AudioService: Track completion received while paused by user. Marking recovery pending.');
      _needsStreamRecovery = true;
      return;
    }

    final isLocalTrack = _currentPlaybackUsedLocalUri ||
        (_currentSong != null &&
            (_currentSong!.isLocal || _currentSong!.id.startsWith('local_')));

    // Detect premature track completion during active playback (remote streams only)
    if (!isLocalTrack &&
        _currentSong != null &&
        _duration > const Duration(seconds: 30) &&
        _position < _duration - const Duration(seconds: 15)) {
      if ((_position.inSeconds - _lastRecoveryPosition.inSeconds).abs() <= 2) {
        _recoveryAttempts++;
      } else {
        _lastRecoveryPosition = _position;
        _recoveryAttempts = 1;
      }

      if (_recoveryAttempts <= 2) {
        debugPrint(
            'AudioService: Premature track end at $_position of $_duration (attempt $_recoveryAttempts/2). Resuming stream seamlessly...');
        unawaited(_recoverStreamAtPosition(_position));
        return;
      } else {
        debugPrint('AudioService: Max recovery attempts reached at $_position. Continuing to next track.');
      }
    }

    _recoveryAttempts = 0;
    _lastRecoveryPosition = Duration.zero;
    _markCurrentTrackCompleted();

    if (_loopMode == MelodyLoopMode.one) {
      seek(Duration.zero);
      unawaited(_player.play().catchError((e) {
        LogService.error('Loop one play error: $e', tag: 'AudioPlayer');
      }));
    } else if (hasNext) {
      unawaited(_advanceToNextOnTrackEnd());
    } else if (_loopMode == MelodyLoopMode.all && _queue.isNotEmpty) {
      _currentIndex = 0;
      _playCurrent();
    } else {
      unawaited(_continueWithAutoplayOnTrackEnd());
    }
  }

  bool get hasNext => _currentIndex + 1 < _queue.length;
  bool get hasPrev => _currentIndex > 0;

  Future<void> _handleEarlyAutoplaySkip(Song skippedTrack) async {
    final droppedAutoplayTracks = <Song>[];
    final droppedAutoplayIds = <String>{};
    if (_currentIndex >= 0 && _currentIndex + 1 < _queue.length) {
      final keptUpcoming = <Song>[];
      for (int i = _currentIndex + 1; i < _queue.length; i++) {
        final item = _queue[i];
        if (_autoplayQueuedIds.contains(item.id) &&
            !_userQueuedIds.contains(item.id)) {
          _autoplayQueuedIds.remove(item.id);
          droppedAutoplayIds.add(item.id);
          droppedAutoplayTracks.add(item);
        } else {
          keptUpcoming.add(item);
        }
      }
      _queue.removeRange(_currentIndex + 1, _queue.length);
      _queue.addAll(keptUpcoming);
    }

    _inflightAutoplayFuture = null;
    _inflightAutoplaySeedId = null;

    Song selectReseedTrack() {
      final completed = _lastCompletedTrack;
      if (completed != null &&
          completed.id != skippedTrack.id &&
          !_sessionSkippedIds.contains(completed.id)) {
        return completed;
      }
      for (final candidate in _sessionNonSkippedTracks.reversed) {
        if (candidate.id != skippedTrack.id &&
            !_sessionSkippedIds.contains(candidate.id)) {
          return candidate;
        }
      }
      final profile = RecommendationService.getUserTasteProfile();
      for (final seed in [...profile.topSeedSongs, ...DatabaseService.getLikedSongs()]) {
        if (seed.isPodcast ||
            seed.id == skippedTrack.id ||
            _sessionSkippedIds.contains(seed.id)) {
          continue;
        }
        final ak = RecommendationService.primaryArtistKey(seed.artist);
        if (ak.isNotEmpty && _sessionSkippedArtists.contains(ak)) {
          continue;
        }
        return seed;
      }
      return skippedTrack;
    }

    final reseedTrack = selectReseedTrack();

    void restoreUnplayedAutoplayFallback() {
      if (_isDisposed || _autoplayClearedByUser || droppedAutoplayTracks.isEmpty) {
        return;
      }
      final existingIds = _queue.map((s) => s.id).toSet();
      bool restoredAny = false;
      for (final track in droppedAutoplayTracks) {
        if (track.id == skippedTrack.id ||
            track.id == _currentSong?.id ||
            _userQueuedIds.contains(track.id)) {
          continue;
        }
        if (existingIds.add(track.id)) {
          _queue.add(track);
          _autoplayQueuedIds.add(track.id);
          restoredAny = true;
        }
      }
      _pruneQueueTagSetsFrom(_currentIndex + 1);
      if (restoredAny) {
        _triggerNextTrackPrefetch();
        unawaited(_saveCurrentSession());
        _emitStateChange();
      }
    }

    if (hasNext) {
      _currentIndex++;
      await _playCurrent(suppressAutoplayPrefetch: true);
      final opToken = _playOperationToken;
      if (!_isDisposed && !_isPausedByUser) {
        final appended = await _prefetchAutoplayRecommendations(
          reseedTrack,
          opToken,
          forceWhenEmpty: true,
          extraExcludeIds: droppedAutoplayIds,
          bypassInflight: true,
        );
        if (appended.isEmpty &&
            !_isDisposed &&
            !_isPausedByUser &&
            opToken == _playOperationToken) {
          restoreUnplayedAutoplayFallback();
        } else {
          _triggerNextTrackPrefetch();
        }
      }
      return;
    }

    final opToken = _playOperationToken;
    final appended = await _prefetchAutoplayRecommendations(
      reseedTrack,
      opToken,
      forceWhenEmpty: true,
      extraExcludeIds: droppedAutoplayIds,
      bypassInflight: true,
    );
    if (_isDisposed || opToken != _playOperationToken) return;
    if (appended.isEmpty) {
      restoreUnplayedAutoplayFallback();
    }
    if (hasNext) {
      _currentIndex++;
      await _playCurrent(suppressAutoplayPrefetch: true);
      _triggerNextTrackPrefetch();
    } else {
      unawaited(_saveCurrentSession());
      _emitStateChange();
    }
  }

  Future<void> playNext() async {
    final outgoing = _currentSong;
    final wasAutoplay = _currentTrackWasAutoplay;
    final alreadyCompleted = _currentTrackCompleted;
    final listenedSec = math.max(_currentTrackListenedMs ~/ 1000, _position.inSeconds);
    final effDurSec = outgoing != null
        ? (_duration.inSeconds > 0 ? _duration.inSeconds : outgoing.duration)
        : 0;
    final isUnder20s = listenedSec < 20;
    final isEarlySkip = outgoing != null &&
        !outgoing.isPodcast &&
        !alreadyCompleted &&
        (isUnder20s || (effDurSec > 0 && (listenedSec / effDurSec) < 0.25));

    if (outgoing != null && !outgoing.isPodcast && !alreadyCompleted) {
      if (isEarlySkip) {
        _recordSkippedSessionTrack(outgoing);
        unawaited(
          DatabaseService.recordTrackPlaybackSignal(
            song: outgoing,
            listenedSeconds: listenedSec,
            trackDurationSeconds: effDurSec,
            isEarlySkip: true,
            sessionKey: _activeSessionKey,
            bumpTasteVersion: true,
          ),
        );
      } else {
        final completed80 = effDurSec > 0 && (listenedSec / effDurSec) >= 0.80;
        if (completed80) {
          _lastCompletedTrack = outgoing;
        }
        _recordNonSkippedSessionTrack(outgoing);
        unawaited(
          DatabaseService.recordTrackPlaybackSignal(
            song: outgoing,
            listenedSeconds: listenedSec,
            trackDurationSeconds: effDurSec,
            completed: completed80,
            sessionKey: _activeSessionKey,
            bumpTasteVersion: true,
          ),
        );
      }
    }

    if (outgoing != null &&
        wasAutoplay &&
        isUnder20s &&
        !alreadyCompleted &&
        !outgoing.isPodcast) {
      await _handleEarlyAutoplaySkip(outgoing);
      return;
    }

    if (hasNext) {
      _currentIndex++;
      await _playCurrent();
    }
  }

  Future<void> jumpToQueueIndex(int index) async {
    if (index < 0 || index >= _queue.length || index == _currentIndex) return;
    if (index == _currentIndex + 1) {
      await playNext();
      return;
    }
    _finalizeOutgoingTrackTelemetry();
    _currentIndex = index;
    _pruneQueueTagSetsFrom(index);
    await _playCurrent();
  }

  Future<void> playPrevious() async {
    if (_position.inSeconds > 3) {
      await seek(Duration.zero);
    } else if (hasPrev) {
      _currentIndex--;
      await _playCurrent();
    } else {
      await seek(Duration.zero);
    }
  }

  Future<void> resume() async {
    if (_currentSong == null) return;
    _isPausedByUser = false;
    final opToken = ++_playOperationToken;

    try {
      if (!_needsStreamRecovery && _player.processingState != ProcessingState.idle) {
        if (_player.processingState == ProcessingState.completed) {
          _hasHandledCompletion = false;
          _lastTrackedPosition = Duration.zero;
          _position = Duration.zero;
          _emitPositionChange(Duration.zero);
          await _player.seek(Duration.zero);
          if (opToken != _playOperationToken || _isPausedByUser) return;
        }
        try {
          final session = await AudioSession.instance;
          await session.setActive(true);
        } catch (_) {}
        unawaited(_player.play().catchError((e) {
          LogService.error('Error in resume play: $e', tag: 'AudioPlayer');
        }));
      } else if (_position > Duration.zero) {
        _needsStreamRecovery = false;
        await _recoverStreamAtPosition(_position, token: opToken);
        return;
      } else {
        _needsStreamRecovery = false;
        await _playCurrent(token: opToken);
        return;
      }
      if (opToken != _playOperationToken || _isPausedByUser) return;
      _isPlaying = true;
      LogService.recordBreadcrumb('Playback resumed at $_position', category: 'playback');
      _updateNotification();
      _stateChangeController.add(null);
    } catch (e) {
      debugPrint('Resume error: $e. Retrying playback at position...');
      LogService.warning('Resume error: $e. Retrying playback at position...', tag: 'AudioPlayer');
      if (_position > Duration.zero) {
        await _recoverStreamAtPosition(_position, token: opToken);
      } else {
        await _playCurrent(token: opToken);
      }
    }
  }

  Future<void> pause() async {
    _captureListeningProgress(_player.position, maxDeltaMs: 5000);
    _flushListeningTime();
    _cancelStartupStallWatchdog();
    _isPausedByUser = true;
    _playOperationToken++;
    _isLoading = false;
    _position = _player.position;
    try {
      await _player.pause();
    } catch (_) {}
    _isPlaying = false;
    _position = _player.position;
    _emitPositionChange(_position);
    LogService.recordBreadcrumb('Playback paused at $_position', category: 'playback');
    _updateNotification();
    _emitStateChange();
    unawaited(_saveCurrentSession());
  }

  Future<void> stop() async {
    _captureListeningProgress(_player.position, maxDeltaMs: 5000);
    _flushListeningTime(resetRemainder: true);
    _cancelStartupStallWatchdog();
    _activeSessionSong = null;
    _activeSessionKey = null;
    _isPausedByUser = true;
    _playOperationToken++;
    _needsStreamRecovery = false;
    _recoveryAttempts = 0;
    _hasHandledCompletion = false;
    _isLoading = false;
    unawaited(_saveCurrentSession());
    try {
      await _player.stop();
    } catch (_) {}
    _isPlaying = false;
    _position = Duration.zero;
    _setBufferedPosition(Duration.zero);
    _emitPositionChange(Duration.zero);
    LogService.recordBreadcrumb('Playback stopped', category: 'playback');
    _updateNotification();
    _emitStateChange();
  }

  Future<void> togglePlayPause() async {
    if (_isPlaying || (_isLoading && !_isPausedByUser)) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> seek(Duration position) async {
    _captureListeningProgress(_player.position, maxDeltaMs: 5000);
    _flushListeningTime();
    _lastTrackedPosition = position;
    _position = position;
    if (position > Duration.zero) {
      _hasHadPlaybackProgress = true;
      _cancelStartupStallWatchdog();
    }
    if (_duration <= Duration.zero || position < _duration - const Duration(seconds: 2)) {
      _hasHandledCompletion = false;
    }
    LogService.recordBreadcrumb('Playback seek to $position', category: 'playback');
    _updateNotification();
    _emitPositionChange(position);

    try {
      await _player.seek(position);
    } catch (e) {
      if (_currentPlaybackUsedLocalUri ||
          (_currentSong != null &&
              (_currentSong!.isLocal || _currentSong!.id.startsWith('local_')))) {
        LogService.warning('AudioService: Local track seek error ($e)', tag: 'AudioPlayer');
        return;
      }
      debugPrint('AudioService: Seek error ($e). Re-resolving stream and resuming at $position...');
      LogService.warning('Seek error ($e). Attempting stream recovery at $position', tag: 'AudioPlayer');
      if (_currentSong != null) {
        StreamResolverService.invalidateCache(_currentSong!.id);
        AudioCacheService.evict(_currentSong!.id);
      }
      await _recoverStreamAtPosition(position);
    }
  }

  Future<void> _recoverStreamAtPosition(Duration position, {int? token}) async {
    if (_currentSong == null || _isRecoveringStream) return;
    _isRecoveringStream = true;
    _lastTrackedPosition = position;
    final opToken = token ?? ++_playOperationToken;
    _hasHandledCompletion = false;
    try {
      _isLoading = true;
      _stateChangeController.add(null);

      final localCandidate = _lookupLocalSourceSync(_currentSong!);
      String? verifiedLocalUri;
      if (localCandidate != null) {
        final readable = await _localAudio.isLocalUriReadable(localCandidate.uri);
        if (readable) {
          verifiedLocalUri = localCandidate.uri;
        } else {
          _evictStaleLocalCandidate(_currentSong!, localCandidate);
        }
      }
      final String directUrl;
      if (verifiedLocalUri != null) {
        _currentPlaybackUsedLocalUri = true;
        directUrl = verifiedLocalUri;
      } else {
        _currentPlaybackUsedLocalUri = false;
        StreamResolverService.invalidateCache(_currentSong!.id);
        directUrl = await _resolveStreamUrl(
          _currentSong!,
          optimistic: false,
          skipCompanionProxy: true,
        );
      }

      if (opToken != _playOperationToken || _isPausedByUser) return;

      final directSource = _createAudioSource(directUrl);

      try {
        _isPreparingSource = true;
        try {
          await _player
              .setAudioSource(directSource, initialPosition: position)
              .timeout(const Duration(seconds: 10));
        } finally {
          _isPreparingSource = false;
        }
        if ((_playbackSpeed - 1.0).abs() > 0.01) {
          try {
            await _player.setSpeed(_playbackSpeed);
          } catch (_) {}
        }
        if (opToken != _playOperationToken || _isPausedByUser) {
          try {
            await _player.pause();
          } catch (_) {}
          return;
        }

        try {
          final session = await AudioSession.instance;
          await session.setActive(true);
        } catch (_) {}

        unawaited(_player.play().catchError((Object e) {
          LogService.error('AudioPlayer recovery play error: $e', tag: 'AudioPlayer');
          _handlePlaybackStreamError(e);
        }));
      } catch (pe) {
        // Immediately cancel native ExoPlayer on timeout or error
        try {
          await _player.stop();
        } catch (_) {}

        _logPlayerException(pe, directUrl);
        if (verifiedLocalUri == null) {
          StreamResolverService.invalidateCache(_currentSong!.id);
        }
        rethrow;
      }

      if (opToken != _playOperationToken || _isPausedByUser) {
        try {
          await _player.pause();
        } catch (_) {}
        return;
      }

      _isPlaying = true;
      _updateNotification();
    } catch (err) {
      debugPrint('AudioService: Recovery at position failed: $err');
      LogService.error('Recovery at position failed: $err', tag: 'AudioPlayer');
    } finally {
      _isRecoveringStream = false;
      if (opToken == _playOperationToken) {
        _isLoading = false;
        _stateChangeController.add(null);
      }
    }
  }

  Future<void> _handleIdleTeardown() async {
    LogService.recordBreadcrumb('AudioService: 15-minute idleTeardown triggered from native', category: 'lifecycle');
    await _saveCurrentSession();
    await stop();
  }

  Future<void> _saveCurrentSession() async {
    if (_currentSong == null) return;
    try {
      await DatabaseService.savePlaybackSession(
        song: _currentSong!,
        position: _position,
        duration: _duration,
        queue: _queue.take(100).toList(),
        queueIndex: _currentIndex,
      );
    } catch (e) {
      debugPrint('AudioService: Error saving playback session: $e');
    }
  }

  Future<bool> restoreLastSession() async {
    try {
      final session = await DatabaseService.getLastPlaybackSession();
      if (session == null) return false;

      // Check if session was updated within the last 7 days
      final age = DateTime.now().difference(session.updatedAt);
      if (age > const Duration(days: 7)) {
        await DatabaseService.clearPlaybackSession();
        return false;
      }

      _currentSong = session.song;
      _queue.clear();
      _queue.addAll(session.queue.isNotEmpty ? session.queue : [session.song]);
      _currentIndex = (session.queueIndex >= 0 && session.queueIndex < _queue.length)
          ? session.queueIndex
          : _queue.indexWhere((s) => s.id == session.song.id);
      if (_currentIndex == -1) _currentIndex = 0;

      _position = session.position;
      _lastTrackedPosition = _position;
      _pendingListeningMs = 0;
      _duration = session.duration > Duration.zero
          ? session.duration
          : Duration(seconds: session.song.duration);

      _isPlaying = false;
      _isPausedByUser = true;
      _needsStreamRecovery = true;
      _hasHandledCompletion = false;

      _emitPositionChange(_position);
      _emitSongChange(_currentSong);
      _emitStateChange();

      _updateNotification();
      LogService.recordBreadcrumb(
        'Restored previous playback session: "${session.song.title}" at $_position',
        category: 'playback',
      );
      return true;
    } catch (e) {
      debugPrint('AudioService: Error restoring playback session: $e');
      return false;
    }
  }

  void toggleShuffle() {
    _isShuffle = !_isShuffle;
    if (_isShuffle && _queue.isNotEmpty && _currentSong != null) {
      final current = _currentSong!;
      final rest = _queue.where((s) => s.id != current.id).toList()..shuffle();
      _queue.clear();
      _queue.add(current);
      _queue.addAll(rest);
      _currentIndex = 0;
      _triggerNextTrackPrefetch();
    }
    _emitStateChange();
  }

  void cycleLoopMode() {
    switch (_loopMode) {
      case MelodyLoopMode.off:
        _loopMode = MelodyLoopMode.all;
        break;
      case MelodyLoopMode.all:
        _loopMode = MelodyLoopMode.one;
        break;
      case MelodyLoopMode.one:
        _loopMode = MelodyLoopMode.off;
        break;
    }
    _stateChangeController.add(null);
  }

  Future<void> setPlaybackSpeed(double speed) async {
    final clamped = speed.clamp(0.5, 2.5).toDouble();
    _playbackSpeed = clamped;
    try {
      await _player.setSpeed(clamped);
    } catch (e) {
      debugPrint('AudioService: setSpeed($clamped) skipped: $e');
    }
    _stateChangeController.add(null);
  }

  /// Applies [enabled] skip-silence mode safely on the underlying audio player.
  Future<void> setSkipSilence(bool enabled) async {
    _skipSilence = enabled;
    try {
      await _player.setSkipSilenceEnabled(enabled);
    } catch (e) {
      debugPrint('AudioService: setSkipSilenceEnabled($enabled) skipped: $e');
    }
    _stateChangeController.add(null);
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= _queue.length) return;
    final removed = _queue.removeAt(index);
    _userQueuedIds.remove(removed.id);
    _autoplayQueuedIds.remove(removed.id);
    if (index < _currentIndex) {
      _currentIndex--;
    } else if (index == _currentIndex) {
      if (_currentIndex < _queue.length) {
        _playCurrent();
      } else if (_queue.isNotEmpty) {
        _currentIndex = 0;
        _playCurrent();
      } else {
        _cancelStartupStallWatchdog();
        _playOperationToken++;
        unawaited(_player.stop().catchError((_) {}));
        _currentSong = null;
        _currentIndex = -1;
        _isPlaying = false;
        _isLoading = false;
        _position = Duration.zero;
        _duration = Duration.zero;
        _setBufferedPosition(Duration.zero);
        _emitPositionChange(Duration.zero);
        _emitSongChange(null);
        _updateNotification();
      }
    } else if (index == _currentIndex + 1) {
      _triggerNextTrackPrefetch();
    }
    if (_currentSong != null &&
        !_currentSong!.isPodcast &&
        !_autoplayClearedByUser) {
      _scheduleAutoplayPrefetchIfNeeded(_currentSong!, _playOperationToken);
    }
    unawaited(_saveCurrentSession());
    _stateChangeController.add(null);
  }

  /// Inserts [song] at the top of the upcoming queue (`currentIndex + 1`) so it
  /// plays immediately after the current track finishes, ahead of any autoplay items.
  void addToQueue(Song song) {
    _insertAtTopOfUpcomingQueue(song);
  }

  /// Places [song] at `currentIndex + 1` to play next right after the current track.
  void playNextInQueue(Song song) {
    _insertAtTopOfUpcomingQueue(song);
  }

  void _insertAtTopOfUpcomingQueue(Song song) {
    if (_currentSong == null ||
        _currentIndex < 0 ||
        _currentIndex >= _queue.length) {
      _queue.clear();
      _queue.add(song);
      _currentIndex = 0;
      _userQueuedIds.remove(song.id);
      _autoplayQueuedIds.remove(song.id);
      _autoplayClearedByUser = false;
      _playCurrent();
      return;
    }

    if (song.id == _currentSong!.id) return;

    final existingIdx = _queue.indexWhere((s) => s.id == song.id);
    if (existingIdx != -1 && existingIdx != _currentIndex) {
      _queue.removeAt(existingIdx);
      if (existingIdx < _currentIndex) _currentIndex--;
    }

    final insertIndex = (_currentIndex + 1).clamp(0, _queue.length);
    _queue.insert(insertIndex, song);
    _autoplayQueuedIds.remove(song.id);
    _userQueuedIds.add(song.id);
    _autoplayClearedByUser = false;

    _triggerNextTrackPrefetch();
    unawaited(_saveCurrentSession());
    _stateChangeController.add(null);
  }

  /// Reorders an upcoming queue item from [oldIndex] to [newIndex] (both > currentIndex).
  void reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex <= _currentIndex || oldIndex >= _queue.length) return;
    if (newIndex <= _currentIndex || newIndex >= _queue.length) return;
    if (oldIndex == newIndex) return;

    final moved = _queue.removeAt(oldIndex);
    _queue.insert(newIndex, moved);

    _triggerNextTrackPrefetch();
    unawaited(_saveCurrentSession());
    _stateChangeController.add(null);
  }

  void clearQueue() {
    _userQueuedIds.clear();
    _autoplayQueuedIds.clear();
    _autoplayClearedByUser = true;
    if (_currentSong != null) {
      _queue.clear();
      _queue.add(_currentSong!);
      _currentIndex = 0;
    } else {
      _queue.clear();
      _currentIndex = -1;
    }
    unawaited(_saveCurrentSession());
    _stateChangeController.add(null);
  }

  void dispose() {
    _isDisposed = true;
    _cancelStartupStallWatchdog();
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    _bufferedPositionSub?.cancel();
    _durationSub?.cancel();
    _playbackEventSub?.cancel();
    _noisySub?.cancel();
    _playerStateSub = null;
    _positionSub = null;
    _bufferedPositionSub = null;
    _durationSub = null;
    _playbackEventSub = null;
    _noisySub = null;
    if (_methodChannelRegistered) {
      _methodChannelRegistered = false;
      try {
        const MethodChannel('com.melody.music/playback').setMethodCallHandler(null);
      } catch (_) {}
    }
    _flushListeningTime(resetRemainder: true);
    try {
      const MethodChannel('com.melody.music/playback').invokeMethod('hideNotification');
    } catch (_) {}
    _positionNotifier.dispose();
    _bufferedPositionNotifier.dispose();
    _player.dispose();
    StreamResolverService.dispose();
    _songChangeController.close();
    _stateChangeController.close();
    _positionChangeController.close();
  }
}
