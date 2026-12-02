import 'package:material_ui/material_ui.dart';

import '../../backend/services/sync_status.dart';
import '../theme/app_colors.dart';

/// One line on Home saying whether changes have reached the account. Shown
/// only when there is something to say.
class SyncStatusLine extends StatelessWidget {
  const SyncStatusLine({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncState>(
      valueListenable: SyncStatus.state,
      builder: (context, state, _) {
        final (IconData, String)? line = switch (state) {
          SyncState.quiet => null,
          SyncState.offline => (
            Icons.cloud_off_outlined,
            "You're offline. This is what's saved on this phone. New entries "
                "are kept here and upload when you're back online.",
          ),
          SyncState.uploading => (
            Icons.cloud_upload_outlined,
            'Saved on this phone. Uploading to your account…',
          ),
          SyncState.uploaded => (
            Icons.cloud_done_outlined,
            'All changes are saved to your account.',
          ),
          SyncState.failed => (
            Icons.error_outline,
            "A change couldn't be saved to your account and was undone. "
                'Please check your latest entries.',
          ),
        };
        if (line == null) return const SizedBox.shrink();
        final (icon, text) = line;
        final colors = context.appColors;

        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Semantics(
            liveRegion: true,
            child: Container(
              key: const Key('sync-status'),
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.primaryTint,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: 20, color: colors.primaryText),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      text,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: colors.textBody,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
