import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.name, this.url, this.radius = 22, this.group = false});

  final String name;
  final String? url;
  final double radius;
  final bool group;

  static const _palette = [
    Color(0xFF4F6BED),
    Color(0xFF00A884),
    Color(0xFFE5677D),
    Color(0xFFF2A33A),
    Color(0xFF8E5CF7),
    Color(0xFF1FA2D6),
    Color(0xFFDB5A3B),
    Color(0xFF3AA76D),
  ];

  @override
  Widget build(BuildContext context) {
    final color = _palette[name.hashCode.abs() % _palette.length];
    final initial = name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase();
    return CircleAvatar(
      radius: radius,
      backgroundColor: color,
      foregroundImage: url == null ? null : CachedNetworkImageProvider(url!),
      child: group
          ? Icon(Icons.group, color: Colors.white, size: radius)
          : Text(
              initial,
              style: TextStyle(color: Colors.white, fontSize: radius * .8, fontWeight: FontWeight.w600),
            ),
    );
  }
}

/// A dot on the corner of [child] while the person is online: green, or yellow while away.
class OnlineDot extends StatelessWidget {
  const OnlineDot({super.key, required this.online, this.away = false, required this.child});

  final bool online;
  final bool away;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!online) return child;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        PositionedDirectional(
          end: 0,
          bottom: 0,
          child: Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: away ? const Color(0xFFF5B400) : const Color(0xFF2EC25A),
              shape: BoxShape.circle,
              border: Border.all(color: Theme.of(context).colorScheme.surface, width: 2),
            ),
          ),
        ),
      ],
    );
  }
}
