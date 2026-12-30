import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/basics.dart';

/// Compact search shared by group discovery and private member lists.
class GroupSearchField extends StatelessWidget {
  const GroupSearchField({
    super.key,
    required this.hint,
    required this.controller,
    required this.onChanged,
  });

  final String hint;
  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Semantics(
        label: controller.text.isEmpty ? null : hint,
        child: TextField(
          controller: controller,
          textInputAction: TextInputAction.search,
          onChanged: (_) => onChanged(),
          decoration: InputDecoration(
            hintText: hint,
            prefixIcon: const Padding(
              padding: EdgeInsets.all(13),
              child: AppIcon('search', size: 18, color: AppColors.inkSoft),
            ),
            suffixIcon: controller.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    icon: const AppIcon('close', size: 16),
                    onPressed: () {
                      controller.clear();
                      onChanged();
                    },
                  ),
          ),
        ),
      ),
    );
  }
}
