import 'package:flutter/material.dart';

class QunoraBranding {
  static const mark = 'assets/branding/qunora_mark.png';
  static const lockup = 'assets/branding/qunora_lockup.png';
}

enum QunoraLogoVariant { mark, lockup }

class QunoraLogo extends StatelessWidget {
  const QunoraLogo({
    super.key,
    required this.size,
    required this.variant,
    this.semanticLabel = 'Qunora',
  });

  final double size;
  final QunoraLogoVariant variant;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final asset = switch (variant) {
      QunoraLogoVariant.mark => QunoraBranding.mark,
      QunoraLogoVariant.lockup => QunoraBranding.lockup,
    };
    return Image.asset(
      asset,
      width: size,
      height: size,
      fit: BoxFit.contain,
      cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round(),
      semanticLabel: semanticLabel,
    );
  }
}
