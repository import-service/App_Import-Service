import 'package:flutter/material.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';

Color v2AccentForeground(Brightness brightness) => brightness == Brightness.dark
    ? const Color(0xFF8EC5F5)
    : AppThemeV2.primaryBlue;

bool v2MatchesSearch(String query, Iterable<String?> fields) {
  String normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  final needle = normalize(query);
  return needle.isEmpty ||
      fields.whereType<String>().any(
        (field) => normalize(field).contains(needle),
      );
}

class V2SearchField extends StatelessWidget {
  const V2SearchField({super.key, required this.hint, required this.onChanged});

  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeV2.colors(Theme.of(context).brightness);
    return TextField(
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: Icon(Icons.search, color: palette.textSecondary),
        fillColor: palette.cardBackground,
        enabledBorder: const OutlineInputBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(AppThemeV2.inputRadius),
          ),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}

class V2UnderlineTabs extends StatelessWidget {
  const V2UnderlineTabs({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onSelect,
  });

  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = AppThemeV2.colors(theme.brightness);
    final accent = v2AccentForeground(theme.brightness);
    return Material(
      color: Colors.transparent,
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: Semantics(
                selected: i == selectedIndex,
                child: InkWell(
                  onTap: () => onSelect(i),
                  child: Container(
                    alignment: Alignment.center,
                    constraints: const BoxConstraints(minHeight: 46),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: i == selectedIndex ? accent : palette.outline,
                          width: i == selectedIndex ? 2 : 1,
                        ),
                      ),
                    ),
                    child: Text(
                      labels[i],
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: i == selectedIndex
                            ? accent
                            : palette.textSecondary,
                        fontWeight: i == selectedIndex
                            ? FontWeight.w700
                            : FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class V2OfficeBanner extends StatelessWidget {
  const V2OfficeBanner({super.key, required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF0E2338),
      borderRadius: BorderRadius.circular(AppThemeV2.cardRadius),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: const BoxDecoration(
          image: DecorationImage(
            image: AssetImage('assets/images/v2_office_banner.png'),
            fit: BoxFit.cover,
          ),
        ),
        child: Ink(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xF20B2945), Color(0xB30B2945)],
            ),
          ),
          child: InkWell(
            onTap: onTap,
            child: Padding(padding: const EdgeInsets.all(18), child: child),
          ),
        ),
      ),
    );
  }
}

class V2UnreadDot extends StatelessWidget {
  const V2UnreadDot({super.key});

  @override
  Widget build(BuildContext context) {
    return const DecoratedBox(
      decoration: BoxDecoration(
        color: AppThemeV2.accentRed,
        shape: BoxShape.circle,
      ),
      child: SizedBox.square(dimension: 9),
    );
  }
}
