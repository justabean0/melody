import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'stream_resolver_service.dart';

class _HeadMeta {
  final int totalLength;
  final String mimeType;
  final int? itag;

  const _HeadMeta({
    required this.totalLength,
    required this.mimeType,
    this.itag,
  });

  String toJsonString() => jsonEncode({
        'totalLength': totalLength,
        'mimeType': mimeType,
        if (itag != null) 'itag': itag,
      });

  static _HeadMeta? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          final total = (decoded['totalLength'] as num?)?.toInt() ?? 0;
          final mime = (decoded['mimeType']?.toString().trim() ?? '');
          final itag = (decoded['itag'] as num?)?.toInt();
          return _HeadMeta(
            totalLength: total < 0 ? 0 : total,
            mimeType: mime.isNotEmpty ? mime : 'audio/mp4',
            itag: itag,
          );
        }
      } catch (_) {
        return null;
      }
    }
    final legacyLen = int.tryParse(trimmed);
    if (legacyLen == null || legacyLen < 0) return null;
    return _HeadMeta(totalLength: legacyLen, mimeType: 'audio/mp4');
  }
}

/// Local 5-Second Audio Head Cache & Embedded Loopback Proxy
///
/// Ensures ZERO-DELAY playback startup by caching ONLY the first 5-8 seconds
/// (~128 KB) of songs on local storage. It deliberately NEVER downloads or caches
/// the full song, keeping device storage minimal (<5 MB max) while eliminating
/// network buffering delay.
class AudioCacheService {
  static HttpServer? _proxyServer;
  static int _port = 0;
  static Directory? _headsDir;
  static http.Client _httpClient = http.Client();
  static final Map<String, Future<void>> _perIdOps = {};

  /// Default head chunk size: 128 KB (~6-8 seconds of 128kbps AAC / Opus)
  static const int headChunkSize = 131072;

  /// Bounded upstream chunk size: 256 KB per request to avoid idle TCP drops while paused
  static const int upstreamChunkSize = 262144;

  static const String _defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  /// Max head files to keep on disk (~12.8 MB total for 100 songs)
  static const int maxCachedHeads = 100;

  static int get proxyPort => _port;
  static bool get isProxyRunning => _proxyServer != null;

  static Future<void> _runSerializedForId(
    String sanitizedId,
    Future<void> Function() action,
  ) {
    final prev = _perIdOps[sanitizedId] ?? Future<void>.value();
    final next = prev.catchError((_) {}).then((_) => action());
    _perIdOps[sanitizedId] = next;
    return next.whenComplete(() {
      if (identical(_perIdOps[sanitizedId], next)) {
        _perIdOps.remove(sanitizedId);
      }
    });
  }

  static int? _extractItag(Uri? uri) {
    if (uri == null) return null;
    final raw = uri.queryParameters['itag'];
    if (raw == null || raw.isEmpty) return null;
    return int.tryParse(raw);
  }

  static String _inferMimeType(
    Uri? uri, {
    String? headerContentType,
    int? itag,
  }) {
    final headerClean = (headerContentType ?? '').split(';').first.trim().toLowerCase();
    if (headerClean.startsWith('audio/')) {
      return headerClean;
    }
    final queryMime = (uri?.queryParameters['mime'] ?? '').split(';').first.trim().toLowerCase();
    if (queryMime.startsWith('audio/')) {
      return queryMime;
    }
    if (itag == 249 || itag == 250 || itag == 251) {
      return 'audio/webm';
    }
    if (itag == 139 || itag == 140 || itag == 141) {
      return 'audio/mp4';
    }
    if (itag == 171) {
      return 'audio/ogg';
    }
    return 'audio/mp4';
  }

  static ContentType _parseContentTypeSafe(String mimeType) {
    try {
      return ContentType.parse(mimeType);
    } catch (_) {
      return ContentType('audio', 'mp4');
    }
  }

  static bool _isValidHeadLength(int headLength, _HeadMeta meta) {
    if (headLength <= 0) return false;
    if (headLength > 1000) return true;
    return meta.totalLength > 0 && headLength == meta.totalLength;
  }

  static Future<void> _drainStreamQuietly(Stream<List<int>> stream) async {
    try {
      await stream.drain<void>();
    } catch (_) {}
  }

  static Future<Uint8List> _readCappedHeadBytes(
    Stream<List<int>> stream,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    final completer = Completer<Uint8List>();
    late final StreamSubscription<List<int>> sub;

    sub = stream.listen(
      (chunk) {
        if (completer.isCompleted || chunk.isEmpty) return;
        final remaining = maxBytes - builder.length;
        if (remaining <= 0) {
          completer.complete(builder.takeBytes());
          unawaited(sub.cancel().catchError((_) {}));
          return;
        }
        if (chunk.length >= remaining) {
          builder.add(chunk.sublist(0, remaining));
          completer.complete(builder.takeBytes());
          unawaited(sub.cancel().catchError((_) {}));
        } else {
          builder.add(chunk);
        }
      },
      onError: (Object err, StackTrace st) {
        if (!completer.isCompleted) {
          completer.completeError(err, st);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(builder.takeBytes());
        }
      },
      cancelOnError: true,
    );

    return completer.future.timeout(
      const Duration(seconds: 6),
      onTimeout: () async {
        await sub.cancel().catchError((_) {});
        return builder.takeBytes();
      },
    );
  }

  /// Initializes the 5-second head disk cache directory and embedded loopback proxy
  static Future<void> init() async {
    try {
      final baseDir = await getApplicationSupportDirectory();
      await _initWithBaseDir(baseDir, purgeLegacy: true);
    } catch (e) {
      debugPrint('AudioCacheService init warning: $e');
    }
  }

  @visibleForTesting
  static Future<void> initForTesting({required Directory baseDir}) async {
    await dispose();
    _httpClient = http.Client();
    await _initWithBaseDir(baseDir, purgeLegacy: false);
  }

  static Future<void> _initWithBaseDir(
    Directory baseDir, {
    required bool purgeLegacy,
  }) async {
    _headsDir = Directory('${baseDir.path}/melody_heads');
    if (!await _headsDir!.exists()) {
      await _headsDir!.create(recursive: true);
    }

    if (purgeLegacy) {
      final legacySongsDir = Directory('${baseDir.path}/melody_songs');
      if (await legacySongsDir.exists()) {
        try {
          await legacySongsDir.delete(recursive: true);
          debugPrint('AudioCacheService: Purged legacy full-song cache directory');
        } catch (_) {}
      }
    }

    _proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _port = _proxyServer!.port;
    debugPrint('AudioCacheService: Local 5s head caching proxy listening on port $_port');

    _proxyServer!.listen(_handleProxyRequest, onError: (e) {
      debugPrint('AudioCacheService: Proxy server error: $e');
    });
  }

  /// Handles incoming HTTP range streaming requests from AudioPlayer
  static Future<void> _handleProxyRequest(HttpRequest request) async {
    final response = request.response;
    try {
      // Security: Strictly enforce loopback connections only
      if (request.connectionInfo?.remoteAddress.isLoopback != true) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final id = (request.uri.queryParameters['id'] ?? '').replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      final rawRemoteUrl = request.uri.queryParameters['url'] ?? '';

      if (rawRemoteUrl.isEmpty) {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }

      final parsedUri = Uri.tryParse(Uri.decodeComponent(rawRemoteUrl));
      if (parsedUri == null || (!parsedUri.isScheme('http') && !parsedUri.isScheme('https'))) {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }
      Uri remoteUri = parsedUri;
      final incomingRange = request.headers.value(HttpHeaders.rangeHeader);

      int reqStart = 0;
      int? reqEnd;
      if (incomingRange != null) {
        final trimmed = incomingRange.trim();
        if (!trimmed.startsWith('bytes=')) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */*');
          await response.close();
          return;
        }
        final spec = trimmed.substring(6).trim();
        final parts = spec.split('-');
        if (parts.length != 2) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */*');
          await response.close();
          return;
        }
        final parsedStart = int.tryParse(parts[0]);
        if (parsedStart == null || parsedStart < 0) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */*');
          await response.close();
          return;
        }
        reqStart = parsedStart;
        if (parts[1].isNotEmpty) {
          final parsedEnd = int.tryParse(parts[1]);
          if (parsedEnd == null || parsedEnd < reqStart) {
            response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */*');
            await response.close();
            return;
          }
          reqEnd = parsedEnd;
        }
      }

      final headFile = File('${_headsDir?.path}/$id.head');
      final metaFile = File('${_headsDir?.path}/$id.meta');
      final hasHead = id.isNotEmpty && await headFile.exists() && await metaFile.exists();

      int totalLength = 0;
      Uint8List? headBytes;
      _HeadMeta? headMeta;

      if (hasHead) {
        headMeta = _HeadMeta.tryParse(await metaFile.readAsString());
        if (headMeta != null) {
          final candidateBytes = await headFile.readAsBytes();
          final remoteItag = _extractItag(remoteUri);
          final itagMatches = headMeta.itag == null ||
              remoteItag == null ||
              headMeta.itag == remoteItag;
          if (itagMatches && _isValidHeadLength(candidateBytes.length, headMeta)) {
            headBytes = candidateBytes;
            totalLength = headMeta.totalLength;
          }
        }
      }

      if (totalLength <= 0) {
        totalLength = int.tryParse(remoteUri.queryParameters['clen'] ?? '') ?? 0;
      }

      if (totalLength > 0 && reqStart >= totalLength) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalLength');
        await response.close();
        return;
      }

      // Fast-path: start inside or at beginning of cached 5s head
      if (headBytes != null && headMeta != null && reqStart < headBytes.length) {
        final effectiveMime = headMeta.mimeType.isNotEmpty
            ? headMeta.mimeType
            : _inferMimeType(remoteUri, itag: headMeta.itag);
        response.headers.contentType = _parseContentTypeSafe(effectiveMime);
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

        if (incomingRange == null) {
          response.statusCode = HttpStatus.ok;
          if (totalLength > 0) {
            response.headers.set(HttpHeaders.contentLengthHeader, totalLength.toString());
          }
          response.add(headBytes);
          await response.flush();

          if (totalLength <= 0 || headBytes.length < totalLength) {
            await _streamBoundedChunks(
              response: response,
              videoId: id,
              initialRemoteUri: remoteUri,
              startOffset: headBytes.length,
              endOffset: totalLength > 0 ? totalLength - 1 : null,
              expectedItag: headMeta.itag ?? _extractItag(remoteUri),
            );
          } else {
            await response.close();
          }
          return;
        }

        final int? effectiveEnd = totalLength > 0
            ? ((reqEnd != null && reqEnd < totalLength) ? reqEnd : totalLength - 1)
            : reqEnd;

        response.statusCode = HttpStatus.partialContent;
        if (effectiveEnd != null && totalLength > 0) {
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-$effectiveEnd/$totalLength');
          response.headers.set(HttpHeaders.contentLengthHeader, '${effectiveEnd - reqStart + 1}');
        } else if (effectiveEnd != null) {
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-$effectiveEnd/*');
          response.headers.set(HttpHeaders.contentLengthHeader, '${effectiveEnd - reqStart + 1}');
        } else {
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-*/*');
        }

        final headSliceEnd = (effectiveEnd != null && effectiveEnd + 1 < headBytes.length)
            ? effectiveEnd + 1
            : headBytes.length;
        response.add(headBytes.sublist(reqStart, headSliceEnd));
        await response.flush();

        if (effectiveEnd == null || headSliceEnd <= effectiveEnd) {
          await _streamBoundedChunks(
            response: response,
            videoId: id,
            initialRemoteUri: remoteUri,
            startOffset: headSliceEnd,
            endOffset: effectiveEnd,
            expectedItag: headMeta.itag ?? _extractItag(remoteUri),
          );
        } else {
          await response.close();
        }
        return;
      }

      // Passthrough / Seek beyond cached head:
      // Request initial chunk upstream to discover exact total length & content type if unknown
      var firstChunkEnd = reqStart + upstreamChunkSize - 1;
      if (reqEnd != null && reqEnd < firstChunkEnd) {
        firstChunkEnd = reqEnd;
      }
      if (totalLength > 0 && firstChunkEnd >= totalLength) {
        firstChunkEnd = totalLength - 1;
      }

      final probeReq = http.Request('GET', remoteUri)
        ..headers[HttpHeaders.rangeHeader] = 'bytes=$reqStart-$firstChunkEnd'
        ..headers['User-Agent'] = _defaultUserAgent;

      http.StreamedResponse remoteRes =
          await _httpClient.send(probeReq).timeout(const Duration(seconds: 6));

      // Handle stream expiration or 403/502/416
      if ((remoteRes.statusCode >= 400 || remoteRes.statusCode == HttpStatus.requestedRangeNotSatisfiable) && id.isNotEmpty) {
        await _drainStreamQuietly(remoteRes.stream);
        StreamResolverService.invalidateCache(id);
        await evict(id);
        try {
          final freshUrl = await StreamResolverService.resolveAudioStreamUrl(id, optimistic: false);
          remoteUri = Uri.parse(freshUrl);
          final retryReq = http.Request('GET', remoteUri)
            ..headers[HttpHeaders.rangeHeader] = 'bytes=$reqStart-$firstChunkEnd'
            ..headers['User-Agent'] = _defaultUserAgent;
          final retryRes =
              await _httpClient.send(retryReq).timeout(const Duration(seconds: 6));
          if (retryRes.statusCode < 400) {
            remoteRes = retryRes;
          } else {
            await _drainStreamQuietly(retryRes.stream);
          }
        } catch (_) {}
      }

      if (remoteRes.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        await _drainStreamQuietly(remoteRes.stream);
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalLength');
        await response.close();
        return;
      }

      if (remoteRes.statusCode >= 400) {
        await _drainStreamQuietly(remoteRes.stream);
        response.statusCode = remoteRes.statusCode;
        await response.close();
        return;
      }

      if (remoteRes.statusCode == HttpStatus.ok) {
        if (reqStart > 0) {
          // Upstream ignored Range header and returned full stream starting from 0.
          // Skip the first reqStart bytes.
          response.statusCode = HttpStatus.partialContent;
          final effectiveEnd = (reqEnd != null && reqEnd < totalLength) ? reqEnd : (totalLength > 0 ? totalLength - 1 : null);
          response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          if (effectiveEnd != null && totalLength > 0) {
            response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-$effectiveEnd/$totalLength');
            response.headers.set(HttpHeaders.contentLengthHeader, '${effectiveEnd - reqStart + 1}');
          }
          var skipped = 0;
          var sent = 0;
          await for (final chunk in remoteRes.stream) {
            if (skipped + chunk.length <= reqStart) {
              skipped += chunk.length;
              continue;
            }
            final sliceStart = (reqStart > skipped) ? reqStart - skipped : 0;
            skipped += chunk.length;
            final dataToSend = chunk.sublist(sliceStart);
            if (effectiveEnd != null && (reqStart + sent + dataToSend.length - 1 > effectiveEnd)) {
              final needed = effectiveEnd - (reqStart + sent) + 1;
              if (needed > 0) {
                response.add(dataToSend.sublist(0, needed));
                sent += needed;
              }
              break;
            } else {
              response.add(dataToSend);
              sent += dataToSend.length;
            }
          }
          await response.close();
          return;
        } else {
          // reqStart == 0
          response.statusCode = HttpStatus.ok;
          remoteRes.headers.forEach((name, value) {
            final lower = name.toLowerCase();
            if (lower != 'content-encoding' && lower != 'transfer-encoding' && lower != 'connection') {
              response.headers.set(name, value);
            }
          });
          await response.addStream(remoteRes.stream);
          await response.close();
          return;
        }
      }

      // Extract total length from Content-Range header: bytes start-end/total
      final cr = remoteRes.headers[HttpHeaders.contentRangeHeader] ?? '';
      if (cr.contains('/')) {
        final totalStr = cr.split('/').last.trim();
        totalLength = int.tryParse(totalStr) ?? totalLength;
      }
      if (totalLength <= 0) {
        totalLength = remoteRes.contentLength ?? 0;
      }

      final int? effectiveEnd = totalLength > 0
          ? ((reqEnd != null && reqEnd < totalLength) ? reqEnd : totalLength - 1)
          : reqEnd;

      response.statusCode = incomingRange == null ? HttpStatus.ok : HttpStatus.partialContent;
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (incomingRange != null) {
        if (effectiveEnd != null && totalLength > 0) {
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-$effectiveEnd/$totalLength');
          response.headers.set(HttpHeaders.contentLengthHeader, '${effectiveEnd - reqStart + 1}');
        } else if (effectiveEnd != null) {
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-$effectiveEnd/*');
          response.headers.set(HttpHeaders.contentLengthHeader, '${effectiveEnd - reqStart + 1}');
        } else {
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $reqStart-*/*');
        }
      } else if (totalLength > 0) {
        response.headers.set(HttpHeaders.contentLengthHeader, totalLength.toString());
      }

      final ct = remoteRes.headers[HttpHeaders.contentTypeHeader];
      response.headers.contentType = _parseContentTypeSafe(
        _inferMimeType(remoteUri, headerContentType: ct, itag: _extractItag(remoteUri)),
      );

      var currentOffset = reqStart;
      await for (final chunk in remoteRes.stream) {
        response.add(chunk);
        currentOffset += chunk.length;
      }
      await response.flush();

      if (effectiveEnd == null || currentOffset <= effectiveEnd) {
        await _streamBoundedChunks(
          response: response,
          videoId: id,
          initialRemoteUri: remoteUri,
          startOffset: currentOffset,
          endOffset: effectiveEnd,
          expectedItag: _extractItag(remoteUri),
        );
      } else {
        await response.close();
      }
    } catch (_) {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  /// Streams remaining bytes in bounded chunks (256 KB) with automatic retry and stream re-resolution
  static Future<void> _streamBoundedChunks({
    required HttpResponse response,
    required String videoId,
    required Uri initialRemoteUri,
    required int startOffset,
    required int? endOffset,
    int? expectedItag,
  }) async {
    var currentOffset = startOffset;
    var remoteUri = initialRemoteUri;

    try {
      while (endOffset == null || currentOffset <= endOffset) {
        var chunkEnd = currentOffset + upstreamChunkSize - 1;
        if (endOffset != null && chunkEnd > endOffset) {
          chunkEnd = endOffset;
        }
        final requestedBytes = chunkEnd - currentOffset + 1;

        int retries = 0;
        bool chunkSuccess = false;
        int receivedInChunk = 0;

        while (retries < 3 && !chunkSuccess) {
          try {
            final chunkReq = http.Request('GET', remoteUri)
              ..headers[HttpHeaders.rangeHeader] = 'bytes=$currentOffset-$chunkEnd'
              ..headers['User-Agent'] = _defaultUserAgent;

            final chunkRes = await _httpClient.send(chunkReq).timeout(const Duration(seconds: 8));

            if (chunkRes.statusCode == HttpStatus.partialContent ||
                (chunkRes.statusCode == HttpStatus.ok && currentOffset == 0)) {
              await for (final data in chunkRes.stream) {
                response.add(data);
                currentOffset += data.length;
                receivedInChunk += data.length;
              }
              await response.flush();
              chunkSuccess = true;
            } else if (chunkRes.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
              await _drainStreamQuietly(chunkRes.stream);
              debugPrint('AudioCacheService: Upstream 416 at $currentOffset-$chunkEnd. Terminating chunk stream cleanly.');
              return;
            } else if (chunkRes.statusCode >= 400) {
              await _drainStreamQuietly(chunkRes.stream);
              if (videoId.isNotEmpty) {
                StreamResolverService.invalidateCache(videoId);
                await evict(videoId);
                try {
                  final freshUrl = await StreamResolverService.resolveAudioStreamUrl(videoId, optimistic: false);
                  final freshUri = Uri.parse(freshUrl);
                  final freshItag = _extractItag(freshUri);
                  if (expectedItag != null && freshItag != null && expectedItag != freshItag) {
                    debugPrint(
                      'AudioCacheService: Aborting mid-stream re-resolution due to itag mismatch ($expectedItag != $freshItag)',
                    );
                    return;
                  }
                  remoteUri = freshUri;
                } catch (_) {}
              }
              retries++;
              if (retries < 3) await Future.delayed(Duration(milliseconds: 150 * retries));
            } else {
              await _drainStreamQuietly(chunkRes.stream);
              retries++;
              if (retries < 3) await Future.delayed(Duration(milliseconds: 150 * retries));
            }
          } on SocketException catch (_) {
            // Client player closed or seeked away
            return;
          } on HttpException catch (_) {
            return;
          } catch (e) {
            retries++;
            if (retries >= 3) {
              debugPrint('AudioCacheService: Chunk retry exhausted at $currentOffset: $e');
              return;
            }
            await Future.delayed(Duration(milliseconds: 150 * retries));
          }
        }

        if (!chunkSuccess || receivedInChunk <= 0) {
          break;
        }
        if (endOffset == null && receivedInChunk < requestedBytes) {
          // Natural EOF when total length was unknown
          break;
        }
      }
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  static Future<void> _evictUnlocked(String sanitizedId) async {
    if (_headsDir == null) return;
    try {
      final headFile = File('${_headsDir!.path}/$sanitizedId.head');
      final metaFile = File('${_headsDir!.path}/$sanitizedId.meta');
      try {
        if (await headFile.exists()) {
          await headFile.delete();
        }
      } on PathNotFoundException catch (_) {
      } on FileSystemException catch (_) {}
      try {
        if (await metaFile.exists()) {
          await metaFile.delete();
        }
      } on PathNotFoundException catch (_) {
      } on FileSystemException catch (_) {}
      debugPrint('AudioCacheService: Evicted head cache for $sanitizedId');
    } catch (e) {
      debugPrint('AudioCacheService: Error evicting head cache for $sanitizedId: $e');
    }
  }

  /// Evicts the cached head and metadata for a specific video ID.
  static Future<void> evict(String videoId) async {
    if (_headsDir == null) return;
    final sanitizedId = videoId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    if (sanitizedId.isEmpty) return;
    await _runSerializedForId(sanitizedId, () => _evictUnlocked(sanitizedId));
  }

  /// Pre-caches the first 5-8 seconds (~128 KB) of an upcoming or played track to disk
  static Future<void> prefetchHead(String videoId, String remoteUrl) async {
    if (_headsDir == null) return;
    final sanitizedId = videoId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    if (sanitizedId.isEmpty) return;

    await _runSerializedForId(sanitizedId, () async {
      try {
        final headFile = File('${_headsDir!.path}/$sanitizedId.head');
        final metaFile = File('${_headsDir!.path}/$sanitizedId.meta');
        final uri = Uri.tryParse(remoteUrl);
        if (uri == null) return;
        final requestedItag = _extractItag(uri);

        if (await headFile.exists() && await metaFile.exists()) {
          final parsedMeta = _HeadMeta.tryParse(await metaFile.readAsString());
          final existingHeadLen = await headFile.length();
          final itagMatches = parsedMeta != null &&
              (parsedMeta.itag == null ||
                  requestedItag == null ||
                  parsedMeta.itag == requestedItag);
          if (parsedMeta != null &&
              itagMatches &&
              _isValidHeadLength(existingHeadLen, parsedMeta)) {
            try {
              await headFile.setLastModified(DateTime.now());
            } catch (_) {}
            return; // Already cached and valid
          } else {
            await _evictUnlocked(sanitizedId);
          }
        }

        final req = http.Request('GET', uri)
          ..headers[HttpHeaders.rangeHeader] = 'bytes=0-${headChunkSize - 1}'
          ..headers['User-Agent'] = _defaultUserAgent;

        final streamedRes = await _httpClient.send(req).timeout(const Duration(seconds: 4));
        if (streamedRes.statusCode >= 400) {
          await _drainStreamQuietly(streamedRes.stream);
          await _evictUnlocked(sanitizedId);
          return;
        }

        final headerCt = (streamedRes.headers['content-type'] ?? '').split(';').first.trim().toLowerCase();
        if (headerCt.isNotEmpty &&
            !headerCt.startsWith('audio/') &&
            headerCt != 'application/octet-stream') {
          await _drainStreamQuietly(streamedRes.stream);
          await _evictUnlocked(sanitizedId);
          return;
        }

        if (streamedRes.statusCode == HttpStatus.ok ||
            streamedRes.statusCode == HttpStatus.partialContent) {
          int totalLength = int.tryParse(uri.queryParameters['clen'] ?? '') ?? 0;

          final contentRange = streamedRes.headers['content-range'] ?? '';
          if (totalLength == 0 && contentRange.contains('/')) {
            totalLength = int.tryParse(contentRange.split('/').last.trim()) ?? 0;
          }
          if (totalLength == 0 && streamedRes.statusCode == HttpStatus.ok) {
            totalLength = streamedRes.contentLength ?? 0;
          }

          final bytes = await _readCappedHeadBytes(streamedRes.stream, headChunkSize);
          if (totalLength == 0 &&
              streamedRes.statusCode == HttpStatus.ok &&
              bytes.length < headChunkSize) {
            totalLength = bytes.length;
          }

          final meta = _HeadMeta(
            totalLength: totalLength,
            mimeType: _inferMimeType(
              uri,
              headerContentType: headerCt,
              itag: requestedItag,
            ),
            itag: requestedItag,
          );

          if (_isValidHeadLength(bytes.length, meta)) {
            await headFile.writeAsBytes(bytes, flush: true);
            await metaFile.writeAsString(meta.toJsonString(), flush: true);
            debugPrint(
              'AudioCacheService: Pre-cached 5s head for $sanitizedId (${bytes.length} bytes, total: $totalLength, mime: ${meta.mimeType}, itag: ${meta.itag})',
            );

            // Keep head cache compact
            await _pruneHeadsCache();
          } else {
            await _evictUnlocked(sanitizedId);
          }
        } else {
          await _drainStreamQuietly(streamedRes.stream);
        }
      } catch (e) {
        debugPrint('AudioCacheService: Head prefetch skipped for $sanitizedId: $e');
      }
    });
  }

  /// Ensures the 5-second head for any played or listened-to song is cached on disk.
  static void ensureHeadCached(String videoId, String remoteUrl) {
    unawaited(prefetchHead(videoId, remoteUrl));
  }

  /// Prunes old 5s heads if cached count exceeds maxCachedHeads
  static Future<void> _pruneHeadsCache() async {
    if (_headsDir == null) return;
    try {
      final entities = await _headsDir!.list().toList();
      final headFiles = entities.whereType<File>().where((f) => f.path.endsWith('.head')).toList();
      if (headFiles.length > maxCachedHeads) {
        headFiles.sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
        final toRemove = headFiles.take(headFiles.length - maxCachedHeads);
        for (final f in toRemove) {
          final metaPath = f.path.replaceAll('.head', '.meta');
          try {
            await f.delete();
            final metaFile = File(metaPath);
            if (await metaFile.exists()) await metaFile.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Checks if the first 5-8 seconds are pre-cached on local storage and valid for [remoteUrl]
  static bool hasCachedHead(String videoId, {String? remoteUrl}) {
    if (_headsDir == null) return false;
    final sanitizedId = videoId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    if (sanitizedId.isEmpty) return false;
    final head = File('${_headsDir!.path}/$sanitizedId.head');
    final metaFile = File('${_headsDir!.path}/$sanitizedId.meta');
    if (!head.existsSync() || !metaFile.existsSync()) return false;
    final meta = _HeadMeta.tryParse(metaFile.readAsStringSync());
    if (meta == null) return false;
    if (!_isValidHeadLength(head.lengthSync(), meta)) return false;
    if (remoteUrl != null) {
      final remoteItag = _extractItag(Uri.tryParse(remoteUrl));
      if (meta.itag != null && remoteItag != null && meta.itag != remoteItag) {
        return false;
      }
    }
    return true;
  }

  /// Determines the optimal playable source URL:
  /// 1. Local loopback proxy if 5s head is cached (<2ms start)
  /// 2. Direct remote URL otherwise
  /// Deliberately never downloads or caches full songs on disk.
  static String getPlayableUrl(String videoId, String remoteUrl) {
    final sanitizedId = videoId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    if (isProxyRunning &&
        sanitizedId.isNotEmpty &&
        hasCachedHead(sanitizedId, remoteUrl: remoteUrl)) {
      debugPrint('AudioCacheService: Using 5s head cache proxy for $sanitizedId');
      final encoded = Uri.encodeComponent(remoteUrl);
      return 'http://127.0.0.1:$_port/stream?id=$sanitizedId&url=$encoded';
    }

    return remoteUrl;
  }

  /// Clears all 5-second head files from disk
  static Future<void> clearHeadCache() async {
    if (_headsDir != null && await _headsDir!.exists()) {
      try {
        final entities = await _headsDir!.list().toList();
        for (final entity in entities) {
          if (entity is File) await entity.delete();
        }
        debugPrint('AudioCacheService: Cleared all 5-second head cache files');
      } catch (e) {
        debugPrint('AudioCacheService: Error clearing head cache: $e');
      }
    }
  }

  /// Disposes background server and HTTP resources
  static Future<void> dispose() async {
    _httpClient.close();
    await _proxyServer?.close(force: true);
    _proxyServer = null;
    _port = 0;
  }
}
