import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

const int cols = 19, rows = 9, doorC = 9;
const Color skin = Color(0xFFF2C79B);
const Color ink = Color(0xFF1B1530);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations(const [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const DrakApp());
}

class DrakApp extends StatelessWidget {
  const DrakApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Drak Dungeon',
        theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
        builder: (c, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: const GamePage(),
      );
}

double hypot(double a, double b) => sqrt(a * a + b * b);

// ───────────────────────── data ─────────────────────────

class HeroDef {
  final String name, desc;
  final int hp;
  final double speed, dmg, rate, reach, bspeed, dashCd;
  final bool melee;
  const HeroDef(this.name, this.desc,
      {required this.hp,
      required this.speed,
      required this.dmg,
      required this.rate,
      required this.melee,
      this.reach = 0,
      this.bspeed = 0,
      this.dashCd = 1.8});
}

const heroes = <HeroDef>[
  HeroDef('المحارب', 'سيف قوي يضرب كل من أمامه',
      hp: 6, speed: 3.4, dmg: 2, rate: 2.2, melee: true, reach: 1.5),
  HeroDef('الساحرة', 'كرة سحرية تنفجر عند الإصابة',
      hp: 4, speed: 3.2, dmg: 2, rate: 1.5, melee: false, bspeed: 7),
  HeroDef('رامية السهام', 'سهام سريعة من بعيد',
      hp: 4, speed: 3.6, dmg: 1, rate: 3.2, melee: false, bspeed: 11),
  HeroDef('اللص', 'خنجر سريع وضربات حرجة',
      hp: 5,
      speed: 4.4,
      dmg: 1,
      rate: 4.5,
      melee: true,
      reach: 1.1,
      dashCd: 1.0),
];

const heroBg = [
  Color(0xFF8E1B1B),
  Color(0xFF4527A0),
  Color(0xFF2E7D32),
  Color(0xFF3B2F63),
];

class Upg {
  final String name, desc;
  final IconData icon;
  final void Function(Game) fn;
  Upg(this.name, this.desc, this.icon, this.fn);
}

final List<Upg> upgrades = [
  Upg('قوة الضربة', 'ضرر +25%', Icons.flash_on, (g) => g.dmgMul += 0.25),
  Upg('قلب إضافي', 'حياة قصوى +1', Icons.favorite, (g) {
    g.maxHp++;
    g.hp = min(g.maxHp, g.hp + 1);
  }),
  Upg('خفة الحركة', 'سرعة الحركة +10%', Icons.directions_run,
      (g) => g.spdMul += 0.1),
  Upg('هجوم سريع', 'سرعة الهجوم +15%', Icons.speed, (g) => g.rateMul += 0.15),
  Upg('شفاء', 'استعادة كامل الحياة', Icons.healing, (g) => g.hp = g.maxHp),
  Upg('حظ الكنز', 'غنائم أكثر', Icons.monetization_on, (g) => g.luck += 0.1),
];

class Enemy {
  int type, kind;
  double x, y, hp, maxHp, r, speed;
  double t = 0, cd = 1, cd2 = 4, hop = 0, flash = 0, spawn = 0.8;
  double kx = 0, ky = 0, dash = 0, dxv = 0, dyv = 0;
  Enemy(this.type, this.kind, this.x, this.y, this.hp, this.r, this.speed)
      : maxHp = hp;
  bool get alive => hp > 0;
}

class Proj {
  double x, y, vx, vy, dmg, r, splash, life = 4;
  int kind;
  bool friendly;
  Proj(this.x, this.y, this.vx, this.vy, this.dmg, this.r, this.kind,
      this.friendly,
      {this.splash = 0});
}

class Pickup {
  double x, y, t = 0;
  int type; // 0 coin, 1 heart
  Pickup(this.x, this.y, this.type);
}

class Particle {
  double x, y, vx, vy, life, max, size;
  Color c;
  Particle(this.x, this.y, this.vx, this.vy, this.life, this.size, this.c)
      : max = life;
}

class FloatText {
  double x, y, life = 1.2;
  String t;
  Color c;
  FloatText(this.x, this.y, this.t, this.c);
}

enum Phase { menu, hero, settings, playing, paused, upgrade, over }

// ───────────────────────── game logic ─────────────────────────

class Game extends ChangeNotifier {
  final rng = Random();
  final phase = ValueNotifier<Phase>(Phase.menu);
  Size size = const Size(800, 360);
  double get ts => min(size.width / cols, size.height / rows);
  double get ox => (size.width - cols * ts) / 2;
  double get oy => (size.height - rows * ts) / 2;
  double get bu => size.height / 360;
  Offset get atkC => Offset(size.width - 72 * bu, size.height - 76 * bu);
  double get atkR => 46 * bu;
  Offset get dashC => Offset(size.width - 168 * bu, size.height - 48 * bu);
  double get dashR => 32 * bu;

  // settings / save
  int heroIdx = 0, diff = 1, bestRoom = 0, bestCoins = 0;
  bool vibrate = true;
  double clock = 0;

  // run
  List<List<int>> tiles = List.generate(rows, (_) => List.filled(cols, 1));
  final enemies = <Enemy>[];
  final projs = <Proj>[];
  final pickups = <Pickup>[];
  final parts = <Particle>[];
  final texts = <FloatText>[];
  Offset? chest;
  bool chestOpen = false;
  int room = 1, coins = 0, hp = 6, maxHp = 6, kills = 0;
  double px = 9.5, py = 7.5, inv = 0, flash = 0, shake = 0, roomT = 0;
  double dmgMul = 1, spdMul = 1, rateMul = 1, luck = 0;
  double atkCd = 0, dashT = 0, dashCd = 0, dashX = 1, dashY = 0;
  double fx = 1, fy = 0, slashT = 0, slashAng = 0;
  int face = 1;
  bool moving = false, doorOpen = false, cleared = false, spikeOn = false;
  double fade = 0;
  int fadeDir = 0;
  List<int> upOptions = [0, 1, 2];

  // input
  double jx = 0, jy = 0;
  bool attacking = false, joyActive = false;
  Offset joyOrigin = Offset.zero, joyPos = Offset.zero;

  HeroDef get hero => heroes[heroIdx];
  bool get isBoss => room % 5 == 0;
  double get dm => const [0.8, 1.0, 1.3][diff];

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      heroIdx = (p.getInt('hero') ?? 0).clamp(0, heroes.length - 1).toInt();
      diff = (p.getInt('diff') ?? 1).clamp(0, 2).toInt();
      vibrate = p.getBool('vib') ?? true;
      bestRoom = p.getInt('bestRoom') ?? 0;
      bestCoins = p.getInt('bestCoins') ?? 0;
    } catch (_) {}
  }

  Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('hero', heroIdx);
      await p.setInt('diff', diff);
      await p.setBool('vib', vibrate);
      await p.setInt('bestRoom', bestRoom);
      await p.setInt('bestCoins', bestCoins);
    } catch (_) {}
  }

  void _buzz(int k) {
    if (!vibrate) return;
    if (k == 0) HapticFeedback.selectionClick();
    if (k == 1) HapticFeedback.mediumImpact();
    if (k == 2) HapticFeedback.heavyImpact();
  }

  void go(Phase p) {
    attacking = false;
    joyActive = false;
    jx = 0;
    jy = 0;
    phase.value = p;
    notifyListeners();
  }

  void startRun() {
    maxHp = hero.hp;
    hp = maxHp;
    dmgMul = 1;
    spdMul = 1;
    rateMul = 1;
    luck = 0;
    room = 1;
    coins = 0;
    kills = 0;
    parts.clear();
    texts.clear();
    fade = 0;
    fadeDir = 0;
    inv = 0;
    flash = 0;
    dashT = 0;
    dashCd = 0;
    atkCd = 0;
    _build();
    go(Phase.playing);
  }

  void pickUpgrade(int i) {
    upgrades[upOptions[i]].fn(this);
    go(Phase.playing);
  }

  // ── room generation
  bool _free(int c, int r) => tiles[r][c] == 0;

  void _build() {
    tiles = List.generate(rows, (r) => List.generate(cols, (c) {
          return (r == 0 || r == rows - 1 || c == 0 || c == cols - 1) ? 1 : 0;
        }));
    tiles[0][doorC] = 4;
    enemies.clear();
    projs.clear();
    pickups.clear();
    chest = null;
    chestOpen = false;
    doorOpen = false;
    cleared = false;
    roomT = 0;
    px = cols / 2;
    py = rows - 1.5;
    dashT = 0;
    if (isBoss) {
      for (final p in const [[4, 2], [14, 2], [4, 6], [14, 6]]) {
        tiles[p[1]][p[0]] = 2;
      }
      final kind = ((room ~/ 5) % 2 == 1) ? 0 : 1;
      final e = Enemy(4, kind, cols / 2, 2.6, (40 + room * 5) * dm,
          kind == 0 ? 0.85 : 0.8, 1.5 * const [0.9, 1.0, 1.12][diff]);
      e.spawn = 1.2;
      enemies.add(e);
      return;
    }
    final np = 2 + rng.nextInt(4);
    for (int i = 0; i < np; i++) {
      final c = 2 + rng.nextInt(cols - 4), r = 2 + rng.nextInt(rows - 4);
      if (r >= 6 && (c - 9).abs() <= 3) continue;
      if (r <= 2 && (c - 9).abs() <= 2) continue;
      tiles[r][c] = 2;
    }
    final ns = rng.nextInt(4);
    for (int i = 0; i < ns; i++) {
      final c = 2 + rng.nextInt(cols - 4), r = 2 + rng.nextInt(rows - 4);
      if (r >= 6 && (c - 9).abs() <= 3) continue;
      if (_free(c, r)) tiles[r][c] = 3;
    }
    final n = min(3 + room ~/ 2 + rng.nextInt(3), 12);
    for (int i = 0; i < n; i++) {
      for (int tries = 0; tries < 30; tries++) {
        final c = 1 + rng.nextInt(cols - 2), r = 1 + rng.nextInt(rows - 2);
        if (tiles[r][c] != 0) continue;
        if (hypot(c + 0.5 - px, r + 0.5 - py) < 3.8) continue;
        enemies.add(_mk(_pick(), c + 0.5, r + 0.5));
        break;
      }
    }
    if (rng.nextDouble() < 0.3) {
      for (int tries = 0; tries < 30; tries++) {
        final c = 1 + rng.nextInt(cols - 2), r = 1 + rng.nextInt(rows - 2);
        if (tiles[r][c] == 0 && hypot(c + 0.5 - px, r + 0.5 - py) > 2.5) {
          chest = Offset(c + 0.5, r + 0.5);
          break;
        }
      }
    }
  }

  int _pick() {
    final w = <int>[0, 0];
    if (room >= 2) w.addAll([1, 1]);
    if (room >= 3) w.addAll([2, 2]);
    if (room >= 4) w.addAll([3, 3]);
    return w[rng.nextInt(w.length)];
  }

  Enemy _mk(int type, double x, double y) {
    final sc = (1 + room * 0.07) * dm;
    final sp = const [0.9, 1.0, 1.12][diff];
    switch (type) {
      case 1:
        return Enemy(1, 0, x, y, 1 * sc, 0.25, 3.2 * sp);
      case 2:
        return Enemy(2, 0, x, y, 4 * sc, 0.32, 1.9 * sp);
      case 3:
        return Enemy(3, 0, x, y, 3 * sc, 0.3, 1.6 * sp)..cd = 1.5;
      default:
        return Enemy(0, 0, x, y, 2 * sc, 0.32, 2.2 * sp);
    }
  }

  // ── collisions
  bool _solid(double x, double y, double r) {
    final c0 = (x - r).floor(), c1 = (x + r).floor();
    final r0 = (y - r).floor(), r1 = (y + r).floor();
    for (int rr = r0; rr <= r1; rr++) {
      for (int cc = c0; cc <= c1; cc++) {
        if (rr < 0 || cc < 0 || rr >= rows || cc >= cols) return true;
        final t = tiles[rr][cc];
        if (t == 1 || t == 2 || (t == 4 && !doorOpen)) return true;
      }
    }
    return false;
  }

  bool _solidPt(double x, double y) => _solid(x, y, 0.01);

  void _moveP(double dx, double dy) {
    if (!_solid(px + dx, py, 0.28)) px += dx;
    if (!_solid(px, py + dy, 0.28)) py += dy;
  }

  void _moveE(Enemy e, double dx, double dy) {
    final cr = min(e.r, 0.45);
    if (!_solid(e.x + dx, e.y, cr)) e.x += dx;
    if (!_solid(e.x, e.y + dy, cr)) e.y += dy;
  }

  // ── fx
  void _sparks(double x, double y, int n, Color c, {double sz = 0.07}) {
    for (int i = 0; i < n; i++) {
      final a = rng.nextDouble() * pi * 2, v = 1 + rng.nextDouble() * 4;
      parts.add(Particle(x, y, cos(a) * v, sin(a) * v,
          0.25 + rng.nextDouble() * 0.35, sz * (0.6 + rng.nextDouble()), c));
    }
  }

  void _say(double x, double y, String s, Color c) =>
      texts.add(FloatText(x, y, s, c));

  // ── player actions
  void dash() {
    if (phase.value != Phase.playing || dashCd > 0 || dashT > 0) return;
    final l = moving ? hypot(jx, jy) : 1.0;
    dashX = moving ? jx / l : face.toDouble();
    dashY = moving ? jy / l : 0;
    dashT = 0.16;
    dashCd = hero.dashCd;
    inv = max(inv, 0.3);
  }

  void _attack() {
    final h = hero;
    Enemy? tg;
    double bd = h.melee ? 2.2 : 99;
    for (final e in enemies) {
      if (!e.alive || e.spawn > 0) continue;
      final d = hypot(e.x - px, e.y - py);
      if (d < bd) {
        bd = d;
        tg = e;
      }
    }
    double dx = fx, dy = fy;
    if (tg != null) {
      dx = tg.x - px;
      dy = tg.y - py;
      final l = hypot(dx, dy);
      if (l > 0.001) {
        dx /= l;
        dy /= l;
      }
    }
    if (dx.abs() > 0.1) face = dx > 0 ? 1 : -1;
    fx = dx;
    fy = dy;
    final dmg = h.dmg * dmgMul;
    if (h.melee) {
      slashT = 0.2;
      slashAng = atan2(dy, dx);
      final crit = heroIdx == 3 && rng.nextDouble() < 0.3;
      for (final e in enemies) {
        if (!e.alive || e.spawn > 0) continue;
        final ex = e.x - px, ey = e.y - py, d = hypot(ex, ey);
        if (d > h.reach + e.r) continue;
        var da = atan2(ey, ex) - slashAng;
        while (da > pi) {
          da -= 2 * pi;
        }
        while (da < -pi) {
          da += 2 * pi;
        }
        if (d > 0.01 && da.abs() > 1.2) continue;
        _hitEnemy(e, crit ? dmg * 2.5 : dmg, dx, dy);
      }
    } else {
      final mage = heroIdx == 1;
      projs.add(Proj(px + dx * 0.5, py - 0.2 + dy * 0.5, dx * h.bspeed,
          dy * h.bspeed, dmg, mage ? 0.22 : 0.12, mage ? 1 : 0, true,
          splash: mage ? 0.85 : 0));
    }
  }

  void _hitEnemy(Enemy e, double dmg, double dx, double dy) {
    e.hp -= dmg;
    e.flash = 0.12;
    if (e.type != 4) {
      e.kx = dx * 6;
      e.ky = dy * 6;
    }
    _sparks(e.x, e.y, 4, const Color(0xFFFFE082));
    _say(e.x, e.y - e.r, '${dmg.round()}', Colors.white);
    if (e.hp <= 0) _kill(e);
  }

  void _splash(Proj p) {
    _sparks(p.x, p.y, 22, const Color(0xFF80D8FF), sz: 0.1);
    for (final e in enemies) {
      if (e.alive && e.spawn <= 0 && hypot(e.x - p.x, e.y - p.y) < p.splash + e.r) {
        _hitEnemy(e, p.dmg, e.x - p.x, e.y - p.y);
      }
    }
  }

  void _kill(Enemy e) {
    kills++;
    _buzz(0);
    final col = const [
      Color(0xFF5CD65C),
      Color(0xFF90A4AE),
      Color(0xFF7CB342),
      Color(0xFFECEFF1),
      Color(0xFFE53935)
    ][e.type];
    _sparks(e.x, e.y, e.type == 4 ? 60 : 14, col, sz: e.type == 4 ? 0.14 : 0.08);
    final n = e.type == 4 ? 12 : (e.type >= 2 ? 2 : 1) + (rng.nextDouble() < luck ? 1 : 0);
    for (int i = 0; i < n; i++) {
      pickups.add(Pickup(e.x + (rng.nextDouble() - 0.5) * 0.8,
          e.y + (rng.nextDouble() - 0.5) * 0.8, 0));
    }
    if (e.type == 4 || rng.nextDouble() < 0.1 + luck * 0.5) {
      pickups.add(Pickup(e.x, e.y, 1));
    }
  }

  void _hurt(int d) {
    if (inv > 0 || hp <= 0) return;
    hp -= d;
    inv = 1.0;
    flash = 1;
    shake = 0.3;
    _buzz(2);
    _sparks(px, py, 12, const Color(0xFFFF5252));
    if (hp <= 0) {
      if (room > bestRoom) bestRoom = room;
      if (coins > bestCoins) bestCoins = coins;
      save();
      go(Phase.over);
    }
  }

  // ── enemy ai
  void _shoot(Enemy e, double ang, double spd, int kind, double r) {
    projs.add(Proj(e.x, e.y, cos(ang) * spd, sin(ang) * spd, 1, r, kind, false));
  }

  void _enemy(Enemy e, double dt) {
    e.t += dt;
    e.flash = max(0.0, e.flash - dt);
    if (e.spawn > 0) {
      e.spawn -= dt;
      return;
    }
    if (e.kx != 0 || e.ky != 0) {
      _moveE(e, e.kx * dt, e.ky * dt);
      final k = max(0.0, 1 - 9 * dt);
      e.kx *= k;
      e.ky *= k;
      if (hypot(e.kx, e.ky) < 0.1) {
        e.kx = 0;
        e.ky = 0;
      }
    }
    final dx = px - e.x, dy = py - e.y, d = hypot(dx, dy) + 0.0001;
    final ux = dx / d, uy = dy / d, sp = e.speed;
    switch (e.type) {
      case 0:
        e.cd -= dt;
        if (e.cd <= 0) {
          e.cd = 1.2 + rng.nextDouble() * 0.6;
          e.hop = 0.45;
        }
        if (e.hop > 0) {
          e.hop -= dt;
          _moveE(e, ux * sp * 2 * dt, uy * sp * 2 * dt);
        }
        break;
      case 1:
        final w = sin(e.t * 7) * 0.5;
        _moveE(e, (ux - uy * w) * sp * dt, (uy + ux * w) * sp * dt);
        break;
      case 2:
        _moveE(e, ux * sp * dt, uy * sp * dt);
        break;
      case 3:
        final s = d < 3.5 ? -1.0 : (d > 5.5 ? 1.0 : 0.0);
        _moveE(e, (ux * s - uy * 0.5) * sp * dt, (uy * s + ux * 0.5) * sp * dt);
        e.cd -= dt;
        if (e.cd <= 0 && d < 10) {
          e.cd = 2.4;
          _shoot(e, atan2(dy, dx), 4.2, 2, 0.14);
        }
        break;
      default:
        e.cd -= dt;
        e.cd2 -= dt;
        if (e.kind == 0) {
          if (e.cd <= 0) {
            e.cd = 1.6;
            e.hop = 0.7;
          }
          if (e.hop > 0) {
            e.hop -= dt;
            _moveE(e, ux * sp * 2 * dt, uy * sp * 2 * dt);
          }
          if (e.cd2 <= 0) {
            final rage = e.hp < e.maxHp * 0.5;
            e.cd2 = rage ? 3.0 : 5.0;
            if (rage) {
              for (int i = 0; i < 8; i++) {
                _shoot(e, i * pi / 4, 3, 4, 0.18);
              }
            } else if (enemies.length < 9) {
              for (final s in const [-1.2, 1.2]) {
                final m = _mk(0, e.x + s, e.y + 0.6);
                if (!_solid(m.x, m.y, 0.3)) enemies.add(m..spawn = 0.5);
              }
            }
          }
        } else {
          if (e.dash > 0) {
            e.dash -= dt;
            _moveE(e, e.dxv * 6 * dt, e.dyv * 6 * dt);
          } else {
            _moveE(e, ux * sp * 0.8 * dt, uy * sp * 0.8 * dt);
            if (e.cd <= 0) {
              e.cd = 2.4;
              final base = atan2(dy, dx);
              for (int i = -2; i <= 2; i++) {
                _shoot(e, base + i * 0.28, 4.2, 3, 0.2);
              }
            }
            if (e.cd2 <= 0) {
              e.cd2 = 7;
              e.dash = 0.7;
              e.dxv = ux;
              e.dyv = uy;
            }
          }
        }
    }
    if (hypot(px - e.x, py - e.y) < e.r * 0.8 + 0.26) _hurt(1);
  }

  // ── main update
  void update(double dt) {
    clock += dt;
    final ph = phase.value;
    if (ph == Phase.paused || ph == Phase.upgrade) return;
    if (ph != Phase.playing) {
      notifyListeners();
      return;
    }
    if (fadeDir == 1) {
      fade += dt * 4;
      if (fade >= 1) {
        fade = 1;
        room++;
        if (room > bestRoom) {
          bestRoom = room;
          save();
        }
        _build();
        fadeDir = -1;
      }
      notifyListeners();
      return;
    } else if (fadeDir == -1) {
      fade -= dt * 4;
      if (fade <= 0) {
        fade = 0;
        fadeDir = 0;
      }
    }
    roomT += dt;
    inv = max(0.0, inv - dt);
    flash = max(0.0, flash - dt * 2);
    shake = max(0.0, shake - dt);
    slashT = max(0.0, slashT - dt);
    dashCd = max(0.0, dashCd - dt);
    spikeOn = (clock % 3.0) > 2.0;

    final ml = hypot(jx, jy);
    moving = ml > 0.1;
    if (dashT > 0) {
      dashT -= dt;
      _moveP(dashX * 11 * dt, dashY * 11 * dt);
      _sparks(px, py, 1, const Color(0x99B3E5FC));
    } else if (moving) {
      final sp = hero.speed * spdMul;
      _moveP(jx * sp * dt, jy * sp * dt);
      if (jx.abs() > 0.2) face = jx > 0 ? 1 : -1;
      fx = jx / ml;
      fy = jy / ml;
    }
    atkCd -= dt;
    if (attacking && atkCd <= 0 && dashT <= 0) {
      _attack();
      atkCd = 1 / (hero.rate * rateMul);
    } else if (!attacking && atkCd < 0) {
      atkCd = 0;
    }

    final cx = px.floor().clamp(0, cols - 1).toInt(), cy = py.floor().clamp(0, rows - 1).toInt();
    if (tiles[cy][cx] == 3 && spikeOn) _hurt(1);

    for (int i = 0; i < enemies.length; i++) {
      if (enemies[i].alive) _enemy(enemies[i], dt);
    }
    for (int i = 0; i < enemies.length; i++) {
      for (int j = i + 1; j < enemies.length; j++) {
        final a = enemies[i], b = enemies[j];
        if (!a.alive || !b.alive) continue;
        final dx = b.x - a.x, dy = b.y - a.y, d = hypot(dx, dy);
        final m = (min(a.r, 0.45) + min(b.r, 0.45)) * 0.8;
        if (d < m && d > 0.001) {
          final k = (m - d) * 0.5 / d;
          _moveE(a, -dx * k, -dy * k);
          _moveE(b, dx * k, dy * k);
        }
      }
    }

    for (final p in projs) {
      p.x += p.vx * dt;
      p.y += p.vy * dt;
      p.life -= dt;
      if (_solidPt(p.x, p.y)) {
        p.life = 0;
        if (p.friendly && p.splash > 0) {
          _splash(p);
        } else {
          _sparks(p.x, p.y, 4, const Color(0xFFBDBDBD), sz: 0.05);
        }
        continue;
      }
      if (p.friendly) {
        for (final e in enemies) {
          if (!e.alive || e.spawn > 0) continue;
          if (hypot(e.x - p.x, e.y - p.y) < e.r * 0.9 + p.r) {
            if (p.splash > 0) {
              _splash(p);
            } else {
              _hitEnemy(e, p.dmg, p.vx.sign, p.vy.sign);
            }
            p.life = 0;
            break;
          }
        }
      } else if (hypot(px - p.x, py - p.y) < 0.28 + p.r) {
        p.life = 0;
        _hurt(1);
      }
    }
    projs.removeWhere((p) => p.life <= 0);
    enemies.removeWhere((e) => !e.alive);

    for (final k in pickups) {
      k.t += dt;
      final d = hypot(px - k.x, py - k.y);
      if (k.t > 0.3 && d < 2.0) {
        k.x += (px - k.x) / d * 6 * dt;
        k.y += (py - k.y) / d * 6 * dt;
      }
      if (k.t > 0.2 && d < 0.45) {
        if (k.type == 0) {
          coins++;
          _buzz(0);
          k.t = -99;
        } else if (hp < maxHp) {
          hp++;
          _say(px, py - 0.6, '+♥', const Color(0xFFFF5252));
          k.t = -99;
        }
      }
    }
    pickups.removeWhere((k) => k.t == -99);

    final ch = chest;
    if (ch != null && !chestOpen && hypot(px - ch.dx, py - ch.dy) < 0.8) {
      chestOpen = true;
      _buzz(1);
      for (int i = 0; i < 6 + rng.nextInt(7); i++) {
        pickups.add(Pickup(ch.dx + (rng.nextDouble() - 0.5), ch.dy + 0.3, 0));
      }
      if (rng.nextDouble() < 0.35) pickups.add(Pickup(ch.dx, ch.dy + 0.5, 1));
      _sparks(ch.dx, ch.dy, 14, const Color(0xFFFFD54F));
    }

    for (final p in parts) {
      p.x += p.vx * dt;
      p.y += p.vy * dt;
      p.vx *= max(0.0, 1 - 3 * dt);
      p.vy *= max(0.0, 1 - 3 * dt);
      p.life -= dt;
    }
    parts.removeWhere((p) => p.life <= 0);
    for (final f in texts) {
      f.y -= 0.8 * dt;
      f.life -= dt;
    }
    texts.removeWhere((f) => f.life <= 0);

    if (!cleared && enemies.isEmpty && roomT > 0.4 && phase.value == Phase.playing) {
      cleared = true;
      doorOpen = true;
      _say(cols / 2, 2.2, 'الباب مفتوح!', const Color(0xFFFFD54F));
      if (isBoss) hp = min(maxHp, hp + 2);
      if (room % 2 == 0 || isBoss) {
        final all = List<int>.generate(upgrades.length, (i) => i)..shuffle(rng);
        upOptions = all.take(3).toList();
        go(Phase.upgrade);
        return;
      }
    }
    if (doorOpen && fadeDir == 0 && py < 0.9 && (px - 9.5).abs() < 0.7) {
      fadeDir = 1;
    }
    notifyListeners();
  }
}

// ───────────────────────── drawing helpers ─────────────────────────

void rc(Canvas c, double x, double y, double w, double h, Color col) =>
    c.drawRect(Rect.fromLTWH(x, y, w, h), Paint()..color = col);

void drawText(Canvas c, String s, Offset o, double size, Color col,
    {int mode = 0, double opacity = 1}) {
  final tp = TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
        color: col.withOpacity(opacity.clamp(0.0, 1.0).toDouble()),
        fontSize: size,
        fontWeight: FontWeight.w800,
        shadows: const [
          Shadow(color: Colors.black87, blurRadius: 3, offset: Offset(0, 1.5))
        ],
      ),
    ),
    textDirection: TextDirection.rtl,
  )..layout();
  final dx = mode == 0 ? o.dx : o.dx - tp.width / 2;
  final dy = mode == 2 ? o.dy - tp.height / 2 : o.dy;
  tp.paint(c, Offset(dx, dy));
}

void pix(Canvas c, List<String> g, double x, double y, double p,
    Map<String, Color> pal) {
  for (int j = 0; j < g.length; j++) {
    for (int i = 0; i < g[j].length; i++) {
      final col = pal[g[j][i]];
      if (col != null) rc(c, x + i * p, y + j * p, p + 0.6, p + 0.6, col);
    }
  }
}

const heartG = ['.XX.XX.', 'XWXXXXX', 'XXXXXXX', '.XXXXX.', '..XXX..', '...X...'];

void shadow(Canvas c, double w, double p) => c.drawOval(
    Rect.fromCenter(center: Offset.zero, width: w * p, height: 3.5 * p),
    Paint()..color = Colors.black38);

void drawHero(Canvas c, int k, double cx, double cy, double p, int face,
    double t, bool moving) {
  c.save();
  c.translate(cx, cy);
  c.scale(face.toDouble(), 1);
  void r(double x, double y, double w, double h, Color col) =>
      rc(c, x * p, y * p, w * p, h * p, col);
  shadow(c, 11, p);
  if (moving) c.translate(0, -sin(t * 14).abs() * p);
  final s = moving && sin(t * 14) > 0;
  final legC = const [
    Color(0xFF5D4037),
    Color(0xFF3B2A5A),
    Color(0xFF3E2F1C),
    Color(0xFF241C38)
  ][k];
  r(-3, s ? -2.5 : -3, 2, s ? 2.5 : 3, legC);
  r(1, s ? -3 : -2.5, 2, s ? 3 : 2.5, legC);
  switch (k) {
    case 0:
      r(-5.5, -9, 2.5, 6, const Color(0xFF9B1C1C));
      r(-4, -9, 8, 6, const Color(0xFF9AA3B2));
      r(-4, -5, 8, 1, const Color(0xFF6D4C41));
      r(-4.5, -9.5, 9, 1.8, const Color(0xFFD32F2F));
      r(-3, -14, 6, 5, skin);
      r(-3.5, -15, 7, 2.5, const Color(0xFF6D3B1F));
      r(-3, -16.5, 1.6, 2, const Color(0xFF6D3B1F));
      r(-0.8, -17, 1.6, 2.5, const Color(0xFF6D3B1F));
      r(1.4, -16.5, 1.6, 2, const Color(0xFF6D3B1F));
      r(4, -11, 1.4, 9, const Color(0xFFCFD8DC));
      r(3, -3.2, 3.4, 1, const Color(0xFFFFCA28));
      r(4.2, -2.2, 1, 2, const Color(0xFF5D4037));
      break;
    case 1:
      r(-4, -13, 1.5, 7, const Color(0xFF7E57C2));
      r(-4.5, -9, 9, 7, const Color(0xFF5E35B1));
      r(-4.5, -3, 9, 1, const Color(0xFFFFCA28));
      r(-3, -14, 6, 5, skin);
      r(-5.5, -14.5, 11, 1.6, const Color(0xFF4527A0));
      r(-3.2, -18, 6.4, 3.6, const Color(0xFF512DA8));
      r(-1.5, -20, 3, 2, const Color(0xFF512DA8));
      r(-3.2, -15.6, 6.4, 1, const Color(0xFFFFCA28));
      r(5, -15, 1.2, 14, const Color(0xFF6D4C41));
      c.drawCircle(Offset(5.6 * p, -16 * p), 2 * p, Paint()..color = const Color(0xFF4FC3F7));
      break;
    case 2:
      r(-5.5, -10, 2.2, 6, const Color(0xFF6D4C41));
      r(-5, -11.5, 0.8, 1.5, const Color(0xFFCFD8DC));
      r(-3.9, -11.5, 0.8, 1.5, const Color(0xFFCFD8DC));
      r(-4, -9, 8, 6, const Color(0xFF2E7D32));
      r(-4, -5, 8, 1, const Color(0xFF5D4037));
      r(-3, -14, 6, 5, skin);
      r(-3.8, -15.5, 7.6, 3, const Color(0xFF388E3C));
      r(-3.8, -13, 1.2, 4, const Color(0xFF388E3C));
      c.drawArc(Rect.fromCenter(center: Offset(5 * p, -8 * p), width: 5 * p, height: 12 * p),
          -pi / 2, pi, false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2 * p
            ..color = const Color(0xFF8D6E63));
      r(5, -14, 0.4, 12, const Color(0xFFE0E0E0));
      break;
    default:
      r(-4.5, -9, 9, 6.5, const Color(0xFF2D2447));
      r(-4, -8, 2, 1.4, const Color(0xFF7E57C2));
      r(-3, -14, 6, 5, skin);
      r(-3, -11.2, 6, 2.4, ink);
      r(-4, -15.5, 8, 3, const Color(0xFF3B2F63));
      r(-4, -13, 1.4, 5, const Color(0xFF3B2F63));
      r(4, -8, 4, 1.2, const Color(0xFFCFD8DC));
      r(3.4, -8.5, 1, 2.2, const Color(0xFF6D4C41));
  }
  if (k == 3) {
    r(0.4, -12.8, 1.2, 1.2, Colors.white);
    r(2, -12.8, 1.2, 1.2, Colors.white);
  } else {
    r(0.2, -12.2, 1.2, 1.6, ink);
    r(2, -12.2, 1.2, 1.6, ink);
  }
  c.restore();
}

void drawSlime(Canvas c, double cx, double cy, double p, double t,
    {Color col = const Color(0xFF5CD65C), bool crown = false}) {
  c.save();
  c.translate(cx, cy);
  shadow(c, 13, p);
  final sq = 1 + 0.08 * sin(t * 6);
  final w = 13 * p / sq, h = 9 * p * sq;
  c.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(-w / 2, -h, w, h), Radius.circular(4.5 * p)),
      Paint()..color = col);
  rc(c, -w / 2 + 2 * p, -h + 1.5 * p, 3 * p, 1.5 * p, Colors.white54);
  for (final ex in const [-3.0, 1.0]) {
    rc(c, ex * p, -h + 3 * p, 2.4 * p, 2.8 * p, Colors.white);
    rc(c, (ex + 1) * p, -h + 4 * p, 1.3 * p, 1.8 * p, ink);
  }
  if (crown) {
    const g = Color(0xFFFFCA28);
    rc(c, -4 * p, -h - 1.5 * p, 8 * p, 1.8 * p, g);
    for (final sx in const [-4.0, -0.8, 2.4]) {
      rc(c, sx * p, -h - 3.6 * p, 1.6 * p, 2.2 * p, g);
    }
  }
  c.restore();
}

void drawRat(Canvas c, double cx, double cy, double p, double t, int face) {
  c.save();
  c.translate(cx, cy);
  c.scale(face.toDouble(), 1);
  shadow(c, 11, p);
  void r(double x, double y, double w, double h, Color col) =>
      rc(c, x * p, y * p, w * p, h * p, col);
  const body = Color(0xFF7C8796), pink = Color(0xFFF48FB1);
  final wag = sin(t * 12);
  c.drawLine(Offset(-5 * p, -2.5 * p), Offset(-9 * p, (-3 + wag) * p),
      Paint()
        ..color = pink
        ..strokeWidth = p);
  r(-5, -5.5, 10, 5, body);
  r(3, -6, 4, 4, body);
  r(6.5, -4.5, 1.2, 1.4, pink);
  r(3.5, -8, 1.8, 2, pink);
  r(5, -5, 1.1, 1.1, const Color(0xFFE53935));
  r(-3, -0.8, 1.4, 1, ink);
  r(2, -0.8, 1.4, 1, ink);
  c.restore();
}

void drawGoblin(Canvas c, double cx, double cy, double p, double t, int face) {
  c.save();
  c.translate(cx, cy);
  c.scale(face.toDouble(), 1);
  shadow(c, 11, p);
  void r(double x, double y, double w, double h, Color col) =>
      rc(c, x * p, y * p, w * p, h * p, col);
  const g = Color(0xFF7CB342);
  final s = sin(t * 9) > 0;
  r(-2.5, s ? -2.5 : -3, 2, s ? 2.5 : 3, g);
  r(0.5, s ? -3 : -2.5, 2, s ? 3 : 2.5, g);
  r(-3.5, -6, 7, 3, const Color(0xFF6D4C41));
  r(-3.5, -9, 7, 3.5, g);
  r(-3.5, -14, 7, 5.5, g);
  r(-6, -13, 2.5, 1.6, g);
  r(3.5, -13, 2.5, 1.6, g);
  r(0, -12.5, 1.5, 1.5, const Color(0xFFFFEB3B));
  r(2, -12.5, 1.5, 1.5, const Color(0xFFFFEB3B));
  r(0.6, -12.2, 0.7, 0.9, const Color(0xFFD50000));
  r(2.6, -12.2, 0.7, 0.9, const Color(0xFFD50000));
  r(-1, -10.5, 4, 0.8, Colors.white);
  r(4.5, -10, 2, 8, const Color(0xFF6D4C41));
  r(4, -12, 3, 3.5, const Color(0xFF5D4037));
  c.restore();
}

void drawSkeleton(Canvas c, double cx, double cy, double p, double t, int face) {
  c.save();
  c.translate(cx, cy);
  c.scale(face.toDouble(), 1);
  shadow(c, 10, p);
  void r(double x, double y, double w, double h, Color col) =>
      rc(c, x * p, y * p, w * p, h * p, col);
  const b = Color(0xFFECEFF1);
  r(-2, -3.5, 1, 3.5, b);
  r(1, -3.5, 1, 3.5, b);
  r(-2.5, -5, 5, 1.5, b);
  r(-0.5, -10, 1, 5, b);
  for (final y in const [-9.5, -8.0, -6.5]) {
    r(-3, y, 6, 1, b);
  }
  r(-4.5, -9.5, 1, 5, b);
  r(3.5, -9.5, 1, 5, b);
  r(-3, -15, 6, 5.5, b);
  r(-1.8, -13.5, 1.6, 1.8, ink);
  r(0.4, -13.5, 1.6, 1.8, ink);
  r(-1.5, -11, 3, 0.6, ink);
  r(4.5, -13, 1, 6, const Color(0xFFBCAAA4));
  c.restore();
}

void drawDragon(Canvas c, double cx, double cy, double p, double t, int face) {
  c.save();
  c.translate(cx, cy);
  c.scale(face.toDouble(), 1);
  shadow(c, 22, p);
  void r(double x, double y, double w, double h, Color col) =>
      rc(c, x * p, y * p, w * p, h * p, col);
  final fl = sin(t * 5) * 4;
  final wing = Path()
    ..moveTo(-4 * p, -12 * p)
    ..lineTo(-14 * p, (-22 + fl) * p)
    ..lineTo(-10 * p, (-14 + fl * 0.5) * p)
    ..lineTo(-16 * p, (-14 + fl * 0.5) * p)
    ..lineTo(-6 * p, -6 * p)
    ..close();
  c.drawPath(wing, Paint()..color = const Color(0xFF8E1A1A));
  final tail = Path()
    ..moveTo(-9 * p, -8 * p)
    ..lineTo(-18 * p, -2 * p)
    ..lineTo(-9 * p, -3 * p)
    ..close();
  c.drawPath(tail, Paint()..color = const Color(0xFFB71C1C));
  c.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(-9 * p, -14 * p, 18 * p, 12 * p), Radius.circular(4 * p)),
      Paint()..color = const Color(0xFFD32F2F));
  r(-6, -8, 12, 5, const Color(0xFFFFCC80));
  r(-7, -3, 3, 3, const Color(0xFFB71C1C));
  r(3, -3, 3, 3, const Color(0xFFB71C1C));
  c.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(5 * p, -21 * p, 11 * p, 8 * p), Radius.circular(2 * p)),
      Paint()..color = const Color(0xFFE53935));
  r(7, -24, 1.6, 3.5, const Color(0xFFFFE0B2));
  r(11.5, -24, 1.6, 3.5, const Color(0xFFFFE0B2));
  r(11, -18.5, 2.2, 2.2, const Color(0xFFFFEB3B));
  r(12, -18.2, 1, 1.8, ink);
  r(15, -16.5, 1, 1, ink);
  c.restore();
}

void drawChest(Canvas c, double cx, double cy, double p, bool open) {
  void r(double x, double y, double w, double h, Color col) =>
      rc(c, cx + x * p, cy + y * p, w * p, h * p, col);
  r(-6, -9, 12, 9, const Color(0xFF8D5524));
  r(-6, open ? -14 : -12, 12, open ? 4 : 4, const Color(0xFFA0642B));
  r(-6, -6, 12, 1.2, const Color(0xFFFFCA28));
  r(-1, -7, 2, 3, open ? const Color(0xFF4E342E) : const Color(0xFFFFCA28));
  if (open) r(-5, -9, 10, 2, const Color(0xFFFFD54F));
}

void drawCoin(Canvas c, double cx, double cy, double r, double t) {
  final w = r * (0.35 + 0.65 * cos(t * 5).abs());
  c.drawOval(Rect.fromCenter(center: Offset(cx, cy), width: w * 2, height: r * 2),
      Paint()..color = const Color(0xFFFFB300));
  c.drawOval(Rect.fromCenter(center: Offset(cx, cy), width: w * 1.2, height: r * 1.3),
      Paint()..color = const Color(0xFFFFE082));
}

// ───────────────────────── painter ─────────────────────────

class GamePainter extends CustomPainter {
  final Game g;
  GamePainter(this.g) : super(repaint: g);

  @override
  void paint(Canvas c, Size s) {
    final ph = g.phase.value;
    if (ph == Phase.menu || ph == Phase.hero || ph == Phase.settings) {
      _menuBg(c, s);
    } else {
      _world(c, s);
    }
  }

  void _menuBg(Canvas c, Size s) {
    final rect = Offset.zero & s;
    c.drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF14103A), Color(0xFF3B2A6B), Color(0xFF6A3F78)],
          ).createShader(rect));
    final t = g.clock;
    for (int i = 0; i < 50; i++) {
      final x = ((i * 97) % 100) / 100 * s.width;
      final y = ((i * 57) % 60) / 100 * s.height;
      final a = 0.4 + 0.6 * (0.5 + 0.5 * sin(t * 2 + i));
      c.drawCircle(Offset(x, y), 1.3, Paint()..color = Colors.white.withOpacity(a));
    }
    final h = s.height, w = s.width;
    c.drawCircle(Offset(w * 0.22, h * 0.3), h * 0.15, Paint()..color = const Color(0xFFFFE0A3));
    c.drawCircle(Offset(w * 0.2, h * 0.27), h * 0.03, Paint()..color = const Color(0x22000000));
    c.drawCircle(Offset(w * 0.25, h * 0.34), h * 0.045, Paint()..color = const Color(0x22000000));
    final mt = Path()
      ..moveTo(0, h * 0.78)
      ..lineTo(w * 0.18, h * 0.55)
      ..lineTo(w * 0.35, h * 0.72)
      ..lineTo(w * 0.55, h * 0.5)
      ..lineTo(w * 0.78, h * 0.7)
      ..lineTo(w, h * 0.52)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    c.drawPath(mt, Paint()..color = const Color(0xFF2A2250));
    // castle
    final cxk = w * 0.86, base = h * 0.7;
    const dk = Color(0xFF1E1840);
    rc(c, cxk - w * 0.05, base - h * 0.2, w * 0.1, h * 0.2, dk);
    for (final dx in const [-0.07, 0.0, 0.07]) {
      final tx = cxk + w * dx;
      final th = h * (dx == 0 ? 0.36 : 0.28);
      rc(c, tx - w * 0.02, base - th, w * 0.04, th, dk);
      final roof = Path()
        ..moveTo(tx - w * 0.028, base - th)
        ..lineTo(tx, base - th - h * 0.1)
        ..lineTo(tx + w * 0.028, base - th)
        ..close();
      c.drawPath(roof, Paint()..color = dk);
      final fl = 0.6 + 0.4 * sin(t * 6 + dx * 30);
      rc(c, tx - 2, base - th + h * 0.05, 4, 7, Color.fromRGBO(255, 82, 82, fl));
    }
    rc(c, cxk - 5, base - h * 0.08, 10, h * 0.08, const Color(0xFFFF5252));
    rc(c, 0, h * 0.84, w, h * 0.16, const Color(0xFF1F3B2A));
    rc(c, 0, h * 0.84, w, 4, const Color(0xFF3F7A45));
    final u = h / 360;
    rc(c, w * 0.03, h * 0.74, w * 0.2, h * 0.12, const Color(0xFF5D4B6B));
    drawHero(c, 0, w * 0.12, h * 0.74, 4.2 * u, 1, t, false);
    drawSlime(c, w * 0.72, h * 0.93, 3.6 * u, t);
    drawSkeleton(c, w * 0.8, h * 0.93, 3.6 * u, t, -1);
    drawGoblin(c, w * 0.9, h * 0.93, 3.6 * u, t, -1);
  }

  void _world(Canvas c, Size s) {
    final ts = g.ts, ox = g.ox, oy = g.oy, bu = g.bu;
    c.drawRect(Offset.zero & s, Paint()..color = const Color(0xFF14111F));
    c.save();
    if (g.shake > 0) {
      c.translate((g.rng.nextDouble() - 0.5) * g.shake * ts * 0.4,
          (g.rng.nextDouble() - 0.5) * g.shake * ts * 0.4);
    }
    final p = ts / 16;
    for (int r = 0; r < rows; r++) {
      for (int k = 0; k < cols; k++) {
        final x = ox + k * ts, y = oy + r * ts, t = g.tiles[r][k];
        if (t == 1) {
          rc(c, x, y, ts + 0.5, ts + 0.5, const Color(0xFF6B6985));
          final off = (r + k) % 2 == 0 ? 0.0 : ts / 2;
          final lp = Paint()
            ..color = const Color(0xFF4D4B66)
            ..strokeWidth = max(1.0, p * 0.6);
          c.drawLine(Offset(x, y + ts / 2), Offset(x + ts, y + ts / 2), lp);
          c.drawLine(Offset(x + off, y), Offset(x + off, y + ts / 2), lp);
          c.drawLine(Offset(x + (ts / 2 + off) % ts, y + ts / 2),
              Offset(x + (ts / 2 + off) % ts, y + ts), lp);
          rc(c, x, y, ts, p * 1.5, const Color(0xFF8D8BA6));
          continue;
        }
        final alt = (r + k) % 2 == 0;
        rc(c, x, y, ts + 0.5, ts + 0.5,
            alt ? const Color(0xFF4B4A66) : const Color(0xFF454462));
        final hsh = ((k * 73856093) ^ (r * 19349663)) & 0xFF;
        if (hsh < 22) {
          rc(c, x + (hsh % 9 + 3) * p, y + (hsh % 7 + 3) * p, 4 * p, p * 0.8, const Color(0xFF383753));
        } else if (hsh < 36) {
          rc(c, x + (hsh % 8 + 2) * p, y + (hsh % 6 + 4) * p, 1.6 * p, 1.2 * p, const Color(0xFF5A5976));
        }
        if (t == 2) {
          rc(c, x + 2 * p, y + 12.5 * p, 12 * p, 2 * p, Colors.black38);
          rc(c, x + 3 * p, y + 2 * p, 10 * p, 11 * p, const Color(0xFF8A8AA3));
          rc(c, x + 2 * p, y + 1 * p, 12 * p, 2.5 * p, const Color(0xFFB0B0C8));
          rc(c, x + 10 * p, y + 3.5 * p, 3 * p, 9.5 * p, const Color(0xFF6C6C86));
        } else if (t == 3) {
          for (int i = 0; i < 4; i++) {
            final hh = g.spikeOn ? 7 * p : 1.6 * p;
            final sx = x + (2 + i * 3.4) * p;
            final path = Path()
              ..moveTo(sx, y + 12 * p)
              ..lineTo(sx + 1.6 * p, y + 12 * p - hh)
              ..lineTo(sx + 3.2 * p, y + 12 * p)
              ..close();
            c.drawPath(path, Paint()..color = g.spikeOn ? const Color(0xFFE0E0E0) : const Color(0xFF8D8BA6));
          }
        } else if (t == 4) {
          _door(c, x, y, ts, p);
        }
      }
    }
    for (final k in const [3, 6, 12, 15]) {
      final x = ox + k * ts + ts / 2, y = oy + ts * 0.6;
      rc(c, x - p, y, 2 * p, 4 * p, const Color(0xFF5D4037));
      final f = 3 + sin(g.clock * 12 + k) * 0.8;
      rc(c, x - 1.5 * p, y - f * p, 3 * p, f * p, const Color(0xFFFF9800));
      rc(c, x - 0.8 * p, y - (f - 1) * p, 1.6 * p, (f - 1) * p, const Color(0xFFFFEB3B));
    }

    final ents = <MapEntry<double, void Function()>>[];
    final ch = g.chest;
    if (ch != null) {
      ents.add(MapEntry(ch.dy, () => drawChest(c, ox + ch.dx * ts, oy + ch.dy * ts + 5 * p, p * 1.2, g.chestOpen)));
    }
    for (final e in g.enemies) {
      ents.add(MapEntry(e.y, () => _enemy(c, e, ox, oy, ts)));
    }
    ents.add(MapEntry(g.py, () => _player(c, ox, oy, ts)));
    ents.sort((a, b) => a.key.compareTo(b.key));
    for (final e in ents) {
      e.value();
    }

    for (final k in g.pickups) {
      final bob = sin(g.clock * 5 + k.x) * 2;
      final x = ox + k.x * ts, y = oy + k.y * ts - 5 * p + bob;
      if (k.type == 0) {
        drawCoin(c, x, y, ts * 0.17, g.clock + k.x);
      } else {
        pix(c, heartG, x - 3.5 * p, y - 3 * p, p, const {'X': Color(0xFFE53935), 'W': Colors.white70});
      }
    }
    for (final q in g.projs) {
      final x = ox + q.x * ts, y = oy + q.y * ts;
      switch (q.kind) {
        case 0:
          final a = atan2(q.vy, q.vx);
          c.save();
          c.translate(x, y);
          c.rotate(a);
          rc(c, -5 * p, -0.5 * p, 8 * p, p, const Color(0xFFD7CCC8));
          rc(c, 3 * p, -1 * p, 2 * p, 2 * p, const Color(0xFFCFD8DC));
          rc(c, -6 * p, -1.2 * p, 2 * p, 2.4 * p, const Color(0xFF66BB6A));
          c.restore();
          break;
        case 1:
          c.drawCircle(Offset(x, y), 0.28 * ts, Paint()..color = const Color(0x5529B6F6));
          c.drawCircle(Offset(x, y), 0.17 * ts, Paint()..color = const Color(0xFF4FC3F7));
          c.drawCircle(Offset(x, y), 0.08 * ts, Paint()..color = Colors.white);
          break;
        case 2:
          c.save();
          c.translate(x, y);
          c.rotate(g.clock * 12);
          rc(c, -3 * p, -p, 6 * p, 2 * p, const Color(0xFFECEFF1));
          c.restore();
          break;
        case 3:
          c.drawCircle(Offset(x, y), 0.28 * ts, Paint()..color = const Color(0x66FF6D00));
          c.drawCircle(Offset(x, y), 0.18 * ts, Paint()..color = const Color(0xFFFF9800));
          c.drawCircle(Offset(x, y), 0.09 * ts, Paint()..color = const Color(0xFFFFEB3B));
          break;
        default:
          c.drawCircle(Offset(x, y), 0.2 * ts, Paint()..color = const Color(0xFF76FF03));
          c.drawCircle(Offset(x - 2, y - 2), 0.07 * ts, Paint()..color = Colors.white54);
      }
    }
    if (g.slashT > 0) {
      final k = g.slashT / 0.2;
      final rad = (g.hero.reach + 0.2) * ts;
      c.drawArc(
          Rect.fromCircle(center: Offset(ox + g.px * ts, oy + (g.py - 0.3) * ts), radius: rad),
          g.slashAng - 1.1 + (1 - k) * 0.6,
          2.0,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = ts * 0.25 * k
            ..color = Colors.white.withOpacity(0.85 * k));
    }
    for (final q in g.parts) {
      final a = (q.life / q.max).clamp(0.0, 1.0).toDouble();
      final z = q.size * ts;
      rc(c, ox + q.x * ts - z / 2, oy + q.y * ts - z / 2, z, z, q.c.withOpacity(a));
    }
    for (final f in g.texts) {
      drawText(c, f.t, Offset(ox + f.x * ts, oy + f.y * ts), ts * 0.42, f.c,
          mode: 1, opacity: f.life);
    }
    c.restore();

    if (g.flash > 0) {
      c.drawRect(Offset.zero & s, Paint()..color = Colors.red.withOpacity(g.flash * 0.3));
    }
    _hud(c, s, bu);
    _controls(c, s, bu);
    if (g.fade > 0) {
      c.drawRect(Offset.zero & s, Paint()..color = Colors.black.withOpacity(g.fade.clamp(0.0, 1.0).toDouble()));
    }
  }

  void _door(Canvas c, double x, double y, double ts, double p) {
    rc(c, x, y, ts + 0.5, ts + 0.5, const Color(0xFF6B6985));
    if (g.doorOpen) {
      rc(c, x + 2 * p, y + 1 * p, 12 * p, 15 * p, const Color(0xFF0E0B1A));
      rc(c, x + 2 * p, y + 1 * p, 12 * p, 15 * p, const Color(0x33FFD54F));
      final a = 0.5 + 0.5 * sin(g.clock * 6);
      final path = Path()
        ..moveTo(x + 8 * p, y + 4 * p)
        ..lineTo(x + 12 * p, y + 9 * p)
        ..lineTo(x + 4 * p, y + 9 * p)
        ..close();
      c.drawPath(path, Paint()..color = Color.fromRGBO(255, 213, 79, 0.4 + 0.6 * a));
    } else {
      rc(c, x + 2 * p, y + 1 * p, 12 * p, 15 * p, const Color(0xFF6D4C41));
      rc(c, x + 2 * p, y + 4 * p, 12 * p, 1.5 * p, const Color(0xFF3E2723));
      rc(c, x + 2 * p, y + 11 * p, 12 * p, 1.5 * p, const Color(0xFF3E2723));
      rc(c, x + 6 * p, y + 6 * p, 4 * p, 4 * p, const Color(0xFFB0BEC5));
      rc(c, x + 7 * p, y + 4.8 * p, 2 * p, 1.4 * p, const Color(0xFF90A4AE));
    }
  }

  void _player(Canvas c, double ox, double oy, double ts) {
    if (g.inv > 0 && g.dashT <= 0 && (g.clock * 20).floor() % 2 == 0) return;
    drawHero(c, g.heroIdx, ox + g.px * ts, oy + (g.py + 0.45) * ts, ts / 16 * 1.25,
        g.face, g.clock, g.moving);
  }

  void _enemy(Canvas c, Enemy e, double ox, double oy, double ts) {
    final x = ox + e.x * ts, y = oy + (e.y + e.r * 0.8) * ts;
    final f = g.px >= e.x ? 1 : -1;
    if (e.spawn > 0) {
      final a = 0.3 + 0.5 * sin(g.clock * 14).abs();
      c.drawCircle(Offset(x, y - ts * 0.2), ts * (0.2 + e.r * 0.5), Paint()..color = Color.fromRGBO(186, 104, 200, a));
      return;
    }
    final p = ts / 16 * (e.r / 0.32).clamp(1.0, 3.0).toDouble();
    c.saveLayer(null, Paint()..colorFilter = e.flash > 0 ? const ColorFilter.mode(Colors.white, BlendMode.srcATop) : null);
    switch (e.type) {
      case 0:
        drawSlime(c, x, y, p, e.t);
        break;
      case 1:
        drawRat(c, x, y, p, e.t, f);
        break;
      case 2:
        drawGoblin(c, x, y, p, e.t, f);
        break;
      case 3:
        drawSkeleton(c, x, y, p, e.t, f);
        break;
      default:
        if (e.kind == 0) {
          drawSlime(c, x, y, ts / 16 * 2.6, e.t, col: const Color(0xFF43A047), crown: true);
        } else {
          drawDragon(c, x, y + ts * 0.1, ts / 16 * 1.5, e.t, f);
        }
    }
    c.restore();
    if (e.type != 4 && e.hp < e.maxHp) {
      final w = ts * 0.7;
      rc(c, x - w / 2, y - ts * 1.0, w, 3, Colors.black54);
      rc(c, x - w / 2, y - ts * 1.0, w * (e.hp / e.maxHp).clamp(0.0, 1.0), 3, const Color(0xFFEF5350));
    }
  }

  void _hud(Canvas c, Size s, double bu) {
    for (int i = 0; i < g.maxHp; i++) {
      pix(c, heartG, 10 * bu + i * 24 * bu, 8 * bu, 3 * bu,
          i < g.hp
              ? const {'X': Color(0xFFE53935), 'W': Colors.white70}
              : const {'X': Color(0xFF3A3A4A), 'W': Color(0xFF4A4A5A)});
    }
    drawCoin(c, 18 * bu, 42 * bu, 7 * bu, g.clock);
    drawText(c, '×${g.coins}', Offset(30 * bu, 33 * bu), 17 * bu, const Color(0xFFFFD54F));
    drawText(c, 'الغرفة ${g.room}', Offset(s.width - 110 * bu, 10 * bu), 18 * bu, Colors.white, mode: 1);
    for (final e in g.enemies) {
      if (e.type == 4 && e.alive) {
        final w = s.width * 0.4, x = (s.width - w) / 2, y = 8 * bu;
        rc(c, x - 2, y - 2, w + 4, 14 * bu + 4, Colors.black87);
        rc(c, x, y, w * (e.hp / e.maxHp).clamp(0.0, 1.0), 14 * bu, const Color(0xFFD32F2F));
        drawText(c, e.kind == 0 ? 'ملك الوحل' : 'دراك', Offset(s.width / 2, y + 7 * bu), 12 * bu, Colors.white, mode: 2);
      }
    }
  }

  void _controls(Canvas c, Size s, double bu) {
    final jc = g.joyActive ? g.joyOrigin : Offset(90 * bu, s.height - 80 * bu);
    c.drawCircle(jc, 52 * bu, Paint()..color = Colors.white.withOpacity(g.joyActive ? 0.14 : 0.07));
    c.drawCircle(jc, 52 * bu, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Colors.white24);
    c.drawCircle(g.joyActive ? g.joyPos : jc, 22 * bu, Paint()..color = Colors.white.withOpacity(0.35));

    final a = g.atkC, ar = g.atkR;
    c.drawCircle(a, ar, Paint()..color = (g.attacking ? const Color(0xAAFF5252) : const Color(0x66E53935)));
    c.drawCircle(a, ar, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.white54);
    c.save();
    c.translate(a.dx, a.dy);
    c.rotate(-pi / 4);
    rc(c, -2 * bu, -22 * bu, 4 * bu, 28 * bu, const Color(0xFFECEFF1));
    rc(c, -9 * bu, 6 * bu, 18 * bu, 3.5 * bu, const Color(0xFFFFCA28));
    rc(c, -2 * bu, 9 * bu, 4 * bu, 9 * bu, const Color(0xFF8D6E63));
    c.restore();

    final d = g.dashC, dr = g.dashR;
    final ready = g.dashCd <= 0;
    c.drawCircle(d, dr, Paint()..color = ready ? const Color(0x6629B6F6) : const Color(0x33000000));
    c.drawCircle(d, dr, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.white54);
    if (!ready) {
      c.drawArc(Rect.fromCircle(center: d, radius: dr), -pi / 2,
          2 * pi * (1 - g.dashCd / g.hero.dashCd), false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4
            ..color = const Color(0xFF4FC3F7));
    }
    drawText(c, '»', d, 30 * bu, Colors.white, mode: 2);
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

class HeroPainter extends CustomPainter {
  final int k;
  HeroPainter(this.k);
  @override
  void paint(Canvas c, Size s) =>
      drawHero(c, k, s.width / 2, s.height - 8, s.height / 22, 1, 0, false);
  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

// ───────────────────────── UI ─────────────────────────

class GamePage extends StatefulWidget {
  const GamePage({super.key});
  @override
  State<GamePage> createState() => _GamePageState();
}

class _GamePageState extends State<GamePage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final game = Game();
  late final Ticker ticker;
  Duration last = Duration.zero;
  int? movePid, atkPid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ticker = createTicker((d) {
      final dt = ((d - last).inMicroseconds / 1e6).clamp(0.0, 0.05).toDouble();
      last = d;
      game.update(dt);
    })..start();
    game.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed &&
        game.phase.value == Phase.playing) {
      game.go(Phase.paused);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ticker.dispose();
    game.dispose();
    super.dispose();
  }

  void _joy(Offset p) {
    final bu = game.bu;
    var v = p - game.joyOrigin;
    final m = 52 * bu;
    if (v.distance > m) {
      game.joyOrigin += v / v.distance * (v.distance - m);
      v = p - game.joyOrigin;
    }
    game.joyPos = game.joyOrigin + v;
    final n = v / m;
    if (n.distance < 0.15) {
      game.jx = 0;
      game.jy = 0;
    } else {
      game.jx = n.dx;
      game.jy = n.dy;
    }
  }

  void _release(int id) {
    if (id == movePid) {
      movePid = null;
      game.joyActive = false;
      game.jx = 0;
      game.jy = 0;
    }
    if (id == atkPid) {
      atkPid = null;
      game.attacking = false;
    }
  }

  // ── widgets
  Widget _fit(Widget child, {Color? scrim}) => Container(
        color: scrim,
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(padding: const EdgeInsets.all(12), child: child),
        ),
      );

  Widget _title() {
    const t = 'DRAK DUNGEON';
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Stack(alignment: Alignment.center, children: [
        Text(t,
            style: TextStyle(
              fontSize: 50,
              fontWeight: FontWeight.w900,
              letterSpacing: 2,
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 8
                ..color = const Color(0xFF5A1E00),
            )),
        const Text(t,
            style: TextStyle(
              fontSize: 50,
              fontWeight: FontWeight.w900,
              letterSpacing: 2,
              color: Color(0xFFFFB300),
              shadows: [Shadow(color: Color(0xFFFF6F00), blurRadius: 14)],
            )),
      ]),
      Container(
        margin: const EdgeInsets.only(top: 4),
        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 4),
        decoration: BoxDecoration(
          color: const Color(0xFF6D4C41),
          border: Border.all(color: const Color(0xFF3E2723), width: 3),
          borderRadius: BorderRadius.circular(6),
        ),
        child: const Text('- رحلة البطل -',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Color(0xFFFFE0B2))),
      ),
    ]);
  }

  Widget _mbtn(String label, IconData icon, VoidCallback onTap, {bool primary = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 270,
            height: primary ? 52 : 44,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: primary
                    ? const [Color(0xFFFFCA28), Color(0xFFF59F00)]
                    : const [Color(0xFF5C5C6E), Color(0xFF3E3E4E)],
              ),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                  color: primary ? const Color(0xFF8A5A00) : const Color(0xFF26262F), width: 3),
            ),
            child: Row(children: [
              Icon(icon, size: 28, color: primary ? Colors.black87 : Colors.white70),
              const SizedBox(width: 14),
              Text(label,
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: primary ? Colors.black87 : Colors.white)),
            ]),
          ),
        ),
      );

  Widget _heroCard(int i) {
    final h = heroes[i];
    final sel = game.heroIdx == i;
    return GestureDetector(
      onTap: () {
        setState(() => game.heroIdx = i);
        game.save();
      },
      child: Container(
        width: 150,
        margin: const EdgeInsets.symmetric(horizontal: 5),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: heroBg[i].withOpacity(0.55),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: sel ? const Color(0xFFFFCA28) : Colors.white24, width: sel ? 4 : 2),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(width: 90, height: 90, child: CustomPaint(painter: HeroPainter(i))),
          Text(h.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
          const SizedBox(height: 2),
          SizedBox(
              height: 34,
              child: Text(h.desc,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: Colors.white70))),
          Text('الصحة: ${h.hp}', style: const TextStyle(fontSize: 13)),
          Text('الضرر: ${h.dmg.toStringAsFixed(0)}', style: const TextStyle(fontSize: 13)),
          Text('السرعة: ${h.speed}', style: const TextStyle(fontSize: 13)),
          if (sel)
            const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('✔ مختار', style: TextStyle(color: Color(0xFFFFCA28), fontWeight: FontWeight.w800))),
        ]),
      ),
    );
  }

  Widget _overlay(Phase p) {
    switch (p) {
      case Phase.menu:
        return _fit(Column(mainAxisSize: MainAxisSize.min, children: [
          _title(),
          const SizedBox(height: 10),
          _mbtn('ابدأ اللعبة', Icons.play_arrow_rounded, game.startRun, primary: true),
          _mbtn('اختيار البطل', Icons.shield, () => game.go(Phase.hero)),
          _mbtn('الإعدادات', Icons.settings, () => game.go(Phase.settings)),
          _mbtn('خروج', Icons.exit_to_app, () => SystemNavigator.pop()),
          if (game.bestRoom > 0)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('أفضل غرفة: ${game.bestRoom}   •   أكثر عملات: ${game.bestCoins}',
                    style: const TextStyle(fontSize: 14, color: Colors.white70))),
        ]));
      case Phase.hero:
        return _fit(
            Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('اختيار البطل', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: Color(0xFFFFCA28))),
              const SizedBox(height: 8),
              Row(mainAxisSize: MainAxisSize.min, children: [for (int i = 0; i < heroes.length; i++) _heroCard(i)]),
              _mbtn('رجوع', Icons.arrow_back, () => game.go(Phase.menu)),
            ]),
            scrim: Colors.black.withOpacity(0.65));
      case Phase.settings:
        return _fit(
            SizedBox(
              width: 360,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text('الإعدادات', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: Color(0xFFFFCA28))),
                const SizedBox(height: 10),
                Row(children: [
                  const Text('الاهتزاز', style: TextStyle(fontSize: 20)),
                  const Spacer(),
                  Switch(
                      value: game.vibrate,
                      onChanged: (v) {
                        setState(() => game.vibrate = v);
                        game.save();
                      }),
                ]),
                const SizedBox(height: 6),
                const Align(alignment: Alignment.centerRight, child: Text('الصعوبة', style: TextStyle(fontSize: 20))),
                const SizedBox(height: 6),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  for (int i = 0; i < 3; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        label: Text(const ['سهل', 'عادي', 'صعب'][i], style: const TextStyle(fontSize: 16)),
                        selected: game.diff == i,
                        onSelected: (_) {
                          setState(() => game.diff = i);
                          game.save();
                        },
                      ),
                    ),
                ]),
                const SizedBox(height: 8),
                _mbtn('رجوع', Icons.arrow_back, () => game.go(Phase.menu)),
              ]),
            ),
            scrim: Colors.black.withOpacity(0.65));
      case Phase.playing:
        return Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: IconButton(
              onPressed: () => game.go(Phase.paused),
              icon: const Icon(Icons.pause_circle_filled_rounded, size: 34, color: Colors.white70),
            ),
          ),
        );
      case Phase.paused:
        return _fit(
            Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('متوقف مؤقتًا', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900)),
              const SizedBox(height: 8),
              _mbtn('استئناف', Icons.play_arrow_rounded, () => game.go(Phase.playing), primary: true),
              _mbtn('القائمة الرئيسية', Icons.home, () => game.go(Phase.menu)),
            ]),
            scrim: Colors.black.withOpacity(0.65));
      case Phase.upgrade:
        return _fit(
            Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('اختر تطويرًا', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: Color(0xFFFFCA28))),
              const SizedBox(height: 10),
              Row(mainAxisSize: MainAxisSize.min, children: [
                for (int i = 0; i < 3; i++)
                  GestureDetector(
                    onTap: () => game.pickUpgrade(i),
                    child: Container(
                      width: 150,
                      height: 150,
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF2B2A3F),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFFFCA28), width: 3),
                      ),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Icon(upgrades[game.upOptions[i]].icon, size: 44, color: const Color(0xFFFFCA28)),
                        const SizedBox(height: 8),
                        Text(upgrades[game.upOptions[i]].name,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                        const SizedBox(height: 4),
                        Text(upgrades[game.upOptions[i]].desc,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 13, color: Colors.white70)),
                      ]),
                    ),
                  ),
              ]),
            ]),
            scrim: Colors.black.withOpacity(0.6));
      case Phase.over:
        return _fit(
            Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('سقط البطل', style: TextStyle(fontSize: 38, fontWeight: FontWeight.w900, color: Color(0xFFFF5252))),
              const SizedBox(height: 6),
              Text('وصلت إلى الغرفة ${game.room}', style: const TextStyle(fontSize: 22)),
              Text('العملات: ${game.coins}   •   الأعداء: ${game.kills}', style: const TextStyle(fontSize: 18, color: Colors.white70)),
              Text('أفضل غرفة: ${game.bestRoom}', style: const TextStyle(fontSize: 16, color: Colors.white54)),
              const SizedBox(height: 8),
              _mbtn('العب مرة أخرى', Icons.replay, game.startRun, primary: true),
              _mbtn('القائمة الرئيسية', Icons.home, () => game.go(Phase.menu)),
            ]),
            scrim: Colors.black.withOpacity(0.7));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(builder: (context, box) {
        game.size = Size(box.maxWidth, box.maxHeight);
        return Stack(children: [
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                if (game.phase.value != Phase.playing) return;
                final p = e.localPosition;
                if ((p - game.atkC).distance < game.atkR * 1.25 && atkPid == null) {
                  atkPid = e.pointer;
                  game.attacking = true;
                } else if ((p - game.dashC).distance < game.dashR * 1.3) {
                  game.dash();
                } else if (p.dx < box.maxWidth * 0.55 && movePid == null) {
                  movePid = e.pointer;
                  game.joyActive = true;
                  game.joyOrigin = p;
                  game.joyPos = p;
                }
              },
              onPointerMove: (e) {
                if (e.pointer == movePid) _joy(e.localPosition);
              },
              onPointerUp: (e) => _release(e.pointer),
              onPointerCancel: (e) => _release(e.pointer),
              child: CustomPaint(painter: GamePainter(game), size: Size.infinite),
            ),
          ),
          ValueListenableBuilder<Phase>(
            valueListenable: game.phase,
            builder: (_, p, __) => _overlay(p),
          ),
        ]);
      }),
    );
  }
}
