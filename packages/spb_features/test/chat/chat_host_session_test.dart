import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

class _Source extends Fake implements ChatStreamController {
  final events = StreamController<List<ConversationItem>>.broadcast(sync: true);
  final gates = StreamController<List<GateDecision>>.broadcast(sync: true);
  final starts = <String?>[];
  final switches = <String?>[];

  @override
  bool get isConnected => false;
  @override
  Future<void> start({String? groupId}) async => starts.add(groupId);
  @override
  Future<void> switchGroup(String? groupId) async => switches.add(groupId);
  @override
  Stream<List<ConversationItem>> get items => events.stream;
  @override
  List<ConversationItem> get snapshot {
    expect(events.hasListener, isTrue);
    return const [];
  }

  @override
  Stream<List<GateDecision>> get gateDecisions => gates.stream;
  @override
  List<GateDecision> get gateDecisionsSnapshot => const [];
  @override
  Stream<Map<String, TurnActivitySnapshot>> get activities =>
      const Stream.empty();
  @override
  Map<String, TurnActivitySnapshot> get activitiesSnapshot => const {};
  @override
  Stream<ContextUsage?> get contextUsage => const Stream.empty();
  @override
  ContextUsage? get contextUsageSnapshot => null;
  @override
  Stream<GroupUsageSummary?> get usageSummary => const Stream.empty();
  @override
  GroupUsageSummary? get usageSummarySnapshot => null;
  @override
  Stream<ExecutionStatus?> get executionStatus => const Stream.empty();
  @override
  ExecutionStatus? get executionStatusSnapshot => null;
  @override
  Stream<DispatchStageProgress?> get dispatchProgress => const Stream.empty();
  @override
  DispatchStageProgress? get dispatchProgressSnapshot => null;
  @override
  Stream<TtsStatus?> get ttsStatus => const Stream.empty();
  @override
  TtsStatus get ttsStatusSnapshot => const TtsStatus.idle();
  @override
  Stream<Set<String>> get staleTurnIds => const Stream.empty();
  @override
  Set<String> get staleTurnIdsSnapshot => const {'current'};
  @override
  Stream<GoalUpdate> get goalUpdates => const Stream.empty();
  @override
  Stream<GroupUpdate> get groupUpdates => const Stream.empty();

  Future<void> close() async {
    await events.close();
    await gates.close();
  }
}

void main() {
  for (final desktop in [true, false]) {
    test('${desktop ? '桌面' : '移动'}宿主先订阅再同步，切组复用，换源和销毁时释放', () async {
      final first = _Source();
      final next = _Source();
      addTearDown(first.close);
      addTearDown(next.close);
      var changes = 0;
      var activity = 0;
      final session = ChatHostSession(
        onChanged: () => changes++,
        onConfirmationsChanged: () => fail('建基线时不刷新待确认列表'),
        onGoalUpdate: (_) {},
        onGroupUpdate: (_) {},
        onActivityChanged: desktop ? null : () => activity++,
        includeGateDecisions: desktop,
      );
      await session.focus(first, userId: 'u', groupId: 'a');
      expect(first.gates.hasListener, desktop);
      expect(session.staleTurnIds, {'current'});
      final initial = changes;
      await session.focus(first, userId: 'u', groupId: 'a');
      await session.focus(first, userId: 'u', groupId: 'b');
      expect(first.starts, ['a']);
      expect(first.switches, ['b']);
      expect(changes, initial);
      final previousActivity = activity;
      first.events.add([]);
      expect(changes, initial + 1);
      expect(activity, previousActivity + (desktop ? 0 : 1));
      await session.focus(next, userId: 'u', groupId: 'b');
      expect(first.events.hasListener, isFalse);
      expect(first.gates.hasListener, isFalse);
      expect(next.starts, ['b']);
      session.dispose();
      final last = changes;
      next.events.add([]);
      expect(next.events.hasListener, isFalse);
      expect(next.gates.hasListener, isFalse);
      expect(changes, last);
    });
  }
}
