// ============================================================================
//  SHADOWLOCK: TACTICAL OPS
//  A landscape top-down tactical stealth game written entirely in Flutter.
//
//  pubspec.yaml dependencies:
//    flutter: {sdk: flutter}
//    audioplayers: ^6.4.0
//
//  Requires Flutter 3.27 or newer.
//
//  FILE MAP
//    1.  Bootstrap & theme
//    2.  ArcadeAudio (PCM WAV synthesizer)
//    3.  Player profile, upgrades, settings
//    4.  Mission definitions (hand-crafted tile maps)
//    5.  Game entities
//    6.  GameWorld (simulation: movement, AI, detection, alarms)
//    7.  World painter & minimap
//    8.  Game screen, HUD and touch controls
//    9.  Mini-games (lockpick, circuit hack, frequency hack)
//    10. Menus (main, missions, armory, settings, field manual)
// ============================================================================

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'extra_missions.dart';

// ============================================================================
// 1. BOOTSTRAP & THEME
// ============================================================================

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations(const [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  ArcadeAudio.instance.init(); // Not awaited: the UI never waits on audio.
  runApp(const ShadowLockApp());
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
        scaffoldBackgroundColor: Pal.bg,
        colorScheme: const ColorScheme.dark(primary: Pal.cyan, secondary: Pal.amber, surface: Pal.panel),
      ),
      home: const RootShell(),
    );
  }
}

/// Central color palette.
class Pal {
  static const bg = Color(0xFF060B12);
  static const panel = Color(0xF20C1622);
  static const line = Color(0xFF1E3A52);
  static const cyan = Color(0xFF35E0FF);
  static const green = Color(0xFF3CFF8F);
  static const amber = Color(0xFFFFC53D);
  static const red = Color(0xFFFF3B4E);
  static const violet = Color(0xFFB07CFF);
  static const brass = Color(0xFFD4A94A);
  static const text = Color(0xFFE6F4FF);
  static const dim = Color(0xFF7E9BB3);
  static const floor = Color(0xFF17232F);
  static const floorAlt = Color(0xFF1A2734);
  static const wall = Color(0xFF3A4E63);
  static const wallTop = Color(0xFF5B7590);
}

TextStyle tStyle(double size, [Color color = Pal.text, FontWeight weight = FontWeight.w700, double spacing = 1.0]) {
  return TextStyle(
    fontSize: size,
    color: color,
    fontWeight: weight,
    letterSpacing: spacing,
    decoration: TextDecoration.none,
  );
}

// ============================================================================
// 2. ARCADE AUDIO — every sound is synthesized as 16-bit PCM WAV in memory
// ============================================================================

enum Sfx { step, sneakStep, click, pinSet, pinFail, chime, fanfare, emp, lure, takedown, shot, alert, ui, fail, alarmLoop, humLoop }

class ArcadeAudio {
  ArcadeAudio._();
  static final ArcadeAudio instance = ArcadeAudio._();

  static const int sampleRate = 22050;

  final Map<Sfx, AudioPlayer> _players = {};
  final Set<Sfx> _busy = {};
  bool _ready = false;
  bool enabled = true;
  double volume = 0.8;
  bool _alarmOn = false;
  double _humLevel = 0;

  /// Creates one pre-loaded player per sound. Failures are swallowed so the
  /// game stays fully playable on devices where audio cannot initialise.
  Future<void> init() async {
    try {
      // Mix with each other: a footstep must not steal focus from the siren.
      await AudioPlayer.global.setAudioContext(
        AudioContextConfig(focus: AudioContextConfigFocus.mixWithOthers).build(),
      );
    } catch (_) {}
    for (final s in Sfx.values) {
      try {
        final p = AudioPlayer();
        final loop = s == Sfx.alarmLoop || s == Sfx.humLoop;
        await p.setReleaseMode(loop ? ReleaseMode.loop : ReleaseMode.stop);
        await p.setSource(BytesSource(synth(s), mimeType: 'audio/wav'));
        _players[s] = p;
      } catch (_) {}
    }
    _ready = true;
  }

  Future<void> play(Sfx s, [double gain = 1]) async {
    if (!_ready || !enabled || _busy.contains(s)) return;
    final p = _players[s];
    if (p == null) return;
    _busy.add(s);
    try {
      await p.stop();
      await p.setVolume((volume * gain).clamp(0.0, 1.0));
      await p.resume();
    } catch (_) {
    } finally {
      _busy.remove(s);
    }
  }

  Future<void> setAlarm(bool on) async {
    final want = on && enabled;
    if (!_ready || want == _alarmOn) return;
    _alarmOn = want;
    try {
      final p = _players[Sfx.alarmLoop];
      if (p == null) return;
      if (want) {
        await p.setVolume(volume * 0.55);
        await p.resume();
      } else {
        await p.stop();
      }
    } catch (_) {}
  }

  /// Laser hum whose loudness follows proximity (quantised to limit calls).
  Future<void> setHum(double level) async {
    final q = enabled ? (level.clamp(0.0, 1.0) * 5).round() / 5 : 0.0;
    if (!_ready || q == _humLevel) return;
    final wasOff = _humLevel == 0;
    _humLevel = q;
    try {
      final p = _players[Sfx.humLoop];
      if (p == null) return;
      if (q == 0) {
        await p.stop();
      } else {
        await p.setVolume(volume * q * 0.35);
        if (wasOff) await p.resume();
      }
    } catch (_) {}
  }

  void stopLoops() {
    setAlarm(false);
    setHum(0);
  }

  // ---- Synthesis -----------------------------------------------------------

  static Uint8List synth(Sfx s) {
    final rng = math.Random(s.index * 977 + 13);
    double noise() => rng.nextDouble() * 2 - 1;
    double sine(double f, double t) => math.sin(2 * math.pi * f * t);
    double square(double f, double t) => sine(f, t) >= 0 ? 1.0 : -1.0;
    double decay(double t, double k) => math.exp(-t * k);

    switch (s) {
      case Sfx.step:
        var low = 0.0;
        return _wav(0.09, (t) {
          low += (noise() - low) * 0.18;
          return (low * 1.4 + sine(85, t) * 0.5) * decay(t, 48);
        });
      case Sfx.sneakStep:
        var low = 0.0;
        return _wav(0.06, (t) {
          low += (noise() - low) * 0.1;
          return low * 0.8 * decay(t, 60);
        });
      case Sfx.click:
        return _wav(0.06, (t) => (noise() * 0.5 + sine(2600, t) * 0.5) * decay(t, 110));
      case Sfx.pinSet:
        return _wav(0.18, (t) => (sine(1900, t) * 0.5 + sine(3170, t) * 0.3 + noise() * decay(t, 200)) * decay(t, 28) * 0.8);
      case Sfx.pinFail:
        return _wav(0.22, (t) => (square(140, t) * 0.4 + noise() * 0.4) * decay(t, 16));
      case Sfx.chime:
        return _wav(0.55, (t) {
          const notes = [660.0, 880.0, 1320.0];
          final i = math.min(2, t ~/ 0.11);
          final local = t - i * 0.11;
          return (sine(notes[i], t) * 0.5 + sine(notes[i] * 2, t) * 0.15) * decay(local, 8);
        });
      case Sfx.fanfare:
        return _wav(1.6, (t) {
          const notes = [523.25, 659.25, 783.99, 1046.5, 783.99, 1046.5];
          const starts = [0.0, 0.16, 0.32, 0.48, 0.8, 0.96];
          var i = 0;
          while (i < starts.length - 1 && t >= starts[i + 1]) {
            i++;
          }
          final local = t - starts[i];
          final f = notes[i];
          final env = math.min(1.0, local * 60) * decay(local, i == 5 ? 3.2 : 6);
          return (sine(f, t) * 0.45 + square(f / 2, t) * 0.1 + sine(f * 1.5, t) * 0.15) * env;
        });
      case Sfx.emp:
        var phase = 0.0;
        return _wav(0.7, (t) {
          phase += 2 * math.pi * (1400 * decay(t, 4) + 60) / sampleRate;
          return (math.sin(phase) * 0.6 + noise() * 0.25 * decay(t, 6)) * decay(t, 3.5);
        });
      case Sfx.lure:
        return _wav(0.35, (t) => sine(1200 + 500 * sine(14, t), t) * 0.5 * decay(t, 6));
      case Sfx.takedown:
        var low = 0.0;
        return _wav(0.25, (t) {
          low += (noise() - low) * 0.25;
          return (low * 1.2 + sine(70 - t * 100, t) * 0.8) * decay(t, 16);
        });
      case Sfx.shot:
        return _wav(0.2, (t) => (noise() * 0.8 + sine(110, t) * 0.5) * decay(t, 24));
      case Sfx.alert:
        return _wav(0.3, (t) => square(t < 0.12 ? 740 : 1180, t) * 0.3 * decay(t, 4));
      case Sfx.ui:
        return _wav(0.05, (t) => sine(1500, t) * 0.35 * decay(t, 70));
      case Sfx.fail:
        return _wav(0.9, (t) {
          final f = t < 0.3 ? 311.0 : (t < 0.6 ? 233.0 : 155.0);
          return (square(f, t) * 0.2 + sine(f, t) * 0.35) * decay(t % 0.3, 4);
        });
      case Sfx.alarmLoop:
        var phase = 0.0;
        return _wav(1.2, (t) {
          final f = 620 + 380 * (0.5 - 0.5 * math.cos(2 * math.pi * t / 1.2));
          phase += 2 * math.pi * f / sampleRate;
          return math.sin(phase) * 0.45 + (math.sin(phase) >= 0 ? 0.12 : -0.12);
        });
      case Sfx.humLoop:
        // Whole number of cycles in one second gives a seamless loop.
        return _wav(1.0, (t) => sine(100, t) * 0.4 + sine(200, t) * 0.2 + sine(800, t) * 0.05 * (1 + sine(7, t)));
    }
  }

  /// Wraps a sample generator (returning -1..1) in a mono 16-bit RIFF header.
  static Uint8List _wav(double seconds, double Function(double t) gen) {
    final count = (seconds * sampleRate).round();
    final data = ByteData(44 + count * 2);
    void tag(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    tag(0, 'RIFF');
    data.setUint32(4, 36 + count * 2, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, sampleRate, Endian.little);
    data.setUint32(28, sampleRate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    tag(36, 'data');
    data.setUint32(40, count * 2, Endian.little);
    for (var i = 0; i < count; i++) {
      final v = gen(i / sampleRate).clamp(-1.0, 1.0);
      data.setInt16(44 + i * 2, (v * 32000).round(), Endian.little);
    }
    return data.buffer.asUint8List();
  }
}

// ============================================================================
// 3. PLAYER PROFILE, UPGRADES & SETTINGS (in memory)
// ============================================================================

enum Upgrade { lockpick, emp, boots, decrypter }

class UpgradeInfo {
  const UpgradeInfo(this.name, this.blurb, this.icon, this.costs);
  final String name;
  final String blurb;
  final IconData icon;
  final List<int> costs;
  int get maxLevel => costs.length;
}

const Map<Upgrade, UpgradeInfo> kUpgrades = {
  Upgrade.lockpick: UpgradeInfo('Lockpick Speed', 'Slower pins and a wider sweet spot.', Icons.vpn_key, [600, 1200, 2200]),
  Upgrade.emp: UpgradeInfo('EMP Charges', '+1 EMP per level, longer blackout.', Icons.bolt, [700, 1400, 2500]),
  Upgrade.boots: UpgradeInfo('Stealth Boots', 'Faster sneaking, quieter steps.', Icons.directions_walk, [500, 1100, 2000]),
  Upgrade.decrypter: UpgradeInfo('Hacker Decrypter', 'More hack time and easier signals.', Icons.memory, [600, 1300, 2300]),
};

class Profile {
  int cash = 0;
  int unlocked = 1;
  final Map<Upgrade, int> levels = {for (final u in Upgrade.values) u: 0};
  final Map<int, String> bestRank = {};
  final Map<int, double> bestTime = {};

  // Settings
  bool screenShake = true;
  bool showCones = true;
  bool showMinimap = true;
  bool unlockAll = false;
  double joystickScale = 1.0;

  int level(Upgrade u) => levels[u] ?? 0;

  int? nextCost(Upgrade u) {
    final info = kUpgrades[u]!;
    final l = level(u);
    return l >= info.maxLevel ? null : info.costs[l];
  }

  bool buy(Upgrade u) {
    final cost = nextCost(u);
    if (cost == null || cash < cost) return false;
    cash -= cost;
    levels[u] = level(u) + 1;
    return true;
  }

  static int rankValue(String? r) => const {'S': 4, 'A': 3, 'B': 2, 'C': 1}[r] ?? 0;

  void record(int mission, MissionResult r) {
    if (!r.success) return;
    cash += r.cash;
    if (rankValue(r.rank) > rankValue(bestRank[mission])) bestRank[mission] = r.rank;
    final t = bestTime[mission];
    if (t == null || r.time < t) bestTime[mission] = r.time;
    unlocked = math.max(unlocked, math.min(kMissions.length, mission + 2));
  }

  void reset() {
    cash = 0;
    unlocked = 1;
    for (final u in Upgrade.values) {
      levels[u] = 0;
    }
    bestRank.clear();
    bestTime.clear();
  }
}

// ============================================================================
// 4. MISSION DEFINITIONS
// ============================================================================
//
// Tile legend:
//   #  wall              .  floor             :  shadow zone
//   v  vent (hide)       D  locked door       c  crate (blocks sight)
//   S  start             X  extraction        I  intel file (required)
//   $  vault safe (required, lockpick)        b  bonus briefcase (optional)
//   1,2,3  security terminal that shuts down laser/camera group 1,2,3

class GuardDef {
  const GuardDef(this.route, {this.speed = 58, this.range = 190, this.fov = 66});

  /// Patrol waypoints as flat tile pairs: [x0, y0, x1, y1, ...].
  final List<int> route;
  final double speed;
  final double range;
  final double fov;
}

class CameraDef {
  const CameraDef(this.x, this.y, this.facing, {this.sweep = 45, this.speed = 0.7, this.range = 210, this.group = 0});
  final int x;
  final int y;
  final double facing; // degrees, 0 = east, 90 = south
  final double sweep;
  final double speed;
  final double range;
  final int group; // 0 = cannot be shut down by a terminal
}

class LaserDef {
  const LaserDef(this.x1, this.y1, this.x2, this.y2, {this.group = 0, this.on = 0, this.off = 0, this.phase = 0});
  final int x1;
  final int y1;
  final int x2;
  final int y2;
  final int group;
  final double on; // seconds lit (0 with off == 0 means always lit)
  final double off; // seconds dark
  final double phase;
}

class MissionDef {
  const MissionDef({
    required this.name,
    required this.codename,
    required this.briefing,
    required this.map,
    required this.guards,
    this.cameras = const [],
    this.lasers = const [],
    required this.parTime,
    required this.reward,
    this.pins = 4,
    this.lures = 3,
    this.accent = Pal.cyan,
  });

  final String name;
  final String codename;
  final String briefing;
  final List<String> map;
  final List<GuardDef> guards;
  final List<CameraDef> cameras;
  final List<LaserDef> lasers;
  final double parTime;
  final int reward;
  final int pins;
  final int lures;
  final Color accent;
}

const List<MissionDef> kMissions = [
  MissionDef(
    name: 'The Warehouse',
    codename: 'QUIET ARRIVAL',
    briefing: 'Slip past the night watch. Stay in the dark patches, watch the green vision cones, '
        'pick the lock on the office door, grab the shipping manifest and reach the exit.',
    map: [
      '########################',
      '#S:....#.......#.....::#',
      '#::....#..cc...#..I..v.#',
      '#......#..cc...D.......#',
      '#..cc..........#.......#',
      '#..cc..#.......#########',
      '#......#.......#.......#',
      '####.###..:::..#...cc..#',
      '#::....#..:::..........#',
      '#:v....#.......#...::..#',
      '#.............:#..b::X.#',
      '#::...cc.......#.....::#',
      '########################',
    ],
    guards: [
      GuardDef([9, 4, 13, 4, 13, 9, 9, 9], speed: 46, range: 165),
      GuardDef([17, 7, 22, 7, 22, 9, 17, 9], speed: 44, range: 160),
    ],
    parTime: 90,
    reward: 800,
    lures: 3,
    accent: Pal.green,
  ),
  MissionDef(
    name: 'Security Wing',
    codename: 'GLASS EYES',
    briefing: 'Cameras now sweep the halls and laser barriers seal the records room. Hack the security '
        'terminal to kill the beams. Sneak up behind guards to take them down silently.',
    map: [
      '##############################',
      '#S::...#........#...........:#',
      '#:::...#..cc....#..cc...cc...#',
      '#......D........#..cc...cc...#',
      '#..cc..#.....................#',
      '#......#....cc..#...........v#',
      '###.####........######..######',
      '#......#........#....#.......#',
      '#.cc...####..####....#..:::..#',
      '#....1.#::....::#..........I.#',
      '#......#::....::#....#..:::..#',
      '#:v..................#########',
      '#::....#........#....#::....:#',
      '#..b...#...cc...#..........X:#',
      '#......#........#....#:v....:#',
      '##############################',
    ],
    guards: [
      GuardDef([9, 4, 14, 4, 14, 1, 9, 1]),
      GuardDef([18, 1, 26, 1, 26, 5, 18, 5]),
      GuardDef([10, 12, 14, 14, 10, 14, 14, 12]),
      GuardDef([18, 8, 18, 14, 20, 11], speed: 52),
    ],
    cameras: [
      CameraDef(15, 7, 135, group: 1),
      CameraDef(27, 7, 120, sweep: 40, group: 1),
    ],
    lasers: [
      LaserDef(21, 9, 21, 9, group: 1),
      LaserDef(22, 6, 23, 6, group: 1),
    ],
    parTime: 130,
    reward: 1200,
  ),
  MissionDef(
    name: 'The Vault',
    codename: 'BRASS HEART',
    briefing: 'The ledger sits in a high-security vault safe. Veteran guards walk overlapping routes: '
        'throw noise lures to pull them away, then crack the five-pin safe.',
    map: [
      '##################################',
      '#S::....#..........#............:#',
      '#:::....#...cc..cc.#...######....#',
      '#.......#...cc..cc.....#....#....#',
      '#..cc...D..........#...#.b..D....#',
      '#..cc...#..........#...#....#....#',
      '#.......#####..#####...######....#',
      '####..###:..........#............#',
      '#.......#...######..#..cc....cc..#',
      '#.:::...#...#::::#..####..####...#',
      '#.:v:.......#:\$.:D.....#..#......#',
      '#.:::...#...#::::#.....#..#..1...#',
      '#.......#...######..#..#..#......#',
      '###..####...........#..#..####.###',
      '#.......#####..######............#',
      '#..cc.........:..........cc...:v:#',
      '#X::....#....cc....#..........:::#',
      '##################################',
    ],
    guards: [
      GuardDef([10, 1, 17, 1, 17, 5, 10, 5]),
      GuardDef([21, 1, 31, 1, 31, 7, 21, 7], speed: 62),
      GuardDef([10, 7, 19, 7, 19, 13, 10, 13], speed: 60),
      GuardDef([19, 9, 20, 15, 13, 15, 20, 11], speed: 62, range: 200),
      GuardDef([27, 15, 31, 8, 22, 8, 31, 14], speed: 60),
    ],
    cameras: [
      CameraDef(18, 8, 110, sweep: 55, group: 1),
      CameraDef(1, 15, 0, sweep: 40),
      CameraDef(32, 1, 135, sweep: 40, group: 1),
    ],
    lasers: [
      LaserDef(20, 10, 20, 11, group: 1, on: 2.6, off: 1.8),
      LaserDef(8, 10, 8, 10, group: 1, on: 2.0, off: 2.0),
    ],
    parTime: 180,
    reward: 1700,
    pins: 5,
    lures: 4,
    accent: Pal.amber,
  ),
  MissionDef(
    name: 'Server Blackout',
    codename: 'COLD BOOT',
    briefing: 'A dense laser lattice protects the server farm. Time the pulsing beams, use EMP to '
        'black out what you cannot dodge, and hack both terminals to reach the two data cores.',
    map: [
      '####################################',
      '#S::.....#...............#........:#',
      '#:::.....#..cc..cc..cc...#..I......#',
      '#..cc....#..cc..cc..cc...#.........#',
      '#.............................::...#',
      '#..cc....#..cc..cc..cc...#.........#',
      '#........#..cc..cc..cc...####..#####',
      '#####..###...............#.........#',
      '#.......:####..#####..####..cc.cc..#',
      '#..1....:#.........:#..............#',
      '#.......:#..cc.cc..:#..#....cc.cc..#',
      '#:v......D..........:..#...........#',
      '#........#..cc.cc...#..#####..######',
      '####..####..........#......#.......#',
      '#..............::...#..b...#..:::..#',
      '#..cc...cc..#..::...####...D..:I:..#',
      '#..cc...cc..#..............#..:::..#',
      '#...........#......2.......#.......#',
      '#:v:..b.....#:...........:v#......X#',
      '####################################',
    ],
    guards: [
      GuardDef([11, 1, 23, 1, 23, 7, 11, 7], speed: 66),
      GuardDef([26, 4, 34, 4, 34, 1, 26, 1], speed: 56),
      GuardDef([11, 9, 18, 9, 18, 13, 11, 13], speed: 60),
      GuardDef([2, 14, 10, 14, 10, 17, 2, 17], speed: 58),
      GuardDef([26, 9, 33, 9, 33, 11, 26, 11], speed: 68, range: 205),
      GuardDef([14, 16, 25, 16, 22, 11], speed: 62),
    ],
    cameras: [
      CameraDef(24, 1, 135, sweep: 45, group: 1),
      CameraDef(5, 7, 100, sweep: 35, range: 180),
      CameraDef(34, 7, 140, sweep: 45, group: 2, speed: 0.9),
      CameraDef(13, 14, 45, sweep: 50, group: 2),
    ],
    lasers: [
      LaserDef(25, 4, 25, 4, group: 1),
      LaserDef(29, 6, 30, 6, group: 1),
      LaserDef(18, 3, 19, 3, group: 1, on: 1.8, off: 2.0),
      LaserDef(13, 8, 14, 8, group: 1, on: 2.2, off: 1.6, phase: 1),
      LaserDef(30, 14, 30, 18, group: 2),
      LaserDef(28, 12, 29, 12, group: 2, on: 2.0, off: 1.8),
      LaserDef(21, 9, 21, 9, group: 2, on: 1.6, off: 1.6),
    ],
    parTime: 220,
    reward: 2200,
    pins: 4,
    accent: Pal.violet,
  ),
  MissionDef(
    name: 'Executive Extraction',
    codename: 'LAST LIGHT',
    briefing: 'The nuclear launch codes are in the executive suite. Crack the vault, pull the cyber '
        'dossier, then sprint to the chopper on the roof pad. Expect everything.',
    map: [
      '##########################################',
      '#S::.....#...........#..........#.......:#',
      '#:::.....#..cc...cc..#..######..#..cc....#',
      '#..cc....D..cc...cc.....#::::#.....cc....#',
      '#..cc....#...........#..#:\$::D...........#',
      '#........#.....b.....#..#::::#..#........#',
      '#........#####...#####..######..#....::..#',
      '###..#####.......#..............####..####',
      '#.......:#..###..#...cc....cc...#........#',
      '#..1....:#..#v#..#...cc....cc...#..cccc..#',
      '#.......:...###.................D........#',
      '#:v.....:#.......#...cc....cc...#..cccc..#',
      '#.......:#.......#...cc....cc...#....I...#',
      '####..######...###..............#........#',
      '#...........#....######..#################',
      '#..cc..cc...#....#........#..............#',
      '#..cc..cc........D...3....#....::..::....#',
      '#...........#....#........#..............#',
      '####..#######..#####..#####......HHHH....#',
      '#.......#.........#..............H..H....#',
      '#..b....#...cc....#...2...#......H.XH....#',
      '#.:v:..........................::HHHH..::#',
      '##########################################',
    ],
    guards: [
      GuardDef([11, 1, 19, 1, 19, 5, 11, 5], speed: 66),
      GuardDef([33, 1, 40, 1, 40, 5, 33, 5], speed: 62),
      GuardDef([18, 8, 30, 8, 30, 12, 18, 12], speed: 70, range: 210),
      GuardDef([30, 13, 18, 13, 24, 10], speed: 64),
      GuardDef([34, 8, 40, 8, 40, 12, 34, 12], speed: 66),
      GuardDef([2, 15, 10, 15, 10, 17, 2, 17], speed: 60),
      GuardDef([13, 19, 16, 21, 9, 21, 16, 19], speed: 58),
      GuardDef([28, 15, 40, 15, 40, 19, 28, 19], speed: 70, range: 210),
    ],
    cameras: [
      CameraDef(22, 1, 90, sweep: 55, group: 1),
      CameraDef(31, 13, 225, sweep: 40, group: 1),
      CameraDef(40, 13, 140, sweep: 45, group: 2, speed: 0.9),
      CameraDef(18, 15, 60, sweep: 45, group: 3),
      CameraDef(40, 17, 160, sweep: 50, range: 230, group: 3),
      CameraDef(1, 19, 20, sweep: 40),
    ],
    lasers: [
      LaserDef(28, 3, 28, 5, group: 1),
      LaserDef(33, 9, 33, 11, group: 2, on: 2.4, off: 2.0),
      LaserDef(36, 7, 37, 7, group: 2, on: 2.4, off: 1.6),
      LaserDef(19, 15, 19, 17, group: 3, on: 2.0, off: 1.8),
      LaserDef(24, 19, 24, 21, group: 3),
      LaserDef(22, 7, 22, 7, group: 1, on: 1.5, off: 2.0),
      LaserDef(23, 14, 24, 14, group: 3, on: 2.2, off: 1.8, phase: 0.8),
    ],
    parTime: 300,
    reward: 3200,
    pins: 5,
    lures: 4,
    accent: Pal.red,
    
  ),
  ...extraMissions,
  
];

// ============================================================================
// 5. GAME ENTITIES
// ============================================================================

const double kTile = 40;
const double kPlayerRadius = 12;

Offset tileCenter(int x, int y) => Offset((x + 0.5) * kTile, (y + 0.5) * kTile);

double wrapAngle(double a) {
  while (a > math.pi) {
    a -= math.pi * 2;
  }
  while (a < -math.pi) {
    a += math.pi * 2;
  }
  return a;
}

double turnTowards(double from, double to, double maxStep) {
  final d = wrapAngle(to - from);
  if (d.abs() <= maxStep) return to;
  return wrapAngle(from + maxStep * d.sign);
}

enum GuardState { patrol, suspicious, alert, down }

class Guard {
  Guard(this.def)
      : pos = tileCenter(def.route[0], def.route[1]),
        waypoints = [
          for (var i = 0; i + 1 < def.route.length; i += 2) tileCenter(def.route[i], def.route[i + 1]),
        ] {
    if (waypoints.length > 1) {
      final d = waypoints[1] - pos;
      facing = math.atan2(d.dy, d.dx);
    }
  }

  final GuardDef def;
  final List<Offset> waypoints;
  Offset pos;
  double facing = 0;
  GuardState state = GuardState.patrol;
  int waypoint = 1;
  double wait = 0;
  double detect = 0; // 0..1 awareness meter
  double lookTimer = 0;
  double fireTimer = 0;
  double walkPhase = 0;
  Offset? target; // investigation / chase destination
  List<Offset> path = [];
  Offset? pathGoal;
  bool discovered = false; // unconscious body already reported

  bool get isDown => state == GuardState.down;
}

class SecCamera {
  SecCamera(this.def)
      : pos = tileCenter(def.x, def.y),
        angle = def.facing * math.pi / 180;
  final CameraDef def;
  final Offset pos;
  double angle;
  double detect = 0;
  double empTimer = 0;
  bool hacked = false;
  bool get active => !hacked && empTimer <= 0;
}

class Laser {
  Laser(this.def) {
    final horizontal = def.y1 == def.y2 && _horizontalHint;
    if (horizontal) {
      a = Offset(def.x1 * kTile, (def.y1 + 0.5) * kTile);
      b = Offset((def.x2 + 1) * kTile, (def.y2 + 0.5) * kTile);
    } else {
      a = Offset((def.x1 + 0.5) * kTile, def.y1 * kTile);
      b = Offset((def.x2 + 0.5) * kTile, (def.y2 + 1) * kTile);
    }
  }

  final LaserDef def;
  late final Offset a;
  late final Offset b;
  double empTimer = 0;
  bool hacked = false;
  bool lit = true;

  /// Multi-tile beams run along their long axis. Single-tile beams are
  /// vertical (they block a sideways doorway).
  bool get _horizontalHint => def.x2 > def.x1;

  bool get active => lit && !hacked && empTimer <= 0;

  void update(double dt, double time) {
    if (empTimer > 0) empTimer -= dt;
    if (def.on <= 0 || def.off <= 0) {
      lit = true;
    } else {
      lit = (time + def.phase) % (def.on + def.off) < def.on;
    }
  }

  double distanceTo(Offset p) {
    final ab = b - a;
    final ap = p - a;
    final t = ((ap.dx * ab.dx + ap.dy * ab.dy) / ab.distanceSquared).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }
}

class Lure {
  Lure(this.from, this.to);
  final Offset from;
  final Offset to;
  double t = 0; // flight progress 0..1
  double life = 3;
  double pulse = 0;
  Offset get pos => Offset.lerp(from, to, t.clamp(0.0, 1.0))!;
}

class Ring {
  Ring(this.pos, this.maxRadius, this.color, [this.duration = 0.5]);
  final Offset pos;
  final double maxRadius;
  final Color color;
  final double duration;
  double age = 0;
}

class Tracer {
  Tracer(this.a, this.b);
  final Offset a;
  final Offset b;
  double age = 0;
}

class FloatText {
  FloatText(this.text, this.pos, this.color);
  final String text;
  final Offset pos;
  final Color color;
  double age = 0;
}

enum ActionKind { pickDoor, crackSafe, hack, takedown, intel }

class ContextAction {
  const ContextAction(this.kind, this.label, this.icon, {this.tx = 0, this.ty = 0, this.guard});
  final ActionKind kind;
  final String label;
  final IconData icon;
  final int tx;
  final int ty;
  final Guard? guard;
}

enum Gadget { lure, emp }

class MissionResult {
  const MissionResult({
    required this.success,
    required this.rank,
    required this.time,
    required this.cash,
    required this.alarms,
    required this.intel,
    required this.intelTotal,
    required this.takedowns,
    required this.reason,
  });
  final bool success;
  final String rank;
  final double time;
  final int cash;
  final int alarms;
  final int intel;
  final int intelTotal;
  final int takedowns;
  final String reason;
}

// ============================================================================
// 6. GAME WORLD — pure simulation, no widgets
// ============================================================================

class GameWorld {
  GameWorld(this.mission, this.profile) {
    rows = mission.map.length;
    cols = mission.map.first.length;
    grid = [for (final r in mission.map) r.split('')];
    for (var y = 0; y < rows; y++) {
      for (var x = 0; x < cols; x++) {
        final t = grid[y][x];
        if (t == 'S') player = tileCenter(x, y);
        if (t == 'I' || t == r'$') requiredIntel++;
        if (t == 'b') bonusIntel++;
      }
    }
    guards = [for (final g in mission.guards) Guard(g)];
    cameras = [for (final c in mission.cameras) SecCamera(c)];
    lasers = [for (final l in mission.lasers) Laser(l)];
    lures = mission.lures;
    emps = 1 + profile.level(Upgrade.emp);
    camera = player;
    say('Objective: secure the intel, then reach extraction.', Pal.cyan);
  }

  final MissionDef mission;
  final Profile profile;
  final math.Random rng = math.Random(7);

  late final int rows;
  late final int cols;
  late final List<List<String>> grid;
  late final List<Guard> guards;
  late final List<SecCamera> cameras;
  late final List<Laser> lasers;

  final List<Lure> activeLures = [];
  final List<Ring> rings = [];
  final List<Tracer> tracers = [];
  final List<FloatText> floats = [];

  // Player
  Offset player = Offset.zero;
  Offset input = Offset.zero; // joystick vector, length 0..1
  double facing = 0;
  double walkPhase = 0;
  double stepTimer = 0;
  bool sneaking = false;
  double hp = 100;
  double hurtFlash = 0;

  // Gadgets
  Gadget gadget = Gadget.lure;
  int lures = 0;
  int emps = 0;

  // Objectives
  int requiredIntel = 0;
  int bonusIntel = 0;
  int gotRequired = 0;
  int gotBonus = 0;
  int takedowns = 0;

  // Channelled action (extracting intel)
  ContextAction? channel;
  double channelProgress = 0;

  // Alarm
  bool alarm = false;
  double lockdown = 0;
  double cooldown = 0;
  int alarmCount = 0;
  Offset lastKnown = Offset.zero;

  double time = 0;
  double shake = 0;
  double exitHintTimer = 0;
  Offset camera = Offset.zero;
  String message = '';
  Color messageColor = Pal.cyan;
  double messageTimer = 0;
  MissionResult? result;

  // ---- Grid helpers --------------------------------------------------------

  String tileAt(int x, int y) => (x < 0 || y < 0 || x >= cols || y >= rows) ? '#' : grid[y][x];

  String tileUnder(Offset p) => tileAt(p.dx ~/ kTile, p.dy ~/ kTile);

  static bool isSolid(String t) =>
      t == '#' || t == 'D' || t == 'c' || t == r'$' || t == '1' || t == '2' || t == '3';

  static bool blocksSight(String t) => t == '#' || t == 'D' || t == 'c';

  bool solidAt(int x, int y) => isSolid(tileAt(x, y));

  bool get inShadow => tileUnder(player) == ':';
  bool get inVent => tileUnder(player) == 'v';
  bool get hidden => inShadow || inVent;
  bool get objectivesDone => gotRequired >= requiredIntel;

  void say(String text, [Color color = Pal.text, double seconds = 3]) {
    message = text;
    messageColor = color;
    messageTimer = seconds;
  }

  // ---- Line of sight -------------------------------------------------------

  /// Distance a ray travels from [from] before hitting something opaque,
  /// using a grid DDA traversal.
  double rayLength(Offset from, double angle, double maxLen) {
    final dx = math.cos(angle);
    final dy = math.sin(angle);
    var x = from.dx ~/ kTile;
    var y = from.dy ~/ kTile;
    final stepX = dx >= 0 ? 1 : -1;
    final stepY = dy >= 0 ? 1 : -1;
    final deltaX = dx.abs() < 1e-9 ? double.infinity : kTile / dx.abs();
    final deltaY = dy.abs() < 1e-9 ? double.infinity : kTile / dy.abs();
    var nextX = dx.abs() < 1e-9
        ? double.infinity
        : (dx >= 0 ? ((x + 1) * kTile - from.dx) : (from.dx - x * kTile)) / dx.abs();
    var nextY = dy.abs() < 1e-9
        ? double.infinity
        : (dy >= 0 ? ((y + 1) * kTile - from.dy) : (from.dy - y * kTile)) / dy.abs();
    while (true) {
      double travelled;
      if (nextX < nextY) {
        x += stepX;
        travelled = nextX;
        nextX += deltaX;
      } else {
        y += stepY;
        travelled = nextY;
        nextY += deltaY;
      }
      if (travelled >= maxLen) return maxLen;
      if (blocksSight(tileAt(x, y))) return travelled;
    }
  }

  bool lineOfSight(Offset a, Offset b) {
    final d = b - a;
    final dist = d.distance;
    if (dist < 1) return true;
    return rayLength(a, math.atan2(d.dy, d.dx), dist) >= dist - 0.5;
  }

  bool canSee(Offset eye, double facingAngle, double range, double halfFov, Offset target) {
    final d = target - eye;
    final dist = d.distance;
    if (dist > range) return false;
    if (wrapAngle(math.atan2(d.dy, d.dx) - facingAngle).abs() > halfFov) return false;
    return lineOfSight(eye, target);
  }

  /// Vision range against the player, after stealth modifiers.
  double visibilityRange(double base) {
    var r = base;
    if (inShadow) r *= sneaking ? 0.28 : 0.42;
    if (sneaking) r *= 0.9;
    return r;
  }

  // ---- Pathfinding ---------------------------------------------------------

  /// Breadth-first search across walkable tiles (8 directions, no corner
  /// cutting). Returns tile-center points, excluding the start tile.
  List<Offset> findPath(Offset from, Offset to) {
    final sx = from.dx ~/ kTile, sy = from.dy ~/ kTile;
    final gx = to.dx ~/ kTile, gy = to.dy ~/ kTile;
    if (sx == gx && sy == gy) return [to];
    final start = sy * cols + sx;
    final goal = gy * cols + gx;
    final parent = List<int>.filled(rows * cols, -1);
    parent[start] = start;
    final queue = <int>[start];
    var head = 0;
    var best = start;
    var bestDist = (gx - sx).abs() + (gy - sy).abs();
    const dirs = [
      [1, 0], [-1, 0], [0, 1], [0, -1], [1, 1], [1, -1], [-1, 1], [-1, -1],
    ];
    while (head < queue.length) {
      final cur = queue[head++];
      if (cur == goal) {
        best = goal;
        break;
      }
      final cx = cur % cols, cy = cur ~/ cols;
      final md = (gx - cx).abs() + (gy - cy).abs();
      if (md < bestDist) {
        bestDist = md;
        best = cur;
      }
      for (final d in dirs) {
        final nx = cx + d[0], ny = cy + d[1];
        if (solidAt(nx, ny)) continue;
        if (d[0] != 0 && d[1] != 0 && (solidAt(cx + d[0], cy) || solidAt(cx, cy + d[1]))) continue;
        final n = ny * cols + nx;
        if (parent[n] != -1) continue;
        parent[n] = cur;
        queue.add(n);
      }
    }
    final out = <Offset>[];
    var node = best;
    while (node != start) {
      out.add(tileCenter(node % cols, node ~/ cols));
      node = parent[node];
    }
    return out.reversed.toList();
  }

  // ---- Collision -----------------------------------------------------------

  /// Moves a circle and pushes it out of solid tiles, which produces smooth
  /// sliding along walls and around corners.
  Offset moveCircle(Offset pos, Offset delta, double radius) {
    final steps = math.max(1, (delta.distance / 4).ceil());
    final step = delta / steps.toDouble();
    var p = pos;
    for (var i = 0; i < steps; i++) {
      p += step;
      final tx = p.dx ~/ kTile, ty = p.dy ~/ kTile;
      for (var y = ty - 1; y <= ty + 1; y++) {
        for (var x = tx - 1; x <= tx + 1; x++) {
          if (!solidAt(x, y)) continue;
          final rect = Rect.fromLTWH(x * kTile, y * kTile, kTile, kTile);
          final nearest = Offset(p.dx.clamp(rect.left, rect.right), p.dy.clamp(rect.top, rect.bottom));
          final diff = p - nearest;
          final dist = diff.distance;
          if (dist > 0.0001 && dist < radius) {
            p += diff / dist * (radius - dist);
          }
        }
      }
    }
    return p;
  }

  // ---- Main update ---------------------------------------------------------

  void update(double dt) {
    if (result != null) return;
    time += dt;
    if (messageTimer > 0) messageTimer -= dt;
    if (exitHintTimer > 0) exitHintTimer -= dt;
    if (hurtFlash > 0) hurtFlash -= dt;
    if (shake > 0) shake = math.max(0, shake - dt * 24);

    _updatePlayer(dt);
    _updateLasers(dt);
    _updateCameras(dt);
    _updateLures(dt);
    for (final g in guards) {
      _updateGuard(g, dt);
    }
    _updateAlarm(dt);
    _updateEffects(dt);
    _checkExit();

    camera = Offset.lerp(camera, player + input * 30, 1 - math.pow(0.002, dt).toDouble())!;
  }

  void _updatePlayer(double dt) {
    final mag = math.min(1.0, input.distance);
    if (mag > 0.08) {
      if (channel != null) {
        channel = null;
        channelProgress = 0;
        say('Extraction interrupted.', Pal.amber, 1.5);
      }
      final dir = input / input.distance;
      final speed = sneaking ? 62.0 + 10 * profile.level(Upgrade.boots) : 128.0;
      final before = player;
      player = moveCircle(player, dir * (speed * mag * dt), kPlayerRadius);
      facing = turnTowards(facing, math.atan2(dir.dy, dir.dx), dt * 14);
      final moved = (player - before).distance;
      walkPhase += moved * 0.14;
      if (moved > 0.2) {
        stepTimer -= dt;
        if (stepTimer <= 0) {
          stepTimer = sneaking ? 0.5 : 0.3;
          _footstep(mag);
        }
      }
    }
    if (channel != null) {
      channelProgress += dt / 1.6;
      if (channelProgress >= 1) {
        final c = channel!;
        channel = null;
        channelProgress = 0;
        _collect(c.tx, c.ty);
      }
    }
  }

  void _footstep(double mag) {
    final boots = profile.level(Upgrade.boots);
    final radius = sneaking ? 26.0 - 6 * boots : 120.0 * math.max(0.55, mag);
    ArcadeAudio.instance.play(sneaking ? Sfx.sneakStep : Sfx.step, sneaking ? 0.3 : 0.6);
    if (!inVent && radius > 0) {
      rings.add(Ring(player, radius, sneaking ? Pal.cyan : Pal.text, 0.45));
      emitNoise(player, radius);
    }
  }

  /// Any conscious guard within [radius] walks over to investigate.
  void emitNoise(Offset at, double radius) {
    for (final g in guards) {
      if (g.isDown || g.state == GuardState.alert) continue;
      if ((g.pos - at).distance > radius) continue;
      if (g.state == GuardState.patrol) ArcadeAudio.instance.play(Sfx.ui, 0.8);
      g.state = GuardState.suspicious;
      g.detect = math.max(g.detect, 0.36);
      g.target = at;
      g.lookTimer = 2.5;
    }
  }

  void _updateLasers(double dt) {
    var nearest = double.infinity;
    for (final l in lasers) {
      l.update(dt, time);
      if (!l.active) continue;
      final d = l.distanceTo(player);
      nearest = math.min(nearest, d);
      if (d < kPlayerRadius * 0.8 && !alarm) {
        triggerAlarm('Laser tripwire broken!', player);
      } else if (d < kPlayerRadius * 0.8) {
        cooldown = 0;
        lastKnown = player;
      }
    }
    ArcadeAudio.instance.setHum(nearest < 160 ? 1 - nearest / 160 : 0);
  }

  void _updateCameras(double dt) {
    for (final c in cameras) {
      if (c.empTimer > 0) c.empTimer -= dt;
      if (!c.active) {
        c.detect = 0;
        continue;
      }
      final base = c.def.facing * math.pi / 180;
      final sweep = c.def.sweep * math.pi / 180;
      c.angle = base + math.sin(time * c.def.speed) * sweep;
      final seen =
          !inVent && canSee(c.pos, c.angle, visibilityRange(c.def.range), 26 * math.pi / 180, player);
      if (seen) {
        c.detect = math.min(1, c.detect + dt * 1.1);
        if (alarm) {
          lastKnown = player;
          cooldown = 0;
        }
        if (c.detect >= 1 && !alarm) triggerAlarm('Camera identified you!', player);
      } else {
        c.detect = math.max(0, c.detect - dt * 0.7);
      }
    }
  }

  void _updateLures(double dt) {
    for (final l in activeLures) {
      if (l.t < 1) {
        l.t += dt * 2.6;
        if (l.t >= 1) {
          ArcadeAudio.instance.play(Sfx.lure);
          rings.add(Ring(l.to, 230, Pal.amber, 0.9));
          emitNoise(l.to, 230);
        }
      } else {
        l.life -= dt;
        l.pulse -= dt;
        if (l.pulse <= 0) {
          l.pulse = 0.8;
          rings.add(Ring(l.to, 60, Pal.amber, 0.6));
        }
      }
    }
    activeLures.removeWhere((l) => l.life <= 0);
  }

  void _updateGuard(Guard g, double dt) {
    if (g.isDown) return;

    final halfFov = g.def.fov * math.pi / 360;
    var range = g.def.range * (alarm ? 1.15 : 1.0);
    range = visibilityRange(range);
    final seen = !inVent && canSee(g.pos, g.facing, range, halfFov, player);
    final dist = (player - g.pos).distance;

    // Awareness meter: closer targets are recognised faster.
    if (seen) {
      final closeness = 1 - (dist / math.max(1, range)).clamp(0.0, 1.0);
      final rate = 0.7 + closeness * 2.0;
      g.detect = math.min(1, g.detect + dt * rate * (alarm ? 3 : 1));
      if (g.detect > 0.3) {
        if (g.state == GuardState.patrol) {
          g.state = GuardState.suspicious;
          ArcadeAudio.instance.play(Sfx.ui);
        }
        g.target = player;
        g.lookTimer = 2.5;
      }
      if (g.detect >= 1) {
        if (!alarm) triggerAlarm('A guard spotted you!', player);
        g.state = GuardState.alert;
        g.target = player;
        lastKnown = player;
        cooldown = 0;
      }
    } else if (g.state != GuardState.alert) {
      g.detect = math.max(0, g.detect - dt * 0.25);
    }

    // Bodies lying in the light raise the alarm.
    for (final other in guards) {
      if (!other.isDown || other.discovered) continue;
      if (tileUnder(other.pos) == ':' || tileUnder(other.pos) == 'v') continue;
      if (canSee(g.pos, g.facing, g.def.range * 0.75, halfFov, other.pos)) {
        other.discovered = true;
        triggerAlarm('A body was discovered!', other.pos);
      }
    }

    switch (g.state) {
      case GuardState.patrol:
        _patrol(g, dt);
      case GuardState.suspicious:
        _investigate(g, dt, seen);
      case GuardState.alert:
        _chase(g, dt, seen, dist);
      case GuardState.down:
        break;
    }
  }

  void _patrol(Guard g, double dt) {
    if (g.wait > 0) {
      g.wait -= dt;
      g.facing = wrapAngle(g.facing + math.sin(time * 2.2) * dt * 1.1);
      return;
    }
    if (g.waypoints.length < 2) return;
    final goal = g.waypoints[g.waypoint];
    if (_walk(g, goal, g.def.speed, dt)) {
      g.waypoint = (g.waypoint + 1) % g.waypoints.length;
      g.wait = 0.9;
    }
  }

  void _investigate(Guard g, double dt, bool seen) {
    final goal = g.target;
    if (goal == null) {
      _calm(g);
      return;
    }
    if (seen && g.detect > 0.3) {
      // Stare and creep towards the shape while identifying it.
      final d = goal - g.pos;
      g.facing = turnTowards(g.facing, math.atan2(d.dy, d.dx), dt * 5);
      _walk(g, goal, g.def.speed * 0.4, dt);
      return;
    }
    if (_walk(g, goal, g.def.speed * 1.05, dt)) {
      g.lookTimer -= dt;
      g.facing = wrapAngle(g.facing + dt * 2.4 * (g.lookTimer > 1.2 ? 1 : -1));
      if (g.lookTimer <= 0) _calm(g);
    }
  }

  void _calm(Guard g) {
    g.state = GuardState.patrol;
    g.target = null;
    g.detect = 0;
    g.path = [];
    g.pathGoal = null;
  }

  void _chase(Guard g, double dt, bool seen, double dist) {
    if (seen) {
      final d = player - g.pos;
      g.facing = turnTowards(g.facing, math.atan2(d.dy, d.dx), dt * 7);
      g.fireTimer += dt;
      if (dist < 190 && g.fireTimer > 0.95) {
        g.fireTimer = 0;
        _shootPlayer(g);
      }
      if (dist > 70) _walk(g, player, g.def.speed * 1.55, dt);
      return;
    }
    g.fireTimer = math.max(0, g.fireTimer - dt);
    final goal = g.target ?? lastKnown;
    if (_walk(g, goal, g.def.speed * 1.45, dt)) {
      g.lookTimer -= dt;
      g.facing = wrapAngle(g.facing + dt * 2.8);
      if (g.lookTimer <= 0) {
        g.lookTimer = 1.2;
        // Sweep a random nearby floor tile.
        for (var i = 0; i < 12; i++) {
          final p = lastKnown + Offset((rng.nextDouble() - 0.5) * 280, (rng.nextDouble() - 0.5) * 280);
          if (!isSolid(tileUnder(p))) {
            g.target = tileCenter(p.dx ~/ kTile, p.dy ~/ kTile);
            break;
          }
        }
      }
    }
  }

  /// Steps a guard toward [goal]. Returns true once it cannot get any closer.
  bool _walk(Guard g, Offset goal, double speed, double dt) {
    final goalMoved = g.pathGoal == null || (g.pathGoal! - goal).distance > kTile * 0.6;
    if (goalMoved) {
      g.pathGoal = goal;
      g.path = findPath(g.pos, goal);
    }
    if (g.path.isEmpty) return true;
    final next = g.path.first;
    final d = next - g.pos;
    final dist = d.distance;
    final step = speed * dt;
    if (dist <= step + 1) {
      g.pos = next;
      g.path.removeAt(0);
      if (g.path.isEmpty) {
        g.pathGoal = null;
        return true;
      }
      return false;
    }
    g.pos += d / dist * step;
    g.walkPhase += step * 0.14;
    g.facing = turnTowards(g.facing, math.atan2(d.dy, d.dx), dt * 6);
    return false;
  }

  void _shootPlayer(Guard g) {
    ArcadeAudio.instance.play(Sfx.shot);
    final miss = Offset((rng.nextDouble() - 0.5) * 14, (rng.nextDouble() - 0.5) * 14);
    tracers.add(Tracer(g.pos, player + miss));
    hp -= 20;
    hurtFlash = 0.35;
    shake = 7;
    if (hp <= 0) {
      hp = 0;
      _fail('Agent down. You were gunned down.');
    }
  }

  void triggerAlarm(String why, Offset at) {
    lastKnown = at;
    cooldown = 0;
    if (!alarm) {
      alarm = true;
      alarmCount++;
      lockdown = 40;
      shake = 6;
      ArcadeAudio.instance.play(Sfx.alert);
      ArcadeAudio.instance.setAlarm(true);
    }
    for (final g in guards) {
      if (g.isDown) continue;
      g.state = GuardState.alert;
      g.target = at;
      g.lookTimer = 1.2;
    }
    say('$why HIDE in shadows or vents!', Pal.red, 4);
  }

  void _updateAlarm(double dt) {
    if (!alarm || result != null) return;
    lockdown -= dt;
    final watched = guards.any((g) =>
            !g.isDown &&
            !inVent &&
            canSee(g.pos, g.facing, visibilityRange(g.def.range), g.def.fov * math.pi / 360, player)) ||
        cameras.any((c) =>
            c.active && !inVent && canSee(c.pos, c.angle, visibilityRange(c.def.range), 26 * math.pi / 180, player));
    if (watched) {
      cooldown = 0;
    } else {
      // Hiding cools the alert far faster than merely breaking sight.
      cooldown += dt / (inVent ? 5 : (inShadow ? 7 : 20));
    }
    if (cooldown >= 1) {
      _clearAlarm();
    } else if (lockdown <= 0) {
      lockdown = 0;
      _fail('Facility lockdown. No way out.');
    }
  }

  void _clearAlarm() {
    alarm = false;
    cooldown = 0;
    ArcadeAudio.instance.setAlarm(false);
    for (final g in guards) {
      if (g.isDown) continue;
      g.state = GuardState.suspicious;
      g.detect = 0.2;
      g.lookTimer = 2;
    }
    for (final c in cameras) {
      c.detect = 0;
    }
    say('Alert cooled down. Guards are returning to patrol.', Pal.green);
  }

  void _updateEffects(double dt) {
    for (final r in rings) {
      r.age += dt;
    }
    rings.removeWhere((r) => r.age >= r.duration);
    for (final t in tracers) {
      t.age += dt;
    }
    tracers.removeWhere((t) => t.age > 0.14);
    for (final f in floats) {
      f.age += dt;
    }
    floats.removeWhere((f) => f.age > 1.4);
  }

  // ---- Interaction ---------------------------------------------------------

  ContextAction? get contextAction {
    if (result != null || channel != null) return null;

    // Takedowns take priority: they are time sensitive.
    for (final g in guards) {
      if (g.isDown || g.state == GuardState.alert) continue;
      final d = player - g.pos;
      if (d.distance > 42 || !lineOfSight(player, g.pos)) continue;
      final behind = wrapAngle(math.atan2(d.dy, d.dx) - g.facing).abs() > 1.6;
      if (behind || g.detect < 0.3) {
        return ContextAction(ActionKind.takedown, 'TAKEDOWN', Icons.sports_martial_arts, guard: g);
      }
    }

    ContextAction? best;
    var bestDist = double.infinity;
    final px = player.dx ~/ kTile, py = player.dy ~/ kTile;
    for (var y = py - 1; y <= py + 1; y++) {
      for (var x = px - 1; x <= px + 1; x++) {
        final t = tileAt(x, y);
        final rect = Rect.fromLTWH(x * kTile, y * kTile, kTile, kTile);
        final nearest = Offset(player.dx.clamp(rect.left, rect.right), player.dy.clamp(rect.top, rect.bottom));
        final d = (player - nearest).distance;
        if (d > kPlayerRadius + 12 || d >= bestDist) continue;
        ContextAction? a;
        if (t == 'D') {
          a = ContextAction(ActionKind.pickDoor, 'PICK LOCK', Icons.lock_open, tx: x, ty: y);
        } else if (t == r'$') {
          a = ContextAction(ActionKind.crackSafe, 'CRACK SAFE', Icons.enhanced_encryption, tx: x, ty: y);
        } else if (t == '1' || t == '2' || t == '3') {
          if (!terminalHacked(int.parse(t))) {
            a = ContextAction(ActionKind.hack, 'HACK TERMINAL', Icons.terminal, tx: x, ty: y);
          }
        } else if (t == 'I' || t == 'b') {
          a = ContextAction(ActionKind.intel, 'EXTRACT INTEL', Icons.folder_special, tx: x, ty: y);
        }
        if (a != null) {
          best = a;
          bestDist = d;
        }
      }
    }
    return best;
  }

  final Set<int> hackedGroups = {};

  bool terminalHacked(int group) => hackedGroups.contains(group);

  /// Handles actions that resolve inside the world. Mini-game actions are
  /// handled by the UI, which calls [completeAction] or [failAction].
  void performInstant(ContextAction a) {
    if (a.kind == ActionKind.takedown && a.guard != null) {
      final g = a.guard!;
      g.state = GuardState.down;
      g.detect = 0;
      takedowns++;
      shake = 4;
      ArcadeAudio.instance.play(Sfx.takedown);
      floats.add(FloatText('TAKEDOWN', g.pos, Pal.green));
    } else if (a.kind == ActionKind.intel) {
      channel = a;
      channelProgress = 0;
      ArcadeAudio.instance.play(Sfx.click);
    }
  }

  void completeAction(ContextAction a) {
    switch (a.kind) {
      case ActionKind.pickDoor:
        grid[a.ty][a.tx] = '.';
        // Guard routes may now be shorter.
        for (final g in guards) {
          g.pathGoal = null;
        }
        floats.add(FloatText('UNLOCKED', tileCenter(a.tx, a.ty), Pal.green));
        say('Door unlocked.', Pal.green);
      case ActionKind.crackSafe:
        _collect(a.tx, a.ty);
      case ActionKind.hack:
        final group = int.parse(tileAt(a.tx, a.ty));
        hackedGroups.add(group);
        for (final l in lasers) {
          if (l.def.group == group) l.hacked = true;
        }
        for (final c in cameras) {
          if (c.def.group == group) c.hacked = true;
        }
        floats.add(FloatText('SYSTEM OFFLINE', tileCenter(a.tx, a.ty), Pal.cyan));
        say('Security zone $group is offline.', Pal.cyan);
      case ActionKind.takedown:
      case ActionKind.intel:
        performInstant(a);
    }
  }

  void failAction(ContextAction a) {
    triggerAlarm(a.kind == ActionKind.hack ? 'Intrusion traced!' : 'The pick snapped loudly!', player);
  }

  void _collect(int x, int y) {
    final t = tileAt(x, y);
    if (t == 'b') {
      gotBonus++;
      grid[y][x] = '.';
      floats.add(FloatText('BONUS +\$250', tileCenter(x, y), Pal.amber));
    } else {
      gotRequired++;
      grid[y][x] = '.';
      floats.add(FloatText('INTEL SECURED', tileCenter(x, y), Pal.green));
    }
    ArcadeAudio.instance.play(Sfx.chime);
    if (objectivesDone) say('All primary intel secured. Get to the extraction zone!', Pal.green, 5);
  }

  void toggleSneak() {
    sneaking = !sneaking;
    ArcadeAudio.instance.play(Sfx.ui);
  }

  void cycleGadget() {
    gadget = gadget == Gadget.lure ? Gadget.emp : Gadget.lure;
    ArcadeAudio.instance.play(Sfx.ui);
  }

  void useGadget() {
    if (result != null) return;
    if (gadget == Gadget.lure) {
      if (lures <= 0) {
        say('Out of noise lures.', Pal.amber, 1.5);
        return;
      }
      lures--;
      final len = math.max(0.0, rayLength(player, facing, 190) - 10);
      final to = player + Offset(math.cos(facing), math.sin(facing)) * len;
      activeLures.add(Lure(player, to));
      ArcadeAudio.instance.play(Sfx.click);
    } else {
      if (emps <= 0) {
        say('No EMP charges left.', Pal.amber, 1.5);
        return;
      }
      emps--;
      const radius = 210.0;
      final duration = 6.0 + profile.level(Upgrade.emp);
      for (final c in cameras) {
        if ((c.pos - player).distance < radius) c.empTimer = duration;
      }
      for (final l in lasers) {
        if (l.distanceTo(player) < radius) l.empTimer = duration;
      }
      rings.add(Ring(player, radius, Pal.violet, 0.8));
      shake = 5;
      ArcadeAudio.instance.play(Sfx.emp);
      say('EMP: nearby electronics dark for ${duration.round()}s.', Pal.violet, 2.5);
    }
  }

  // ---- Win / lose ----------------------------------------------------------

  void _checkExit() {
    if (result != null || tileUnder(player) != 'X') return;
    if (!objectivesDone) {
      if (exitHintTimer <= 0) {
        exitHintTimer = 3;
        say('Extraction denied: primary intel still missing.', Pal.amber);
      }
      return;
    }
    if (alarm) {
      if (exitHintTimer <= 0) {
        exitHintTimer = 3;
        say('Too hot to extract! Lose the alert first.', Pal.red);
      }
      return;
    }
    var score = 100;
    score -= alarmCount * 25;
    if (time > mission.parTime) score -= 10;
    if (time > mission.parTime * 1.6) score -= 15;
    if (gotBonus < bonusIntel) score -= 10;
    if (hp < 100) score -= 5;
    final rank = score >= 95 ? 'S' : (score >= 75 ? 'A' : (score >= 50 ? 'B' : 'C'));
    const bonus = {'S': 1000, 'A': 600, 'B': 300, 'C': 0};
    final cash = mission.reward + bonus[rank]! + gotBonus * 250;
    result = MissionResult(
      success: true,
      rank: rank,
      time: time,
      cash: cash,
      alarms: alarmCount,
      intel: gotRequired + gotBonus,
      intelTotal: requiredIntel + bonusIntel,
      takedowns: takedowns,
      reason: 'Extraction complete.',
    );
    ArcadeAudio.instance.stopLoops();
    ArcadeAudio.instance.play(Sfx.fanfare);
  }

  void _fail(String reason) {
    result = MissionResult(
      success: false,
      rank: '-',
      time: time,
      cash: 0,
      alarms: alarmCount,
      intel: gotRequired + gotBonus,
      intelTotal: requiredIntel + bonusIntel,
      takedowns: takedowns,
      reason: reason,
    );
    ArcadeAudio.instance.stopLoops();
    ArcadeAudio.instance.play(Sfx.fail);
  }
}

// ============================================================================
// 7. WORLD PAINTER & MINIMAP
// ============================================================================

class FrameNotifier extends ChangeNotifier {
  void ping() => notifyListeners();
}

class GamePainter extends CustomPainter {
  GamePainter(this.world, Listenable repaint) : super(repaint: repaint);

  final GameWorld world;
  final Paint _p = Paint();

  Paint _fill(Color c) => _p
    ..shader = null
    ..style = PaintingStyle.fill
    ..color = c;

  Paint _stroke(Color c, double w) => _p
    ..shader = null
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..color = c;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, _fill(Pal.bg));
    // Show roughly nine tiles vertically on any screen.
    final zoom = (size.height / (kTile * 9.2)).clamp(0.6, 3.0);
    final viewW = size.width / zoom;
    final viewH = size.height / zoom;
    final worldW = world.cols * kTile;
    final worldH = world.rows * kTile;

    double clampAxis(double c, double view, double total) {
      const margin = 150.0;
      if (total + margin * 2 <= view) return total / 2;
      return c.clamp(view / 2 - margin, total - view / 2 + margin);
    }

    final cam = Offset(clampAxis(world.camera.dx, viewW, worldW), clampAxis(world.camera.dy, viewH, worldH));
    final jitter = world.profile.screenShake && world.shake > 0
        ? Offset(math.sin(world.time * 90), math.cos(world.time * 77)) * world.shake
        : Offset.zero;

    canvas.save();
    canvas.translate(size.width / 2 + jitter.dx, size.height / 2 + jitter.dy);
    canvas.scale(zoom);
    canvas.translate(-cam.dx, -cam.dy);

    final visible = Rect.fromCenter(center: cam, width: viewW + kTile * 2, height: viewH + kTile * 2);
    _paintTiles(canvas, visible);
    _paintCones(canvas);
    _paintLasers(canvas);
    _paintLures(canvas);
    for (final g in world.guards.where((g) => g.isDown)) {
      _paintBody(canvas, g);
    }
    for (final g in world.guards.where((g) => !g.isDown)) {
      _paintGuard(canvas, g);
    }
    for (final c in world.cameras) {
      _paintCamera(canvas, c);
    }
    _paintPlayer(canvas);
    _paintEffects(canvas);
    canvas.restore();

    _paintOverlay(canvas, size);
  }

  void _paintTiles(Canvas canvas, Rect visible) {
    final x0 = math.max(0, visible.left ~/ kTile);
    final x1 = math.min(world.cols - 1, visible.right ~/ kTile);
    final y0 = math.max(0, visible.top ~/ kTile);
    final y1 = math.min(world.rows - 1, visible.bottom ~/ kTile);
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        final t = world.grid[y][x];
        final r = Rect.fromLTWH(x * kTile, y * kTile, kTile, kTile);
        if (t == '#') {
          canvas.drawRect(r, _fill(Pal.wall));
          if (world.tileAt(x, y + 1) != '#') {
            canvas.drawRect(Rect.fromLTWH(r.left, r.bottom - 9, kTile, 9), _fill(const Color(0xFF263545)));
          }
          canvas.drawRect(Rect.fromLTWH(r.left, r.top, kTile, 3), _fill(Pal.wallTop));
          canvas.drawRect(r.deflate(0.5), _stroke(const Color(0xFF2C3D50), 1));
          continue;
        }
        canvas.drawRect(r, _fill((x + y).isEven ? Pal.floor : Pal.floorAlt));
        canvas.drawRect(r.deflate(0.5), _stroke(const Color(0x14FFFFFF), 1));
        switch (t) {
          case ':':
            _paintShadow(canvas, r);
          case 'v':
            _paintVent(canvas, r);
          case 'D':
            _paintDoor(canvas, x, y, r);
          case 'c':
            _paintCrate(canvas, r);
          case r'$':
            _paintSafe(canvas, r);
          case 'I':
            _paintIntel(canvas, r, Pal.green);
          case 'b':
            _paintIntel(canvas, r, Pal.amber);
          case '1' || '2' || '3':
            _paintTerminal(canvas, r, int.parse(t));
          case 'X':
            break; // Drawn after all floor tiles so it can overlap them.
          case 'H':
            canvas.drawRect(r.deflate(2), _fill(const Color(0x33FFC53D)));
        }
      }
    }
    for (var y = math.max(0, y0 - 2); y <= math.min(world.rows - 1, y1 + 2); y++) {
      for (var x = math.max(0, x0 - 2); x <= math.min(world.cols - 1, x1 + 2); x++) {
        if (world.grid[y][x] == 'X') _paintExit(canvas, tileCenter(x, y));
      }
    }
  }

  void _paintShadow(Canvas canvas, Rect r) {
    canvas.drawRect(r, _fill(const Color(0xB0000208)));
    final paint = _stroke(const Color(0x2235E0FF), 1);
    canvas.drawLine(r.bottomLeft + const Offset(4, -14), r.bottomLeft + const Offset(14, -4), paint);
    canvas.drawLine(r.topRight + const Offset(-14, 4), r.topRight + const Offset(-4, 14), paint);
  }

  void _paintVent(Canvas canvas, Rect r) {
    final inner = r.deflate(5);
    canvas.drawRRect(RRect.fromRectAndRadius(inner, const Radius.circular(4)), _fill(const Color(0xFF05090D)));
    for (var i = 1; i < 5; i++) {
      final y = inner.top + i * inner.height / 5;
      canvas.drawLine(Offset(inner.left + 3, y), Offset(inner.right - 3, y), _stroke(const Color(0xFF6C8CA6), 2));
    }
    canvas.drawRRect(RRect.fromRectAndRadius(inner, const Radius.circular(4)), _stroke(Pal.cyan.withValues(alpha: 0.5), 1.5));
  }

  void _paintDoor(Canvas canvas, int x, int y, Rect r) {
    // Orient the door panel to span between its neighbouring walls.
    final horizontal = world.tileAt(x - 1, y) == '#' && world.tileAt(x + 1, y) == '#';
    final panel = horizontal
        ? Rect.fromCenter(center: r.center, width: kTile, height: 16)
        : Rect.fromCenter(center: r.center, width: 16, height: kTile);
    canvas.drawRect(panel, _fill(const Color(0xFF8A5A2B)));
    canvas.drawRect(panel.deflate(2), _stroke(Pal.brass, 1.5));
    canvas.drawCircle(r.center, 5, _fill(Pal.red));
    canvas.drawCircle(r.center, 2, _fill(Colors.black));
  }

  void _paintCrate(Canvas canvas, Rect r) {
    final box = r.deflate(2);
    canvas.drawRect(box.shift(const Offset(3, 4)), _fill(const Color(0x66000000)));
    canvas.drawRect(box, _fill(const Color(0xFF6B5433)));
    canvas.drawRect(box.deflate(3), _stroke(const Color(0xFF9C7D4C), 2.5));
    canvas.drawLine(box.topLeft + const Offset(4, 4), box.bottomRight - const Offset(4, 4), _stroke(const Color(0xFF9C7D4C), 2.5));
  }

  void _paintSafe(Canvas canvas, Rect r) {
    final box = RRect.fromRectAndRadius(r.deflate(3), const Radius.circular(5));
    canvas.drawRRect(box, _fill(const Color(0xFF55616E)));
    canvas.drawRRect(box, _stroke(Pal.brass, 2));
    canvas.drawCircle(r.center, 9, _fill(const Color(0xFF232B33)));
    canvas.drawCircle(r.center, 9, _stroke(Pal.brass, 2));
    final a = world.time * 0.8;
    for (var i = 0; i < 3; i++) {
      final d = Offset(math.cos(a + i * 2.1), math.sin(a + i * 2.1)) * 8;
      canvas.drawLine(r.center, r.center + d, _stroke(Pal.brass, 1.5));
    }
  }

  void _paintIntel(Canvas canvas, Rect r, Color color) {
    final pulse = 0.5 + 0.5 * math.sin(world.time * 4);
    canvas.drawCircle(r.center, 13 + pulse * 5, _fill(color.withValues(alpha: 0.18)));
    final doc = Rect.fromCenter(center: r.center, width: 16, height: 20);
    canvas.drawRect(doc, _fill(color));
    for (var i = 0; i < 4; i++) {
      canvas.drawLine(doc.topLeft + Offset(3, 4.0 + i * 4), doc.topRight + Offset(-3, 4.0 + i * 4), _stroke(Pal.bg, 1.5));
    }
  }

  void _paintTerminal(Canvas canvas, Rect r, int group) {
    final off = world.terminalHacked(group);
    final glow = off ? Pal.green : Pal.cyan;
    canvas.drawRect(r.deflate(3), _fill(const Color(0xFF263442)));
    final screen = Rect.fromLTWH(r.left + 7, r.top + 6, kTile - 14, 18);
    canvas.drawRect(screen, _fill(glow.withValues(alpha: 0.25 + 0.1 * math.sin(world.time * 6))));
    canvas.drawRect(screen, _stroke(glow, 1.5));
    _text(canvas, off ? 'OK' : 'S$group', screen.center, 10, glow);
    for (var i = 0; i < 4; i++) {
      canvas.drawRect(Rect.fromLTWH(r.left + 8 + i * 7, r.bottom - 11, 4, 4), _fill(Pal.dim));
    }
  }

  void _paintExit(Canvas canvas, Offset c) {
    final ready = world.objectivesDone;
    final color = ready ? Pal.green : Pal.amber;
    final pulse = 0.5 + 0.5 * math.sin(world.time * 3);
    canvas.drawCircle(c, 30 + pulse * 6, _fill(color.withValues(alpha: 0.12)));
    canvas.drawCircle(c, 28, _stroke(color, 2.5));
    // Helicopter fuselage and spinning rotor.
    canvas.drawOval(Rect.fromCenter(center: c, width: 34, height: 18), _fill(const Color(0xFF2F4636)));
    canvas.drawLine(c + const Offset(-16, 0), c + const Offset(-32, 0), _stroke(const Color(0xFF2F4636), 5));
    canvas.drawCircle(c + const Offset(9, 0), 5, _fill(Pal.cyan.withValues(alpha: 0.7)));
    final a = world.time * (ready ? 16 : 3);
    for (var i = 0; i < 2; i++) {
      final d = Offset(math.cos(a + i * math.pi / 2), math.sin(a + i * math.pi / 2)) * 26;
      canvas.drawLine(c - d, c + d, _stroke(const Color(0xAAE6F4FF), 2));
    }
    _text(canvas, 'EXTRACT', c + const Offset(0, 40), 10, color);
  }

  Path _conePath(Offset origin, double angle, double halfFov, double range) {
    const rays = 28;
    final path = Path()..moveTo(origin.dx, origin.dy);
    for (var i = 0; i <= rays; i++) {
      final a = angle - halfFov + (halfFov * 2) * i / rays;
      final len = world.rayLength(origin, a, range);
      path.lineTo(origin.dx + math.cos(a) * len, origin.dy + math.sin(a) * len);
    }
    return path..close();
  }

  void _cone(Canvas canvas, Offset origin, double angle, double halfFov, double range, Color color) {
    final path = _conePath(origin, angle, halfFov, range);
    _p
      ..style = PaintingStyle.fill
      ..color = Colors.white
      ..shader = RadialGradient(colors: [color.withValues(alpha: 0.42), color.withValues(alpha: 0.08)])
          .createShader(Rect.fromCircle(center: origin, radius: range));
    canvas.drawPath(path, _p);
    canvas.drawPath(path, _stroke(color.withValues(alpha: 0.45), 1));
  }

  void _paintCones(Canvas canvas) {
    if (!world.profile.showCones) return;
    for (final g in world.guards) {
      if (g.isDown) continue;
      final color = switch (g.state) {
        GuardState.alert => Pal.red,
        GuardState.suspicious => Pal.amber,
        _ => Pal.green,
      };
      _cone(canvas, g.pos, g.facing, g.def.fov * math.pi / 360, g.def.range * (world.alarm ? 1.15 : 1), color);
    }
    for (final c in world.cameras) {
      if (!c.active) continue;
      final color = world.alarm ? Pal.red : (c.detect > 0 ? Pal.amber : Pal.cyan);
      _cone(canvas, c.pos, c.angle, 26 * math.pi / 180, c.def.range, color);
    }
  }

  void _paintLasers(Canvas canvas) {
    for (final l in world.lasers) {
      final horizontal = l.a.dy == l.b.dy;
      for (final end in [l.a, l.b]) {
        final box = Rect.fromCenter(center: end, width: horizontal ? 6 : 12, height: horizontal ? 12 : 6);
        canvas.drawRect(box, _fill(const Color(0xFF8899AA)));
      }
      if (l.active) {
        final flicker = 0.8 + 0.2 * math.sin(world.time * 40);
        canvas.drawLine(l.a, l.b, _stroke(Pal.red.withValues(alpha: 0.25 * flicker), 10));
        canvas.drawLine(l.a, l.b, _stroke(Pal.red.withValues(alpha: flicker), 3));
        canvas.drawLine(l.a, l.b, _stroke(const Color(0xCCFFFFFF), 1));
      } else {
        // Faint guide line so timed beams can be anticipated.
        canvas.drawLine(l.a, l.b, _stroke(Pal.red.withValues(alpha: l.hacked ? 0.05 : 0.18), 1));
      }
    }
  }

  void _paintLures(Canvas canvas) {
    for (final l in world.activeLures) {
      final lift = math.sin(l.t.clamp(0.0, 1.0) * math.pi) * 18;
      final p = l.pos - Offset(0, lift);
      canvas.drawCircle(p, 5, _fill(Pal.amber));
      canvas.drawCircle(p, 2, _fill(Pal.red));
    }
  }

   void _paintAgentBody(Canvas canvas, Offset pos, double facing, double phase, Color suit, Color trim, {bool isPlayer = false}) {
    final scale = isPlayer ? 1.22 : 1.18;
    canvas.drawOval(Rect.fromCenter(center: pos + const Offset(2, 6), width: 34, height: 28), _fill(const Color(0x88000000)));
    canvas.save();
    canvas.translate(pos.dx, pos.dy);
    canvas.rotate(facing);
    canvas.scale(scale, scale);

    if (isPlayer) {
      canvas.drawCircle(Offset.zero, 16, _fill(trim.withValues(alpha: 0.14)));
    }

    // Boots.
    final swing = math.sin(phase) * 5;
    canvas.drawOval(Rect.fromCenter(center: Offset(swing, -7.5), width: 12, height: 7), _fill(const Color(0xFF090D12)));
    canvas.drawOval(Rect.fromCenter(center: Offset(-swing, 7.5), width: 12, height: 7), _fill(const Color(0xFF090D12)));

    // Torso.
    final torso = RRect.fromRectAndRadius(Rect.fromCenter(center: const Offset(-1, 0), width: 17, height: 26), const Radius.circular(8.5));
    canvas.drawRRect(torso, _fill(suit));
    canvas.drawRRect(torso, _stroke(trim, 1.8));

    // Shoulder pads with dark separation outline.
    final padColor = Color.lerp(suit, trim, 0.25)!;
    final leftPad = RRect.fromRectAndRadius(Rect.fromCenter(center: const Offset(-1.5, -11), width: 11, height: 6.5), const Radius.circular(3.2));
    final rightPad = RRect.fromRectAndRadius(Rect.fromCenter(center: const Offset(-1.5, 11), width: 11, height: 6.5), const Radius.circular(3.2));
    canvas.drawRRect(leftPad, _fill(padColor));
    canvas.drawRRect(leftPad, _stroke(const Color(0xFF0A0F14), 1.2));
    canvas.drawRRect(rightPad, _fill(padColor));
    canvas.drawRRect(rightPad, _stroke(const Color(0xFF0A0F14), 1.2));

    // Chest harness lines.
    canvas.drawLine(const Offset(-4, -6), const Offset(3, -6), _stroke(const Color(0xFF0A0F14), 1.4));
    canvas.drawLine(const Offset(-4, 6), const Offset(3, 6), _stroke(const Color(0xFF0A0F14), 1.4));

    if (isPlayer) {
      // Tactical pistol stance (left arm tucked, right arm extended forward).
      canvas.drawLine(const Offset(-1, -11), Offset(6 + swing * 0.2, -9), _stroke(suit, 4.5));
      canvas.drawLine(const Offset(-1, -11), Offset(6 + swing * 0.2, -9), _stroke(trim, 1.0));
      canvas.drawLine(const Offset(0, 10), const Offset(11, 3.5), _stroke(suit, 4.5));
      canvas.drawLine(const Offset(0, 10), const Offset(11, 3.5), _stroke(trim, 1.0));
      // Suppressed pistol.
      canvas.drawRect(const Rect.fromLTWH(9, 1.5, 9, 3.8), _fill(const Color(0xFF1A222B)));
      canvas.drawRect(const Rect.fromLTWH(9, 1.5, 9, 3.8), _stroke(trim, 0.9));
      canvas.drawRect(const Rect.fromLTWH(18, 2.0, 6.5, 2.8), _fill(const Color(0xFF2B3948)));
      canvas.drawRect(const Rect.fromLTWH(18, 2.0, 6.5, 2.8), _stroke(trim.withValues(alpha: 0.7), 0.7));
    } else {
      // Guard two-handed rifle stance.
      canvas.drawLine(const Offset(0, -10.5), const Offset(12, -3.5), _stroke(suit, 4.5));
      canvas.drawLine(const Offset(0, 10.5), const Offset(13, 2.5), _stroke(suit, 4.5));
      // Assault rifle silhouette.
      canvas.drawRect(const Rect.fromLTWH(4, -2.5, 23, 4.5), _fill(const Color(0xFF0D131A)));
      canvas.drawRect(const Rect.fromLTWH(4, -2.5, 23, 4.5), _stroke(trim.withValues(alpha: 0.65), 0.9));
      canvas.drawRect(const Rect.fromLTWH(11, -3.5, 5, 6.5), _fill(const Color(0xFF1E2936)));
    }

    // Head with dark contour + trim rim.
    canvas.drawCircle(const Offset(0.5, 0), 7.8, _fill(const Color(0xFF0D131A)));
    canvas.drawCircle(const Offset(0.5, 0), 7.8, _stroke(trim, 1.5));
    canvas.restore();
  }

  void _paintGuard(Canvas canvas, Guard g) {
    final trim = switch (g.state) {
      GuardState.alert => Pal.red,
      GuardState.suspicious => Pal.amber,
      _ => const Color(0xFF8CA4BE),
    };
    _paintAgentBody(canvas, g.pos, g.facing, g.walkPhase, const Color(0xFF263854), trim);
    if (g.detect > 0.02 || g.state == GuardState.alert) {
      final color = g.state == GuardState.alert || g.detect >= 1 ? Pal.red : Pal.amber;
      final at = g.pos - const Offset(0, 30);
      canvas.drawCircle(at, 10, _fill(const Color(0xCC000000)));
      final amount = g.state == GuardState.alert ? 1.0 : g.detect;
      _p
        ..shader = null
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = color;
      canvas.drawArc(Rect.fromCircle(center: at, radius: 10), -math.pi / 2, math.pi * 2 * amount, false, _p);
      _text(canvas, g.state == GuardState.alert ? '!' : '?', at, 13, color);
    }
  }

  void _paintBody(Canvas canvas, Guard g) {
    canvas.save();
    canvas.translate(g.pos.dx, g.pos.dy);
    canvas.rotate(g.facing);
    final torso = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 30, height: 16), const Radius.circular(8));
    canvas.drawRRect(torso, _fill(const Color(0xFF24324A)));
    canvas.drawRRect(torso, _stroke(const Color(0xFF566D8A), 1.2));
    canvas.drawCircle(const Offset(19, 0), 7.5, _fill(const Color(0xFF131A26)));
    canvas.restore();
    _text(canvas, 'z z', g.pos - Offset(0, 18 + math.sin(world.time * 2) * 3), 10, Pal.dim);
  }

  void _paintCamera(Canvas canvas, SecCamera c) {
    canvas.drawCircle(c.pos, 9, _fill(const Color(0xFF1A222B)));
    canvas.save();
    canvas.translate(c.pos.dx, c.pos.dy);
    canvas.rotate(c.angle);
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(-6, -6, 18, 12), const Radius.circular(3)),
      _fill(const Color(0xFFB9C7D4)),
    );
    canvas.drawCircle(const Offset(12, 0), 3.5, _fill(c.active ? Pal.red : Colors.black));
    canvas.restore();
    if (!c.active && !c.hacked) _text(canvas, 'EMP', c.pos - const Offset(0, 16), 9, Pal.violet);
    if (c.active && c.detect > 0) {
      canvas.drawRect(Rect.fromLTWH(c.pos.dx - 14, c.pos.dy - 20, 28 * c.detect, 4), _fill(Pal.amber));
    }
  }

  void _paintPlayer(Canvas canvas) {
    final p = world.player;
    if (world.inVent) {
      canvas.drawCircle(p, 15, _stroke(Pal.cyan.withValues(alpha: 0.8), 1.5));
    }
    final alpha = world.inVent ? 0.35 : (world.inShadow ? 0.72 : 1.0);
    _paintAgentBody(
      canvas,
      p,
      world.facing,
      world.walkPhase,
      const Color(0xFF1D2C3E).withValues(alpha: alpha),
      Pal.cyan.withValues(alpha: alpha),
      isPlayer: true,
    );
    // Crisp NVG lenses on the helmet.
    final f = Offset(math.cos(world.facing), math.sin(world.facing));
    final side = Offset(-f.dy, f.dx);
    final leftEye = p + f * 8.5 + side * 3.6;
    final rightEye = p + f * 8.5 - side * 3.6;
    canvas.drawCircle(leftEye, 4.4, _fill(Pal.green.withValues(alpha: 0.32)));
    canvas.drawCircle(rightEye, 4.4, _fill(Pal.green.withValues(alpha: 0.32)));
    canvas.drawCircle(leftEye, 2.3, _fill(Pal.green));
    canvas.drawCircle(rightEye, 2.3, _fill(Pal.green));
    if (world.sneaking) _text(canvas, 'SILENT', p + const Offset(0, 26), 8, Pal.cyan.withValues(alpha: 0.85));
    if (world.channel != null) {
      final bar = Rect.fromLTWH(p.dx - 24, p.dy - 32, 48, 6);
      canvas.drawRect(bar, _fill(const Color(0xCC000000)));
      canvas.drawRect(Rect.fromLTWH(bar.left, bar.top, 48 * world.channelProgress, 6), _fill(Pal.green));
    }
  }

  void _paintPlayer(Canvas canvas) {
    final p = world.player;
    if (world.inVent) {
      canvas.drawCircle(p, 14, _stroke(Pal.cyan.withValues(alpha: 0.8), 1.5));
    }
    final alpha = world.inVent ? 0.35 : (world.inShadow ? 0.72 : 1.0);
    _paintAgentBody(
      canvas,
      p,
      world.facing,
      world.walkPhase,
      const Color(0xFF1F2D3D).withValues(alpha: alpha),
      Pal.cyan.withValues(alpha: alpha),
      isPlayer: true,
    );
    // Night-vision goggles with subtle glow.
    final f = Offset(math.cos(world.facing), math.sin(world.facing));
    final side = Offset(-f.dy, f.dx);
    final leftEye = p + f * 7.5 + side * 3.2;
    final rightEye = p + f * 7.5 - side * 3.2;
    canvas.drawCircle(leftEye, 4.2, _fill(Pal.green.withValues(alpha: 0.35)));
    canvas.drawCircle(rightEye, 4.2, _fill(Pal.green.withValues(alpha: 0.35)));
    canvas.drawCircle(leftEye, 2.3, _fill(Pal.green));
    canvas.drawCircle(rightEye, 2.3, _fill(Pal.green));
    if (world.sneaking) _text(canvas, 'SILENT', p + const Offset(0, 24), 8, Pal.cyan.withValues(alpha: 0.85));
    if (world.channel != null) {
      final bar = Rect.fromLTWH(p.dx - 24, p.dy - 30, 48, 6);
      canvas.drawRect(bar, _fill(const Color(0xCC000000)));
      canvas.drawRect(Rect.fromLTWH(bar.left, bar.top, 48 * world.channelProgress, 6), _fill(Pal.green));
    }
  }

  void _paintEffects(Canvas canvas) {
    for (final r in world.rings) {
      final k = r.age / r.duration;
      canvas.drawCircle(r.pos, r.maxRadius * k, _stroke(r.color.withValues(alpha: (1 - k) * 0.5), 2));
    }
    for (final t in world.tracers) {
      canvas.drawLine(t.a, t.b, _stroke(const Color(0xFFFFE08A), 2.5));
      canvas.drawCircle(t.a + (t.b - t.a) * 0.08, 6, _fill(const Color(0xCCFFB020)));
    }
    for (final f in world.floats) {
      _text(canvas, f.text, f.pos - Offset(0, 20 + f.age * 24), 12, f.color);
    }
  }

  void _paintOverlay(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    _p
      ..style = PaintingStyle.fill
      ..color = Colors.white
      ..shader = const RadialGradient(colors: [Color(0x00000000), Color(0x99000000)], stops: [0.55, 1], radius: 0.9)
          .createShader(rect);
    canvas.drawRect(rect, _p);
    if (world.alarm) {
      final pulse = 0.5 + 0.5 * math.sin(world.time * 7);
      canvas.drawRect(rect, _fill(Pal.red.withValues(alpha: 0.05 + 0.13 * pulse)));
      canvas.drawRect(rect.deflate(3), _stroke(Pal.red.withValues(alpha: 0.4 + 0.5 * pulse), 6));
    }
    if (world.hurtFlash > 0) {
      canvas.drawRect(rect, _fill(Pal.red.withValues(alpha: world.hurtFlash)));
    }
  }

  void _text(Canvas canvas, String text, Offset center, double size, Color color) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: tStyle(size, color, FontWeight.w900, 0.5)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
    tp.dispose();
  }

  @override
  bool shouldRepaint(covariant GamePainter oldDelegate) => oldDelegate.world != world;
}

class MiniMapPainter extends CustomPainter {
  MiniMapPainter(this.world, Listenable repaint) : super(repaint: repaint);
  final GameWorld world;

  @override
  void paint(Canvas canvas, Size size) {
    final s = math.min(size.width / world.cols, size.height / world.rows);
    canvas.translate((size.width - world.cols * s) / 2, (size.height - world.rows * s) / 2);
    final paint = Paint();
    for (var y = 0; y < world.rows; y++) {
      for (var x = 0; x < world.cols; x++) {
        final t = world.grid[y][x];
        final color = switch (t) {
          '#' => Pal.wallTop,
          'D' => Pal.brass,
          'I' || r'$' => Pal.green,
          'b' => Pal.amber,
          '1' || '2' || '3' => Pal.cyan,
          'X' => world.objectivesDone ? Pal.green : Pal.violet,
          _ => null,
        };
        if (color == null) continue;
        canvas.drawRect(Rect.fromLTWH(x * s, y * s, s + 0.3, s + 0.3), paint..color = color.withValues(alpha: 0.85));
      }
    }
    Offset toMap(Offset p) => Offset(p.dx / kTile * s, p.dy / kTile * s);
    for (final g in world.guards) {
      if (!g.isDown) canvas.drawCircle(toMap(g.pos), 2.4, paint..color = Pal.red);
    }
    canvas.drawCircle(toMap(world.player), 3, paint..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant MiniMapPainter oldDelegate) => oldDelegate.world != world;
}

// ============================================================================
// 8. GAME SCREEN, HUD & TOUCH CONTROLS
// ============================================================================

class GameScreen extends StatefulWidget {
  const GameScreen({
    super.key,
    required this.missionIndex,
    required this.profile,
    required this.onExit,
    required this.onRestart,
    required this.onNext,
  });

  final int missionIndex;
  final Profile profile;
  final VoidCallback onExit;
  final VoidCallback onRestart;
  final VoidCallback onNext;

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final GameWorld world = GameWorld(kMissions[widget.missionIndex], widget.profile);
  final FrameNotifier frame = FrameNotifier();
  final FrameNotifier hud = FrameNotifier();
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  double _hudClock = 0;
  bool briefing = true;
  bool paused = false;
  bool recorded = false;
  ContextAction? miniGame;

  bool get frozen => briefing || paused || miniGame != null || world.result != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = createTicker(_tick)..start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !frozen) _setPaused(true);
    if (state != AppLifecycleState.resumed) ArcadeAudio.instance.stopLoops();
  }

  void _tick(Duration elapsed) {
    final dt = math.min(0.05, (elapsed - _last).inMicroseconds / 1e6);
    _last = elapsed;
    if (!frozen) {
      world.update(dt);
      frame.ping();
      _hudClock += dt;
      if (_hudClock > 0.08) {
        _hudClock = 0;
        hud.ping();
      }
      if (world.result != null) _finish();
    }
  }

  void _finish() {
    if (recorded) return;
    recorded = true;
    widget.profile.record(widget.missionIndex, world.result!);
    setState(() {});
  }

  void _setPaused(bool value) {
    if (world.result != null || briefing || miniGame != null) return;
    setState(() {
      paused = value;
      world.input = Offset.zero;
    });
    if (value) {
      ArcadeAudio.instance.stopLoops();
    } else {
      ArcadeAudio.instance.setAlarm(world.alarm);
    }
  }

  void _onAction() {
    if (frozen) return;
    final a = world.contextAction;
    if (a == null) return;
    if (a.kind == ActionKind.takedown || a.kind == ActionKind.intel) {
      world.performInstant(a);
      hud.ping();
    } else {
      ArcadeAudio.instance.stopLoops();
      ArcadeAudio.instance.play(Sfx.click);
      setState(() {
        world.input = Offset.zero;
        miniGame = a;
      });
    }
  }

  void _miniGameDone(bool? success) {
    final a = miniGame;
    if (a == null) return;
    setState(() => miniGame = null);
    if (success == true) {
      world.completeAction(a);
      ArcadeAudio.instance.play(Sfx.chime);
    } else if (success == false) {
      world.failAction(a);
    }
    ArcadeAudio.instance.setAlarm(world.alarm);
    hud.ping();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    frame.dispose();
    hud.dispose();
    ArcadeAudio.instance.stopLoops();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    final screen = MediaQuery.sizeOf(context);
    final ui = (screen.height / 390).clamp(0.8, 1.7);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (miniGame != null) {
          _miniGameDone(null);
        } else if (briefing || world.result != null) {
          widget.onExit();
        } else {
          _setPaused(!paused);
        }
      },
      child: Stack(
        children: [
          Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: GamePainter(world, frame)))),
          Positioned(
            left: 0,
            bottom: 0,
            width: screen.width * 0.45,
            height: screen.height * 0.72,
            child: VirtualJoystick(
              scale: ui * widget.profile.joystickScale,
              enabled: !frozen,
              onChanged: (v) => world.input = v,
            ),
          ),
          Positioned(left: 12 + pad.left, top: 8 + pad.top, child: _scaled(ui, Alignment.topLeft, _statusPanel())),
          Positioned(
            top: 8 + pad.top,
            left: 0,
            right: 0,
            child: IgnorePointer(child: Center(child: _scaled(ui, Alignment.topCenter, _alertPanel()))),
          ),
          Positioned(right: 12 + pad.right, top: 8 + pad.top, child: _scaled(ui, Alignment.topRight, _mapPanel())),
          Positioned(right: 14 + pad.right, bottom: 12 + pad.bottom, child: _scaled(ui, Alignment.bottomRight, _buttons())),
          if (briefing) Positioned.fill(child: _briefing()),
          if (paused) Positioned.fill(child: _pauseMenu()),
          if (miniGame != null) Positioned.fill(child: _miniGameOverlay(miniGame!)),
          if (world.result != null) Positioned.fill(child: _results(world.result!)),
        ],
      ),
    );
  }

  Widget _scaled(double s, Alignment a, Widget child) => Transform.scale(scale: s, alignment: a, child: child);

  Widget _statusPanel() {
    return ListenableBuilder(
      listenable: hud,
      builder: (context, _) => IgnorePointer(
        child: Container(
          width: 190,
          padding: const EdgeInsets.all(8),
          decoration: hudBox(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('M${widget.missionIndex + 1} · ${world.mission.name.toUpperCase()}', style: tStyle(10, world.mission.accent)),
              const SizedBox(height: 5),
              HudBar(value: world.hp / 100, color: world.hp > 40 ? Pal.green : Pal.red, label: 'HP'),
              const SizedBox(height: 5),
              Text(
                'INTEL ${world.gotRequired}/${world.requiredIntel}'
                '${world.bonusIntel > 0 ? '   BONUS ${world.gotBonus}/${world.bonusIntel}' : ''}',
                style: tStyle(10, world.objectivesDone ? Pal.green : Pal.text),
              ),
              Text(
                'TIME ${formatTime(world.time)}  ·  ALARMS ${world.alarmCount}',
                style: tStyle(9, Pal.dim),
              ),
              Text(
                world.inVent ? 'HIDDEN IN VENT' : (world.inShadow ? 'IN SHADOW' : 'EXPOSED'),
                style: tStyle(10, world.hidden ? Pal.cyan : Pal.dim),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _alertPanel() {
    return ListenableBuilder(
      listenable: hud,
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (world.alarm)
            Container(
              width: 230,
              padding: const EdgeInsets.all(7),
              decoration: hudBox(Pal.red),
              child: Column(
                children: [
                  Text('LOCKDOWN IN ${world.lockdown.ceil()}s', style: tStyle(15, Pal.red, FontWeight.w900)),
                  const SizedBox(height: 4),
                  HudBar(value: world.cooldown, color: Pal.cyan, label: 'COOL'),
                ],
              ),
            ),
          if (world.messageTimer > 0)
            Container(
              margin: const EdgeInsets.only(top: 5),
              constraints: const BoxConstraints(maxWidth: 300),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: hudBox(world.messageColor.withValues(alpha: 0.6)),
              child: Text(world.message, textAlign: TextAlign.center, style: tStyle(11, world.messageColor)),
            ),
        ],
      ),
    );
  }

  Widget _mapPanel() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.profile.showMinimap)
          IgnorePointer(
            child: Container(
              width: 116,
              height: 70,
              padding: const EdgeInsets.all(3),
              decoration: hudBox(),
              child: CustomPaint(painter: MiniMapPainter(world, hud)),
            ),
          ),
        const SizedBox(width: 6),
        RoundButton(icon: Icons.pause, label: '', size: 36, color: Pal.dim, onPressed: () => _setPaused(true)),
      ],
    );
  }

  Widget _buttons() {
    return ListenableBuilder(
      listenable: hud,
      builder: (context, _) {
        final action = world.contextAction;
        final isLure = world.gadget == Gadget.lure;
        return SizedBox(
          width: 200,
          height: 170,
          child: Stack(
            children: [
              Positioned(
                right: 0,
                bottom: 0,
                child: RoundButton(
                  icon: action?.icon ?? Icons.touch_app,
                  label: action?.label ?? (world.channel != null ? 'EXTRACTING' : 'ACTION'),
                  size: 84,
                  color: action != null ? Pal.green : Pal.dim,
                  highlighted: action != null,
                  onPressed: _onAction,
                ),
              ),
              Positioned(
                right: 98,
                bottom: 0,
                child: RoundButton(
                  icon: world.sneaking ? Icons.volume_off : Icons.directions_run,
                  label: world.sneaking ? 'SNEAKING' : 'SNEAK',
                  size: 64,
                  color: Pal.cyan,
                  highlighted: world.sneaking,
                  onPressed: () {
                    if (frozen) return;
                    world.toggleSneak();
                    hud.ping();
                  },
                ),
              ),
              Positioned(
                right: 10,
                bottom: 98,
                child: RoundButton(
                  icon: isLure ? Icons.campaign : Icons.bolt,
                  label: isLure ? 'LURE ×${world.lures}' : 'EMP ×${world.emps}',
                  size: 64,
                  color: isLure ? Pal.amber : Pal.violet,
                  onPressed: () {
                    if (frozen) return;
                    world.useGadget();
                    hud.ping();
                  },
                ),
              ),
              Positioned(
                right: 88,
                bottom: 100,
                child: RoundButton(
                  icon: Icons.swap_horiz,
                  label: 'SWAP',
                  size: 46,
                  color: Pal.dim,
                  onPressed: () {
                    if (frozen) return;
                    world.cycleGadget();
                    hud.ping();
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _briefing() {
    final m = world.mission;
    return ModalPanel(
      accent: m.accent,
      title: 'MISSION ${widget.missionIndex + 1}: ${m.codename}',
      children: [
        Text(m.briefing, textAlign: TextAlign.center, style: tStyle(14, Pal.text, FontWeight.w400, 0.3)),
        const SizedBox(height: 12),
        Text(
          'PAR ${formatTime(m.parTime)}   ·   PAY \$${m.reward}   ·   GUARDS ${m.guards.length}   ·   CAMERAS ${m.cameras.length}',
          style: tStyle(11, Pal.dim),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TacButton(label: 'ABORT', color: Pal.dim, onPressed: widget.onExit),
            const SizedBox(width: 14),
            TacButton(
              label: 'INFILTRATE',
              icon: Icons.play_arrow,
              color: Pal.green,
              onPressed: () => setState(() => briefing = false),
            ),
          ],
        ),
      ],
    );
  }

  Widget _pauseMenu() {
    return ModalPanel(
      title: 'OPERATION PAUSED',
      children: [
        TacButton(label: 'RESUME', icon: Icons.play_arrow, color: Pal.green, width: 240, onPressed: () => _setPaused(false)),
        const SizedBox(height: 10),
        TacButton(label: 'RESTART MISSION', icon: Icons.refresh, color: Pal.amber, width: 240, onPressed: widget.onRestart),
        const SizedBox(height: 10),
        TacButton(label: 'QUIT TO HQ', icon: Icons.home, color: Pal.red, width: 240, onPressed: widget.onExit),
      ],
    );
  }

  Widget _miniGameOverlay(ContextAction a) {
    if (a.kind == ActionKind.hack) {
      final group = int.parse(world.tileAt(a.tx, a.ty));
      final skill = widget.profile.level(Upgrade.decrypter);
      // Odd security zones use circuit routing, even zones use wave matching.
      return group.isOdd
          ? CircuitHackGame(skill: skill, difficulty: widget.missionIndex, onDone: _miniGameDone)
          : FrequencyHackGame(skill: skill, difficulty: widget.missionIndex, onDone: _miniGameDone);
    }
    final safe = a.kind == ActionKind.crackSafe;
    return LockpickGame(
      pins: safe ? 5 : math.min(world.mission.pins, 4),
      skill: widget.profile.level(Upgrade.lockpick),
      difficulty: widget.missionIndex,
      title: safe ? 'VAULT SAFE' : 'DOOR LOCK',
      onDone: _miniGameDone,
    );
  }

  Widget _results(MissionResult r) {
    final last = widget.missionIndex >= kMissions.length - 1;
    final color = r.success ? Pal.green : Pal.red;
    return ModalPanel(
      accent: color,
      title: r.success ? (last ? 'CAMPAIGN COMPLETE' : 'MISSION ACCOMPLISHED') : 'MISSION FAILED',
      children: [
        Text(r.reason, style: tStyle(13, Pal.text, FontWeight.w400)),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (r.success) RankBadge(rank: r.rank, size: 82),
            if (r.success) const SizedBox(width: 24),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('TIME        ${formatTime(r.time)}', style: tStyle(13)),
                Text('ALARMS      ${r.alarms}', style: tStyle(13, r.alarms == 0 ? Pal.green : Pal.amber)),
                Text('INTEL       ${r.intel}/${r.intelTotal}', style: tStyle(13)),
                Text('TAKEDOWNS   ${r.takedowns}', style: tStyle(13)),
                if (r.success) Text('EARNED      \$${r.cash}', style: tStyle(15, Pal.amber, FontWeight.w900)),
              ],
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TacButton(label: 'HQ', icon: Icons.home, color: Pal.dim, onPressed: widget.onExit),
            const SizedBox(width: 12),
            TacButton(label: 'RETRY', icon: Icons.refresh, color: Pal.amber, onPressed: widget.onRestart),
            if (r.success && !last) const SizedBox(width: 12),
            if (r.success && !last)
              TacButton(label: 'NEXT MISSION', icon: Icons.arrow_forward, color: Pal.green, onPressed: widget.onNext),
          ],
        ),
      ],
    );
  }
}

/// Floating analog stick: appears wherever the left thumb lands.
class VirtualJoystick extends StatefulWidget {
  const VirtualJoystick({super.key, required this.onChanged, required this.scale, required this.enabled});
  final ValueChanged<Offset> onChanged;
  final double scale;
  final bool enabled;

  @override
  State<VirtualJoystick> createState() => _VirtualJoystickState();
}

class _VirtualJoystickState extends State<VirtualJoystick> {
  int? _pointer;
  Offset? _base;
  Offset _knob = Offset.zero;

  double get radius => 52 * widget.scale;

  void _release() {
    _pointer = null;
    setState(() {
      _base = null;
      _knob = Offset.zero;
    });
    widget.onChanged(Offset.zero);
  }

  void _move(Offset local) {
    var d = local - _base!;
    if (d.distance > radius) d = d / d.distance * radius;
    setState(() => _knob = d);
    widget.onChanged(d / radius);
  }

  @override
  void didUpdateWidget(VirtualJoystick oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _pointer = null;
      _base = null;
      _knob = Offset.zero;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (!widget.enabled || _pointer != null) return;
        _pointer = e.pointer;
        _base = e.localPosition;
        _move(e.localPosition);
      },
      onPointerMove: (e) {
        if (e.pointer == _pointer && _base != null) _move(e.localPosition);
      },
      onPointerUp: (e) {
        if (e.pointer == _pointer) _release();
      },
      onPointerCancel: (e) {
        if (e.pointer == _pointer) _release();
      },
      child: LayoutBuilder(
        builder: (context, c) => CustomPaint(
          size: Size(c.maxWidth, c.maxHeight),
          painter: _JoystickPainter(
            _base ?? Offset(radius + 28, c.maxHeight - radius - 24),
            _knob,
            radius,
            _base != null,
          ),
        ),
      ),
    );
  }
}

class _JoystickPainter extends CustomPainter {
  _JoystickPainter(this.base, this.knob, this.radius, this.active);
  final Offset base;
  final Offset knob;
  final double radius;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final a = active ? 1.0 : 0.55;
    canvas.drawCircle(base, radius, Paint()..color = Pal.bg.withValues(alpha: 0.45 * a));
    canvas.drawCircle(
      base,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Pal.cyan.withValues(alpha: 0.6 * a),
    );
    canvas.drawCircle(base + knob, radius * 0.42, Paint()..color = Pal.cyan.withValues(alpha: 0.55 * a));
    canvas.drawCircle(base + knob, radius * 0.22, Paint()..color = Pal.text.withValues(alpha: 0.8 * a));
  }

  @override
  bool shouldRepaint(covariant _JoystickPainter old) =>
      old.base != base || old.knob != knob || old.active != active || old.radius != radius;
}

// ---- Shared UI pieces ------------------------------------------------------

BoxDecoration hudBox([Color border = Pal.line]) => BoxDecoration(
      color: const Color(0xCC08111B),
      border: Border.all(color: border),
      borderRadius: BorderRadius.circular(8),
    );

String formatTime(double seconds) {
  final s = seconds.floor();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class HudBar extends StatelessWidget {
  const HudBar({super.key, required this.value, required this.color, required this.label});
  final double value;
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 34, child: Text(label, style: tStyle(9, Pal.dim))),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: value.clamp(0.0, 1.0),
              minHeight: 7,
              color: color,
              backgroundColor: const Color(0xFF12202E),
            ),
          ),
        ),
      ],
    );
  }
}

/// Circular touch button that reacts on pointer-down for instant response.
class RoundButton extends StatefulWidget {
  const RoundButton({
    super.key,
    required this.icon,
    required this.label,
    required this.size,
    required this.color,
    required this.onPressed,
    this.highlighted = false,
  });
  final IconData icon;
  final String label;
  final double size;
  final Color color;
  final VoidCallback onPressed;
  final bool highlighted;

  @override
  State<RoundButton> createState() => _RoundButtonState();
}

class _RoundButtonState extends State<RoundButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.color;
    return Listener(
      onPointerDown: (_) {
        setState(() => _down = true);
        widget.onPressed();
      },
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down ? 0.9 : 1,
        duration: const Duration(milliseconds: 70),
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.highlighted ? color.withValues(alpha: 0.3) : const Color(0xB008111B),
            border: Border.all(color: color, width: 2),
            boxShadow: widget.highlighted ? [BoxShadow(color: color.withValues(alpha: 0.5), blurRadius: 14)] : null,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(widget.icon, color: color, size: widget.size * (widget.label.isEmpty ? 0.55 : 0.36)),
              if (widget.label.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FittedBox(child: Text(widget.label, style: tStyle(widget.size * 0.13, Pal.text, FontWeight.w800, 0.3))),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class TacButton extends StatelessWidget {
  const TacButton({super.key, required this.label, required this.onPressed, this.icon, this.color = Pal.cyan, this.width});
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Color color;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final c = onPressed == null ? Pal.line : color;
    return Material(
      color: c.withValues(alpha: 0.12),
      shape: BeveledRectangleBorder(
        side: BorderSide(color: c, width: 1.4),
        borderRadius: const BorderRadius.only(topLeft: Radius.circular(10), bottomRight: Radius.circular(10)),
      ),
      child: InkWell(
        onTap: onPressed == null
            ? null
            : () {
                ArcadeAudio.instance.play(Sfx.ui);
                onPressed!();
              },
        child: Container(
          width: width,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          child: Row(
            mainAxisSize: width == null ? MainAxisSize.min : MainAxisSize.max,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[Icon(icon, size: 18, color: c), const SizedBox(width: 8)],
              Text(label, style: tStyle(13, onPressed == null ? Pal.dim : Pal.text, FontWeight.w800, 1.5)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-screen dimmed modal. Content scales down to fit short screens.
class ModalPanel extends StatelessWidget {
  const ModalPanel({super.key, required this.title, required this.children, this.accent = Pal.cyan, this.width = 520});
  final String title;
  final List<Widget> children;
  final Color accent;
  final double width;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xD9020509),
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Container(
                width: width,
                padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
                decoration: BoxDecoration(
                  color: Pal.panel,
                  border: Border.all(color: accent, width: 1.5),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [BoxShadow(color: accent.withValues(alpha: 0.25), blurRadius: 30)],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, textAlign: TextAlign.center, style: tStyle(20, accent, FontWeight.w900, 2)),
                    const SizedBox(height: 12),
                    ...children,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RankBadge extends StatelessWidget {
  const RankBadge({super.key, required this.rank, this.size = 40});
  final String rank;
  final double size;

  static Color colorFor(String? r) => switch (r) {
        'S' => Pal.amber,
        'A' => Pal.green,
        'B' => Pal.cyan,
        'C' => Pal.violet,
        _ => Pal.line,
      };

  @override
  Widget build(BuildContext context) {
    final c = colorFor(rank);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: c, width: size * 0.06),
        color: c.withValues(alpha: 0.12),
      ),
      child: Text(rank, style: tStyle(size * 0.5, c, FontWeight.w900)),
    );
  }
}

// ============================================================================
// 9. MINI-GAMES
// ============================================================================

/// Base ticker behaviour shared by all mini-games.
abstract class MiniGameState<T extends StatefulWidget> extends State<T> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  double clock = 0;
  bool? outcome;
  double _outcomeDelay = 0.6;
  bool _reported = false;

  void step(double dt);
  void report(bool? success);

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((elapsed) {
      final dt = math.min(0.05, (elapsed - _last).inMicroseconds / 1e6);
      _last = elapsed;
      if (_reported) return;
      setState(() {
        clock += dt;
        if (outcome == null) {
          step(dt);
        } else {
          _outcomeDelay -= dt;
        }
      });
      if (outcome != null && _outcomeDelay <= 0) finish(outcome);
    })
      ..start();
  }

  void finish(bool? success) {
    if (_reported) return;
    _reported = true;
    report(success);
  }

  void resolve(bool success) {
    if (outcome != null) return;
    outcome = success;
    ArcadeAudio.instance.play(success ? Sfx.chime : Sfx.fail);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

// ---- Tumbler lockpicking ---------------------------------------------------

class LockpickGame extends StatefulWidget {
  const LockpickGame({
    super.key,
    required this.pins,
    required this.skill,
    required this.difficulty,
    required this.title,
    required this.onDone,
  });
  final int pins;
  final int skill;
  final int difficulty;
  final String title;
  final ValueChanged<bool?> onDone;

  @override
  State<LockpickGame> createState() => _LockpickGameState();
}

class _LockpickGameState extends MiniGameState<LockpickGame> {
  final math.Random rng = math.Random();
  late final List<double> sweet = List.generate(widget.pins, (_) => 0.45 + rng.nextDouble() * 0.38);
  late final List<double> speeds = List.generate(widget.pins, (_) => 0.85 + rng.nextDouble() * 0.35);
  late final List<bool> set = List.filled(widget.pins, false);
  int current = 0;
  double travel = 0; // phase of the active pin
  double tension = 1;
  double flash = 0;
  String hint = 'Tap when the pin head crosses the green shear line';

  double get window => 0.085 + widget.skill * 0.022 - widget.difficulty * 0.005;

  /// Current height of the active pin, 0 (rest) .. 1 (fully pushed).
  double get height {
    final t = travel % 2;
    return t < 1 ? t : 2 - t;
  }

  @override
  void step(double dt) {
    final slow = 1 - widget.skill * 0.14;
    travel += dt * speeds[current] * (0.95 + widget.difficulty * 0.08) * slow;
    tension -= dt * (0.028 - widget.skill * 0.004);
    if (flash > 0) flash -= dt;
    if (tension <= 0) {
      tension = 0;
      hint = 'TENSION BROKE!';
      resolve(false);
    }
  }

  @override
  void report(bool? success) => widget.onDone(success);

  void _tap() {
    if (outcome != null) return;
    setState(() {
      if ((height - sweet[current]).abs() <= window) {
        set[current] = true;
        ArcadeAudio.instance.play(Sfx.pinSet);
        hint = 'Pin ${current + 1} set!';
        travel = 0;
        if (set.every((s) => s)) {
          hint = 'LOCK OPEN';
          resolve(true);
        } else {
          current = set.indexOf(false);
        }
      } else {
        ArcadeAudio.instance.play(Sfx.pinFail);
        flash = 0.3;
        tension -= 0.22;
        hint = height < sweet[current] ? 'Too early: below the line' : 'Too high: past the line';
        if (tension <= 0) {
          tension = 0;
          hint = 'TENSION BROKE!';
          resolve(false);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ModalPanel(
      title: '${widget.title} · ${widget.pins}-PIN TUMBLER',
      accent: Pal.brass,
      width: 560,
      children: [
        Listener(
          onPointerDown: (_) => _tap(),
          child: SizedBox(
            width: 516,
            height: 180,
            child: CustomPaint(painter: _LockPainter(this)),
          ),
        ),
        const SizedBox(height: 8),
        HudBar(value: tension, color: tension > 0.35 ? Pal.green : Pal.red, label: 'TENS'),
        const SizedBox(height: 6),
        Text(hint, style: tStyle(12, flash > 0 ? Pal.red : Pal.text)),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TacButton(label: 'ABORT', color: Pal.dim, onPressed: () => finish(null)),
            Listener(
              onPointerDown: (_) => _tap(),
              child: Container(
                width: 220,
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Pal.brass.withValues(alpha: 0.25),
                  border: Border.all(color: Pal.brass, width: 2),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text('SET PIN', style: tStyle(16, Pal.text, FontWeight.w900, 3)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _LockPainter extends CustomPainter {
  _LockPainter(this.s);
  final _LockpickGameState s;

  @override
  void paint(Canvas canvas, Size size) {
    final body = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12));
    canvas.drawRRect(body, Paint()..color = const Color(0xFF241C0E));
    canvas.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = s.flash > 0 ? Pal.red : Pal.brass,
    );
    final n = s.widget.pins;
    final slot = size.width / n;
    const bottom = 150.0;
    const travelPx = 100.0;
    for (var i = 0; i < n; i++) {
      final cx = slot * (i + 0.5);
      final chamber = Rect.fromLTWH(cx - 22, 14, 44, bottom - 4);
      canvas.drawRect(chamber, Paint()..color = const Color(0xFF0D0A05));
      final active = i == s.current && !s.set[i];
      final h = s.set[i] ? s.sweet[i] : (active ? s.height : 0.0);
      final headY = bottom - h * travelPx - 14;
      // Sweet spot band.
      final lineY = bottom - s.sweet[i] * travelPx - 14;
      final band = s.window * travelPx;
      canvas.drawRect(
        Rect.fromLTRB(cx - 28, lineY - band, cx + 28, lineY + band),
        Paint()..color = Pal.green.withValues(alpha: active ? 0.35 : 0.12),
      );
      canvas.drawLine(
        Offset(cx - 30, lineY),
        Offset(cx + 30, lineY),
        Paint()
          ..strokeWidth = 1.5
          ..color = Pal.green.withValues(alpha: active || s.set[i] ? 1 : 0.35),
      );
      // Spring between chamber roof and pin head.
      final spring = Path()..moveTo(cx, 16);
      const coils = 8;
      for (var k = 1; k <= coils; k++) {
        final y = 16 + (headY - 16) * k / coils;
        spring.lineTo(cx + (k.isEven ? -9 : 9), y);
      }
      canvas.drawPath(
        spring,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = const Color(0xFFAAB4BE),
      );
      // Brass pin: its bright collar marks the point to align.
      final pin = RRect.fromRectAndRadius(Rect.fromLTRB(cx - 14, headY, cx + 14, headY + 24), const Radius.circular(5));
      canvas.drawRRect(pin, Paint()..color = s.set[i] ? Pal.green : Pal.brass);
      canvas.drawRect(Rect.fromLTWH(cx - 16, headY - 2, 32, 4), Paint()..color = const Color(0xFFFFF1C2));
      if (active) {
        // The pick tool under the active pin.
        final pick = Paint()
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFFD8DEE4);
        canvas.drawLine(Offset(4, size.height - 10), Offset(cx, size.height - 10), pick);
        canvas.drawLine(Offset(cx, size.height - 10), Offset(cx, headY + 28), pick);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LockPainter oldDelegate) => true;
}

// ---- Circuit routing hack --------------------------------------------------

/// Pipe connections are bit masks: 1 = north, 2 = east, 4 = south, 8 = west.
int rotateMask(int m) => ((m << 1) | (m >> 3)) & 15;

int oppositeDir(int d) => rotateMask(rotateMask(d));

class Circuit {
  Circuit(this.w, this.h, math.Random rng) : tiles = List.filled(w * h, 0), locked = List.filled(w * h, false) {
    // Carve a random left-to-right path, then dress it with pipe shapes.
    var x = 0;
    var y = rng.nextInt(h);
    startRow = y;
    var incoming = 8; // power enters from the west
    final visited = <int>{};
    while (true) {
      visited.add(y * w + x);
      final options = <int>[];
      if (y > 0 && !visited.contains((y - 1) * w + x)) options.add(1);
      if (y < h - 1 && !visited.contains((y + 1) * w + x)) options.add(4);
      options.add(2);
      if (x < w - 1) options.add(2);
      final out = options[rng.nextInt(options.length)];
      tiles[y * w + x] = incoming | out;
      path.add(y * w + x);
      if (out == 2) {
        if (x == w - 1) break;
        x++;
      } else if (out == 1) {
        y--;
      } else {
        y++;
      }
      incoming = oppositeDir(out);
    }
    endRow = y;
    for (var i = 0; i < tiles.length; i++) {
      if (tiles[i] == 0) tiles[i] = rng.nextBool() ? 5 : 3;
    }
    solution = List.of(tiles);
  }

  final int w;
  final int h;
  final List<int> tiles;
  final List<bool> locked;
  final List<int> path = [];
  late final List<int> solution;
  late final int startRow;
  late final int endRow;

  void scramble(math.Random rng, int presolved) {
    for (var i = 0; i < tiles.length; i++) {
      final turns = rng.nextInt(4);
      for (var k = 0; k < turns; k++) {
        tiles[i] = rotateMask(tiles[i]);
      }
    }
    final keys = List.of(path)..shuffle(rng);
    for (final i in keys.take(presolved)) {
      tiles[i] = solution[i];
      locked[i] = true;
    }
    // Never hand the player an already solved board.
    var guard = 0;
    while (solved && guard++ < 50) {
      final free = path.where((i) => !locked[i]).toList();
      if (free.isEmpty) break;
      final i = free[rng.nextInt(free.length)];
      tiles[i] = rotateMask(tiles[i]);
    }
  }

  /// Indices of all tiles carrying power from the source.
  Set<int> powered() {
    final result = <int>{};
    final start = startRow * w;
    if (tiles[start] & 8 == 0) return result;
    final stack = [start];
    result.add(start);
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      final x = i % w, y = i ~/ w;
      for (final d in const [1, 2, 4, 8]) {
        if (tiles[i] & d == 0) continue;
        final nx = x + (d == 2 ? 1 : (d == 8 ? -1 : 0));
        final ny = y + (d == 4 ? 1 : (d == 1 ? -1 : 0));
        if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
        final n = ny * w + nx;
        if (tiles[n] & oppositeDir(d) != 0 && result.add(n)) stack.add(n);
      }
    }
    return result;
  }

  bool get solved {
    final end = endRow * w + w - 1;
    return tiles[end] & 2 != 0 && powered().contains(end);
  }
}

class CircuitHackGame extends StatefulWidget {
  const CircuitHackGame({super.key, required this.skill, required this.difficulty, required this.onDone});
  final int skill;
  final int difficulty;
  final ValueChanged<bool?> onDone;

  @override
  State<CircuitHackGame> createState() => _CircuitHackGameState();
}

class _CircuitHackGameState extends MiniGameState<CircuitHackGame> {
  late final Circuit circuit;
  late double timeLeft;
  late final double total;

  @override
  void initState() {
    super.initState();
    final rng = math.Random();
    circuit = Circuit(widget.difficulty >= 3 ? 6 : (widget.difficulty >= 1 ? 5 : 4), widget.difficulty >= 3 ? 4 : 3, rng);
    circuit.scramble(rng, widget.skill);
    total = 34.0 + widget.skill * 8 + widget.difficulty * 3;
    timeLeft = total;
  }

  @override
  void step(double dt) {
    timeLeft -= dt;
    if (timeLeft <= 0) {
      timeLeft = 0;
      resolve(false);
    }
  }

  @override
  void report(bool? success) => widget.onDone(success);

  void _rotate(Offset local, double cell) {
    if (outcome != null) return;
    final x = ((local.dx - 30) / cell).floor();
    final y = (local.dy / cell).floor();
    if (x < 0 || y < 0 || x >= circuit.w || y >= circuit.h) return;
    final i = y * circuit.w + x;
    if (circuit.locked[i]) return;
    setState(() {
      circuit.tiles[i] = rotateMask(circuit.tiles[i]);
      ArcadeAudio.instance.play(Sfx.click);
      if (circuit.solved) resolve(true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cell = math.min(62.0, 200 / circuit.h);
    return ModalPanel(
      title: outcome == null ? 'CIRCUIT BYPASS' : (outcome! ? 'ACCESS GRANTED' : 'TRACE DETECTED'),
      accent: outcome == false ? Pal.red : Pal.cyan,
      children: [
        Text('Tap nodes to rotate. Route power from the left port to the right port.', style: tStyle(11, Pal.dim)),
        const SizedBox(height: 10),
        Listener(
          onPointerDown: (e) => _rotate(e.localPosition, cell),
          child: CustomPaint(
            size: Size(cell * circuit.w + 60, cell * circuit.h),
            painter: CircuitPainter(circuit, cell, clock),
          ),
        ),
        const SizedBox(height: 10),
        HudBar(value: timeLeft / total, color: timeLeft > 10 ? Pal.cyan : Pal.red, label: 'TIME'),
        const SizedBox(height: 10),
        TacButton(label: 'ABORT', color: Pal.dim, onPressed: () => finish(null)),
      ],
    );
  }
}

class CircuitPainter extends CustomPainter {
  CircuitPainter(this.circuit, this.cell, this.clock);
  final Circuit circuit;
  final double cell;
  final double clock;

  @override
  void paint(Canvas canvas, Size size) {
    final powered = circuit.powered();
    final line = Paint()
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < circuit.tiles.length; i++) {
      final x = i % circuit.w, y = i ~/ circuit.w;
      final r = Rect.fromLTWH(30 + x * cell, y * cell, cell, cell).deflate(2);
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(6)),
        Paint()..color = circuit.locked[i] ? const Color(0xFF173226) : const Color(0xFF0F1F2E),
      );
      final on = powered.contains(i);
      line.color = on ? Pal.cyan : const Color(0xFF3A5268);
      final m = circuit.tiles[i];
      final c = r.center;
      if (m & 1 != 0) canvas.drawLine(c, Offset(c.dx, r.top), line);
      if (m & 2 != 0) canvas.drawLine(c, Offset(r.right, c.dy), line);
      if (m & 4 != 0) canvas.drawLine(c, Offset(c.dx, r.bottom), line);
      if (m & 8 != 0) canvas.drawLine(c, Offset(r.left, c.dy), line);
      canvas.drawCircle(c, on ? 7 + math.sin(clock * 6) : 6, Paint()..color = on ? Pal.text : Pal.dim);
    }
    final sy = circuit.startRow * cell + cell / 2;
    final ey = circuit.endRow * cell + cell / 2;
    final endX = 30 + circuit.w * cell;
    line.color = Pal.green;
    canvas.drawLine(Offset(4, sy), Offset(30, sy), line);
    canvas.drawCircle(Offset(8, sy), 8, Paint()..color = Pal.green);
    line.color = circuit.solved ? Pal.green : Pal.amber;
    canvas.drawLine(Offset(endX, ey), Offset(endX + 26, ey), line);
    canvas.drawCircle(Offset(endX + 22, ey), 8, Paint()..color = line.color);
  }

  @override
  bool shouldRepaint(covariant CircuitPainter oldDelegate) => true;
}

// ---- Frequency matching hack -----------------------------------------------

class FrequencyHackGame extends StatefulWidget {
  const FrequencyHackGame({super.key, required this.skill, required this.difficulty, required this.onDone});
  final int skill;
  final int difficulty;
  final ValueChanged<bool?> onDone;

  @override
  State<FrequencyHackGame> createState() => _FrequencyHackGameState();
}

class _FrequencyHackGameState extends MiniGameState<FrequencyHackGame> {
  final math.Random rng = math.Random();
  late final double baseFreq = 2 + rng.nextDouble() * 4;
  late final double baseAmp = 0.35 + rng.nextDouble() * 0.55;
  double freq = 1.2;
  double amp = 0.2;
  double lock = 0;
  late final double total = 32.0 + widget.skill * 7;
  late double timeLeft = total;

  // Higher difficulty makes the target signal drift.
  double get targetFreq => baseFreq + math.sin(clock * 0.9) * 0.05 * widget.difficulty;
  double get targetAmp => baseAmp + math.cos(clock * 0.7) * 0.012 * widget.difficulty;

  bool get matched =>
      (freq - targetFreq).abs() < 0.22 + widget.skill * 0.07 && (amp - targetAmp).abs() < 0.07 + widget.skill * 0.02;

  @override
  void step(double dt) {
    timeLeft -= dt;
    lock = matched ? lock + dt / 1.4 : math.max(0, lock - dt);
    if (lock >= 1) {
      lock = 1;
      resolve(true);
    } else if (timeLeft <= 0) {
      timeLeft = 0;
      resolve(false);
    }
  }

  @override
  void report(bool? success) => widget.onDone(success);

  Widget _slider(String label, double value, double min, double max, ValueChanged<double> onChanged) {
    return Row(
      children: [
        SizedBox(width: 90, child: Text(label, style: tStyle(11, Pal.dim))),
        Expanded(
          child: Slider(
            value: value,
            min: min,
            max: max,
            activeColor: Pal.cyan,
            onChanged: outcome == null ? (v) => setState(() => onChanged(v)) : null,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ModalPanel(
      title: outcome == null ? 'SIGNAL INTERCEPT' : (outcome! ? 'ACCESS GRANTED' : 'TRACE DETECTED'),
      accent: outcome == false ? Pal.red : Pal.violet,
      children: [
        Text('Tune your wave (cyan) over the target (violet) and hold it until locked.', style: tStyle(11, Pal.dim)),
        const SizedBox(height: 8),
        CustomPaint(
          size: const Size(476, 100),
          painter: WavePainter(targetFreq, targetAmp, freq, amp, clock, matched),
        ),
        _slider('FREQUENCY', freq, 1, 7, (v) => freq = v),
        _slider('AMPLITUDE', amp, 0.1, 1, (v) => amp = v),
        HudBar(value: lock, color: Pal.green, label: 'LOCK'),
        const SizedBox(height: 5),
        HudBar(value: timeLeft / total, color: timeLeft > 8 ? Pal.cyan : Pal.red, label: 'TIME'),
        const SizedBox(height: 10),
        TacButton(label: 'ABORT', color: Pal.dim, onPressed: () => finish(null)),
      ],
    );
  }
}

class WavePainter extends CustomPainter {
  WavePainter(this.tf, this.ta, this.f, this.a, this.clock, this.matched);
  final double tf, ta, f, a, clock;
  final bool matched;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF050D14));
    final grid = Paint()..color = const Color(0x3335E0FF);
    for (var x = 0.0; x <= size.width; x += 34) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = 0.0; y <= size.height; y += 25) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    void wave(double freq, double amp, Color color, double width) {
      final path = Path();
      for (var x = 0.0; x <= size.width; x += 3) {
        final y = size.height / 2 + math.sin(x / size.width * freq * math.pi * 2 - clock * 7) * amp * size.height * 0.44;
        x == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = color,
      );
    }

    wave(tf, ta, Pal.violet.withValues(alpha: 0.75), 6);
    wave(f, a, matched ? Pal.green : Pal.cyan, 2.5);
  }

  @override
  bool shouldRepaint(covariant WavePainter oldDelegate) => true;
}

// ============================================================================
// 10. MENUS & APP SHELL
// ============================================================================

enum Screen { menu, missions, armory, settings, manual, game }

class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final Profile profile = Profile();
  Screen screen = Screen.menu;
  int mission = 0;
  int attempt = 0; // changes the key so a restart builds a fresh world
  late final AnimationController backdrop =
      AnimationController(vsync: this, duration: const Duration(seconds: 12))..repeat();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    backdrop.dispose();
    super.dispose();
  }

  void go(Screen s) {
    setState(() => screen = s);
    // The menu animation is pointless while it is hidden behind gameplay.
    s == Screen.game ? backdrop.stop() : backdrop.repeat();
  }

  void startMission(int i) {
    mission = i;
    attempt++;
    go(Screen.game);
  }

  @override
  Widget build(BuildContext context) {
    if (screen == Screen.game) {
      return Scaffold(
        body: GameScreen(
          key: ValueKey(attempt),
          missionIndex: mission,
          profile: profile,
          onExit: () => go(Screen.missions),
          onRestart: () => startMission(mission),
          onNext: () => startMission(math.min(mission + 1, kMissions.length - 1)),
        ),
      );
    }
    return PopScope(
      canPop: screen == Screen.menu,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) go(Screen.menu);
      },
      child: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(child: CustomPaint(painter: BackdropPainter(backdrop))),
            Positioned.fill(
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  // Menus are laid out on a fixed canvas and scaled to fit.
                  child: FittedBox(
                    child: SizedBox(
                      width: 780,
                      height: 370,
                      child: switch (screen) {
                        Screen.menu => _mainMenu(),
                        Screen.missions => _missionSelect(),
                        Screen.armory => _armory(),
                        Screen.settings => _settings(),
                        Screen.manual => _manual(),
                        Screen.game => const SizedBox(),
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          TacButton(label: 'BACK', icon: Icons.arrow_back, color: Pal.dim, onPressed: () => go(Screen.menu)),
          const SizedBox(width: 18),
          Text(title, style: tStyle(22, Pal.cyan, FontWeight.w900, 4)),
          const Spacer(),
          Text('FUNDS  \$${profile.cash}', style: tStyle(16, Pal.amber, FontWeight.w900)),
        ],
      ),
    );
  }

  Widget _mainMenu() {
    final ranks = profile.bestRank.length;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AnimatedBuilder(
          animation: backdrop,
          builder: (context, _) {
            final glow = 14 + 10 * math.sin(backdrop.value * math.pi * 8);
            return Column(
              children: [
                Text(
                  'SHADOWLOCK',
                  style: tStyle(66, Pal.text, FontWeight.w900, 12).copyWith(
                    shadows: [Shadow(color: Pal.cyan, blurRadius: glow)],
                  ),
                ),
                Text('— TACTICAL OPS —', style: tStyle(20, Pal.cyan, FontWeight.w800, 10)),
              ],
            );
          },
        ),
        const SizedBox(height: 30),
        TacButton(label: 'CAMPAIGN', icon: Icons.map, color: Pal.green, width: 300, onPressed: () => go(Screen.missions)),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TacButton(label: 'ARMORY', icon: Icons.build, color: Pal.amber, width: 180, onPressed: () => go(Screen.armory)),
            const SizedBox(width: 10),
            TacButton(label: 'FIELD MANUAL', icon: Icons.menu_book, width: 210, onPressed: () => go(Screen.manual)),
            const SizedBox(width: 10),
            TacButton(label: 'SETTINGS', icon: Icons.settings, color: Pal.violet, width: 180, onPressed: () => go(Screen.settings)),
          ],
        ),
        const SizedBox(height: 18),
        Text('MISSIONS CLEARED $ranks/${kMissions.length}   ·   FUNDS \$${profile.cash}', style: tStyle(11, Pal.dim)),
      ],
    );
  }

  Widget _missionSelect() {
    return Column(
      children: [
        _header('MISSION SELECT'),
             Expanded(
         child: ListView.builder(
           scrollDirection: Axis.horizontal,
           itemCount: kMissions.length,
           itemBuilder: (context, i) => SizedBox(
             width: 145,
             child: _missionCard(i),
           ),
         ),
       ),
      ],
    );
  }

  Widget _missionCard(int i) {
    final m = kMissions[i];
    final open = profile.unlockAll || i < profile.unlocked;
    final rank = profile.bestRank[i];
    final stars = math.min(3, Profile.rankValue(rank));
    final best = profile.bestTime[i];
    final c = open ? m.accent : Pal.line;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Material(
        color: Pal.panel,
        shape: RoundedRectangleBorder(side: BorderSide(color: c, width: 1.5), borderRadius: BorderRadius.circular(12)),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: open
              ? () {
                  ArcadeAudio.instance.play(Sfx.ui);
                  startMission(i);
                }
              : null,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              children: [
                           Text('${i + 1}'.padLeft(2, '0'), style: tStyle(24, c, FontWeight.w900)),
                const SizedBox(height: 6),
                Text(
                  m.name.toUpperCase(),
                  textAlign: TextAlign.center,
                  style: tStyle(13, open ? Pal.text : Pal.dim, FontWeight.w900),
                ),
                Text(m.codename, textAlign: TextAlign.center, style: tStyle(9, Pal.dim)),
                const Spacer(),
                if (!open) const Icon(Icons.lock, size: 40, color: Pal.line),
                if (open) RankBadge(rank: rank ?? '?', size: 58),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var s = 0; s < 3; s++)
                      Icon(s < stars ? Icons.star : Icons.star_border, size: 18, color: s < stars ? Pal.amber : Pal.line),
                  ],
                ),
                const Spacer(),
                Text(best == null ? 'PAR ${formatTime(m.parTime)}' : 'BEST ${formatTime(best)}', style: tStyle(10, Pal.dim)),
                Text('\$${m.reward}', style: tStyle(13, open ? Pal.amber : Pal.dim)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _armory() {
    return Column(
      children: [
        _header('ARMORY'),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final u in Upgrade.values) Expanded(child: _upgradeCard(u)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _upgradeCard(Upgrade u) {
    final info = kUpgrades[u]!;
    final level = profile.level(u);
    final cost = profile.nextCost(u);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 5),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Pal.panel,
        border: Border.all(color: level > 0 ? Pal.amber : Pal.line, width: 1.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Icon(info.icon, size: 52, color: Pal.amber),
          const SizedBox(height: 10),
          Text(info.name.toUpperCase(), textAlign: TextAlign.center, style: tStyle(14, Pal.text, FontWeight.w900)),
          const SizedBox(height: 6),
          Text(info.blurb, textAlign: TextAlign.center, style: tStyle(11, Pal.dim, FontWeight.w400, 0.2)),
          const Spacer(),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < info.maxLevel; i++)
                Container(
                  width: 30,
                  height: 8,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  color: i < level ? Pal.amber : Pal.line,
                ),
            ],
          ),
          const Spacer(),
          TacButton(
            label: cost == null ? 'MAXED' : 'BUY \$$cost',
            color: Pal.green,
            width: 150,
            onPressed: cost != null && profile.cash >= cost
                ? () {
                    setState(() => profile.buy(u));
                    ArcadeAudio.instance.play(Sfx.chime);
                  }
                : null,
          ),
        ],
      ),
    );
  }

  Widget _toggle(String label, bool value, ValueChanged<bool> onChanged) {
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          Expanded(child: Text(label, style: tStyle(14))),
          Switch(materialTapTargetSize: MaterialTapTargetSize.shrinkWrap, value: value, activeTrackColor: Pal.green, onChanged: (v) => setState(() => onChanged(v))),
        ],
      ),
    );
  }

  Widget _range(String label, double value, double min, double max, ValueChanged<double> onChanged) {
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          SizedBox(width: 160, child: Text(label, style: tStyle(14))),
          Expanded(child: Slider(value: value, min: min, max: max, onChanged: (v) => setState(() => onChanged(v)))),
        ],
      ),
    );
  }

  Widget _settings() {
    final audio = ArcadeAudio.instance;
    return Column(
      children: [
        _header('SETTINGS'),
        Container(
          width: 520,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 8),
          decoration: hudBox(),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                _toggle('Sound effects', audio.enabled, (v) => audio.enabled = v),
                _range('Volume', audio.volume, 0, 1, (v) => audio.volume = v),
                _range('Joystick size', profile.joystickScale, 0.8, 1.35, (v) => profile.joystickScale = v),
                _toggle('Screen shake', profile.screenShake, (v) => profile.screenShake = v),
                _toggle('Show vision cones', profile.showCones, (v) => profile.showCones = v),
                _toggle('Show minimap', profile.showMinimap, (v) => profile.showMinimap = v),
                _toggle('Unlock all missions', profile.unlockAll, (v) => profile.unlockAll = v),
              ],
            ),
          ),
        ),
        const Spacer(),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TacButton(label: 'TEST SOUND', icon: Icons.volume_up, onPressed: () => audio.play(Sfx.fanfare)),
            const SizedBox(width: 12),
            TacButton(
              label: 'RESET PROGRESS',
              icon: Icons.delete_forever,
              color: Pal.red,
              onPressed: () => setState(profile.reset),
            ),
          ],
        ),
      ],
    );
  }

  Widget _manual() {
    const tips = [
      (Icons.gamepad, 'MOVE', 'Drag anywhere on the lower left. A light push walks slowly.'),
      (Icons.volume_off, 'SNEAK', 'Silent steps. Walking is heard by nearby guards.'),
      (Icons.visibility, 'VISION CONES', 'Green patrol, yellow suspicious, red hunting you.'),
      (Icons.nights_stay, 'SHADOWS & VENTS', 'Shadows shrink enemy sight. Vents hide you fully.'),
      (Icons.sports_martial_arts, 'TAKEDOWN', 'Get close from behind. Leave bodies in shadow.'),
      (Icons.campaign, 'LURE / EMP', 'Lures fly the way you face. EMP kills nearby cameras and lasers.'),
      (Icons.warning, 'ALARM', 'Break sight and hide before the lockdown timer hits zero.'),
      (Icons.flight_takeoff, 'EXTRACT', 'Collect green intel, lose any alert, reach the chopper.'),
    ];
    return Column(
      children: [
        _header('FIELD MANUAL'),
        Expanded(
          child: GridView.count(
            crossAxisCount: 2,
            childAspectRatio: 5.6,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final (icon, title, body) in tips)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: hudBox(),
                  child: Row(
                    children: [
                      Icon(icon, color: Pal.cyan, size: 30),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: tStyle(12, Pal.cyan, FontWeight.w900)),
                            Text(body, style: tStyle(11, Pal.text, FontWeight.w400, 0.1)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Blueprint grid with a rotating radar and two drifting searchlights.
class BackdropPainter extends CustomPainter {
  BackdropPainter(this.anim) : super(repaint: anim);
  final Animation<double> anim;

  @override
  void paint(Canvas canvas, Size size) {
    final t = anim.value * math.pi * 2;
    canvas.drawRect(Offset.zero & size, Paint()..color = Pal.bg);
    final thin = Paint()..color = const Color(0x1435E0FF);
    final thick = Paint()..color = const Color(0x2835E0FF);
    var i = 0;
    for (var x = 0.0; x < size.width; x += 28, i++) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), i % 5 == 0 ? thick : thin);
    }
    i = 0;
    for (var y = 0.0; y < size.height; y += 28, i++) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), i % 5 == 0 ? thick : thin);
    }

    // Radar.
    final c = Offset(size.width * 0.82, size.height * 0.5);
    final r = size.height * 0.62;
    final circle = Paint()
      ..style = PaintingStyle.stroke
      ..color = const Color(0x333CFF8F);
    for (var k = 1; k <= 4; k++) {
      canvas.drawCircle(c, r * k / 4, circle);
    }
    final sweep = Paint()
      ..shader = SweepGradient(
        colors: const [Color(0x003CFF8F), Color(0x553CFF8F), Color(0x003CFF8F)],
        stops: const [0.0, 0.18, 0.181],
        transform: GradientRotation(t * 2),
      ).createShader(Rect.fromCircle(center: c, radius: r));
    canvas.drawCircle(c, r, sweep);

    // Searchlights from the bottom corners.
    void beam(Offset from, double angle) {
      final len = size.height * 1.5;
      final path = Path()
        ..moveTo(from.dx, from.dy)
        ..lineTo(from.dx + math.cos(angle - 0.12) * len, from.dy + math.sin(angle - 0.12) * len)
        ..lineTo(from.dx + math.cos(angle + 0.12) * len, from.dy + math.sin(angle + 0.12) * len)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..shader = const RadialGradient(colors: [Color(0x3835E0FF), Color(0x0035E0FF)])
              .createShader(Rect.fromCircle(center: from, radius: len)),
      );
    }

    beam(Offset(0, size.height), -math.pi / 4 + math.sin(t) * 0.55);
    beam(Offset(size.width * 0.55, size.height), -math.pi / 2 + math.cos(t * 2) * 0.6);
  }

  @override
  bool shouldRepaint(covariant BackdropPainter oldDelegate) => false;
}
