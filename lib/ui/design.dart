import 'package:flutter/material.dart';

import 'theme.dart';
import 'appearance.dart';

class SoftTag extends StatelessWidget {
  const SoftTag(this.text, {super.key, this.color, this.background});
  final String text;
  final Color? color, background;
  @override
  Widget build(BuildContext c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
    decoration: BoxDecoration(
      color: background ?? c.deen.soft,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      text,
      style: appText(
        10,
        weight: FontWeight.w800,
        color: color ?? c.deen.primary,
      ),
    ),
  );
}

class DesignButton extends StatelessWidget {
  const DesignButton(
    this.label, {
    super.key,
    required this.onTap,
    this.background,
    this.foreground,
    this.icon,
    this.height = 48,
    this.border = false,
  });
  final String label;
  final VoidCallback? onTap;
  final Color? background, foreground;
  final IconData? icon;
  final double height;
  final bool border;
  @override
  Widget build(BuildContext c) {
    final fg = foreground ?? c.deen.primary;
    final small = height < 42;
    return Material(
      color: onTap == null ? c.deen.inset : background ?? c.deen.soft,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(small ? 11 : actionRadius),
        side: border
            ? BorderSide(color: small ? c.deen.edge : c.deen.outline)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: small ? 9 : 10,
              vertical: small ? 5 : 8,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: small ? 15 : 18,
                    color: onTap == null ? c.deen.muted : fg,
                  ),
                  const SizedBox(width: 5),
                ],
                Flexible(
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: appText(
                      small ? 11 : 13,
                      weight: FontWeight.w800,
                      color: onTap == null ? c.deen.muted : fg,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class DesignChips<T> extends StatelessWidget {
  const DesignChips({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
  });
  final Map<T, String> items;
  final T selected;
  final ValueChanged<T> onSelected;
  @override
  Widget build(BuildContext c) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: items.entries
          .map(
            (e) => Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: DesignButton(
                e.value,
                height: 35,
                border: selected != e.key,
                background: selected == e.key ? c.deen.soft : c.deen.surface,
                foreground: selected == e.key
                    ? c.deen.primary
                    : c.deen.secondary,
                onTap: () => onSelected(e.key),
              ),
            ),
          )
          .toList(),
    ),
  );
}

class Segments<T> extends StatelessWidget {
  const Segments({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
  });
  final Map<T, String> items;
  final T selected;
  final ValueChanged<T> onSelected;
  @override
  Widget build(BuildContext c) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: c.deen.inset,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      children: items.entries
          .map(
            (e) => Expanded(
              child: DesignButton(
                e.value,
                height: 36,
                background: selected == e.key
                    ? c.deen.surface
                    : Colors.transparent,
                foreground: selected == e.key
                    ? c.deen.primary
                    : c.deen.secondary,
                onTap: () => onSelected(e.key),
              ),
            ),
          )
          .toList(),
    ),
  );
}

class BrandCard extends StatelessWidget {
  const BrandCard({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext c) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      gradient: brandGradient,
      borderRadius: BorderRadius.circular(26),
      boxShadow: const [
        BoxShadow(
          color: Color(0x25242872),
          blurRadius: 6,
          offset: Offset(0, 3),
        ),
      ],
    ),
    child: child,
  );
}

class BrandHeader extends StatelessWidget {
  const BrandHeader({super.key, this.back = false});
  final bool back;
  @override
  Widget build(BuildContext c) => Container(
    color: c.deen.surface,
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
    child: Row(
      children: [
        if (back)
          IconButton(
            onPressed: () => Navigator.maybePop(c),
            tooltip: 'رجوع',
            // BackButtonIcon resolves the glyph with the current text direction:
            // in Arabic it points right, while in LTR layouts it points left.
            icon: const BackButtonIcon(),
          ),
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: navy,
            borderRadius: BorderRadius.circular(17),
          ),
          child: const Icon(
            Icons.menu_book_outlined,
            color: Colors.white,
            size: 24,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('دفتر دين', style: appText(16, weight: FontWeight.w900)),
              Text(
                'كل حساب إله مكان · دفتر محلك الإلكتروني',
                style: appText(
                  11,
                  color: c.deen.muted,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        const AppearancePicker(compact: true),
      ],
    ),
  );
}

abstract class ModalForm extends StatefulWidget {
  const ModalForm({super.key});
}

class FormSheetScaffold extends StatelessWidget {
  const FormSheetScaffold({super.key, required this.title, required this.body});
  final String title;
  final Widget body;
  @override
  Widget build(BuildContext c) => Scaffold(
    backgroundColor: c.deen.surface,
    appBar: AppBar(
      automaticallyImplyLeading: false,
      title: Text(title, style: appText(18, weight: FontWeight.w900)),
      actions: [
        IconButton(
          tooltip: 'إغلاق',
          onPressed: () => Navigator.maybePop(c),
          icon: const Icon(Icons.close),
        ),
      ],
    ),
    body: body,
  );
}
