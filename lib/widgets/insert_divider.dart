import 'package:flutter/material.dart';

/// Trennlinie zwischen zwei Einträgen, über die sich neue einfügen lassen.
class InsertDivider extends StatefulWidget {
  final VoidCallback onInsertWorklog;
  final VoidCallback onInsertPause;
  final VoidCallback onInsertDoctorAppointment;

  const InsertDivider({
    super.key,
    required this.onInsertWorklog,
    required this.onInsertPause,
    required this.onInsertDoctorAppointment,
  });

  @override
  State<InsertDivider> createState() => _InsertDividerState();
}

class _InsertDividerState extends State<InsertDivider> {
  bool _hovering = false;

  void _showMenu(BuildContext context, Offset position) {
    showMenu(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx + 1, position.dy + 1),
      items: [
        PopupMenuItem(
          onTap: widget.onInsertWorklog,
          child: const Row(
            children: [Icon(Icons.work_outline, size: 18), SizedBox(width: 8), Text('Worklog einfügen')],
          ),
        ),
        PopupMenuItem(
          onTap: widget.onInsertPause,
          child: const Row(
            children: [Icon(Icons.pause_circle_outline, size: 18), SizedBox(width: 8), Text('Pause einfügen')],
          ),
        ),
        PopupMenuItem(
          onTap: widget.onInsertDoctorAppointment,
          child: const Row(
            children: [
              Icon(Icons.schedule, size: 18, color: Colors.amber),
              SizedBox(width: 8),
              Text('Bezahlte Nichtarbeitszeit einfügen'),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTapUp: (details) => _showMenu(context, details.globalPosition),
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 24, // Slightly taller for easier hit
          child: Row(
            children: [
              // Indent to align with Time column
              // Status (16+8) + TicketButton (40) + TicketKey (100) + Spacing (8)
              // 24 + 40 + 100 + 8 = 172 approx.
              // Let's try 160 + 8 padding in tile
              const SizedBox(width: 166),

              AnimatedOpacity(
                duration: const Duration(milliseconds: 150),
                opacity: _hovering ? 1.0 : 0.0,
                child: Container(
                  height: 20,
                  width: 20,
                  decoration: BoxDecoration(
                    color: _hovering ? Theme.of(context).primaryColor : Colors.grey.shade400,
                    shape: BoxShape.circle,
                    boxShadow: _hovering
                        ? [BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 4, offset: const Offset(0, 2))]
                        : null,
                  ),
                  child: const Icon(Icons.add, color: Colors.white, size: 16),
                ),
              ),
              const Expanded(child: Divider(height: 1, indent: 8, endIndent: 8)),
            ],
          ),
        ),
      ),
    );
  }
}
