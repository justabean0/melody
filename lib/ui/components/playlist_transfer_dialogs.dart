import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../models/song.dart';
import '../../providers/library_provider.dart';
import '../../providers/theme_provider.dart';
import '../../services/playlist_import_service.dart';
import '../../services/playlist_transfer_service.dart';

class PlaylistTransferUi {
  static bool _isHighContrast(BuildContext context) {
    try {
      return context.read<ThemeProvider>().surfaceStyle ==
          ThemeSurfaceStyle.highContrast;
    } catch (_) {
      return false;
    }
  }

  static void _refreshLibraryIfPresent(BuildContext context) {
    try {
      context.read<LibraryProvider>().refreshLibraryData();
    } catch (_) {}
  }

  /// Opens the unified Import Playlists modal sheet (accessible from
  /// `Library -> Playlists` and `Settings -> Backup & Restore`).
  static Future<void> showImportPlaylistsSheet(
    BuildContext context, {
    PlaylistTransferService? transferService,
    PlaylistImportService? importService,
  }) async {
    final transfer = transferService ?? PlaylistTransferService();
    final importer =
        importService ?? PlaylistImportService(transferService: transfer);
    final rootNavigator = Navigator.of(context, rootNavigator: true);
    final colorScheme = Theme.of(context).colorScheme;
    final isHighContrast = _isHighContrast(context);

    final choice = await showModalBottomSheet<_ImportEntryChoice>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        final sheetTheme = Theme.of(sheetCtx);
        final sheetColors = sheetTheme.colorScheme;

        return SafeArea(
          key: const Key('import_playlists_sheet'),
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Import Playlists',
                  style: sheetTheme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: sheetColors.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Restore a Melody backup or bring playlists from other apps, files, or YouTube Music links.',
                  style: sheetTheme.textTheme.bodyMedium?.copyWith(
                    color: sheetColors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                _SheetOptionCard(
                  cardKey: const Key('import_from_file_tile'),
                  icon: Icons.folder_open_rounded,
                  title: 'Import from File',
                  subtitle:
                      'Supports .melody.json, .db (ViMusic/RiMusic), .backup (InnerTune/Muzza/Metrolist), .m3u/.m3u8, and .csv',
                  isHighContrast: isHighContrast,
                  onTap: () =>
                      Navigator.pop(sheetCtx, _ImportEntryChoice.file),
                ),
                const SizedBox(height: 12),
                _SheetOptionCard(
                  cardKey: const Key('import_from_url_tile'),
                  icon: Icons.link_rounded,
                  title: 'Import from YouTube / YT Music URL',
                  subtitle:
                      'Paste a youtube.com, music.youtube.com, or youtu.be link with list=...',
                  isHighContrast: isHighContrast,
                  onTap: () =>
                      Navigator.pop(sheetCtx, _ImportEntryChoice.youtubeUrl),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (choice == null) return;
    if (context.mounted) {
      if (choice == _ImportEntryChoice.file) {
        await _runFileImportFlow(
          context,
          transferService: transfer,
          importService: importer,
        );
      } else {
        await _runYouTubeUrlImportFlow(
          context,
          importService: importer,
        );
      }
      return;
    }

    if (!rootNavigator.mounted) return;
    final navContext = rootNavigator.context;
    if (!navContext.mounted) return;
    if (choice == _ImportEntryChoice.file) {
      await _runFileImportFlow(
        navContext,
        transferService: transfer,
        importService: importer,
      );
    } else {
      await _runYouTubeUrlImportFlow(
        navContext,
        importService: importer,
      );
    }
  }

  /// Opens the Export Playlist format picker sheet for any playlist (including
  /// Favourite Songs) supporting `.m3u` and `.csv`.
  static Future<void> showExportPlaylistSheet(
    BuildContext context, {
    required String playlistTitle,
    required List<Song> songs,
    PlaylistTransferService? transferService,
  }) async {
    final transfer = transferService ?? PlaylistTransferService();
    final colorScheme = Theme.of(context).colorScheme;
    final isHighContrast = _isHighContrast(context);

    final format = await showModalBottomSheet<PlaylistExportFormat>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        final sheetTheme = Theme.of(sheetCtx);
        final sheetColors = sheetTheme.colorScheme;
        final trackCountLabel =
            '${songs.length} ${songs.length == 1 ? 'track' : 'tracks'}';

        return SafeArea(
          key: const Key('export_playlist_sheet'),
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Export Playlist',
                  style: sheetTheme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: sheetColors.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$playlistTitle · $trackCountLabel',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: sheetTheme.textTheme.bodyMedium?.copyWith(
                    color: sheetColors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                _SheetOptionCard(
                  cardKey: const Key('export_format_m3u'),
                  icon: Icons.queue_music_rounded,
                  title: 'M3U Playlist (.m3u)',
                  subtitle: 'Standard #EXTM3U format with YouTube Music links',
                  isHighContrast: isHighContrast,
                  onTap: () =>
                      Navigator.pop(sheetCtx, PlaylistExportFormat.m3u),
                ),
                const SizedBox(height: 12),
                _SheetOptionCard(
                  cardKey: const Key('export_format_csv'),
                  icon: Icons.table_chart_outlined,
                  title: 'CSV Spreadsheet (.csv)',
                  subtitle:
                      'Compatible with RiMusic, Metrolist, and spreadsheet apps',
                  isHighContrast: isHighContrast,
                  onTap: () =>
                      Navigator.pop(sheetCtx, PlaylistExportFormat.csv),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!context.mounted || format == null) return;

    try {
      final result = await transfer.exportPlaylist(
        playlistTitle: playlistTitle,
        songs: songs,
        format: format,
      );
      if (!context.mounted || result.cancelled || !result.saved) return;
      final extLabel = format == PlaylistExportFormat.m3u ? '.m3u' : '.csv';
      _showFloatingSnackBar(
        context,
        'Exported "$playlistTitle" as ${result.displayName ?? extLabel}',
      );
    } catch (e) {
      if (!context.mounted) return;
      await _showErrorDialog(
        context,
        title: 'Export Failed',
        message: 'Could not save "$playlistTitle": $e',
      );
    }
  }

  /// Exports the full Melody library (Favourite Songs + all custom playlists)
  /// to `.melody.json` via Android SAF.
  static Future<void> exportFullLibraryBackup(
    BuildContext context, {
    PlaylistTransferService? transferService,
  }) async {
    final transfer = transferService ?? PlaylistTransferService();
    try {
      final result = await transfer.exportFullBackup();
      if (!context.mounted || result.cancelled || !result.saved) return;
      _showFloatingSnackBar(
        context,
        'Backup saved (${result.playlistsCount} collections, ${result.tracksCount} tracks)',
      );
    } catch (e) {
      if (!context.mounted) return;
      await _showErrorDialog(
        context,
        title: 'Backup Failed',
        message: 'Could not save Melody library backup: $e',
      );
    }
  }

  static Future<void> _runFileImportFlow(
    BuildContext context, {
    required PlaylistTransferService transferService,
    required PlaylistImportService importService,
  }) async {
    final PickedImportFile picked;
    try {
      picked = await transferService.pickImportFile();
    } catch (e) {
      if (!context.mounted) return;
      await _showErrorDialog(
        context,
        title: 'Unable to Open File',
        message: '$e',
      );
      return;
    }

    if (!context.mounted || picked.cancelled || picked.tempFilePath == null) {
      return;
    }

    final tempPath = picked.tempFilePath!;
    final result = await _executeWithProgressDialog(
      context,
      operation: (onProgress, token) => importService.importFromFile(
        File(tempPath),
        displayName: picked.displayName,
        onProgress: onProgress,
        cancellationToken: token,
      ),
      cleanupPath: tempPath,
    );

    if (!context.mounted || result == null) return;
    await _handleImportCompletion(context, result);
  }

  static Future<void> _runYouTubeUrlImportFlow(
    BuildContext context, {
    required PlaylistImportService importService,
  }) async {
    final rootNavigator = Navigator.of(context, rootNavigator: true);
    final enteredUrl = await showDialog<String>(
      context: context,
      builder: (_) => const _YouTubePlaylistUrlDialog(),
    );
    if (enteredUrl == null || enteredUrl.trim().isEmpty) {
      return;
    }

    if (context.mounted) {
      await _performYouTubeUrlImport(
        context,
        enteredUrl: enteredUrl,
        importService: importService,
      );
      return;
    }

    if (!rootNavigator.mounted) return;
    final navContext = rootNavigator.context;
    if (!navContext.mounted) return;
    await _performYouTubeUrlImport(
      navContext,
      enteredUrl: enteredUrl,
      importService: importService,
    );
  }

  static Future<void> _performYouTubeUrlImport(
    BuildContext hostContext, {
    required String enteredUrl,
    required PlaylistImportService importService,
  }) async {
    if (!hostContext.mounted) return;
    final result = await _executeWithProgressDialog(
      hostContext,
      operation: (onProgress, token) => importService.importFromYouTubeUrl(
        enteredUrl,
        onProgress: onProgress,
        cancellationToken: token,
      ),
    );
    if (!hostContext.mounted || result == null) return;
    await _handleImportCompletion(hostContext, result);
  }

  static Future<ImportResult?> _executeWithProgressDialog(
    BuildContext context, {
    required Future<ImportResult> Function(
      void Function(ImportProgress) onProgress,
      ImportCancellationToken token,
    ) operation,
    String? cleanupPath,
  }) async {
    final progressNotifier = ValueNotifier<ImportProgress>(
      const ImportProgress(stage: 'Preparing import...'),
    );
    final closeNotifier = ValueNotifier<bool>(false);
    final cancellationToken = ImportCancellationToken();

    final dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: _ImportProgressDialog(
          progressNotifier: progressNotifier,
          closeNotifier: closeNotifier,
          onCancel: cancellationToken.cancel,
        ),
      ),
    );

    try {
      final result = await operation(
        (progress) {
          if (!closeNotifier.value) {
            progressNotifier.value = progress;
          }
        },
        cancellationToken,
      );
      closeNotifier.value = true;
      await dialogFuture;
      return result;
    } on PlaylistImportException catch (e) {
      closeNotifier.value = true;
      await dialogFuture;
      if (context.mounted) {
        await _showErrorDialog(
          context,
          title: 'Import Failed',
          message: e.message,
        );
      }
      return null;
    } catch (e) {
      closeNotifier.value = true;
      await dialogFuture;
      if (context.mounted) {
        await _showErrorDialog(
          context,
          title: 'Import Failed',
          message: 'An unexpected error occurred while importing: $e',
        );
      }
      return null;
    } finally {
      progressNotifier.dispose();
      closeNotifier.dispose();
      if (cleanupPath != null) {
        try {
          final file = File(cleanupPath);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
    }
  }

  static Future<void> _handleImportCompletion(
    BuildContext context,
    ImportResult result,
  ) async {
    if (result.cancelled) {
      _showFloatingSnackBar(context, 'Import cancelled');
      return;
    }

    _refreshLibraryIfPresent(context);

    await showDialog<void>(
      context: context,
      builder: (_) => _ImportSummaryDialog(result: result),
    );
  }

  static Future<void> _showErrorDialog(
    BuildContext context, {
    required String title,
    required String message,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('import_error_dialog'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.error_outline_rounded, color: colorScheme.error),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: Text(
          message,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  static void _showFloatingSnackBar(BuildContext context, String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

enum _ImportEntryChoice { file, youtubeUrl }

class _SheetOptionCard extends StatelessWidget {
  final Key? cardKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool isHighContrast;
  final VoidCallback onTap;

  const _SheetOptionCard({
    this.cardKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.isHighContrast,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Material(
      color: colorScheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isHighContrast
              ? colorScheme.outlineVariant
              : colorScheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: cardKey,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 68),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    icon,
                    color: colorScheme.onPrimaryContainer,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _YouTubePlaylistUrlDialog extends StatefulWidget {
  const _YouTubePlaylistUrlDialog();

  @override
  State<_YouTubePlaylistUrlDialog> createState() =>
      _YouTubePlaylistUrlDialogState();
}

class _YouTubePlaylistUrlDialogState extends State<_YouTubePlaylistUrlDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted || text.isEmpty) return;
    setState(() {
      _controller.text = text;
      _controller.selection =
          TextSelection.collapsed(offset: _controller.text.length);
      _errorText = null;
    });
  }

  void _submit() {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _errorText =
            'Paste a YouTube or YouTube Music playlist URL containing list=...';
      });
      return;
    }
    if (PlaylistImportService.extractYouTubePlaylistId(raw) == null) {
      setState(() {
        _errorText =
            'No valid list= playlist ID found. Use a youtube.com, music.youtube.com, or youtu.be playlist link.';
      });
      return;
    }
    Navigator.of(context).pop(raw);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AlertDialog(
      key: const Key('youtube_playlist_url_dialog'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('Import YouTube Playlist'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Paste a public or unlisted YouTube or YouTube Music playlist URL.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const Key('youtube_playlist_url_field'),
              controller: _controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              maxLines: 2,
              minLines: 1,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                hintText: 'https://music.youtube.com/playlist?list=...',
                errorText: _errorText,
                errorMaxLines: 2,
                suffixIcon: IconButton(
                  tooltip: 'Paste URL',
                  constraints:
                      const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: _pasteFromClipboard,
                  icon: const Icon(Icons.content_paste_rounded),
                ),
              ),
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('youtube_playlist_import_submit'),
          style: FilledButton.styleFrom(minimumSize: const Size(72, 48)),
          onPressed: _submit,
          child: const Text('Import'),
        ),
      ],
    );
  }
}

class _ImportProgressDialog extends StatefulWidget {
  final ValueNotifier<ImportProgress> progressNotifier;
  final ValueNotifier<bool> closeNotifier;
  final VoidCallback onCancel;

  const _ImportProgressDialog({
    required this.progressNotifier,
    required this.closeNotifier,
    required this.onCancel,
  });

  @override
  State<_ImportProgressDialog> createState() => _ImportProgressDialogState();
}

class _ImportProgressDialogState extends State<_ImportProgressDialog> {
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    widget.closeNotifier.addListener(_maybeClose);
    if (widget.closeNotifier.value) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeClose());
    }
  }

  @override
  void dispose() {
    widget.closeNotifier.removeListener(_maybeClose);
    super.dispose();
  }

  void _maybeClose() {
    if (_popped || !mounted || !widget.closeNotifier.value) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AlertDialog(
      key: const Key('import_progress_dialog'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('Importing Playlists'),
      content: ValueListenableBuilder<ImportProgress>(
        valueListenable: widget.progressNotifier,
        builder: (_, progress, __) {
          final hasCounts = progress.total > 0;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                progress.stage,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress.fraction,
                  minHeight: 6,
                ),
              ),
              if (hasCounts) ...[
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '${progress.processed} / ${progress.total}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '${progress.matched} matched · ${progress.skipped} skipped',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (progress.currentTrackLabel != null &&
                  progress.currentTrackLabel!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  progress.currentTrackLabel!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          );
        },
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
          onPressed: widget.onCancel,
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

class _ImportSummaryDialog extends StatelessWidget {
  final ImportResult result;

  const _ImportSummaryDialog({required this.result});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final nothingAdded =
        result.totalTracksImported == 0 && result.playlistsCreated == 0;

    final title = nothingAdded ? 'Nothing New Added' : 'Import Complete';
    final icon = nothingAdded
        ? Icons.info_outline_rounded
        : Icons.check_circle_rounded;

    return AlertDialog(
      key: const Key('import_summary_dialog'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(icon, color: colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (result.format != null) ...[
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Source: ${result.format!.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            _SummaryStatRow(
              label: 'Playlists created',
              value: '${result.playlistsCreated}',
            ),
            if (result.playlistsMerged > 0)
              _SummaryStatRow(
                label: 'Playlists merged',
                value: '${result.playlistsMerged}',
              ),
            _SummaryStatRow(
              label: 'Playlist tracks added',
              value: '${result.tracksAdded}',
            ),
            if (result.favoritesAdded > 0)
              _SummaryStatRow(
                label: 'Favourite songs added',
                value: '${result.favoritesAdded}',
              ),
            if (result.skippedDuplicates > 0)
              _SummaryStatRow(
                label: 'Duplicates skipped',
                value: '${result.skippedDuplicates}',
                muted: true,
              ),
            if (result.skippedUnmatched > 0)
              _SummaryStatRow(
                label: 'Unmatched tracks skipped',
                value: '${result.skippedUnmatched}',
                muted: true,
              ),
            if (result.unmatchedTrackLabels.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                'Could not match:',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              ...result.unmatchedTrackLabels.take(5).map(
                    (label) => Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '• $label',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
              if (result.unmatchedTrackLabels.length > 5)
                Text(
                  '+ ${result.unmatchedTrackLabels.length - 5} more',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('import_summary_done_button'),
          style: FilledButton.styleFrom(minimumSize: const Size(72, 48)),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

class _SummaryStatRow extends StatelessWidget {
  final String label;
  final String value;
  final bool muted;

  const _SummaryStatRow({
    required this.label,
    required this.value,
    this.muted = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: muted
                    ? colorScheme.onSurfaceVariant
                    : colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            value,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: muted ? colorScheme.onSurfaceVariant : colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}
