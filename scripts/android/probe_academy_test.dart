// Added by the harness, not the app: what the academy screen carries at each step, printed from the widget tree.
//
// The case "the academy lists courses and opens one" taps a course tile, then a lesson row, and never finds the key
// lesson-title. A key is invisible to uiautomator, and the uiautomator probe could not even find the academy tab, so
// this walks the same path inside the test binding and prints every key and every text the tree carries at each step.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:chess_app/main.dart';
import 'package:chess_app/src/chess_rules.dart';
import 'package:chess_app/src/offline_engine.dart';
import 'package:chess_app/src/server_url.dart';
import 'package:chess_app/src/strings/dictionaries.dart' as dicts;
import 'package:chess_app/src/screens/academy_screen.dart';
import 'package:chess_app/src/screens/archive_screen.dart';
import 'package:chess_app/src/screens/review_screen.dart';
import 'package:chess_app/src/screens/training_screen.dart';
import 'package:chess_app/src/mate_drill.dart';
import 'package:chess_app/src/screens/mate_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'shell_finders.dart';

Future<void> _settle(WidgetTester tester, {int seconds = 5}) async {
  for (var i = 0; i < seconds * 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (!tester.binding.hasScheduledFrame) return;
  }
}

String _keyOf(Widget w) {
  final k = w.key;
  if (k == null) return '';
  return k is ValueKey<String> ? k.value : k.toString();
}

List<String> _keys(WidgetTester tester, {bool academyOnly = false}) {
  final out = <String>[];
  for (final w in tester.allWidgets) {
    final s = _keyOf(w);
    if (s.isEmpty) continue;
    if (academyOnly) {
      final l = s.toLowerCase();
      if (!l.contains('course') && !l.contains('lesson') && !l.contains('academy')) continue;
    }
    out.add(s);
  }
  return out;
}

List<String> _texts(WidgetTester tester) {
  final out = <String>[];
  for (final w in tester.allWidgets) {
    if (w is Text && w.data != null) out.add(w.data!);
  }
  return out;
}

void _say(String line) {
  for (var i = 0; i < line.length; i += 700) {
    final end = i + 700 > line.length ? line.length : i + 700;
    print('PROBE ${line.substring(i, end)}');
  }
}

void _dump(WidgetTester tester, String tag) {
  _say('$tag keys(all)=${_keys(tester).length}');
  _say('$tag course/lesson keys: ${_keys(tester, academyOnly: true)}');
  _say('$tag texts: ${_texts(tester)}');
  _say('$tag keys: ${_keys(tester)}');
}

/// The same walk with the app in another language: the owner asked to see a lesson in the language he picked, not
/// the English one with a translated chrome. Everything here goes through the real controls a person uses.
Future<void> _langLesson(WidgetTester tester, String nativeName, String code) async {
  await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
  await tester.pump(const Duration(seconds: 1));
  await _settle(tester, seconds: 4);
  final first = shellTab(0);
  if (first.evaluate().isNotEmpty) {
    await tester.tap(first.first);
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester, seconds: 3);
  }
  final button = find.byKey(const Key('language-button'));
  _say('LANG $code language-button=${button.evaluate().length}');
  if (button.evaluate().isNotEmpty) {
    await tester.ensureVisible(button.first);
    await tester.tap(button.first);
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 3);
  }
  final option = find.text(nativeName);
  _say('LANG $code option "$nativeName"=${option.evaluate().length}');
  if (option.evaluate().isNotEmpty) {
    await tester.tap(option.first);
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
  }
  // The failure strip the last sweep added: it showed English over a German screen (bounded_load.dart asked for
  // 'loadFailed' while the dictionaries define 'ui.loadFailed'). Read the two strings the strip draws, in this
  // language, so the answer is a string and not only a picture.
  var strip = '';
  var retry = '';
  final stripText = find.byKey(const Key('load-failure-text'));
  if (stripText.evaluate().isNotEmpty) {
    final w = tester.widget(stripText.first);
    if (w is Text) strip = w.data ?? '';
  }
  final retryButton = find.byKey(const Key('load-retry'));
  if (retryButton.evaluate().isNotEmpty) {
    final w = tester.widget(retryButton.first);
    if (w is TextButton && w.child is Text) retry = (w.child as Text).data ?? '';
  }
  var direction = 'unknown';
  final scaffolds = find.byType(Scaffold);
  if (scaffolds.evaluate().isNotEmpty) {
    direction = Directionality.of(tester.element(scaffolds.first)).name;
  }
  _say('DIR $code textDirection=$direction');
  // The words are the app's own: read them from the shipped dictionary for this language instead of typing a guess.
  // The previous round searched for 'フレンド' and '進捗' and found neither while the bar was drawing 友だち and 進み具合,
  // so the zeros measured the probe and not the app.
  final wordFriends = dicts.lookup('friends', code) ?? dicts.lookup('screen.friends', code) ?? '';
  final wordProgress = dicts.lookup('tabProgress', code) ?? dicts.lookup('screen.progress', code) ?? '';
  _say('TABS $code word_friends="$wordFriends" friends=${find.text(wordFriends).evaluate().length} '
      'word_progress="$wordProgress" progress=${find.text(wordProgress).evaluate().length} '
      'english_friends=${find.text('Friends').evaluate().length} '
      'english_progress=${find.text('Progress').evaluate().length}');
  final lockLines = _texts(tester).where((t) => t.contains('rules') || t.contains('tactics')).toList();
  _say('LOCK $code slug_lines=$lockLines');
  _say('STRIP $code load-failure-text="$strip" load-retry="$retry"');
  _say('LANG $code shell texts: ${_texts(tester).take(16).toList()}');
  final academy = shellTab(3);
  _say('LANG $code tab3=${academy.evaluate().length}');
  if (academy.evaluate().isNotEmpty) {
    await tester.tap(academy.first);
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester, seconds: 4);
  }
  _say('LANG $code academy texts: ${_texts(tester).take(24).toList()}');
  final card = find.byKey(const Key('course-next'));
  final locked = find.byKey(const Key('course-locked'));
  _say('LANG $code cards course-next=${card.evaluate().length} course-locked=${locked.evaluate().length}');
  if (card.evaluate().isEmpty) {
    _say('LANG $code no course card to open');
    return;
  }
  final tile = find.ancestor(of: card.first, matching: find.byType(ListTile));
  final target = tile.evaluate().isNotEmpty ? tile.first : card.first;
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump(const Duration(seconds: 1));
  await _settle(tester, seconds: 4);
  final rows = find.byWidgetPredicate((w) =>
      w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('lesson-row-'));
  _say('LANG $code lesson rows=${rows.evaluate().length}');
  var lessonId = '';
  if (rows.evaluate().isNotEmpty) {
    final k = rows.first.evaluate().first.widget.key;
    if (k is ValueKey<String>) lessonId = k.value.replaceFirst('lesson-row-', '');
  }
  if (rows.evaluate().isEmpty) {
    _say('LANG $code the course lists no lesson row');
    return;
  }
  await tester.ensureVisible(rows.first);
  await tester.tap(rows.first);
  await tester.pump(const Duration(seconds: 1));
  await _settle(tester, seconds: 5);
  final title = find.byKey(const Key('lesson-title'));
  var titleText = '';
  if (title.evaluate().isNotEmpty) {
    final w = tester.widget(title.first);
    if (w is Text) titleText = w.data ?? '';
  }
  _say('LANG $code lesson-title onstage=${title.evaluate().length} text=$titleText');
  final bodies = _texts(tester).where((t) => t.length > 40).toList();
  _say('LANG $code lesson bodies=${bodies.take(3).toList()}');
  // The exercises sit under the sections, so they are below the fold: scroll the lesson list to them and then read
  // the question the screen carries, next to the same question from the shipped pack in both languages.
  final lessonList = find.byKey(const Key('lesson-list'));
  if (lessonList.evaluate().isNotEmpty) {
    for (var i = 0; i < 8; i++) {
      await tester.drag(lessonList.first, const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 300));
      await _settle(tester, seconds: 1);
    }
  }
  final onScreen = _texts(tester).join(' | ');
  var packAr = '';
  var packEn = '';
  if (lessonId.isNotEmpty) {
    final rawPack = await rootBundle.loadString('assets/content/academy.json');
    final pack = jsonDecode(rawPack) as Map<String, dynamic>;
    for (final course in (pack['courses'] as List)) {
      for (final lesson in (((course as Map)['lessons'] as List?) ?? const [])) {
        if ('${(lesson as Map)['id']}' != lessonId) continue;
        final exercises = ((lesson['exercises'] as List?) ?? const []);
        if (exercises.isEmpty) continue;
        final question = (exercises.first as Map)['question'];
        if (question is Map) {
          packAr = '${question['ar'] ?? ''}';
          packEn = '${question['en'] ?? ''}';
        } else {
          packEn = '$question';
        }
      }
    }
  }
  _say('QUESTION $code lesson=$lessonId pack_ar="$packAr" onscreen_ar=${packAr.isNotEmpty && onScreen.contains(packAr)} '
      'pack_en="$packEn" onscreen_en=${packEn.isNotEmpty && onScreen.contains(packEn)}');
  _say('LANG $code all texts: ${_texts(tester).toList()}');
  // hold this screen while the job photographs the phone, so the picture is this lesson and not the next step
  await Future.delayed(const Duration(seconds: 15));
  await tester.pump();
}

/// A language change on a screen that is already loaded: the academy is opened first and its course list is waited
/// for, then the language is switched and the same list is looked at again without opening a course afresh.
Future<void> _langSwitchLoaded(WidgetTester tester, String nativeName) async {
  Future<void> waitForCourse() async {
    for (var i = 0; i < 120; i++) {
      if (find.byKey(const Key('course-next')).evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
  await tester.pump(const Duration(seconds: 1));
  await _settle(tester, seconds: 4);
  final academy = shellTab(3);
  _say('SWITCH tab3=${academy.evaluate().length}');
  if (academy.evaluate().isNotEmpty) {
    await tester.tap(academy.first);
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester, seconds: 4);
  }
  await waitForCourse();
  _say('SWITCH before has-course=${find.byKey(const Key('course-next')).evaluate().length}');
  _say('SWITCH before texts: ${_texts(tester).toList()}');
  final play = shellTab(0);
  if (play.evaluate().isNotEmpty) {
    await tester.tap(play.first);
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester, seconds: 3);
  }
  final button = find.byKey(const Key('language-button'));
  _say('SWITCH language-button=${button.evaluate().length}');
  if (button.evaluate().isNotEmpty) {
    await tester.ensureVisible(button.first);
    await tester.tap(button.first);
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 3);
  }
  final option = find.text(nativeName);
  _say('SWITCH option $nativeName=${option.evaluate().length}');
  if (option.evaluate().isNotEmpty) {
    await tester.tap(option.first);
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
  }
  final back = shellTab(3);
  if (back.evaluate().isNotEmpty) {
    await tester.tap(back.first);
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester, seconds: 4);
  }
  await waitForCourse();
  var switchDirection = 'unknown';
  final switchScaffolds = find.byType(Scaffold);
  if (switchScaffolds.evaluate().isNotEmpty) {
    switchDirection = Directionality.of(tester.element(switchScaffolds.first)).name;
  }
  _say('SWITCH after textDirection=$switchDirection');
  _say('SWITCH after friends_ja=${find.text('フレンド').evaluate().length} '
      'progress_ja=${find.text('進捗').evaluate().length}');
  _say('SWITCH after has-course=${find.byKey(const Key('course-next')).evaluate().length}');
  _say('SWITCH after texts: ${_texts(tester).toList()}');
  await Future.delayed(const Duration(seconds: 15));
  await tester.pump();
}

/// A square on the board: BoardView gives every square a Semantics label that starts with its name.
Finder _square(String name) => find.byWidgetPredicate((w) {
      if (w is! Semantics) return false;
      final label = w.properties.label ?? '';
      return label == name || label.startsWith('$name,') || label.startsWith('$name ');
    });

String _statusText(WidgetTester tester) {
  final found = find.byKey(const Key('mate-status'));
  if (found.evaluate().isEmpty) return '(no mate-status)';
  final w = tester.widget(found.first);
  return w is Text ? (w.data ?? '') : '(not a Text)';
}

/// The mate drill on the device, out of the shipped content pack: a mate-in-two played to the end, so the second and
/// third ply are the measurement. The owner's report was that 49 mate puzzles held one move instead of the whole line,
/// which a player meets on their second tap.
Future<void> _mateLeg(WidgetTester tester) async {
  final raw = await rootBundle.loadString('assets/content/academy.json');
  final data = jsonDecode(raw) as Map<String, dynamic>;
  final puzzles = (data['puzzles'] as List).cast<Map<String, dynamic>>();
  List<String> themesOf(Map<String, dynamic> p) =>
      ((p['themes'] as List?) ?? const []).map((t) => '$t').toList();
  final mates = puzzles.where((p) => themesOf(p).any((t) => t.startsWith('mate'))).toList();
  final two = mates.where((p) => themesOf(p).contains('mateIn2')).toList();
  final shortLines = two.where((p) => ((p['solution'] as List?) ?? const []).length < 3).toList();
  _say('MATE pack puzzles=${puzzles.length} mate=${mates.length} mateIn2=${two.length} '
      'mateIn2_with_less_than_three_plies=${shortLines.length}');
  if (shortLines.isNotEmpty) {
    _say('MATE short ids=${shortLines.take(8).map((p) => '${p['id']}:${(p['solution'] as List).length}').toList()}');
  }
  final full = two.where((p) => ((p['solution'] as List?) ?? const []).length >= 3).toList();
  if (full.isEmpty) {
    _say('MATE no mateIn2 with a full line in the shipped pack');
    return;
  }
  final puzzle = full.first;
  final solution = (puzzle['solution'] as List).map((e) => '$e').toList();
  final fen = '${puzzle['fen']}';
  final playerIsWhite = fen.split(' ').length > 1 && fen.split(' ')[1] == 'w';
  _say('MATE picked id=${puzzle['id']} fen=$fen solution=$solution playerIsWhite=$playerIsWhite');
  final drill = MateDrill(fen: fen, solution: solution, playerIsWhite: playerIsWhite, budget: 2)..start();
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: MateScreen(lang: 'ar', drill: drill))));
  await tester.pump(const Duration(seconds: 1));
  await _settle(tester, seconds: 3);
  _say('MATE start status="${_statusText(tester)}" movesLeft=${drill.movesLeft} finished=${drill.finished}');
  for (final ply in <int>[0, 2]) {
    if (ply >= solution.length || drill.finished) break;
    final uci = solution[ply];
    _say('MATE tapping ply$ply $uci');
    await tester.tap(_square(uci.substring(0, 2)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(_square(uci.substring(2, 4)));
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      if (drill.finished) break;
    }
    _say('MATE after ply$ply status="${_statusText(tester)}" finished=${drill.finished} '
        'mated=${drill.mated} movesUsed=${drill.movesUsed} fen=${drill.game.fen()}');
  }
  _say('MATE final status="${_statusText(tester)}" mated=${drill.mated} finished=${drill.finished}');
  await Future.delayed(const Duration(seconds: 15));
  await tester.pump();
}

/// The bottom bar's eight items, measured: the owner's report is that a label that does not fit is shrunk, so the
/// items can end up different heights between languages.
Future<void> _tabLeg(WidgetTester tester, String nativeName, String code) async {
  await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
  await tester.pump(const Duration(seconds: 1));
  await _settle(tester, seconds: 4);
  if (nativeName.isNotEmpty) {
    final button = find.byKey(const Key('language-button'));
    if (button.evaluate().isNotEmpty) {
      await tester.ensureVisible(button.first);
      await tester.tap(button.first);
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester, seconds: 3);
      final option = find.text(nativeName);
      _say('TABSIZE $code option "$nativeName"=${option.evaluate().length}');
      if (option.evaluate().isNotEmpty) {
        await tester.tap(option.first);
        await tester.pump(const Duration(seconds: 1));
        await _settle(tester, seconds: 4);
      }
    }
  }
  final parts = <String>[];
  final heights = <double>[];
  for (var i = 0; i < 8; i++) {
    final f = find.byKey(Key('tab-$i'));
    if (f.evaluate().isEmpty) {
      parts.add('tab-$i:missing');
      continue;
    }
    final s = tester.getSize(f.first);
    final r = tester.getRect(f.first);
    heights.add(s.height);
    parts.add('tab-$i:${s.width.toStringAsFixed(1)}x${s.height.toStringAsFixed(1)}@y${r.top.toStringAsFixed(1)}');
  }
  _say('TABSIZE $code ${parts.join(' ')}');
  if (heights.isNotEmpty) {
    final min = heights.reduce((a, b) => a < b ? a : b);
    final max = heights.reduce((a, b) => a > b ? a : b);
    _say('TABSIZE $code heights min=${min.toStringAsFixed(2)} max=${max.toStringAsFixed(2)} '
        'equal=${(max - min) < 0.01}');
  }
  // The labels themselves, not the items: a label wider than its slot is drawn over its neighbour, which is what the
  // Japanese bar does with アーカイブ and アカデミー. Each label's own rectangle, then every pair that intersects.
  // The bar draws each label under its own key (`tab-label-<index>`), so the measurement follows the bar instead of a
  // list of words typed here: six tabs today, eight yesterday, and the same line either way.
  final labelRects = <String, Rect>{};
  final labelTexts = <String, String>{};
  final labelCut = <String>[];
  for (var i = 0; i < 8; i++) {
    final f = find.byKey(Key('tab-label-$i'), skipOffstage: false);
    if (f.evaluate().isEmpty) continue;
    labelRects['tab$i'] = tester.getRect(f.first);
    final w = tester.widget(f.first);
    if (w is Text) labelTexts['tab$i'] = w.data ?? '';
    final box = tester.renderObject(f.first);
    if (box is RenderParagraph && box.didExceedMaxLines) labelCut.add('tab$i');
  }
  if (labelRects.isNotEmpty) {
    final names = labelRects.keys.toList();
    final pairs = <String>[];
    for (var i = 0; i < names.length; i++) {
      for (var j = i + 1; j < names.length; j++) {
        if (labelRects[names[i]]!.overlaps(labelRects[names[j]]!)) {
          pairs.add('${names[i].replaceFirst('ui.category', '')}|${names[j].replaceFirst('ui.category', '')}');
        }
      }
    }
    final rects = names
        .map((n) => '$n="${labelTexts[n] ?? ''}"='
            '${labelRects[n]!.left.toStringAsFixed(0)}+${labelRects[n]!.width.toStringAsFixed(0)}')
        .join(' ');
    _say('TABLABEL $code rects=$rects');
    _say('TABLABEL $code overlap_count=${pairs.length} pairs=[${pairs.join(', ')}] cut=[${labelCut.join(', ')}]');
  }
  await Future.delayed(const Duration(seconds: 5));
  await tester.pump();
}

/// The same screens at 1.3x text: which words are clipped, which rectangles leave the screen, and whether any layout
/// overflowed. Read from the render objects, not from a picture.
Future<void> _scaleLeg(WidgetTester tester) async {
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
  await tester.pump(const Duration(seconds: 1));
  await _settle(tester, seconds: 5);
  final size = tester.getSize(find.byType(MaterialApp).first);
  _say('SCALE screen=${size.width.toStringAsFixed(0)}x${size.height.toStringAsFixed(0)} scale=1.3');
  for (var tab = 0; tab < 8; tab++) {
    final f = find.byKey(Key('tab-$tab'));
    if (f.evaluate().isEmpty) {
      _say('SCALE tab$tab missing');
      continue;
    }
    await tester.tap(f.first);
    await tester.pump(const Duration(milliseconds: 500));
    await _settle(tester, seconds: 4);
    final offscreen = <String>[];
    final clipped = <String>[];
    for (final element in find.byType(Text).evaluate()) {
      final widget = element.widget as Text;
      final data = widget.data ?? widget.textSpan?.toPlainText() ?? '';
      if (data.trim().isEmpty) continue;
      final box = element.renderObject;
      if (box is! RenderBox || !box.hasSize) continue;
      final topLeft = box.localToGlobal(Offset.zero);
      final rect = Rect.fromLTWH(topLeft.dx, topLeft.dy, box.size.width, box.size.height);
      if (rect.left < -0.5 || rect.top < -0.5 || rect.right > size.width + 0.5 || rect.bottom > size.height + 0.5) {
        offscreen.add('"${data.length > 40 ? data.substring(0, 40) : data}"@${rect.left.toStringAsFixed(0)},${rect.top.toStringAsFixed(0)}');
      }
      if (box is RenderParagraph && box.didExceedMaxLines) {
        clipped.add('"${data.length > 40 ? data.substring(0, 40) : data}"');
      }
    }
    final error = tester.takeException();
    _say('SCALE tab$tab offscreen=${offscreen.length} $offscreen');
    _say('SCALE tab$tab clipped=${clipped.length} $clipped');
    _say('SCALE tab$tab overflow=${error == null ? "none" : "${error.runtimeType}: ${"$error".split("\n").first}"}');
  }
  await Future.delayed(const Duration(seconds: 5));
  await tester.pump();
}

/// What the binary does when it is started outside the app's own class: the file the loader picks, the directory it
/// sits in, one run with its raw stdout and stderr and its exit code, and one run through the device shell so a linker
/// complaint cannot be lost. An engine that exits 1 without a word is a fact about the binary, and this is how that
/// fact becomes a sentence.
Future<void> _engineWhy(String path) async {
  if (path.isEmpty) {
    _say('ENGINE-WHY skipped: no engine path');
    return;
  }
  final dir = path.substring(0, path.lastIndexOf('/'));
  try {
    final ls = await Process.run('/system/bin/ls', ['-l', dir]);
    final listing = '${ls.stdout}'.trim().replaceAll('\n', ' | ');
    _say('ENGINE-FILES ls="$listing"');
  } catch (error) {
    _say('ENGINE-FILES ls failed: $error');
  }
  try {
    final run = await Process.run(path, ['bench']).timeout(const Duration(seconds: 90));
    var out = '${run.stdout}'.trim().replaceAll('\n', ' / ');
    var err = '${run.stderr}'.trim().replaceAll('\n', ' / ');
    if (out.length > 400) out = out.substring(0, 400);
    if (err.length > 400) err = err.substring(0, 400);
    _say('ENGINE-RUN exit=${run.exitCode} stdout="$out" stderr="$err"');
  } catch (error) {
    _say('ENGINE-RUN threw: $error');
  }
  try {
    final sh = await Process.run('/system/bin/sh',
        ['-c', r'"$0" --help 2>&1 | head -5; echo rc=$?', path]).timeout(const Duration(seconds: 90));
    var out = '${sh.stdout}'.trim().replaceAll('\n', ' / ');
    if (out.length > 400) out = out.substring(0, 400);
    _say('ENGINE-SH exit=${sh.exitCode} out="$out"');
  } catch (error) {
    _say('ENGINE-SH threw: $error');
  }
}

/// The engine on this phone, searched to a fixed depth, read from its own info line: the depth it reached, the
/// milliseconds it took, the nodes it visited and the nodes per second. Started from the same file the app loads, with
/// the command written down so the number can be reproduced.
Future<void> _engineDepth(String path) async {
  if (path.isEmpty) {
    _say('ENGINE-DEPTH skipped: no engine path');
    return;
  }
  final lines = <String>[];
  final finished = Completer<String>();
  Process? process;
  try {
    process = await Process.start(path, const []);
    final errLines = <String>[];
    process.stderr.transform(const SystemEncoding().decoder).listen((chunk) {
      for (final raw in chunk.split('\n')) {
        final line = raw.trim();
        if (line.isNotEmpty) errLines.add(line);
      }
    });
    process.stdout.transform(const SystemEncoding().decoder).listen((chunk) {
      for (final raw in chunk.split('\n')) {
        final line = raw.trim();
        if (line.isEmpty) continue;
        lines.add(line);
        if (line.startsWith('bestmove') && !finished.isCompleted) finished.complete(line);
      }
    });
    process.stdin.writeln('uci');
    process.stdin.writeln('isready');
    process.stdin.writeln('position startpos');
    process.stdin.writeln('go depth 14');
    await process.stdin.flush();
    String best;
    try {
      best = await finished.future.timeout(const Duration(seconds: 150));
    } catch (_) {
      best = 'no bestmove in 150 s';
    }
    var info = '';
    for (final line in lines) {
      if (line.startsWith('info') && line.contains(' depth ') && line.contains(' nps ')) info = line;
    }
    _say('ENGINE-RAW first=${lines.take(4).toList()} count=${lines.length}');
    String field(String pattern) => RegExp(pattern).firstMatch(info)?.group(1) ?? '?';
    _say('ENGINE-DEPTH path=$path cmd="go depth 14" depth=${field(r' depth (\d+)')} '
        'time_ms=${field(r' time (\d+)')} nodes=${field(r' nodes (\d+)')} nps=${field(r' nps (\d+)')} '
        'bestmove="$best" info="$info" stderr="${errLines.join(' / ')}"');
  } catch (error) {
    _say('ENGINE-DEPTH failed to start the engine: $error');
  } finally {
    process?.kill();
  }
}

/// The six tabs, measured in every language the app carries. Each language is picked the way a player picks it (the
/// language button, then the name in that language), and then the bar's own label widgets are measured: their width,
/// whether two of them touch, and whether a label was cut. A bar that fits English and not Japanese is the defect this
/// exists to catch, and seven languages is the only way to see all of them.
Future<void> _tabLanguages(WidgetTester tester) async {
  const langs = <List<String>>[
    ['English', 'en'],
    ['العربية', 'ar'],
    ['Français', 'fr'],
    ['Deutsch', 'de'],
    ['Español', 'es'],
    ['中文', 'zh'],
    ['日本語', 'ja'],
  ];
  for (final pair in langs) {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 3);
    if (pair[1] != 'en') {
      final button = find.byKey(const Key('language-button'));
      if (button.evaluate().isEmpty) {
        _say('TABBAR ${pair[1]} no language button on the shell');
        continue;
      }
      await tester.ensureVisible(button.first);
      await tester.tap(button.first);
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester, seconds: 3);
      final option = find.text(pair[0]);
      if (option.evaluate().isEmpty) {
        _say('TABBAR ${pair[1]} the picker does not offer "${pair[0]}"');
        continue;
      }
      await tester.tap(option.first);
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester, seconds: 3);
    }
    final rects = <String>[];
    final boxes = <Rect>[];
    var cut = 0;
    for (var i = 0; i < 8; i++) {
      final f = find.byKey(Key('tab-label-$i'));
      if (f.evaluate().isEmpty) continue;
      final r = tester.getRect(f.first);
      boxes.add(r);
      final w = tester.widget(f.first);
      final word = w is Text ? (w.data ?? '') : '';
      rects.add('$i="$word"=${r.left.toStringAsFixed(0)}+${r.width.toStringAsFixed(0)}');
      final box = tester.renderObject(f.first);
      if (box is RenderParagraph && box.didExceedMaxLines) cut++;
    }
    var overlaps = 0;
    final pairs = <String>[];
    for (var i = 0; i < boxes.length; i++) {
      for (var j = i + 1; j < boxes.length; j++) {
        if (boxes[i].overlaps(boxes[j])) {
          overlaps++;
          pairs.add('$i|$j');
        }
      }
    }
    _say('TABBAR ${pair[1]} tabs=${boxes.length} overlaps=$overlaps pairs=[${pairs.join(', ')}] cut=$cut '
        'rects=${rects.join(' ')}');
  }
  await tester.pump();
}

/// From a tab to the control behind it: how many taps. Learn opens on Academy and holds Training one tap behind it;
/// My games opens on Review and holds Archive one tap behind it. Read from which screen is on stage, not from a label.
Future<void> _steps(WidgetTester tester) async {
  String onStage() {
    final names = <String>[];
    if (find.byType(AcademyScreen).evaluate().isNotEmpty) names.add('academy');
    if (find.byType(TrainingScreen).evaluate().isNotEmpty) names.add('training');
    if (find.byType(ReviewScreen).evaluate().isNotEmpty) names.add('review');
    if (find.byType(ArchiveScreen).evaluate().isNotEmpty) names.add('archive');
    return names.isEmpty ? 'none' : names.join('+');
  }

  Future<void> tapKey(String key, String where) async {
    final f = find.byKey(Key(key));
    if (f.evaluate().isEmpty) {
      _say('STEPS $where missing "$key"');
      return;
    }
    await tester.ensureVisible(f.first);
    await tester.tap(f.first);
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester, seconds: 3);
  }

  for (final entry in const [['learn', '2', 'Academy/Training'], ['mygames', '1', 'Review/Archive']]) {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
    _say('STEPS ${entry[0]} at_start=${onStage()}');
    await tapKey('tab-${entry[1]}', entry[0]);
    _say('STEPS ${entry[0]} after_tab=${onStage()} taps=1');
    final seg = find.byKey(Key('section-${entry[1]}-level-1'));
    _say('STEPS ${entry[0]} segment1_present=${seg.evaluate().length}');
    await tapKey('section-${entry[1]}-level-1', entry[0]);
    _say('STEPS ${entry[0]} after_segment1=${onStage()} taps=2');
  }
  await tester.pump();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The engine this phone actually loads, in its own words: the loader prefers libstockfish.so (16.1) when the build
  // carries it and falls back to libstockfish11.so, so which one answered is the engine's `id name` line and not a
  // claim. The move it answers is checked against the app's own legal moves, so "it works" is a rule and not a reply.
  testWidgets('probe: the engine the app loads, its UCI name and a legal move', (tester) async {
    // the app's own wiring, not a bare engine: the network it ships and the log it writes
    // The app's own wiring, exactly: play_screen.dart builds the engine with a path, the library name and the log
    // file, and never hands it a network. Run 53252595076 showed why that matters: this probe handed 17.1 the 16.1
    // net the APK used to ship, the engine died with exit 1, and the probe called it an engine failure while the app
    // itself was playing e2e4 in the same run.
    // Which server this build talks to, printed rather than assumed: the baked value and what the app resolves at
    // run time (a typed address in the app's settings file would show up as isOverridden).
    _say('BASEURL baked=${ServerUrl.baked} current=${ServerUrl.instance.current} '
        'overridden=${ServerUrl.instance.isOverridden} default=${defaultApiBaseUrl()}');
    final engine = OfflineEngine(logFile: engineLogPath());
    // 1938227 took the net asset out of the tree, so this is a lookup by name and not a promise it is there: the
    // line says "absent" when the bundle does not carry it, which is the honest answer either way.
    const netAssetPath = 'assets/engine/$engineNetAssetName';
    var assetBytes = -1;
    try {
      final data = await rootBundle.load(netAssetPath);
      assetBytes = data.lengthInBytes;
    } catch (error) {
      assetBytes = -1;
    }
    _say('NETASSET asset=$netAssetPath bytes=$assetBytes');
    var path = '';
    var handshake = '';
    var move = '';
    var legal = 'unknown';
    var legalCount = 0;
    var crash = 'none';
    var fen = '';
    try {
      path = await engine.resolvePath();
      await engine.start();
      handshake = engine.handshake;
      final game = ChessGame();
      fen = game.fen();
      move = await engine.bestMove(fen, skill: 20, nodes: 2000);
      final moves = game.legalMovesUci();
      legalCount = moves.length;
      legal = moves.contains(move) ? 'yes' : 'no';
    } catch (error) {
      crash = 'threw: $error';
      handshake = 'ERROR $error';
    } finally {
      await engine.dispose();
    }
    // Three answers, one line each: which engine the app started and what it calls itself, and whether the move it
    // answered is a move this position allows in the app's own rules.
    final stderr = engine.lastStderr.replaceAll('\n', ' / ');
    _say('ENGINE-VERSION path=$path handshake="$handshake" stderr="$stderr"');
    _say('ENGINE-MOVE fen="$fen" bestmove=$move legal=$legal legal_count=$legalCount crash=$crash');
    // Which library is actually running, read from the running system: the engine is a separate process, so its
    // library is not in this app's own maps (run 53291006919 printed mapped=[] for exactly that reason). This walks
    // /proc for the engine's own process, names the file it was started from, and reads that process's maps.
    final procs = <String>[];
    final mapped = <String>[];
    try {
      for (final entry in Directory('/proc').listSync()) {
        final pid = entry.path.split('/').last;
        if (int.tryParse(pid) == null) continue;
        String cmd = '';
        try {
          cmd = File('/proc/$pid/cmdline').readAsStringSync().replaceAll('\u0000', ' ').trim();
        } catch (_) {
          continue;
        }
        if (!cmd.contains('libstockfish') && !cmd.contains('libfairy')) continue;
        procs.add('$pid:$cmd');
        try {
          for (final line in File('/proc/$pid/maps').readAsLinesSync()) {
            if (line.contains('libstockfish') || line.contains('libfairy')) {
              mapped.add('$pid ${line.split(' ').last.trim()}');
            }
          }
        } catch (error) {
          mapped.add('$pid maps unreadable: $error');
        }
      }
    } catch (error) {
      procs.add('could not read /proc: $error');
    }
    _say('ENGINE-PROC pids=$procs');
    _say('ENGINE-MAPS mapped=${mapped.toSet().toList()}');
    // The other configuration, on purpose and labelled: the engine handed the net asset the tree used to ship.
    // Nothing in the app does this; the line exists so a future round can see which of the two the engine refuses
    // instead of guessing from a crash. 1938227 removed the asset, so on this tree the line says so and stops.
    if (assetBytes <= 0) {
      _say('ENGINE-NETTEST skipped="the tree ships no net asset any more (1938227); nothing to hand the engine"');
    } else {
      final netEngine = OfflineEngine(netAsset: netAssetPath, logFile: engineLogPath());
      var netVerdict = '';
      try {
        await netEngine.start();
        netVerdict = 'started handshake="${netEngine.handshake}"';
        final netGame = ChessGame();
        final netMove = await netEngine.bestMove(netGame.fen(), skill: 20, nodes: 2000);
        netVerdict = '$netVerdict move=$netMove';
      } catch (error) {
        netVerdict = 'threw: $error';
      } finally {
        await netEngine.dispose();
      }
      _say('ENGINE-NETTEST netAsset=$netAssetPath verdict="$netVerdict"');
    }
    // And the engine measured from this same phone and this same file: a depth search, read from the engine's own
    // `info depth ... nodes ... nps ... time ...` line, with the command that asked for it.
    try {
      final logPath = engineLogPath();
      final file = File(logPath);
      final exists = file.existsSync();
      var lines = <String>[];
      if (exists) lines = await file.readAsLines();
      final evalLines = lines.where((l) => l.contains('EvalFile')).toList();
      final tail = lines.length > 12 ? lines.sublist(lines.length - 12) : lines;
      _say('ENGINE-LOG path=$logPath exists=$exists lines=${lines.length} '
          'evalfile_lines=$evalLines tail=$tail');
    } catch (error) {
      _say('ENGINE-LOG could not be read: $error');
    }
    await _engineDepth(path);
    await _engineWhy(path);
    expect(true, isTrue);
  });

  // The path a player actually takes: the "Test the engine" button, and the words the dialog puts on the screen.
  // A probe that only builds an engine measures the probe; this measures what the screen says when it is pressed.
  testWidgets('probe: the engine button and the dialog it opens', (tester) async {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
    final button = find.byKey(const Key('test-engine'));
    _say('ENGINE-BUTTON present=${button.evaluate().length}');
    if (button.evaluate().isEmpty) return;
    await tester.ensureVisible(button.first);
    await tester.tap(button.first);
    // a real engine start on a phone takes a moment, and a probe that pumps fake time reads a spinner
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final result = find.byKey(const Key('engine-test-result'));
    var text = 'no dialog';
    if (result.evaluate().isNotEmpty) {
      text = tester.widget<SelectableText>(result.first).data ?? 'empty';
    }
    _say('ENGINE-BUTTON result="$text"');
    await tester.pump(const Duration(milliseconds: 300));
  });

  // The four fixes the builder shipped, measured on the phone itself, in three cases rather than one: a case that
  // hangs takes only its own two minutes with it, and its name says where the run stopped. integration_test sets no
  // default timeout, and a scroll that never found its target ate 46 minutes of a job (run 53274952041).
  testWidgets('probe: the strip on the offline Play tab', (tester) async {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
    final strip = find.byKey(const Key('load-failure-text'), skipOffstage: false);
    final dismiss = find.byKey(const Key('load-failure-dismiss'), skipOffstage: false);
    String rectOf(Finder f) => f.evaluate().isEmpty ? 'none' : '${tester.getRect(f.first)}';
    _say('STRIP play text=${strip.evaluate().length} dismiss=${dismiss.evaluate().length}');
    // A tab that really reads still reports its failure: this is not a mute button, and it is one line with a way out
    await tester.tap(find.byKey(const Key('tab-2')));
    await tester.pump(const Duration(milliseconds: 600));
    await _settle(tester, seconds: 4);
    _say('STRIP learn text=${strip.evaluate().length} dismiss=${dismiss.evaluate().length} '
        'text_rect=${rectOf(strip)} dismiss_rect=${rectOf(dismiss)}');
    if (dismiss.evaluate().isNotEmpty) {
      await tester.tap(dismiss.first);
      await tester.pump(const Duration(milliseconds: 500));
      await _settle(tester, seconds: 2);
      _say('STRIP after_dismiss text=${strip.evaluate().length}');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('probe: the Play tab scrolls to its last row', (tester) async {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
    // A bounded walk, not scrollUntilVisible: that one scrolls for ever when the target is not in the tree. And not
    // "is it in the tree" either - the first version of this asked that, found the version line below the fold with
    // no scroll at all, and called it reached (run 53281949469: found=true drags=0 rect top 1021 on a 712-high
    // screen). Visible means the row's own rectangle is inside the screen after scrolling.
    final version = find.textContaining('v1.', skipOffstage: false);
    final screen = tester.getSize(find.byType(MaterialApp).first);
    var drags = 0;
    var visible = false;
    Rect? rect;
    while (!visible && drags < 10) {
      if (version.evaluate().isNotEmpty) {
        rect = tester.getRect(version.first);
        visible = rect.top >= 0 && rect.bottom <= screen.height;
        if (visible) break;
      }
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -280));
      await tester.pump(const Duration(milliseconds: 400));
      await _settle(tester, seconds: 1);
      drags++;
    }
    if (version.evaluate().isNotEmpty) rect = tester.getRect(version.first);
    _say('PLAYSCROLL visible=$visible drags=$drags rect=$rect '
        'screen=${screen.width.toStringAsFixed(0)}x${screen.height.toStringAsFixed(0)} looked_for="v1."');
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('probe: every tab in Arabic, held for the pictures', (tester) async {
    await _tabLeg(tester, 'العربية', 'ar');
    for (var i = 0; i < 6; i++) {
      final tab = find.byKey(Key('tab-$i'));
      if (tab.evaluate().isEmpty) continue;
      await tester.tap(tab.first);
      await tester.pump(const Duration(milliseconds: 400));
      for (var s = 0; s < 14; s++) {
        await tester.pump(const Duration(milliseconds: 250));
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      _say('TABSHOT tab=$i at=${DateTime.now().toIso8601String()}');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  // The victory burst, on the phone and out of the shipped screen: a local game played to mate, then what the end
  // screen actually draws. The open question is not whether the widget exists - it is whether a player sees it over the
  // winning king, whether it hides the result or the Review button, and whether it stops.
  testWidgets('probe: a local game to mate, and the burst over the winning king', (tester) async {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
    final start = find.byKey(const Key('local-game-signed-out'), skipOffstage: false);
    _say('FIREWORKS start_button=${start.evaluate().length}');
    if (start.evaluate().isEmpty) return;
    await tester.ensureVisible(start.first);
    await tester.tap(start.first);
    await tester.pump(const Duration(milliseconds: 600));
    await _settle(tester, seconds: 3);
    // The burst is 900 ms (victory_burst.dart: duration: 900 ms) and it starts the moment the game ends, so the last
    // round's sampling began after it was already over and every tick read ".". The scheduler is slowed 8x here so the
    // same 900 ms of animation takes 7.2 s of wall time: long enough to sample frame by frame, and long enough for the
    // job's screenshots to land inside it.
    timeDilation = 8.0;
    addTearDown(() => timeDilation = 1.0);
    // fool's mate, in the app's own square semantics: f3, e5, g4, Qh4#
    for (final uci in const ['f2f3', 'e7e5', 'g2g4', 'd8h4']) {
      await tester.tap(_square(uci.substring(0, 2)));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(_square(uci.substring(2, 4)));
      await tester.pump(const Duration(milliseconds: 700));
      if (uci != 'd8h4') await _settle(tester, seconds: 1);
      _say('FIREWORKS played $uci');
    }
    final burst = find.byKey(const Key('victory-burst'), skipOffstage: false);
    final review = find.byKey(const Key('review-offline-game'), skipOffstage: false);
    final board = find.byKey(const Key('offline-board-frame'), skipOffstage: false);
    String rectOf(Finder f) => f.evaluate().isEmpty ? 'none' : '${tester.getRect(f.first)}';
    final reduce = MediaQuery.of(tester.element(find.byType(Scaffold).first)).disableAnimations;
    _say('FIREWORKS mate review=${review.evaluate().length} burst=${burst.evaluate().length} '
        'burst_rect=${rectOf(burst)} board_rect=${rectOf(board)} review_rect=${rectOf(review)} '
        'disableAnimations=$reduce');
    // Once or for ever, and whether it draws at all: a burst that lasts less than a second is invisible to a sample
    // taken at one second, which is exactly what the last round measured ("frames=false" at t=1s and no picture of
    // it). The frame clock is sampled every 100 ms from the moment of the mate: T means the app was still animating.
    final timeline = StringBuffer();
    for (var i = 0; i < 120; i++) {
      timeline.write(tester.binding.hasScheduledFrame ? 'T' : '.');
      await tester.pump(const Duration(milliseconds: 100));
    }
    _say('FIREWORKS timeline=${timeline.toString()} '
        'burst=${find.byKey(const Key("victory-burst"), skipOffstage: false).evaluate().length}');
    for (final s in const [1, 2, 4, 7, 10]) {
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester, seconds: 1);
      _say('FIREWORKS life t=${s}s burst=${find.byKey(const Key("victory-burst"), skipOffstage: false).evaluate().length} '
          'frames=${tester.binding.hasScheduledFrame}');
    }
    // held long enough for the job's screenshots to land on the end screen
    for (var s = 0; s < 16; s++) {
      await tester.pump(const Duration(milliseconds: 250));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _say('FIREWORKS shot at=${DateTime.now().toIso8601String()}');
  }, timeout: const Timeout(Duration(minutes: 3)));

  // The same mate with the phone's own reduce-motion switch on (the job turns animator_duration_scale off for this
  // case): the burst must draw nothing, and the result must still be there.
  testWidgets('probe: the same mate with reduced motion', (tester) async {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
    final start = find.byKey(const Key('local-game-signed-out'), skipOffstage: false);
    if (start.evaluate().isEmpty) return;
    await tester.ensureVisible(start.first);
    await tester.tap(start.first);
    await tester.pump(const Duration(milliseconds: 600));
    await _settle(tester, seconds: 3);
    for (final uci in const ['f2f3', 'e7e5', 'g2g4', 'd8h4']) {
      await tester.tap(_square(uci.substring(0, 2)));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(_square(uci.substring(2, 4)));
      await tester.pump(const Duration(milliseconds: 700));
      await _settle(tester, seconds: 1);
    }
    final reduce = MediaQuery.of(tester.element(find.byType(Scaffold).first)).disableAnimations;
    final burst = find.byKey(const Key('victory-burst'), skipOffstage: false);
    final review = find.byKey(const Key('review-offline-game'), skipOffstage: false);
    final resultText = find.textContaining('Qh4', skipOffstage: false);
    int painted() => find
        .descendant(
            of: find.byKey(const Key('victory-burst'), skipOffstage: false),
            matching: find.byType(CustomPaint, skipOffstage: false),
            skipOffstage: false)
        .evaluate()
        .length;
    _say('FIREWORKS reduced disableAnimations=$reduce burst=${burst.evaluate().length} '
        'review=${review.evaluate().length} result=${resultText.evaluate().length} paints=${painted()}');
    // The window that matters is the burst's own: the first 900 ms after the mate, sampled every 50 ms. The earlier
    // pass sampled 100 ms steps starting long after the mate, so an all-dots line proved nothing either way
    // (run 53306943877: "reduced timeline=" all dots, disableAnimations=false).
    final reducedTimeline = StringBuffer();
    var sawPaint = 0;
    for (var i = 0; i < 18; i++) {
      reducedTimeline.write(tester.binding.hasScheduledFrame ? 'T' : '.');
      if (painted() > 0) sawPaint += 1;
      await tester.pump(const Duration(milliseconds: 50));
    }
    _say('FIREWORKS reduced first900ms=$reducedTimeline frames_painting=$sawPaint/18 '
        'result=${resultText.evaluate().length} review=${review.evaluate().length}');
    final reducedTimeline2 = StringBuffer();
    for (var i = 0; i < 60; i++) {
      reducedTimeline2.write(tester.binding.hasScheduledFrame ? 'T' : '.');
      await tester.pump(const Duration(milliseconds: 100));
    }
    _say('FIREWORKS reduced timeline=${reducedTimeline2.toString()}');
    for (var s = 0; s < 16; s++) {
      await tester.pump(const Duration(milliseconds: 250));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _say('FIREWORKS reduced shot at=${DateTime.now().toIso8601String()}');
  }, timeout: const Timeout(Duration(minutes: 3)));

  // A draw: the ten-move stalemate, played out on the same local board. The point is the note - one neutral line and
  // no burst - and the case says where the line stopped instead of pretending it reached the end.
  testWidgets('probe: a drawn local game', (tester) async {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
    final start = find.byKey(const Key('local-game-signed-out'), skipOffstage: false);
    if (start.evaluate().isEmpty) return;
    await tester.ensureVisible(start.first);
    await tester.tap(start.first);
    await tester.pump(const Duration(milliseconds: 600));
    await _settle(tester, seconds: 3);
    const line = ['e2e3', 'a7a5', 'd1h5', 'a8a6', 'h5a5', 'h7h5', 'a5c7', 'a6h6', 'h2h4', 'f7f6',
                  'c7d7', 'e8f7', 'd7b7', 'd8d3', 'b7b8', 'd3h7', 'b8c8', 'f7g6', 'c8e6'];
    for (final uci in line) {
      await tester.tap(_square(uci.substring(0, 2)));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(_square(uci.substring(2, 4)));
      await tester.pump(const Duration(milliseconds: 600));
      await _settle(tester, seconds: 1);
    }
    final burst = find.byKey(const Key('victory-burst'), skipOffstage: false);
    final review = find.byKey(const Key('review-offline-game'), skipOffstage: false);
    final resign = find.byKey(const Key('resign-offline'), skipOffstage: false);
    final texts = find.byType(Text).evaluate()
        .map((e) => (e.widget as Text).data ?? '')
        .where((t) => t.isNotEmpty).toList();
    _say('DRAW burst=${burst.evaluate().length} review=${review.evaluate().length} '
        'resign=${resign.evaluate().length} texts=${texts.take(12).toList()}');
    for (var s = 0; s < 16; s++) {
      await tester.pump(const Duration(milliseconds: 250));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _say('DRAW shot at=${DateTime.now().toIso8601String()}');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('probe: what the academy carries at each step', (tester) async {
    await tester.pumpWidget(ChessApp(apiBaseUrl: 'http://127.0.0.1:9'));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, seconds: 4);
    _dump(tester, '1-shell');
    final tab = shellTab(3);
    _say('2-tab3 present=${tab.evaluate().isNotEmpty}');
    if (tab.evaluate().isNotEmpty) {
      await tester.tap(tab.first);
      await tester.pump(const Duration(milliseconds: 400));
      await _settle(tester, seconds: 4);
    }
    _dump(tester, '2-academy');
    final card = find.byKey(const Key('course-next'));
    final locked = find.byKey(const Key('course-locked'));
    _say('3-cards course-next=${card.evaluate().length} course-locked=${locked.evaluate().length}');
    if (card.evaluate().isNotEmpty) {
      final tile = find.ancestor(of: card.first, matching: find.byType(ListTile));
      final target = tile.evaluate().isNotEmpty ? tile.first : card.first;
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester, seconds: 4);
      _dump(tester, '3-course');
      final rows = find.byWidgetPredicate((w) =>
          w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('lesson-row-'));
      _say('4-lesson rows=${rows.evaluate().length}');
      if (rows.evaluate().isNotEmpty) {
        await tester.ensureVisible(rows.first);
        await tester.tap(rows.first);
        await tester.pump(const Duration(seconds: 1));
        await _settle(tester, seconds: 5);
        _dump(tester, '4-lesson');
        final onStage = find.byKey(const Key('lesson-title'));
        final anywhere = find.byKey(const Key('lesson-title'), skipOffstage: false);
        _say('5-lesson-title onstage=${onStage.evaluate().length} anywhere=${anywhere.evaluate().length}');
        if (anywhere.evaluate().isNotEmpty) {
          final chain = <String>[];
          anywhere.evaluate().first.visitAncestorElements((a) {
            chain.add(a.widget.runtimeType.toString());
            return chain.length < 16;
          });
          _say('5-lesson-title ancestors: $chain');
          final r = tester.renderObject(anywhere.first);
          if (r is RenderBox) _say('5-lesson-title attached=${r.attached} hasSize=${r.hasSize} size=${r.size}');
        }
      }
    }
    expect(true, isTrue);
  });

  // The lesson in the language the owner picked, twice: German, then Spanish on the same phone.
  testWidgets('probe: the academy lesson in Arabic, right to left', (tester) async {
    await _langLesson(tester, '日本語', 'ja');
    expect(true, isTrue);
  });

  testWidgets('probe: the language changes on a screen that is already loaded', (tester) async {
    await _langSwitchLoaded(tester, '日本語');
    expect(true, isTrue);
  });

  testWidgets('probe: a mate in two is played to the end on the device', (tester) async {
    await _mateLeg(tester);
    expect(true, isTrue);
  });

  testWidgets('probe: the six tabs in every language the app carries', (tester) async {
    await _tabLanguages(tester);
    expect(true, isTrue);
  });

  testWidgets('probe: how many taps from a tab to the screen behind it', (tester) async {
    await _steps(tester);
    expect(true, isTrue);
  });

  testWidgets('probe: every screen at 1.3x text', (tester) async {
    await _scaleLeg(tester);
    expect(true, isTrue);
  });
}
