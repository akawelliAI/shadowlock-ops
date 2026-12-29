// ============================================================================
//  SHADOWLOCK: TACTICAL OPS
//  A top-down tactical stealth game in a single Flutter file.
//
//  Sections
//    1. Bootstrap & theme
//    2. Audio synthesizer
//    3. Persistent (in-memory) progress
//    4. World models
//    5. Mission definitions
//    6. Game simulation
//    7. World & minimap painters
//    8. Game screen, HUD and controls
//    9. Mini-games
//   10. Menus
// ============================================================================

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

// ============================================================================
// 1. BOOTSTRAP & THEME
// ============================================================================

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  await ArcadeAudio.instance.init();
  runApp(const ShadowLockApp());
}

class Palette {
  static const bg = Color(0xFF070B12);
  static const panel = Color(0xF0101826);
  static const line = Color(0xFF1F3550);
  static const cyan = Color(0xFF35E0FF);
  static const green = Color(0xFF3DFF9A);
  static const yellow = Color(0xFFFFD23F);
  static const red = Color(0xFFFF3B52);
  static const purple = Color(0xFFB57BFF);
  static const brass = Color(0xFFD6A84B);
  static const text = Color(0xFFDCEBFF);
  static const dim = Color(0xFF7D93B2);
}

class ShadowLockApp extends StatelessWidget {
  const ShadowLockApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ShadowLock: Tactical Ops',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Palette.bg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: Palette.cyan,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const MainMenuScreen(),
    );
  }
}

/// A reusable bordered tactical button.
class TacButton extends StatelessWidget {
  const TacButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.color = Palette.cyan,
    this.width,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final Color color;
  final double? width;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final c = enabled ? color : Palette.dim;
    return SizedBox(
      width: width,
      child: Material(
        color: c.withValues(alpha: 0.10),
        shape: BeveledRectangleBorder(
          side: BorderSide(color: c.withValues(alpha: 0.8), width: 1.2),
          borderRadius: BorderRadius.circular(8),
        ),
        child: InkWell(
          onTap: enabled
              ? () {
                  ArcadeAudio.instance.play(Sfx.ui);
                  onTap!();
                }
              : null,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 20,
              vertical: compact ? 8 : 12,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(icon, color: c, size: compact ? 16 : 20),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.5,
                      fontSize: compact ? 12 : 14,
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

/// Framed panel used by all overlays.
class TacPanel extends StatelessWidget {
  const TacPanel({
    super.key,
    required this.child,
    this.color = Palette.cyan,
    this.maxWidth = 620,
  });

  final Widget child;
  final Color color;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black.withValues(alpha: 0.72),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Container(
          decoration: BoxDecoration(
            color: Palette.panel,
            border: Border.all(color: color.withValues(alpha: 0.7), width: 1.5),
            borderRadius: BorderRadius.circular(10),
            boxShadow: [
              BoxShadow(color: color.withValues(alpha: 0.25), blurRadius: 30),
            ],
          ),
          padding: const EdgeInsets.all(16),
          // Scrolls on very short screens so nothing overflows.
          child: SingleChildScrollView(child: child),
        ),
      ),
    );
  }
}

TextStyle titleStyle(Color color, [double size = 22]) => TextStyle(
      color: color,
      fontSize: size,
      fontWeight: FontWeight.w900,
      letterSpacing: 3,
      shadows: [Shadow(color: color.withValues(alpha: 0.7), blurRadius: 14)],
    );

// ============================================================================
// 2. AUDIO SYNTHESIZER
// ============================================================================

enum Sfx {
  step,
  softStep,
  click,
  snap,
  chime,
  fanfare,
  fail,
  takedown,
  shot,
  emp,
  lure,
  alert,
  ui,
}

/// Generates every sound as 16-bit mono PCM WAV at runtime.
class ArcadeAudio {
  ArcadeAudio._();
  static final ArcadeAudio instance = ArcadeAudio._();

  static const int _rate = 22050;

  bool enabled = true;
  bool _ready = false;
  final Map<Sfx, Uint8List> _bank = {};
  final List<AudioPlayer> _pool = [];
  int _next = 0;

  AudioPlayer? _siren;
  AudioPlayer? _hum;
  late final Uint8List _sirenWav;
  late final Uint8List _humWav;
  bool _sirenOn = false;
  double _humVolume = 0;

  Future<void> init() async {
    _buildBank();
    try {
      await AudioPlayer.global.setAudioContext(
        AudioContext(
          android: const AudioContextAndroid(
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.game,
            audioFocus: AndroidAudioFocus.none,
          ),
          iOS: AudioContextIOS(category: AVAudioSessionCategory.ambient),
        ),
      );
    } catch (_) {
      // Some platforms do not support audio contexts.
    }
    try {
      for (var i = 0; i < 6; i++) {
        final p = AudioPlayer();
        await p.setReleaseMode(ReleaseMode.stop);
        _pool.add(p);
      }
      _siren = AudioPlayer();
      await _siren!.setReleaseMode(ReleaseMode.loop);
      _hum = AudioPlayer();
      await _hum!.setReleaseMode(ReleaseMode.loop);
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  void _buildBank() {
    final rng = math.Random(7);
    double noise() => rng.nextDouble() * 2 - 1;
    double sine(double f, double t) => math.sin(2 * math.pi * f * t);
    double square(double f, double t) => sine(f, t) >= 0 ? 1.0 : -1.0;

    _bank[Sfx.step] = _synth(0.09, (t, p) {
      return (noise() * 0.35 + sine(90, t) * 0.6) * math.pow(1 - p, 3) * 0.5;
    });
    _bank[Sfx.softStep] = _synth(0.06, (t, p) {
      return noise() * math.pow(1 - p, 4) * 0.12;
    });
    _bank[Sfx.click] = _synth(0.08, (t, p) {
      final ring = sine(2300, t) * 0.5 + sine(3700, t) * 0.3;
      return (ring + noise() * 0.3) * math.exp(-t * 70) * 0.8;
    });
    _bank[Sfx.snap] = _synth(0.22, (t, p) {
      return (noise() * 0.6 + square(140, t) * 0.4) * math.exp(-t * 18) * 0.7;
    });
    _bank[Sfx.chime] = _synth(0.45, (t, p) {
      final f = t < 0.12 ? 660.0 : (t < 0.24 ? 880.0 : 1320.0);
      return (sine(f, t) + sine(f * 2, t) * 0.25) * (1 - p) * 0.45;
    });
    _bank[Sfx.fanfare] = _synth(1.4, (t, p) {
      const notes = [523.25, 659.25, 783.99, 1046.5, 783.99, 1046.5];
      final i = math.min(notes.length - 1, (t / 0.16).floor());
      final f = notes[i];
      final tone = sine(f, t) * 0.6 + sine(f * 2, t) * 0.2 + square(f / 2, t) * 0.1;
      return tone * (p < 0.7 ? 1.0 : (1 - p) / 0.3) * 0.5;
    });
    _bank[Sfx.fail] = _synth(0.9, (t, p) {
      final f = 300 - 200 * p;
      return (square(f, t) * 0.3 + sine(f / 2, t) * 0.6) * (1 - p) * 0.55;
    });
    _bank[Sfx.takedown] = _synth(0.25, (t, p) {
      return (sine(110 - 60 * p, t) + noise() * 0.25) * math.exp(-t * 14) * 0.8;
    });
    _bank[Sfx.shot] = _synth(0.18, (t, p) {
      return (noise() * 0.8 + sine(160, t) * 0.4) * math.exp(-t * 28) * 0.7;
    });
    _bank[Sfx.emp] = _synth(0.7, (t, p) {
      final f = 1400 * math.pow(1 - p, 2) + 60;
      return (sine(f.toDouble(), t) * 0.7 + noise() * 0.2) * (1 - p) * 0.6;
    });
    _bank[Sfx.lure] = _synth(0.3, (t, p) {
      return sine(1500, t) * ((t * 20).floor().isEven ? 1 : 0) * (1 - p) * 0.4;
    });
    _bank[Sfx.alert] = _synth(0.3, (t, p) {
      return square(t < 0.12 ? 700 : 1050, t) * (1 - p) * 0.3;
    });
    _bank[Sfx.ui] = _synth(0.05, (t, p) => sine(1200, t) * (1 - p) * 0.25);

    // Loops: whole numbers of cycles so they repeat without clicks.
    var phase = 0.0;
    _sirenWav = _synth(1.0, (t, p) {
      final f = 600 + 350 * math.sin(2 * math.pi * t);
      phase += 2 * math.pi * f / _rate;
      final s = math.sin(phase);
      return (s + (s >= 0 ? 0.3 : -0.3)) * 0.28;
    });
    _humWav = _synth(1.0, (t, p) {
      return (sine(100, t) * 0.5 + sine(200, t) * 0.25 + sine(1600, t) * 0.08) *
          0.6;
    });
  }

  Uint8List _synth(double seconds, double Function(double t, double p) fn) {
    final n = (seconds * _rate).round();
    final data = ByteData(44 + n * 2);
    void tag(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    tag(0, 'RIFF');
    data.setUint32(4, 36 + n * 2, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, _rate, Endian.little);
    data.setUint32(28, _rate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    tag(36, 'data');
    data.setUint32(40, n * 2, Endian.little);
    for (var i = 0; i < n; i++) {
      final v = fn(i / _rate, i / n).clamp(-1.0, 1.0);
      data.setInt16(44 + i * 2, (v * 32767).round(), Endian.little);
    }
    return data.buffer.asUint8List();
  }

  Future<void> play(Sfx s, [double volume = 1]) async {
    if (!enabled || !_ready) return;
    final player = _pool[_next];
    _next = (_next + 1) % _pool.length;
    try {
      await player.stop();
      await player.play(
        BytesSource(_bank[s]!, mimeType: 'audio/wav'),
        volume: volume.clamp(0.0, 1.0),
      );
    } catch (_) {
      // Audio must never crash the game.
    }
  }

  Future<void> siren(bool on) async {
    final target = on && enabled;
    if (!_ready || target == _sirenOn) return;
    _sirenOn = target;
    try {
      if (target) {
        await _siren!.play(
          BytesSource(_sirenWav, mimeType: 'audio/wav'),
          volume: 0.55,
        );
      } else {
        await _siren!.stop();
      }
    } catch (_) {}
  }

  Future<void> hum(double volume) async {
    if (!_ready) return;
    final v = enabled ? (volume * 10).round() / 10 : 0.0;
    if (v == _humVolume) return;
    final wasSilent = _humVolume == 0;
    _humVolume = v;
    try {
      if (v == 0) {
        await _hum!.stop();
      } else if (wasSilent) {
        await _hum!.play(
          BytesSource(_humWav, mimeType: 'audio/wav'),
          volume: v * 0.4,
        );
      } else {
        await _hum!.setVolume(v * 0.4);
      }
    } catch (_) {}
  }

  void stopLoops() {
    siren(false);
    hum(0);
  }
}

// ============================================================================
// 3. PROGRESS (IN MEMORY)
// ============================================================================

enum Upgrade { lockpick, emp, boots, decrypter }

class UpgradeInfo {
  const UpgradeInfo(this.name, this.description, this.icon, this.baseCost);
  final String name;
  final String description;
  final IconData icon;
  final int baseCost;
}

const Map<Upgrade, UpgradeInfo> kUpgrades = {
  Upgrade.lockpick: UpgradeInfo(
    'LOCKPICK SPEED',
    'Slower pins and wider sweet spots.',
    Icons.vpn_key,
    600,
  ),
  Upgrade.emp: UpgradeInfo(
    'EMP CHARGES',
    '+1 EMP charge per mission and longer blackout.',
    Icons.flash_on,
    800,
  ),
  Upgrade.boots: UpgradeInfo(
    'STEALTH BOOTS',
    'Faster silent crouch and quieter footsteps.',
    Icons.directions_walk,
    700,
  ),
  Upgrade.decrypter: UpgradeInfo(
    'HACKER DECRYPTER',
    'More hacking time and looser tolerances.',
    Icons.memory,
    750,
  ),
};

class Progress extends ChangeNotifier {
  Progress._();
  static final Progress instance = Progress._();

  static const int maxLevel = 3;

  int cash = 500;
  int unlocked = 0;
  bool haptics = true;
  bool showMinimap = true;
  bool showNoise = true;
  bool relaxed = false;

  final Map<Upgrade, int> levels = {for (final u in Upgrade.values) u: 0};
  final Map<int, String> bestRank = {};
  final Map<int, double> bestTime = {};

  int level(Upgrade u) => levels[u]!;
  int cost(Upgrade u) => kUpgrades[u]!.baseCost * (level(u) + 1);
  bool canBuy(Upgrade u) => level(u) < maxLevel && cash >= cost(u);

  void buy(Upgrade u) {
    if (!canBuy(u)) return;
    cash -= cost(u);
    levels[u] = level(u) + 1;
    ArcadeAudio.instance.play(Sfx.chime);
    notifyListeners();
  }

  void complete(int mission, String rank, double time, int reward) {
    cash += reward;
    const order = ['C', 'B', 'A', 'S'];
    final old = bestRank[mission];
    if (old == null || order.indexOf(rank) > order.indexOf(old)) {
      bestRank[mission] = rank;
    }
    final t = bestTime[mission];
    if (t == null || time < t) bestTime[mission] = time;
    unlocked = math.max(unlocked, math.min(mission + 1, kMissionCount - 1));
    notifyListeners();
  }

  void changed() => notifyListeners();

  void buzz([bool heavy = false]) {
    if (!haptics) return;
    if (heavy) {
      HapticFeedback.heavyImpact();
    } else {
      HapticFeedback.selectionClick();
    }
  }
}

// ============================================================================
// 4. WORLD MODELS
// ============================================================================

const double kTile = 48;

typedef Cell = math.Point<int>;

Offset centerOf(Cell c) => Offset((c.x + 0.5) * kTile, (c.y + 0.5) * kTile);

Cell cellOf(Offset p) => Cell((p.dx / kTile).floor(), (p.dy / kTile).floor());

double angleDiff(double a, double b) {
  var d = (a - b) % (2 * math.pi);
  if (d > math.pi) d -= 2 * math.pi;
  return d;
}

Offset closestOnSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return a;
  final t = ((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2;
  return a + ab * t.clamp(0.0, 1.0);
}

enum TileType { wall, floor, shadow, vent, crate, rack }

class Door {
  Door(this.cell, {this.locked = false, this.pins = 4});
  final Cell cell;
  bool locked;
  final int pins;
  double openAmount = 0;
}

enum HackType { circuit, frequency }

class Terminal {
  Terminal(this.cell, this.group, this.type);
  final Cell cell;
  final int group;
  final HackType type;
  bool hacked = false;
}

class Safe {
  Safe(this.cell, {this.pins = 5, this.hasIntel = false, this.cash = 0});
  final Cell cell;
  final int pins;
  final bool hasIntel;
  final int cash;
  bool opened = false;
}

class Intel {
  Intel(this.cell, {this.required = false});
  final Cell cell;
  final bool required;
  bool taken = false;
}

class Laser {
  Laser(
    Cell from,
    Cell to, {
    this.group = 0,
    this.period = 0,
    this.phase = 0,
  })  : a = from.x == to.x
            ? Offset((from.x + 0.5) * kTile, from.y * kTile)
            : Offset(from.x * kTile, (from.y + 0.5) * kTile),
        b = from.x == to.x
            ? Offset((to.x + 0.5) * kTile, (to.y + 1) * kTile)
            : Offset((to.x + 1) * kTile, (to.y + 0.5) * kTile);

  final Offset a;
  final Offset b;
  final int group;

  /// Full on/off cycle in seconds. Zero means permanently on.
  final double period;
  final double phase;

  bool hacked = false;
  double empTimer = 0;
  bool active = true;

  void update(double time, double dt) {
    empTimer = math.max(0.0, empTimer - dt);
    final cycleOn = period == 0 || ((time + phase) % period) < period * 0.55;
    active = !hacked && empTimer == 0 && cycleOn;
  }
}

class SecurityCamera {
  SecurityCamera(
    Cell cell,
    this.baseAngle, {
    this.sweep = 0.8,
    this.speed = 0.7,
    this.group = 0,
    this.range = 260,
  })  : pos = centerOf(cell),
        angle = baseAngle;

  final Offset pos;
  final double baseAngle;
  final double sweep;
  final double speed;
  final int group;
  final double range;
  final double fov = 0.75;

  double angle;
  double awareness = 0;
  double empTimer = 0;
  bool hacked = false;

  bool get active => !hacked && empTimer == 0;
}

enum GuardState { patrol, suspicious, investigate, search, chase, down }

class Guard {
  Guard(this.route)
      : pos = centerOf(route.first),
        angle = 0 {
    if (route.length > 1) {
      angle = (centerOf(route[1]) - pos).direction;
    }
  }

  final List<Cell> route;
  Offset pos;
  double angle;
  GuardState state = GuardState.patrol;
  int waypoint = 0;
  List<Offset> path = [];
  Offset? target;
  double timer = 0;
  double repath = 0;
  double awareness = 0;
  double shootCooldown = 0.8;
  double muzzle = 0;
  double walk = 0;
  bool seesPlayer = false;
  bool bodyFound = false;

  bool get isDown => state == GuardState.down;
}

class NoiseRing {
  NoiseRing(this.pos, this.radius, this.color);
  final Offset pos;
  final double radius;
  final Color color;
  double age = 0;
}

class Particle {
  Particle(this.pos, this.vel, this.color, this.life);
  Offset pos;
  Offset vel;
  final Color color;
  double life;
}

class FloatText {
  // ============================================================================
// 5. MISSION DEFINITIONS
// ============================================================================

/// Builds a map by carving rooms out of solid rock.
class Level {
  Level(this.width, this.height)
      : tiles = List.generate(
          height,
          (_) => List.filled(width, TileType.wall),
        );

  final int width;
  final int height;
  final List<List<TileType>> tiles;
  final List<Door> doors = [];
  final List<Terminal> terminals = [];
  final List<Safe> safes = [];
  final List<Intel> intel = [];
  final List<Laser> lasers = [];
  final List<SecurityCamera> cameras = [];
  final List<Guard> guards = [];
  Cell start = const Cell(1, 1);
  Rect exit = Rect.zero;

  void fill(int x, int y, int w, int h, TileType type) {
    for (var j = y; j < y + h; j++) {
      for (var i = x; i < x + w; i++) {
        tiles[j][i] = type;
      }
    }
  }

  void room(int x, int y, int w, int h) => fill(x, y, w, h, TileType.floor);
  void shadow(int x, int y, int w, int h) => fill(x, y, w, h, TileType.shadow);

  void crates(List<List<int>> list, [TileType type = TileType.crate]) {
    for (final c in list) {
      tiles[c[1]][c[0]] = type;
    }
  }

  void vent(int x, int y) => tiles[y][x] = TileType.vent;

  void door(int x, int y, {bool locked = false, int pins = 4}) {
    tiles[y][x] = TileType.floor;
    doors.add(Door(Cell(x, y), locked: locked, pins: pins));
  }

  void guard(List<List<int>> route) {
    guards.add(Guard([for (final p in route) Cell(p[0], p[1])]));
  }

  void exitZone(int x, int y, int w, int h) {
    exit = Rect.fromLTWH(x * kTile, y * kTile, w * kTile, h * kTile);
  }
}

class MissionInfo {
  const MissionInfo({
    required this.name,
    required this.codename,
    required this.briefing,
    required this.tips,
    required this.parTime,
    required this.reward,
    required this.visionRange,
    required this.build,
  });

  final String name;
  final String codename;
  final String briefing;
  final List<String> tips;
  final double parTime;
  final int reward;
  final double visionRange;
  final Level Function() build;
}

const int kMissionCount = 5;

final List<MissionInfo> kMissions = [
  const MissionInfo(
    name: 'The Warehouse',
    codename: 'COLD STORAGE',
    briefing: 'A smuggling ledger is locked in the warehouse office. '
        'Get in, take it, and leave through the loading yard.',
    tips: [
      'Dark floor tiles hide you unless a guard is very close.',
      'Running is loud. Toggle SNEAK near guards.',
      'Stand next to a locked door and press PICK LOCK.',
    ],
    parTime: 100,
    reward: 600,
    visionRange: 210,
    build: _missionOne,
  ),
  const MissionInfo(
    name: 'Security Wing',
    codename: 'GLASS EYE',
    briefing: 'Retrieve the access manifest from the evidence vault. '
        'A laser barrier seals it; find the security terminal.',
    tips: [
      'Cameras sweep. Move when they look away.',
      'Hack the terminal in the security office to drop the lasers.',
      'Approach a guard from behind for a silent TAKEDOWN.',
    ],
    parTime: 140,
    reward: 900,
    visionRange: 225,
    build: _missionTwo,
  ),
  const MissionInfo(
    name: 'The Vault',
    codename: 'BRASS HEART',
    briefing: 'The prototype drive sits in a five-pin safe inside the vault. '
        'Patrols are tight. Use lures to pull them away.',
    tips: [
      'LURE throws a noisemaker in the direction you face.',
      'The guard room terminal controls the vault laser.',
      'Bodies found by other guards raise the alarm.',
    ],
    parTime: 180,
    reward: 1300,
    visionRange: 235,
    build: _missionThree,
  ),
  const MissionInfo(
    name: 'Server Blackout',
    codename: 'DEAD SIGNAL',
    briefing: 'Pull the encryption core from the server complex. '
        'Expect heavy laser grids and alert patrols.',
    tips: [
      'EMP knocks out nearby cameras and lasers for a few seconds.',
      'Blinking lasers run on a timer. Wait for the gap.',
      'The cable tunnel hides the laser control terminal.',
    ],
    parTime: 210,
    reward: 1700,
    visionRange: 245,
    build: _missionFour,
  ),
  const MissionInfo(
    name: 'Executive Extraction',
    codename: 'LAST LIGHT',
    briefing: 'Steal the launch cipher from the executive suite and reach '
        'the chopper on the rooftop pad. There is no second chance.',
    tips: [
      'The security hub terminal disables the suite laser.',
      'A second terminal in the boardroom kills the atrium cameras.',
      'Vents make you invisible. Use them during alarms.',
    ],
    parTime: 300,
    reward: 2500,
    visionRange: 250,
    build: _missionFive,
  ),
];

Level _missionOne() {
  final l = Level(28, 16);
  l.room(1, 1, 7, 14);
  l.room(9, 1, 11, 14);
  l.room(21, 1, 6, 6);
  l.room(21, 8, 6, 7);
  l.shadow(1, 11, 3, 4);
  l.shadow(9, 1, 2, 2);
  l.shadow(9, 7, 2, 2);
  l.shadow(13, 4, 2, 2);
  l.shadow(17, 13, 3, 2);
  l.shadow(25, 5, 2, 2);
  l.shadow(21, 13, 2, 2);
  l.crates([
    [11, 4], [12, 4], [11, 5], [15, 4], [16, 4],
    [11, 10], [12, 10], [15, 9], [15, 10], [16, 10],
    [4, 6], [5, 6], [4, 7],
  ]);
  l.door(8, 4);
  l.door(8, 11);
  l.door(20, 3, locked: true);
  l.door(20, 11, locked: true);
  l.door(23, 7);
  l.start = const Cell(2, 13);
  l.intel.add(Intel(const Cell(25, 2), required: true));
  l.intel.add(Intel(const Cell(2, 2)));
  l.safes.add(Safe(const Cell(26, 1), pins: 4, cash: 250));
  l.guard([[10, 2], [18, 2], [18, 7], [10, 7]]);
  l.guard([[18, 12], [10, 12]]);
  l.guard([[22, 9], [25, 9], [25, 13], [22, 13]]);
  l.exitZone(24, 12, 3, 3);
  return l;
}

Level _missionTwo() {
  final l = Level(34, 20);
  l.room(1, 13, 9, 6);
  l.room(1, 1, 9, 11);
  l.room(11, 1, 5, 18);
  l.room(17, 1, 8, 8);
  l.room(17, 10, 8, 9);
  l.room(26, 1, 7, 11);
  l.room(26, 13, 7, 6);
  l.shadow(1, 17, 3, 2);
  l.shadow(1, 10, 2, 2);
  l.shadow(11, 8, 1, 3);
  l.shadow(15, 11, 1, 3);
  l.shadow(24, 1, 1, 3);
  l.shadow(17, 16, 2, 3);
  l.shadow(26, 9, 2, 3);
  l.shadow(26, 17, 2, 2);
  l.vent(11, 1);
  l.vent(15, 18);
  l.vent(24, 8);
  l.crates([
    [4, 5], [5, 5], [4, 6], [20, 13], [21, 13], [20, 14],
    [21, 4], [30, 6], [31, 6],
  ]);
  l.door(4, 12);
  l.door(10, 15);
  l.door(10, 5);
  l.door(16, 4, locked: true);
  l.door(16, 14);
  l.door(20, 9);
  l.door(25, 4);
  l.door(25, 15, locked: true);
  l.door(27, 12);
  l.start = const Cell(2, 17);
  l.terminals.add(Terminal(const Cell(18, 1), 1, HackType.circuit));
  l.lasers.add(Laser(const Cell(28, 1), const Cell(28, 11), group: 1));
  l.cameras.add(SecurityCamera(const Cell(13, 1), math.pi / 2, sweep: 0.7));
  l.cameras.add(
    SecurityCamera(const Cell(24, 10), math.pi * 0.75, group: 1),
  );
  l.intel.add(Intel(const Cell(31, 2), required: true));
  l.intel.add(Intel(const Cell(2, 2)));
  l.safes.add(Safe(const Cell(32, 11), pins: 4, cash: 300));
  l.guard([[13, 3], [13, 16]]);
  l.guard([[2, 2], [8, 2], [8, 9], [2, 9]]);
  l.guard([[23, 11], [23, 17], [18, 17], [18, 11]]);
  l.guard([[19, 6], [23, 6], [23, 2], [19, 2]]);
  l.guard([[26, 2], [26, 10]]);
  l.exitZone(30, 16, 3, 3);
  return l;
}

Level _missionThree() {
  final l = Level(36, 22);
  l.room(1, 16, 10, 5);
  l.room(1, 1, 10, 14);
  l.room(12, 1, 12, 20);
  l.room(25, 6, 10, 10);
  l.room(25, 1, 10, 4);
  l.room(25, 17, 10, 4);
  // Inner vault wall.
  l.fill(30, 6, 1, 10, TileType.wall);
  l.shadow(1, 19, 3, 2);
  l.shadow(1, 13, 2, 2);
  l.shadow(5, 7, 2, 2);
  l.shadow(12, 1, 2, 2);
  l.shadow(12, 19, 3, 2);
  l.shadow(21, 19, 3, 2);
  l.shadow(17, 7, 2, 2);
  l.shadow(25, 14, 2, 2);
  l.shadow(31, 14, 4, 2);
  l.shadow(25, 1, 1, 2);
  l.vent(23, 1);
  l.vent(12, 11);
  l.vent(29, 15);
  l.crates([
    [4, 5], [4, 6], [7, 5], [7, 6], [4, 9], [7, 9],
    [15, 5], [16, 5], [19, 5], [20, 5],
    [15, 14], [16, 14], [19, 14], [20, 14],
    [17, 10], [18, 10], [17, 11], [18, 11],
  ]);
  l.door(5, 15);
  l.door(11, 18);
  l.door(11, 4, locked: true);
  l.door(24, 10, locked: true);
  l.door(24, 2);
  l.door(26, 5);
  l.door(24, 19);
  l.door(27, 16);
  l.door(30, 10, locked: true, pins: 5);
  l.start = const Cell(2, 19);
  l.terminals.add(Terminal(const Cell(33, 1), 1, HackType.frequency));
  l.lasers.add(Laser(const Cell(28, 6), const Cell(28, 15), group: 1));
  l.cameras.add(SecurityCamera(const Cell(17, 1), math.pi / 2, group: 1));
  l.cameras.add(SecurityCamera(const Cell(25, 6), math.pi / 4, group: 1));
  l.cameras.add(
    SecurityCamera(const Cell(10, 14), -math.pi * 0.75, group: 2),
  );
  l.safes.add(Safe(const Cell(34, 10), pins: 5, hasIntel: true, cash: 400));
  l.intel.add(Intel(const Cell(2, 2)));
  l.intel.add(Intel(const Cell(22, 1)));
  l.guard([[2, 3], [9, 3], [9, 12], [2, 12]]);
  l.guard([[13, 3], [22, 3], [22, 9], [13, 9]]);
  l.guard([[22, 17], [13, 17], [13, 12], [22, 12]]);
  l.guard([[27, 3], [32, 3]]);
  l.guard([[26, 8], [26, 13]]);
  l.guard([[27, 19], [31, 19]]);
  l.exitZone(32, 18, 3, 3);
  return l;
}

Level _missionFour() {
  final l = Level(40, 22);
  l.room(1, 1, 7, 6);
  l.room(1, 8, 7, 13);
  l.room(9, 1, 20, 20);
  l.room(30, 1, 9, 9);
  l.room(30, 11, 9, 10);
  for (final x in [12, 16, 20, 24]) {
    l.fill(x, 3, 1, 6, TileType.rack);
    l.fill(x, 12, 1, 6, TileType.rack);
  }
  l.shadow(6, 1, 2, 2);
  l.shadow(1, 18, 3, 3);
  l.shadow(9, 1, 2, 2);
  l.shadow(13, 5, 1, 3);
  l.shadow(21, 13, 1, 3);
  l.shadow(17, 9, 1, 1);
  l.shadow(9, 11, 2, 1);
  l.shadow(27, 20, 2, 1);
  l.shadow(30, 1, 1, 2);
  l.shadow(30, 11, 2, 2);
  l.vent(23, 5);
  l.vent(15, 15);
  l.vent(28, 1);
  l.vent(38, 11);
  l.crates([
    [34, 15], [35, 15], [34, 16], [3, 4], [4, 4],
  ]);
  l.door(4, 7);
  l.door(8, 3, locked: true);
  l.door(8, 16);
  l.door(29, 5, locked: true, pins: 5);
  l.door(29, 16);
  l.door(31, 10);
  l.start = const Cell(2, 2);
  l.terminals.add(Terminal(const Cell(1, 20), 1, HackType.circuit));
  l.terminals.add(Terminal(const Cell(30, 20), 2, HackType.frequency));
  l.lasers.add(Laser(const Cell(33, 1), const Cell(33, 9), group: 1));
  l.lasers.add(Laser(const Cell(1, 11), const Cell(7, 11), period: 3.6));
  l.lasers.add(
    Laser(const Cell(1, 14), const Cell(7, 14), period: 3.6, phase: 1.8),
  );
  l.lasers.add(Laser(const Cell(14, 9), const Cell(14, 11), period: 4));
  l.lasers.add(
    Laser(const Cell(22, 9), const Cell(22, 11), period: 4, phase: 2),
  );
  l.lasers.add(
    Laser(const Cell(18, 18), const Cell(18, 20), period: 3, phase: 1),
  );
  l.cameras.add(SecurityCamera(const Cell(18, 1), math.pi / 2, group: 2));
  l.cameras.add(SecurityCamera(const Cell(9, 20), -math.pi / 4, group: 2));
  l.cameras.add(SecurityCamera(const Cell(28, 10), math.pi, group: 2));
  l.intel.add(Intel(const Cell(37, 2), required: true));
  l.intel.add(Intel(const Cell(27, 1)));
  l.safes.add(Safe(const Cell(38, 9), pins: 5, cash: 500));
  l.guard([[10, 10], [27, 10]]);
  l.guard([[27, 2], [10, 2]]);
  l.guard([[27, 19], [10, 19]]);
  l.guard([[26, 3], [26, 17]]);
  l.guard([[31, 2], [31, 8]]);
  l.guard([[32, 13], [37, 13], [37, 18], [32, 18]]);
  l.exitZone(36, 18, 3, 3);
  return l;
}

Level _missionFive() {
  final l = Level(46, 26);
  l.room(1, 19, 9, 6);
  l.room(1, 1, 9, 8);
  l.room(1, 10, 9, 8);
  l.room(11, 1, 14, 24);
  l.room(26, 1, 9, 9);
  l.room(26, 11, 9, 14);
  l.room(36, 11, 9, 14);
  l.room(36, 1, 9, 9);
  l.shadow(1, 23, 3, 2);
  l.shadow(8, 1, 2, 2);
  l.shadow(1, 16, 2, 2);
  l.shadow(11, 1, 2, 2);
  l.shadow(11, 10, 1, 3);
  l.shadow(23, 14, 2, 2);
  l.shadow(17, 22, 2, 3);
  l.shadow(26, 1, 2, 2);
  l.shadow(33, 23, 2, 2);
  l.shadow(36, 22, 2, 3);
  l.shadow(43, 16, 2, 3);
  l.shadow(36, 8, 2, 2);
  l.vent(24, 1);
  l.vent(11, 17);
  l.vent(24, 24);
  l.vent(34, 9);
  l.vent(36, 11);
  l.crates([
    [15, 6], [20, 6], [15, 10], [20, 10], [15, 14], [20, 14],
    [15, 18], [20, 18], [4, 5], [5, 5], [4, 14], [5, 14],
    [30, 15], [30, 16], [30, 17], [30, 18], [30, 19], [30, 20],
    [39, 22], [40, 22], [37, 5], [43, 5],
  ]);
  l.door(5, 18);
  l.door(10, 22);
  l.door(5, 9);
  l.door(10, 13);
  l.door(10, 4, locked: true);
  l.door(25, 5, locked: true);
  l.door(25, 18);
  l.door(30, 10);
  l.door(35, 18, locked: true, pins: 5);
  l.door(40, 10, locked: true, pins: 5);
  l.start = const Cell(2, 23);
  l.terminals.add(Terminal(const Cell(33, 1), 1, HackType.circuit));
  l.terminals.add(Terminal(const Cell(26, 24), 2, HackType.frequency));
  l.lasers.add(Laser(const Cell(36, 15), const Cell(44, 15), group: 1));
  l.lasers.add(Laser(const Cell(11, 8), const Cell(24, 8), period: 5));
  l.lasers.add(
    Laser(const Cell(11, 16), const Cell(24, 16), period: 5, phase: 2.5),
  );
  l.cameras.add(SecurityCamera(const Cell(17, 1), math.pi / 2, group: 2));
  l.cameras.add(SecurityCamera(const Cell(11, 24), -math.pi / 4, group: 2));
  l.cameras.add(SecurityCamera(const Cell(34, 11), math.pi * 0.75, group: 1));
  l.cameras.add(
    SecurityCamera(const Cell(44, 24), -math.pi * 0.75, group: 1),
  );
  l.cameras.add(SecurityCamera(const Cell(36, 1), math.pi / 4, group: 2));
  l.intel.add(Intel(const Cell(43, 12), required: true));
  l.intel.add(Intel(const Cell(2, 2)));
  l.intel.add(Intel(const Cell(34, 2)));
  l.safes.add(Safe(const Cell(44, 23), pins: 5, cash: 800));
  l.guard([[2, 3], [8, 3], [8, 7], [2, 7]]);
  l.guard([[2, 12], [8, 12], [8, 16], [2, 16]]);
  l.guard([[13, 4], [22, 4]]);
  l.guard([[22, 12], [13, 12]]);
  l.guard([[13, 20], [22, 20]]);
  l.guard([[28, 3], [32, 3], [32, 7], [28, 7]]);
  l.guard([[28, 13], [32, 13], [32, 22], [28, 22]]);
  l.guard([[38, 20], [42, 20]]);
  l.guard([[37, 8], [43, 8]]);
  l.guard([[43, 2], [37, 2]]);
  l.exitZone(39, 3, 4, 3);
  return l;
}
  // ============================================================================
// 6. GAME SIMULATION
// ============================================================================

enum GameStatus { playing, won, failed }

enum ActionKind { none, pickDoor, pickSafe, hack, takedown, intel }

class GameAction {
  const GameAction(this.kind, this.label, [this.target]);
  final ActionKind kind;
  final String label;
  final Object? target;
  static const none = GameAction(ActionKind.none, 'NO TARGET');
}

class MiniGameRequest {
  MiniGameRequest(this.action, {this.pins = 4, this.hack});
  final GameAction action;
  final int pins;
  final HackType? hack;
}

class MissionResult {
  MissionResult(this.rank, this.reward, this.score);
  final String rank;
  final int reward;
  final int score;
}

class GameWorld {
  GameWorld(this.index)
      : info = kMissions[index],
        level = kMissions[index].build() {
    pos = centerOf(level.start);
    emps = 1 + Progress.instance.level(Upgrade.emp);
    lures = 3 + (index >= 2 ? 1 : 0);
    say(info.tips.first);
  }

  final int index;
  final MissionInfo info;
  final Level level;
  final math.Random rng = math.Random();

  static const double radius = 13;

  late Offset pos;
  double facing = -math.pi / 2;
  double walk = 0;
  Offset input = Offset.zero;
  bool sneaking = false;
  double health = 100;
  late int emps;
  late int lures;

  double time = 0;
  GameStatus status = GameStatus.playing;
  String failReason = '';
  MissionResult? result;

  bool alarm = false;
  double lockdown = 0;
  double evade = 0;
  int alarmCount = 0;
  Offset lastKnown = Offset.zero;
  int takedowns = 0;
  int bonusCash = 0;

  String message = '';
  double messageTime = 0;

  double _stepTimer = 0;
  double _shockCooldown = 0;
  double empFlash = 0;
  double hurtFlash = 0;

  final List<NoiseRing> rings = [];
  final List<Particle> particles = [];
  final List<FloatText> texts = [];
  final List<Lure> thrown = [];

  // ---- Queries --------------------------------------------------------------

  TileType tileAt(int x, int y) {
    if (x < 0 || y < 0 || x >= level.width || y >= level.height) {
      return TileType.wall;
    }
    return level.tiles[y][x];
  }

  Door? doorAt(int x, int y) {
    for (final d in level.doors) {
      if (d.cell.x == x && d.cell.y == y) return d;
    }
    return null;
  }

  bool _hasObject(int x, int y) =>
      level.terminals.any((t) => t.cell.x == x && t.cell.y == y) ||
      level.safes.any((s) => s.cell.x == x && s.cell.y == y);

  bool isSolid(int x, int y) {
    final t = tileAt(x, y);
    if (t == TileType.wall || t == TileType.crate || t == TileType.rack) {
      return true;
    }
    final d = doorAt(x, y);
    if (d != null && d.locked) return true;
    return _hasObject(x, y);
  }

  bool isOpaque(int x, int y) {
    final t = tileAt(x, y);
    if (t == TileType.wall || t == TileType.crate || t == TileType.rack) {
      return true;
    }
    final d = doorAt(x, y);
    return d != null && d.openAmount < 0.5;
  }

  bool guardPassable(int x, int y) {
    final t = tileAt(x, y);
    if (t == TileType.vent) return false;
    return !isSolid(x, y);
  }

  /// Grid DDA raycast. Returns the distance to the first opaque tile.
  double castRay(Offset from, double angle, double maxDist) {
    final dx = math.cos(angle);
    final dy = math.sin(angle);
    var cx = (from.dx / kTile).floor();
    var cy = (from.dy / kTile).floor();
    final sx = dx >= 0 ? 1 : -1;
    final sy = dy >= 0 ? 1 : -1;
    final deltaX = dx == 0 ? double.infinity : (kTile / dx).abs();
    final deltaY = dy == 0 ? double.infinity : (kTile / dy).abs();
    var maxX = dx == 0
        ? double.infinity
        : (dx > 0 ? (cx + 1) * kTile - from.dx : from.dx - cx * kTile) /
            dx.abs();
    var maxY = dy == 0
        ? double.infinity
        : (dy > 0 ? (cy + 1) * kTile - from.dy : from.dy - cy * kTile) /
            dy.abs();
    while (true) {
      double t;
      if (maxX < maxY) {
        t = maxX;
        maxX += deltaX;
        cx += sx;
      } else {
        t = maxY;
        maxY += deltaY;
        cy += sy;
      }
      if (t >= maxDist) return maxDist;
      if (isOpaque(cx, cy)) return t;
    }
  }

  bool lineOfSight(Offset a, Offset b) {
    final d = (b - a).distance;
    return castRay(a, (b - a).direction, d) >= d - 0.5;
  }

  TileType get playerTile {
    final c = cellOf(pos);
    return tileAt(c.x, c.y);
  }

  bool get inCover =>
      playerTile == TileType.shadow || playerTile == TileType.vent;

  bool get seenByAnyone =>
      level.guards.any((g) => !g.isDown && g.seesPlayer) ||
      level.cameras.any((c) => c.active && c.awareness > 0.2);

  bool get hasRequiredIntel =>
      level.intel.where((i) => i.required).every((i) => i.taken) &&
      level.safes.where((s) => s.hasIntel).every((s) => s.opened);

  int get intelTotal =>
      level.intel.length + level.safes.where((s) => s.hasIntel).length;

  int get intelTaken =>
      level.intel.where((i) => i.taken).length +
      level.safes.where((s) => s.hasIntel && s.opened).length;

  String get objective => hasRequiredIntel
      ? 'Reach the EXTRACTION zone'
      : 'Secure the primary intel';

  Offset get objectivePos {
    for (final i in level.intel) {
      if (i.required && !i.taken) return centerOf(i.cell);
    }
    for (final s in level.safes) {
      if (s.hasIntel && !s.opened) return centerOf(s.cell);
    }
    return level.exit.center;
  }

  // ---- Feedback -------------------------------------------------------------

  void say(String text, [double seconds = 3.5]) {
    message = text;
    messageTime = seconds;
  }

  void floatText(Offset at, String text, Color color) {
    texts.add(FloatText(at, text, color));
  }

  void burst(Offset at, Color color, [int count = 14]) {
    for (var i = 0; i < count; i++) {
      final v = Offset.fromDirection(
        rng.nextDouble() * math.pi * 2,
        30 + rng.nextDouble() * 110,
      );
      particles.add(Particle(at, v, color, 0.4 + rng.nextDouble() * 0.5));
    }
  }

  // ---- Main update ----------------------------------------------------------

  void update(double dt) {
    if (status != GameStatus.playing) return;
    time += dt;
    messageTime = math.max(0.0, messageTime - dt);
    _shockCooldown = math.max(0.0, _shockCooldown - dt);
    empFlash = math.max(0.0, empFlash - dt);
    hurtFlash = math.max(0.0, hurtFlash - dt);

    _updateLasers(dt);
    _updatePlayer(dt);
    _updateDoors(dt);
    _updateLures(dt);
    _updateCameras(dt);
    for (final g in level.guards) {
      _updateGuard(g, dt);
      if (status != GameStatus.playing) return;
    }
    _updateAlarm(dt);
    _updateEffects(dt);

    if (health <= 0) {
      _fail('Agent down. You took too much fire.');
    } else if (status == GameStatus.playing && level.exit.contains(pos)) {
      if (hasRequiredIntel) {
        _win();
      } else if (messageTime == 0) {
        say('Extraction refused: primary intel missing.', 2);
      }
    }
  }

  void _updatePlayer(double dt) {
    final boots = Progress.instance.level(Upgrade.boots);
    var move = input;
    if (move.distance > 1) move = move / move.distance;
    final speed = sneaking ? 74.0 + boots * 14 : 148.0;
    final moving = move.distance > 0.08;

    if (moving) {
      facing = move.direction;
      final delta = move * speed * dt;
      // Sub-steps prevent tunnelling; push-out gives smooth wall sliding.
      final steps = math.max(1, (delta.distance / 4).ceil());
      for (var i = 0; i < steps; i++) {
        pos += delta / steps.toDouble();
        _resolveWalls();
        _resolveLasers();
      }
      walk += dt * speed * 0.09;
      _stepTimer -= dt;
      if (_stepTimer <= 0) {
        _stepTimer = sneaking ? 0.55 : 0.32;
        final loud = sneaking ? 34.0 - boots * 9 : 140.0 - boots * 10;
        ArcadeAudio.instance.play(
          sneaking ? Sfx.softStep : Sfx.step,
          sneaking ? 0.5 : 0.7,
        );
        if (playerTile != TileType.vent) {
          emitNoise(pos, loud * move.distance, Palette.cyan);
        }
      }
    } else {
      _stepTimer = 0.1;
      _resolveLasers();
    }
  }

  void _resolveWalls() {
    final c = cellOf(pos);
    for (var y = c.y - 1; y <= c.y + 1; y++) {
      for (var x = c.x - 1; x <= c.x + 1; x++) {
        if (!isSolid(x, y)) continue;
        final left = x * kTile;
        final top = y * kTile;
        final closest = Offset(
          pos.dx.clamp(left, left + kTile),
          pos.dy.clamp(top, top + kTile),
        );
        final diff = pos - closest;
        final d = diff.distance;
        if (d > 0 && d < radius) {
          pos = closest + diff / d * radius;
        }
      }
    }
  }

  void _resolveLasers() {
    for (final l in level.lasers) {
      if (!l.active) continue;
      final closest = closestOnSegment(pos, l.a, l.b);
      final diff = pos - closest;
      final d = diff.distance;
      const reach = radius - 2;
      if (d >= reach) continue;
      final normal = d > 0.01
          ? diff / d
          : (l.a.dx == l.b.dx ? const Offset(-1, 0) : const Offset(0, 1));
      pos = closest + normal * reach;
      _resolveWalls();
      if (_shockCooldown == 0) {
        _shockCooldown = 1.5;
        health -= 8;
        hurtFlash = 0.3;
        burst(closest, Palette.red);
        triggerAlarm(pos, 'Laser grid tripped!');
      }
    }
  }

  void _updateLasers(double dt) {
    var nearest = 9999.0;
    for (final l in level.lasers) {
      l.update(time, dt);
      if (l.active) {
        final d = (pos - closestOnSegment(pos, l.a, l.b)).distance;
        nearest = math.min(nearest, d);
      }
    }
    ArcadeAudio.instance.hum((1 - nearest / 220).clamp(0.0, 1.0));
  }

  void _updateDoors(double dt) {
    for (final d in level.doors) {
      if (d.locked) continue;
      final c = centerOf(d.cell);
      final near = (pos - c).distance < 56 ||
          level.guards.any((g) => !g.isDown && (g.pos - c).distance < 56);
      d.openAmount =
          (d.openAmount + (near ? dt : -dt) * 4).clamp(0.0, 1.0);
    }
  }

  void emitNoise(Offset at, double range, Color color) {
    if (range <= 4) return;
    rings.add(NoiseRing(at, range, color));
    for (final g in level.guards) {
      if (g.isDown || g.state == GuardState.chase) continue;
      final d = (g.pos - at).distance;
      final effective = lineOfSight(at, g.pos) ? range : range * 0.6;
      if (d > effective) continue;
      if (g.state == GuardState.patrol) {
        floatText(g.pos, '?', Palette.yellow);
      }
      g.state = GuardState.investigate;
      g.target = at;
      g.repath = 0;
      g.timer = 0;
    }
  }

  void _updateLures(double dt) {
    for (final l in thrown) {
      if (l.t < 1) {
        l.t += dt * 2.4;
        continue;
      }
      l.pulse -= dt;
      if (l.pulse <= 0 && l.pulses < 3) {
        l.pulse = 1.0;
        l.pulses++;
        ArcadeAudio.instance.play(Sfx.lure, 0.8);
        emitNoise(l.pos, 250, Palette.yellow);
      }
    }
    thrown.removeWhere((l) => l.pulses >= 3 && l.pulse <= 0);
  }

  // ---- Detection ------------------------------------------------------------

  bool _canSee(Offset eye, double angle, double fov, double range) {
    final tile = playerTile;
    if (tile == TileType.vent) return false;
    final to = pos - eye;
    final d = to.distance;
    if (tile == TileType.shadow && d > 52) return false;
    if (d < 30) return lineOfSight(eye, pos);
    final reach = sneaking ? range * 0.85 : range;
    if (d > reach) return false;
    if (angleDiff(to.direction, angle).abs() > fov / 2) return false;
    return lineOfSight(eye, pos);
  }

  double _detectRate(double dist, double range) {
    var rate = 0.8 + (1 - (dist / range).clamp(0.0, 1.0)) * 2.6;
    if (sneaking) rate *= 0.7;
    if (Progress.instance.relaxed) rate *= 0.55;
    return rate;
  }

  void _updateCameras(double dt) {
    for (final c in level.cameras) {
      c.empTimer = math.max(0.0, c.empTimer - dt);
      if (!c.active) {
        c.awareness = 0;
        continue;
      }
      final sees = _canSee(c.pos, c.angle, c.fov, c.range);
      if (sees) {
        c.awareness += _detectRate((pos - c.pos).distance, c.range) * dt * 0.8;
        c.angle += angleDiff((pos - c.pos).direction, c.angle) *
            math.min(1.0, dt * 3);
        if (c.awareness >= 1) {
          c.awareness = 1;
          triggerAlarm(pos, 'Camera spotted you!');
        }
      } else {
        c.awareness = math.max(0.0, c.awareness - dt * 0.6);
        final wanted = c.baseAngle + math.sin(time * c.speed) * c.sweep;
        c.angle += angleDiff(wanted, c.angle) * math.min(1.0, dt * 4);
      }
    }
  }

  // ---- Guards ---------------------------------------------------------------

  void _updateGuard(Guard g, double dt) {
    g.muzzle = math.max(0.0, g.muzzle - dt);
    if (g.isDown) return;

    final range = info.visionRange * (alarm ? 1.12 : 1.0);
    final fov = alarm ? 1.35 : 1.1;
    g.seesPlayer = _canSee(g.pos, g.angle, fov, range);
    final dist = (pos - g.pos).distance;

    if (g.seesPlayer) {
      g.awareness += _detectRate(dist, range) * dt * (alarm ? 3 : 1);
      if (g.state == GuardState.patrol && g.awareness > 0.25) {
        g.state = GuardState.suspicious;
        floatText(g.pos, '?', Palette.yellow);
        ArcadeAudio.instance.play(Sfx.click, 0.5);
      }
      if (g.state != GuardState.chase && g.awareness >= 1) {
        g.state = GuardState.chase;
        g.shootCooldown = 0.7;
        floatText(g.pos, '!', Palette.red);
        triggerAlarm(pos, 'A guard spotted you!');
      }
    } else {
      g.awareness = math.max(0.0, g.awareness - dt * 0.45);
    }
    g.awareness = math.min(1.0, g.awareness);

    _checkBodies(g, range, fov);

    switch (g.state) {
      case GuardState.patrol:
        final goal = centerOf(g.route[g.waypoint]);
        if (g.timer > 0) {
          g.timer -= dt;
          g.angle += math.sin(time * 2.2) * dt * 0.9;
        } else if (_walkTo(g, goal, 56, dt)) {
          g.waypoint = (g.waypoint + 1) % g.route.length;
          g.timer = 1.0;
          g.path = [];
        }
      case GuardState.suspicious:
        _turn(g, (pos - g.pos).direction, dt * 3);
        if (!g.seesPlayer && g.awareness < 0.9) {
          g.state = GuardState.investigate;
          g.target = pos;
          g.repath = 0;
          g.timer = 0;
        }
      case GuardState.investigate:
        if (g.seesPlayer) {
          g.target = pos;
          _turn(g, (pos - g.pos).direction, dt * 4);
        }
        if (_walkTo(g, g.target ?? g.pos, 72, dt)) {
          g.state = GuardState.search;
          g.timer = 3.5;
        }
      case GuardState.search:
        g.timer -= dt;
        g.angle += dt * 1.8;
        if (g.timer <= 0) {
          if (alarm) {
            g.state = GuardState.investigate;
            g.target = _randomNear(lastKnown, 4);
            g.repath = 0;
          } else {
            _resumePatrol(g);
          }
        }
      case GuardState.chase:
        _chase(g, dt, dist);
      case GuardState.down:
        break;
    }
  }

  void _checkBodies(Guard g, double range, double fov) {
    if (g.state == GuardState.chase) return;
    for (final other in level.guards) {
      if (!other.isDown || other.bodyFound) continue;
      final to = other.pos - g.pos;
      if (to.distance > range * 0.8) continue;
      if (angleDiff(to.direction, g.angle).abs() > fov / 2) continue;
      final c = cellOf(other.pos);
      if (tileAt(c.x, c.y) == TileType.shadow) continue;
      if (!lineOfSight(g.pos, other.pos)) continue;
      other.bodyFound = true;
      floatText(g.pos, 'MAN DOWN!', Palette.red);
      triggerAlarm(other.pos, 'A body was discovered!');
    }
  }

  void _chase(Guard g, double dt, double dist) {
    if (g.seesPlayer) {
      lastKnown = pos;
      g.target = pos;
      _turn(g, (pos - g.pos).direction, dt * 8);
      g.shootCooldown -= dt;
      if (g.shootCooldown <= 0 && dist < 240) {
        g.shootCooldown = Progress.instance.relaxed ? 1.5 : 1.0;
        g.muzzle = 0.1;
        ArcadeAudio.instance.play(Sfx.shot, 0.8);
        final chance = (1.05 - dist / 320).clamp(0.25, 0.95);
        if (rng.nextDouble() < chance) {
          health -= Progress.instance.relaxed ? 10 : 18;
          hurtFlash = 0.3;
          burst(pos, Palette.red, 8);
          Progress.instance.buzz(true);
        }
      }
      if (dist < 25) {
        _fail('Apprehended by a guard.');
        return;
      }
      if (dist > 100) _walkTo(g, pos, 112, dt);
      if (dist <= 100) {
        // Close the final distance directly.
        final next = g.pos + Offset.fromDirection((pos - g.pos).direction, 100 * dt);
        final c = cellOf(next);
        if (guardPassable(c.x, c.y)) {
          g.pos = next;
          g.walk += dt * 9;
        }
      }
    } else if (_walkTo(g, g.target ?? lastKnown, 108, dt)) {
      g.state = GuardState.search;
      g.timer = 2.5;
    }
  }

  void _resumePatrol(Guard g) {
    g.state = GuardState.patrol;
    g.path = [];
    g.repath = 0;
    g.timer = 0;
    g.target = null;
  }

  void _turn(Guard g, double wanted, double amount) {
    final d = angleDiff(wanted, g.angle);
    g.angle += d.clamp(-amount, amount);
  }

  Offset _randomNear(Offset at, int spread) {
    final c = cellOf(at);
    for (var i = 0; i < 20; i++) {
      final x = c.x + rng.nextInt(spread * 2 + 1) - spread;
      final y = c.y + rng.nextInt(spread * 2 + 1) - spread;
      if (guardPassable(x, y)) return centerOf(Cell(x, y));
    }
    return at;
  }

  /// Moves a guard toward a goal. Returns true on arrival or if unreachable.
  bool _walkTo(Guard g, Offset goal, double speed, double dt) {
    if ((g.pos - goal).distance < 8) return true;
    g.repath -= dt;
    if (g.repath <= 0 || g.path.isEmpty) {
      g.repath = 0.45;
      g.path = findPath(cellOf(g.pos), cellOf(goal));
      if (g.path.isEmpty) return true;
    }
    var next = g.path.first;
    while ((g.pos - next).distance < 5 && g.path.length > 1) {
      g.path.removeAt(0);
      next = g.path.first;
    }
    final to = next - g.pos;
    final d = to.distance;
    if (d < 5) return true;
    final step = math.min(d, speed * dt);
    g.pos += to / d * step;
    g.walk += dt * speed * 0.09;
    _turn(g, to.direction, dt * 7);
    return false;
  }

  Create a massive, production-ready, deeply detailed horizontal (landscape) top-down tactical stealth
claude-sonnet-5.6
Here is the rest of the game in 6 separate code boxes (Blocks 2 to 7), none much bigger than the first. Tap Copy on each one and paste it at the bottom of main.dart, in order.

Block 2 of 7: Missions
dart

// ============================================================================
// 5. MISSION DEFINITIONS
// ============================================================================

/// Builds a map by carving rooms out of solid rock.
class Level {
  Level(this.width, this.height)
      : tiles = List.generate(
          height,
          (_) => List.filled(width, TileType.wall),
        );

  final int width;
  final int height;
  final List<List<TileType>> tiles;
  final List<Door> doors = [];
  final List<Terminal> terminals = [];
  final List<Safe> safes = [];
  final List<Intel> intel = [];
  final List<Laser> lasers = [];
  final List<SecurityCamera> cameras = [];
  final List<Guard> guards = [];
  Cell start = const Cell(1, 1);
  Rect exit = Rect.zero;

  void fill(int x, int y, int w, int h, TileType type) {
    for (var j = y; j < y + h; j++) {
      for (var i = x; i < x + w; i++) {
        tiles[j][i] = type;
      }
    }
  }

  void room(int x, int y, int w, int h) => fill(x, y, w, h, TileType.floor);
  void shadow(int x, int y, int w, int h) => fill(x, y, w, h, TileType.shadow);

  void crates(List<List<int>> list, [TileType type = TileType.crate]) {
    for (final c in list) {
      tiles[c[1]][c[0]] = type;
    }
  }

  void vent(int x, int y) => tiles[y][x] = TileType.vent;

  void door(int x, int y, {bool locked = false, int pins = 4}) {
    tiles[y][x] = TileType.floor;
    doors.add(Door(Cell(x, y), locked: locked, pins: pins));
  }

  void guard(List<List<int>> route) {
    guards.add(Guard([for (final p in route) Cell(p[0], p[1])]));
  }

  void exitZone(int x, int y, int w, int h) {
    exit = Rect.fromLTWH(x * kTile, y * kTile, w * kTile, h * kTile);
  }
}

class MissionInfo {
  const MissionInfo({
    required this.name,
    required this.codename,
    required this.briefing,
    required this.tips,
    required this.parTime,
    required this.reward,
    required this.visionRange,
    required this.build,
  });

  final String name;
  final String codename;
  final String briefing;
  final List<String> tips;
  final double parTime;
  final int reward;
  final double visionRange;
  final Level Function() build;
}

const int kMissionCount = 5;

final List<MissionInfo> kMissions = [
  const MissionInfo(
    name: 'The Warehouse',
    codename: 'COLD STORAGE',
    briefing: 'A smuggling ledger is locked in the warehouse office. '
        'Get in, take it, and leave through the loading yard.',
    tips: [
      'Dark floor tiles hide you unless a guard is very close.',
      'Running is loud. Toggle SNEAK near guards.',
      'Stand next to a locked door and press PICK LOCK.',
    ],
    parTime: 100,
    reward: 600,
    visionRange: 210,
    build: _missionOne,
  ),
  const MissionInfo(
    name: 'Security Wing',
    codename: 'GLASS EYE',
    briefing: 'Retrieve the access manifest from the evidence vault. '
        'A laser barrier seals it; find the security terminal.',
    tips: [
      'Cameras sweep. Move when they look away.',
      'Hack the terminal in the security office to drop the lasers.',
      'Approach a guard from behind for a silent TAKEDOWN.',
    ],
    parTime: 140,
    reward: 900,
    visionRange: 225,
    build: _missionTwo,
  ),
  const MissionInfo(
    name: 'The Vault',
    codename: 'BRASS HEART',
    briefing: 'The prototype drive sits in a five-pin safe inside the vault. '
        'Patrols are tight. Use lures to pull them away.',
    tips: [
      'LURE throws a noisemaker in the direction you face.',
      'The guard room terminal controls the vault laser.',
      'Bodies found by other guards raise the alarm.',
    ],
    parTime: 180,
    reward: 1300,
    visionRange: 235,
    build: _missionThree,
  ),
  const MissionInfo(
    name: 'Server Blackout',
    codename: 'DEAD SIGNAL',
    briefing: 'Pull the encryption core from the server complex. '
        'Expect heavy laser grids and alert patrols.',
    tips: [
      'EMP knocks out nearby cameras and lasers for a few seconds.',
      'Blinking lasers run on a timer. Wait for the gap.',
      'The cable tunnel hides the laser control terminal.',
    ],
    parTime: 210,
    reward: 1700,
    visionRange: 245,
    build: _missionFour,
  ),
  const MissionInfo(
    name: 'Executive Extraction',
    codename: 'LAST LIGHT',
    briefing: 'Steal the launch cipher from the executive suite and reach '
        'the chopper on the rooftop pad. There is no second chance.',
    tips: [
      'The security hub terminal disables the suite laser.',
      'A second terminal in the boardroom kills the atrium cameras.',
      'Vents make you invisible. Use them during alarms.',
    ],
    parTime: 300,
    reward: 2500,
    visionRange: 250,
    build: _missionFive,
  ),
];

Level _missionOne() {
  final l = Level(28, 16);
  l.room(1, 1, 7, 14);
  l.room(9, 1, 11, 14);
  l.room(21, 1, 6, 6);
  l.room(21, 8, 6, 7);
  l.shadow(1, 11, 3, 4);
  l.shadow(9, 1, 2, 2);
  l.shadow(9, 7, 2, 2);
  l.shadow(13, 4, 2, 2);
  l.shadow(17, 13, 3, 2);
  l.shadow(25, 5, 2, 2);
  l.shadow(21, 13, 2, 2);
  l.crates([
    [11, 4], [12, 4], [11, 5], [15, 4], [16, 4],
    [11, 10], [12, 10], [15, 9], [15, 10], [16, 10],
    [4, 6], [5, 6], [4, 7],
  ]);
  l.door(8, 4);
  l.door(8, 11);
  l.door(20, 3, locked: true);
  l.door(20, 11, locked: true);
  l.door(23, 7);
  l.start = const Cell(2, 13);
  l.intel.add(Intel(const Cell(25, 2), required: true));
  l.intel.add(Intel(const Cell(2, 2)));
  l.safes.add(Safe(const Cell(26, 1), pins: 4, cash: 250));
  l.guard([[10, 2], [18, 2], [18, 7], [10, 7]]);
  l.guard([[18, 12], [10, 12]]);
  l.guard([[22, 9], [25, 9], [25, 13], [22, 13]]);
  l.exitZone(24, 12, 3, 3);
  return l;
}

Level _missionTwo() {
  final l = Level(34, 20);
  l.room(1, 13, 9, 6);
  l.room(1, 1, 9, 11);
  l.room(11, 1, 5, 18);
  l.room(17, 1, 8, 8);
  l.room(17, 10, 8, 9);
  l.room(26, 1, 7, 11);
  l.room(26, 13, 7, 6);
  l.shadow(1, 17, 3, 2);
  l.shadow(1, 10, 2, 2);
  l.shadow(11, 8, 1, 3);
  l.shadow(15, 11, 1, 3);
  l.shadow(24, 1, 1, 3);
  l.shadow(17, 16, 2, 3);
  l.shadow(26, 9, 2, 3);
  l.shadow(26, 17, 2, 2);
  l.vent(11, 1);
  l.vent(15, 18);
  l.vent(24, 8);
  l.crates([
    [4, 5], [5, 5], [4, 6], [20, 13], [21, 13], [20, 14],
    [21, 4], [30, 6], [31, 6],
  ]);
  l.door(4, 12);
  l.door(10, 15);
  l.door(10, 5);
  l.door(16, 4, locked: true);
  l.door(16, 14);
  l.door(20, 9);
  l.door(25, 4);
  l.door(25, 15, locked: true);
  l.door(27, 12);
  l.start = const Cell(2, 17);
  l.terminals.add(Terminal(const Cell(18, 1), 1, HackType.circuit));
  l.lasers.add(Laser(const Cell(28, 1), const Cell(28, 11), group: 1));
  l.cameras.add(SecurityCamera(const Cell(13, 1), math.pi / 2, sweep: 0.7));
  l.cameras.add(
    SecurityCamera(const Cell(24, 10), math.pi * 0.75, group: 1),
  );
  l.intel.add(Intel(const Cell(31, 2), required: true));
  l.intel.add(Intel(const Cell(2, 2)));
  l.safes.add(Safe(const Cell(32, 11), pins: 4, cash: 300));
  l.guard([[13, 3], [13, 16]]);
  l.guard([[2, 2], [8, 2], [8, 9], [2, 9]]);
  l.guard([[23, 11], [23, 17], [18, 17], [18, 11]]);
  l.guard([[19, 6], [23, 6], [23, 2], [19, 2]]);
  l.guard([[26, 2], [26, 10]]);
  l.exitZone(30, 16, 3, 3);
  return l;
}

Level _missionThree() {
  final l = Level(36, 22);
  l.room(1, 16, 10, 5);
  l.room(1, 1, 10, 14);
  l.room(12, 1, 12, 20);
  l.room(25, 6, 10, 10);
  l.room(25, 1, 10, 4);
  l.room(25, 17, 10, 4);
  // Inner vault wall.
  l.fill(30, 6, 1, 10, TileType.wall);
  l.shadow(1, 19, 3, 2);
  l.shadow(1, 13, 2, 2);
  l.shadow(5, 7, 2, 2);
  l.shadow(12, 1, 2, 2);
  l.shadow(12, 19, 3, 2);
  l.shadow(21, 19, 3, 2);
  l.shadow(17, 7, 2, 2);
  l.shadow(25, 14, 2, 2);
  l.shadow(31, 14, 4, 2);
  l.shadow(25, 1, 1, 2);
  l.vent(23, 1);
  l.vent(12, 11);
  l.vent(29, 15);
  l.crates([
    [4, 5], [4, 6], [7, 5], [7, 6], [4, 9], [7, 9],
    [15, 5], [16, 5], [19, 5], [20, 5],
    [15, 14], [16, 14], [19, 14], [20, 14],
    [17, 10], [18, 10], [17, 11], [18, 11],
  ]);
  l.door(5, 15);
  l.door(11, 18);
  l.door(11, 4, locked: true);
  l.door(24, 10, locked: true);
  l.door(24, 2);
  l.door(26, 5);
  l.door(24, 19);
  l.door(27, 16);
  l.door(30, 10, locked: true, pins: 5);
  l.start = const Cell(2, 19);
  l.terminals.add(Terminal(const Cell(33, 1), 1, HackType.frequency));
  l.lasers.add(Laser(const Cell(28, 6), const Cell(28, 15), group: 1));
  l.cameras.add(SecurityCamera(const Cell(17, 1), math.pi / 2, group: 1));
  l.cameras.add(SecurityCamera(const Cell(25, 6), math.pi / 4, group: 1));
  l.cameras.add(
    SecurityCamera(const Cell(10, 14), -math.pi * 0.75, group: 2),
  );
  l.safes.add(Safe(const Cell(34, 10), pins: 5, hasIntel: true, cash: 400));
  l.intel.add(Intel(const Cell(2, 2)));
  l.intel.add(Intel(const Cell(22, 1)));
  l.guard([[2, 3], [9, 3], [9, 12], [2, 12]]);
  l.guard([[13, 3], [22, 3], [22, 9], [13, 9]]);
  l.guard([[22, 17], [13, 17], [13, 12], [22, 12]]);
  l.guard([[27, 3], [32, 3]]);
  l.guard([[26, 8], [26, 13]]);
  l.guard([[27, 19], [31, 19]]);
  l.exitZone(32, 18, 3, 3);
  return l;
}

Level _missionFour() {
  final l = Level(40, 22);
  l.room(1, 1, 7, 6);
  l.room(1, 8, 7, 13);
  l.room(9, 1, 20, 20);
  l.room(30, 1, 9, 9);
  l.room(30, 11, 9, 10);
  for (final x in [12, 16, 20, 24]) {
    l.fill(x, 3, 1, 6, TileType.rack);
    l.fill(x, 12, 1, 6, TileType.rack);
  }
  l.shadow(6, 1, 2, 2);
  l.shadow(1, 18, 3, 3);
  l.shadow(9, 1, 2, 2);
  l.shadow(13, 5, 1, 3);
  l.shadow(21, 13, 1, 3);
  l.shadow(17, 9, 1, 1);
  l.shadow(9, 11, 2, 1);
  l.shadow(27, 20, 2, 1);
  l.shadow(30, 1, 1, 2);
  l.shadow(30, 11, 2, 2);
  l.vent(23, 5);
  l.vent(15, 15);
  l.vent(28, 1);
  l.vent(38, 11);
  l.crates([
    [34, 15], [35, 15], [34, 16], [3, 4], [4, 4],
  ]);
  l.door(4, 7);
  l.door(8, 3, locked: true);
  l.door(8, 16);
  l.door(29, 5, locked: true, pins: 5);
  l.door(29, 16);
  l.door(31, 10);
  l.start = const Cell(2, 2);
  l.terminals.add(Terminal(const Cell(1, 20), 1, HackType.circuit));
  l.terminals.add(Terminal(const Cell(30, 20), 2, HackType.frequency));
  l.lasers.add(Laser(const Cell(33, 1), const Cell(33, 9), group: 1));
  l.lasers.add(Laser(const Cell(1, 11), const Cell(7, 11), period: 3.6));
  l.lasers.add(
    Laser(const Cell(1, 14), const Cell(7, 14), period: 3.6, phase: 1.8),
  );
  l.lasers.add(Laser(const Cell(14, 9), const Cell(14, 11), period: 4));
  l.lasers.add(
    Laser(const Cell(22, 9), const Cell(22, 11), period: 4, phase: 2),
  );
  l.lasers.add(
    Laser(const Cell(18, 18), const Cell(18, 20), period: 3, phase: 1),
  );
  l.cameras.add(SecurityCamera(const Cell(18, 1), math.pi / 2, group: 2));
  l.cameras.add(SecurityCamera(const Cell(9, 20), -math.pi / 4, group: 2));
  l.cameras.add(SecurityCamera(const Cell(28, 10), math.pi, group: 2));
  l.intel.add(Intel(const Cell(37, 2), required: true));
  l.intel.add(Intel(const Cell(27, 1)));
  l.safes.add(Safe(const Cell(38, 9), pins: 5, cash: 500));
  l.guard([[10, 10], [27, 10]]);
  l.guard([[27, 2], [10, 2]]);
  l.guard([[27, 19], [10, 19]]);
  l.guard([[26, 3], [26, 17]]);
  l.guard([[31, 2], [31, 8]]);
  l.guard([[32, 13], [37, 13], [37, 18], [32, 18]]);
  l.exitZone(36, 18, 3, 3);
  return l;
}

Level _missionFive() {
  final l = Level(46, 26);
  l.room(1, 19, 9, 6);
  l.room(1, 1, 9, 8);
  l.room(1, 10, 9, 8);
  l.room(11, 1, 14, 24);
  l.room(26, 1, 9, 9);
  l.room(26, 11, 9, 14);
  l.room(36, 11, 9, 14);
  l.room(36, 1, 9, 9);
  l.shadow(1, 23, 3, 2);
  l.shadow(8, 1, 2, 2);
  l.shadow(1, 16, 2, 2);
  l.shadow(11, 1, 2, 2);
  l.shadow(11, 10, 1, 3);
  l.shadow(23, 14, 2, 2);
  l.shadow(17, 22, 2, 3);
  l.shadow(26, 1, 2, 2);
  l.shadow(33, 23, 2, 2);
  l.shadow(36, 22, 2, 3);
  l.shadow(43, 16, 2, 3);
  l.shadow(36, 8, 2, 2);
  l.vent(24, 1);
  l.vent(11, 17);
  l.vent(24, 24);
  l.vent(34, 9);
  l.vent(36, 11);
  l.crates([
    [15, 6], [20, 6], [15, 10], [20, 10], [15, 14], [20, 14],
    [15, 18], [20, 18], [4, 5], [5, 5], [4, 14], [5, 14],
    [30, 15], [30, 16], [30, 17], [30, 18], [30, 19], [30, 20],
    [39, 22], [40, 22], [37, 5], [43, 5],
  ]);
  l.door(5, 18);
  l.door(10, 22);
  l.door(5, 9);
  l.door(10, 13);
  l.door(10, 4, locked: true);
  l.door(25, 5, locked: true);
  l.door(25, 18);
  l.door(30, 10);
  l.door(35, 18, locked: true, pins: 5);
  l.door(40, 10, locked: true, pins: 5);
  l.start = const Cell(2, 23);
  l.terminals.add(Terminal(const Cell(33, 1), 1, HackType.circuit));
  l.terminals.add(Terminal(const Cell(26, 24), 2, HackType.frequency));
  l.lasers.add(Laser(const Cell(36, 15), const Cell(44, 15), group: 1));
  l.lasers.add(Laser(const Cell(11, 8), const Cell(24, 8), period: 5));
  l.lasers.add(
    Laser(const Cell(11, 16), const Cell(24, 16), period: 5, phase: 2.5),
  );
  l.cameras.add(SecurityCamera(const Cell(17, 1), math.pi / 2, group: 2));
  l.cameras.add(SecurityCamera(const Cell(11, 24), -math.pi / 4, group: 2));
  l.cameras.add(SecurityCamera(const Cell(34, 11), math.pi * 0.75, group: 1));
  l.cameras.add(
    SecurityCamera(const Cell(44, 24), -math.pi * 0.75, group: 1),
  );
  l.cameras.add(SecurityCamera(const Cell(36, 1), math.pi / 4, group: 2));
  l.intel.add(Intel(const Cell(43, 12), required: true));
  l.intel.add(Intel(const Cell(2, 2)));
  l.intel.add(Intel(const Cell(34, 2)));
  l.safes.add(Safe(const Cell(44, 23), pins: 5, cash: 800));
  l.guard([[2, 3], [8, 3], [8, 7], [2, 7]]);
  l.guard([[2, 12], [8, 12], [8, 16], [2, 16]]);
  l.guard([[13, 4], [22, 4]]);
  l.guard([[22, 12], [13, 12]]);
  l.guard([[13, 20], [22, 20]]);
  l.guard([[28, 3], [32, 3], [32, 7], [28, 7]]);
  l.guard([[28, 13], [32, 13], [32, 22], [28, 22]]);
  l.guard([[38, 20], [42, 20]]);
  l.guard([[37, 8], [43, 8]]);
  l.guard([[43, 2], [37, 2]]);
  l.exitZone(39, 3, 4, 3);
  return l;
}
Block 3 of 7: Game logic
dart

// ============================================================================
// 6. GAME SIMULATION
// ============================================================================

enum GameStatus { playing, won, failed }

enum ActionKind { none, pickDoor, pickSafe, hack, takedown, intel }

class GameAction {
  const GameAction(this.kind, this.label, [this.target]);
  final ActionKind kind;
  final String label;
  final Object? target;
  static const none = GameAction(ActionKind.none, 'NO TARGET');
}

class MiniGameRequest {
  MiniGameRequest(this.action, {this.pins = 4, this.hack});
  final GameAction action;
  final int pins;
  final HackType? hack;
}

class MissionResult {
  MissionResult(this.rank, this.reward, this.score);
  final String rank;
  final int reward;
  final int score;
}

class GameWorld {
  GameWorld(this.index)
      : info = kMissions[index],
        level = kMissions[index].build() {
    pos = centerOf(level.start);
    emps = 1 + Progress.instance.level(Upgrade.emp);
    lures = 3 + (index >= 2 ? 1 : 0);
    say(info.tips.first);
  }

  final int index;
  final MissionInfo info;
  final Level level;
  final math.Random rng = math.Random();

  static const double radius = 13;

  late Offset pos;
  double facing = -math.pi / 2;
  double walk = 0;
  Offset input = Offset.zero;
  bool sneaking = false;
  double health = 100;
  late int emps;
  late int lures;

  double time = 0;
  GameStatus status = GameStatus.playing;
  String failReason = '';
  MissionResult? result;

  bool alarm = false;
  double lockdown = 0;
  double evade = 0;
  int alarmCount = 0;
  Offset lastKnown = Offset.zero;
  int takedowns = 0;
  int bonusCash = 0;

  String message = '';
  double messageTime = 0;

  double _stepTimer = 0;
  double _shockCooldown = 0;
  double empFlash = 0;
  double hurtFlash = 0;

  final List<NoiseRing> rings = [];
  final List<Particle> particles = [];
  final List<FloatText> texts = [];
  final List<Lure> thrown = [];

  // ---- Queries --------------------------------------------------------------

  TileType tileAt(int x, int y) {
    if (x < 0 || y < 0 || x >= level.width || y >= level.height) {
      return TileType.wall;
    }
    return level.tiles[y][x];
  }

  Door? doorAt(int x, int y) {
    for (final d in level.doors) {
      if (d.cell.x == x && d.cell.y == y) return d;
    }
    return null;
  }

  bool _hasObject(int x, int y) =>
      level.terminals.any((t) => t.cell.x == x && t.cell.y == y) ||
      level.safes.any((s) => s.cell.x == x && s.cell.y == y);

  bool isSolid(int x, int y) {
    final t = tileAt(x, y);
    if (t == TileType.wall || t == TileType.crate || t == TileType.rack) {
      return true;
    }
    final d = doorAt(x, y);
    if (d != null && d.locked) return true;
    return _hasObject(x, y);
  }

  bool isOpaque(int x, int y) {
    final t = tileAt(x, y);
    if (t == TileType.wall || t == TileType.crate || t == TileType.rack) {
      return true;
    }
    final d = doorAt(x, y);
    return d != null && d.openAmount < 0.5;
  }

  bool guardPassable(int x, int y) {
    final t = tileAt(x, y);
    if (t == TileType.vent) return false;
    return !isSolid(x, y);
  }

  /// Grid DDA raycast. Returns the distance to the first opaque tile.
  double castRay(Offset from, double angle, double maxDist) {
    final dx = math.cos(angle);
    final dy = math.sin(angle);
    var cx = (from.dx / kTile).floor();
    var cy = (from.dy / kTile).floor();
    final sx = dx >= 0 ? 1 : -1;
    final sy = dy >= 0 ? 1 : -1;
    final deltaX = dx == 0 ? double.infinity : (kTile / dx).abs();
    final deltaY = dy == 0 ? double.infinity : (kTile / dy).abs();
    var maxX = dx == 0
        ? double.infinity
        : (dx > 0 ? (cx + 1) * kTile - from.dx : from.dx - cx * kTile) /
            dx.abs();
    var maxY = dy == 0
        ? double.infinity
        : (dy > 0 ? (cy + 1) * kTile - from.dy : from.dy - cy * kTile) /
            dy.abs();
    while (true) {
      double t;
      if (maxX < maxY) {
        t = maxX;
        maxX += deltaX;
        cx += sx;
      } else {
        t = maxY;
        maxY += deltaY;
        cy += sy;
      }
      if (t >= maxDist) return maxDist;
      if (isOpaque(cx, cy)) return t;
    }
  }

  bool lineOfSight(Offset a, Offset b) {
    final d = (b - a).distance;
    return castRay(a, (b - a).direction, d) >= d - 0.5;
  }

  TileType get playerTile {
    final c = cellOf(pos);
    return tileAt(c.x, c.y);
  }

  bool get inCover =>
      playerTile == TileType.shadow || playerTile == TileType.vent;

  bool get seenByAnyone =>
      level.guards.any((g) => !g.isDown && g.seesPlayer) ||
      level.cameras.any((c) => c.active && c.awareness > 0.2);

  bool get hasRequiredIntel =>
      level.intel.where((i) => i.required).every((i) => i.taken) &&
      level.safes.where((s) => s.hasIntel).every((s) => s.opened);

  int get intelTotal =>
      level.intel.length + level.safes.where((s) => s.hasIntel).length;

  int get intelTaken =>
      level.intel.where((i) => i.taken).length +
      level.safes.where((s) => s.hasIntel && s.opened).length;

  String get objective => hasRequiredIntel
      ? 'Reach the EXTRACTION zone'
      : 'Secure the primary intel';

  Offset get objectivePos {
    for (final i in level.intel) {
      if (i.required && !i.taken) return centerOf(i.cell);
    }
    for (final s in level.safes) {
      if (s.hasIntel && !s.opened) return centerOf(s.cell);
    }
    return level.exit.center;
  }

  // ---- Feedback -------------------------------------------------------------

  void say(String text, [double seconds = 3.5]) {
    message = text;
    messageTime = seconds;
  }

  void floatText(Offset at, String text, Color color) {
    texts.add(FloatText(at, text, color));
  }

  void burst(Offset at, Color color, [int count = 14]) {
    for (var i = 0; i < count; i++) {
      final v = Offset.fromDirection(
        rng.nextDouble() * math.pi * 2,
        30 + rng.nextDouble() * 110,
      );
      particles.add(Particle(at, v, color, 0.4 + rng.nextDouble() * 0.5));
    }
  }

  // ---- Main update ----------------------------------------------------------

  void update(double dt) {
    if (status != GameStatus.playing) return;
    time += dt;
    messageTime = math.max(0.0, messageTime - dt);
    _shockCooldown = math.max(0.0, _shockCooldown - dt);
    empFlash = math.max(0.0, empFlash - dt);
    hurtFlash = math.max(0.0, hurtFlash - dt);

    _updateLasers(dt);
    _updatePlayer(dt);
    _updateDoors(dt);
    _updateLures(dt);
    _updateCameras(dt);
    for (final g in level.guards) {
      _updateGuard(g, dt);
      if (status != GameStatus.playing) return;
    }
    _updateAlarm(dt);
    _updateEffects(dt);

    if (health <= 0) {
      _fail('Agent down. You took too much fire.');
    } else if (status == GameStatus.playing && level.exit.contains(pos)) {
      if (hasRequiredIntel) {
        _win();
      } else if (messageTime == 0) {
        say('Extraction refused: primary intel missing.', 2);
      }
    }
  }

  void _updatePlayer(double dt) {
    final boots = Progress.instance.level(Upgrade.boots);
    var move = input;
    if (move.distance > 1) move = move / move.distance;
    final speed = sneaking ? 74.0 + boots * 14 : 148.0;
    final moving = move.distance > 0.08;

    if (moving) {
      facing = move.direction;
      final delta = move * speed * dt;
      // Sub-steps prevent tunnelling; push-out gives smooth wall sliding.
      final steps = math.max(1, (delta.distance / 4).ceil());
      for (var i = 0; i < steps; i++) {
        pos += delta / steps.toDouble();
        _resolveWalls();
        _resolveLasers();
      }
      walk += dt * speed * 0.09;
      _stepTimer -= dt;
      if (_stepTimer <= 0) {
        _stepTimer = sneaking ? 0.55 : 0.32;
        final loud = sneaking ? 34.0 - boots * 9 : 140.0 - boots * 10;
        ArcadeAudio.instance.play(
          sneaking ? Sfx.softStep : Sfx.step,
          sneaking ? 0.5 : 0.7,
        );
        if (playerTile != TileType.vent) {
          emitNoise(pos, loud * move.distance, Palette.cyan);
        }
      }
    } else {
      _stepTimer = 0.1;
      _resolveLasers();
    }
  }

  void _resolveWalls() {
    final c = cellOf(pos);
    for (var y = c.y - 1; y <= c.y + 1; y++) {
      for (var x = c.x - 1; x <= c.x + 1; x++) {
        if (!isSolid(x, y)) continue;
        final left = x * kTile;
        final top = y * kTile;
        final closest = Offset(
          pos.dx.clamp(left, left + kTile),
          pos.dy.clamp(top, top + kTile),
        );
        final diff = pos - closest;
        final d = diff.distance;
        if (d > 0 && d < radius) {
          pos = closest + diff / d * radius;
        }
      }
    }
  }

  void _resolveLasers() {
    for (final l in level.lasers) {
      if (!l.active) continue;
      final closest = closestOnSegment(pos, l.a, l.b);
      final diff = pos - closest;
      final d = diff.distance;
      const reach = radius - 2;
      if (d >= reach) continue;
      final normal = d > 0.01
          ? diff / d
          : (l.a.dx == l.b.dx ? const Offset(-1, 0) : const Offset(0, 1));
      pos = closest + normal * reach;
      _resolveWalls();
      if (_shockCooldown == 0) {
        _shockCooldown = 1.5;
        health -= 8;
        hurtFlash = 0.3;
        burst(closest, Palette.red);
        triggerAlarm(pos, 'Laser grid tripped!');
      }
    }
  }

  void _updateLasers(double dt) {
    var nearest = 9999.0;
    for (final l in level.lasers) {
      l.update(time, dt);
      if (l.active) {
        final d = (pos - closestOnSegment(pos, l.a, l.b)).distance;
        nearest = math.min(nearest, d);
      }
    }
    ArcadeAudio.instance.hum((1 - nearest / 220).clamp(0.0, 1.0));
  }

  void _updateDoors(double dt) {
    for (final d in level.doors) {
      if (d.locked) continue;
      final c = centerOf(d.cell);
      final near = (pos - c).distance < 56 ||
          level.guards.any((g) => !g.isDown && (g.pos - c).distance < 56);
      d.openAmount =
          (d.openAmount + (near ? dt : -dt) * 4).clamp(0.0, 1.0);
    }
  }

  void emitNoise(Offset at, double range, Color color) {
    if (range <= 4) return;
    rings.add(NoiseRing(at, range, color));
    for (final g in level.guards) {
      if (g.isDown || g.state == GuardState.chase) continue;
      final d = (g.pos - at).distance;
      final effective = lineOfSight(at, g.pos) ? range : range * 0.6;
      if (d > effective) continue;
      if (g.state == GuardState.patrol) {
        floatText(g.pos, '?', Palette.yellow);
      }
      g.state = GuardState.investigate;
      g.target = at;
      g.repath = 0;
      g.timer = 0;
    }
  }

  void _updateLures(double dt) {
    for (final l in thrown) {
      if (l.t < 1) {
        l.t += dt * 2.4;
        continue;
      }
      l.pulse -= dt;
      if (l.pulse <= 0 && l.pulses < 3) {
        l.pulse = 1.0;
        l.pulses++;
        ArcadeAudio.instance.play(Sfx.lure, 0.8);
        emitNoise(l.pos, 250, Palette.yellow);
      }
    }
    thrown.removeWhere((l) => l.pulses >= 3 && l.pulse <= 0);
  }

  // ---- Detection ------------------------------------------------------------

  bool _canSee(Offset eye, double angle, double fov, double range) {
    final tile = playerTile;
    if (tile == TileType.vent) return false;
    final to = pos - eye;
    final d = to.distance;
    if (tile == TileType.shadow && d > 52) return false;
    if (d < 30) return lineOfSight(eye, pos);
    final reach = sneaking ? range * 0.85 : range;
    if (d > reach) return false;
    if (angleDiff(to.direction, angle).abs() > fov / 2) return false;
    return lineOfSight(eye, pos);
  }

  double _detectRate(double dist, double range) {
    var rate = 0.8 + (1 - (dist / range).clamp(0.0, 1.0)) * 2.6;
    if (sneaking) rate *= 0.7;
    if (Progress.instance.relaxed) rate *= 0.55;
    return rate;
  }

  void _updateCameras(double dt) {
    for (final c in level.cameras) {
      c.empTimer = math.max(0.0, c.empTimer - dt);
      if (!c.active) {
        c.awareness = 0;
        continue;
      }
      final sees = _canSee(c.pos, c.angle, c.fov, c.range);
      if (sees) {
        c.awareness += _detectRate((pos - c.pos).distance, c.range) * dt * 0.8;
        c.angle += angleDiff((pos - c.pos).direction, c.angle) *
            math.min(1.0, dt * 3);
        if (c.awareness >= 1) {
          c.awareness = 1;
          triggerAlarm(pos, 'Camera spotted you!');
        }
      } else {
        c.awareness = math.max(0.0, c.awareness - dt * 0.6);
        final wanted = c.baseAngle + math.sin(time * c.speed) * c.sweep;
        c.angle += angleDiff(wanted, c.angle) * math.min(1.0, dt * 4);
      }
    }
  }

  // ---- Guards ---------------------------------------------------------------

  void _updateGuard(Guard g, double dt) {
    g.muzzle = math.max(0.0, g.muzzle - dt);
    if (g.isDown) return;

    final range = info.visionRange * (alarm ? 1.12 : 1.0);
    final fov = alarm ? 1.35 : 1.1;
    g.seesPlayer = _canSee(g.pos, g.angle, fov, range);
    final dist = (pos - g.pos).distance;

    if (g.seesPlayer) {
      g.awareness += _detectRate(dist, range) * dt * (alarm ? 3 : 1);
      if (g.state == GuardState.patrol && g.awareness > 0.25) {
        g.state = GuardState.suspicious;
        floatText(g.pos, '?', Palette.yellow);
        ArcadeAudio.instance.play(Sfx.click, 0.5);
      }
      if (g.state != GuardState.chase && g.awareness >= 1) {
        g.state = GuardState.chase;
        g.shootCooldown = 0.7;
        floatText(g.pos, '!', Palette.red);
        triggerAlarm(pos, 'A guard spotted you!');
      }
    } else {
      g.awareness = math.max(0.0, g.awareness - dt * 0.45);
    }
    g.awareness = math.min(1.0, g.awareness);

    _checkBodies(g, range, fov);

    switch (g.state) {
      case GuardState.patrol:
        final goal = centerOf(g.route[g.waypoint]);
        if (g.timer > 0) {
          g.timer -= dt;
          g.angle += math.sin(time * 2.2) * dt * 0.9;
        } else if (_walkTo(g, goal, 56, dt)) {
          g.waypoint = (g.waypoint + 1) % g.route.length;
          g.timer = 1.0;
          g.path = [];
        }
      case GuardState.suspicious:
        _turn(g, (pos - g.pos).direction, dt * 3);
        if (!g.seesPlayer && g.awareness < 0.9) {
          g.state = GuardState.investigate;
          g.target = pos;
          g.repath = 0;
          g.timer = 0;
        }
      case GuardState.investigate:
        if (g.seesPlayer) {
          g.target = pos;
          _turn(g, (pos - g.pos).direction, dt * 4);
        }
        if (_walkTo(g, g.target ?? g.pos, 72, dt)) {
          g.state = GuardState.search;
          g.timer = 3.5;
        }
      case GuardState.search:
        g.timer -= dt;
        g.angle += dt * 1.8;
        if (g.timer <= 0) {
          if (alarm) {
            g.state = GuardState.investigate;
            g.target = _randomNear(lastKnown, 4);
            g.repath = 0;
          } else {
            _resumePatrol(g);
          }
        }
      case GuardState.chase:
        _chase(g, dt, dist);
      case GuardState.down:
        break;
    }
  }

  void _checkBodies(Guard g, double range, double fov) {
    if (g.state == GuardState.chase) return;
    for (final other in level.guards) {
      if (!other.isDown || other.bodyFound) continue;
      final to = other.pos - g.pos;
      if (to.distance > range * 0.8) continue;
      if (angleDiff(to.direction, g.angle).abs() > fov / 2) continue;
      final c = cellOf(other.pos);
      if (tileAt(c.x, c.y) == TileType.shadow) continue;
      if (!lineOfSight(g.pos, other.pos)) continue;
      other.bodyFound = true;
      floatText(g.pos, 'MAN DOWN!', Palette.red);
      triggerAlarm(other.pos, 'A body was discovered!');
    }
  }

  void _chase(Guard g, double dt, double dist) {
    if (g.seesPlayer) {
      lastKnown = pos;
      g.target = pos;
      _turn(g, (pos - g.pos).direction, dt * 8);
      g.shootCooldown -= dt;
      if (g.shootCooldown <= 0 && dist < 240) {
        g.shootCooldown = Progress.instance.relaxed ? 1.5 : 1.0;
        g.muzzle = 0.1;
        ArcadeAudio.instance.play(Sfx.shot, 0.8);
        final chance = (1.05 - dist / 320).clamp(0.25, 0.95);
        if (rng.nextDouble() < chance) {
          health -= Progress.instance.relaxed ? 10 : 18;
          hurtFlash = 0.3;
          burst(pos, Palette.red, 8);
          Progress.instance.buzz(true);
        }
      }
      if (dist < 25) {
        _fail('Apprehended by a guard.');
        return;
      }
      if (dist > 100) _walkTo(g, pos, 112, dt);
      if (dist <= 100) {
        // Close the final distance directly.
        final next = g.pos + Offset.fromDirection((pos - g.pos).direction, 100 * dt);
        final c = cellOf(next);
        if (guardPassable(c.x, c.y)) {
          g.pos = next;
          g.walk += dt * 9;
        }
      }
    } else if (_walkTo(g, g.target ?? lastKnown, 108, dt)) {
      g.state = GuardState.search;
      g.timer = 2.5;
    }
  }

  void _resumePatrol(Guard g) {
    g.state = GuardState.patrol;
    g.path = [];
    g.repath = 0;
    g.timer = 0;
    g.target = null;
  }

  void _turn(Guard g, double wanted, double amount) {
    final d = angleDiff(wanted, g.angle);
    g.angle += d.clamp(-amount, amount);
  }

  Offset _randomNear(Offset at, int spread) {
    final c = cellOf(at);
    for (var i = 0; i < 20; i++) {
      final x = c.x + rng.nextInt(spread * 2 + 1) - spread;
      final y = c.y + rng.nextInt(spread * 2 + 1) - spread;
      if (guardPassable(x, y)) return centerOf(Cell(x, y));
    }
    return at;
  }

  /// Moves a guard toward a goal. Returns true on arrival or if unreachable.
  bool _walkTo(Guard g, Offset goal, double speed, double dt) {
    if ((g.pos - goal).distance < 8) return true;
    g.repath -= dt;
    if (g.repath <= 0 || g.path.isEmpty) {
      g.repath = 0.45;
      g.path = findPath(cellOf(g.pos), cellOf(goal));
      if (g.path.isEmpty) return true;
    }
    var next = g.path.first;
    while ((g.pos - next).distance < 5 && g.path.length > 1) {
      g.path.removeAt(0);
      next = g.path.first;
    }
    final to = next - g.pos;
    final d = to.distance;
    if (d < 5) return true;
    final step = math.min(d, speed * dt);
    g.pos += to / d * step;
    g.walk += dt * speed * 0.09;
    _turn(g, to.direction, dt * 7);
    return false;
  }

  /// Breadth-first search over the tile grid with 8-way movement.
  List<Offset> findPath(Cell start, Cell goal) {
    var end = goal;
    if (!guardPassable(end.x, end.y)) {
      const around = [
        Cell(1, 0), Cell(-1, 0), Cell(0, 1), Cell(0, -1),
        Cell(1, 1), Cell(-1, -1), Cell(1, -1), Cell(-1, 1),
      ];
      var found = false;
      for (final o in around) {
        final n = goal + o;
        if (guardPassable(n.x, n.y)) {
          end = n;
          found = true;
          break;
        }
      }
      if (!found) return [];
    }
    if (start == end) return [centerOf(end)];

    const dirs = [
      Cell(1, 0), Cell(-1, 0), Cell(0, 1), Cell(0, -1),
      Cell(1, 1), Cell(-1, -1), Cell(1, -1), Cell(-1, 1),
    ];
    final came = <Cell, Cell>{start: start};
    final queue = <Cell>[start];
    var head = 0;
    while (head < queue.length) {
      final current = queue[head++];
      if (current == end) break;
      for (final d in dirs) {
        final n = current + d;
        if (came.containsKey(n) || !guardPassable(n.x, n.y)) continue;
        // Forbid cutting across solid corners.
        if (d.x != 0 &&
            d.y != 0 &&
            (!guardPassable(current.x + d.x, current.y) ||
                !guardPassable(current.x, current.y + d.y))) {
          continue;
        }
        came[n] = current;
        queue.add(n);
      }
    }
    if (!came.containsKey(end)) return [];
    final path = <Offset>[];
    var c = end;
    while (c != start) {
      path.add(centerOf(c));
      c = came[c]!;
    }
    return path.reversed.toList();
  }

  // ---- Alarm ----------------------------------------------------------------

  void triggerAlarm(Offset at, String reason) {
    lastKnown = at;
    evade = 0;
    if (alarm) return;
    alarm = true;
    alarmCount++;
    lockdown = Progress.instance.relaxed ? 50 : 35;
    say('$reason Hide until the alert cools down.', 4);
    ArcadeAudio.instance.play(Sfx.alert);
    ArcadeAudio.instance.siren(true);
    Progress.instance.buzz(true);
    for (final g in level.guards) {
      if (g.isDown || g.state == GuardState.chase) continue;
      if ((g.pos - at).distance < 560) {
        g.state = GuardState.investigate;
        g.target = at;
        g.repath = 0;
      }
    }
  }

  void _updateAlarm(double dt) {
    if (!alarm) return;
    lockdown -= dt;
    if (seenByAnyone) {
      evade = 0;
    } else {
      // Cover cools the alert much faster than open floor.
      evade += dt / (inCover ? 7 : 18);
    }
    if (evade >= 1) {
      alarm = false;
      evade = 0;
      ArcadeAudio.instance.siren(false);
      ArcadeAudio.instance.play(Sfx.chime, 0.7);
      say('Alert cleared. Guards returning to patrol.');
      for (final g in level.guards) {
        if (!g.isDown) {
          g.awareness = 0;
          _resumePatrol(g);
        }
      }
    } else if (lockdown <= 0) {
      _fail('Facility lockdown. All exits sealed.');
    }
  }

  void _updateEffects(double dt) {
    for (final r in rings) {
      r.age += dt;
    }
    rings.removeWhere((r) => r.age > 0.6);
    for (final p in particles) {
      p.pos += p.vel * dt;
      p.vel *= math.max(0.0, 1 - dt * 3);
      p.life -= dt;
    }
    particles.removeWhere((p) => p.life <= 0);
    for (final t in texts) {
      t.age += dt;
    }
    texts.removeWhere((t) => t.age > 1.1);
  }

  // ---- Actions --------------------------------------------------------------

  GameAction currentAction() {
    for (final g in level.guards) {
      if (g.isDown || g.state == GuardState.chase) continue;
      if ((g.pos - pos).distance > 46) continue;
      final behind = angleDiff((pos - g.pos).direction, g.angle).abs() > 1.5;
      if ((behind || g.awareness < 0.25) && lineOfSight(pos, g.pos)) {
        return GameAction(ActionKind.takedown, 'TAKEDOWN', g);
      }
    }
    bool near(Cell c) => (centerOf(c) - pos).distance < 66;
    for (final i in level.intel) {
      if (!i.taken && near(i.cell)) {
        return GameAction(ActionKind.intel, 'EXTRACT INTEL', i);
      }
    }
    for (final s in level.safes) {
      if (!s.opened && near(s.cell)) {
        return GameAction(ActionKind.pickSafe, 'CRACK SAFE', s);
      }
    }
    for (final t in level.terminals) {
      if (!t.hacked && near(t.cell)) {
        return GameAction(ActionKind.hack, 'HACK TERMINAL', t);
      }
    }
    for (final d in level.doors) {
      if (d.locked && near(d.cell)) {
        return GameAction(ActionKind.pickDoor, 'PICK LOCK', d);
      }
    }
    return GameAction.none;
  }

  /// Performs instant actions; returns a request if a mini-game is needed.
  MiniGameRequest? interact() {
    if (status != GameStatus.playing) return null;
    final action = currentAction();
    switch (action.kind) {
      case ActionKind.none:
        return null;
      case ActionKind.takedown:
        final g = action.target! as Guard;
        g.state = GuardState.down;
        g.seesPlayer = false;
        g.awareness = 0;
        takedowns++;
        burst(g.pos, Palette.purple);
        floatText(g.pos, 'TAKEDOWN', Palette.purple);
        ArcadeAudio.instance.play(Sfx.takedown);
        Progress.instance.buzz(true);
        return null;
      case ActionKind.intel:
        final i = action.target! as Intel;
        i.taken = true;
        burst(centerOf(i.cell), Palette.green, 24);
        floatText(centerOf(i.cell), 'INTEL SECURED', Palette.green);
        ArcadeAudio.instance.play(Sfx.chime);
        say(objective);
        return null;
      case ActionKind.pickDoor:
        return MiniGameRequest(action, pins: (action.target! as Door).pins);
      case ActionKind.pickSafe:
        return MiniGameRequest(action, pins: (action.target! as Safe).pins);
      case ActionKind.hack:
        return MiniGameRequest(action, hack: (action.target! as Terminal).type);
    }
  }

  void resolveMiniGame(MiniGameRequest request, bool success) {
    if (!success) {
      triggerAlarm(pos, 'Tamper sensor triggered!');
      return;
    }
    final target = request.action.target;
    if (target is Door) {
      target.locked = false;
      floatText(centerOf(target.cell), 'UNLOCKED', Palette.brass);
    } else if (target is Safe) {
      target.opened = true;
      bonusCash += target.cash;
      burst(centerOf(target.cell), Palette.brass, 28);
      floatText(
        centerOf(target.cell),
        target.hasIntel ? 'INTEL + \$${target.cash}' : '+\$${target.cash}',
        Palette.brass,
      );
      say(objective);
    } else if (target is Terminal) {
      target.hacked = true;
      for (final l in level.lasers) {
        if (l.group == target.group) l.hacked = true;
      }
      for (final c in level.cameras) {
        if (c.group == target.group) c.hacked = true;
      }
      floatText(centerOf(target.cell), 'SYSTEM OFFLINE', Palette.green);
      say('Linked lasers and cameras are permanently offline.');
    }
    ArcadeAudio.instance.play(Sfx.chime);
  }

  void throwLure() {
    if (status != GameStatus.playing) return;
    if (lures <= 0) {
      say('No lures left.', 1.5);
      return;
    }
    lures--;
    final reach = castRay(pos, facing, 230);
    final to = pos + Offset.fromDirection(facing, math.max(0.0, reach - 14));
    thrown.add(Lure(pos, to));
  }

  void fireEmp() {
    if (status != GameStatus.playing) return;
    if (emps <= 0) {
      say('EMP depleted.', 1.5);
      return;
    }
    emps--;
    empFlash = 0.5;
    final duration = 6.0 + Progress.instance.level(Upgrade.emp) * 1.5;
    for (final c in level.cameras) {
      if ((c.pos - pos).distance < 280) c.empTimer = duration;
    }
    for (final l in level.lasers) {
      if ((pos - closestOnSegment(pos, l.a, l.b)).distance < 220) {
        l.empTimer = duration;
      }
    }
    rings.add(NoiseRing(pos, 250, Palette.purple));
    burst(pos, Palette.purple, 30);
    ArcadeAudio.instance.play(Sfx.emp);
    say('EMP: nearby electronics down for ${duration.round()}s.', 2.5);
  }

  // ---- Outcome --------------------------------------------------------------

  void _fail(String reason) {
    if (status != GameStatus.playing) return;
    status = GameStatus.failed;
    failReason = reason;
    ArcadeAudio.instance.stopLoops();
    ArcadeAudio.instance.play(Sfx.fail);
  }

  void _win() {
    status = GameStatus.won;
    final missed = intelTotal - intelTaken;
    var score = 100;
    score -= alarmCount * 22;
    score -= missed * 10;
    if (time > info.parTime) {
      score -= math.min(30, ((time - info.parTime) / 6).ceil());
    }
    score = math.max(0, score);
    String rank;
    if (alarmCount == 0 && missed == 0 && time <= info.parTime) {
      rank = 'S';
    } else if (score >= 80) {
      rank = 'A';
    } else if (score >= 55) {
      rank = 'B';
    } else {
      rank = 'C';
    }
    const multiplier = {'S': 1.6, 'A': 1.3, 'B': 1.0, 'C': 0.75};
    final reward = (info.reward * multiplier[rank]!).round() +
        intelTaken * 120 +
        bonusCash;
    result = MissionResult(rank, reward, score);
    Progress.instance.complete(index, rank, time, reward);
    ArcadeAudio.instance.stopLoops();
    ArcadeAudio.instance.play(Sfx.fanfare);
  }
}
  // ============================================================================
// 7. PAINTERS
// ============================================================================

class FrameNotifier extends ChangeNotifier {
  void ping() => notifyListeners();
}

class WorldPainter extends CustomPainter {
  WorldPainter(this.world, Listenable repaint) : super(repaint: repaint);

  final GameWorld world;

  Paint _fill(Color c) => Paint()..color = c;

  Paint _stroke(Color c, [double w = 1.5]) => Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = w;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, _fill(Palette.bg));
    final zoom = (size.height / (9.5 * kTile)).clamp(0.6, 1.8);
    final view = Size(size.width / zoom, size.height / zoom);
    final mapW = world.level.width * kTile;
    final mapH = world.level.height * kTile;

    double axis(double p, double viewLen, double mapLen) {
      if (mapLen <= viewLen) return (mapLen - viewLen) / 2;
      // Padding lets the agent move clear of the HUD controls at map edges.
      return (p - viewLen / 2).clamp(-90.0, mapLen - viewLen + 90);
    }

    final cam = Offset(
      axis(world.pos.dx, view.width, mapW),
      axis(world.pos.dy, view.height, mapH),
    );
    final visible = cam & view;

    canvas.save();
    canvas.scale(zoom);
    canvas.translate(-cam.dx, -cam.dy);
    _paintTiles(canvas, visible);
    _paintExit(canvas);
    _paintDoors(canvas);
    _paintObjects(canvas);
    _paintCones(canvas);
    _paintLasers(canvas);
    _paintCameras(canvas);
    _paintLures(canvas);
    for (final g in world.level.guards) {
      _paintGuard(canvas, g);
    }
    _paintPlayer(canvas);
    _paintEffects(canvas);
    canvas.restore();

    _paintIndicators(canvas, size, cam, zoom);
    _paintScreenEffects(canvas, size);
  }

  void _paintTiles(Canvas canvas, Rect visible) {
    final level = world.level;
    final x0 = math.max(0, (visible.left / kTile).floor());
    final y0 = math.max(0, (visible.top / kTile).floor());
    final x1 = math.min(level.width - 1, (visible.right / kTile).ceil());
    final y1 = math.min(level.height - 1, (visible.bottom / kTile).ceil());
    final grid = _stroke(const Color(0xFF1B2A40), 1);

    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        final r = Rect.fromLTWH(x * kTile, y * kTile, kTile, kTile);
        final type = level.tiles[y][x];
        switch (type) {
          case TileType.wall:
            canvas.drawRect(r, _fill(const Color(0xFF26354B)));
            canvas.drawRect(r.deflate(4), _fill(const Color(0xFF1D293B)));
            if (world.tileAt(x, y + 1) != TileType.wall) {
              canvas.drawRect(
                Rect.fromLTWH(r.left, r.bottom - 6, kTile, 6),
                _fill(const Color(0xFF3E5677)),
              );
            }
          case TileType.floor:
          case TileType.crate:
          case TileType.rack:
            canvas.drawRect(
              r,
              _fill((x + y).isEven
                  ? const Color(0xFF121C2B)
                  : const Color(0xFF101927)),
            );
            canvas.drawRect(r, grid);
          case TileType.shadow:
            canvas.drawRect(r, _fill(const Color(0xFF05070C)));
            final hatch = _stroke(const Color(0xFF141C2E), 1);
            canvas.drawLine(r.bottomLeft, r.topRight, hatch);
            canvas.drawLine(r.centerLeft, r.topCenter, hatch);
            canvas.drawLine(r.bottomCenter, r.centerRight, hatch);
          case TileType.vent:
            canvas.drawRect(r, _fill(const Color(0xFF0B1018)));
            canvas.drawRect(r.deflate(5), _stroke(const Color(0xFF4A6A7A), 2));
            for (var i = 1; i < 5; i++) {
              final yy = r.top + 6 + i * 7.5;
              canvas.drawLine(
                Offset(r.left + 9, yy),
                Offset(r.right - 9, yy),
                _stroke(const Color(0xFF35505E), 2.5),
              );
            }
        }
        if (type == TileType.crate) {
          final box = r.deflate(3);
          canvas.drawRect(box.shift(const Offset(4, 4)), _fill(Colors.black54));
          canvas.drawRect(box, _fill(const Color(0xFF6B5130)));
          canvas.drawRect(box.deflate(3), _stroke(const Color(0xFF9B7A49), 2));
          canvas.drawLine(
            box.topLeft + const Offset(4, 4),
            box.bottomRight - const Offset(4, 4),
            _stroke(const Color(0xFF9B7A49), 3),
          );
        } else if (type == TileType.rack) {
          final box = r.deflate(5);
          canvas.drawRect(box, _fill(const Color(0xFF1A2233)));
          canvas.drawRect(box, _stroke(const Color(0xFF4B5F82)));
          for (var i = 0; i < 4; i++) {
            final blink = math.sin(world.time * 5 + x * 3 + y + i * 1.7) > 0;
            canvas.drawCircle(
              Offset(box.left + 7, box.top + 6 + i * 9),
              2,
              _fill(blink ? Palette.green : const Color(0xFF1D4D38)),
            );
            canvas.drawLine(
              Offset(box.left + 14, box.top + 6 + i * 9),
              Offset(box.right - 5, box.top + 6 + i * 9),
              _stroke(const Color(0xFF34466A), 3),
            );
          }
        }
      }
    }
  }

  void _paintExit(Canvas canvas) {
    final r = world.level.exit;
    final ready = world.hasRequiredIntel;
    final color = ready ? Palette.green : Palette.dim;
    final pulse = 0.5 + 0.5 * math.sin(world.time * 4);
    canvas.drawRect(
      r,
      _fill(color.withValues(alpha: 0.08 + (ready ? pulse * 0.12 : 0))),
    );
    canvas.drawRect(r.deflate(2), _stroke(color, 2));

    final c = r.center;
    if (world.index == kMissionCount - 1) {
      // Extraction chopper with spinning rotor.
      canvas.drawCircle(c, 56, _stroke(color.withValues(alpha: 0.5), 3));
      canvas.drawOval(
        Rect.fromCenter(center: c, width: 44, height: 64),
        _fill(const Color(0xFF34455C)),
      );
      canvas.drawRect(
        Rect.fromLTWH(c.dx - 5, c.dy + 22, 10, 36),
        _fill(const Color(0xFF34455C)),
      );
      canvas.drawOval(
        Rect.fromCenter(center: c - const Offset(0, 14), width: 26, height: 22),
        _fill(const Color(0xFF6BC8E8)),
      );
      final a = world.time * (ready ? 18 : 3);
      for (var i = 0; i < 2; i++) {
        final v = Offset.fromDirection(a + i * math.pi / 2, 62);
        canvas.drawLine(c - v, c + v, _stroke(Colors.white70, 4));
      }
    }
    _label(canvas, 'EXTRACT', Offset(c.dx, r.bottom - 12), color, 12);
  }

  void _paintDoors(Canvas canvas) {
    for (final d in world.level.doors) {
      final r = Rect.fromLTWH(d.cell.x * kTile, d.cell.y * kTile, kTile, kTile);
      // A door in a vertical wall has walls above and below it.
      final vertical = world.tileAt(d.cell.x, d.cell.y - 1) == TileType.wall &&
          world.tileAt(d.cell.x, d.cell.y + 1) == TileType.wall;
      final color = d.locked
          ? (d.pins >= 5 ? Palette.red : Palette.brass)
          : const Color(0xFF5A88B8);
      final half = (kTile / 2) * (1 - d.openAmount * 0.85);
      final leaves = vertical
          ? [
              Rect.fromLTWH(r.center.dx - 6, r.top, 12, half),
              Rect.fromLTWH(r.center.dx - 6, r.bottom - half, 12, half),
            ]
          : [
              Rect.fromLTWH(r.left, r.center.dy - 6, half, 12),
              Rect.fromLTWH(r.right - half, r.center.dy - 6, half, 12),
            ];
      for (final leaf in leaves) {
        canvas.drawRect(leaf, _fill(color.withValues(alpha: 0.85)));
        canvas.drawRect(leaf, _stroke(Colors.black54));
      }
      if (d.locked) {
        canvas.drawCircle(r.center, 9, _fill(const Color(0xFF111111)));
        canvas.drawCircle(r.center, 9, _stroke(color, 2));
        canvas.drawCircle(r.center - const Offset(0, 2), 2.5, _fill(color));
        canvas.drawRect(
          Rect.fromCenter(
            center: r.center + const Offset(0, 2.5),
            width: 2.5,
            height: 6,
          ),
          _fill(color),
        );
      }
    }
  }

  void _paintObjects(Canvas canvas) {
    final level = world.level;
    for (final t in level.terminals) {
      final c = centerOf(t.cell);
      final color = t.hacked ? Palette.green : Palette.cyan;
      final body = Rect.fromCenter(center: c, width: 38, height: 30);
      canvas.drawRect(body.inflate(4), _fill(const Color(0xFF222C3D)));
      canvas.drawRect(body, _fill(const Color(0xFF04141C)));
      canvas.drawRect(body, _stroke(color, 2));
      for (var i = 0; i < 4; i++) {
        final w = 10 + 18 * (0.5 + 0.5 * math.sin(world.time * 3 + i * 2));
        canvas.drawLine(
          Offset(body.left + 4, body.top + 5 + i * 6.5),
          Offset(body.left + 4 + w, body.top + 5 + i * 6.5),
          _stroke(color.withValues(alpha: 0.7), 2),
        );
      }
    }
    for (final s in level.safes) {
      final c = centerOf(s.cell);
      final body = Rect.fromCenter(center: c, width: 38, height: 38);
      canvas.drawRect(body, _fill(const Color(0xFF3B4352)));
      canvas.drawRect(body, _stroke(s.hasIntel ? Palette.red : Palette.brass, 2));
      if (s.opened) {
        canvas.drawRect(body.deflate(6), _fill(Colors.black));
      } else {
        canvas.drawCircle(c, 10, _fill(const Color(0xFF1D222C)));
        canvas.drawCircle(c, 10, _stroke(Palette.brass, 2));
        canvas.drawLine(
          c,
          c + Offset.fromDirection(world.time * 0.6, 9),
          _stroke(Colors.white70, 2),
        );
      }
    }
    for (final i in level.intel) {
      if (i.taken) continue;
      final c = centerOf(i.cell) + Offset(0, math.sin(world.time * 3) * 3);
      final color = i.required ? Palette.green : Palette.yellow;
      canvas.drawCircle(c, 18, _fill(color.withValues(alpha: 0.18)));
      final folder = Rect.fromCenter(center: c, width: 20, height: 16);
      canvas.drawRect(folder, _fill(color));
      canvas.drawRect(
        Rect.fromLTWH(folder.left, folder.top - 4, 9, 4),
        _fill(color),
      );
      canvas.drawLine(
        c - const Offset(6, 0),
        c + const Offset(6, 0),
        _stroke(Colors.black54, 2),
      );
    }
  }

  void _cone(
    Canvas canvas,
    Offset eye,
    double angle,
    double fov,
    double range,
    Color color,
    double awareness,
  ) {
    const rays = 34;
    Path build(double length) {
      final path = Path()..moveTo(eye.dx, eye.dy);
      for (var i = 0; i <= rays; i++) {
        final a = angle - fov / 2 + fov * i / rays;
        final p = eye + Offset.fromDirection(a, world.castRay(eye, a, length));
        path.lineTo(p.dx, p.dy);
      }
      return path..close();
    }

    final bounds = Rect.fromCircle(center: eye, radius: range);
    final cone = build(range);
    canvas.drawPath(
      cone,
      Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: 0.38),
            color.withValues(alpha: 0.07),
          ],
        ).createShader(bounds),
    );
    canvas.drawPath(cone, _stroke(color.withValues(alpha: 0.35), 1));
    if (awareness > 0.02) {
      // The inner wedge grows as detection builds.
      canvas.drawPath(
        build(range * awareness),
        _fill(Palette.red.withValues(alpha: 0.28)),
      );
    }
  }

  Color _guardColor(Guard g) {
    if (g.state == GuardState.chase) return Palette.red;
    if (g.state == GuardState.patrol && g.awareness < 0.25) {
      return world.alarm ? Palette.yellow : Palette.green;
    }
    return Palette.yellow;
  }

  void _paintCones(Canvas canvas) {
    final range = world.info.visionRange * (world.alarm ? 1.12 : 1.0);
    final fov = world.alarm ? 1.35 : 1.1;
    for (final g in world.level.guards) {
      if (g.isDown || (g.pos - world.pos).distance > 800) continue;
      _cone(canvas, g.pos, g.angle, fov, range, _guardColor(g), g.awareness);
    }
    for (final c in world.level.cameras) {
      if (!c.active || (c.pos - world.pos).distance > 800) continue;
      final color = c.awareness > 0.6
          ? Palette.red
          : (c.awareness > 0.05 ? Palette.yellow : Palette.cyan);
      _cone(canvas, c.pos, c.angle, c.fov, c.range, color, c.awareness);
    }
  }

  void _paintLasers(Canvas canvas) {
    for (final l in world.level.lasers) {
      for (final end in [l.a, l.b]) {
        canvas.drawCircle(end, 6, _fill(const Color(0xFF596273)));
        canvas.drawCircle(
          end,
          3,
          _fill(l.active ? Palette.red : Palette.green),
        );
      }
      if (l.active) {
        final flicker = 0.8 + 0.2 * math.sin(world.time * 40);
        canvas.drawLine(
          l.a,
          l.b,
          _stroke(Palette.red.withValues(alpha: 0.25 * flicker), 11),
        );
        canvas.drawLine(l.a, l.b, _stroke(Palette.red, 3));
        canvas.drawLine(l.a, l.b, _stroke(Colors.white, 0.8));
      } else if (!l.hacked) {
        // Faint dashed preview of an inactive beam.
        final total = (l.b - l.a).distance;
        final dir = (l.b - l.a) / total;
        for (var d = 0.0; d < total; d += 16) {
          canvas.drawLine(
            l.a + dir * d,
            l.a + dir * math.min(total, d + 6),
            _stroke(Palette.red.withValues(alpha: 0.3), 1.5),
          );
        }
      }
    }
  }

  void _paintCameras(Canvas canvas) {
    for (final c in world.level.cameras) {
      canvas.drawCircle(c.pos, 12, _fill(const Color(0xFF3A465A)));
      canvas.save();
      canvas.translate(c.pos.dx, c.pos.dy);
      canvas.rotate(c.angle);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(-8, -6, 22, 12),
          const Radius.circular(3),
        ),
        _fill(const Color(0xFFB8C4D6)),
      );
      canvas.drawCircle(
        const Offset(14, 0),
        4,
        _fill(c.active ? Palette.red : Colors.black),
      );
      canvas.restore();
      if (c.empTimer > 0) {
        _label(canvas, 'EMP ${c.empTimer.ceil()}',
            c.pos - const Offset(0, 22), Palette.purple, 11);
      }
    }
  }

  void _paintLures(Canvas canvas) {
    for (final l in world.thrown) {
      final arc = math.sin(math.min(1.0, l.t) * math.pi) * 22;
      final p = l.pos - Offset(0, arc);
      canvas.drawCircle(l.pos, 5, _fill(Colors.black45));
      canvas.drawCircle(p, 6, _fill(Palette.yellow));
      canvas.drawCircle(p, 9, _stroke(Palette.yellow.withValues(alpha: 0.5)));
    }
  }

  void _paintGuard(Canvas canvas, Guard g) {
    canvas.save();
    canvas.translate(g.pos.dx, g.pos.dy);
    canvas.drawCircle(const Offset(3, 4), 14, _fill(Colors.black45));
    canvas.rotate(g.angle);
    if (g.isDown) {
      final body = _fill(const Color(0xFF3B4456));
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: 38, height: 18),
        body,
      );
      canvas.drawCircle(const Offset(19, 4), 8, body);
      canvas.restore();
      _label(canvas, 'z z', g.pos - const Offset(0, 20), Palette.purple, 11);
      return;
    }
    final step = math.sin(g.walk) * 6;
    final boot = _fill(const Color(0xFF151922));
    canvas.drawCircle(Offset(step, -7), 5, boot);
    canvas.drawCircle(Offset(-step, 7), 5, boot);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: 20, height: 30),
      _fill(const Color(0xFF5B6B86)),
    );
    // Weapon and flashlight.
    canvas.drawRect(const Rect.fromLTWH(4, 5, 20, 5), boot);
    canvas.drawCircle(const Offset(23, 7.5), 3, _fill(Colors.white70));
    canvas.drawCircle(Offset.zero, 8.5, _fill(const Color(0xFF2C3548)));
    canvas.drawArc(
      Rect.fromCircle(center: Offset.zero, radius: 8.5),
      -1,
      2,
      false,
      _stroke(_guardColor(g), 3),
    );
    if (g.muzzle > 0) {
      canvas.drawCircle(const Offset(30, 7), 8, _fill(Palette.yellow));
      canvas.drawCircle(const Offset(30, 7), 4, _fill(Colors.white));
    }
    canvas.restore();

    if (g.awareness > 0.05 && g.state != GuardState.chase) {
      final bar = Rect.fromLTWH(g.pos.dx - 16, g.pos.dy - 27, 32, 5);
      canvas.drawRect(bar, _fill(Colors.black87));
      canvas.drawRect(
        Rect.fromLTWH(bar.left, bar.top, bar.width * g.awareness, bar.height),
        _fill(Color.lerp(Palette.yellow, Palette.red, g.awareness)!),
      );
    } else if (g.state == GuardState.chase) {
      _label(canvas, '!', g.pos - const Offset(0, 26), Palette.red, 22);
    } else if (g.state == GuardState.investigate ||
        g.state == GuardState.search) {
      _label(canvas, '?', g.pos - const Offset(0, 26), Palette.yellow, 18);
    }
  }

  void _paintPlayer(Canvas canvas) {
    final hidden = world.inCover && !world.seenByAnyone;
    canvas.save();
    canvas.translate(world.pos.dx, world.pos.dy);
    if (hidden) {
      canvas.drawCircle(
        Offset.zero,
        20,
        _stroke(Palette.cyan.withValues(alpha: 0.5), 1.5),
      );
    }
    canvas.drawCircle(const Offset(3, 4), 13, _fill(Colors.black45));
    canvas.rotate(world.facing);
    final a = hidden ? 0.6 : 1.0;
    final scale = world.sneaking ? 0.88 : 1.0;
    canvas.scale(scale);
    final step = math.sin(world.walk) * 6;
    final dark = _fill(const Color(0xFF0E141F).withValues(alpha: a));
    canvas.drawCircle(Offset(step, -6), 5, dark);
    canvas.drawCircle(Offset(-step, 6), 5, dark);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: 19, height: 28),
      _fill(const Color(0xFF1E5C78).withValues(alpha: a)),
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: 19, height: 28),
      _stroke(Palette.cyan.withValues(alpha: a)),
    );
    canvas.drawRect(
      const Rect.fromLTWH(-13, -7, 7, 14),
      _fill(const Color(0xFF2B3A52).withValues(alpha: a)),
    );
    canvas.drawCircle(Offset.zero, 8, dark);
    // Night-vision goggles.
    canvas.drawCircle(const Offset(6, -3), 2.4, _fill(Palette.green));
    canvas.drawCircle(const Offset(6, 3), 2.4, _fill(Palette.green));
    canvas.restore();
  }

  void _paintEffects(Canvas canvas) {
    if (Progress.instance.showNoise) {
      for (final r in world.rings) {
        final p = (r.age / 0.6).clamp(0.0, 1.0);
        canvas.drawCircle(
          r.pos,
          r.radius * p,
          _stroke(r.color.withValues(alpha: (1 - p) * 0.55), 2),
        );
      }
    }
    for (final p in world.particles) {
      canvas.drawCircle(
        p.pos,
        2.5,
        _fill(p.color.withValues(alpha: p.life.clamp(0.0, 1.0))),
      );
    }
    for (final t in world.texts) {
      _label(
        canvas,
        t.text,
        t.pos - Offset(0, 24 + t.age * 28),
        t.color.withValues(alpha: (1.1 - t.age).clamp(0.0, 1.0)),
        14,
      );
    }
  }

  void _paintIndicators(Canvas canvas, Size size, Offset cam, double zoom) {
    void arrow(Offset worldPos, Color color) {
      final s = (worldPos - cam) * zoom;
      if ((Offset.zero & size).contains(s)) return;
      final mid = Offset(size.width / 2, size.height / 2);
      final angle = (s - mid).direction;
      final edge = Offset(
        s.dx.clamp(28.0, size.width - 28),
        s.dy.clamp(64.0, size.height - 28),
      );
      canvas.save();
      canvas.translate(edge.dx, edge.dy);
      canvas.rotate(angle);
      final path = Path()
        ..moveTo(12, 0)
        ..lineTo(-8, -8)
        ..lineTo(-3, 0)
        ..lineTo(-8, 8)
        ..close();
      canvas.drawPath(path, _fill(color));
      canvas.restore();
    }

    arrow(world.objectivePos, Palette.green);
    for (final g in world.level.guards) {
      if (g.state == GuardState.chase) arrow(g.pos, Palette.red);
    }
  }

  void _paintScreenEffects(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    void vignette(Color color) {
      canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            radius: 0.95,
            colors: [color.withValues(alpha: 0), color],
            stops: const [0.55, 1],
          ).createShader(rect),
      );
    }

    vignette(Colors.black.withValues(alpha: 0.6));
    if (world.alarm) {
      final pulse = 0.5 + 0.5 * math.sin(world.time * 7);
      vignette(Palette.red.withValues(alpha: 0.2 + pulse * 0.35));
    }
    if (world.hurtFlash > 0) {
      canvas.drawRect(
        rect,
        _fill(Palette.red.withValues(alpha: world.hurtFlash)),
      );
    }
    if (world.empFlash > 0) {
      canvas.drawRect(
        rect,
        _fill(Palette.purple.withValues(alpha: world.empFlash * 0.6)),
      );
    }
  }

  void _label(Canvas canvas, String text, Offset at, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: size,
          fontWeight: FontWeight.w900,
          shadows: const [Shadow(color: Colors.black, blurRadius: 4)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
    tp.dispose();
  }

  @override
  bool shouldRepaint(WorldPainter oldDelegate) => oldDelegate.world != world;
}

class MinimapPainter extends CustomPainter {
  MinimapPainter(this.world, Listenable repaint) : super(repaint: repaint);

  final GameWorld world;

   @override
  void paint(Canvas canvas, Size size) {
    final level = world.level;
    final s = math.min(size.width / level.width, size.height / level.height);
    canvas.translate(
      (size.width - level.width * s) / 2,
      (size.height - level.height * s) / 2,
    );
    final paint = Paint();
    for (var y = 0; y < level.height; y++) {
      for (var x = 0; x < level.width; x++) {
        final t = level.tiles[y][x];
        if (t == TileType.wall) continue;
        paint.color = switch (t) {
          TileType.shadow => const Color(0xFF16213A),
          TileType.vent => const Color(0xFF3B6070),
          TileType.crate || TileType.rack => const Color(0xFF55658A),
          _ => const Color(0xFF2B4263),
        };
        canvas.drawRect(Rect.fromLTWH(x * s, y * s, s + 0.5, s + 0.5), paint);
      }
    }
    void dot(Offset p, Color c, double r) {
      paint.color = c;
      canvas.drawCircle(p / kTile * s, r, paint);
    }

    for (final d in level.doors) {
      if (d.locked) dot(centerOf(d.cell), Palette.brass, 2);
    }
    for (final t in level.terminals) {
      if (!t.hacked) dot(centerOf(t.cell), Palette.cyan, 2.5);
    }
    for (final g in level.guards) {
      if (!g.isDown) {
        dot(
          g.pos,
          g.state == GuardState.chase ? Palette.red : Palette.yellow,
          2.2,
        );
      }
    }
    if ((world.time * 3).floor().isEven) {
      dot(world.objectivePos, Palette.green, 3.5);
    }
    dot(world.pos, Colors.white, 3);
  }

  @override
  bool shouldRepaint(MinimapPainter oldDelegate) => oldDelegate.world != world;
}
  // ============================================================================
// 8. GAME SCREEN, HUD & CONTROLS
// ============================================================================

enum OverlayKind { briefing, none, paused, miniGame, result }

class GameScreen extends StatefulWidget {
  const GameScreen({super.key, required this.mission});
  final int mission;

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late GameWorld world;
  late final Ticker _ticker;
  final FrameNotifier _frame = FrameNotifier();
  final ValueNotifier<int> _hud = ValueNotifier(0);
  final FocusNode _focus = FocusNode();

  Duration _last = Duration.zero;
  double _hudClock = 0;
  Offset _stick = Offset.zero;
  OverlayKind _overlay = OverlayKind.briefing;
  MiniGameRequest? _request;

  @override
  void initState() {
    super.initState();
    world = GameWorld(widget.mission);
    WidgetsBinding.instance.addObserver(this);
    _ticker = createTicker(_tick)..start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _frame.dispose();
    _hud.dispose();
    _focus.dispose();
    ArcadeAudio.instance.stopLoops();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _overlay == OverlayKind.none) {
      _pause();
    } else if (state != AppLifecycleState.resumed) {
      ArcadeAudio.instance.stopLoops();
    }
  }

  void _tick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    if (_overlay != OverlayKind.none) return;

    final keys = _keyboardVector();
    world.input = keys == Offset.zero ? _stick : keys;
    world.update(dt);
    _frame.ping();

    _hudClock += dt;
    if (_hudClock > 0.08) {
      _hudClock = 0;
      _hud.value++;
    }
    if (world.status != GameStatus.playing) {
      setState(() => _overlay = OverlayKind.result);
    }
  }

  Offset _keyboardVector() {
    final k = HardwareKeyboard.instance.logicalKeysPressed;
    double axis(List<LogicalKeyboardKey> keys) =>
        keys.any(k.contains) ? 1 : 0;
    final x = axis([LogicalKeyboardKey.keyD, LogicalKeyboardKey.arrowRight]) -
        axis([LogicalKeyboardKey.keyA, LogicalKeyboardKey.arrowLeft]);
    final y = axis([LogicalKeyboardKey.keyS, LogicalKeyboardKey.arrowDown]) -
        axis([LogicalKeyboardKey.keyW, LogicalKeyboardKey.arrowUp]);
    return Offset(x, y);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (_overlay == OverlayKind.none) {
        _pause();
      } else if (_overlay == OverlayKind.paused) {
        _resume();
      }
      return KeyEventResult.handled;
    }
    if (_overlay != OverlayKind.none) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.keyE || key == LogicalKeyboardKey.space) {
      _action();
    } else if (key == LogicalKeyboardKey.keyC) {
      _toggleSneak();
    } else if (key == LogicalKeyboardKey.keyQ) {
      world.throwLure();
    } else if (key == LogicalKeyboardKey.keyF) {
      world.fireEmp();
    }
    return KeyEventResult.handled;
  }

  void _toggleSneak() {
    world.sneaking = !world.sneaking;
    ArcadeAudio.instance.play(Sfx.ui);
    _hud.value++;
  }

  void _action() {
    final request = world.interact();
    _hud.value++;
    if (request == null) return;
    ArcadeAudio.instance.play(Sfx.click);
    ArcadeAudio.instance.stopLoops();
    setState(() {
      _request = request;
      _overlay = OverlayKind.miniGame;
      _stick = Offset.zero;
    });
  }

  void _finishMiniGame(bool? success) {
    final request = _request;
    if (request == null) return;
    if (world.alarm) ArcadeAudio.instance.siren(true);
    if (success != null) world.resolveMiniGame(request, success);
    setState(() {
      _request = null;
      _overlay = OverlayKind.none;
    });
    _focus.requestFocus();
    _hud.value++;
  }

  void _pause() {
    ArcadeAudio.instance.stopLoops();
    setState(() {
      _overlay = OverlayKind.paused;
      _stick = Offset.zero;
    });
  }

  void _resume() {
    if (world.alarm) ArcadeAudio.instance.siren(true);
    setState(() => _overlay = OverlayKind.none);
    _focus.requestFocus();
  }

  void _restart() {
    ArcadeAudio.instance.stopLoops();
    setState(() {
      world = GameWorld(widget.mission);
      _stick = Offset.zero;
      _overlay = OverlayKind.briefing;
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_overlay == OverlayKind.none) {
          _pause();
        } else if (_overlay == OverlayKind.miniGame) {
          _finishMiniGame(null);
        }
      },
      child: Scaffold(
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Stack(
            children: [
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(painter: WorldPainter(world, _frame)),
                ),
              ),
              if (_overlay == OverlayKind.none) Positioned.fill(child: _hudUi()),
              if (_overlay == OverlayKind.briefing) _briefing(),
              if (_overlay == OverlayKind.paused) _pauseMenu(),
              if (_overlay == OverlayKind.miniGame) _miniGame(),
              if (_overlay == OverlayKind.result) _resultScreen(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _hudUi() {
    return SafeArea(
      minimum: const EdgeInsets.all(10),
      child: Stack(
        children: [
          Align(
            alignment: Alignment.topLeft,
            child: ValueListenableBuilder<int>(
              valueListenable: _hud,
              builder: (_, __, ___) => _statusPanel(),
            ),
          ),
          Align(
            alignment: Alignment.topCenter,
            child: ValueListenableBuilder<int>(
              valueListenable: _hud,
              builder: (_, __, ___) => _alertPanel(),
            ),
          ),
          Align(
            alignment: Alignment.topRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (Progress.instance.showMinimap)
                  IgnorePointer(
                    child: Container(
                      width: 140,
                      height: 90,
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        border: Border.all(color: Palette.line),
                      ),
                      child: CustomPaint(
                        painter: MinimapPainter(world, _frame),
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  onPressed: _pause,
                  icon: const Icon(Icons.pause),
                ),
              ],
            ),
          ),
          Align(
            alignment: Alignment.bottomLeft,
            child: VirtualJoystick(onChanged: (v) => _stick = v),
          ),
          Align(
            alignment: Alignment.bottomRight,
            child: ValueListenableBuilder<int>(
              valueListenable: _hud,
              builder: (_, __, ___) => _buttons(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPanel() {
    final health = (world.health / 100).clamp(0.0, 1.0);
    return IgnorePointer(
      child: Container(
        width: 230,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          border: const Border(
            left: BorderSide(color: Palette.cyan, width: 3),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'M${widget.mission + 1} • ${world.info.codename}',
              style: const TextStyle(
                color: Palette.cyan,
                fontWeight: FontWeight.w900,
                fontSize: 12,
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 3),
            Text(world.objective, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 5),
            LinearProgressIndicator(
              value: health,
              minHeight: 6,
              color: health > 0.4 ? Palette.green : Palette.red,
              backgroundColor: Colors.white12,
            ),
            const SizedBox(height: 4),
            Text(
              'INTEL ${world.intelTaken}/${world.intelTotal}   '
              'TIME ${_clock(world.time)}   ALARMS ${world.alarmCount}',
              style: const TextStyle(color: Palette.dim, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  Widget _alertPanel() {
    final hidden = world.inCover && !world.seenByAnyone;
    return IgnorePointer(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (world.alarm) ...[
              Text(
                'LOCKDOWN IN ${world.lockdown.ceil()}',
                style: titleStyle(Palette.red, 20),
              ),
              const SizedBox(height: 4),
              SizedBox(
                width: 200,
                child: LinearProgressIndicator(
                  value: world.evade.clamp(0.0, 1.0),
                  minHeight: 7,
                  color: Palette.green,
                  backgroundColor: Palette.red.withValues(alpha: 0.4),
                ),
              ),
              const Text(
                'EVASION PROGRESS',
                style: TextStyle(fontSize: 9, letterSpacing: 2),
              ),
            ],
            if (hidden)
              Text('◆ HIDDEN ◆', style: titleStyle(Palette.cyan, 12)),
            if (world.messageTime > 0)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                color: Colors.black.withValues(alpha: 0.65),
                child: Text(
                  world.message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buttons() {
    final action = world.currentAction();
    final icon = switch (action.kind) {
      ActionKind.none => Icons.pan_tool_alt_outlined,
      ActionKind.pickDoor => Icons.vpn_key,
      ActionKind.pickSafe => Icons.lock_open,
      ActionKind.hack => Icons.terminal,
      ActionKind.takedown => Icons.sports_martial_arts,
      ActionKind.intel => Icons.folder_special,
    };
    return SizedBox(
      width: 210,
      height: 180,
      child: Stack(
        children: [
          Positioned(
            right: 0,
            bottom: 0,
            child: RoundButton(
              size: 92,
              icon: icon,
              label: action.label,
              color: action.kind == ActionKind.none
                  ? Palette.dim
                  : Palette.green,
              filled: action.kind != ActionKind.none,
              onDown: _action,
            ),
          ),
          Positioned(
            right: 108,
            bottom: 0,
            child: RoundButton(
              size: 70,
              icon: world.sneaking ? Icons.volume_off : Icons.directions_run,
              label: world.sneaking ? 'SNEAKING' : 'SNEAK',
              color: Palette.cyan,
              filled: world.sneaking,
              onDown: _toggleSneak,
            ),
          ),
          Positioned(
            right: 88,
            bottom: 82,
            child: RoundButton(
              size: 64,
              icon: Icons.notifications_active,
              label: 'LURE ${world.lures}',
              color: world.lures > 0 ? Palette.yellow : Palette.dim,
              onDown: () {
                world.throwLure();
                _hud.value++;
              },
            ),
          ),
          Positioned(
            right: 8,
            bottom: 104,
            child: RoundButton(
              size: 64,
              icon: Icons.flash_on,
              label: 'EMP ${world.emps}',
              color: world.emps > 0 ? Palette.purple : Palette.dim,
              onDown: () {
                world.fireEmp();
                _hud.value++;
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _briefing() {
    final info = world.info;
    return TacPanel(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('MISSION ${widget.mission + 1}: ${info.name.toUpperCase()}',
              style: titleStyle(Palette.cyan, 19)),
          const SizedBox(height: 8),
          Text(info.briefing, textAlign: TextAlign.center),
          const SizedBox(height: 10),
          for (final tip in info.tips)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '▸ $tip',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Palette.dim, fontSize: 12),
              ),
            ),
          const SizedBox(height: 8),
          Text('PAR TIME ${_clock(info.parTime)}   BASE PAY \$${info.reward}',
              style: const TextStyle(color: Palette.yellow, fontSize: 12)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            children: [
              TacButton(
                label: 'ABORT',
                color: Palette.dim,
                onTap: () => Navigator.of(context).pop(),
              ),
              TacButton(
                label: 'DEPLOY',
                icon: Icons.play_arrow,
                color: Palette.green,
                onTap: _resume,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pauseMenu() {
    return TacPanel(
      maxWidth: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('PAUSED', style: titleStyle(Palette.cyan)),
          const SizedBox(height: 12),
          TacButton(label: 'RESUME', width: 220, onTap: _resume),
          const SizedBox(height: 8),
          TacButton(
            label: 'RESTART MISSION',
            width: 220,
            color: Palette.yellow,
            onTap: _restart,
          ),
          const SizedBox(height: 8),
          TacButton(
            label: 'QUIT TO MENU',
            width: 220,
            color: Palette.red,
            onTap: () => Navigator.of(context).pop(),
          ),
          const SizedBox(height: 10),
          const Text(
            'Keyboard: WASD move • E action • C sneak • Q lure • F EMP',
            textAlign: TextAlign.center,
            style: TextStyle(color: Palette.dim, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _miniGame() {
    final request = _request!;
    return switch (request.hack) {
      null => LockpickGame(pins: request.pins, onDone: _finishMiniGame),
      HackType.circuit =>
        CircuitGame(difficulty: widget.mission, onDone: _finishMiniGame),
      HackType.frequency =>
        FrequencyGame(difficulty: widget.mission, onDone: _finishMiniGame),
    };
  }

  Widget _resultScreen() {
    final won = world.status == GameStatus.won;
    final result = world.result;
    final color = won ? Palette.green : Palette.red;
    return TacPanel(
      color: color,
      maxWidth: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(won ? 'MISSION COMPLETE' : 'MISSION FAILED',
              style: titleStyle(color)),
          const SizedBox(height: 8),
          if (won && result != null) ...[
            Text('GHOST RANK', style: titleStyle(Palette.dim, 11)),
            Text(result.rank, style: titleStyle(rankColor(result.rank), 56)),
            Text(
              'Time ${_clock(world.time)} (par ${_clock(world.info.parTime)})\n'
              'Alarms ${world.alarmCount}   Takedowns ${world.takedowns}\n'
              'Intel ${world.intelTaken}/${world.intelTotal}   '
              'Score ${result.score}',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text('+\$${result.reward}', style: titleStyle(Palette.yellow, 24)),
          ] else
            Text(world.failReason, textAlign: TextAlign.center),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              TacButton(
                label: 'MENU',
                color: Palette.dim,
                onTap: () => Navigator.of(context).pop(),
              ),
              TacButton(
                label: 'RETRY',
                color: Palette.yellow,
                onTap: _restart,
              ),
              if (won && widget.mission < kMissionCount - 1)
                TacButton(
                  label: 'NEXT MISSION',
                  color: Palette.green,
                  onTap: () => Navigator.of(context).pushReplacement(
                    MaterialPageRoute<void>(
                      builder: (_) => GameScreen(mission: widget.mission + 1),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

String _clock(double seconds) {
  final s = seconds.floor();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

Color rankColor(String rank) => switch (rank) {
      'S' => Palette.yellow,
      'A' => Palette.green,
      'B' => Palette.cyan,
      _ => Palette.dim,
    };

/// Analog stick. Uses raw pointer events so buttons work simultaneously.
class VirtualJoystick extends StatefulWidget {
  const VirtualJoystick({super.key, required this.onChanged});
  final ValueChanged<Offset> onChanged;

  @override
  State<VirtualJoystick> createState() => _VirtualJoystickState();
}

class _VirtualJoystickState extends State<VirtualJoystick> {
  static const double _size = 150;
  static const double _reach = 52;
  int? _pointer;
  Offset _knob = Offset.zero;

  void _update(Offset local) {
    var v = local - const Offset(_size / 2, _size / 2);
    if (v.distance > _reach) v = v / v.distance * _reach;
    setState(() => _knob = v);
    final n = v / _reach;
    widget.onChanged(n.distance < 0.12 ? Offset.zero : n);
  }

  void _release(PointerEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    setState(() => _knob = Offset.zero);
    widget.onChanged(Offset.zero);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (_pointer != null) return;
        _pointer = e.pointer;
        _update(e.localPosition);
      },
      onPointerMove: (e) {
        if (e.pointer == _pointer) _update(e.localPosition);
      },
      onPointerUp: _release,
      onPointerCancel: _release,
      child: SizedBox(
        width: _size,
        height: _size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 130,
              height: 130,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.black.withValues(alpha: 0.4),
                border: Border.all(
                  color: Palette.cyan.withValues(alpha: 0.5),
                  width: 2,
                ),
              ),
            ),
            Transform.translate(
              offset: _knob,
              child: Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Palette.cyan.withValues(alpha: 0.45),
                  border: Border.all(color: Palette.cyan, width: 2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class RoundButton extends StatelessWidget {
  const RoundButton({
    super.key,
    required this.size,
    required this.icon,
    required this.label,
    required this.color,
    required this.onDown,
    this.filled = false,
  });

  final double size;
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onDown;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) {
        Progress.instance.buzz();
        onDown();
      },
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: filled
              ? color.withValues(alpha: 0.35)
              : Colors.black.withValues(alpha: 0.55),
          border: Border.all(color: color, width: 2),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: size * 0.32),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              style: TextStyle(
                color: color,
                fontSize: 9.5,
                height: 1.1,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
  // ============================================================================
// 9. MINI-GAMES
//    onDone(true) = success, onDone(false) = failure, onDone(null) = cancel.
// ============================================================================

/// Shared frame for all mini-games.
class MiniGameFrame extends StatelessWidget {
  const MiniGameFrame({
    super.key,
    required this.title,
    required this.hint,
    required this.meter,
    required this.meterLabel,
    required this.child,
    required this.onCancel,
    this.color = Palette.cyan,
  });

  final String title;
  final String hint;
  final double meter;
  final String meterLabel;
  final Widget child;
  final VoidCallback onCancel;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final value = meter.clamp(0.0, 1.0);
    return TacPanel(
      color: color,
      maxWidth: 560,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: titleStyle(color, 16))),
              TacButton(
                label: 'CANCEL',
                compact: true,
                color: Palette.dim,
                onTap: onCancel,
              ),
            ],
          ),
          Text(hint,
              style: const TextStyle(color: Palette.dim, fontSize: 11)),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: value,
            minHeight: 7,
            color: value > 0.3 ? color : Palette.red,
            backgroundColor: Colors.white10,
          ),
          Text(meterLabel,
              style: const TextStyle(fontSize: 9, letterSpacing: 2)),
          const SizedBox(height: 6),
          child,
        ],
      ),
    );
  }
}

class LockpickGame extends StatefulWidget {
  const LockpickGame({super.key, required this.pins, required this.onDone});
  final int pins;
  final ValueChanged<bool?> onDone;

  @override
  State<LockpickGame> createState() => _LockpickGameState();
}

class _LockpickGameState extends State<LockpickGame>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final math.Random _rng = math.Random();
  late final List<double> _sweet;
  late final List<double> _speed;
  late final double _window;
  Duration _last = Duration.zero;
  double _phase = 0;
  double _tension = 1;
  double _flash = 0;
  int _current = 0;
  bool _done = false;

  double get _height => 0.5 - 0.5 * math.cos(_phase);

  @override
  void initState() {
    super.initState();
    final level = Progress.instance.level(Upgrade.lockpick);
    _sweet = List.generate(
      widget.pins,
      (_) => 0.52 + _rng.nextDouble() * 0.32,
    );
    _speed = List.generate(
      widget.pins,
      (i) => (3.0 + i * 0.35 + _rng.nextDouble() * 0.6) * (1 - level * 0.13),
    );
    _window = 0.085 + level * 0.022 - (widget.pins - 4) * 0.012;
    _ticker = createTicker(_tick)..start();
  }

  void _tick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    if (_done) return;
    setState(() {
      _phase += dt * _speed[math.min(_current, widget.pins - 1)];
      _tension -= dt / 28;
      _flash = math.max(0.0, _flash - dt);
    });
    if (_tension <= 0) _end(false);
  }

  void _tap() {
    if (_done) return;
    if ((_height - _sweet[_current]).abs() <= _window) {
      ArcadeAudio.instance.play(Sfx.click);
      Progress.instance.buzz();
      setState(() {
        _current++;
        _phase = 0;
      });
      if (_current >= widget.pins) _end(true);
    } else {
      ArcadeAudio.instance.play(Sfx.snap, 0.7);
      Progress.instance.buzz(true);
      setState(() {
        _tension -= 0.2;
        _flash = 0.25;
      });
      if (_tension <= 0) _end(false);
    }
  }

  void _end(bool success) {
    if (_done) return;
    _done = true;
    _ticker.stop();
    widget.onDone(success);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MiniGameFrame(
      title: '${widget.pins}-PIN TUMBLER',
      hint: 'Tap when the glowing pin head is inside the green sweet spot.',
      meter: _tension,
      meterLabel: 'TENSION',
      color: Palette.brass,
      onCancel: () {
        _done = true;
        widget.onDone(null);
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => _tap(),
        child: Column(
          children: [
            SizedBox(
              height: 140,
              width: double.infinity,
              child: CustomPaint(
                painter: _LockPainter(
                  _sweet,
                  _window,
                  _current,
                  _height,
                  _flash,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Palette.brass.withValues(alpha: 0.2),
                border: Border.all(color: Palette.brass),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text('SET PIN', style: titleStyle(Palette.brass, 16)),
            ),
          ],
        ),
      ),
    );
  }
}

class _LockPainter extends CustomPainter {
  _LockPainter(this.sweet, this.window, this.current, this.height, this.flash);

  final List<double> sweet;
  final double window;
  final int current;
  final double height;
  final double flash;

  @override
  void paint(Canvas canvas, Size size) {
    final n = sweet.length;
    final slot = size.width / n;
    final travel = size.height - 30;
    final base = size.height - 8;
    final paint = Paint();

    for (var i = 0; i < n; i++) {
      final cx = slot * (i + 0.5);
      final chamber = Rect.fromLTRB(cx - 20, 4, cx + 20, base);
      paint
        ..style = PaintingStyle.fill
        ..color = const Color(0xFF0A0F18);
      canvas.drawRect(chamber, paint);
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = i == current
            ? (flash > 0 ? Palette.red : Palette.brass)
            : Palette.line;
      canvas.drawRect(chamber, paint);

      final sweetY = base - 10 - sweet[i] * travel;
      paint
        ..style = PaintingStyle.fill
        ..color = Palette.green.withValues(alpha: i == current ? 0.4 : 0.15);
      canvas.drawRect(
        Rect.fromLTRB(
          cx - 19,
          sweetY - window * travel,
          cx + 19,
          sweetY + window * travel,
        ),
        paint,
      );

      final h = i < current ? sweet[i] : (i == current ? height : 0.0);
      final top = base - 10 - h * travel;
      // Spring.
      paint
        ..style = PaintingStyle.stroke
        ..color = Palette.dim;
      final spring = Path()..moveTo(cx, base);
      const coils = 8;
      for (var k = 1; k <= coils; k++) {
        final y = base - (base - top - 8) * k / coils;
        spring.lineTo(cx + (k.isEven ? -8 : 8), y);
      }
      canvas.drawPath(spring, paint);
      // Brass pin head.
      paint
        ..style = PaintingStyle.fill
        ..color = i < current ? Palette.green : Palette.brass;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(cx, top), width: 28, height: 16),
          const Radius.circular(5),
        ),
        paint,
      );
      if (i == current) {
        paint.color = Colors.white.withValues(alpha: 0.8);
        canvas.drawCircle(Offset(cx, top), 3, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_LockPainter oldDelegate) => true;
}

/// Rotate conduit nodes until power flows from left to right.
class CircuitGame extends StatefulWidget {
  const CircuitGame({
    super.key,
    required this.difficulty,
    required this.onDone,
  });
  final int difficulty;
  final ValueChanged<bool?> onDone;

  @override
  State<CircuitGame> createState() => _CircuitGameState();
}

class _CircuitGameState extends State<CircuitGame>
    with SingleTickerProviderStateMixin {
  // Connection bitmask: north, east, south, west.
  static const int north = 1;
  static const int east = 2;
  static const int south = 4;
  static const int west = 8;

  late final Ticker _ticker;
  final math.Random _rng = math.Random();
  late final int _cols;
  late final int _rows;
  late final int _startRow;
  late final int _endRow;
  late final List<int> _cells;
  late final double _limit;
  double _remaining = 0;
  Duration _last = Duration.zero;
  Set<int> _powered = {};
  bool _done = false;

  static int rotate(int mask) => ((mask << 1) | (mask >> 3)) & 15;

  @override
  void initState() {
    super.initState();
    _cols = widget.difficulty >= 3 ? 5 : 4;
    _rows = widget.difficulty >= 2 ? 4 : 3;
    _limit = 30.0 +
        widget.difficulty * 4 +
        Progress.instance.level(Upgrade.decrypter) * 8;
    _remaining = _limit;
    _generate();
    _ticker = createTicker(_tick)..start();
  }

  void _generate() {
    _startRow = _rng.nextInt(_rows);
    _endRow = _rng.nextInt(_rows);
    _cells = List.filled(_cols * _rows, 0);
    var row = _startRow;
    var entry = west;
    for (var x = 0; x < _cols; x++) {
      final target = x == _cols - 1 ? _endRow : _rng.nextInt(_rows);
      while (row != target) {
        final down = target > row;
        _cells[row * _cols + x] = entry | (down ? south : north);
        entry = down ? north : south;
        row += down ? 1 : -1;
      }
      _cells[row * _cols + x] = entry | east;
      entry = west;
    }
    const shapes = [north | south, north | east, north | east | south];
    for (var i = 0; i < _cells.length; i++) {
      if (_cells[i] == 0) _cells[i] = shapes[_rng.nextInt(shapes.length)];
    }
    // Scramble, and make sure the puzzle does not start solved.
    do {
      for (var i = 0; i < _cells.length; i++) {
        final turns = _rng.nextInt(4);
        for (var t = 0; t < turns; t++) {
          _cells[i] = rotate(_cells[i]);
        }
      }
      _powered = _flood();
    } while (_solved);
  }

  Set<int> _flood() {
    final start = _startRow * _cols;
    if (_cells[start] & west == 0) return {};
    final seen = <int>{start};
    final stack = <int>[start];
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      final x = i % _cols;
      final y = i ~/ _cols;
      void visit(int nx, int ny, int out, int back) {
        if (nx < 0 || ny < 0 || nx >= _cols || ny >= _rows) return;
        final n = ny * _cols + nx;
        if (_cells[i] & out != 0 && _cells[n] & back != 0 && seen.add(n)) {
          stack.add(n);
        }
      }

      visit(x, y - 1, north, south);
      visit(x + 1, y, east, west);
      visit(x, y + 1, south, north);
      visit(x - 1, y, west, east);
    }
    return seen;
  }

  bool get _solved {
    final end = _endRow * _cols + _cols - 1;
    return _powered.contains(end) && _cells[end] & east != 0;
  }

  void _tick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    if (_done) return;
    setState(() => _remaining -= dt);
    if (_remaining <= 0) _end(false);
  }

  void _tap(int i) {
    if (_done) return;
    ArcadeAudio.instance.play(Sfx.click, 0.6);
    setState(() {
      _cells[i] = rotate(_cells[i]);
      _powered = _flood();
    });
    if (_solved) _end(true);
  }

  void _end(bool success) {
    if (_done) return;
    _done = true;
    _ticker.stop();
    widget.onDone(success);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cell = math.min(
      56.0,
      (MediaQuery.sizeOf(context).height - 150) / _rows,
    ).clamp(36.0, 56.0);

    Widget port(int row, bool live, IconData icon) => SizedBox(
          width: 32,
          height: cell * _rows,
          child: Stack(
            children: [
              Positioned(
                top: row * cell + cell / 2 - 14,
                left: 2,
                child: Icon(
                  icon,
                  size: 28,
                  color: live ? Palette.green : Palette.yellow,
                ),
              ),
            ],
          ),
        );

    return MiniGameFrame(
      title: 'CIRCUIT BYPASS',
      hint: 'Tap nodes to rotate. Route power from the bolt to the lock.',
      meter: _remaining / _limit,
      meterLabel: 'TRACE TIMER',
      onCancel: () {
        _done = true;
        widget.onDone(null);
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          port(_startRow, true, Icons.bolt),
          SizedBox(
            width: cell * _cols,
            height: cell * _rows,
            child: Column(
              children: [
                for (var y = 0; y < _rows; y++)
                  Row(
                    children: [
                      for (var x = 0; x < _cols; x++)
                        GestureDetector(
                          onTapDown: (_) => _tap(y * _cols + x),
                          child: SizedBox(
                            width: cell,
                            height: cell,
                            child: CustomPaint(
                              painter: _NodePainter(
                                _cells[y * _cols + x],
                                _powered.contains(y * _cols + x),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          port(_endRow, _solved, Icons.lock_open),
        ],
      ),
    );
  }
}

class _NodePainter extends CustomPainter {
  _NodePainter(this.mask, this.powered);
  final int mask;
  final bool powered;

  @override
  void paint(Canvas canvas, Size size) {
    final r = (Offset.zero & size).deflate(2);
    canvas.drawRect(r, Paint()..color = const Color(0xFF08121E));
    canvas.drawRect(
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Palette.line,
    );
    final c = size.center(Offset.zero);
    final color = powered ? Palette.green : const Color(0xFF3D6C91);
    final line = Paint()
      ..color = color
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    if (mask & 1 != 0) canvas.drawLine(c, Offset(c.dx, 2), line);
    if (mask & 2 != 0) canvas.drawLine(c, Offset(size.width - 2, c.dy), line);
    if (mask & 4 != 0) canvas.drawLine(c, Offset(c.dx, size.height - 2), line);
    if (mask & 8 != 0) canvas.drawLine(c, Offset(2, c.dy), line);
    canvas.drawCircle(c, 7, Paint()..color = color);
    canvas.drawCircle(c, 3, Paint()..color = Colors.white70);
  }

  @override
  bool shouldRepaint(_NodePainter oldDelegate) =>
      oldDelegate.mask != mask || oldDelegate.powered != powered;
}

/// Match a moving waveform using frequency and amplitude sliders.
class FrequencyGame extends StatefulWidget {
  const FrequencyGame({
    super.key,
    required this.difficulty,
    required this.onDone,
  });
  final int difficulty;
  final ValueChanged<bool?> onDone;

  @override
  State<FrequencyGame> createState() => _FrequencyGameState();
}

class _FrequencyGameState extends State<FrequencyGame>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final math.Random _rng = math.Random();
  late final double _baseFreq;
  late final double _baseAmp;
  late final double _limit;
  double _remaining = 0;
  double _time = 0;
  double _lock = 0;
  double _freq = 2;
  double _amp = 0.4;
  Duration _last = Duration.zero;
  bool _done = false;

  double get _targetFreq =>
      _baseFreq + math.sin(_time * 0.7) * (0.08 + widget.difficulty * 0.025);

  bool get _matched {
    final level = Progress.instance.level(Upgrade.decrypter);
    return (_freq - _targetFreq).abs() < 0.3 + level * 0.08 &&
        (_amp - _baseAmp).abs() < 0.08 + level * 0.025;
  }

  @override
  void initState() {
    super.initState();
    _baseFreq = 3.5 + _rng.nextDouble() * 3.5;
    _baseAmp = 0.6 + _rng.nextDouble() * 0.35;
    _limit = 22.0 + Progress.instance.level(Upgrade.decrypter) * 5;
    _remaining = _limit;
    _ticker = createTicker(_tick)..start();
  }

  void _tick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    if (_done) return;
    setState(() {
      _time += dt;
      _remaining -= dt;
      _lock = (_lock + (_matched ? dt / 1.4 : -dt)).clamp(0.0, 1.0);
    });
    if (_lock >= 1) {
      _end(true);
    } else if (_remaining <= 0) {
      _end(false);
    }
  }

  void _end(bool success) {
    if (_done) return;
    _done = true;
    _ticker.stop();
    widget.onDone(success);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) {
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(label, style: titleStyle(Palette.cyan, 11)),
          ),
          Expanded(
            child: Slider(
              value: value,
              min: min,
              max: max,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MiniGameFrame(
      title: 'FREQUENCY INTERCEPT',
      hint: 'Overlay your cyan wave on the red signal and hold it there.',
      meter: _remaining / _limit,
      meterLabel: 'TRACE TIMER',
      color: _matched ? Palette.green : Palette.cyan,
      onCancel: () {
        _done = true;
        widget.onDone(null);
      },
      child: Column(
        children: [
          Container(
            height: 90,
            width: double.infinity,
            color: const Color(0xFF040B12),
            child: CustomPaint(
              painter: _WavePainter(
                _targetFreq,
                _baseAmp,
                _freq,
                _amp,
                _time,
              ),
            ),
          ),
          _slider('FREQ', _freq, 1, 8, (v) => setState(() => _freq = v)),
          _slider('AMP', _amp, 0.2, 1, (v) => setState(() => _amp = v)),
          LinearProgressIndicator(
            value: _lock,
            minHeight: 8,
            color: Palette.green,
            backgroundColor: Colors.white10,
          ),
          const Text('SIGNAL LOCK',
              style: TextStyle(fontSize: 9, letterSpacing: 2)),
        ],
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.tf, this.ta, this.f, this.a, this.time);
  final double tf;
  final double ta;
  final double f;
  final double a;
  final double time;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = Palette.line.withValues(alpha: 0.5);
    for (var x = 0.0; x < size.width; x += 30) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = 0.0; y < size.height; y += 22) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    void wave(double freq, double amp, Color color, double width) {
      final path = Path();
      for (var x = 0.0; x <= size.width; x += 3) {
        final phase = x / size.width * freq * math.pi * 2 - time * 9;
        final y = size.height / 2 + math.sin(phase) * amp * size.height * 0.44;
        if (x == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = color,
      );
    }

    wave(tf, ta, Palette.red.withValues(alpha: 0.75), 5);
    wave(f, a, Palette.cyan, 2.2);
  }
  }

  @override
  Widget build(BuildContext context) {
    return MiniGameFrame(
      title: 'FREQUENCY INTERCEPT',
      hint: 'Overlay your cyan wave on the red signal and hold it there.',
      meter: _remaining / _limit,
      meterLabel: 'TRACE TIMER',
      color: _matched ? Palette.green : Palette.cyan,
      onCancel: () {
        _done = true;
        widget.onDone(null);
      },
      child: Column(
        children: [
          Container(
            height: 90,
            width: double.infinity,
            color: const Color(0xFF040B12),
            child: CustomPaint(
              painter: _WavePainter(
                _targetFreq,
                _baseAmp,
                _freq,
                _amp,
                _time,
              ),
            ),
          ),
          _slider('FREQ', _freq, 1, 8, (v) => setState(() => _freq = v)),
          _slider('AMP', _amp, 0.2, 1, (v) => setState(() => _amp = v)),
          LinearProgressIndicator(
            value: _lock,
            minHeight: 8,
            color: Palette.green,
            backgroundColor: Colors.white10,
          ),
          const Text('SIGNAL LOCK',
              style: TextStyle(fontSize: 9, letterSpacing: 2)),
        ],
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.tf, this.ta, this.f, this.a, this.time);
  final double tf;
  final double ta;
  final double f;
  final double a;
  final double time;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = Palette.line.withValues(alpha: 0.5);
    for (var x = 0.0; x < size.width; x += 30) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = 0.0; y < size.height; y += 22) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    void wave(double freq, double amp, Color color, double width) {
      final path = Path();
      for (var x = 0.0; x <= size.width; x += 3) {
        final phase = x / size.width * freq * math.pi * 2 - time * 9;
        final y = size.height / 2 + math.sin(phase) * amp * size.height * 0.44;
        if (x == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = color,
     );
    }

    wave(tf, ta, Palette.red.withValues(alpha: 0.75), 5);
    wave(f, a, Palette.cyan, 2.2);
  }

  @override
  bool shouldRepaint(_WavePainter oldDelegate) => true;
}
  // ============================================================================
// 10. MENUS
// ============================================================================

/// Animated blueprint grid with radar and searchlight beams.
class BlueprintBackground extends StatefulWidget {
  const BlueprintBackground({super.key, required this.child});
  final Widget child;

  @override
  State<BlueprintBackground> createState() => _BlueprintBackgroundState();
}

class _BlueprintBackgroundState extends State<BlueprintBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(painter: _BlueprintPainter(_controller)),
          ),
        ),
        Positioned.fill(
          child: SafeArea(
            minimum: const EdgeInsets.all(14),
            child: widget.child,
          ),
        ),
      ],
    );
  }
}

class _BlueprintPainter extends CustomPainter {
  _BlueprintPainter(this.animation) : super(repaint: animation);
  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    final t = animation.value;
    canvas.drawRect(Offset.zero & size, Paint()..color = Palette.bg);
    final minor = Paint()..color = const Color(0xFF0E1A2B);
    final major = Paint()..color = const Color(0xFF17304D);
    for (var x = 0.0, i = 0; x < size.width; x += 28, i++) {
      canvas.drawLine(
          Offset(x, 0), Offset(x, size.height), i % 5 == 0 ? major : minor);
    }
    for (var y = 0.0, i = 0; y < size.height; y += 28, i++) {
      canvas.drawLine(
          Offset(0, y), Offset(size.width, y), i % 5 == 0 ? major : minor);
    }

    // Floor plan outlines.
    final plan = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Palette.cyan.withValues(alpha: 0.12);
    for (final r in const [
      Rect.fromLTWH(0.05, 0.1, 0.22, 0.34),
      Rect.fromLTWH(0.27, 0.1, 0.16, 0.2),
      Rect.fromLTWH(0.62, 0.56, 0.3, 0.32),
      Rect.fromLTWH(0.72, 0.12, 0.2, 0.3),
      Rect.fromLTWH(0.1, 0.6, 0.26, 0.28),
    ]) {
      canvas.drawRect(
        Rect.fromLTWH(
          r.left * size.width,
          r.top * size.height,
          r.width * size.width,
          r.height * size.height,
        ),
        plan,
      );
    }

    // Rotating radar.
    final center = Offset(size.width * 0.8, size.height * 0.5);
    final radius = size.height * 0.45;
    for (var i = 1; i <= 3; i++) {
      canvas.drawCircle(center, radius * i / 3, plan);
    }
    final sweep = t * math.pi * 4;
    for (var i = 0; i < 16; i++) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        sweep - i * 0.05,
        0.05,
        true,
        Paint()..color = Palette.green.withValues(alpha: 0.12 * (1 - i / 16)),
      );
    }

    // Searchlights from the bottom edge.
    void beam(double originX, double phase) {
      final origin = Offset(size.width * originX, size.height + 20);
      final angle =
          -math.pi / 2 + math.sin(t * math.pi * 2 + phase) * 0.7;
      final length = size.height * 1.4;
      final a = origin + Offset.fromDirection(angle - 0.09, length);
      final b = origin + Offset.fromDirection(angle + 0.09, length);
      canvas.drawPath(
        Path()
          ..moveTo(origin.dx, origin.dy)
          ..lineTo(a.dx, a.dy)
          ..lineTo(b.dx, b.dy)
          ..close(),
        Paint()..color = Palette.cyan.withValues(alpha: 0.055),
      );
    }

    beam(0.2, 0);
    beam(0.55, 2.4);
  }

  @override
  bool shouldRepaint(_BlueprintPainter oldDelegate) => false;
}

class MainMenuScreen extends StatelessWidget {
  const MainMenuScreen({super.key});

  void _open(BuildContext context, Widget screen) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => screen),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: BlueprintBackground(
        child: Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  child: Text('SHADOWLOCK: TACTICAL OPS',
                      style: titleStyle(Palette.cyan, 38)),
                ),
                const SizedBox(height: 4),
                const Text(
                  'INFILTRATE  •  BYPASS  •  VANISH',
                  style: TextStyle(color: Palette.dim, letterSpacing: 4),
                ),
                const SizedBox(height: 18),
                TacButton(
                  label: 'MISSION SELECT',
                  icon: Icons.map,
                  color: Palette.green,
                  width: 260,
                  onTap: () => _open(context, const MissionSelectScreen()),
                ),
                const SizedBox(height: 9),
                TacButton(
                  label: 'ARMORY',
                  icon: Icons.construction,
                  color: Palette.yellow,
                  width: 260,
                  onTap: () => _open(context, const ArmoryScreen()),
                ),
                const SizedBox(height: 9),
                TacButton(
                  label: 'SETTINGS',
                  icon: Icons.settings,
                  width: 260,
                  onTap: () => _open(context, const SettingsScreen()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared header + body layout for sub-menus.
class MenuPage extends StatelessWidget {
  const MenuPage({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: BlueprintBackground(
        child: Column(
          children: [
            Row(
              children: [
                TacButton(
                  label: 'BACK',
                  icon: Icons.arrow_back,
                  compact: true,
                  onTap: () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(title, style: titleStyle(Palette.cyan, 20)),
                ),
                ListenableBuilder(
                  listenable: Progress.instance,
                  builder: (_, __) => Text(
                    '\$${Progress.instance.cash}',
                    style: titleStyle(Palette.yellow, 20),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

class MissionSelectScreen extends StatelessWidget {
  const MissionSelectScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return MenuPage(
      title: 'MISSION SELECT',
      child: ListenableBuilder(
        listenable: Progress.instance,
        builder: (context, _) => Center(
          child: SizedBox(
            height: 260,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: kMissionCount,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, i) => _card(context, i),
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(BuildContext context, int i) {
    final progress = Progress.instance;
    final info = kMissions[i];
    final open = i <= progress.unlocked;
    final rank = progress.bestRank[i];
    final stars = switch (rank) { 'S' => 3, 'A' => 2, null => 0, _ => 1 };
    final color = open ? Palette.cyan : Palette.dim;

    return Container(
      width: 180,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Palette.panel,
        border: Border.all(color: color.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Text('MISSION ${i + 1}',
              style: const TextStyle(color: Palette.dim, fontSize: 11)),
          const SizedBox(height: 4),
          Text(
            info.name.toUpperCase(),
            textAlign: TextAlign.center,
            maxLines: 2,
            style: TextStyle(color: color, fontWeight: FontWeight.w900),
          ),
          Expanded(
            child: Center(
              child: open
                  ? Text(
                      rank ?? '—',
                      style: titleStyle(
                        rank == null ? Palette.dim : rankColor(rank),
                        42,
                      ),
                    )
                  : const Icon(Icons.lock, size: 40, color: Palette.dim),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var s = 0; s < 3; s++)
                Icon(
                  s < stars ? Icons.star : Icons.star_border,
                  color: s < stars ? Palette.yellow : Palette.dim,
                  size: 20,
                ),
            ],
          ),
          Text(
            progress.bestTime[i] == null
                ? 'PAR ${_clock(info.parTime)}'
                : 'BEST ${_clock(progress.bestTime[i]!)}',
            style: const TextStyle(color: Palette.dim, fontSize: 11),
          ),
          const SizedBox(height: 8),
          TacButton(
            label: open ? 'DEPLOY' : 'LOCKED',
            compact: true,
            width: double.infinity,
            color: Palette.green,
            onTap: open
                ? () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => GameScreen(mission: i),
                      ),
                    )
                : null,
          ),
        ],
      ),
    );
  }
}

class ArmoryScreen extends StatelessWidget {
  const ArmoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final progress = Progress.instance;
    return MenuPage(
      title: 'ARMORY',
      child: ListenableBuilder(
        listenable: progress,
        builder: (context, _) => ListView(
          children: [
            for (final u in Upgrade.values)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Palette.panel,
                  border: Border.all(color: Palette.line),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(kUpgrades[u]!.icon, color: Palette.cyan, size: 30),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            kUpgrades[u]!.name,
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.5,
                            ),
                          ),
                          Text(
                            kUpgrades[u]!.description,
                            style: const TextStyle(
                              color: Palette.dim,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (var i = 0; i < Progress.maxLevel; i++)
                      Container(
                        width: 16,
                        height: 8,
                        margin: const EdgeInsets.only(right: 4),
                        color: i < progress.level(u)
                            ? Palette.green
                            : Colors.white12,
                      ),
                    const SizedBox(width: 10),
                    TacButton(
                      width: 120,
                      compact: true,
                      color: Palette.yellow,
                      label: progress.level(u) >= Progress.maxLevel
                          ? 'MAXED'
                          : '\$${progress.cost(u)}',
                      onTap: progress.canBuy(u) ? () => progress.buy(u) : null,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Progress.instance;
    Widget toggle(
      String title,
      String subtitle,
      bool value,
      ValueChanged<bool> onChanged,
    ) {
      return SwitchListTile(
        dense: true,
        title: Text(title),
        subtitle: Text(subtitle, style: const TextStyle(color: Palette.dim)),
        value: value,
        onChanged: (v) {
          onChanged(v);
          p.changed();
          ArcadeAudio.instance.play(Sfx.ui);
        },
      );
    }

    return MenuPage(
      title: 'SETTINGS',
      child: ListenableBuilder(
        listenable: p,
        builder: (context, _) => Material(
          color: Palette.panel,
          borderRadius: BorderRadius.circular(10),
          child: ListView(
            children: [
              toggle('Sound', 'Synthesized effects and siren',
                  ArcadeAudio.instance.enabled, (v) {
                ArcadeAudio.instance.enabled = v;
              }),
              toggle('Haptics', 'Vibration feedback', p.haptics,
                  (v) => p.haptics = v),
              toggle('Minimap', 'Show the tactical map', p.showMinimap,
                  (v) => p.showMinimap = v),
              toggle('Noise rings', 'Visualize sound radius', p.showNoise,
                  (v) => p.showNoise = v),
              toggle(
                'Relaxed mode',
                'Slower detection, weaker guards, longer lockdown',
                p.relaxed,
                (v) => p.relaxed = v,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
