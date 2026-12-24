import 'package:flutter/material.dart';

class StatusBadge extends StatelessWidget {
  const StatusBadge(this.status, {this.label, super.key});

  final String status;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final (background, foreground) = switch (status.toUpperCase()) {
      'DELIVERED' ||
      'POSTED' ||
      'RECEIVED' ||
      'RECEIVED_OK' ||
      'CLOSED' ||
      'COMPLETED' ||
      'RESOLVED' ||
      'MATCHED' => (const Color(0xffdcfce7), const Color(0xff15803d)),
      'CANCELLED' ||
      'REJECTED' ||
      'SHORTAGE' ||
      'RECEIVED_ISSUE' ||
      'OPEN' => (const Color(0xfffee2e2), const Color(0xffb91c1c)),
      'SENT_TO_WH' ||
      'IN_TRANSIT' ||
      'SHIPPING' => (const Color(0xffdbeafe), const Color(0xff1d4ed8)),
      _ => (const Color(0xfffef3c7), const Color(0xffb45309)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label ?? status,
        style: TextStyle(color: foreground, fontWeight: FontWeight.w700),
      ),
    );
  }
}

class DetailDialog extends StatelessWidget {
  const DetailDialog({
    required this.title,
    required this.metadata,
    required this.children,
    this.status,
    this.statusLabel,
    this.actions = const [],
    this.allowClose = true,
    super.key,
  });

  final String title;
  final String? status;
  final String? statusLabel;
  final Widget metadata;
  final List<Widget> children;
  final List<Widget> actions;
  final bool allowClose;

  @override
  Widget build(BuildContext context) => Dialog(
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720, maxHeight: 700),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: const BoxDecoration(
              color: Color(0xffe0f2fe),
              border: Border(bottom: BorderSide(color: Color(0xffcbd5e1))),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: const Color(0xff0f172a),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (status != null && status!.isNotEmpty)
                  StatusBadge(status!, label: statusLabel),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xfff8fafc),
                      border: Border.all(color: const Color(0xffcbd5e1)),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: metadata,
                  ),
                  const SizedBox(height: 16),
                  for (var index = 0; index < children.length; index++)
                    Container(
                      decoration: BoxDecoration(
                        color: index.isEven
                            ? Colors.white
                            : const Color(0xfff8fafc),
                        border: const Border(
                          bottom: BorderSide(color: Color(0xffe2e8f0)),
                        ),
                      ),
                      child: children[index],
                    ),
                ],
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: const BoxDecoration(
              color: Color(0xfff8fafc),
              border: Border(top: BorderSide(color: Color(0xffe2e8f0))),
            ),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: allowClose ? () => Navigator.pop(context) : null,
                  child: const Text('Đóng'),
                ),
                ...actions,
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
