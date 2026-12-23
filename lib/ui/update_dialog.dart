import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/update_service.dart';
import 'message_dialog.dart';

/// Bietet das gefundene Update an und installiert es, wo das möglich ist.
Future<void> showUpdateDialog(BuildContext ctx, UpdateService service) async {
  final info = service.updateInfo;
  if (info == null || !info.updateAvailable) return;

  final confirmed = await showDialog<bool>(
    context: ctx,
    builder: (c) => AlertDialog(
      title: const Text('Update verfügbar'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Neue Version: v${info.latestVersion}'),
          Text('Aktuelle Version: v${info.currentVersion}'),
          const SizedBox(height: 16),
          if (!UpdateService.canInstall) ...[
            const SizedBox(
              width: 400,
              child: Text(
                'So geht das Update auf dem Mac:\n'
                '1. Herunterladen und die ZIP-Datei öffnen\n'
                '2. Chronos beenden\n'
                '3. Die neue Chronos-App über die alte ziehen und „Ersetzen" wählen',
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (info.releaseNotes.isNotEmpty) ...[
            const Text('Release Notes:', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Container(
              constraints: const BoxConstraints(maxHeight: 200, maxWidth: 400),
              child: Scrollbar(
                thumbVisibility: true,
                child: SingleChildScrollView(
                  child: MarkdownBody(
                    data: info.releaseNotes,
                    styleSheet: MarkdownStyleSheet(
                      p: const TextStyle(fontSize: 13),
                      h1: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      h2: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      h3: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                      listBullet: const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(c).pop(false),
          child: const Text('Später'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(c).pop(true),
          child: Text(UpdateService.canInstall ? 'Jetzt updaten' : 'Herunterladen'),
        ),
      ],
    ),
  );

  if (confirmed != true || !ctx.mounted) return;

  if (!UpdateService.canInstall) {
    final url = info.downloadUrl.isEmpty ? UpdateService.releasesUrl : info.downloadUrl;
    if (!await launchUrl(Uri.parse(url)) && ctx.mounted) {
      await showMessageDialog(ctx, 'Download konnte nicht geöffnet werden', 'Bitte öffne im Browser:\n$url');
    }
    return;
  }

  // Show progress dialog
  showDialog(
    context: ctx,
    barrierDismissible: false,
    builder: (c) => AlertDialog(
      title: const Text('Lade Update herunter...'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 16),
          AnimatedBuilder(
            animation: service,
            builder: (context, _) => Column(
              children: [
                LinearProgressIndicator(value: service.downloadProgress),
                const SizedBox(height: 8),
                Text('${(service.downloadProgress * 100).toStringAsFixed(0)}%'),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  // Start download and wait for completion
  final scriptPath = await service.downloadAndExtract();
  
  // Close progress dialog
  if (ctx.mounted) Navigator.of(ctx).pop();

  if (!ctx.mounted) return;

  if (scriptPath != null) {
    // Show restart dialog
    final restart = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.check_circle, color: Colors.green, size: 48),
        title: const Text('Update bereit'),
        content: const Text(
          'Das Update wurde heruntergeladen und entpackt.\n\n'
          'Die Anwendung wird jetzt neu gestartet, um das Update zu installieren.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text('Jetzt neustarten'),
          ),
        ],
      ),
    );

    if (restart == true) {
      await service.executeUpdate(scriptPath);
      exit(0);
    }
  } else if (service.error != null) {
    // Show error dialog
    await showDialog(
      context: ctx,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.error, color: Colors.red, size: 48),
        title: const Text('Update fehlgeschlagen'),
        content: Text(service.error ?? 'Unbekannter Fehler'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

// kleine Statusanzeige (Icon + Label darunter)
