import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/remote_keyboard.dart';
import 'package:openmausbot_flutter/remote_two_finger_gesture.dart';

void main() {
  group('TwoFingerGestureTracker', () {
    test('parallel two-finger scroll with 26px span wobble locks scroll and never zooms', () {
      var t = TwoFingerGestureTracker(const [Offset(200, 300), Offset(200, 440)]);
      double sumDy = 0;
      double lastScale = 1.0;
      final modes = <TwoFingerGestureMode>{};
      for (var i = 1; i <= 20; i++) {
        final y = i * 12.0;
        final wobble = (i % 2 == 0 ? 1 : -1) * 26.0;
        final step = t.update([
          Offset(200 + (i * 0.5), 300 + y),
          Offset(200 + (i * 0.5), 440 + y + wobble),
        ]);
        modes.add(step.mode);
        sumDy += step.panDelta.dy;
        lastScale *= step.scaleFactor;
      }
      expect(modes, isNot(contains(TwoFingerGestureMode.pinch)),
          reason: '双指滚动间距抖动绝不允许进入 pinch');
      expect(t.mode, TwoFingerGestureMode.scroll);
      final finalCentroidY = (540.0 + (440.0 + 240.0 + 26.0)) / 2.0;
      final startCentroidY = (300.0 + 440.0) / 2.0;
      expect(sumDy, closeTo(finalCentroidY - startCentroidY, 1e-6),
          reason: '累计滚动位移必须等于质心净位移，锁定首批不丢也不重复');
      expect(lastScale, 1.0, reason: '滚动模式不允许输出缩放');
    });

    test('spread apart fingers locks pinch with exact cumulative scale factor', () {
      final t = TwoFingerGestureTracker(const [Offset(300, 400), Offset(440, 400)]); // span 140
      double scaleProduct = 1.0;
      for (var i = 1; i <= 10; i++) {
        final span = 140.0 + i * 14.0;
        final step = t.update([const Offset(300, 400), Offset(300 + span, 400)]);
        scaleProduct *= step.scaleFactor;
      }
      expect(t.mode, TwoFingerGestureMode.pinch);
      expect(scaleProduct, closeTo(280.0 / 140.0, 0.02));
    });

    test('slow two-finger tap below movement threshold stays undecided', () {
      final t = TwoFingerGestureTracker(const [Offset(300, 400), Offset(440, 400)]);
      final s1 = t.update(const [Offset(302, 403), Offset(442, 403)]);
      final s2 = t.update(const [Offset(303, 404), Offset(443, 404)]);
      expect(s1.mode, TwoFingerGestureMode.undecided);
      expect(s2.mode, TwoFingerGestureMode.undecided);
      expect(s2.panDelta.distance, 0);
    });

    test('once pinch is locked it never flips to scroll mid-gesture', () {
      final t = TwoFingerGestureTracker(const [Offset(300, 400), Offset(440, 400)]);
      t.update(const [Offset(300, 400), Offset(500, 400)]); // span 140 -> 200 pinch lock
      expect(t.mode, TwoFingerGestureMode.pinch);
      for (var i = 1; i <= 10; i++) {
        final s = t.update([
          Offset(300 + i * 20, 400),
          Offset(500 + i * 20, 400),
        ]);
        expect(s.mode, TwoFingerGestureMode.pinch);
      }
    });

    test('wide-finger pinch-out (320 -> 160) with drift locks pinch and shrinks cleanly', () {
      final t = TwoFingerGestureTracker(const [Offset(100, 400), Offset(420, 400)]);
      double scaleProduct = 1.0;
      for (var i = 1; i <= 8; i++) {
        final shrink = i * 20.0;
        final drift = i * 2.5;
        final step = t.update([
          Offset(100 + shrink / 2 + drift, 400),
          Offset(420 - shrink / 2 + drift, 400),
        ]);
        scaleProduct *= step.scaleFactor;
      }
      expect(t.mode, TwoFingerGestureMode.pinch);
      expect(scaleProduct, closeTo(160.0 / 320.0, 0.02));
    });

    test('zoomed-in (preferPinch) pinch-out promotes to pinch even after slight initial pan', () {
      final t = TwoFingerGestureTracker(
        const [Offset(120, 400), Offset(400, 400)],
        preferPinch: true,
      );
      double scaleProduct = 1.0;
      // Initial slight parallel pan before pinching inward
      final s0 = t.update(const [Offset(120, 422), Offset(400, 422)]);
      scaleProduct *= s0.scaleFactor;
      for (var i = 1; i <= 8; i++) {
        final shrink = i * 16.0;
        final step = t.update([
          Offset(120 + shrink / 2, 422),
          Offset(400 - shrink / 2, 422),
        ]);
        scaleProduct *= step.scaleFactor;
      }
      expect(t.mode, TwoFingerGestureMode.pinch);
      expect(scaleProduct, lessThan(0.75));
    });
  });

  group('RemoteKeyboard resilience', () {
    testWidgets('transient ready drop while focused without pending text auto-resumes without manual confirm',
        (tester) async {
      final draft = TextEditingController();
      final sent = <Map<String, Object?>>[];
      var ready = true;
      late StateSetter rebuild;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(builder: (context, setState) {
            rebuild = setState;
            return RemoteKeyboard(
              draft: draft,
              ready: ready,
              send: (e) async {
                sent.add(e);
                return true;
              },
            );
          }),
        ),
      ));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
      await tester.showKeyboard(field);
      await tester.pump();

      rebuild(() => ready = false);
      await tester.pump();
      rebuild(() => ready = true);
      await tester.pump();
      expect(find.byKey(const ValueKey('remote-keyboard-confirm-focus')), findsNothing);

      tester.testTextInput.updateEditingValue(const TextEditingValue(
          text: 'hi', selection: TextSelection.collapsed(offset: 2)));
      await tester.pump();
      expect(sent.where((e) => e['type'] == 'text').length, 1);
      await tester.pumpWidget(const SizedBox());
      draft.dispose();
    });

    testWidgets('rejected text send returns text to reviewable draft and never auto-resends',
        (tester) async {
      final draft = TextEditingController();
      final sent = <Map<String, Object?>>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RemoteKeyboard(
            draft: draft,
            ready: true,
            send: (e) async {
              sent.add(e);
              return false;
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
      await tester.showKeyboard(field);
      tester.testTextInput.updateEditingValue(const TextEditingValue(
          text: 'hi', selection: TextSelection.collapsed(offset: 2)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(draft.text, contains('hi'), reason: '被拒文字应进入可见草稿供用户确认，不能丢失');
      expect(find.byKey(const ValueKey('send-mac-text')), findsWidgets);
      final attempts = sent.where((e) => e['type'] == 'text').length;
      await tester.pump(const Duration(milliseconds: 200));
      expect(sent.where((e) => e['type'] == 'text').length, attempts,
          reason: '失败文字不得自动重发');
      await tester.pumpWidget(const SizedBox());
      draft.dispose();
    });
  });
}
