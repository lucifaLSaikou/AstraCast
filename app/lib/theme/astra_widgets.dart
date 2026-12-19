import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';

import '../core/models/astra_models.dart';
import 'astra_theme.dart';

/// Deep-space cosmic backdrop powered by `shaders/astra_nebula.frag`.
/// Automatically throttles / pauses animation when [ecoPaused] is true so
/// 1080p60 video encoding & decoding receive maximum GPU headroom.
class AstraNebulaBackground extends StatefulWidget {
  const AstraNebulaBackground({
    super.key,
    required this.child,
    this.ecoPaused = false,
  });

  final Widget child;
  final bool ecoPaused;

  @override
  State<AstraNebulaBackground> createState() => _AstraNebulaBackgroundState();
}

class _AstraNebulaBackgroundState extends State<AstraNebulaBackground>
    with SingleTickerProviderStateMixin {
  ui.FragmentProgram? _program;
  late final Ticker _ticker;
  double _elapsedSec = 12.0;
  Duration _lastTick = Duration.zero;

  @override
  void initState() {
    super.initState();
    _loadShader();
    _ticker = createTicker((elapsed) {
      if (widget.ecoPaused) {
        _lastTick = elapsed;
        return;
      }
      final dt = (elapsed - _lastTick).inMicroseconds / 1000000.0;
      _lastTick = elapsed;
      if (dt > 0 && dt < 0.25) {
        _elapsedSec += dt;
        if (mounted) setState(() {});
      }
    });
    if (!widget.ecoPaused) {
      _ticker.start();
    }
  }

  @override
  void didUpdateWidget(covariant AstraNebulaBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ecoPaused && _ticker.isActive) {
      _ticker.stop();
    } else if (!widget.ecoPaused && !_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    }
  }

  Future<void> _loadShader() async {
    try {
      final prog = await ui.FragmentProgram.fromAsset('shaders/astra_nebula.frag');
      if (mounted) {
        setState(() => _program = prog);
      }
    } catch (_) {
      // Fallback CustomPainter handles test/headless environments cleanly.
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: _program != null
                ? _ShaderNebulaPainter(
                    program: _program!,
                    timeSec: _elapsedSec,
                    intensity: widget.ecoPaused ? 0.30 : 1.0,
                  )
                : _FallbackCosmosPainter(
                    timeSec: _elapsedSec,
                    dimmed: widget.ecoPaused,
                  ),
          ),
        ),
        widget.child,
      ],
    );
  }
}

class _ShaderNebulaPainter extends CustomPainter {
  _ShaderNebulaPainter({
    required this.program,
    required this.timeSec,
    required this.intensity,
  });

  final ui.FragmentProgram program;
  final double timeSec;
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    final shader = program.fragmentShader();
    shader.setFloat(0, size.width);
    shader.setFloat(1, size.height);
    shader.setFloat(2, timeSec);
    shader.setFloat(3, intensity);
    final paint = Paint()..shader = shader;
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant _ShaderNebulaPainter old) =>
      old.timeSec != timeSec || old.intensity != intensity;
}

class _FallbackCosmosPainter extends CustomPainter {
  _FallbackCosmosPainter({required this.timeSec, required this.dimmed});

  final double timeSec;
  final bool dimmed;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()
      ..shader = const RadialGradient(
        center: Alignment(0.25, -0.35),
        radius: 1.25,
        colors: [Color(0xFF131B45), AstraColors.deepCosmos, AstraColors.abyssVoid],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, bg);

    final starPaint = Paint()..style = PaintingStyle.fill;
    final rng = math.Random(42);
    final alphaFactor = dimmed ? 0.25 : 0.85;
    for (int i = 0; i < 65; i++) {
      final x = rng.nextDouble() * size.width;
      final y = rng.nextDouble() * size.height;
      final r = 0.6 + rng.nextDouble() * 1.4;
      final twinkle = 0.5 + 0.5 * math.sin(timeSec * (1.0 + i % 4) + i);
      starPaint.color = Colors.white.withValues(alpha: (0.2 + 0.7 * twinkle) * alphaFactor);
      canvas.drawCircle(Offset(x, y), r, starPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _FallbackCosmosPainter old) =>
      old.timeSec != timeSec || old.dimmed != dimmed;
}

/// Frosted Nebula Glass container with hairline celestial border glow.
class NebulaGlassCard extends StatelessWidget {
  const NebulaGlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.borderRadius = 20,
    this.highlight = false,
    this.blurSigma = 14,
    this.backgroundColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final bool highlight;
  final double blurSigma;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: highlight
            ? [
                BoxShadow(
                  color: AstraColors.starlightCyan.withValues(alpha: 0.14),
                  blurRadius: 24,
                  spreadRadius: -4,
                ),
                BoxShadow(
                  color: AstraColors.pulsarViolet.withValues(alpha: 0.12),
                  blurRadius: 32,
                  spreadRadius: -6,
                ),
              ]
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.32),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: backgroundColor ?? AstraColors.nebulaGlass,
              borderRadius: BorderRadius.circular(borderRadius),
              border: Border.all(
                color: highlight
                    ? AstraColors.starlightCyan.withValues(alpha: 0.45)
                    : AstraColors.borderGlow,
                width: highlight ? 1.3 : 1.0,
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Luminous Starlight -> Pulsar Violet primary CTA button.
class AstraGradientButton extends StatelessWidget {
  const AstraGradientButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.isLoading = false,
    this.destructive = false,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool isLoading;
  final bool destructive;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !isLoading;
    final gradient = destructive
        ? const LinearGradient(colors: [Color(0xFFFF4D6D), Color(0xFFD92B5B)])
        : AstraColors.starlightGradient;

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 180),
      opacity: enabled ? 1.0 : 0.48,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: gradient,
          borderRadius: BorderRadius.circular(compact ? 12 : 14),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: (destructive
                            ? AstraColors.redshiftAlert
                            : AstraColors.starlightCyan)
                        .withValues(alpha: 0.28),
                    blurRadius: 18,
                    offset: const Offset(0, 4),
                  ),
                ]
              : const [],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: enabled ? onPressed : null,
            borderRadius: BorderRadius.circular(compact ? 12 : 14),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 14 : 20,
                vertical: compact ? 10 : 14,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (isLoading)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AstraColors.abyssVoid,
                      ),
                    )
                  else if (icon != null)
                    Icon(
                      icon,
                      size: compact ? 17 : 19,
                      color: destructive
                          ? Colors.white
                          : AstraColors.abyssVoid,
                    ),
                  if (isLoading || icon != null) const SizedBox(width: 8),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: compact ? 13 : 14.5,
                      fontWeight: FontWeight.w700,
                      color: destructive
                          ? Colors.white
                          : AstraColors.abyssVoid,
                      letterSpacing: 0.3,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Custom-painted AstraCast celestial star + tilted orbital ring emblem.
class AstraLogoMark extends StatelessWidget {
  const AstraLogoMark({super.key, this.size = 42});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _AstraLogoPainter()),
    );
  }
}

class _AstraLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width * 0.44;

    // Soft core glow
    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          AstraColors.starlightCyan.withValues(alpha: 0.55),
          AstraColors.pulsarViolet.withValues(alpha: 0.18),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: c, radius: r * 1.2));
    canvas.drawCircle(c, r * 1.15, glow);

    // Tilted orbital ellipse
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(-0.42);
    final orbitPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.055
      ..shader = const LinearGradient(
        colors: [AstraColors.starlightCyan, AstraColors.pulsarViolet],
      ).createShader(Rect.fromCenter(center: Offset.zero, width: r * 2, height: r * 0.9));
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: r * 2.05, height: r * 0.88),
      orbitPaint,
    );
    // Small orbiting moon dot
    canvas.drawCircle(
      Offset(r * 0.96, -r * 0.15),
      size.width * 0.065,
      Paint()..color = AstraColors.supernovaGold,
    );
    canvas.restore();

    // 4-point starlight core
    final starPath = Path();
    final outer = r * 0.62;
    final inner = r * 0.19;
    for (int i = 0; i < 8; i++) {
      final angle = -math.pi / 2 + i * math.pi / 4;
      final rad = i.isEven ? outer : inner;
      final pt = Offset(c.dx + math.cos(angle) * rad, c.dy + math.sin(angle) * rad);
      if (i == 0) {
        starPath.moveTo(pt.dx, pt.dy);
      } else {
        starPath.lineTo(pt.dx, pt.dy);
      }
    }
    starPath.close();
    canvas.drawPath(
      starPath,
      Paint()
        ..shader = const LinearGradient(
          colors: [Colors.white, AstraColors.starlightCyan],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(Rect.fromCircle(center: c, radius: outer)),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

IconData platformIcon(String platform) {
  switch (platform.toLowerCase()) {
    case 'ios':
      return Icons.phone_iphone_rounded;
    case 'android':
      return Icons.phone_android_rounded;
    default:
      return Icons.desktop_windows_rounded;
  }
}

String platformLabel(String platform) {
  switch (platform.toLowerCase()) {
    case 'ios':
      return 'iOS';
    case 'android':
      return 'Android';
    default:
      return 'Windows';
  }
}

/// Device avatar with host crown or live streaming cyan orbital ring.
class OrbitalPulseAvatar extends StatelessWidget {
  const OrbitalPulseAvatar({
    super.key,
    required this.platform,
    this.isHost = false,
    this.isLive = false,
    this.size = 42,
  });

  final String platform;
  final bool isHost;
  final bool isLive;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ringColor = isLive
        ? AstraColors.starlightCyan
        : (isHost ? AstraColors.supernovaGold : AstraColors.pulsarViolet);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              colors: [
                ringColor.withValues(alpha: 0.30),
                AstraColors.nebulaSurface,
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            border: Border.all(
              color: ringColor.withValues(alpha: isLive ? 0.95 : 0.55),
              width: isLive ? 2.0 : 1.3,
            ),
            boxShadow: isLive
                ? [
                    BoxShadow(
                      color: AstraColors.starlightCyan.withValues(alpha: 0.42),
                      blurRadius: 14,
                    ),
                  ]
                : const [],
          ),
          child: Icon(
            platformIcon(platform),
            size: size * 0.48,
            color: isLive ? AstraColors.starlightCyan : AstraColors.stardustPrimary,
          ),
        ),
        if (isHost)
          Positioned(
            right: -3,
            top: -3,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: const BoxDecoration(
                color: AstraColors.supernovaGold,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.auto_awesome_rounded,
                size: 10,
                color: AstraColors.abyssVoid,
              ),
            ),
          ),
      ],
    );
  }
}

/// Compact tabular-figures telemetry capsule for live 1080p60 stream metrics.
class TelemetryPill extends StatelessWidget {
  const TelemetryPill({
    super.key,
    required this.telemetry,
    this.compact = false,
  });

  final StreamTelemetry telemetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final fpsColor = telemetry.fps >= 54
        ? AstraColors.emeraldSignal
        : (telemetry.fps >= 28 ? AstraColors.supernovaGold : AstraColors.redshiftAlert);
    final mbps = telemetry.bitrateKbps / 1000.0;
    final brLabel = mbps >= 1.0
        ? '${mbps.toStringAsFixed(1)} Mbps'
        : '${telemetry.bitrateKbps.round()} kbps';

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 14,
        vertical: compact ? 5 : 7,
      ),
      decoration: BoxDecoration(
        color: const Color(0xCC070B1D),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AstraColors.borderGlow),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: fpsColor,
              shape: BoxShape.circle,
              boxShadow: [BoxShadow(color: fpsColor.withValues(alpha: 0.7), blurRadius: 8)],
            ),
          ),
          const SizedBox(width: 7),
          Text(
            '${telemetry.resolutionLabel}  ·  ${telemetry.fps.toStringAsFixed(1)} FPS',
            style: AstraTheme.telemetryStyle.copyWith(color: fpsColor),
          ),
          if (!compact) ...[
            Text('  ·  $brLabel', style: AstraTheme.telemetryStyle),
            if (telemetry.rttMs > 0)
              Text(
                '  ·  ${telemetry.rttMs} ms',
                style: AstraTheme.telemetryStyle.copyWith(
                  color: AstraColors.starlightCyan,
                ),
              ),
            if (telemetry.encodeMs > 0)
              Text(
                '  ·  编码 ${telemetry.encodeMs.toStringAsFixed(1)}ms',
                style: AstraTheme.telemetryStyle.copyWith(
                  color: AstraColors.supernovaGold,
                ),
              ),
            if (telemetry.encoderName.isNotEmpty)
              Text(
                '  ·  ${telemetry.isHardware ? "HW" : "SW"} ${telemetry.codec}',
                style: AstraTheme.telemetryStyle.copyWith(
                  color: AstraColors.pulsarViolet,
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Interactive planetary orbit visualization showing Host Star and orbiting connected devices.
class OrbitalConstellationView extends StatefulWidget {
  const OrbitalConstellationView({
    super.key,
    required this.room,
    required this.onWatchStream,
  });

  final RoomSnapshot room;
  final ValueChanged<StreamInfo> onWatchStream;

  @override
  State<OrbitalConstellationView> createState() => _OrbitalConstellationViewState();
}

class _OrbitalConstellationViewState extends State<OrbitalConstellationView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _orbitCtrl;

  @override
  void initState() {
    super.initState();
    _orbitCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 48),
    )..repeat();
  }

  @override
  void dispose() {
    _orbitCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hostMember = widget.room.members.firstWhere(
      (m) => m.isHost,
      orElse: () => widget.room.members.isNotEmpty
          ? widget.room.members.first
          : const MemberInfo(
              peerId: 'host',
              displayName: '星域主机',
              platform: 'windows',
              isHost: true,
              joinedAtMs: 0,
            ),
    );
    final satellites = widget.room.members.where((m) => m.peerId != hostMember.peerId).toList();

    StreamInfo? streamOf(String peerId) {
      for (final s in widget.room.streams) {
        if (s.publisherId == peerId) return s;
      }
      return null;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight.clamp(240.0, 380.0);
        final center = Offset(w / 2, h / 2);
        final orbitR = math.min(w, h) * 0.34;

        return SizedBox(
          width: w,
          height: h,
          child: AnimatedBuilder(
            animation: _orbitCtrl,
            builder: (context, _) {
              final baseAngle = _orbitCtrl.value * 2 * math.pi;
              final hostStream = streamOf(hostMember.peerId);

              return Stack(
                alignment: Alignment.center,
                children: [
                  CustomPaint(
                    size: Size(w, h),
                    painter: _OrbitRingsPainter(
                      center: center,
                      radius: orbitR,
                      phase: baseAngle,
                    ),
                  ),
                  // Central Host Star
                  Positioned(
                    left: center.dx - 64,
                    top: center.dy - 46,
                    width: 128,
                    child: InkWell(
                      onTap: hostStream != null ? () => widget.onWatchStream(hostStream) : null,
                      borderRadius: BorderRadius.circular(18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          OrbitalPulseAvatar(
                            platform: hostMember.platform,
                            isHost: true,
                            isLive: hostStream != null,
                            size: 56,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            hostMember.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AstraColors.stardustPrimary,
                            ),
                          ),
                          Text(
                            hostStream != null ? '● 正在投映 · 点击观看' : '星域核心主机',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: hostStream != null
                                  ? AstraColors.starlightCyan
                                  : AstraColors.supernovaGold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Orbiting Member Planets
                  for (int i = 0; i < satellites.length; i++) ...[
                    Builder(builder: (context) {
                      final m = satellites[i];
                      final st = streamOf(m.peerId);
                      final angle = baseAngle + (i * 2 * math.pi / math.max(1, satellites.length));
                      final px = center.dx + math.cos(angle) * orbitR;
                      final py = center.dy + math.sin(angle) * orbitR * 0.78;
                      return Positioned(
                        left: px - 48,
                        top: py - 34,
                        width: 96,
                        child: InkWell(
                          onTap: st != null ? () => widget.onWatchStream(st) : null,
                          borderRadius: BorderRadius.circular(14),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              OrbitalPulseAvatar(
                                platform: m.platform,
                                isLive: st != null,
                                size: 40,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                m.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AstraColors.stardustSecondary,
                                ),
                              ),
                              if (st != null)
                                const Text(
                                  'LIVE',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    color: AstraColors.starlightCyan,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    }),
                  ],
                ],
              );
            },
          ),
        );
      },
    );
  }
}

class _OrbitRingsPainter extends CustomPainter {
  _OrbitRingsPainter({
    required this.center,
    required this.radius,
    required this.phase,
  });

  final Offset center;
  final double radius;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    // Central radial aura
    final aura = Paint()
      ..shader = RadialGradient(
        colors: [
          AstraColors.pulsarViolet.withValues(alpha: 0.22),
          AstraColors.starlightCyan.withValues(alpha: 0.08),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: center, radius: radius * 1.45));
    canvas.drawCircle(center, radius * 1.45, aura);

    // Concentric elliptical orbits
    for (final scale in [0.68, 1.0, 1.32]) {
      final rx = radius * scale;
      final ry = rx * 0.78;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = scale == 1.0 ? 1.2 : 0.8
        ..color = AstraColors.starlightCyan.withValues(alpha: scale == 1.0 ? 0.28 : 0.12);
      canvas.drawOval(
        Rect.fromCenter(center: center, width: rx * 2, height: ry * 2),
        paint,
      );
    }

    // Subtle sweeping light comet along primary ring
    final cometPos = Offset(
      center.dx + math.cos(phase * 2) * radius,
      center.dy + math.sin(phase * 2) * radius * 0.78,
    );
    canvas.drawCircle(
      cometPos,
      3.5,
      Paint()
        ..color = AstraColors.starlightCyan.withValues(alpha: 0.85)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
  }

  @override
  bool shouldRepaint(covariant _OrbitRingsPainter old) => old.phase != phase;
}
