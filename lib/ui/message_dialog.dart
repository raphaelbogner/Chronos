import 'package:flutter/material.dart';

/// Einfacher Hinweis mit OK-Knopf.
Future<void> showMessageDialog(BuildContext context, String title, String body) => showDialog(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(body)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx, rootNavigator: true).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
